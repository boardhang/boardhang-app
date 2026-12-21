"""The rules for a gym photo file: what a file may hold before it is uploaded, the cut that
removes everything else, the helper that re-makes a file the cut cannot make clean, the name a
file is stored under, and the checks for one row of the `gym_photos` table.

A photo off a phone carries more than the picture: where and when it was taken, the camera, a
small preview, sometimes a caption or an editing history. None of that may reach the public
bucket. So the check works from a list of what a file MAY hold, not from a list of what is
known to be bad. A clean file is:

  - a JPEG (the baseline or progressive kind every browser shows, 8 bits, grey or colour),
  - at most `MAX_SIDE` pixels on its long side and at most `MAX_BYTES` bytes,
  - made only of the segments a JPEG needs to be decoded (see `_STRUCTURAL`), a JFIF header
    without a thumbnail, an Adobe colour segment, and a colour profile that is on the pinned
    list (`PINNED_PROFILES`),
  - with no byte after its end marker.

`check_clean` is that check. It walks the whole file, every scan up to the end marker, so a
segment tucked between two scans of a progressive JPEG is seen too. It works on segments and
does not decode the picture: bytes someone hid on purpose inside a table or the image data
are not seen. No camera or editor writes anything there, so this is no route for a photo's
place, date or device.

`cut` removes every other segment and any bytes after the end marker, and touches nothing
else. It does not re-encode: the image data comes out byte for byte as it went in.

Two things cannot be cut, because the picture would look different afterwards: an orientation
tag that turns the picture (cut it and the photo lies on its side) and a colour profile that
is not pinned (cut it and the colours shift). Such a file, and one that is not a JPEG, has too
many pixels or is too large, is re-made by scripts/gym_photo_prepare.swift, a small macOS
helper. `prepare` chooses the path, and whatever path it took, the result passes
`check_clean` last or the file is refused.

Standard library only (the scripts have no requirements file). `PhotoRefused` carries a plain
reason, written to follow a file's name: "board.jpg: it is not a JPEG".
"""
import collections
import hashlib
import os
import re
import struct
import subprocess
import sys
import tempfile

# The Storage bucket the photos live in. The migration that makes the bucket sets the same
# size limit and file type on it; a test holds the two to each other.
BUCKET = "gym-photos"
MAX_BYTES = 3 * 1024 * 1024
MIME_TYPE = "image/jpeg"
# The longest side of a stored photo, in pixels. scripts/gym_photo_prepare.swift has the same
# number.
MAX_SIDE = 2000
# How long a browser or a cache may keep a stored file, in seconds. On Supabase's free plan a
# deleted file can keep answering for this long, so it is one hour, not a year.
CACHE_SECONDS = 3600

# The colour profiles a clean file may carry, by the SHA-256 of the profile's bytes (the
# pieces of its APP2 segments joined). A profile can hold a device's name or a private note,
# so only known ones pass; a file with any other profile is re-made in sRGB by the helper.
# The helper itself writes no profile (ImageIO leaves an sRGB picture untagged, checked on
# macOS 26.6), and a browser shows a JPEG without a profile as sRGB, so its entry is absent.
PINNED_PROFILES = {
    # The compact sRGB profile named "sRGB", 456 bytes, copyright "Google Inc. 2016": the one
    # profile that eight of the ten photos on the site in December 2026 carried.
    "12afb4d9953adee0607d347daee5b78b18d6b3cab2d572b88970703f5edb37bc": "sRGB (Google Inc. 2016)",
}

# A stored file's name: the first 16 hex characters of the SHA-256 of its bytes, lower case,
# then ".jpg". Use `fullmatch`: `match` would let a trailing newline through.
NAME_RE = re.compile(r"[0-9a-f]{16}\.jpg")
# A gym's id as the `gyms` table has it. `[0-9]`, not `\d`, which also takes other scripts'
# digits.
GYM_ID_RE = re.compile(r"gym-[0-9]{4,}")

# How `prepare` made a file clean.
AS_IS = "as is"      # it was clean already: the bytes are the file's own
CUT = "cut"          # segments or trailing bytes were removed, the image data is untouched
REMADE = "re-made"   # the macOS helper decoded it and wrote a new JPEG

