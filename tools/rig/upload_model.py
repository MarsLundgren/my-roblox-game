#!/usr/bin/env python3
"""Uploads assets/models/WalkerRig.fbx to Roblox as a Model asset (Open Cloud
Assets API) and writes its id into Config.Rig.MeshAssetId, so the server
loads the real walker meshes at start without a manual Studio import.

Usage:
    python3 tools/rig/upload_model.py --creator-user-id 123456
    python3 tools/rig/upload_model.py --creator-group-id 7890

The API key comes from ROBLOX_API_KEY or tools/audio/.roblox_api_key, exactly
as for the sound upload (tools/audio/upload.py).
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "audio"))

import upload as cloud  # noqa: E402

FBX = ROOT / "assets" / "models" / "WalkerRig.fbx"
CONFIG = ROOT / "src" / "shared" / "Config.luau"


def upload_model(creator: dict, key: str) -> str:
    meta = {
        "assetType": "Model",
        "displayName": "Walker rig meshes",
        "description": "Walker rig pieces for the walker simulator (loaded at runtime).",
        "creationContext": {"creator": creator},
    }
    body, content_type = cloud.multipart({
        "request": (None, "application/json", json.dumps(meta).encode()),
        "fileContent": (FBX.name, "model/fbx", FBX.read_bytes()),
    })
    operation = cloud.request("POST", cloud.ASSETS_URL, key, body, content_type)
    if operation.get("done") and operation.get("response"):
        return str(operation["response"]["assetId"])
    op_id = operation.get("operationId") or str(operation.get("path", "")).split("/")[-1]
    if not op_id:
        raise RuntimeError(f"unexpected response: {operation}")
    for _ in range(120):
        time.sleep(3)
        status = cloud.request("GET", cloud.OPERATIONS_URL + op_id, key)
        if status.get("done"):
            if "error" in status:
                raise RuntimeError(f"upload failed: {status['error']}")
            return str(status["response"]["assetId"])
    raise RuntimeError("upload did not finish in time")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--creator-user-id", type=int)
    group.add_argument("--creator-group-id", type=int)
    args = parser.parse_args()
    creator = {"userId": str(args.creator_user_id)} if args.creator_user_id else {"groupId": str(args.creator_group_id)}
    asset_id = upload_model(creator, cloud.api_key())
    text = CONFIG.read_text()
    new, count = re.subn(r"MeshAssetId = \d+,", f"MeshAssetId = {asset_id},", text)
    if count != 1:
        sys.exit(f"Uploaded as {asset_id}, but could not update Config.Rig.MeshAssetId; set it by hand.")
    CONFIG.write_text(new)
    print(f"Uploaded walker model: asset {asset_id}; Config.Rig.MeshAssetId updated")


if __name__ == "__main__":
    main()
