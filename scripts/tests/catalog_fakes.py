"""Test doubles shared by the catalog and gym script tests (no network, no DB).

`ClampingServer` stands in for hosted PostgREST. It serves any number of in-memory tables:
`catalog_problems` (the positional `rows`, as always) and whatever `tables` names, e.g.
`ClampingServer([], tables={"gyms": [...], "gym_reports": [...]})`. The table is the last
segment of the request path (`/rest/v1/gyms`); a table it does not have answers 404.

Reads honour PostgREST filters on the URL (`eq.`, `neq.`, `gt.`, `gte.`, `lt.`, `lte.`,
`is.`, `in.()`, each optionally behind `not.`), `order=` (several terms, `.asc`/`.desc`),
`select=`, `limit=` and `Range`, but never return more than `clamp` rows per response
(`db-max-rows`, default 1000) with a 200, not an error, and report the total in
Content-Range only under `Prefer: count=exact`. Comparisons are typed by the stored value: an
integer column compares as a number, text as text.

Writes: POST with `Prefer: resolution=merge-duplicates` is an upsert on the table's key; a
plain POST is an insert that answers 409 when a key already exists (nothing of that request
is written). PATCH updates every row its URL filters select and refuses a URL with no filter,
as the hosted project does. DELETE removes every row its URL filters select, and refuses a URL
with no filter the same way. `Prefer: return=representation` answers a write with the rows it
wrote, or removed. The key column is `id`, or `source_catalog_id` for `catalog_problems`, or what `keys`
says; `defaults` gives a table's column defaults for inserted rows, and a row inserted
without a key gets the next integer.

Two behaviours of a real table are off unless a suite switches them on, per table:
  * `stamped=("gyms",)`: every write to a row of the table changes its `updated_at`, as the
    `set_updated_at` trigger does. A write that filters on the `updated_at` it read therefore
    changes nothing once anyone else has written the row. A test that fakes such a write by
    someone else goes through `change_row`, which moves `updated_at` too.
  * `columns={"gyms": GYMS_COLUMNS}`: the table has these columns and no other. A filter, a
    `select`, an `order` or a written column that names another one answers 400, as PostgREST
    does, instead of quietly matching nothing.
The gym suites switch both on for `gyms`: the owner's scripts write a gym only where
`updated_at` is still what they read. The catalog and beta-video suites leave them off.

It also stands in for Supabase Storage, for the buckets `buckets` names, e.g.
`ClampingServer(buckets={"gym-photos": {"gym-0001/0123456789abcdef.jpg": b"..."}})`. Every
answer is the one the dev project gave on 2026-12-21, and Storage sends most refusals as
HTTP 400 with the status it means in the body:
  * `POST /storage/v1/object/<bucket>/<path>` stores the body: 200 `{"Key", "Id"}`. A name
    that is taken is not overwritten: 400 `{"statusCode":"409","error":"Duplicate",...}`.
    With `bucket_limits={"gym-photos": (max_bytes, mime_types)}` an upload over the size
    answers 400 `"statusCode":"413"` and one of another declared type 400 `"statusCode":"415"`,
    for every key, the service role's included.
  * `GET /storage/v1/object/authenticated/<bucket>/<path>` answers the bytes, or 400
    `{"statusCode":"404","error":"not_found",...}`. A cache sits in front of that address:
    a request WITHOUT a query string is answered from `cached` when it holds the path, even
    after the stored file changed, and fills it otherwise. A request with a query string
    reads the bucket.
  * `DELETE /storage/v1/object/<bucket>/<path>`: 200 `{"message":"Successfully deleted"}`, or
    the same 400 `"statusCode":"404"` for an object that is not there.
  * `POST /storage/v1/object/list/<bucket>` with `{"prefix", "limit", "offset"}` lists ONE
    folder level, sorted by name: a file as `{"name", "id": "<uuid>", "metadata": {...}}`, a
    folder as `{"name", "id": null}`. An empty or unknown folder is `[]`.

It records every request, and raises injected failures in order so retry paths can be
exercised. `fail_once(method, path, error)` fails one chosen request instead of the next one:
the first request with that method whose path ends with `path` raises `error`, changes
nothing, and the same request passes when it is sent again.
"""
import datetime
import io
import json
import urllib.parse
from urllib.error import HTTPError