# The helper and the program that runs it, both by absolute path. `/usr/bin/swift` is the
# launcher macOS has once Xcode or its command line tools are installed.
SWIFT = "/usr/bin/swift"
HELPER = os.path.join(os.path.dirname(os.path.abspath(__file__)), "gym_photo_prepare.swift")
# The JPEG qualities the helper is asked for, in turn, until its copy fits `MAX_BYTES`. A
# photo of 2000 pixels fits at the first one; the others are for the rare picture that is all
# fine detail.
HELPER_QUALITIES = (0.85, 0.7, 0.55)
# The longest one run of the helper may take, in seconds. A run takes about one.
HELPER_SECONDS = 120
# The helper's whole environment: a fixed PATH and, when set, these names from ours. Nothing
# else is handed over, so no Supabase address or key and no other secret reaches a program
# that only turns one picture into another.
_HELPER_PATH = "/usr/bin:/bin"
_HELPER_ENV = ("HOME", "TMPDIR", "DEVELOPER_DIR")


class PhotoRefused(Exception):
    """A file that may not be uploaded. `reason` says why in plain words."""

    def __init__(self, reason):
        super().__init__(reason)
        self.reason = reason


class _Remake(PhotoRefused):
    """A file the cut cannot make clean and the helper may be able to: `needs_helper` returns
    its reason, and `check_clean` and `cut` refuse with it. A damaged file is a plain
    `PhotoRefused` and is never sent to the helper, which would hand back half a picture."""


# What `check_clean` returns: the picture's size in pixels and the file's in bytes.
PhotoInfo = collections.namedtuple("PhotoInfo", "width height size")
# What `prepare` returns: the clean bytes, their size in pixels and bytes, how they were made
# (`AS_IS`, `CUT` or `REMADE`) and, for a re-made file, why the cut was not enough.
Prepared = collections.namedtuple("Prepared", "data width height size how reason")

# ---- reading a JPEG -----------------------------------------------------------------------
#
# A JPEG is a start marker, a run of segments, and an end marker. A segment is FF, a marker
# byte, two bytes of length (which count themselves) and its payload. A scan segment is
# followed by the image data, which runs up to the next marker.

_START = b"\xff\xd8"
_END = b"\xff\xd9"
_END_MARKER = 0xD9
# The frame header: baseline, extended and progressive, all Huffman-coded. They are the kinds
# every browser shows.
_FRAMES = (0xC0, 0xC1, 0xC2)
# The other frame headers the standard has (lossless, hierarchical, arithmetic-coded). A file
# with one is sent to the helper.
_OTHER_FRAMES = (0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF)
_HUFFMAN_TABLES = 0xC4
_QUANT_TABLES = 0xDB
_RESTART_INTERVAL = 0xDD
_SCAN = 0xDA
_COMMENT = 0xFE
_APP0, _APP1, _APP2, _APP11, _APP13, _APP14, _APP15 = 0xE0, 0xE1, 0xE2, 0xEB, 0xED, 0xEE, 0xEF
# The segments a JPEG needs to be decoded, and the only ones besides the three named in the
# module's opening that a clean file holds: the frame header, the two kinds of table, the
# restart interval and the scans. (The start and end markers and the restart markers inside
# the image data have no length and are handled where they occur.) The standard's other
# structural markers are left out on purpose, because no photo here needs them: arithmetic
# conditioning (CC), the number-of-lines segment (DC), the hierarchical ones (DE, DF) and the
# reserved ones. A file with one of those is sent to the helper.
_STRUCTURAL = _FRAMES + (_HUFFMAN_TABLES, _QUANT_TABLES, _RESTART_INTERVAL, _SCAN)
_APPS = tuple(range(_APP0, _APP15 + 1))

# Inside the image data an FF byte is followed by 00 (the FF is data) or by a restart marker
# (D0 to D7). An FF followed by anything else is where the image data ends.
_SCAN_END = re.compile(rb"\xff[^\x00\xd0-\xd7]")

