#!/usr/bin/env python3
"""Add the newest release as the first item of the Sparkle appcast.

Existing items are kept byte for byte; only the new <item> block is inserted.
Running the script again for the same build is a no-op when the metadata matches.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import tempfile
from datetime import datetime, timezone
from email.utils import format_datetime, parsedate_to_datetime
from pathlib import Path
from xml.etree import ElementTree
from xml.sax.saxutils import escape, quoteattr

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ITEM_INDENT = " " * 8
FIELD_INDENT = " " * 12
DEFAULT_LINK = "https://owenzhao.github.io/USB-C-Speed/"


def fail(message: str) -> None:
    print(f"update-appcast: error: {message}", file=sys.stderr)
    raise SystemExit(1)


def text_of(element: ElementTree.Element | None) -> str:
    return "" if element is None or element.text is None else element.text.strip()


def sparkle_child(item: ElementTree.Element, name: str) -> ElementTree.Element | None:
    return item.find(f"{{{SPARKLE_NS}}}{name}")


def load_items(text: str) -> list[ElementTree.Element]:
    root = ElementTree.fromstring(text)
    channel = root.find("channel")
    if channel is None:
        raise ValueError("appcast has no <channel>")
    return channel.findall("item")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--minimum-system-version", required=True)
    parser.add_argument("--url", required=True)
    parser.add_argument("--length", required=True)
    parser.add_argument("--signature", required=True)
    parser.add_argument("--pub-date", default=None)
    args = parser.parse_args()

    if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        fail(f"invalid version {args.version!r}")
    if not re.fullmatch(r"[1-9]\d*", args.build):
        fail(f"invalid build {args.build!r}")
    if not re.fullmatch(r"[1-9]\d*", args.length):
        fail(f"invalid length {args.length!r}")
    if not re.fullmatch(r"\d+(\.\d+)*", args.minimum_system_version):
        fail(f"invalid minimum system version {args.minimum_system_version!r}")
    if not args.url.startswith("https://"):
        fail(f"download URL must use https: {args.url!r}")
    if not re.fullmatch(r"[A-Za-z0-9+/]+={0,2}", args.signature):
        fail("signature is not base64")

    path = args.path
    if not path.is_file():
        fail(f"appcast not found: {path}")
    text = path.read_bytes().decode("utf-8")
    try:
        items = load_items(text)
    except (ElementTree.ParseError, ValueError) as exc:
        fail(f"cannot parse {path}: {exc}")
    if not items:
        fail(f"{path} has no existing items")

    first = items[0]
    link = text_of(first.find("link")) or DEFAULT_LINK

    if args.pub_date is None:
        pub_date = format_datetime(datetime.now(timezone.utc))
    else:
        try:
            parsedate_to_datetime(args.pub_date)
        except (TypeError, ValueError, IndexError):
            fail(f"invalid --pub-date {args.pub_date!r}")
        pub_date = args.pub_date

    existing = {text_of(sparkle_child(item, "version")): item for item in items}
    if args.build in existing:
        item = existing[args.build]
        enclosure = item.find("enclosure")
        same = (
            text_of(sparkle_child(item, "shortVersionString")) == args.version
            and text_of(sparkle_child(item, "minimumSystemVersion")) == args.minimum_system_version
            and enclosure is not None
            and enclosure.get("url") == args.url
            and enclosure.get("length") == args.length
            and enclosure.get("type") == "application/octet-stream"
            and enclosure.get(f"{{{SPARKLE_NS}}}edSignature") == args.signature
        )
        if same:
            print(f"{path}: build {args.build} ({args.version}) is already in the feed; no change")
            return 0
        fail(f"build {args.build} is already present in {path} with different metadata; refusing to overwrite")

    builds: list[int] = []
    for item in items:
        value = text_of(sparkle_child(item, "version"))
        if not re.fullmatch(r"\d+", value):
            fail(f"existing item has an unexpected sparkle:version {value!r}")
        builds.append(int(value))
    maximum = max(builds)
    if int(args.build) <= maximum:
        fail(f"build {args.build} is not newer than the latest existing build {maximum}")

    lines = [
        f"{ITEM_INDENT}<item>",
        f"{FIELD_INDENT}<title>{escape(args.version)}</title>",
        f"{FIELD_INDENT}<pubDate>{escape(pub_date)}</pubDate>",
        f"{FIELD_INDENT}<sparkle:version>{escape(args.build)}</sparkle:version>",
        f"{FIELD_INDENT}<sparkle:shortVersionString>{escape(args.version)}</sparkle:shortVersionString>",
        f"{FIELD_INDENT}<sparkle:minimumSystemVersion>{escape(args.minimum_system_version)}</sparkle:minimumSystemVersion>",
        f"{FIELD_INDENT}<link>{escape(link)}</link>",
        f"{FIELD_INDENT}<enclosure url={quoteattr(args.url)} length={quoteattr(args.length)} type=\"application/octet-stream\" sparkle:edSignature={quoteattr(args.signature)}/>",
        f"{ITEM_INDENT}</item>",
    ]
    item_text = "\n".join(lines) + "\n"

    channel_at = text.find("<channel>")
    item_at = text.find(f"\n{ITEM_INDENT}<item>", channel_at) if channel_at != -1 else -1
    if channel_at == -1 or item_at == -1:
        fail("could not locate the first <item> inside <channel>")
    insert_at = item_at + 1
    new_text = text[:insert_at] + item_text + text[insert_at:]

    try:
        new_items = load_items(new_text)
    except (ElementTree.ParseError, ValueError) as exc:
        fail(f"refusing to write an appcast that no longer parses: {exc}")
    if len(new_items) != len(items) + 1:
        fail("refusing to write: item count changed unexpectedly")
    if text_of(sparkle_child(new_items[0], "version")) != args.build:
        fail("refusing to write: the new item is not first")
    if new_text[insert_at + len(item_text):] != text[insert_at:]:
        fail("refusing to write: existing items would change")

    descriptor, temp_name = tempfile.mkstemp(prefix=path.name + ".", suffix=".tmp", dir=path.parent)
    try:
        with os.fdopen(descriptor, "wb") as handle:
            handle.write(new_text.encode("utf-8"))
        os.chmod(temp_name, path.stat().st_mode & 0o777)
        os.replace(temp_name, path)
    except BaseException:
        if os.path.exists(temp_name):
            os.unlink(temp_name)
        raise

    print(f"{path}: added build {args.build} ({args.version}) as the first item")
    return 0


if __name__ == "__main__":
    sys.exit(main())
