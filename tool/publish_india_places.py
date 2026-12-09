"""Upload and verify India place data, then deploy location-search separately.

Usage: python tool/publish_india_places.py <project-ref>
Uses the signed-in Supabase CLI. All objects are immutable and private.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import json
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

DATA = Path(__file__).resolve().parents[1] / "supabase/functions/location-search/india"
BUCKET = "india-place-directory"


def main(ref):
    if not re.fullmatch(r"[a-z]{20}", ref):
        raise ValueError("Expected a Supabase project reference")
    keys = json.loads(subprocess.check_output([
        "supabase", "projects", "api-keys", "--remote=" + ref, "--reveal", "--output", "json",
    ], stderr=subprocess.DEVNULL))
    service = next(k["api_key"] for k in keys if k.get("name") == "service_role")
    def request(method, path, body=None, mime="application/json"):
        req = urllib.request.Request("https://" + ref + ".supabase.co/storage/v1/" + path,
            data=body, method=method, headers={"apikey": service, "Authorization": "Bearer " + service,
                "Content-Type": mime, "Cache-Control": "max-age=31536000"})
        for attempt in range(4):
            try:
                with urllib.request.urlopen(req, timeout=45) as response:
                    return response.read()
            except urllib.error.HTTPError as error:
                if error.code < 500 and error.code != 429:
                    raise
            except (TimeoutError, urllib.error.URLError):
                pass
            if attempt == 3:
                raise RuntimeError(f"Storage request failed: {method} {path}")
            time.sleep(2 ** attempt)
    try:
        bucket = json.loads(request("GET", "bucket/" + BUCKET))
    except urllib.error.HTTPError as error:
        if error.code not in (400, 404):
            raise
        request("POST", "bucket", json.dumps({"id": BUCKET, "name": BUCKET, "public": False}).encode())
        bucket = json.loads(request("GET", "bucket/" + BUCKET))
    if bucket["public"]:
        raise ValueError("Expected a private directory bucket")
    manifest = json.loads((DATA / "index.json").read_text("utf-8"))
    def upload(item):
        name, digest = item
        data = (DATA / (name + ".gz")).read_bytes()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError("Unexpected local file: " + name)
        path = BUCKET + "/" + digest + ".gz"
        try:
            request("POST", "object/" + path, data, "application/octet-stream")
        except urllib.error.HTTPError as error:
            if error.code not in (400, 409) or "duplicate" not in error.read().decode().lower():
                raise
        if hashlib.sha256(request("GET", "object/authenticated/" + path)).hexdigest() != digest:
            raise ValueError("Uploaded bytes differ: " + name)
    with ThreadPoolExecutor(max_workers=6) as pool:
        for count, _ in enumerate(pool.map(upload, manifest["shards"].items()), 1):
            if count % 40 == 0:
                print(f"{count} files verified", flush=True)
    print(f"Verified all {len(manifest['shards'])} files in {ref}")


if __name__ == "__main__":
    main(sys.argv[1])