_JFIF = b"JFIF\x00"
_JFXX = b"JFXX\x00"
_ADOBE = b"Adobe"
_ICC = b"ICC_PROFILE\x00"
_EXIF = b"Exif\x00\x00"
_XMP = b"http://ns.adobe.com/xap/1.0/\x00"
_EXTENDED_XMP = b"http://ns.adobe.com/xmp/extension/\x00"
_PHOTOSHOP = b"Photoshop 3.0\x00"
_MULTI_PICTURE = b"MPF\x00"
_JUMBF = b"JP"

_CUT_SHORT = ("it is cut short: the file stops before its end marker, so it is damaged or was "
              "only half copied")

# One segment: its marker byte, where it starts and ends in the file (the end of a scan is the
# end of its image data), and its payload.
_Segment = collections.namedtuple("_Segment", "marker start end payload")
# A file read through: its segments in order, the offset just past its end marker, the
# picture's size, and its colour profile's bytes (None without one).
_Parsed = collections.namedtuple("_Parsed", "segments end width height profile")


def _megabytes():
    return f"{MAX_BYTES // (1024 * 1024)} MB"


def _tables_add_up(payload, table_length):
    """Whether a table segment is exactly a run of tables. `table_length` gives the length of
    the table that starts at an offset, or None when no table can start there. A segment with
    room to spare could hold anything in it, so it is not taken for a table segment."""
    at = 0
    while at < len(payload):
        length = table_length(at)
        if length is None:
            return False
        at += length
    return at == len(payload) and at > 0


def _frame(payload):
    """The (width, height) of the picture a frame header describes."""
    if len(payload) < 6:
        raise _Remake("its frame header does not add up")
    bits, height, width, parts = struct.unpack_from(">BHHB", payload)
    if len(payload) != 6 + 3 * parts:
        raise _Remake("its frame header does not add up")
    if bits != 8:
        raise _Remake(f"it is a {bits}-bit picture, and browsers show 8-bit ones")
    if parts not in (1, 3):
        raise _Remake(f"it has {parts} colour channels (a print file, CMYK), not one or three")
    if not width or not height:
        raise _Remake("its frame header gives no width or height")
    return width, height


def _read(data):
    """Walk a JPEG from its start marker to its end marker and return what it is made of.

    Raises `PhotoRefused` for an empty or a damaged file, and `_Remake` for one that is not a
    JPEG or is a JPEG outside what this module takes apart."""
    if not data:
        raise PhotoRefused("the file is empty")
    if data[:2] != _START:
        raise _Remake("it is not a JPEG")
    size = len(data)
    segments = []
    frame = None
    scans = 0
    adobe = False
    at = 2
    while True:
        if at + 2 > size:
            raise PhotoRefused(_CUT_SHORT)
        if data[at] != 0xFF:
            raise _Remake("it has bytes between two segments that belong to neither")
        marker = data[at + 1]
        if marker == 0xFF:
            raise _Remake("it has padding bytes between two segments")
        if marker == _END_MARKER:
            break
        if marker in _OTHER_FRAMES:
            raise _Remake(f"it is a kind of JPEG that browsers do not show (frame FF{marker:02X})")
        if marker not in _STRUCTURAL and marker not in _APPS and marker != _COMMENT:
            raise _Remake(f"it holds a segment this script does not know (FF{marker:02X})")
        if at + 4 > size:
            raise PhotoRefused(_CUT_SHORT)
        (length,) = struct.unpack_from(">H", data, at + 2)
        if length < 2:
            raise PhotoRefused(f"it is damaged: a segment gives its own length as {length}")
        end = at + 2 + length
        if end > size:
            raise PhotoRefused(_CUT_SHORT)
        payload = data[at + 4:end]
        if marker in _FRAMES:
            if frame is not None:
                raise _Remake("it has two frame headers")
            frame = _frame(payload)
        elif marker == _QUANT_TABLES:
            def one(i, payload=payload):
                wide, table = payload[i] >> 4, payload[i] & 15
                return 1 + 64 * (wide + 1) if wide <= 1 and table <= 3 else None
            if not _tables_add_up(payload, one):
                raise _Remake("one of its table segments does not add up")
        elif marker == _HUFFMAN_TABLES:
            def one(i, payload=payload):
                kind, table = payload[i] >> 4, payload[i] & 15
                if kind > 1 or table > 3 or i + 17 > len(payload):
                    return None
                return 17 + sum(payload[i + 1:i + 17])
            if not _tables_add_up(payload, one):
                raise _Remake("one of its table segments does not add up")
        elif marker == _RESTART_INTERVAL:
            if len(payload) != 2:
                raise _Remake("its restart interval segment does not add up")
        elif marker == _SCAN:
            if frame is None:
                raise _Remake("it has image data before its frame header")
            if not payload or not 1 <= payload[0] <= 4 or len(payload) != 4 + 2 * payload[0]:
                raise _Remake("one of its scan headers does not add up")
            found = _SCAN_END.search(data, end)
            if found is None:
                raise PhotoRefused(_CUT_SHORT)
            end = found.start()
            if data[end + 1] == 0xFF:
                raise _Remake("it has padding bytes after a scan")
            scans += 1
        elif marker == _APP14 and payload.startswith(_ADOBE):
            # The Adobe segment says how the colours are stored, so it is kept, and one with
            # an unusual shape is not guessed at.
            if adobe or len(payload) != 12:
                raise _Remake("its Adobe colour segment is doubled or has an unusual shape")
            adobe = True
        segments.append(_Segment(marker, at, end, payload))
        at = end
    if frame is None or not scans:
        raise PhotoRefused("it is damaged: it holds no picture, only a JPEG's opening")
    return _Parsed(segments, at + 2, frame[0], frame[1], _profile(segments))


