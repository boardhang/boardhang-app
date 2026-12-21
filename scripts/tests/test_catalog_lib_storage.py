"""Unit tests for the calls of scripts/catalog_lib.py that the gym photo scripts added: deleting
table rows, and uploading, fetching, deleting and listing Storage objects (no network, no DB).

Run:  python3 -m unittest discover -s scripts/tests -p 'test_catalog_lib_storage.py'
"""
import importlib.util
import pathlib
import unittest
from unittest import mock

from catalog_fakes import ClampingServer, http_error

_SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "catalog_lib.py"
_spec = importlib.util.spec_from_file_location("catalog_lib", _SCRIPT)
lib = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(lib)

BASE = "https://x.supabase.co"
KEY = "service-role-secret"


def photo(n, gym="gym-0001", **changes):
    row = {"id": n, "gym_id": gym, "path": f"{gym}/{n:016x}.jpg", "alt": f"Photo {n}", "credit": None,
           "position": n}
    row.update(changes)
    return row


class Case(unittest.TestCase):
    def serve(self, server):
        for patcher in (mock.patch.object(lib, "urlopen", server), mock.patch.object(lib.time, "sleep")):
            patcher.start()
            self.addCleanup(patcher.stop)
        return server


class RowDeleteTest(Case):
    def setUp(self):
        self.server = self.serve(ClampingServer(tables={"gym_photos": [photo(1), photo(2), photo(3, gym="gym-0002")]}))

    def test_returns_the_rows_it_removed(self):
        removed = lib.sb_delete(BASE, KEY, "gym_photos", [("path", "eq", photo(2)["path"])])
        self.assertEqual(removed, [photo(2)])
        self.assertEqual([r["id"] for r in self.server.tables["gym_photos"]], [1, 3])
        method, url, body = self.server.writes[-1]
        self.assertEqual(method, "DELETE")
        self.assertIsNone(body)
        self.assertIn("return=representation", self.server.requests[-1].get_header("Prefer"))

    def test_every_filter_must_hold(self):
        removed = lib.sb_delete(BASE, KEY, "gym_photos",
                                [("gym_id", "eq", "gym-0002"), ("path", "eq", photo(2)["path"])])
        self.assertEqual(removed, [])
        self.assertEqual(len(self.server.tables["gym_photos"]), 3)

    def test_no_matching_row_is_an_empty_list(self):
        self.assertEqual(lib.sb_delete(BASE, KEY, "gym_photos", [("path", "eq", "gym-0001/ffffffffffffffff.jpg")]), [])
        self.assertEqual(len(self.server.tables["gym_photos"]), 3)

    def test_refuses_to_run_without_a_filter(self):
        with self.assertRaises(ValueError):
            lib.sb_delete(BASE, KEY, "gym_photos", [])
        self.assertEqual(self.server.requests, [])

    def test_an_error_status_exits_with_the_status_and_never_the_key(self):
        self.server.fail_once("DELETE", "/rest/v1/gym_photos", http_error(403, b'{"message":"permission denied"}'))
        with self.assertRaises(SystemExit) as stop:
            lib.sb_delete(BASE, KEY, "gym_photos", [("id", "eq", 1)])
        self.assertIn("403", str(stop.exception))
        self.assertIn("permission denied", str(stop.exception))
        self.assertNotIn(KEY, str(stop.exception))
        self.assertEqual(len(self.server.tables["gym_photos"]), 3)


BUCKET = "gym-photos"
JPEG = b"\xff\xd8 a photo \xff\xd9"
OTHER = b"\xff\xd8 another photo \xff\xd9"


class StorageCase(Case):
    def setUp(self):
        self.server = self.serve(ClampingServer(buckets={BUCKET: {}}))

    def upload(self, path="gym-0001/0123456789abcdef.jpg", data=JPEG):
        return lib.storage_upload(BASE, KEY, BUCKET, path, data, "image/jpeg", 3600)


