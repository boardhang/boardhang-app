"""Unit tests for scripts/gym_photo_lib.py (no network): what a gym photo file may hold, the
cut that removes the rest, the stored name, the `gym_photos` row rules, and the macOS helper
(scripts/gym_photo_prepare.swift) that re-makes a file the cut cannot make clean.

The helper tests run the real helper on a Mac and are skipped elsewhere, with the reason
printed. Every other test runs anywhere: where one needs "a helper", it puts a small stand-in
program in the helper's place.

The inputs are built here from the tiny files in scripts/tests/fixtures/, by splicing segments
into them:
  base.jpg              48 x 32, baseline, one restart marker, a JFIF header and nothing else
  progressive.jpg       48 x 32, progressive, ten scans
  quadrant.jpg          320 x 200, its top-left quarter red on light grey
  srgb-google-2016.icc  the one colour profile on the pinned list (456 bytes)
The three pictures were drawn by a throwaway ImageIO script, not taken from a gym photo.

Run:  python3 scripts/tests/test_gym_photo_lib.py
"""
import hashlib
import importlib.util
import json
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib
from unittest import mock

_SCRIPTS = pathlib.Path(__file__).resolve().parents[1]
_FIXTURES = pathlib.Path(__file__).resolve().parent / "fixtures"
sys.path.insert(0, str(_SCRIPTS))


