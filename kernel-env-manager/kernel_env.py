#!/usr/bin/env python3
"""Fetch and verify READY Cupid kernel build environment artifacts.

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
EXPECTED_RELEASE = "5.10.43-android12-9-gb8e472053352-ab8059253"
ROOT = pathlib.Path.home() / ".kernel-env-manager" / "cupid"
REQUIRED_FILES = (
    "files/.config",
    "files/Module.symvers",
    "files/abi_symbollist.raw",
    "files/kernel.release",
)


def request(url):
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
    }
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = "Bearer " + token
    req = urllib.request.Request(url, headers=headers)
    return urllib.request.urlopen(req, timeout=120)


def list_artifacts():
    url = f"https://api.github.com/repos/{REPO}/actions/artifacts?per_page=100"
    with request(url) as response:
        data = json.load(response)
    return sorted(
        (item for item in data.get("artifacts", [])
         if item.get("name") == ARTIFACT and not item.get("expired")),
        key=lambda item: item.get("created_at", ""),
        reverse=True,
    )


def safe_extract(zf, target):
    base = target.resolve()
    for item in zf.infolist():
        destination = (target / item.filename).resolve()
        if destination != base and base not in destination.parents:
            raise ValueError("Unsafe archive path: " + item.filename)
    target.mkdir(parents=True, exist_ok=True)
    zf.extractall(target)


def verify_tar_checksum(package):
    archive = package / "kernel-environment.tar.gz"
    checksum_file = package / "kernel-environment.tar.gz.sha256"
    if not archive.is_file() or not checksum_file.is_file():
        raise ValueError("The tar.gz archive or its SHA256 file is missing")
    fields = checksum_file.read_text().strip().split()
    if not fields or len(fields[0]) != 64:
        raise ValueError("Invalid tar.gz SHA256 record")
    digest = hashlib.sha256()
    with archive.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != fields[0].lower():
        raise ValueError("kernel-environment.tar.gz SHA256 mismatch")


def verify_files(package, manifest):
    if manifest.get("schema_version") != 1:
        raise ValueError("Unsupported manifest schema_version")
    if manifest.get("status") != "READY":
        raise ValueError("Build package is not READY: " + str(manifest.get("status")))

    kernel = manifest.get("kernel", {})
    built = kernel.get("built_release")
    expected = kernel.get("expected_release")
    if built != EXPECTED_RELEASE or expected != EXPECTED_RELEASE:
        raise ValueError(
            f"Kernel release mismatch: built={built!r}, expected={expected!r}; "
            f"manager requires {EXPECTED_RELEASE}"
        )

    if manifest.get("device", {}).get("codename") != "cupid":
        raise ValueError("Package device is not Xiaomi 12 cupid")

    source = manifest.get("source", {})
    for key in ("common_commit", "msm_kernel_commit", "build_commit"):
        if not source.get(key):
            raise ValueError("Manifest is missing pinned source revision: " + key)

    counts = manifest.get("header_counts", {})
    if counts.get("source_headers", 0) <= 0 or counts.get("generated_files", 0) <= 0:
        raise ValueError("Manifest reports missing source or generated headers")

    entries = manifest.get("files")
    if not isinstance(entries, dict) or not entries:
        raise ValueError("Manifest has no file integrity records")

    failures = []
    for rel, info in entries.items():
        path = (package / rel).resolve()
        if package.resolve() not in path.parents or not path.is_file():
            failures.append(rel + ": missing or unsafe")
            continue
        if path.stat().st_size != info.get("size_bytes"):
            failures.append(rel + ": size mismatch")
            continue
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        if digest.hexdigest() != info.get("sha256"):
            failures.append(rel + ": SHA-256 mismatch")

    for rel in REQUIRED_FILES:
        if rel not in entries:
            failures.append(rel + ": absent from manifest integrity records")
        elif not (package / rel).is_file() or (package / rel).stat().st_size == 0:
            failures.append(rel + ": missing or empty")

    source_header_roots = (
        package / "files/source/include",
        package / "files/source/arch/arm64/include",
    )
    generated_headers = package / "files/generated"
    if not any(
        root.is_dir() and any(p.is_file() for p in root.rglob("*"))
        for root in source_header_roots
    ):
        failures.append("source headers: directories missing or empty")
    if not generated_headers.is_dir() or not any(p.is_file() for p in generated_headers.rglob("*")):
        failures.append("generated headers: directory missing or empty")

    if failures:
        raise ValueError("\n".join(failures))
    verify_tar_checksum(package)
    return True


def download_one(artifact):
    ROOT.mkdir(parents=True, exist_ok=True)
    target = ROOT / str(artifact["id"])
    if target.exists():
        manifest_path = target / "manifest.json"
        if manifest_path.is_file():
            manifest = json.loads(manifest_path.read_text())
            verify_files(target, manifest)
            print("Already downloaded and verified:", target)
            return target
        raise FileExistsError(f"Existing package is not verifiable: {target}")

    tmp = ROOT / (str(artifact["id"]) + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    try:
        with request(artifact["archive_download_url"]) as response:
            archive = tmp / "artifact.zip"
            with archive.open("wb") as output:
                shutil.copyfileobj(response, output)

        with zipfile.ZipFile(archive) as zf:
            safe_extract(zf, tmp / "unpacked")

        candidates = list((tmp / "unpacked").rglob("manifest.json"))
        if len(candidates) != 1:
            raise ValueError("Expected exactly one manifest.json")
        package = candidates[0].parent
        manifest = json.loads(candidates[0].read_text())
        verify_files(package, manifest)
        os.replace(package, target)
        print("Downloaded and verified:", target)
        return target
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser(description="Cupid kernel environment archive manager")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="list available GitHub Actions environment archives")
    download_parser = sub.add_parser(
        "download", help="download the newest READY archive, skipping invalid newer archives"
    )
    download_parser.add_argument("--id", help="download a specific Actions artifact ID")
    verify_parser = sub.add_parser("verify", help="verify an already downloaded package")
    verify_parser.add_argument("package", help="package directory")
    args = parser.parse_args()

    if args.command == "list":
        for item in list_artifacts():
            print(
                f'{item["id"]}\t{item["created_at"]}\t'
                f'{item["size_in_bytes"]} bytes\t{item["name"]}'
            )
        return

    if args.command == "download":
        items = list_artifacts()
        if args.id:
            items = [item for item in items if str(item["id"]) == args.id]
            if not items:
                raise SystemExit("No matching non-expired environment artifact found.")
            download_one(items[0])
            return

        if not items:
            raise SystemExit("No non-expired environment artifacts found.")

        errors = []
        for item in items:
            try:
                download_one(item)
                return
            except (OSError, ValueError, urllib.error.URLError, zipfile.BadZipFile,
                    KeyError, TypeError) as exc:
                message = f'Artifact {item.get("id")}: {exc}'
                errors.append(message)
                print("SKIP:", message, file=sys.stderr)
        raise SystemExit(
            "No verified READY package was found. Checked newest to oldest:\n"
            + "\n".join(errors)
        )

    if args.command == "verify":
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