def _is_profile_piece(segment):
    return segment.marker == _APP2 and segment.payload.startswith(_ICC)


def _profile(segments):
    """The colour profile's bytes, joined from its pieces (a large profile is split over
    several APP2 segments, each numbered "piece n of m"), or None without one."""
    pieces = {}
    total = None
    for segment in segments:
        if not _is_profile_piece(segment):
            continue
        payload = segment.payload
        if len(payload) < len(_ICC) + 2:
            raise _Remake("its colour profile is in pieces that do not fit together")
        number, of = payload[len(_ICC)], payload[len(_ICC) + 1]
        if total is None:
            total = of
        if of != total or not 1 <= number <= total or number in pieces:
            raise _Remake("its colour profile is in pieces that do not fit together")
        pieces[number] = payload[len(_ICC) + 2:]
    if total is None:
        return None
    if len(pieces) != total:
        raise _Remake("its colour profile is in pieces that do not fit together")
    return b"".join(pieces[number] for number in sorted(pieces))


def _unpinned(parsed):
    """Why the file's colour profile is not allowed, or None when it has none or a pinned one."""
    if parsed.profile is None:
        return None
    digest = hashlib.sha256(parsed.profile).hexdigest()
    if digest in PINNED_PROFILES:
        return None
    return f"it carries a colour profile that is not on the pinned list (SHA-256 {digest[:16]}…)"


def _orientation(payload):
    """The orientation tag in one Exif segment's payload, or None when it has none. Raises
    ValueError when the block cannot be read."""
    tiff = payload[len(_EXIF):]
    order = {b"II*\x00": "<", b"MM\x00*": ">"}.get(tiff[:4])
    if order is None:
        raise ValueError("no TIFF header")
    try:
        (directory,) = struct.unpack_from(order + "I", tiff, 4)
        (count,) = struct.unpack_from(order + "H", tiff, directory)
        for n in range(count):
            entry = directory + 2 + 12 * n
            tag, kind, values = struct.unpack_from(order + "HHI", tiff, entry)
            if tag == 0x0112:
                if kind != 3 or values != 1:
                    raise ValueError("an orientation tag of an unusual shape")
                return struct.unpack_from(order + "H", tiff, entry + 8)[0]
    except struct.error:
        raise ValueError("the directory runs past the segment") from None
    return None


