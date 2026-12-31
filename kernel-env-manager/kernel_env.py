#!/usr/bin/env python3
"""Download, verify, and safely restore Cupid kernel environment artifacts.

Python 3.9+, standard library only. Set GITHUB_TOKEN for private repositories.
"""
import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.error
import urllib.request
import zipfile

REPO = "FAY369958/cupid-droidspaces-kernel-clean"
ARTIFACT = "cupid-kernel-environment"
EXPECTED_RELEASE = "5.10.43-android12-9-gb8e472053352-ab8059253"
ROOT = pathlib.Path.home() / ".kernel-env-manager" / "cupid"
EXPECTED_PINS = {
    "manifest_commit": "7d9349bab4a9ab8b6a4e1eb226a60a46968c6cb7",
    "common_commit": "061410a787bbe35cea1e70c63daf597323f8cd2c",
    "msm_kernel_commit": "21035f5aafbbfd2f59b596e008d78b3f3c767709",
    "build_commit": "8488cc7b670607aa652310cf8eac6a92047b77f1",
    "script_commit": "0e02eb51742f88a14153c1193f47b3ec1f8172fa",
    "droidspaces_commit": "0595f961392fe755ef0da6dacc592064d41cc3a7",
}
REQUIRED_FILES = (
    "files/.config", "files/Module.symvers",
    "files/abi_symbollist.raw", "files/kernel.release",
)
EXPECTED_TOP_LEVEL = {"files", "manifest.json", "kernel-environment.tar.gz",
                      "kernel-environment.tar.gz.sha256"}


def request(url):
    headers = {"Accept": "application/vnd.github+json",
               "X-GitHub-Api-Version": "2022-11-28"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = "Bearer " + token
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=120)


def list_artifacts():
    url = f"https://api.github.com/repos/{REPO}/actions/artifacts?per_page=100"
    with request(url) as response:
        data = json.load(response)
    return sorted((item for item in data.get("artifacts", [])
                   if item.get("name") == ARTIFACT and not item.get("expired")),
                  key=lambda item: item.get("created_at", ""), reverse=True)


def digest_file(path):
    h = hashlib.sha256()
    with pathlib.Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def safe_extract_zip(zf, target):
    base = target.resolve()
    for item in zf.infolist():
        dest = (target / item.filename).resolve()
        if dest != base and base not in dest.parents:
            raise ValueError("Unsafe ZIP path: " + item.filename)
        if item.is_dir() and item.filename.startswith("/"):
            raise ValueError("Absolute ZIP directory path")
    target.mkdir(parents=True, exist_ok=True)
    zf.extractall(target)


def verify_tar(package):
    archive = package / "kernel-environment.tar.gz"
    checksum_file = package / "kernel-environment.tar.gz.sha256"
    if not archive.is_file() or not checksum_file.is_file():
        raise ValueError("tar.gz or checksum file is missing")
    fields = checksum_file.read_text().strip().split()
    if len(fields) < 1 or len(fields[0]) != 64 or digest_file(archive) != fields[0].lower():
        raise ValueError("tar.gz SHA-256 mismatch")
    expected = {"manifest.json"}
    expected.update(p.relative_to(package).as_posix()
                    for p in (package / "files").rglob("*") if p.is_file())
    with tarfile.open(archive, "r:gz") as tf:
        members = tf.getmembers()
        names = set()
        for member in members:
            name = pathlib.PurePosixPath(member.name)
            if name.is_absolute() or ".." in name.parts or not (member.isfile() or member.isdir()):
                raise ValueError("Unsafe tar member: " + member.name)
            if member.isfile():
                names.add(name.as_posix())
        if names != expected:
            raise ValueError("tar.gz contents do not match the staged files/ and manifest")


