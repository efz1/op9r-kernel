#!/usr/bin/env python3
"""resolve_bakasu_latest.py -- print a BakaSU release as "TAG<TAB>APK_URL".

Usage: resolve_bakasu_latest.py [REF]

  REF defaults to "latest" (the newest release). Pass a tag (e.g. v1.0.0) to
  resolve that specific release instead. Prints an empty line on failure so the
  caller can fall back to the pinned baseline in config/inputs.lock.

Used by 00_fetch.sh so the kernel and the manager come from the same release and
their version codes stay matched. Honors GITHUB_TOKEN / GH_TOKEN when present
(higher rate limit on CI).
"""
import json
import os
import sys
import urllib.request

REPO = "Baka-SU/BakaSU"


def main():
    ref = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] else "latest"
    if ref == "latest":
        url = "https://api.github.com/repos/%s/releases/latest" % REPO
    else:
        url = "https://api.github.com/repos/%s/releases/tags/%s" % (REPO, ref)
    req = urllib.request.Request(url, headers={
        "User-Agent": "op9r-kernel",
        "Accept": "application/vnd.github+json",
    })
    tok = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
    if tok:
        req.add_header("Authorization", "Bearer " + tok)
    try:
        data = json.load(urllib.request.urlopen(req, timeout=30))
    except Exception:
        print("\t")
        return
    tag = data.get("tag_name", "") or ""
    apk = ""
    for asset in data.get("assets", []):
        name = asset.get("name", "")
        if "arm64-v8a" in name and name.endswith(".apk"):
            apk = asset.get("browser_download_url", "")
            break
    print("%s\t%s" % (tag, apk))


if __name__ == "__main__":
    main()