def _turned(parsed):
    """Why the picture is not known to be stored upright, or None when it is: no orientation
    tag, or the tag 1, in every Exif segment the file has."""
    for segment in parsed.segments:
        if segment.marker != _APP1 or not segment.payload.startswith(_EXIF):
            continue
        try:
            orientation = _orientation(segment.payload)
        except ValueError:
            return "its Exif block cannot be read, so its orientation is unknown"
        if orientation not in (None, 1):
            return (f"its orientation tag is {orientation}, so the picture is stored turned and "
                    "has to be made upright")
    return None


def _verdicts(parsed):
    """Each segment with what the check calls it and what the cut writes in its place:
    (segment, None, None) for an allowed segment, which is kept as it stands, and
    (segment, name, replacement) for anything else, where `replacement` is empty for a segment
    that is removed whole."""
    verdicts = []
    jfif = False
    for segment in parsed.segments:
        marker, payload = segment.marker, segment.payload
        name, replacement = None, b""
        if marker in _STRUCTURAL:
            pass
        elif marker == _APP0 and payload.startswith(_JFIF):
            if jfif:
                name = "a second JFIF header"
            elif len(payload) != 14 or payload[12:14] != b"\x00\x00":
                # The header's last two bytes are a thumbnail's width and height, and the
                # thumbnail follows them. The cut keeps the header and says "no thumbnail".
                name = "a thumbnail or spare bytes in its JFIF header"
                if len(payload) >= 12:
                    replacement = (bytes([0xFF, _APP0]) + struct.pack(">H", 16)
                                   + payload[:12] + b"\x00\x00")
                    jfif = True
            else:
                jfif = True
        elif marker == _APP0 and payload.startswith(_JFXX):
            name = "a JFIF extension thumbnail"
        elif marker == _APP14 and payload.startswith(_ADOBE):
            pass  # `_read` has checked its shape
        elif _is_profile_piece(segment):
            pass  # `_unpinned` decides on the profile as a whole
        elif marker == _APP1 and payload.startswith(_EXIF):
            name = "Exif data (where place, date and camera are kept)"
        elif marker == _APP1 and payload.startswith(_XMP):
            name = "XMP data"
        elif marker == _APP1 and payload.startswith(_EXTENDED_XMP):
            name = "extended XMP data"
        elif marker == _APP13 and payload.startswith(_PHOTOSHOP):
            name = "a Photoshop segment (IPTC captions and keywords)"
        elif marker == _APP2 and payload.startswith(_MULTI_PICTURE):
            name = "a multi-picture segment"
        elif marker == _APP11 and payload.startswith(_JUMBF):
            name = "a content-credentials segment"
        elif marker == _COMMENT:
            name = "a comment"
        else:
            name = f"an unknown APP{marker - _APP0} segment"
        verdicts.append((segment, name, replacement if name else None))
    return verdicts


def check_clean(data):
    """Check that `data` is a file that may be uploaded as it stands, and return its
    `PhotoInfo`. Raises `PhotoRefused` with the reason when it is not."""
    parsed = _read(data)
    carried = []
    for _, name, _ in _verdicts(parsed):
        if name and name not in carried:
            carried.append(name)
    if carried:
        raise PhotoRefused("it carries " + ", ".join(carried))
    unpinned = _unpinned(parsed)
    if unpinned:
        raise PhotoRefused(unpinned)
    if parsed.end != len(data):
        raise PhotoRefused(f"it has {len(data) - parsed.end:,} bytes after its end marker")
    if max(parsed.width, parsed.height) > MAX_SIDE:
        raise PhotoRefused(f"it is {parsed.width} x {parsed.height} pixels, and the long side "
                           f"may be at most {MAX_SIDE} pixels")
    if len(data) > MAX_BYTES:
        raise PhotoRefused(f"it is {len(data):,} bytes, and the limit is {MAX_BYTES:,} "
                           f"({_megabytes()})")
    return PhotoInfo(parsed.width, parsed.height, len(data))


def _cut(data, parsed):
    parts = [_START]
    for segment, name, replacement in _verdicts(parsed):
        parts.append(data[segment.start:segment.end] if name is None else replacement)
    parts.append(_END)
    return b"".join(parts)


