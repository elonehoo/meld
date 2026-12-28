"""Generate release notes without creating a separate GitHub release."""
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def version(info):
    tag = "v" + info["CFBundleShortVersionString"]
    if not re.fullmatch(r"v\d+\.\d+\.\d+", tag) or not info["CFBundleVersion"].isdigit():
        raise SystemExit("Expected a three-part version and an integer build number")
    return tag, int(info["CFBundleVersion"])


def generate(output):
    plist = "Resources/Info.plist"
    tag, build = version(plistlib.loads(Path(plist).read_bytes()))
    if os.getenv("GITHUB_REF_TYPE") == "tag" and os.getenv("GITHUB_REF_NAME") != tag:
        raise SystemExit(f"Release tag must match Info.plist ({tag})")

    # On a manual run GitHub creates the tag only after the DMG is verified.
    target = "HEAD"
    if git("tag", "--list", tag):
        if git("rev-list", "-1", tag) != git("rev-parse", "HEAD"):
            raise SystemExit(f"{tag} already points at another commit")
        target = tag
    try:
        previous = git("describe", "--tags", "--abbrev=0", "--match", "v[0-9]*.[0-9]*.[0-9]*",
                       "--exclude", "*-*", "--exclude", tag, target)
    except subprocess.CalledProcessError:
        raise SystemExit("No previous release found. Check the version and fetch the full tag history.")
    old_tag, old_build = version(plistlib.loads(git("show", f"{previous}:{plist}").encode()))
    if old_tag != previous or tuple(map(int, tag[1:].split("."))) <= tuple(map(int, old_tag[1:].split("."))):
        raise SystemExit(f"Release version must be newer than {previous}")
    if build <= old_build:
        raise SystemExit(f"Increment the build number above {old_build} with script/bump_version.sh")

    output.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([
        "npx", "--yes", "changelogithub@15.0.5", "--github", "elonehoo/meld",
        "--from", previous, "--to", target, "--output", str(output),
        *([] if os.getenv("GITHUB_ACTIONS") else ["--no-contributors"]),
    ], check=True)
    notes = output.read_text(encoding="utf-8")
    # Sparkle's Markdown renderer does not need GitHub's HTML spacing.
    notes = notes.replace("&nbsp;", "").replace("<samp>", "").replace("</samp>", "")
    if "*No significant changes*" in notes:
        # Older Meld commits have plain titles rather than feat/fix/perf prefixes.
        subjects = git("log", "--no-merges", "--format=%s", f"{previous}..{target}").splitlines()
        items = [f"- {title}" for title in subjects if not title.startswith("chore: release ")]
        notes = notes.replace("*No significant changes*", "\n".join(items) or "维护更新")
    notes = notes.replace(f"/compare/{previous}...{target}", f"/compare/{previous}...{tag}")
    output.write_text(notes.rstrip() + "\n", encoding="utf-8")


if __name__ == "__main__":
    generate(Path(sys.argv[1]))
