#!/usr/bin/env python3
"""Bump the app version in project.yml and print it as "MARKETING BUILD".

Version style kept from the hand-bumped history (v2.93 / v2.94):
  CFBundleShortVersionString  "2.94" -> "2.95"
  CFBundleVersion             "294"  -> "295"    (major * 100 + minor)
When the minor passes 99 it rolls into the major: 2.99 -> 3.0 ("300"), so
CFBundleVersion never stops being monotonic.

Called by .github/workflows/build.yml before xcodegen runs, which is what
lets a release ship without a hand-made "version bump" commit.
"""
import re
import sys
from pathlib import Path


def main() -> int:
    path = Path(sys.argv[1] if len(sys.argv) > 1 else "project.yml")
    text = path.read_text(encoding="utf-8")

    short = re.search(r'(CFBundleShortVersionString:\s*")(\d+)\.(\d+)(")', text)
    if not short:
        print(f"bump_version: CFBundleShortVersionString not found in {path}",
              file=sys.stderr)
        return 1

    major, minor = int(short.group(2)), int(short.group(3)) + 1
    if minor > 99:
        major, minor = major + 1, 0
    marketing = f"{major}.{minor}"
    build = str(major * 100 + minor)

    text = text[:short.start()] + short.group(1) + marketing + short.group(4) + text[short.end():]
    text, count = re.subn(r'(CFBundleVersion:\s*")\d+(")', r"\g<1>" + build + r"\g<2>",
                          text, count=1)
    if count != 1:
        print(f"bump_version: CFBundleVersion not found in {path}", file=sys.stderr)
        return 1

    path.write_text(text, encoding="utf-8")
    print(f"{marketing} {build}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