def cut(data):
    """`data` without anything a clean file may not hold: every segment off the allowed list
    and any bytes after the end marker are removed, a thumbnail in the JFIF header is dropped
    from it, and everything else, the image data first of all, is kept byte for byte. A clean
    file comes back unchanged.

    Raises `PhotoRefused` for a file a cut would spoil (one turned by its orientation tag, one
    with a colour profile that is not pinned) and for one this module cannot take apart. The
    cut does not look at the pixel or size limits: `check_clean` does."""
    parsed = _read(data)
    spoiled = _turned(parsed) or _unpinned(parsed)
    if spoiled:
        raise _Remake(spoiled)
    return _cut(data, parsed)


def needs_helper(data):
    """Why `data` has to be re-made by the macOS helper, or None when `cut` is enough.

    The reasons: it is not a JPEG, or not a kind this module takes apart; its orientation tag
    turns it; its colour profile is not pinned; it has too many pixels; it is too large even
    after the cut. Raises `PhotoRefused` for an empty or a damaged file, which the helper is
    never given."""
    try:
        parsed = _read(data)
    except _Remake as remake:
        return remake.reason
    spoiled = _turned(parsed) or _unpinned(parsed)
    if spoiled:
        return spoiled
    if max(parsed.width, parsed.height) > MAX_SIDE:
        return (f"it is {parsed.width} x {parsed.height} pixels, and the long side may be at "
                f"most {MAX_SIDE} pixels")
    size = len(_cut(data, parsed))
    if size > MAX_BYTES:
        return f"it is {size:,} bytes after the cut, and the limit is {MAX_BYTES:,} ({_megabytes()})"
    return None


# ---- the macOS helper ---------------------------------------------------------------------

def _on_macos():
    return sys.platform == "darwin"


def _helper_missing():
    """Why the helper cannot be run here, or None when it can."""
    if not _on_macos():
        return "this computer is not a Mac"
    for path in (SWIFT, HELPER):
        if not os.path.isfile(path):
            return f"{path} is missing"
    return None


def _helper_env():
    env = {"PATH": _HELPER_PATH}
    for name in _HELPER_ENV:
        if name in os.environ:
            env[name] = os.environ[name]
    return env


def _last_line(output):
    """The last line a program printed, made safe to print again and kept short."""
    lines = [line.strip() for line in output.decode("utf-8", "replace").splitlines() if line.strip()]
    text = lines[-1] if lines else "it gave no reason"
    return "".join(ch if ch.isprintable() else "?" for ch in text)[:300]


def _run_helper(source, output, quality):
    """Run the helper once and return the bytes it wrote. The command is an argument list, so
    a file name is never read by a shell."""
    if os.path.lexists(output):
        os.remove(output)
    command = [SWIFT, HELPER, source, output, str(quality)]
    try:
        done = subprocess.run(command, env=_helper_env(), cwd=os.path.dirname(output),
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, timeout=HELPER_SECONDS, check=False)
    except subprocess.TimeoutExpired:
        raise PhotoRefused(f"the macOS helper took longer than {HELPER_SECONDS} seconds") from None
    except OSError as error:
        raise PhotoRefused(f"the macOS helper could not be started ({error})") from None
    if done.returncode != 0:
        raise PhotoRefused(f"the macOS helper could not re-make it: {_last_line(done.stderr)}")
    try:
        with open(output, "rb") as handle:
            return handle.read()
    except OSError:
        raise PhotoRefused("the macOS helper wrote no file") from None


def _remake(source, reason):
    """The clean bytes of `source` re-made by the helper, which is asked again at a lower
    quality while its copy is over the size limit. The helper writes into a private folder
    that is removed again, whatever happens."""
    missing = _helper_missing()
    if missing:
        raise PhotoRefused(f"{reason}, so it has to be re-made by the macOS helper, and {missing}")
    with tempfile.TemporaryDirectory(prefix="gym-photo-") as folder:
        output = os.path.join(folder, "prepared.jpg")
        for quality in HELPER_QUALITIES:
            try:
                remade = _run_helper(source, output, quality)
            except PhotoRefused as refused:
                raise PhotoRefused(f"{reason}, and {refused.reason}") from None
            try:
                clean = cut(remade)
                if len(clean) > MAX_BYTES:
                    continue
                check_clean(clean)
            except PhotoRefused as refused:
                raise PhotoRefused(f"{reason}, and the macOS helper's copy was refused: "
                                   f"{refused.reason}") from None
            return clean
    raise PhotoRefused(f"{reason}, and the macOS helper's copy is still {len(clean):,} bytes at "
                       f"its lowest quality; the limit is {MAX_BYTES:,} ({_megabytes()})")


