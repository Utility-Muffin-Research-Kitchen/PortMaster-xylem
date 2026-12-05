#!/usr/bin/env python3
"""Verify and prepare the same payload for packaging and in-app updates."""
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import sys
from urllib.parse import urlsplit
from urllib.request import HTTPRedirectHandler, build_opener
import zipfile

RELEASE_API = "https://api.github.com/repos/PortsMaster/PortMaster-GUI/releases/latest"
TAG_ZIP = "https://github.com/PortsMaster/PortMaster-GUI/releases/download/{tag}/PortMaster.zip"
TAG = re.compile(r"\d{4}[.-]\d{2}[.-]\d{2}-\d{4}")


def download(url, destination=None, max_size=2_000_000):
    options = ["--max-filesize", str(max_size)]
    if destination is not None:
        options += ["-o", str(destination)]
    try:
        return subprocess.check_output([
            "curl", "--fail", "--silent", "--show-error", "--location",
            "--proto", "=https", "--proto-redir", "=https", "--max-time", "240",
            "--retry", "2", *options, url,
        ])
    except FileNotFoundError:
        # xylem supplies Python's TLS support even without the curl CLI.
        class HTTPSOnly(HTTPRedirectHandler):
            def redirect_request(self, request, fp, code, msg, headers, newurl):
                if urlsplit(newurl).scheme != "https":
                    raise ValueError("PortMaster download redirected away from HTTPS.")
                return super().redirect_request(request, fp, code, msg, headers, newurl)

        if urlsplit(url).scheme != "https":
            raise ValueError("PortMaster downloads require HTTPS.")
        with build_opener(HTTPSOnly).open(url, timeout=30) as response:
            if destination is None:
                data = response.read(max_size + 1)
                if len(data) > max_size:
                    raise ValueError("PortMaster release metadata is too large.")
                return data
            with destination.open("wb") as output:
                remaining = max_size
                while chunk := response.read(min(65536, remaining + 1)):
                    remaining -= len(chunk)
                    if remaining < 0:
                        raise ValueError("PortMaster.zip is larger than expected.")
                    output.write(chunk)


def latest_lock():
    data = json.loads(download(RELEASE_API))
    assets = [a for a in data["assets"] if a["name"] == "PortMaster.zip"]
    if data["draft"] or data["prerelease"] or len(assets) != 1:
        raise ValueError("No stable PortMaster.zip release was found.")
    asset, tag = assets[0], data["tag_name"]
    if not isinstance(tag, str) or not TAG.fullmatch(tag):
        raise ValueError("PortMaster release details failed validation.")
    # The tag's own asset: "latest" could move between this lookup and the
    # download, and its hash would then fail.
    return dict(tag=tag, url=TAG_ZIP.format(tag=tag), size=asset["size"],
                sha256=(asset.get("digest") or "").removeprefix("sha256:"))


def get_archive(lock, archive):
    if (not TAG.fullmatch(lock["tag"]) or not re.fullmatch(r"[0-9a-f]{64}", lock["sha256"])
            or not 0 < lock["size"] <= 100_000_000):
        raise ValueError("PortMaster release details failed validation.")

    def valid(path):
        if not path.is_file() or path.stat().st_size != lock["size"]:
            return False
        with path.open("rb") as stream:
            return hashlib.file_digest(stream, "sha256").hexdigest() == lock["sha256"]

    if not valid(archive):
        partial = archive.with_suffix(".part")
        try:
            download(lock["url"], partial, lock["size"])
            if not valid(partial):
                raise ValueError("PortMaster.zip size or SHA-256 does not match the release.")
            partial.replace(archive)
        finally:
            partial.unlink(missing_ok=True)


def extract_zip(archive, root, allowed):
    with zipfile.ZipFile(archive) as zf:
        entries = zf.infolist()
        if sum(entry.file_size for entry in entries) > 300_000_000:
            raise ValueError("PortMaster archive is too large.")
        for entry in entries:
            name = PurePosixPath(entry.filename)
            mode = entry.external_attr >> 16
            if (not name.parts or name.parts[0] not in allowed or ".." in name.parts
                    or "\\" in entry.filename or stat.S_IFMT(mode) not in
                    (0, stat.S_IFDIR, stat.S_IFREG)):
                raise ValueError(f"Unexpected archive entry: {entry.filename}")
        for entry in entries:
            path = Path(zf.extract(entry, root))
            if not entry.is_dir():
                path.chmod(0o755 if (entry.external_attr >> 16) & 0o111 else 0o644)


