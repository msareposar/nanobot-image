#!/usr/bin/env python3
"""Sync the upstream nanobot Dockerfile into this image repository.

The Dockerfile here is upstream's Dockerfile plus local customizations (gh CLI,
gws, lark-cli, default channel set). Upstream's copy of the last synced release
is kept in .upstream/Dockerfile so a new upstream Dockerfile can be three-way
merged, which preserves the local customizations.

UPSTREAM_REF pins the upstream release tag that both the Dockerfile and the
image source come from, so the Dockerfile never references files that do not
exist in the checked out source tree.

Outputs (written to $GITHUB_OUTPUT when running in Actions):
  dockerfile_changed=true|false  upstream Dockerfile needed a merge
  ref_changed=true|false         UPSTREAM_REF moved to a newer release tag
  conflict=true|false            merge conflicted, .upstream/Dockerfile.conflict
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

UPSTREAM_REPO = os.environ.get("UPSTREAM_REPO", "HKUDS/nanobot")
ROOT = Path(__file__).resolve().parent.parent
DOCKERFILE = ROOT / "Dockerfile"
BASELINE = ROOT / ".upstream" / "Dockerfile"
CONFLICT = ROOT / ".upstream" / "Dockerfile.conflict"
REF_FILE = ROOT / "UPSTREAM_REF"


def fetch(url: str) -> str:
    request = urllib.request.Request(url, headers={"User-Agent": "nanobot-image-sync"})
    with urllib.request.urlopen(request, timeout=30) as response:
        return response.read().decode()


def version_key(tag: str) -> tuple[int, ...] | None:
    match = re.match(r"^v?(\d+(?:\.\d+)*)", tag.strip())
    if not match:
        return None
    return tuple(int(part) for part in match.group(1).split("."))


def is_newer(candidate: str, current: str) -> bool:
    new_key, old_key = version_key(candidate), version_key(current)
    if new_key is None:
        return False
    if old_key is None:
        return True
    return new_key > old_key


def latest_release() -> str:
    try:
        payload = json.loads(
            fetch(f"https://api.github.com/repos/{UPSTREAM_REPO}/releases/latest")
        )
    except Exception as error:  # noqa: BLE001 - keep the sync running without the API
        print(f"warning: could not read latest release: {error}", file=sys.stderr)
        return ""
    return str(payload.get("tag_name", "")).strip()


def merge(ours: str, base: str, theirs: str) -> tuple[int, str]:
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        current = directory / "ours"
        ancestor = directory / "base"
        incoming = directory / "theirs"
        current.write_text(ours)
        ancestor.write_text(base)
        incoming.write_text(theirs)
        result = subprocess.run(
            [
                "git",
                "merge-file",
                "-p",
                "-L",
                "nanobot-image",
                "-L",
                "upstream-baseline",
                "-L",
                "upstream",
                str(current),
                str(ancestor),
                str(incoming),
            ],
            capture_output=True,
            text=True,
            check=False,
        )
    return result.returncode, result.stdout


def set_output(**values: object) -> None:
    for key, value in values.items():
        print(f"{key}={value}")
    path = os.environ.get("GITHUB_OUTPUT")
    if not path:
        return
    with open(path, "a", encoding="utf-8") as handle:
        for key, value in values.items():
            handle.write(f"{key}={value}\n")


def main() -> int:
    ref = REF_FILE.read_text().strip() if REF_FILE.exists() else ""
    release = latest_release()
    ref_changed = False
    if release and is_newer(release, ref):
        print(f"UPSTREAM_REF {ref or '<unset>'} -> {release}")
        REF_FILE.write_text(release + "\n")
        ref = release
        ref_changed = True

    upstream_url = f"https://raw.githubusercontent.com/{UPSTREAM_REPO}/{ref}/Dockerfile"
    upstream_dockerfile = fetch(upstream_url)
    baseline = BASELINE.read_text()
    ours = DOCKERFILE.read_text()

    dockerfile_changed = False
    conflict = False
    if upstream_dockerfile == baseline:
        print(f"upstream Dockerfile unchanged at {ref}")
    else:
        code, merged = merge(ours, baseline, upstream_dockerfile)
        if code == 0:
            DOCKERFILE.write_text(merged)
            BASELINE.write_text(upstream_dockerfile)
            dockerfile_changed = True
            print(f"merged upstream Dockerfile from {ref}")
        else:
            conflict = True
            CONFLICT.write_text(merged)
            print(f"conflict merging upstream Dockerfile from {ref}", file=sys.stderr)

    set_output(
        dockerfile_changed=str(dockerfile_changed).lower(),
        ref_changed=str(ref_changed).lower(),
        conflict=str(conflict).lower(),
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