def prepare(path):
    """Read the file at `path` and return it as a `Prepared`: clean bytes ready to upload.

    A file that is clean comes back as it is, one the cut can clean comes back cut, and any
    other is re-made by the macOS helper and then cut. The result has passed `check_clean`.
    Nothing is written next to the file, and the helper's working folder is removed.

    Raises `PhotoRefused` when the file cannot be read, is empty or damaged, needs the helper
    where there is none, or does not come out clean."""
    source = os.path.abspath(os.fspath(path))
    try:
        with open(source, "rb") as handle:
            data = handle.read()
    except OSError as error:
        raise PhotoRefused(f"it cannot be read ({error.strerror or error})") from None
    reason = needs_helper(data)
    if reason is None:
        clean = cut(data)
        how = AS_IS if clean == data else CUT
    else:
        clean = _remake(source, reason)
        how = REMADE
    info = check_clean(clean)
    return Prepared(clean, info.width, info.height, info.size, how, reason)


# ---- the stored name and the table's rules ------------------------------------------------

def stored_name(data):
    """The name a clean file is stored under, made from its content: the same bytes always
    get the same name, and a name never comes to hold other bytes."""
    return hashlib.sha256(data).hexdigest()[:16] + ".jpg"


def matches_name(data, path):
    """Whether `data` is the file its stored name says: the last part of `path` is the name
    its content gives."""
    return stored_name(data) == path.rsplit("/", 1)[-1]


def object_path(gym_id, name):
    """Where a gym's photo lives in the bucket: `gym-0766/0123456789abcdef.jpg`. Raises
    ValueError for a gym id or a name of another shape, so nothing else is ever put into a
    Storage address."""
    if not isinstance(gym_id, str) or not GYM_ID_RE.fullmatch(gym_id):
        raise ValueError(f"not a gym id: {gym_id!r}")
    if not isinstance(name, str) or not NAME_RE.fullmatch(name):
        raise ValueError(f"not a stored photo name: {name!r}")
    return f"{gym_id}/{name}"


def _is_text(value):
    """Whether `value` is a string with at least one character that is not space, as Python's
    `str.isspace()` knows space. The table's checks use the same list of characters
    (supabase/migrations/0020_gyms_identity.sql)."""
    return isinstance(value, str) and any(not ch.isspace() for ch in value)


def check_row(row):
    """The problems with one `gym_photos` row, as a list of plain sentences that is empty for
    a good row. These are the table's own rules, so a script can tell the owner what is wrong
    before the table refuses the row."""
    problems = []
    gym_id, path = row.get("gym_id"), row.get("path")
    if not isinstance(gym_id, str) or not GYM_ID_RE.fullmatch(gym_id):
        problems.append(f"gym_id {gym_id!r} is not a gym id (gym- and at least four digits)")
    folder, slash, name = path.partition("/") if isinstance(path, str) else ("", "", "")
    if not slash or not NAME_RE.fullmatch(name) or (isinstance(gym_id, str) and folder != gym_id):
        problems.append(f"path {path!r} is not the gym's id, a slash and a stored name "
                        "(16 hex characters, lower case, then .jpg)")
    if not _is_text(row.get("alt")):
        problems.append("alt (the description) is missing or blank")
    if row.get("credit") is not None and not _is_text(row.get("credit")):
        problems.append("credit is blank; leave it out when there is none")
    position = row.get("position")
    if not isinstance(position, int) or isinstance(position, bool):
        problems.append(f"position {position!r} is not a whole number")
    return problems