def _load(name):
    spec = importlib.util.spec_from_file_location(name, _SCRIPTS / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


lib = _load("gym_photo_lib")

BASE = (_FIXTURES / "base.jpg").read_bytes()
PROGRESSIVE = (_FIXTURES / "progressive.jpg").read_bytes()
QUADRANT = (_FIXTURES / "quadrant.jpg").read_bytes()
PROFILE = (_FIXTURES / "srgb-google-2016.icc").read_bytes()

# Where a fixture's JFIF header ends: the start marker (2 bytes) and the 18-byte header.
AFTER_JFIF = 20
SIPS = "/usr/bin/sips"


# ---- builders -----------------------------------------------------------------------------

def seg(marker, payload):
    """One JPEG segment: the marker, the two length bytes (which count themselves) and the
    payload."""
    return bytes([0xFF, marker]) + struct.pack(">H", len(payload) + 2) + payload


def insert(jpeg, *segments, at=AFTER_JFIF):
    return jpeg[:at] + b"".join(segments) + jpeg[at:]


def exif(orientation=None, gps=False, thumbnail=None, little=False):
    """An Exif segment built by hand: optionally an orientation tag, a GPS block (a place in
    Stockholm) and an embedded thumbnail, in either byte order."""
    e = "<" if little else ">"

    def entry(tag, kind, count, value):
        return struct.pack(e + "HHI", tag, kind, count) + value

    def short(value):
        return struct.pack(e + "HH", value, 0)

    def long_(value):
        return struct.pack(e + "I", value)

    count = (orientation is not None) + bool(gps)
    ifd0_end = 8 + 2 + 12 * count + 4
    gps_block = b""
    if gps:
        values_at = ifd0_end + 2 + 12 * 4 + 4
        rationals = b"".join(struct.pack(e + "II", n, 1) for n in (59, 19, 46, 18, 4, 7))
        gps_block = (struct.pack(e + "H", 4)
                     + entry(1, 2, 2, b"N\x00\x00\x00") + entry(2, 5, 3, long_(values_at))
                     + entry(3, 2, 2, b"E\x00\x00\x00") + entry(4, 5, 3, long_(values_at + 24))
                     + long_(0) + rationals)
    ifd1_at = ifd0_end + len(gps_block)
    ifd1 = b""
    if thumbnail is not None:
        thumbnail_at = ifd1_at + 2 + 12 * 3 + 4
        ifd1 = (struct.pack(e + "H", 3)
                + entry(0x0103, 3, 1, short(6))
                + entry(0x0201, 4, 1, long_(thumbnail_at))
                + entry(0x0202, 4, 1, long_(len(thumbnail)))
                + long_(0) + thumbnail)
    ifd0 = struct.pack(e + "H", count)
    if orientation is not None:
        ifd0 += entry(0x0112, 3, 1, short(orientation))
    if gps:
        ifd0 += entry(0x8825, 4, 1, long_(ifd0_end))
    ifd0 += long_(ifd1_at if thumbnail is not None else 0)
    tiff = (b"II*\x00" if little else b"MM\x00*") + long_(8) + ifd0 + gps_block + ifd1
    return seg(0xE1, b"Exif\x00\x00" + tiff)


def icc(profile, pieces=1):
    """A colour profile as its APP2 segments, split over `pieces` of them."""
    step = -(-len(profile) // pieces)
    return b"".join(
        seg(0xE2, b"ICC_PROFILE\x00" + bytes([n + 1, pieces]) + profile[n * step:(n + 1) * step])
        for n in range(pieces))


def with_jfif_thumbnail(jpeg):
    """The picture with a 2 x 1 pixel thumbnail put into its JFIF header."""
    header = jpeg[6:18]  # "JFIF\0", the version, the units and the two densities
    return jpeg[:2] + seg(0xE0, header + b"\x02\x01" + b"\x10\x20\x30\x40\x50\x60") + jpeg[AFTER_JFIF:]


def resized(jpeg, width, height):
    """The picture claiming another size: the width and height in its frame header are
    overwritten. The image data no longer fits, which only a decoder would notice."""
    at = jpeg.index(b"\xff\xc0") + 5
    return jpeg[:at] + struct.pack(">HH", height, width) + jpeg[at + 4:]


def padded(jpeg, total):
    """The picture made `total` bytes long by zero bytes at the end of its image data."""
    return jpeg[:-2] + b"\x00" * (total - len(jpeg)) + jpeg[-2:]


def png(width, height, red_quarter=False):
    """A plain PNG, written with zlib alone: a left-to-right ramp, every row the same, or
    with `red_quarter` light grey with its top-left quarter red (as quadrant.jpg is)."""
    def chunk(kind, body):
        return (struct.pack(">I", len(body)) + kind + body
                + struct.pack(">I", zlib.crc32(kind + body)))

    if red_quarter:
        grey, red = bytes([230, 230, 230]), bytes([255, 0, 0])
        top = b"\x00" + red * (width // 2) + grey * (width - width // 2)
        rows = top * (height // 2) + (b"\x00" + grey * width) * (height - height // 2)
    else:
        row = b"\x00" + b"".join(bytes([x * 255 // max(width - 1, 1), 90, 160]) for x in range(width))
        rows = row * height
    return (b"\x89PNG\r\n\x1a\n"
            + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows, 1))
            + chunk(b"IEND", b""))


XMP = seg(0xE1, b"http://ns.adobe.com/xap/1.0/\x00<x:xmpmeta><exif:GPSLatitude>59,19.76N"
                b"</exif:GPSLatitude></x:xmpmeta>")
EXTENDED_XMP = seg(0xE1, b"http://ns.adobe.com/xmp/extension/\x00" + b"0123456789ABCDEF" * 2
                   + struct.pack(">II", 20, 0) + b"<photoshop:History/>")
PHOTOSHOP_IPTC = seg(0xED, b"Photoshop 3.0\x008BIM\x04\x04\x00\x00\x00\x00\x00\x0e"
                           b"\x1c\x02\x5a\x00\x09Stockholm")
COMMENT = seg(0xFE, b"taken at home, 14 Example Street")
MULTI_PICTURE = seg(0xE2, b"MPF\x00MM\x00*\x00\x00\x00\x08" + b"\x00" * 24)
CONTENT_CREDENTIALS = seg(0xEB, b"JP\x00\x01\x00\x00\x00\x01\x00\x00\x00\x1ejumb"
                                b"\x00\x00\x00\x16jumdc2pa\x00made by A. Climber")
JFXX = seg(0xE0, b"JFXX\x00\x13" + b"\x01\x01" + b"\x10\x20\x30")
VENDOR = seg(0xE4, b"Vendor\x00private notes")
DUCKY = seg(0xEC, b"Ducky\x00\x01\x00\x04\x00\x00\x00\x50")
UNNAMED_APP1 = seg(0xE1, b"no known name\x00...")

# Every carrier the cut removes, each as (what the check calls it, the dirty file). All are
# BASE with something added, so the cut must give BASE back, byte for byte.
CARRIERS = {
    "an Exif segment with a GPS block": ("Exif", insert(BASE, exif(orientation=1, gps=True))),
    "an Exif segment with a thumbnail": ("Exif", insert(BASE, exif(thumbnail=BASE))),
    "XMP": ("XMP", insert(BASE, XMP)),
    "extended XMP": ("extended XMP", insert(BASE, EXTENDED_XMP)),
    "IPTC in a Photoshop segment": ("Photoshop", insert(BASE, PHOTOSHOP_IPTC)),
    "a comment": ("comment", insert(BASE, COMMENT)),
    "a multi-picture segment": ("multi-picture", insert(BASE, MULTI_PICTURE)),
    "a content-credentials segment": ("content-credentials", insert(BASE, CONTENT_CREDENTIALS)),
    "a JFIF thumbnail": ("thumbnail", with_jfif_thumbnail(BASE)),
    "a JFXX thumbnail": ("thumbnail", insert(BASE, JFXX)),
    "a second JFIF header": ("second JFIF", insert(BASE, BASE[2:AFTER_JFIF])),
    "an unknown vendor segment": ("APP4", insert(BASE, VENDOR)),
    "a Ducky segment": ("APP12", insert(BASE, DUCKY)),
    "an APP1 segment with no known name": ("APP1", insert(BASE, UNNAMED_APP1)),
    "a segment after the frame header": ("comment", insert(BASE, COMMENT, at=BASE.index(b"\xff\xc4"))),
    "bytes after the end marker": ("after its end marker", BASE + b"\x00a note"),
    "a second picture after the end marker": ("after its end marker", BASE + BASE),
    # (The header with a thumbnail in it is six bytes longer.)
    "everything at once": ("Exif", insert(with_jfif_thumbnail(BASE), exif(orientation=1, gps=True),
                                          XMP, EXTENDED_XMP, PHOTOSHOP_IPTC, COMMENT, MULTI_PICTURE,
                                          CONTENT_CREDENTIALS, JFXX, VENDOR, at=AFTER_JFIF + 6)
                           + b"trailing"),
}


def refusal(test, call, *args):
    """The reason `call` refuses with, failing the test when it does not refuse."""
    with test.assertRaises(lib.PhotoRefused) as caught:
        call(*args)
    return str(caught.exception)


# ---- the check ----------------------------------------------------------------------------

class CheckCleanTests(unittest.TestCase):
    def test_a_clean_upright_jpeg_passes_and_reports_its_size(self):
        info = lib.check_clean(BASE)
        self.assertEqual((info.width, info.height, info.size), (48, 32, len(BASE)))

    def test_the_fixtures_are_what_the_tests_take_them_for(self):
        self.assertEqual(lib.check_clean(QUADRANT)[:2], (320, 200))
        self.assertIn(b"\xff\xdd", BASE)  # a restart interval ...
        self.assertIn(b"\xff\xd0", BASE)  # ... and a restart marker inside the image data
        self.assertEqual(PROGRESSIVE.count(b"\xff\xda"), 10)  # ten scans
        self.assertIn(b"\xff\xc2", PROGRESSIVE)
        self.assertIn(hashlib.sha256(PROFILE).hexdigest(), lib.PINNED_PROFILES)

    def test_a_progressive_jpeg_is_walked_through_every_scan(self):
        info = lib.check_clean(PROGRESSIVE)
        self.assertEqual((info.width, info.height, info.size), (48, 32, len(PROGRESSIVE)))
        # A segment between two scans is seen, so the check does not stop at the first scan.
        second_scan = PROGRESSIVE.index(b"\xff\xda", PROGRESSIVE.index(b"\xff\xda") + 2)
        self.assertRegex(refusal(self, lib.check_clean, insert(PROGRESSIVE, COMMENT, at=second_scan)),
                         "comment")
        # ... and so are bytes after the last scan's end marker.
        self.assertRegex(refusal(self, lib.check_clean, PROGRESSIVE + b"x"), "after its end marker")

    def test_every_carrier_is_refused_by_name(self):
        for label, (named, dirty) in CARRIERS.items():
            with self.subTest(label):
                self.assertRegex(refusal(self, lib.check_clean, dirty), named)

    def test_an_adobe_colour_segment_is_allowed(self):
        adobe = seg(0xEE, b"Adobe\x00\x64\x00\x00\x00\x00\x01")
        self.assertEqual(lib.check_clean(insert(BASE, adobe)).width, 48)

    def test_an_app14_segment_that_is_not_adobes_is_refused(self):
        self.assertRegex(refusal(self, lib.check_clean, insert(BASE, seg(0xEE, b"Other\x00notes"))),
                         "APP14")

    def test_a_pinned_colour_profile_is_allowed_whole_or_in_pieces(self):
        for pieces in (1, 2, 3):
            with self.subTest(pieces=pieces):
                self.assertEqual(lib.check_clean(insert(BASE, icc(PROFILE, pieces))).height, 32)

    def test_a_colour_profile_that_is_not_pinned_is_refused(self):
        other = PROFILE[:-1] + b"7"
        self.assertRegex(refusal(self, lib.check_clean, insert(BASE, icc(other))), "colour profile")

    def test_a_colour_profile_whose_pieces_do_not_fit_is_refused(self):
        two = icc(PROFILE, 2)
        half = len(two) // 2
        cases = {
            "a piece missing": two[:half],
            "the same piece twice": two[:half] + two[:half],
            "no profile bytes at all": seg(0xE2, b"ICC_PROFILE\x00"),
        }
        for label, pieces in cases.items():
            with self.subTest(label):
                self.assertRegex(refusal(self, lib.check_clean, insert(BASE, pieces)), "colour profile")

    def test_the_long_side_may_be_2000_pixels_and_not_2001(self):
        self.assertEqual(lib.check_clean(resized(BASE, 2000, 1500))[:2], (2000, 1500))
        self.assertEqual(lib.check_clean(resized(BASE, 1500, 2000))[:2], (1500, 2000))
        for width, height in ((2001, 1500), (1500, 2001)):
            with self.subTest(width=width, height=height):
                reason = refusal(self, lib.check_clean, resized(BASE, width, height))
                self.assertRegex(reason, "2001")
                self.assertRegex(reason, "2000 pixels")

    def test_the_file_may_be_3_mb_and_not_one_byte_more(self):
        self.assertEqual(lib.check_clean(padded(BASE, lib.MAX_BYTES)).size, lib.MAX_BYTES)
        reason = refusal(self, lib.check_clean, padded(BASE, lib.MAX_BYTES + 1))
        self.assertRegex(reason, "3 MB")
        self.assertRegex(reason, "3,145,729 bytes")

    def test_a_png_is_refused_as_not_a_jpeg(self):
        self.assertRegex(refusal(self, lib.check_clean, png(4, 3)), "not a JPEG")

    def test_an_empty_file_is_refused_as_empty(self):
        self.assertRegex(refusal(self, lib.check_clean, b""), "empty")

    def test_a_file_cut_short_is_refused(self):
        cases = {
            "no end marker": BASE[:-2],
            "stops inside the image data": BASE[:-40],
            "stops inside a table": BASE[:60],
            "stops after the start marker": BASE[:2],
            "stops inside a segment's length": BASE[:AFTER_JFIF + 3],
        }
        for label, short in cases.items():
            with self.subTest(label):
                self.assertRegex(refusal(self, lib.check_clean, short), "cut short")

    def test_a_segment_longer_than_the_file_is_refused(self):
        lying = bytes([0xFF, 0xE1]) + struct.pack(">H", 60000) + b"Exif\x00\x00"
        self.assertRegex(refusal(self, lib.check_clean, insert(BASE, lying)), "cut short")

    def test_a_segment_with_an_impossible_length_is_refused(self):
        for length in (0, 1):
            with self.subTest(length=length):
                broken = insert(BASE, bytes([0xFF, 0xFE]) + struct.pack(">H", length))
                self.assertRaises(lib.PhotoRefused, lib.check_clean, broken)

    def test_a_file_without_image_data_is_refused(self):
        self.assertRegex(refusal(self, lib.check_clean, BASE[:AFTER_JFIF] + b"\xff\xd9"),
                         "no picture")

    def test_padding_between_segments_is_refused(self):
        self.assertRegex(refusal(self, lib.check_clean, insert(BASE, b"\xff\xff\xff")), "padding")
        # ... and before the end marker, at the end of the image data.
        self.assertRegex(refusal(self, lib.check_clean, BASE[:-2] + b"\xff\xff\xd9"), "padding")

    def test_stray_bytes_between_segments_are_refused(self):
        self.assertRaises(lib.PhotoRefused, lib.check_clean, insert(BASE, b"hello"))

    def test_a_table_with_spare_room_is_refused(self):
        # A quantisation table segment that says it is longer than its tables: the spare bytes
        # could hold anything.
        at = BASE.index(b"\xff\xdb")
        length = struct.unpack(">H", BASE[at + 2:at + 4])[0]
        roomy = (BASE[:at + 2] + struct.pack(">H", length + 5) + BASE[at + 4:at + 2 + length]
                 + b"notes" + BASE[at + 2 + length:])
        self.assertRegex(refusal(self, lib.check_clean, roomy), "table")
        at = BASE.index(b"\xff\xc4")
        length = struct.unpack(">H", BASE[at + 2:at + 4])[0]
        roomy = (BASE[:at + 2] + struct.pack(">H", length + 5) + BASE[at + 4:at + 2 + length]
                 + b"notes" + BASE[at + 2 + length:])
        self.assertRegex(refusal(self, lib.check_clean, roomy), "table")

    def test_a_kind_of_jpeg_a_browser_cannot_show_is_refused(self):
        at = BASE.index(b"\xff\xc0")
        for marker in (0xC3, 0xC9, 0xCA):  # lossless, and the two arithmetic-coded kinds
            with self.subTest(marker=hex(marker)):
                odd = BASE[:at + 1] + bytes([marker]) + BASE[at + 2:]
                self.assertRegex(refusal(self, lib.check_clean, odd), "kind of JPEG")

    def test_segments_outside_the_allowed_list_are_refused(self):
        # Structural markers the JPEG standard has and no photo here needs.
        for marker in (0xCC, 0xDC, 0xDE, 0xDF, 0xF0, 0xC8):
            with self.subTest(marker=hex(marker)):
                self.assertRaises(lib.PhotoRefused, lib.check_clean,
                                  insert(BASE, seg(marker, b"\x00\x00\x00\x00")))

    def test_a_cmyk_or_a_12_bit_picture_is_refused(self):
        at = BASE.index(b"\xff\xc0")
        twelve_bit = BASE[:at + 4] + b"\x0c" + BASE[at + 5:]
        self.assertRaises(lib.PhotoRefused, lib.check_clean, twelve_bit)
        four = seg(0xC0, b"\x08\x00\x20\x00\x30\x04" + b"\x01\x11\x00\x02\x11\x00\x03\x11\x00\x04\x11\x00")
        length = struct.unpack(">H", BASE[at + 2:at + 4])[0]
        self.assertRaises(lib.PhotoRefused, lib.check_clean, BASE[:at] + four + BASE[at + 2 + length:])

    def test_two_frame_headers_are_refused(self):
        at = BASE.index(b"\xff\xc0")
        length = struct.unpack(">H", BASE[at + 2:at + 4])[0]
        self.assertRaises(lib.PhotoRefused, lib.check_clean, insert(BASE, BASE[at:at + 2 + length], at=at))


# ---- the cut ------------------------------------------------------------------------------

class CutTests(unittest.TestCase):
    def test_a_clean_file_comes_back_byte_for_byte(self):
        self.assertEqual(lib.cut(BASE), BASE)
        self.assertEqual(lib.cut(PROGRESSIVE), PROGRESSIVE)
        self.assertEqual(lib.cut(QUADRANT), QUADRANT)

    def test_an_exif_segment_with_a_gps_block_is_cut_and_the_image_data_is_untouched(self):
        dirty = insert(BASE, exif(orientation=1, gps=True))
        clean = lib.cut(dirty)
        # BASE is the dirty file minus the Exif segment: the same tables, the same image data.
        self.assertEqual(clean, BASE)
        self.assertNotIn(b"Exif", clean)
        lib.check_clean(clean)

    def test_every_carrier_is_cut_and_nothing_else_changes(self):
        for label, (_, dirty) in CARRIERS.items():
            with self.subTest(label):
                self.assertNotEqual(dirty, BASE)
                self.assertEqual(lib.cut(dirty), BASE)

    def test_a_segment_between_two_scans_is_cut(self):
        second_scan = PROGRESSIVE.index(b"\xff\xda", PROGRESSIVE.index(b"\xff\xda") + 2)
        dirty = insert(PROGRESSIVE, COMMENT, exif(gps=True), at=second_scan) + b"tail"
        self.assertEqual(lib.cut(dirty), PROGRESSIVE)

    def test_what_is_allowed_is_kept(self):
        adobe = seg(0xEE, b"Adobe\x00\x64\x00\x00\x00\x00\x01")
        kept = insert(BASE, icc(PROFILE, 2), adobe)
        self.assertEqual(lib.cut(insert(kept, XMP, COMMENT) + b"tail"), kept)
        lib.check_clean(kept)

    def test_a_cut_file_passes_the_check(self):
        for label, (_, dirty) in CARRIERS.items():
            with self.subTest(label):
                lib.check_clean(lib.cut(dirty))

    def test_a_turned_photo_is_not_cut(self):
        # Cutting the tag would leave the photo lying on its side.
        for orientation in (0, 2, 3, 6, 8, 9):
            with self.subTest(orientation=orientation):
                turned = insert(BASE, exif(orientation=orientation, little=orientation == 8))
                self.assertRegex(refusal(self, lib.cut, turned), "orientation")

    def test_a_photo_with_an_unknown_colour_profile_is_not_cut(self):
        # Cutting the profile would change the photo's colours.
        other = insert(BASE, icc(PROFILE[:-1] + b"7"))
        self.assertRegex(refusal(self, lib.cut, other), "colour profile")

    def test_a_file_that_is_not_a_jpeg_or_is_cut_short_is_not_cut(self):
        self.assertRegex(refusal(self, lib.cut, png(4, 3)), "not a JPEG")
        self.assertRegex(refusal(self, lib.cut, b""), "empty")
        self.assertRegex(refusal(self, lib.cut, BASE[:-2]), "cut short")


# ---- which files need the helper ----------------------------------------------------------

class NeedsHelperTests(unittest.TestCase):
    def test_a_clean_file_and_a_file_the_cut_can_clean_need_no_helper(self):
        self.assertIsNone(lib.needs_helper(BASE))
        self.assertIsNone(lib.needs_helper(PROGRESSIVE))
        for label, (_, dirty) in CARRIERS.items():
            with self.subTest(label):
                self.assertIsNone(lib.needs_helper(dirty))
        self.assertIsNone(lib.needs_helper(insert(BASE, icc(PROFILE, 2))))

    def test_an_upright_orientation_tag_needs_no_helper(self):
        for little in (False, True):
            with self.subTest(little=little):
                self.assertIsNone(lib.needs_helper(insert(BASE, exif(orientation=1, little=little))))

    def test_orientation_6_goes_to_the_helper(self):
        for little in (False, True):
            with self.subTest(little=little):
                turned = insert(BASE, exif(orientation=6, gps=True, little=little))
                self.assertRegex(lib.needs_helper(turned), "orientation.*6")

    def test_an_exif_block_that_cannot_be_read_goes_to_the_helper(self):
        cases = {
            "no TIFF header": seg(0xE1, b"Exif\x00\x00"),
            "an unknown byte order": seg(0xE1, b"Exif\x00\x00XX\x00*\x00\x00\x00\x08\x00\x00"),
            "a directory past the end": seg(0xE1, b"Exif\x00\x00MM\x00*\x00\x00\x40\x00"),
            "more entries than bytes": seg(0xE1, b"Exif\x00\x00MM\x00*\x00\x00\x00\x08\x00\x09"),
        }
        for label, broken in cases.items():
            with self.subTest(label):
                self.assertRegex(lib.needs_helper(insert(BASE, broken)), "orientation")

    def test_a_second_exif_segment_cannot_hide_a_turn(self):
        both = insert(BASE, exif(orientation=1), exif(orientation=6))
        self.assertRegex(lib.needs_helper(both), "orientation")

    def test_a_colour_profile_that_is_not_pinned_goes_to_the_helper(self):
        other = insert(BASE, icc(PROFILE[:-1] + b"7"))
        self.assertRegex(lib.needs_helper(other), "colour profile")

    def test_too_many_pixels_go_to_the_helper(self):
        self.assertIsNone(lib.needs_helper(resized(BASE, 2000, 2000)))
        self.assertRegex(lib.needs_helper(resized(BASE, 2001, 100)), "2001")

    def test_too_many_bytes_go_to_the_helper(self):
        self.assertIsNone(lib.needs_helper(padded(BASE, lib.MAX_BYTES)))
        self.assertRegex(lib.needs_helper(padded(BASE, lib.MAX_BYTES + 1)), "3 MB")

    def test_a_file_only_too_large_through_what_the_cut_removes_needs_no_helper(self):
        # 3 MB of image data is the limit; a large Exif block on top of less is simply cut.
        heavy = insert(BASE, *[seg(0xE1, b"Exif\x00\x00MM\x00*\x00\x00\x00\x08\x00\x00"
                                         + b"\x00" * 65000)] * 50)
        self.assertGreater(len(heavy), lib.MAX_BYTES)
        self.assertIsNone(lib.needs_helper(heavy))
        self.assertEqual(lib.cut(heavy), BASE)

    def test_what_is_not_a_plain_jpeg_goes_to_the_helper(self):
        at = BASE.index(b"\xff\xc0")
        cases = {
            "a PNG": (png(4, 3), "not a JPEG"),
            "an arithmetic-coded JPEG": (BASE[:at + 1] + b"\xc9" + BASE[at + 2:], "kind of JPEG"),
            "padding": (insert(BASE, b"\xff\xff"), "padding"),
            "text": (b"just some text", "not a JPEG"),
        }
        for label, (data, named) in cases.items():
            with self.subTest(label):
                self.assertRegex(lib.needs_helper(data), named)

    def test_an_empty_or_a_damaged_file_is_refused_outright(self):
        self.assertRegex(refusal(self, lib.needs_helper, b""), "empty")
        self.assertRegex(refusal(self, lib.needs_helper, BASE[:-2]), "cut short")
        self.assertRegex(refusal(self, lib.needs_helper, BASE[:300]), "cut short")


# ---- the stored name ----------------------------------------------------------------------

class NameTests(unittest.TestCase):
    def test_the_name_is_the_first_16_hex_characters_of_the_sha256(self):
        self.assertEqual(lib.stored_name(BASE), hashlib.sha256(BASE).hexdigest()[:16] + ".jpg")
        self.assertEqual(lib.stored_name(b"abc"), "ba7816bf8f01cfea.jpg")

    def test_the_same_bytes_get_the_same_name_and_one_changed_byte_another(self):
        self.assertEqual(lib.stored_name(BASE), lib.stored_name(bytes(bytearray(BASE))))
        changed = BASE[:400] + bytes([BASE[400] ^ 1]) + BASE[401:]
        self.assertNotEqual(lib.stored_name(BASE), lib.stored_name(changed))

    def test_a_file_matches_the_name_its_content_gives_and_no_other(self):
        path = "gym-0766/" + lib.stored_name(BASE)
        self.assertTrue(lib.matches_name(BASE, path))
        self.assertFalse(lib.matches_name(BASE + b"x", path))
        self.assertFalse(lib.matches_name(BASE, "gym-0766/0123456789abcdef.jpg"))

    def test_the_names_shape(self):
        self.assertTrue(lib.NAME_RE.fullmatch(lib.stored_name(BASE)))
        self.assertTrue(lib.NAME_RE.fullmatch("0123456789abcdef.jpg"))
        for bad in ("0123456789ABCDEF.jpg", "0123456789abcdef.JPG", "0123456789abcde.jpg",
                    "0123456789abcdef0.jpg", "0123456789abcdef.jpeg", "0123456789abcdef.jpg\n",
                    "0123456789abcdeg.jpg", "٠123456789abcdef.jpg", "board.jpg", ""):
            with self.subTest(bad=bad):
                self.assertIsNone(lib.NAME_RE.fullmatch(bad))

    def test_the_object_path_is_the_gym_id_then_the_name(self):
        self.assertEqual(lib.object_path("gym-0766", "0123456789abcdef.jpg"),
                         "gym-0766/0123456789abcdef.jpg")
        self.assertEqual(lib.object_path("gym-12345", lib.stored_name(BASE)),
                         "gym-12345/" + lib.stored_name(BASE))

    def test_the_object_path_refuses_a_bad_gym_id_or_name(self):
        for gym_id, name in (("gym-1", "0123456789abcdef.jpg"), ("../gym-0001", "0123456789abcdef.jpg"),
                             ("gym-0001/x", "0123456789abcdef.jpg"), ("gym-0001", "board.jpg"),
                             ("gym-0001", "../0123456789abcdef.jpg"), (None, "0123456789abcdef.jpg"),
                             ("gym-0001", None), ("gym-0001\n", "0123456789abcdef.jpg")):
            with self.subTest(gym_id=gym_id, name=name):
                self.assertRaises(ValueError, lib.object_path, gym_id, name)

    def test_the_limits(self):
        self.assertEqual(lib.BUCKET, "gym-photos")
        self.assertEqual(lib.MAX_BYTES, 3145728)
        self.assertEqual(lib.MIME_TYPE, "image/jpeg")
        self.assertEqual(lib.MAX_SIDE, 2000)
        self.assertEqual(lib.CACHE_SECONDS, 3600)

    def test_the_limits_and_the_row_rules_are_the_migrations_own(self):
        """`supabase/migrations/0021_gym_photos.sql` sets the bucket's limits and the table's
        checks; this module holds a copy of each. A slip in either copy must fail here."""
        sql = (_SCRIPTS.parent / "supabase" / "migrations" / "0021_gym_photos.sql").read_text(encoding="utf-8")
        bucket = re.search(r"values \('([a-z-]+)', '([a-z-]+)', true, (\d+), array\['([a-z/]+)'\]\)", sql)
        self.assertIsNotNone(bucket, "the bucket's insert was not found in the migration")
        self.assertEqual(bucket.groups(), (lib.BUCKET, lib.BUCKET, str(lib.MAX_BYTES), lib.MIME_TYPE))
        # the stored name
        (name_rule,) = re.findall(r"substr\(path, length\(gym_id\) \+ 2\) ~ '\^(.+)\$'", sql)
        self.assertEqual(name_rule, lib.NAME_RE.pattern)
        # what counts as blank: the characters the table's checks call space are the ones
        # `str.isspace()` does
        classes = re.findall(r"~ '\[\^((?:\\u[0-9a-f]{4}-?)+)\]'", sql)
        self.assertEqual(len(classes), 2, "the alt and credit checks")
        for space_class in classes:
            spaces = set()
            for first, last in re.findall(r"\\u([0-9a-f]{4})(?:-\\u([0-9a-f]{4}))?", space_class):
                spaces.update(range(int(first, 16), int(last or first, 16) + 1))
            self.assertEqual(spaces, {code for code in range(0x110000) if chr(code).isspace()})


# ---- one row of the gym_photos table ------------------------------------------------------

def row(**over):
    return {"gym_id": "gym-0766", "path": "gym-0766/0123456789abcdef.jpg",
            "alt": "The MoonBoard at the back of the hall", "credit": None, "position": 0, **over}


class CheckRowTests(unittest.TestCase):
    def test_a_good_row_has_no_problem(self):
        self.assertEqual(lib.check_row(row()), [])
        self.assertEqual(lib.check_row(row(credit="A. Climber", position=3)), [])
        self.assertEqual(lib.check_row(row(gym_id="gym-12345", path="gym-12345/0123456789abcdef.jpg")), [])
        self.assertEqual(lib.check_row(row(position=-1)), [])

    def test_each_broken_rule_is_one_problem_that_names_the_column(self):
        cases = {
            "gym_id": [{"gym_id": "gym-766", "path": "gym-766/0123456789abcdef.jpg"},
                       {"gym_id": "Gym-0766", "path": "Gym-0766/0123456789abcdef.jpg"},
                       {"gym_id": "gym-0766\n", "path": "gym-0766\n/0123456789abcdef.jpg"},
                       {"gym_id": "gym-٠٧٦٦", "path": "gym-٠٧٦٦/0123456789abcdef.jpg"}],
            "path": [{"path": "gym-0001/0123456789abcdef.jpg"},   # another gym's folder
                     {"path": "gym-0766/0123456789ABCDEF.jpg"},   # upper case
                     {"path": "gym-0766/board.jpg"},
                     {"path": "gym-0766/0123456789abcdef.jpg\n"},
                     {"path": "gym-0766/sub/0123456789abcdef.jpg"},
                     {"path": "/gym-0766/0123456789abcdef.jpg"},
                     {"path": "0123456789abcdef.jpg"},
                     {"path": None},
                     {"path": 7}],
            "alt": [{"alt": ""}, {"alt": "   "}, {"alt": "\u00a0\u2003\t"}, {"alt": None}, {"alt": 7}],
            "credit": [{"credit": ""}, {"credit": " \n"}, {"credit": "\u3000"}, {"credit": 7}],
            "position": [{"position": None}, {"position": "1"}, {"position": 1.0}, {"position": True}],
        }
        for column, breaks in cases.items():
            for over in breaks:
                with self.subTest(over=over):
                    problems = lib.check_row(row(**over))
                    self.assertEqual(len(problems), 1, problems)
                    self.assertIn(column, problems[0])

    def test_a_gym_id_that_is_not_text_is_named(self):
        for gym_id in (None, 766):
            with self.subTest(gym_id=gym_id):
                self.assertTrue(any("gym_id" in p for p in lib.check_row(row(gym_id=gym_id))))

    def test_a_missing_column_is_a_problem(self):
        for column in ("gym_id", "path", "alt", "position"):
            with self.subTest(column=column):
                short = row()
                del short[column]
                self.assertTrue(any(column in p for p in lib.check_row(short)))

    def test_blank_means_what_python_calls_space(self):
        # The table's check is written from the same list of characters (migration 0020).
        self.assertEqual(lib.check_row(row(alt="\u200b")), [])  # a zero-width space is not space
        self.assertEqual(len(lib.check_row(row(alt="\u1680\u2028\u2029\u202f\u205f\x1c\x85"))), 1)

    def test_every_problem_is_reported_at_once(self):
        self.assertEqual(len(lib.check_row({"gym_id": "x", "path": "y", "alt": "", "credit": "",
                                            "position": "0"})), 5)


# ---- preparing a file ---------------------------------------------------------------------

class _Folder(unittest.TestCase):
    """A test with its own folder for input files, and its own empty temporary folder that
    the module's temporary files would land in."""

    def setUp(self):
        self.folder = tempfile.mkdtemp(prefix="gym-photo-test-")
        self.addCleanup(shutil.rmtree, self.folder, True)
        self.scratch = os.path.join(self.folder, "tmp")
        os.mkdir(self.scratch)
        patcher = mock.patch.object(tempfile, "tempdir", self.scratch)
        patcher.start()
        self.addCleanup(patcher.stop)

    def write(self, name, data):
        path = os.path.join(self.folder, name)
        with open(path, "wb") as handle:
            handle.write(data)
        return path


class PrepareTests(_Folder):
    def test_a_clean_file_is_returned_as_is(self):
        prepared = lib.prepare(self.write("board.jpg", BASE))
        self.assertEqual(prepared.data, BASE)
        self.assertEqual((prepared.width, prepared.height, prepared.size), (48, 32, len(BASE)))
        self.assertEqual(prepared.how, lib.AS_IS)
        self.assertIsNone(prepared.reason)

    def test_a_path_object_is_accepted(self):
        self.assertEqual(lib.prepare(pathlib.Path(self.write("board.jpg", BASE))).data, BASE)

    def test_a_file_with_exif_is_cut(self):
        prepared = lib.prepare(self.write("board.jpg", insert(BASE, exif(orientation=1, gps=True))))
        self.assertEqual(prepared.data, BASE)
        self.assertEqual(prepared.how, lib.CUT)
        self.assertEqual(lib.stored_name(prepared.data), lib.stored_name(BASE))

    def test_preparing_the_prepared_copy_again_changes_nothing(self):
        first = lib.prepare(self.write("board.jpg", CARRIERS["everything at once"][1]))
        again = lib.prepare(self.write("copy.jpg", first.data))
        self.assertEqual(again.how, lib.AS_IS)
        self.assertEqual(again.data, first.data)

    def test_an_empty_file_is_refused_outright(self):
        with mock.patch.object(lib.subprocess, "run") as run:
            self.assertRegex(refusal(self, lib.prepare, self.write("board.jpg", b"")), "empty")
        run.assert_not_called()

    def test_a_damaged_file_is_refused_and_not_sent_to_the_helper(self):
        with mock.patch.object(lib.subprocess, "run") as run:
            self.assertRegex(refusal(self, lib.prepare, self.write("board.jpg", BASE[:-2])), "cut short")
        run.assert_not_called()

    def test_a_file_that_cannot_be_read_is_refused(self):
        self.assertRaises(lib.PhotoRefused, lib.prepare, os.path.join(self.folder, "missing.jpg"))
        self.assertRaises(lib.PhotoRefused, lib.prepare, self.folder)

    def test_off_macos_a_file_that_needs_the_helper_is_refused_and_nothing_is_written(self):
        path = self.write("board.png", png(4, 3))
        with mock.patch.object(lib, "_on_macos", lambda: False), \
                mock.patch.object(lib.subprocess, "run") as run:
            reason = refusal(self, lib.prepare, path)
        self.assertRegex(reason, "not a JPEG")
        self.assertRegex(reason, "macOS helper")
        self.assertRegex(reason, "not a Mac")
        run.assert_not_called()
        self.assertEqual(os.listdir(self.scratch), [])
        self.assertEqual(sorted(os.listdir(self.folder)), ["board.png", "tmp"])

    def test_without_the_helper_a_file_that_needs_it_is_refused_and_nothing_is_written(self):
        path = self.write("board.jpg", insert(BASE, exif(orientation=6)))
        missing = os.path.join(self.folder, "no-such-file")
        for name in ("SWIFT", "HELPER"):
            with self.subTest(name=name), mock.patch.object(lib, "_on_macos", lambda: True), \
                    mock.patch.object(lib, name, missing), \
                    mock.patch.object(lib.subprocess, "run") as run:
                reason = refusal(self, lib.prepare, path)
                self.assertRegex(reason, "orientation")
                self.assertRegex(reason, "no-such-file is missing")
                run.assert_not_called()
                self.assertEqual(os.listdir(self.scratch), [])
                self.assertEqual(sorted(os.listdir(self.folder)), ["board.jpg", "tmp"])

    def test_off_macos_a_file_the_cut_can_clean_is_still_prepared(self):
        with mock.patch.object(lib, "_on_macos", lambda: False):
            self.assertEqual(lib.prepare(self.write("board.jpg", insert(BASE, XMP))).data, BASE)


# A stand-in for the helper, run by this Python in place of /usr/bin/swift. It notes how it
# was called (its arguments, its whole environment, its folder), then answers as the file
# `mode` next to it says: it copies the file `answer` to the output path, fails, or writes
# nothing.
_STAND_IN = r'''
import json, os, shutil, sys
here = os.path.dirname(os.path.abspath(__file__))
with open(os.path.join(here, "calls.jsonl"), "a") as log:
    log.write(json.dumps({"argv": sys.argv[1:], "env": dict(os.environ), "cwd": os.getcwd()}) + "\n")
mode = open(os.path.join(here, "mode")).read()
if mode == "fail":
    sys.stderr.write("some noise\ngym_photo_prepare: cannot read the input as an image\n")
    sys.exit(1)
if mode == "answer":
    shutil.copyfile(os.path.join(here, "answer"), sys.argv[2])
'''


class StandInHelperTests(_Folder):
    """How the module runs the helper, shown with a stand-in program so it runs anywhere."""

    def setUp(self):
        super().setUp()
        self.helper_folder = os.path.join(self.folder, "helper")
        os.mkdir(self.helper_folder)
        helper = os.path.join(self.helper_folder, "stand_in.py")
        with open(helper, "w") as handle:
            handle.write(_STAND_IN)
        for patcher in (mock.patch.object(lib, "_on_macos", lambda: True),
                        mock.patch.object(lib, "SWIFT", sys.executable),
                        mock.patch.object(lib, "HELPER", helper)):
            patcher.start()
            self.addCleanup(patcher.stop)
        self.answer(BASE)

    def answer(self, data=None, mode="answer"):
        with open(os.path.join(self.helper_folder, "mode"), "w") as handle:
            handle.write(mode)
        if data is not None:
            with open(os.path.join(self.helper_folder, "answer"), "wb") as handle:
                handle.write(data)

    def calls(self):
        with open(os.path.join(self.helper_folder, "calls.jsonl")) as handle:
            return [json.loads(line) for line in handle]

    def test_the_helpers_copy_is_cut_checked_and_returned(self):
        self.answer(insert(BASE, exif(orientation=1), PHOTOSHOP_IPTC))  # as ImageIO writes it
        path = self.write("board.png", png(4, 3))
        prepared = lib.prepare(path)
        self.assertEqual(prepared.data, BASE)
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertRegex(prepared.reason, "not a JPEG")
        self.assertEqual((prepared.width, prepared.height, prepared.size), (48, 32, len(BASE)))
        (call,) = self.calls()
        self.assertEqual(call["argv"][0], path)
        self.assertEqual(len(call["argv"]), 3)
        # The helper's working files are gone again, and nothing sits next to the input.
        self.assertEqual(os.listdir(self.scratch), [])
        self.assertEqual(sorted(os.listdir(self.folder)), ["board.png", "helper", "tmp"])

    def test_the_helper_gets_absolute_paths_and_a_private_output_folder(self):
        path = self.write("board.png", png(4, 3))
        old = os.getcwd()
        os.chdir(self.folder)
        self.addCleanup(os.chdir, old)
        lib.prepare("board.png")
        (call,) = self.calls()
        source, output, quality = call["argv"]
        self.assertEqual(os.path.realpath(source), os.path.realpath(path))
        self.assertTrue(os.path.isabs(source))
        self.assertTrue(os.path.isabs(output))
        self.assertEqual(os.path.realpath(os.path.dirname(os.path.dirname(output))),
                         os.path.realpath(self.scratch))
        self.assertTrue(0.1 <= float(quality) <= 1.0)

    def test_the_helpers_environment_holds_no_supabase_variable(self):
        secrets = {"SUPABASE_URL": "https://example.supabase.co",
                   "SUPABASE_SERVICE_ROLE_KEY": "service-role-secret",
                   "SUPABASE_ANON_KEY": "anon", "SUPABASE_DB_URL": "postgres://secret",
                   "GYM_BACKUP_TOKEN": "another-secret"}
        with mock.patch.dict(os.environ, secrets):
            lib.prepare(self.write("board.png", png(4, 3)))
        (call,) = self.calls()
        self.assertEqual([name for name in call["env"] if "SUPABASE" in name.upper()], [])
        self.assertNotIn("GYM_BACKUP_TOKEN", call["env"])
        for value in secrets.values():
            self.assertNotIn(value, json.dumps(call))
        self.assertEqual(call["env"]["PATH"], "/usr/bin:/bin")

    def test_the_helper_is_run_from_an_argument_list_by_absolute_path(self):
        path = self.write("a board; rm -rf $HOME 'x'.png", png(4, 3))
        with mock.patch.object(lib.subprocess, "run", wraps=subprocess.run) as run:
            lib.prepare(path)
        (args, kwargs), = run.call_args_list
        command = args[0]
        self.assertIsInstance(command, list)
        self.assertEqual(command[:2], [lib.SWIFT, lib.HELPER])
        self.assertTrue(os.path.isabs(command[0]) and os.path.isabs(command[1]))
        self.assertFalse(kwargs.get("shell", False))
        self.assertGreater(kwargs["timeout"], 0)
        self.assertEqual(self.calls()[0]["argv"][0], path)  # the odd name arrived whole

    def test_the_real_helper_paths_are_absolute(self):
        self.assertEqual(_REAL_SWIFT, "/usr/bin/swift")
        self.assertTrue(os.path.isabs(_REAL_HELPER))
        self.assertEqual(os.path.basename(_REAL_HELPER), "gym_photo_prepare.swift")
        self.assertTrue(os.path.isfile(_REAL_HELPER))

    def test_the_real_helper_has_the_same_pixel_limit(self):
        source = pathlib.Path(_REAL_HELPER).read_text()
        self.assertIn(f"\nlet maxSide = {lib.MAX_SIDE}\n", source)

    def test_a_helper_that_fails_refuses_the_file_with_its_last_line(self):
        self.answer(mode="fail")
        reason = refusal(self, lib.prepare, self.write("board.png", png(4, 3)))
        self.assertRegex(reason, "cannot read the input as an image")
        self.assertNotIn("some noise", reason)
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_helper_that_writes_nothing_refuses_the_file(self):
        self.answer(mode="nothing")
        self.assertRegex(refusal(self, lib.prepare, self.write("board.png", png(4, 3))), "wrote no file")

    def test_a_helper_that_takes_too_long_refuses_the_file(self):
        timeout = subprocess.TimeoutExpired(cmd="swift", timeout=1)
        with mock.patch.object(lib.subprocess, "run", side_effect=timeout):
            reason = refusal(self, lib.prepare, self.write("board.png", png(4, 3)))
        self.assertRegex(reason, "took longer than")
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_helper_that_cannot_be_started_refuses_the_file(self):
        with mock.patch.object(lib.subprocess, "run", side_effect=OSError("exec format error")):
            self.assertRegex(refusal(self, lib.prepare, self.write("board.png", png(4, 3))),
                             "could not be started")

    def test_a_copy_over_the_size_limit_is_made_again_at_a_lower_quality_then_refused(self):
        self.answer(padded(BASE, lib.MAX_BYTES + 1))
        reason = refusal(self, lib.prepare, self.write("board.png", png(4, 3)))
        self.assertRegex(reason, "3 MB")
        qualities = [float(call["argv"][2]) for call in self.calls()]
        self.assertEqual(qualities, list(lib.HELPER_QUALITIES))
        self.assertEqual(qualities, sorted(qualities, reverse=True))
        self.assertGreater(len(qualities), 1)
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_copy_that_is_not_clean_after_the_cut_is_refused(self):
        cases = {
            "not a JPEG": png(4, 3),
            "too many pixels": resized(BASE, 2001, 1500),
            "still turned": insert(BASE, exif(orientation=6)),
            "an unknown colour profile": insert(BASE, icc(PROFILE[:-1] + b"7")),
            "cut short": BASE[:-2],
        }
        for label, answer in cases.items():
            with self.subTest(label):
                self.answer(answer)
                reason = refusal(self, lib.prepare, self.write("board.png", png(4, 3)))
                self.assertRegex(reason, "helper")


_REAL_SWIFT = lib.SWIFT
_REAL_HELPER = lib.HELPER
_NO_HELPER = None
if sys.platform != "darwin":
    _NO_HELPER = "not macOS: the tests that run scripts/gym_photo_prepare.swift are skipped"
elif not os.path.isfile(_REAL_SWIFT):
    _NO_HELPER = f"{_REAL_SWIFT} is missing: the tests that run scripts/gym_photo_prepare.swift are skipped"


def _sips(data, kind):
    """`data`, a picture, written again by macOS's `sips` as a `kind` ("bmp", "jpeg") of the
    same size in pixels."""
    with tempfile.TemporaryDirectory() as folder:
        source, target = os.path.join(folder, "in"), os.path.join(folder, "out")
        with open(source, "wb") as handle:
            handle.write(data)
        subprocess.run([SIPS, "-s", "format", kind, source, "--out", target], check=True,
                       capture_output=True, timeout=60)
        with open(target, "rb") as handle:
            return handle.read()


def _pixels(jpeg):
    """A function giving the (red, green, blue) of the pixel at (x, y), counted from the top
    left, of a JPEG decoded by macOS (as a BMP, which is plain to read)."""
    bmp = _sips(jpeg, "bmp")
    start, = struct.unpack("<I", bmp[10:14])
    width, height, _, bits = struct.unpack("<iiHH", bmp[18:30])
    step = bits // 8
    stride = (width * step + 3) // 4 * 4

    def at(x, y):
        line = y if height < 0 else height - 1 - y  # a BMP's rows usually run bottom to top
        blue, green, red = bmp[start + line * stride + x * step:][:3]
        return red, green, blue

    return at


class RealHelperTests(_Folder):
    """The real helper, run by /usr/bin/swift. On a Mac these run; elsewhere they are skipped
    and the reason is printed."""

    @classmethod
    def setUpClass(cls):
        if _NO_HELPER:
            print(f"\nSKIPPED: {_NO_HELPER}", file=sys.stderr)
            raise unittest.SkipTest(_NO_HELPER)

    def assert_red(self, pixel):
        red, green, blue = pixel
        self.assertTrue(red > 200 and green < 60 and blue < 60, pixel)

    def assert_grey(self, pixel):
        self.assertTrue(all(200 < part < 250 for part in pixel), pixel)

    def test_the_fixture_has_its_red_quarter_at_the_top_left(self):
        at = _pixels(QUADRANT)
        self.assert_red(at(40, 25))
        self.assert_grey(at(280, 25))
        self.assert_grey(at(40, 175))
        self.assert_grey(at(280, 175))

    def test_a_turned_photo_with_gps_and_a_thumbnail_comes_back_upright_at_full_size(self):
        # Orientation 6: the stored picture is 320 x 200 and is shown turned a quarter clockwise,
        # so upright it is 200 x 320 and its stored top-left quarter (red) sits at the top right.
        # The embedded thumbnail is another, smaller picture (48 x 32).
        turned = insert(QUADRANT, exif(orientation=6, gps=True, thumbnail=BASE), XMP, COMMENT)
        self.assertRegex(lib.needs_helper(turned), "orientation")
        prepared = lib.prepare(self.write("turned.jpg", turned))
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertRegex(prepared.reason, "orientation")
        # Full size and swapped: not the thumbnail (which would be 32 x 48), not 320 x 200.
        self.assertEqual((prepared.width, prepared.height), (200, 320))
        info = lib.check_clean(prepared.data)
        self.assertEqual((info.width, info.height, info.size),
                         (prepared.width, prepared.height, len(prepared.data)))
        self.assertLessEqual(max(info.width, info.height), lib.MAX_SIDE)
        self.assertEqual(prepared.size, len(prepared.data))
        for carrier in (b"Exif", b"xmpmeta", b"Photoshop", b"Example Street"):
            self.assertNotIn(carrier, prepared.data)
        self.assertIsNone(lib.needs_helper(prepared.data))
        at = _pixels(prepared.data)
        self.assert_red(at(160, 40))    # top right
        self.assert_grey(at(40, 40))    # top left
        self.assert_grey(at(40, 280))   # bottom left
        self.assert_grey(at(160, 280))  # bottom right
        self.assertEqual(os.listdir(self.scratch), [])

    def test_a_large_turned_photo_is_made_from_the_whole_picture_not_from_its_preview(self):
        # As a phone writes it: 2400 x 1500 stored, turned by its tag, with a place and a
        # 160 x 100 preview, here of another picture (a ramp with no red in it). Asked for a
        # smaller copy of such a file, ImageIO hands back the preview unless it is told to
        # always start from the picture, which the helper does.
        whole = lib.cut(_sips(png(2400, 1500, red_quarter=True), "jpeg"))
        self.assertEqual(whole[2:AFTER_JFIF][4:9], b"JFIF\x00")
        self.assertRegex(lib.needs_helper(whole), "2400 x 1500")
        preview = lib.prepare(self.write("preview.png", png(160, 100))).data
        self.assertEqual(lib.check_clean(preview)[:2], (160, 100))
        turned = insert(whole, exif(orientation=6, gps=True, thumbnail=preview))
        prepared = lib.prepare(self.write("turned.jpg", turned))
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertEqual((prepared.width, prepared.height), (1250, 2000))
        lib.check_clean(prepared.data)
        self.assertNotIn(b"Exif", prepared.data)
        at = _pixels(prepared.data)
        self.assert_red(at(940, 500))     # top right
        self.assert_grey(at(310, 500))    # top left
        self.assert_grey(at(310, 1500))   # bottom left
        self.assert_grey(at(940, 1500))   # bottom right

    def test_every_other_turn_comes_back_upright_too(self):
        # Where the stored top-left quarter ends up, as (right half?, bottom half?), and whether
        # the sides swap.
        turns = {3: (True, True, False), 8: (False, True, True)}
        for orientation, (right, bottom, swapped) in turns.items():
            with self.subTest(orientation=orientation):
                prepared = lib.prepare(self.write(f"turn-{orientation}.jpg",
                                                  insert(QUADRANT, exif(orientation=orientation))))
                width, height = (200, 320) if swapped else (320, 200)
                self.assertEqual((prepared.width, prepared.height), (width, height))
                at = _pixels(prepared.data)
                x = width * 3 // 4 if right else width // 4
                y = height * 3 // 4 if bottom else height // 4
                self.assert_red(at(x, y))
                self.assert_grey(at(width - 1 - x, height - 1 - y))

    def test_a_large_png_comes_back_as_a_jpeg_of_2000_pixels(self):
        prepared = lib.prepare(self.write("board.png", png(2400, 1800)))
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertEqual((prepared.width, prepared.height), (2000, 1500))
        self.assertTrue(prepared.data.startswith(b"\xff\xd8\xff"))
        lib.check_clean(prepared.data)

    def test_an_iphone_heic_comes_back_as_a_jpeg(self):
        heic = _sips(png(300, 200, red_quarter=True), "heic")
        self.assertIn(b"ftypheic", heic[:16])
        prepared = lib.prepare(self.write("IMG_0001.HEIC", heic))
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertRegex(prepared.reason, "not a JPEG")
        self.assertEqual((prepared.width, prepared.height), (300, 200))
        lib.check_clean(prepared.data)
        at = _pixels(prepared.data)
        self.assert_red(at(75, 50))
        self.assert_grey(at(225, 150))

    def test_a_small_picture_is_not_scaled_up(self):
        prepared = lib.prepare(self.write("board.png", png(40, 30)))
        self.assertEqual((prepared.width, prepared.height), (40, 30))
        lib.check_clean(prepared.data)

    def test_an_unknown_colour_profile_is_re_made_into_a_clean_file(self):
        # The pinned profile with one letter of its copyright line changed: still a working
        # profile, no longer the pinned one.
        at = PROFILE.index("Google".encode("utf-16-be"))
        other = PROFILE[:at + 1] + b"g" + PROFILE[at + 2:]
        prepared = lib.prepare(self.write("board.jpg", insert(QUADRANT, icc(other))))
        self.assertEqual(prepared.how, lib.REMADE)
        self.assertRegex(prepared.reason, "colour profile")
        self.assertEqual((prepared.width, prepared.height), (320, 200))
        lib.check_clean(prepared.data)
        self.assert_red(_pixels(prepared.data)(40, 25))

    def test_the_prepared_copy_needs_no_second_preparing(self):
        first = lib.prepare(self.write("board.png", png(300, 200)))
        again = lib.prepare(self.write("copy.jpg", first.data))
        self.assertEqual(again.how, lib.AS_IS)
        self.assertEqual(again.data, first.data)
        self.assertEqual(lib.stored_name(again.data), lib.stored_name(first.data))

    def test_a_file_the_helper_cannot_read_is_refused(self):
        reason = refusal(self, lib.prepare, self.write("notes.txt", b"just some text"))
        self.assertRegex(reason, "not a JPEG")
        self.assertRegex(reason, "cannot read the input as an image")
        self.assertEqual(os.listdir(self.scratch), [])

    def test_the_helper_refuses_a_bad_quality_and_writes_nothing(self):
        source = self.write("board.png", png(40, 30))
        target = os.path.join(self.folder, "out.jpg")
        for quality in ("2", "0", "high"):
            with self.subTest(quality=quality):
                done = subprocess.run([_REAL_SWIFT, _REAL_HELPER, source, target, quality],
                                      capture_output=True, text=True, timeout=120)
                self.assertNotEqual(done.returncode, 0)
                self.assertEqual(len(done.stderr.strip().splitlines()), 1)
                self.assertFalse(os.path.exists(target))


if __name__ == "__main__":
    unittest.main()