def verify_files(package, manifest, artifact_digest=None, zip_path=None):
    if {p.name for p in package.iterdir()} != EXPECTED_TOP_LEVEL:
        raise ValueError("Unexpected or missing package top-level entries")
    if manifest.get("schema_version") != 2:
        raise ValueError("Only manifest schema_version 2 is accepted")
    if manifest.get("status") != "READY":
        raise ValueError("Package is not READY: " + str(manifest.get("status")))
    if manifest.get("device", {}).get("codename") != "cupid":
        raise ValueError("Package device is not Xiaomi 12 cupid")
    kernel = manifest.get("kernel", {})
    if kernel.get("expected_release") != EXPECTED_RELEASE or kernel.get("built_release") != EXPECTED_RELEASE:
        raise ValueError("Kernel release does not match the pinned Cupid target")

    source = manifest.get("source", {})
    actual_pins = source.get("revisions", {})
    declared_pins = source.get("expected_revisions", {})
    if declared_pins != EXPECTED_PINS:
        raise ValueError("Manifest expected source pins differ from manager pins")
    for key, expected in EXPECTED_PINS.items():
        if actual_pins.get(key) != expected:
            raise ValueError("Source revision mismatch: " + key)

    build = manifest.get("build", {})
    if build.get("kernel_build_status") != "success":
        raise ValueError("Kernel build did not succeed")
    if manifest.get("missing_required"):
        raise ValueError("Manifest lists missing requirements")

    entries = manifest.get("files")
    if not isinstance(entries, dict) or not entries:
        raise ValueError("Manifest has no file integrity records")
    actual_paths = {p.relative_to(package).as_posix()
                    for p in (package / "files").rglob("*") if p.is_file()}
    if actual_paths != {p for p in entries if p.startswith("files/")}:
        raise ValueError("Staged file set differs from manifest")
    for rel, info in entries.items():
        path = (package / rel).resolve()
        if package.resolve() not in path.parents or not path.is_file():
            raise ValueError("Missing or unsafe file: " + rel)
        if path.stat().st_size != info.get("size_bytes") or digest_file(path) != info.get("sha256"):
            raise ValueError("File integrity mismatch: " + rel)
    for rel in REQUIRED_FILES:
        path = package / rel
        if rel not in entries or not path.is_file() or path.stat().st_size == 0:
            raise ValueError("Required file missing or empty: " + rel)

    counts = manifest.get("header_counts", {})
    if counts.get("source_headers", 0) <= 0 or counts.get("generated_files", 0) <= 0:
        raise ValueError("Header inventory is empty")
    patches = manifest.get("patches", [])
    if not patches or not all(p.get("sha256") and len(p["sha256"]) == 64 for p in patches):
        raise ValueError("Patch integrity metadata is missing")
    if zip_path is not None:
        if not artifact_digest or not artifact_digest.startswith("sha256:"):
            raise ValueError("GitHub Artifact digest is unavailable")
        if digest_file(zip_path) != artifact_digest.split(":", 1)[1].lower():
            raise ValueError("GitHub Artifact ZIP digest mismatch")
    verify_tar(package)


def download_one(artifact):
    ROOT.mkdir(parents=True, exist_ok=True)
    artifact_id = str(artifact["id"])
    target = ROOT / artifact_id
    if target.exists():
        manifest = json.loads((target / "manifest.json").read_text())
        verify_files(target, manifest)
        print("Already downloaded (local files verified):", target)
        return target
    tmp = ROOT / (artifact_id + ".tmp")
    shutil.rmtree(tmp, ignore_errors=True)
    tmp.mkdir()
    try:
        with request(artifact["archive_download_url"]) as response:
            zip_path = tmp / "artifact.zip"
            with zip_path.open("wb") as output:
                shutil.copyfileobj(response, output)
        if not artifact.get("digest") or not str(artifact["digest"]).startswith("sha256:"):
            raise ValueError("GitHub did not provide a SHA-256 artifact digest")
        if digest_file(zip_path) != artifact["digest"].split(":", 1)[1].lower():
            raise ValueError("GitHub Artifact ZIP digest mismatch")
        with zipfile.ZipFile(zip_path) as zf:
            safe_extract_zip(zf, tmp / "unpacked")
        candidates = list((tmp / "unpacked").rglob("manifest.json"))
        if len(candidates) != 1:
            raise ValueError("Expected exactly one manifest.json")
        package = candidates[0].parent
        manifest = json.loads(candidates[0].read_text())
        verify_files(package, manifest, artifact.get("digest"), zip_path)
        os.replace(package, target)
        print("Downloaded and verified:", target)
        return target
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def verify_source_checkout(source_root):
    expected_paths = {
        "common_commit": source_root / "kernel_platform/common",
        "msm_kernel_commit": source_root / "kernel_platform/msm-kernel",
        "build_commit": source_root / "kernel_platform/build",
        "script_commit": source_root / "kernel_platform/script",
        "manifest_commit": source_root / ".repo/manifests",
    }
    for key, path in expected_paths.items():
        try:
            actual = subprocess.check_output(
                ["git", "-C", str(path), "rev-parse", "HEAD"],
                text=True, stderr=subprocess.DEVNULL).strip()
        except (OSError, subprocess.CalledProcessError):
            raise ValueError("Cannot verify source checkout revision: " + key)
        if actual != EXPECTED_PINS[key]:
            raise ValueError("Source checkout revision mismatch: " + key)


