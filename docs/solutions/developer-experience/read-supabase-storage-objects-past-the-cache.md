---
title: "Read a Supabase Storage object past the cache: every address is cached, the authenticated one included"
date: 2026-12-21
category: docs/solutions/developer-experience
module: Python scripts talking to Supabase Storage with the service role (catalog_lib.py, gym_admin.py, export_gym_photos.py)
problem_type: developer_experience
component: tooling
severity: high
applies_when:
  - "A script reads a Storage object straight after uploading, deleting or replacing it"
  - "A script checks that a stored file is the one a database row names"
  - "A script decides what a Storage error means from the HTTP status alone"
  - "A runbook promises that a deleted public file has stopped being served"
related_components:
  - database
tags: [supabase, storage, cache, cdn, service-role, scripts, stale-read, error-status]
---

# Read a Supabase Storage object past the cache: every address is cached, the authenticated one included

## Context

The gym photo commands (`scripts/gym_admin.py add-photo`, `remove-photo`, `photos --orphans`) and
the photo backup (`scripts/export_gym_photos.py`) keep two things in step: a row of `gym_photos`
and a file in the `gym-photos` bucket. A file's name is the first 16 hex characters of the
SHA-256 of its bytes, so a command can fetch the file and check that its content matches its
name.

The design assumed that a read with the service-role key, at
`/storage/v1/object/authenticated/<bucket>/<path>`, is answered from the bucket and not from a
cache. On the dev project on 2026-12-21 that was false. After a file was deleted and other bytes
were stored under the same name, the authenticated address went on answering with the old bytes.

## Guidance

**Read at an address the cache has not seen.** A request with a query string that is new to the
cache is answered from the bucket. `storage_fetch` in `scripts/catalog_lib.py` adds one to every
read:

```python
url = f"{base_url}/storage/v1/object/authenticated/{bucket}/{path}?fresh={uuid.uuid4().hex}"
```

**Check the bytes, not only that something answered.** When the name carries a hash of the
content, hold what came back against it (`matches_name` in `scripts/gym_photo_lib.py`). A read
that answers proves an object answers at that address, not that it is the object the row names.

**Read the status from the body of a Storage error.** Storage answers a refusal as HTTP 400 and
puts the status it means in the JSON body:

| Body | Meaning |
| --- | --- |
| `{"statusCode":"409","error":"Duplicate"}` | The name is taken (upload without upsert) |
| `{"statusCode":"404","error":"not_found"}` | No such object |
| `{"statusCode":"413",…}` | Larger than the bucket's size limit |
| `{"statusCode":"415",…}` | Not one of the bucket's allowed types |

`_storage_call` reads `statusCode` from the body and falls back to the HTTP status only when the
body has none. Code that branches on `e.code == 404` or `409` never takes that branch.

**Do not promise that a delete is instant.** A public file's address answers with the
`Cache-Control` the upload set. The photos are uploaded with `max-age=3600`, so a deleted file can
keep answering for up to an hour. On dev it stopped within about a minute, but the hour is what a
runbook can promise. The cache is kept per location, so "stopped for me" is not "stopped
everywhere".

## Why This Matters

A stale read turns every check built on it into a wrong answer that looks right:

- "The file is there, nothing to do" when the bucket has lost it.
- "The stored file matches its name" when other bytes now sit under that name.
- A backup that copies the cached bytes of a file that no longer exists.

The wrong HTTP status does the same to error handling: "exists" and "not there" both arrive as
400, so a script that trusts the HTTP status treats an ordinary "name is taken" as a failure, or
a missing file as a server fault.

Anything downstream that copies a file on request inherits the delay. The site's image optimizer
keeps a resized copy for seven days, and it makes one from whatever the file's address answers.
So a resized address asked for inside that hour is made again from the deleted file. Clear
resized copies only after the file's own address has stopped answering.

## When to Apply

- Any script that reads a Storage object it, or anything else, may have just written, replaced or
  deleted.
- Any check that compares a stored file with a database row.
- Any `except HTTPError` around a Storage call.
- Any written promise about when a removed file stops being public.

## Examples

Before, a read that can be answered from the cache, and an error branch that never runs:

```python
url = f"{base_url}/storage/v1/object/authenticated/{bucket}/{path}"
try:
    data = urlopen(Request(url, headers=auth)).read()
except HTTPError as e:
    if e.code == 404:      # never true: Storage answers 400
        return None
    raise
```

After, as `storage_fetch` and `_storage_call` do it:

```python
url = f"{base_url}/storage/v1/object/authenticated/{bucket}/{path}?fresh={uuid.uuid4().hex}"
try:
    data = urlopen(Request(url, headers=auth)).read()
except HTTPError as e:
    detail = e.read().decode(errors="replace")
    status = e.code
    try:
        status = int(json.loads(detail)["statusCode"])
    except (ValueError, KeyError, TypeError):
        pass
    if status == 404:
        return None
    raise
```

The test stand-in (`scripts/tests/catalog_fakes.py`) answers the way the dev project did: 400
with the status in the body, and a read without a query string is answered from its cache when
the cache holds that file. A script that reads without a fresh query string fails its tests
there.

## Related

- [Paginate Supabase REST reads past the 1000-row clamp](paginate-supabase-rest-reads-past-the-1000-row-clamp.md):
  another place where hosted Supabase answers differently from what a script would guess.
- `docs/gym-directory.md`, "Gym photos" and "Take a photo down": the commands and the order of a
  take-down.
