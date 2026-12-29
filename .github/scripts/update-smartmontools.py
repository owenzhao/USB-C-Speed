#!/usr/bin/env python3
"""Update USB-C Speed to a new stable smartmontools release.

Checks the latest stable upstream release, rebuilds and verifies the bundled
smartctl through scripts/update-smartmontools.sh, updates the version pins,
third-party notices, Xcode project version and release notes, verifies an
unsigned universal Release build, then pushes the automation branch and opens
or updates a single pull request. The pull request is never merged here.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PBXPROJ = ROOT / "USB-C Speed.xcodeproj" / "project.pbxproj"
VENDOR = ROOT / "vendor" / "smartmontools"
UPDATE_SCRIPT = ROOT / "scripts" / "update-smartmontools.sh"
NOTICES = ROOT / "THIRD_PARTY_NOTICES.md"
NOTES_DIR = ROOT / ".github" / "release-notes"
BRANCH = "automation/smartmontools"
API = "https://api.github.com"
REPO = os.environ.get("GITHUB_REPOSITORY", "owenzhao/USB-C-Speed")
USER_AGENT = "USB-C-Speed-release-automation"


def log(message: str) -> None:
    print(message, flush=True)


def fail(message: str) -> None:
    print(f"update-smartmontools: error: {message}", file=sys.stderr, flush=True)
    raise SystemExit(1)


def run(args: list[str], *, capture: bool = False, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
    if capture:
        result = subprocess.run(args, cwd=ROOT, text=True, capture_output=True, env=env)
        if result.returncode != 0:
            sys.stderr.write(result.stdout)
            sys.stderr.write(result.stderr)
            fail(f"command failed ({result.returncode}): {' '.join(args)}")
        return result
    log("+ " + " ".join(args))
    result = subprocess.run(args, cwd=ROOT, text=True, env=env)
    if result.returncode != 0:
        fail(f"command failed ({result.returncode}): {' '.join(args)}")
    return result


def api_get(url: str) -> object:
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": USER_AGENT,
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if token and url.startswith(API):
        headers["Authorization"] = f"Bearer {token}"
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as exc:
        fail(f"GitHub API request failed with HTTP {exc.code}: {url}")
    except (urllib.error.URLError, TimeoutError, ValueError) as exc:
        fail(f"GitHub API request failed: {url}: {exc}")


def download(url: str, destination: Path) -> None:
    request = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    log(f"Downloading {url}")
    try:
        with urllib.request.urlopen(request, timeout=300) as response, destination.open("wb") as handle:
            shutil.copyfileobj(response, handle)
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        fail(f"download failed: {url}: {exc}")


def stable_releases() -> list[dict]:
    releases: list[dict] = []
    page = 1
    while True:
        batch = api_get(f"{API}/repos/smartmontools/smartmontools/releases?per_page=100&page={page}")
        if not isinstance(batch, list):
            fail("unexpected response while listing smartmontools releases")
        releases.extend(batch)
        if len(batch) < 100:
            break
        page += 1
        if page > 10:
            fail("too many pages of smartmontools releases")

    candidates: list[dict] = []
    for release in releases:
        if release.get("draft") or release.get("prerelease"):
            continue
        match = re.fullmatch(r"RELEASE_(\d+(?:_\d+)+)", release.get("tag_name", ""))
        if not match:
            continue
        version = ".".join(match.group(1).split("_"))
        assets = {asset["name"]: asset for asset in release.get("assets", [])}
        archive = f"smartmontools-{version}.tar.gz"
        if archive not in assets or f"{archive}.md5" not in assets:
            continue
        candidates.append({
            "version": version,
            "key": tuple(int(part) for part in version.split(".")),
            "assets": assets,
            "archive": archive,
        })
    if not candidates:
        fail("no stable smartmontools release with a .tar.gz and .md5 asset was found")
    return sorted(candidates, key=lambda candidate: candidate["key"])


def build_and_verify(work: Path) -> str:
    derived = work / "DerivedData"
    derived.mkdir(parents=True, exist_ok=True)
    log_path = work / "xcodebuild.log"
    command = [
        "xcodebuild",
        "-project", "USB-C Speed.xcodeproj",
        "-scheme", "USB-C Speed",
        "-configuration", "Release",
        "-destination", "generic/platform=macOS",
        "-derivedDataPath", str(derived),
        "CODE_SIGNING_ALLOWED=NO",
        "CODE_SIGNING_REQUIRED=NO",
        "DEVELOPMENT_TEAM=96NM39SGJ5",
        "ARCHS=arm64 x86_64",
        "ONLY_ACTIVE_ARCH=NO",
        "build",
    ]
    log("+ " + " ".join(command))
    with log_path.open("w", encoding="utf-8") as handle:
        result = subprocess.run(command, cwd=ROOT, stdout=handle, stderr=subprocess.STDOUT, text=True)
    lines = log_path.read_text(encoding="utf-8", errors="replace").splitlines()
    if result.returncode != 0:
        print("\n".join(lines[-60:]), file=sys.stderr)
        fail("unsigned universal Release build failed")
    log("\n".join(lines[-3:]))
    app = derived / "Build" / "Products" / "Release" / "USB-C Speed.app"
    verify = run(["bash", str(ROOT / ".github" / "scripts" / "verify-build.sh"), str(app)], capture=True)
    log(verify.stdout.strip())
    return verify.stdout.strip()


def pr_body(
    new_app_version: str,
    new_build: str,
    old_version: str,
    new_version: str,
    old_sha: str,
    new_sha: str,
    new_tag: str,
    verify_output: str,
) -> str:
    lines = [
        f"Automated update of the bundled `smartctl` from smartmontools {old_version} to {new_version}.",
        "",
        f"- App version: {new_app_version} (Build {new_build})",
        f"- Bundled `smartctl`: {new_version} (universal: arm64 + x86_64)",
        f"- Upstream release: https://github.com/smartmontools/smartmontools/releases/tag/{new_tag}",
        f"- Source archive SHA-256: `{new_sha}` (previous: `{old_sha}`)",
        "",
        "### What this workflow changed",
        "",
        "- Rebuilt and reinstalled `smartctl` with `scripts/update-smartmontools.sh` after verifying the upstream MD5 and the pinned SHA-256; the script also smoke-tested the binary and its system-only dependencies.",
        "- Replaced the vendored source archive and updated `vendor/smartmontools/VERSION` and `vendor/smartmontools/SOURCE_SHA256`.",
        "- Updated the version and SHA-256 pins in `scripts/update-smartmontools.sh` and the references in `THIRD_PARTY_NOTICES.md`.",
        f"- Bumped `MARKETING_VERSION` to {new_app_version} and `CURRENT_PROJECT_VERSION` to {new_build}.",
        f"- Added `.github/release-notes/{new_app_version}.md`.",
        "",
        "### Verification run by this workflow",
        "",
        "```text",
        verify_output,
        "```",
        "",
        "This branch is updated in place by later runs of the updater workflow. It is not merged automatically.",
        "",
        "Merging to `main` triggers the Release workflow, which builds, signs, notarizes and publishes the app and updates the Sparkle feed. The CI checks for this pull request do not run automatically because the branch is pushed with the workflow token; the verification above is what the updater ran before opening it.",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="update, build and verify the working tree without committing, pushing or touching a pull request",
    )
    args = parser.parse_args()

    current_version = (VENDOR / "VERSION").read_text(encoding="utf-8").strip()
    old_sha = (VENDOR / "SOURCE_SHA256").read_text(encoding="utf-8").strip()
    if not re.fullmatch(r"\d+(\.\d+)+", current_version):
        fail(f"unexpected vendored smartmontools version {current_version!r}")
    current_key = tuple(int(part) for part in current_version.split("."))

    releases = stable_releases()
    latest = releases[-1]
    if latest["key"] <= current_key:
        log(
            f"smartmontools {latest['version']} is the latest stable release and "
            f"{current_version} is already vendored. Nothing to do."
        )
        return 0
    new_version = latest["version"]
    new_tag = "RELEASE_" + "_".join(new_version.split("."))
    log(f"New stable smartmontools release: {new_version} (currently vendored: {current_version})")

    project_text = PBXPROJ.read_text(encoding="utf-8")
    marketing_values = re.findall(r"(?m)^(\s*MARKETING_VERSION = )([^;]+)(;)$", project_text)
    build_values = re.findall(r"(?m)^(\s*CURRENT_PROJECT_VERSION = )([^;]+)(;)$", project_text)
    if not marketing_values or not build_values:
        fail("could not read MARKETING_VERSION / CURRENT_PROJECT_VERSION from the Xcode project")
    if len({value for _, value, _ in marketing_values}) != 1 or len({value for _, value, _ in build_values}) != 1:
        fail("MARKETING_VERSION / CURRENT_PROJECT_VERSION differ between build configurations")
    old_app_version = marketing_values[0][1].strip().strip('"')
    old_build = build_values[0][1].strip().strip('"')
    match = re.fullmatch(r"(\d+)\.(\d+)\.(\d+)", old_app_version)
    if not match or not re.fullmatch(r"[1-9]\d*", old_build):
        fail(f"unexpected app version {old_app_version!r} (build {old_build!r})")
    new_app_version = f"{match.group(1)}.{match.group(2)}.{int(match.group(3)) + 1}"
    new_build = str(int(old_build) + 1)
    notes_path = NOTES_DIR / f"{new_app_version}.md"
    if notes_path.exists():
        fail(f"release notes already exist for {new_app_version}: {notes_path.relative_to(ROOT)}")

    if not args.dry_run:
        status = run(["git", "status", "--porcelain"], capture=True).stdout.strip()
        if status:
            fail("the working tree is not clean; refusing to prepare an automation commit")

    work = Path(tempfile.mkdtemp(prefix="usbc-smartmontools-"))
    try:
        archive_name = latest["archive"]
        archive_path = work / archive_name
        md5_path = work / f"{archive_name}.md5"
        download(latest["assets"][archive_name]["browser_download_url"], archive_path)
        download(latest["assets"][f"{archive_name}.md5"]["browser_download_url"], md5_path)
        expected_md5 = md5_path.read_text(encoding="utf-8").split()[0].lower()
        if not re.fullmatch(r"[0-9a-f]{32}", expected_md5):
            fail("the upstream .md5 asset does not contain an MD5 digest")
        actual_md5 = hashlib.md5(archive_path.read_bytes()).hexdigest()
        if actual_md5 != expected_md5:
            fail(f"MD5 mismatch for {archive_name}: upstream says {expected_md5}, downloaded file is {actual_md5}")
        new_sha = hashlib.sha256(archive_path.read_bytes()).hexdigest()
        log(f"Verified upstream MD5 for {archive_name}; SHA-256 is {new_sha}")

        cached = VENDOR / archive_name
        shutil.copyfile(archive_path, cached)
        env = os.environ.copy()
        env["SMARTMONTOOLS_VERSION"] = new_version
        env["SMARTMONTOOLS_SHA256"] = new_sha
        run(["bash", str(UPDATE_SCRIPT)], env=env)

        if (VENDOR / "VERSION").read_text(encoding="utf-8").strip() != new_version:
            fail("scripts/update-smartmontools.sh did not record the new version")
        if (VENDOR / "SOURCE_SHA256").read_text(encoding="utf-8").strip() != new_sha:
            fail("scripts/update-smartmontools.sh did not record the new SHA-256")
        if hashlib.md5(cached.read_bytes()).hexdigest() != expected_md5:
            fail("the vendored source archive no longer matches the upstream MD5")
        if not (VENDOR / "smartctl").is_file():
            fail("scripts/update-smartmontools.sh did not install smartctl")
        old_archive = VENDOR / f"smartmontools-{current_version}.tar.gz"
        if old_archive != cached and old_archive.exists():
            old_archive.unlink()
            log(f"Removed superseded source archive {old_archive.relative_to(ROOT)}")

        script_text = UPDATE_SCRIPT.read_text(encoding="utf-8")
        for old_pin, new_pin, label in [
            (f"SMARTMONTOOLS_VERSION:-{current_version}}}", f"SMARTMONTOOLS_VERSION:-{new_version}}}", "version"),
            (f"SMARTMONTOOLS_SHA256:-{old_sha}}}", f"SMARTMONTOOLS_SHA256:-{new_sha}}}", "SHA-256"),
        ]:
            if script_text.count(old_pin) != 1:
                fail(f"expected exactly one default {label} pin in scripts/update-smartmontools.sh")
            script_text = script_text.replace(old_pin, new_pin)
        UPDATE_SCRIPT.write_text(script_text, encoding="utf-8")

        notices_text = NOTICES.read_text(encoding="utf-8")
        old_tag = "RELEASE_" + "_".join(current_version.split("."))
        if notices_text.count(old_tag) != 1:
            fail(f"expected exactly one {old_tag} reference in THIRD_PARTY_NOTICES.md")
        notices_text = notices_text.replace(old_tag, new_tag)
        if notices_text.count(old_sha) != 1:
            fail("expected exactly one previous SHA-256 in THIRD_PARTY_NOTICES.md")
        notices_text = notices_text.replace(old_sha, new_sha)
        old_archive_name = f"smartmontools-{current_version}.tar.gz"
        new_archive_name = f"smartmontools-{new_version}.tar.gz"
        if old_archive_name not in notices_text:
            fail("THIRD_PARTY_NOTICES.md does not link to the previous source archive")
        notices_text = notices_text.replace(old_archive_name, new_archive_name)
        version_pattern = re.compile(r"(?<![0-9.])" + re.escape(current_version) + r"(?![0-9.])")
        notices_text, version_count = version_pattern.subn(new_version, notices_text)
        if version_count == 0:
            fail("THIRD_PARTY_NOTICES.md does not mention the previous smartmontools version")
        NOTICES.write_text(notices_text, encoding="utf-8")
        log(f"Updated THIRD_PARTY_NOTICES.md ({version_count} version references)")

        project_text, version_count = re.subn(
            r"(?m)^(\s*MARKETING_VERSION = )([^;]+)(;)$",
            lambda found: f"{found.group(1)}{new_app_version}{found.group(3)}",
            project_text,
        )
        project_text, build_count = re.subn(
            r"(?m)^(\s*CURRENT_PROJECT_VERSION = )([^;]+)(;)$",
            lambda found: f"{found.group(1)}{new_build}{found.group(3)}",
            project_text,
        )
        if version_count != len(marketing_values) or build_count != len(build_values):
            fail("unexpected number of version settings in the Xcode project")
        PBXPROJ.write_text(project_text, encoding="utf-8")
        project_version = run(["python3", str(ROOT / ".github" / "scripts" / "project-version.py")], capture=True).stdout.strip()
        if project_version != f"{new_app_version} {new_build}":
            fail(f"project version check returned {project_version!r}")
        log(f"App version is now {new_app_version} (build {new_build})")

        NOTES_DIR.mkdir(parents=True, exist_ok=True)
        notes_path.write_text(
            "\n".join([
                "## What's New",
                "",
                f"- Updated bundled `smartctl` from smartmontools {current_version} to {new_version}.",
                f"- Upstream release: <https://github.com/smartmontools/smartmontools/releases/tag/{new_tag}>",
                f"- Version {new_app_version} (Build {new_build}).",
                "",
            ]),
            encoding="utf-8",
        )

        verify_output = build_and_verify(work)

        if args.dry_run:
            log("Dry run: the working tree was updated and verified in place; nothing was committed, pushed or opened.")
            return 0

        commit_title = f"Prepare USB-C Speed {new_app_version} with smartctl {new_version}"
        run(["git", "checkout", "-B", BRANCH])
        run([
            "git", "add", "-A",
            "vendor/smartmontools",
            "scripts/update-smartmontools.sh",
            str(NOTICES.relative_to(ROOT)),
            str(PBXPROJ.relative_to(ROOT)),
            str(notes_path.relative_to(ROOT)),
        ])
        staged = run(["git", "diff", "--cached", "--name-only"], capture=True).stdout.split()
        if not staged:
            fail("nothing to commit after the update")
        log("Staged files: " + ", ".join(staged))
        run(["git", "commit", "-m", commit_title])

        remote = run(["git", "ls-remote", "--heads", "origin", BRANCH], capture=True).stdout.strip()
        observed = remote.split()[0] if remote else ""
        if observed:
            run(["git", "fetch", "--depth=1", "origin", f"refs/heads/{BRANCH}:refs/remotes/origin/{BRANCH}"])
            local_tree = run(["git", "rev-parse", "HEAD^{tree}"], capture=True).stdout.strip()
            remote_tree = run(["git", "rev-parse", f"origin/{BRANCH}^{{tree}}"], capture=True).stdout.strip()
            if local_tree == remote_tree:
                log(f"Remote branch {BRANCH} already has this tree; not pushing again.")
            else:
                run(["git", "push", f"--force-with-lease=refs/heads/{BRANCH}:{observed}", "origin", f"HEAD:refs/heads/{BRANCH}"])
        else:
            run(["git", "push", "origin", f"HEAD:refs/heads/{BRANCH}"])

        gh = shutil.which("gh")
        if not gh:
            fail("gh is required to create or update the pull request")
        body_path = work / "pr-body.md"
        body_path.write_text(
            pr_body(new_app_version, new_build, current_version, new_version, old_sha, new_sha, new_tag, verify_output),
            encoding="utf-8",
        )
        existing = run(
            [gh, "pr", "list", "--head", BRANCH, "--state", "open", "--json", "number", "--jq", ".[0].number // empty"],
            capture=True,
        ).stdout.strip()
        if existing:
            log(f"Updating existing pull request #{existing}")
            run([gh, "pr", "edit", existing, "--title", commit_title, "--body-file", str(body_path)])
            url = run([gh, "pr", "view", existing, "--json", "url", "--jq", ".url"], capture=True).stdout.strip()
        else:
            log("Opening a new pull request")
            created = run([
                gh, "pr", "create", "--base", "main", "--head", BRANCH, "--title", commit_title, "--body-file", str(body_path),
            ], capture=True)
            log(created.stdout.strip())
            url = created.stdout.strip().splitlines()[-1] if created.stdout.strip() else ""
        log(f"Pull request: {url}")
        return 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