def restore_package(package, source_root):
    package = pathlib.Path(package).resolve()
    source_root = pathlib.Path(source_root).resolve()
    manifest = json.loads((package / "manifest.json").read_text())
    verify_files(package, manifest)
    if not (source_root / "kernel_platform").is_dir():
        raise ValueError("source_root must contain kernel_platform/")
    verify_source_checkout(source_root)
    out = source_root / "out/msm-kernel-cupid/gki_kernel/common"
    mappings = [
        ("files/source/include", source_root / "kernel_platform/common/include"),
        ("files/source/arch/arm64/include", source_root / "kernel_platform/common/arch/arm64/include"),
        ("files/generated/include/generated", out / "include/generated"),
        ("files/generated/include/config", out / "include/config"),
        ("files/generated/arch/arm64/include/generated", out / "arch/arm64/include/generated"),
        ("files/generated/usr/include", out / "usr/include"),
    ]
    files = [
        ("files/.config", out / ".config"),
        ("files/Module.symvers", out / "Module.symvers"),
        ("files/abi_symbollist.raw", out / "abi_symbollist.raw"),
        ("files/kernel.release", out / "include/config/kernel.release"),
    ]
    sources = []
    for rel, destination in mappings:
        base = package / rel
        if base.is_dir():
            for src in base.rglob("*"):
                if src.is_file():
                    sources.append((src, destination / src.relative_to(base)))
    for rel, destination in files:
        sources.append((package / rel, destination))
    conflicts = []
    pending = []
    for src, dst in sources:
        if dst.exists():
            if not dst.is_file() or digest_file(src) != digest_file(dst):
                conflicts.append(str(dst))
        else:
            pending.append((src, dst))
    if conflicts:
        raise FileExistsError("Restore found conflicting existing files; no files copied. First conflicts: " +
                              ", ".join(conflicts[:10]))
    for src, dst in pending:
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, dst)
    print("RESTORE_OK copied=" + str(len(pending)) + " already_matching=" +
          str(len(sources) - len(pending)))
    print("SOURCE_ROOT=" + str(source_root))


def main():
    parser = argparse.ArgumentParser(description="Cupid kernel environment manager")
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("list", help="list available environment artifacts")
    dl = sub.add_parser("download", help="download and verify newest READY artifact")
    dl.add_argument("--id")
    vf = sub.add_parser("verify", help="verify a downloaded package")
    vf.add_argument("package")
    rs = sub.add_parser("restore", help="restore into an existing source root without overwriting")
    rs.add_argument("package")
    rs.add_argument("source_root", help="path to src/ containing kernel_platform/")
    args = parser.parse_args()

    if args.command == "list":
        for item in list_artifacts():
            print(f'{item["id"]}\t{item["created_at"]}\t{item["size_in_bytes"]} bytes\t'
                  f'{item["name"]}\t{item.get("digest", "NO_DIGEST")}')
    elif args.command == "download":
        items = list_artifacts()
        if args.id:
            items = [x for x in items if str(x["id"]) == args.id]
        if not items:
            raise SystemExit("No matching non-expired environment artifact found")
        errors = []
        for item in items:
            try:
                download_one(item)
                return
            except (OSError, ValueError, urllib.error.URLError, zipfile.BadZipFile,
                    tarfile.TarError, KeyError, TypeError) as exc:
                errors.append(f'{item.get("id")}: {exc}')
                print("SKIP:", errors[-1], file=sys.stderr)
        raise SystemExit("No verified READY archive found:\n" + "\n".join(errors))
    elif args.command == "verify":
        package = pathlib.Path(args.package).resolve()
        manifest = json.loads((package / "manifest.json").read_text())
        verify_files(package, manifest)
        print("VERIFY_OK status=READY release=" + manifest["kernel"]["built_release"])
    elif args.command == "restore":
        restore_package(args.package, args.source_root)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, urllib.error.URLError, zipfile.BadZipFile,
            tarfile.TarError, KeyError, TypeError) as exc:
        print("ERROR:", exc, file=sys.stderr)
        raise SystemExit(1)
