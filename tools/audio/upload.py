#!/usr/bin/env python3
"""Uploads assets/audio/*.ogg to Roblox with the Open Cloud Assets API and
writes src/shared/Audio/SoundIds.luau.

Only sounds whose file hash changed since the last successful upload are sent
again (the record lives in tools/audio/uploaded.json, which is committed so a
team shares the ids). The API key is read from the ROBLOX_API_KEY environment
variable or from tools/audio/.roblox_api_key (git-ignored). It is never
printed or written anywhere else.

Usage:
    python3 tools/audio/upload.py --creator-user-id 123456
    python3 tools/audio/upload.py --creator-group-id 7890 Footstep*
    python3 tools/audio/upload.py --write-ids-only      # regenerate SoundIds.luau from uploaded.json

The key needs the Assets API permissions asset:read and asset:write for the
chosen creator. Uploaded audio is moderated by Roblox before it plays.
"""

from __future__ import annotations

import argparse
import fnmatch
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.request
import uuid
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
AUDIO_DIR = ROOT / "assets" / "audio"
MANIFEST = AUDIO_DIR / "manifest.json"
RECORD = Path(__file__).resolve().parent / "uploaded.json"
KEY_FILE = Path(__file__).resolve().parent / ".roblox_api_key"
IDS_LUAU = ROOT / "src" / "shared" / "Audio" / "SoundIds.luau"
MANIFEST_LUAU = ROOT / "src" / "shared" / "Audio" / "SoundManifest.luau"

ASSETS_URL = "https://apis.roblox.com/assets/v1/assets"
OPERATIONS_URL = "https://apis.roblox.com/assets/v1/operations/"


def api_key() -> str:
    key = os.environ.get("ROBLOX_API_KEY", "").strip()
    if not key and KEY_FILE.exists():
        key = KEY_FILE.read_text().strip()
    if not key:
        sys.exit("No API key: set ROBLOX_API_KEY or create tools/audio/.roblox_api_key (git-ignored).")
    return key


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_record() -> dict:
    if RECORD.exists():
        return json.loads(RECORD.read_text())
    return {}


def save_record(record: dict) -> None:
    RECORD.write_text(json.dumps(dict(sorted(record.items())), indent=2) + "\n")


def multipart(fields: dict[str, tuple[str | None, str, bytes]]) -> tuple[bytes, str]:
    boundary = "----walker" + uuid.uuid4().hex
    out = bytearray()
    for name, (filename, content_type, data) in fields.items():
        out += f"--{boundary}\r\n".encode()
        disposition = f'form-data; name="{name}"'
        if filename:
            disposition += f'; filename="{filename}"'
        out += f"Content-Disposition: {disposition}\r\n".encode()
        out += f"Content-Type: {content_type}\r\n\r\n".encode()
        out += data + b"\r\n"
    out += f"--{boundary}--\r\n".encode()
    return bytes(out), f"multipart/form-data; boundary={boundary}"


def request(method: str, url: str, key: str, body: bytes | None = None, content_type: str | None = None) -> dict:
    req = urllib.request.Request(url, data=body, method=method)
    req.add_header("x-api-key", key)
    if content_type:
        req.add_header("Content-Type", content_type)
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=60) as response:
                return json.loads(response.read().decode() or "{}")
        except urllib.error.HTTPError as error:
            detail = error.read().decode(errors="replace")[:400]
            if error.code in (429, 500, 502, 503, 504) and attempt < 4:
                time.sleep(2 ** attempt)
                continue
            raise RuntimeError(f"HTTP {error.code}: {detail}") from None
        except urllib.error.URLError as error:
            if attempt < 4:
                time.sleep(2 ** attempt)
                continue
            raise RuntimeError(str(error)) from None
    raise RuntimeError("request failed")


