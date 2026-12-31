#!/usr/bin/env python3
"""Fetch and verify archived Cupid kernel build environments.

Requires Python 3.9+. Uses only the standard library.
Set GITHUB_TOKEN to a token with Actions: read permission for private repos.
"""
import argparse
import hashlib
import json
import os
import pathlib
import shutil
import sys
import urllib.error
import urllib.request
import zipfile

REPO = "FAY369958/cupid-droidspaces-kernel-clean"
ARTIFACT = "cupid-kernel-environment"
ROOT = pathlib.Path.home() / ".kernel-env-manager" / "cupid"

def request(url):
    headers = {"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, headers=headers)
    return urllib.request.urlopen(req, timeout=60)

def list_artifacts():
    url = f"https://api.github.com/repos/{REPO}/actions/artifacts?per_page=100"
    with request(url) as r:
        data = json.load(r)
    return [a for a in data.get("artifacts", [])
            if a.get("name") == ARTIFACT and not a.get("expired")]

def safe_extract(zf, target):
    base = target.resolve()
    for item in zf.infolist():
        dest = (target / item.filename).resolve()
        if dest != base and base not in dest.parents:
            raise ValueError("Unsafe archive path: " + item.filename)
    zf.extractall(target)

def download(artifact):
    ROOT.mkdir(parents=True, exist_ok=True)
    target = ROOT / str(artifact["id"])
    if target.exists():
        raise FileExistsError(f"Refusing to overwrite existing package: {target}")
    tmp = ROOT / (str(artifact["id"]) + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    try:
        with request(artifact["archive_download_url"]) as response:
            archive = tmp / "artifact.zip"
            with archive.open("wb") as out:
                shutil.copyfileobj(response, out)
        with zipfile.ZipFile(archive) as zf:
            safe_extract(zf, tmp / "unpacked")
        candidates = list((tmp / "unpacked").rglob("manifest.json"))
        if len(candidates) != 1:
            raise ValueError("Expected exactly one manifest.json")
        package = candidates[0].parent
        manifest = json.loads(candidates[0].read_text())
        if manifest.get("status") != "READY":
            raise ValueError("Build package is not READY: " + str(manifest.get("status")))
        verify_files(package, manifest)
        os.replace(package, target)
        print(target)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

def verify_files(package, manifest):
    failures = []
    for rel, info in manifest.get("files", {}).items():
        path = (package / rel).resolve()
        if package.resolve() not in path.parents or not path.is_file():
            failures.append(rel + ": missing or unsafe")
            continue
        if path.stat().st_size != info["size_bytes"]:
            failures.append(rel + ": size mismatch")
            continue
        h = hashlib.sha256()
        with path.open("rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                h.update(chunk)
        if h.hexdigest() != info["sha256"]:
            failures.append(rel + ": SHA-256 mismatch")
    if failures:
        raise ValueError("\n".join(failures))
    return True

def main():
    p = argparse.ArgumentParser(description="Cupid kernel environment archive manager")
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="list available GitHub Actions environment archives")
    d = sub.add_parser("download", help="download and verify the newest READY archive")
    d.add_argument("--id", help="specific Actions artifact ID")
    v = sub.add_parser("verify", help="verify an already downloaded package")
    v.add_argument("package", help="package directory")
    args = p.parse_args()

    if args.command == "list":
        for a in list_artifacts():
            print(f'{a["id"]}\t{a["created_at"]}\t{a["size_in_bytes"]} bytes\t{a["name"]}')
    elif args.command == "download":
        items = list_artifacts()
        if args.id:
            items = [a for a in items if str(a["id"]) == args.id]
        if not items:
            raise SystemExit("No matching non-expired environment artifact found.")
        download(sorted(items, key=lambda x: x["created_at"], reverse=True)[0])
    elif args.command == "verify":
        package = pathlib.Path(args.package).resolve()
        manifest = json.loads((package / "manifest.json").read_text())
        verify_files(package, manifest)
        print("SHA256_OK")
        print("STATUS=" + str(manifest.get("status")))
        print("KERNEL_RELEASE=" + str(manifest.get("kernel", {}).get("built_release")))

if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, urllib.error.URLError, zipfile.BadZipFile) as exc:
        print("ERROR:", exc, file=sys.stderr)
        raise SystemExit(1)