class StorageUploadTest(StorageCase):
    def test_new_bytes_are_created_with_their_type_and_cache_lifetime(self):
        self.assertEqual(self.upload(), "created")
        self.assertEqual(self.server.buckets[BUCKET]["gym-0001/0123456789abcdef.jpg"]["data"], JPEG)
        req = self.server.requests[-1]
        self.assertEqual(req.get_method(), "POST")
        self.assertTrue(req.full_url.endswith("/storage/v1/object/gym-photos/gym-0001/0123456789abcdef.jpg"))
        self.assertEqual(req.get_header("Content-type"), "image/jpeg")
        self.assertEqual(req.get_header("Cache-control"), "max-age=3600")
        self.assertEqual(req.get_header("X-upsert"), "false", "an upload never replaces a stored file")
        self.assertEqual(req.data, JPEG)

    def test_a_name_that_exists_answers_exists_and_is_not_overwritten(self):
        self.upload()
        self.assertEqual(self.upload(data=OTHER), "exists")
        self.assertEqual(self.server.buckets[BUCKET]["gym-0001/0123456789abcdef.jpg"]["data"], JPEG)

    def test_exists_is_also_read_from_a_plain_409(self):
        """Dev answers a taken name with HTTP 400 and `"statusCode":"409"` in the body. A
        Storage version that sends the 409 as the HTTP status means the same."""
        self.server.fail_once("POST", "/0123456789abcdef.jpg", http_error(409, b'{"error":"Duplicate"}'))
        self.assertEqual(self.upload(), "exists")

    def test_a_refused_type_or_size_exits_with_the_reason(self):
        server = self.serve(ClampingServer(buckets={BUCKET: {}}, bucket_limits={BUCKET: (10, ("image/jpeg",))}))
        for data, content_type, word in ((b"x" * 11, "image/jpeg", "maximum allowed size"),
                                         (b"x", "image/png", "mime type image/png is not supported")):
            with self.subTest(word), self.assertRaises(SystemExit) as stop:
                lib.storage_upload(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg", data, content_type, 3600)
            self.assertIn(word, str(stop.exception))
        self.assertEqual(server.buckets[BUCKET], {})

    def test_any_other_error_exits_with_the_status_and_body_and_never_the_key(self):
        self.server.fail_once("POST", "/0123456789abcdef.jpg",
                              http_error(403, b'{"statusCode":"403","error":"Unauthorized","message":"new row violates row-level security policy"}'))
        with self.assertRaises(SystemExit) as stop:
            self.upload()
        message = str(stop.exception)
        self.assertIn("403", message)
        self.assertIn("row-level security", message)
        self.assertNotIn(KEY, message)

    def test_a_transient_error_is_retried(self):
        self.server.failures.append(http_error(503))
        self.assertEqual(self.upload(), "created")
        self.assertEqual(len(self.server.requests), 2)

    def test_a_path_that_could_leave_its_folder_is_refused_before_any_request(self):
        for path in ("../x.jpg", "gym-0001/../x.jpg", "/gym-0001/x.jpg", "gym-0001//x.jpg", "gym-0001/x.jpg?y", ""):
            with self.subTest(path), self.assertRaises(ValueError):
                self.upload(path=path)
        self.assertEqual(self.server.requests, [])


class StorageFetchTest(StorageCase):
    def test_returns_the_stored_bytes(self):
        self.upload()
        self.assertEqual(lib.storage_fetch(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg"), JPEG)

    def test_a_missing_object_is_none(self):
        self.assertIsNone(lib.storage_fetch(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg"))

    def test_reads_the_bucket_and_not_the_cache_in_front_of_it(self):
        """Seen on dev: after a file was deleted and other bytes stored under its name, the
        file's address still answered with the OLD bytes from a cache, with the service key
        too. Only an address the cache had never seen (a fresh query string) read the bucket."""
        path = "gym-0001/0123456789abcdef.jpg"
        self.upload(path, OTHER)
        self.server.cached[(BUCKET, path)] = JPEG   # what an earlier fetch of an earlier file left
        self.assertEqual(lib.storage_fetch(BASE, KEY, BUCKET, path), OTHER)
        self.assertEqual(lib.storage_fetch(BASE, KEY, BUCKET, path), OTHER)
        first, second = (r.full_url for r in self.server.requests[-2:])
        self.assertNotEqual(first, second, "every fetch uses an address of its own")

    def test_another_error_exits(self):
        self.server.fail_once("GET", "/0123456789abcdef.jpg", http_error(400, b'{"statusCode":"403","error":"Unauthorized"}'))
        with self.assertRaises(SystemExit) as stop:
            lib.storage_fetch(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg")
        self.assertIn("403", str(stop.exception))
        self.assertNotIn(KEY, str(stop.exception))


class StorageDeleteTest(StorageCase):
    def test_a_present_object_is_deleted(self):
        self.upload()
        self.assertEqual(lib.storage_delete(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg"), "deleted")
        self.assertEqual(self.server.buckets[BUCKET], {})
        self.assertEqual(self.server.requests[-1].get_method(), "DELETE")

    def test_a_missing_object_is_absent(self):
        self.assertEqual(lib.storage_delete(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg"), "absent")

    def test_absent_is_also_read_from_a_plain_404(self):
        self.server.fail_once("DELETE", "/0123456789abcdef.jpg", http_error(404, b'{"error":"not_found"}'))
        self.assertEqual(lib.storage_delete(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg"), "absent")

    def test_another_error_exits_and_deletes_nothing(self):
        self.upload()
        self.server.fail_once("DELETE", "/0123456789abcdef.jpg", http_error(400, b'{"statusCode":"500","error":"Internal"}'))
        with self.assertRaises(SystemExit) as stop:
            lib.storage_delete(BASE, KEY, BUCKET, "gym-0001/0123456789abcdef.jpg")
        self.assertIn("500", str(stop.exception))
        self.assertNotIn(KEY, str(stop.exception))
        self.assertEqual(len(self.server.buckets[BUCKET]), 1)


class StorageListTest(StorageCase):
    def test_an_empty_bucket_lists_nothing(self):
        self.assertEqual(lib.storage_list(BASE, KEY, BUCKET), [])

    def test_every_object_of_two_folders_one_longer_than_a_page(self):
        long_folder = [f"gym-0001/{n:016x}.jpg" for n in range(lib.STORAGE_PAGE * 2 + 7)]
        short_folder = [f"gym-0002/{n:016x}.jpg" for n in range(3)]
        for path in long_folder + short_folder:
            self.upload(path)
        self.assertEqual(lib.storage_list(BASE, KEY, BUCKET), sorted(long_folder + short_folder))

    def test_a_folder_of_exactly_one_page_is_read_to_its_end(self):
        paths = [f"gym-0001/{n:016x}.jpg" for n in range(lib.STORAGE_PAGE)]
        for path in paths:
            self.upload(path)
        self.assertEqual(lib.storage_list(BASE, KEY, BUCKET), paths)

    def test_more_folders_than_a_page_are_all_read(self):
        paths = [f"gym-{n:04d}/0123456789abcdef.jpg" for n in range(1, lib.STORAGE_PAGE + 12)]
        for path in paths:
            self.upload(path)
        self.assertEqual(lib.storage_list(BASE, KEY, BUCKET), paths)

    def test_a_file_outside_any_folder_and_one_in_a_deeper_folder_are_listed_too(self):
        """Neither is a place the photo commands write. A hand in the dashboard can, and the
        comparison of the bucket with the table must see it."""
        for path in ("stray.jpg", "gym-0001/0123456789abcdef.jpg", "gym-0001/deeper/x.jpg"):
            self.upload(path)
        self.assertEqual(lib.storage_list(BASE, KEY, BUCKET),
                         ["gym-0001/0123456789abcdef.jpg", "gym-0001/deeper/x.jpg", "stray.jpg"])

    def test_a_failed_listing_exits(self):
        self.upload()
        self.server.fail_once("POST", "/storage/v1/object/list/gym-photos", http_error(400, b'{"statusCode":"404","error":"Bucket not found"}'))
        with self.assertRaises(SystemExit) as stop:
            lib.storage_list(BASE, KEY, BUCKET)
        self.assertIn("Bucket not found", str(stop.exception))
        self.assertNotIn(KEY, str(stop.exception))


class FailOnceTest(Case):
    """The fake fails one chosen request, once, and serves every other one."""

    def test_only_the_chosen_request_fails_and_only_once(self):
        server = self.serve(ClampingServer(tables={"gym_photos": [photo(1)]}))
        server.fail_once("POST", "/rest/v1/gym_photos", http_error(400, b"refused"))
        self.assertEqual(len(lib.table_rows(BASE, KEY, "gym_photos")), 1, "a GET is not the chosen request")
        with self.assertRaises(SystemExit):
            lib.sb_insert(BASE, KEY, "gym_photos", [photo(2)])
        self.assertEqual(len(server.tables["gym_photos"]), 1, "the failed insert wrote nothing")
        lib.sb_insert(BASE, KEY, "gym_photos", [photo(2)])
        self.assertEqual(len(server.tables["gym_photos"]), 2, "the same request passes the second time")


if __name__ == "__main__":
    unittest.main()
