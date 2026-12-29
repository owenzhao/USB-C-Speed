#!/usr/bin/env python3
"""Check that the first Sparkle appcast item points at the expected release."""

from __future__ import annotations

import argparse
import sys
from pathlib import Path
from xml.etree import ElementTree

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def fail(message: str) -> None:
    print(f"verify-appcast: error: {message}", file=sys.stderr)
    raise SystemExit(1)


def text_of(element: ElementTree.Element | None) -> str:
    return "" if element is None or element.text is None else element.text.strip()


def sparkle_name(name: str) -> str:
    return f"{{{SPARKLE_NS}}}{name}"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--url", required=True)
    parser.add_argument("--length", required=True)
    parser.add_argument("--signature", required=True)
    args = parser.parse_args()

    try:
        root = ElementTree.fromstring(args.path.read_bytes())
    except (OSError, ElementTree.ParseError) as exc:
        fail(f"cannot read {args.path}: {exc}")
    channel = root.find("channel")
    if channel is None:
        fail(f"{args.path} has no <channel>")
    items = channel.findall("item")
    if not items:
        fail(f"{args.path} has no items")

    first = items[0]
    enclosure = first.find("enclosure")
    if enclosure is None:
        fail(f"{args.path}: first item has no enclosure")

    problems: list[str] = []
    actual_build = text_of(first.find(sparkle_name("version")))
    if actual_build != args.build:
        problems.append(f"sparkle:version is {actual_build!r}, expected {args.build!r}")
    short_version = text_of(first.find(sparkle_name("shortVersionString")))
    if short_version != args.version:
        problems.append(f"sparkle:shortVersionString is {short_version!r}, expected {args.version!r}")
    title = text_of(first.find("title"))
    if title != args.version:
        problems.append(f"title is {title!r}, expected {args.version!r}")
    if enclosure.get("url") != args.url:
        problems.append(f"enclosure url is {enclosure.get('url')!r}, expected {args.url!r}")
    if enclosure.get("length") != args.length:
        problems.append(f"enclosure length is {enclosure.get('length')!r}, expected {args.length!r}")
    if enclosure.get("type") != "application/octet-stream":
        problems.append(f"enclosure type is {enclosure.get('type')!r}")
    if enclosure.get(sparkle_name("edSignature")) != args.signature:
        problems.append("enclosure sparkle:edSignature does not match")
    matching = [item for item in items if text_of(item.find(sparkle_name("version"))) == args.build]
    if len(matching) != 1:
        problems.append(f"expected exactly one item for build {args.build}, found {len(matching)}")

    if problems:
        fail(f"{args.path}: " + "; ".join(problems))
    print(
        f"verify-appcast: OK - {args.path}: first item is {args.version} (build {args.build}), "
        f"{len(items) - 1} older item(s) retained"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