CATALOG = "catalog_problems"
STORAGE_ROOT = "/storage/v1/object/"

# The columns of `public.gym_photos` (supabase/migrations/0021_gym_photos.sql), for `columns=`.
GYM_PHOTOS_COLUMNS = ("id", "gym_id", "path", "alt", "credit", "position", "created_at")

# The columns of `public.gyms` (supabase/migrations/0019_gyms.sql), for `columns=`.
GYMS_COLUMNS = ("id", "slug", "country_slug", "city_slug", "name", "country", "city", "lat", "lng", "address",
                "website", "instagram", "led", "state", "boards", "updated_at")

# Where the stamps of a `stamped` table start: after any time a fixture is likely to hold.
_FIRST_STAMP = datetime.datetime(2030, 1, 1, tzinfo=datetime.timezone.utc)


class FakeResponse:
    def __init__(self, body, content_range=None, status=200, raw=None):
        """`body` is sent as JSON; `raw` is sent as it is (a stored file's bytes)."""
        self._body = raw if raw is not None else json.dumps(body).encode() if body is not None else b""
        self.headers = {"Content-Range": content_range} if content_range else {}
        self.status = status

    def read(self):
        return self._body

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False


def http_error(code, body=b"busy"):
    return HTTPError("https://x.supabase.co", code, "err", hdrs=None, fp=io.BytesIO(body))


def _typed(text, like):
    """The filter's text as the type of the stored value it is compared with."""
    if isinstance(like, bool):
        return {"true": True, "false": False}.get(text.lower(), text)
    if isinstance(like, int):
        return int(text)
    if isinstance(like, float):
        return float(text)
    return text


def _matches(row, column, op):
    if op.startswith("not."):
        return not _matches(row, column, op[4:])
    value = row.get(column)
    if op.startswith("is."):
        want = {"true": True, "false": False, "null": None}[op[3:]]
        return value is want or (value is not None and value == want)
    if op.startswith("in.("):
        wanted = [x.strip('"') for x in op[4:-1].split(",")] if op[4:-1] else []
        return str(value) in wanted
    name, _, text = op.partition(".")
    if name not in ("eq", "neq", "gt", "gte", "lt", "lte"):
        raise AssertionError(f"unsupported filter {column}={op}")
    if value is None:  # SQL: a comparison with null is never true
        return False
    if isinstance(value, bool) or name in ("eq", "neq"):
        same = str(value).lower() == text.lower() if isinstance(value, bool) else str(value) == text
        if name not in ("eq", "neq"):
            raise AssertionError(f"unsupported filter on a boolean: {column}={op}")
        return same if name == "eq" else not same
    want = _typed(text, value)
    return {"gt": value > want, "gte": value >= want, "lt": value < want, "lte": value <= want}[name]


