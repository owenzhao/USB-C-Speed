#!/usr/bin/env python3
"""Print the single app version and build number configured in the Xcode project."""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PBXPROJ = ROOT / "USB-C Speed.xcodeproj" / "project.pbxproj"


def main() -> int:
    text = PBXPROJ.read_text(encoding="utf-8")
    versions = sorted(set(re.findall(r"\bMARKETING_VERSION = ([^;]+);", text)))
    builds = sorted(set(re.findall(r"\bCURRENT_PROJECT_VERSION = ([^;]+);", text)))
    if len(versions) != 1 or len(builds) != 1:
        print(
            "Expected exactly one MARKETING_VERSION and one CURRENT_PROJECT_VERSION in "
            f"{PBXPROJ.name}, got {versions} and {builds}",
            file=sys.stderr,
        )
        return 1
    version = versions[0].strip().strip('"')
    build = builds[0].strip().strip('"')
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        print(f"MARKETING_VERSION {version!r} is not X.Y.Z", file=sys.stderr)
        return 1
    if not re.fullmatch(r"[1-9]\d*", build):
        print(f"CURRENT_PROJECT_VERSION {build!r} is not a positive integer", file=sys.stderr)
        return 1
    print(f"{version} {build}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