def apply_patch(tree, patch_path):
    # Apply only context-checked edits to existing files. Line numbers are hints
    # so a new upstream release can shift a hunk without silently changing it.
    lines = iter(patch_path.read_text().splitlines(keepends=True))
    line = next(lines, "")
    while line.startswith("--- "):
        name = line[4:].strip()
        path = PurePosixPath(name)
        if path.is_absolute() or ".." in path.parts or next(lines, "") != f"+++ {name}\n":
            raise ValueError(f"Unsupported file header in {patch_path.name}")
        target = tree / path
        content = target.read_text().splitlines(keepends=True)
        cursor = 0
        line = next(lines, "")
        while line.startswith("@@ "):
            hunk = re.fullmatch(r"@@ -(\d+)(?:,(\d+))? \+\d+(?:,(\d+))? @@.*\n", line)
            if not hunk:
                raise ValueError(f"Invalid hunk in {patch_path.name}")
            old, new = [], []
            line = next(lines, "")
            while line and line[0] in " +-" and not line.startswith("--- "):
                if line[0] != "+":
                    old.append(line[1:])
                if line[0] != "-":
                    new.append(line[1:])
                line = next(lines, "")
            if not old or len(old) != int(hunk[2] or 1) or len(new) != int(hunk[3] or 1):
                raise ValueError(f"Invalid hunk lengths in {patch_path.name}")
            matches = [i for i in range(cursor, len(content) - len(old) + 1)
                       if content[i:i + len(old)] == old]
            if len(matches) != 1:
                raise ValueError(f"{patch_path.name} no longer applies to {name}. Your install was not changed.")
            start = matches[0]
            content[start:start + len(old)] = new
            cursor = start + len(new)
        target.write_text("".join(content))
    if line:
        raise ValueError(f"Unexpected patch data in {patch_path.name}")


def prepare(package, lock, archive, staging, version):
    get_archive(lock, archive)
    extract_zip(archive, staging, {"PortMaster"})
    tree = staging / "PortMaster"
    pylibs_zip = tree / "pylibs.zip"
    if pylibs_zip.is_file():
        # Both pugwash and harbourmaster delete these trees and re-extract them
        # on startup if the original archive is left in place.
        for name in ("pylibs", "exlibs"):
            if (tree / name).is_dir():
                shutil.rmtree(tree / name)
        extract_zip(pylibs_zip, tree, {"pylibs", "exlibs"})
        pylibs_zip.unlink()
    (tree / "pylibs.zip.md5").unlink(missing_ok=True)

    patches = sorted((package / "patches/portmaster-gui").glob("*.patch"))
    overlay = package / "overlays"
    if not patches or not (overlay / "mod_Leaf.txt").is_file():
        raise ValueError("PortMaster pak adaptations are missing.")
    digest = hashlib.sha256()
    for path in patches + sorted(p for p in overlay.rglob("*")
                                 if p.is_file() and "__pycache__" not in p.parts
                                 and p.name != ".DS_Store"):
        digest.update(str(path.relative_to(package)).encode() + b"\0")
        digest.update(hashlib.sha256(path.read_bytes()).digest())
    for patch in patches:
        apply_patch(tree, patch)
    shutil.copytree(overlay, tree, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("__pycache__", ".DS_Store"))
    for file in ("PortMaster.sh", "pugwash", "harbourmaster"):
        (tree / file).chmod(0o755)
    stamp = f"{lock['tag']}-{version}-{digest.hexdigest()}\n"
    (tree / ".leaf-xylem-stamp").write_text(stamp)
    return tree


if __name__ == "__main__":
    package, archive, dest = map(Path, sys.argv[1:4])
    try:
        prepare(package, json.loads((package / "locks/portmaster-gui.lock.json").read_text()),
                archive, dest, sys.argv[4])
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile) as exc:
        sys.exit(str(exc))
