#!/usr/bin/env python3
"""Write a release's update.json, or add files to one.

    python3 tools/update_manifest.py <tag> <folder>

Lists the files of <folder> in the shape of the GitHub API's answer for the
release, which is what the app reads (UpdateChecker.releaseUrls): the API
allows 60 requests an hour per IP address, shared with everything else behind
that address, and a file of the release has no such budget.

An update.json already in <folder> keeps its files. That is how the macOS ones
join a release that is already out (ci.yml).
"""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path

REPOSITORY = "PondLabs/roosterchat"
NAME = "update.json"


def write(tag: str, folder: Path) -> None:
    manifest = folder / NAME
    assets = {}
    if manifest.exists():
        before = json.loads(manifest.read_text(encoding="utf-8"))
        if before["tag_name"] != tag:
            raise SystemExit(f"{NAME} is for {before['tag_name']}, not {tag}")
        assets = {asset["name"]: asset for asset in before["assets"]}
    for file in sorted(folder.iterdir()):
        if file.name == NAME:
            continue
        with file.open("rb") as content:
            digest = hashlib.file_digest(content, "sha256").hexdigest()
        assets[file.name] = {
            "name": file.name,
            "browser_download_url": f"https://github.com/{REPOSITORY}/releases/download/{tag}/{file.name}",
            "size": file.stat().st_size,
            "digest": f"sha256:{digest}",
        }
    manifest.write_text(
        json.dumps({"tag_name": tag, "assets": list(assets.values())}, indent=2),
        encoding="utf-8")


if __name__ == "__main__":
    write(sys.argv[1], Path(sys.argv[2]))