def upload(path: Path, description: str, creator: dict, key: str) -> str:
    meta = {
        "assetType": "Audio",
        "displayName": f"Walker {path.stem}"[:50],
        "description": description[:900],
        "creationContext": {"creator": creator},
    }
    body, content_type = multipart({
        "request": (None, "application/json", json.dumps(meta).encode()),
        "fileContent": (path.name, "audio/ogg", path.read_bytes()),
    })
    operation = request("POST", ASSETS_URL, key, body, content_type)
    op_id = operation.get("operationId") or str(operation.get("path", "")).split("/")[-1]
    if operation.get("done") and operation.get("response"):
        return str(operation["response"]["assetId"])
    if not op_id:
        raise RuntimeError(f"unexpected response: {operation}")
    for _ in range(60):
        time.sleep(2)
        status = request("GET", OPERATIONS_URL + op_id, key)
        if status.get("done"):
            if "error" in status:
                raise RuntimeError(f"upload failed: {status['error']}")
            return str(status["response"]["assetId"])
    raise RuntimeError("upload did not finish in time")


def write_ids(record: dict) -> None:
    lines = [
        "--!strict",
        "-- GENERATED by tools/audio/upload.py. Roblox asset ids of the uploaded sounds",
        "-- (assets/audio/<Name>.ogg). Missing names are simply not played.",
        "",
        "return {",
    ]
    for name in sorted(record):
        asset = record[name].get("assetId")
        if asset:
            lines.append(f'\t{name} = "rbxassetid://{asset}",')
    lines.append("} :: { [string]: string }")
    IDS_LUAU.parent.mkdir(parents=True, exist_ok=True)
    IDS_LUAU.write_text("\n".join(lines) + "\n")
    print(f"Wrote {IDS_LUAU.relative_to(ROOT)} ({sum(1 for r in record.values() if r.get('assetId'))} ids)")


def write_manifest() -> None:
    """Mirrors assets/audio/manifest.json (group, loop, duration) into Luau."""
    sounds = json.loads(MANIFEST.read_text())["sounds"]
    lines = [
        "--!strict",
        "-- GENERATED by tools/audio/upload.py from assets/audio/manifest.json.",
        "",
        "export type Entry = { Group: string, Loop: boolean, Duration: number }",
        "",
        "return {",
    ]
    for name in sorted(sounds):
        info = sounds[name]
        loop = "true" if info.get("loop") else "false"
        lines.append(f'\t{name} = {{ Group = "{info["group"]}", Loop = {loop}, Duration = {float(info["duration"]):.3f} }},')
    lines.append("} :: { [string]: Entry }")
    MANIFEST_LUAU.write_text("\n".join(lines) + "\n")
    print(f"Wrote {MANIFEST_LUAU.relative_to(ROOT)} ({len(sounds)} sounds)")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--creator-user-id", type=int)
    group.add_argument("--creator-group-id", type=int)
    parser.add_argument("--force", action="store_true", help="re-upload even if unchanged")
    parser.add_argument("--write-ids-only", action="store_true")
    parser.add_argument("patterns", nargs="*", help="fnmatch patterns of sound names (default: all)")
    args = parser.parse_args()

    record = load_record()
    write_manifest()
    if args.write_ids_only:
        write_ids(record)
        return
    if not (args.creator_user_id or args.creator_group_id):
        parser.error("give --creator-user-id or --creator-group-id")
    creator = {"userId": str(args.creator_user_id)} if args.creator_user_id else {"groupId": str(args.creator_group_id)}
    key = api_key()
    manifest = json.loads(MANIFEST.read_text())["sounds"]
    names = sorted(manifest)
    if args.patterns:
        names = [n for n in names if any(fnmatch.fnmatch(n, p) for p in args.patterns)]

    failures = 0
    for name in names:
        path = AUDIO_DIR / f"{name}.ogg"
        if not path.exists():
            print(f"  {name}: missing file (run generate.py)")
            failures += 1
            continue
        digest = sha256(path)
        previous = record.get(name, {})
        if previous.get("sha256") == digest and previous.get("assetId") and not args.force:
            print(f"  {name}: unchanged ({previous['assetId']})")
            continue
        try:
            asset_id = upload(path, manifest[name].get("description", name), creator, key)
        except RuntimeError as error:
            print(f"  {name}: FAILED {error}")
            failures += 1
            continue
        record[name] = {"sha256": digest, "assetId": asset_id}
        save_record(record)
        print(f"  {name}: uploaded {asset_id}")
    write_ids(record)
    if failures:
        sys.exit(f"{failures} sound(s) failed")


if __name__ == "__main__":
    main()