class ClampingServer:
    """Callable drop-in for `urllib.request.urlopen` over in-memory tables."""

    def __init__(self, rows=(), clamp=1000, honour_count=True, failures=(), tables=None, keys=None,
                 defaults=None, stamped=(), columns=None, buckets=None, bucket_limits=None):
        self.tables = {CATALOG: [dict(r) for r in rows]}
        for name, table_rows in (tables or {}).items():
            self.tables[name] = [dict(r) for r in table_rows]
        self.keys = {CATALOG: "source_catalog_id", **(keys or {})}
        self.defaults = {CATALOG: {"deleted": False}, **(defaults or {})}
        self.stamped = set(stamped)     # tables whose every write changes the row's updated_at
        self.columns = {name: set(names) for name, names in (columns or {}).items()}
        self._stamps = 0
        self.clamp, self.honour_count = clamp, honour_count
        self.failures = list(failures)  # exceptions raised on the next N calls, in order
        self._chosen_failures = []      # (method, path ending, exception), each raised once
        # Storage: bucket -> {object path -> {"data", "content_type", "cache_control"}}
        self.buckets = {name: {path: self._stored(data) for path, data in objects.items()}
                        for name, objects in (buckets or {}).items()}
        self.bucket_limits = dict(bucket_limits or {})  # bucket -> (max bytes, allowed types)
        self.cached = {}                # (bucket, path) -> bytes the cache in front still serves
        self.requests = []              # every Request object, in order
        self.writes = []                # (method, url, body) for POST/PATCH/DELETE, in order

    @property
    def rows(self):
        """The `catalog_problems` rows."""
        return self.tables[CATALOG]

    @rows.setter
    def rows(self, rows):
        self.tables[CATALOG] = rows

    def fail_once(self, method, path, error):
        """Raise `error` for the first `method` request whose path ends with `path`."""
        self._chosen_failures.append((method, path, error))

    def __call__(self, req, timeout=None):
        self.requests.append(req)
        if self.failures:
            raise self.failures.pop(0)
        method = req.get_method()
        path = urllib.parse.urlparse(req.full_url).path
        for chosen in self._chosen_failures:
            if chosen[0] == method and path.endswith(chosen[1]):
                self._chosen_failures.remove(chosen)
                raise chosen[2]
        if path.startswith(STORAGE_ROOT):
            return self._storage(req, method, path[len(STORAGE_ROOT):])
        table = self._table(req)
        if table not in self.tables:
            raise http_error(404, f'{{"code":"PGRST205","message":"Could not find the table public.{table}"}}'.encode())
        if method == "GET":
            return self._get(req, table)
        body = json.loads(req.data.decode()) if req.data else None
        self.writes.append((method, req.full_url, body))
        if method == "POST":
            return self._post(req, table, body)
        if method == "PATCH":
            return self._patch(req, table, body)
        if method == "DELETE":
            return self._delete(req, table)
        raise AssertionError(f"unsupported method {method}")

    @staticmethod
    def _table(req):
        return urllib.parse.urlparse(req.full_url).path.rstrip("/").rsplit("/", 1)[-1]

    def key(self, table):
        return self.keys.get(table, "id")

    # -- the two switchable behaviours of a real table -----------------------------------
    def _check_columns(self, table, names, what):
        """400, as PostgREST answers, when `names` holds a column a table with declared
        columns does not have. `what` says where it was named."""
        known = self.columns.get(table)
        if known is None:
            return
        for name in names:
            if name not in known:
                message = (f"Could not find the '{name}' column of '{table}' in the schema cache"
                           if what == "body" else f"column {table}.{name} does not exist")
                code = "PGRST204" if what == "body" else "42703"
                raise http_error(400, json.dumps({"code": code, "message": f"{message} ({what})"}).encode())

    def _stamp(self, table, row):
        """Give `row` a new `updated_at`, later than every earlier one, when its table is stamped."""
        if table in self.stamped:
            self._stamps += 1
            row["updated_at"] = (_FIRST_STAMP + datetime.timedelta(microseconds=self._stamps)).isoformat()

    def change_row(self, key, table, **changes):
        """Change a stored row as another writer would, between a script's read and its write:
        the columns given, and `updated_at` when the table is stamped."""
        row = self.row(key, table)
        self._check_columns(table, changes, "body")
        row.update(changes)
        self._stamp(table, row)
        return row

    # -- reads -------------------------------------------------------------------------
    def _selected(self, req, table):
        """(the stored rows the URL's filters select, in `order`; limit; select)."""
        parsed = urllib.parse.urlparse(req.full_url)
        params = urllib.parse.parse_qsl(parsed.query, keep_blank_values=True)
        rows = list(self.tables[table])
        order, limit, select, filters = None, None, None, 0
        for column, op in params:
            if column == "select":
                select = op
                if op != "*":
                    self._check_columns(table, [c.strip() for c in op.split(",")], "select")
            elif column == "order":
                order = op
                self._check_columns(table, [term.partition(".")[0] for term in op.split(",")], "order")
            elif column == "limit":
                limit = int(op)
            elif column == "offset":
                raise AssertionError("offset paging is not supported; page by keyset or Range")
            else:
                filters += 1
                self._check_columns(table, [column], "filter")
                rows = [r for r in rows if _matches(r, column, op)]
        if order:
            for term in reversed(order.split(",")):
                column, _, direction = term.partition(".")
                rows.sort(key=lambda r: (r.get(column) is None, r.get(column)), reverse=(direction == "desc"))
        return rows, limit, select, filters

    @staticmethod
    def _project(rows, select):
        if select and select != "*":
            columns = [c.strip() for c in select.split(",")]
            return [{c: r.get(c) for c in columns} for r in rows]
        return [dict(r) for r in rows]

    def _get(self, req, table):
        rows, limit, select, _ = self._selected(req, table)
        rows = self._project(rows, select)
        total = len(rows)
        lo, hi = 0, None
        if req.get_header("Range"):
            lo, hi = (int(x) for x in req.get_header("Range").split("-"))
        page = rows[lo:]
        if hi is not None:
            page = page[:hi - lo + 1]
        if limit is not None:
            page = page[:limit]
        page = page[:self.clamp]
        exact = self.honour_count and "count=exact" in (req.get_header("Prefer") or "")
        span = f"{lo}-{lo + len(page) - 1}" if page else "*"
        return FakeResponse(page, f"{span}/{total if exact else '*'}")

    # -- writes ------------------------------------------------------------------------
    def _written(self, req, rows, status):
        if "return=representation" in (req.get_header("Prefer") or ""):
            select = dict(urllib.parse.parse_qsl(urllib.parse.urlparse(req.full_url).query)).get("select")
            return FakeResponse(self._project(rows, select), status=200 if status == 204 else status)
        return FakeResponse(None, status=status)

    def _post(self, req, table, body):
        key = self.key(table)
        stored = self.tables[table]
        by_key = {r[key]: r for r in stored}
        merge = "resolution=merge-duplicates" in (req.get_header("Prefer") or "")
        incoming_rows = body if isinstance(body, list) else [body]
        for incoming in incoming_rows:
            self._check_columns(table, incoming, "body")
        if not merge:
            taken, fresh = set(by_key), set()
            for incoming in incoming_rows:
                k = incoming.get(key)
                if k is not None and (k in taken or k in fresh):
                    raise http_error(409, f'{{"code":"23505","message":"duplicate key value ({key})=({k})"}}'.encode())
                fresh.add(k)
        written = []
        for incoming in incoming_rows:
            row = by_key.get(incoming.get(key)) if merge else None
            if row is None:
                defaults = self.defaults.get(table, {})
                row = dict(defaults(incoming) if callable(defaults) else defaults)
                if incoming.get(key) is None:
                    numbers = [r[key] for r in stored if isinstance(r.get(key), int)]
                    row[key] = max(numbers, default=0) + 1
                stored.append(row)
            row.update({c: v for c, v in incoming.items() if not (c == key and v is None)})
            self._stamp(table, row)
            by_key[row[key]] = row
            written.append(row)
        return self._written(req, written, 201)

    def _patch(self, req, table, body):
        rows, _, _, filters = self._selected(req, table)
        if not filters:
            raise http_error(400, b'{"code":"21000","message":"UPDATE requires a WHERE clause"}')
        self._check_columns(table, body, "body")
        for row in rows:  # the stored dicts themselves
            row.update(body)
            self._stamp(table, row)
        return self._written(req, rows, 204)

    def _delete(self, req, table):
        rows, _, _, filters = self._selected(req, table)
        if not filters:
            raise http_error(400, b'{"code":"21000","message":"DELETE requires a WHERE clause"}')
        gone = [id(row) for row in rows]  # the stored dicts themselves
        self.tables[table] = [row for row in self.tables[table] if id(row) not in gone]
        return self._written(req, rows, 204)

    # -- Storage ------------------------------------------------------------------------
    @staticmethod
    def _stored(data, content_type="image/jpeg", cache_control=None):
        if isinstance(data, dict):
            return dict(data)
        return {"data": bytes(data), "content_type": content_type, "cache_control": cache_control}

    @staticmethod
    def _storage_refusal(status, error, message, code):
        """Storage's way of refusing: HTTP 400, and the status it means in the body."""
        body = {"statusCode": str(status), "error": error, "message": message, "code": code}
        return http_error(400, json.dumps(body).encode())

    def _storage(self, req, method, rest):
        route, _, tail = rest.partition("/")
        if method == "POST" and route == "list":
            return self._storage_list(req, urllib.parse.unquote(tail))
        if method == "GET" and route in ("authenticated", "public"):
            bucket, _, path = tail.partition("/")
        else:
            bucket, path = route, tail
        bucket, path = urllib.parse.unquote(bucket), urllib.parse.unquote(path)
        if bucket not in self.buckets:
            raise self._storage_refusal(404, "Bucket not found", "Bucket not found", "NoSuchBucket")
        objects = self.buckets[bucket]
        if method == "GET":
            fresh = bool(urllib.parse.urlparse(req.full_url).query)
            if not fresh and (bucket, path) in self.cached:
                return FakeResponse(None, raw=self.cached[(bucket, path)])
            if path not in objects:
                raise self._storage_refusal(404, "not_found", "Object not found", "NoSuchKey")
            if not fresh:
                self.cached[(bucket, path)] = objects[path]["data"]
            return FakeResponse(None, raw=objects[path]["data"])
        self.writes.append((method, req.full_url, req.data))
        if method == "POST":
            content_type = req.get_header("Content-type")
            max_bytes, types = self.bucket_limits.get(bucket, (None, None))
            if types is not None and content_type not in types:
                raise self._storage_refusal(415, "invalid_mime_type",
                                            f"mime type {content_type} is not supported", "InvalidMimeType")
            if max_bytes is not None and len(req.data) > max_bytes:
                raise self._storage_refusal(413, "Payload too large",
                                            "The object exceeded the maximum allowed size", "EntityTooLarge")
            if path in objects:
                raise self._storage_refusal(409, "Duplicate", "The resource already exists", "KeyAlreadyExists")
            objects[path] = self._stored(req.data, content_type, req.get_header("Cache-control"))
            return FakeResponse({"Key": f"{bucket}/{path}", "Id": f"00000000-0000-0000-0000-{len(self.writes):012d}"})
        if method == "DELETE":
            if path not in objects:
                raise self._storage_refusal(404, "not_found", "Object not found", "NoSuchKey")
            del objects[path]
            return FakeResponse({"message": "Successfully deleted"})
        raise AssertionError(f"unsupported Storage request {method} {rest}")

    def _storage_list(self, req, bucket):
        if bucket not in self.buckets:
            raise self._storage_refusal(404, "Bucket not found", "Bucket not found", "NoSuchBucket")
        asked = json.loads(req.data.decode())
        prefix = asked.get("prefix", "").strip("/")
        under = prefix + "/" if prefix else ""
        entries = {}
        for path, stored in self.buckets[bucket].items():
            if not path.startswith(under):
                continue
            name, slash, _ = path[len(under):].partition("/")
            if slash:   # a folder: no id, as Storage lists it
                entries.setdefault(name, {"name": name, "id": None, "metadata": None})
            else:
                entries[name] = {"name": name, "id": f"object-{bucket}-{path}",
                                 "metadata": {"size": len(stored["data"]), "mimetype": stored["content_type"],
                                              "cacheControl": stored["cache_control"]}}
        listed = [entries[name] for name in sorted(entries)]
        offset = int(asked.get("offset", 0))
        return FakeResponse(listed[offset:offset + int(asked.get("limit", 100))])

    # -- helpers for assertions ----------------------------------------------------------
    def row(self, key, table=CATALOG):
        column = self.key(table)
        return next(r for r in self.tables[table] if r[column] == key)

    def gets(self):
        return [r for r in self.requests if r.get_method() == "GET"]


def live_row(pid, layout_id=3, angle=40, name="Problem", holds=None, setter="setter", repeats=10,
             grade="6B+", user_grade=None, stars=3, is_benchmark=False, method=None, deleted=False):
    """A `catalog_problems` row as PostgREST returns it."""
    return {"source_catalog_id": pid, "layout_id": layout_id, "angle": angle, "name": name,
            "grade": grade, "user_grade": user_grade, "setter": setter, "stars": stars,
            "repeats": repeats, "is_benchmark": is_benchmark, "method": method,
            "holds": holds if holds is not None else [{"c": 1, "r": 1, "t": "start"}],
            "deleted": deleted}
