#!/usr/bin/env python3
"""PortMaster settings, seeding and two-card maintenance."""
from contextlib import contextmanager
from dataclasses import dataclass
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tarfile
import uuid
import xml.etree.ElementTree as ET
import zipfile

from prepare_payload import TAG, latest_lock, prepare

PAK = Path(__file__).resolve().parent.parent
PRESERVE = ("config", "libs", "themes", "autoinstall")
STAMP = ".leaf-xylem-stamp"
PREFS = {"controller_layout": ("nintendo", "x360"),
         "install_source": ("primary", "secondary_sd")}
EXTS = (".png", ".jpg", ".jpeg")
MOVE_PREFIX = ".leaf-move-"
UPDATE_CACHE = ".gui-update"


class Interrupted(BaseException):
    """SIGTERM or SIGHUP, raised so an action rolls back like any failure."""


def interrupt(signum, frame):
    # Rolling back must not be interrupted again.
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, signal.SIG_IGN)
    raise Interrupted(f"Stopped by signal {signum}.")


def say(text):
    """Print a result. A log that has gone unwritable never fails an action."""
    try:
        print(text, flush=True)
    except OSError:
        try:
            sys.stdout = open(os.devnull, "w")
        except OSError:
            pass


def note(text):
    try:
        print(text, file=sys.stderr, flush=True)
    except OSError:
        pass


def state_dir():
    return Path(os.environ["USERDATA_PATH"]) / "portmaster"


_held = 0


@contextmanager
def lock():
    """The PortMaster state lock. Reentrant within this process."""
    global _held
    if _held:
        _held += 1
        try:
            yield
        finally:
            _held -= 1
        return
    primary = cards().get("primary")
    if primary is None:
        raise OSError("Insert your primary card before changing PortMaster files.")
    primary.check()
    root = state_dir()
    root.mkdir(parents=True, exist_ok=True)
    with (root / ".leaf-pm.lock").open("a") as stream:
        fcntl.flock(stream, fcntl.LOCK_EX)
        _held = 1
        try:
            yield
        finally:
            _held = 0


def atomic_write(path, value):
    candidate = path.with_name(f".leaf-write-{uuid.uuid4().hex}")
    try:
        with candidate.open("wb") as stream:
            stream.write(value)
            stream.flush()
            os.fsync(stream.fileno())
        if path.is_file():
            candidate.chmod(path.stat().st_mode & 0o777)
        candidate.replace(path)
    finally:
        candidate.unlink(missing_ok=True)


def publish(source, target):
    """Do not replace a file that showed up after the collision check."""
    if sys.platform.startswith("linux"):
        rename = ctypes.CDLL(None, use_errno=True).renameat2
        rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p,
                           ctypes.c_uint)
        if rename(-100, os.fsencode(source), -100, os.fsencode(target), 1) != 0:
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code), target)
    else:
        if os.path.lexists(target):
            raise FileExistsError(target)
        source.rename(target)


def preference(key):
    try:
        value = (state_dir() / key).read_text().strip()
    except FileNotFoundError:
        value = ""
    return value if value in PREFS[key] else PREFS[key][0]


@dataclass(frozen=True)
class Card:
    id: str
    root: Path
    mount: tuple

    @property
    def ports(self):
        return self.root / "Roms/PORTS"

    @property
    def images(self):
        return self.root / "Images/PORTS"

    def check(self):
        if (mounts().get(self.root) != self.mount
                or self.ports.resolve() != self.ports or self.images.resolve() != self.images):
            raise OSError("Your port card changed or its folders are not on the expected paths.")


def mounts():
    result = {}
    mountinfo = Path(os.environ.get("LEAF_PM_TEST_MOUNTINFO", "/proc/self/mountinfo"))
    for line in mountinfo.read_text(errors="replace").splitlines():
        fields = line.split()
        if len(fields) < 10 or "-" not in fields:
            continue
        root = Path(re.sub(r"\\([0-7]{3})", lambda m: chr(int(m[1], 8)), fields[4]))
        marker = fields.index("-")
        result[root] = (fields[0], fields[2], fields[marker + 1])
    return result


def cards():
    mounted = mounts()
    result = {}
    for source, value in (("primary", os.environ["SDCARD_PATH"]),
                          ("secondary_sd", os.environ.get("UMRK_SECONDARY_SDCARD_PATH", ""))):
        if not value:
            continue
        root = Path(value)
        if root.resolve() != root or root not in mounted:
            continue
        if source == "secondary_sd" and (
                root == Path(os.environ["SDCARD_PATH"])
                or (result.get("primary") and result["primary"].mount[1] == mounted[root][1])):
            continue
        result[source] = Card(source, root, mounted[root])
    return result


def selected_card():
    attached = cards()
    card = attached.get(preference("install_source")) or attached.get("primary")
    if card is None:
        raise OSError("Insert your primary card before opening PortMaster.")
    card.check()
    return card


def launch_path(value):
    script = Path(value)
    card_roots = {card.root for card in cards().values()}
    if (script.suffix != ".sh" or script.is_symlink() or not script.is_file()
            or script.parent.name.casefold() != "ports" or script.parent.parent.name != "Roms"
            or script.parent.parent.parent not in card_roots or script.resolve() != script):
        raise ValueError("Choose a port script on one of your mounted cards.")
    return script


def compatible_stamp(live, bundled):
    if not ((live / "PortMaster.sh").is_file() and (live / "mod_Leaf.txt").is_file()):
        return False
    try:
        tag, version, patch_hash = (live / STAMP).read_text().strip().rsplit("-", 2)
    except (FileNotFoundError, ValueError):
        return False
    return bool(TAG.fullmatch(tag) and bundled.endswith(f"-{version}-{patch_hash}"))


def recover_install(root):
    live, new, old = (root / name for name in ("PortMaster", ".install-new", ".install-backup"))
    if old.is_dir():
        if not live.exists():
            for name in PRESERVE:
                if (new / name).exists() and not (old / name).exists():
                    (new / name).rename(old / name)
            old.rename(live)
        else:
            shutil.rmtree(old)
    if new.is_dir():
        shutil.rmtree(new)
    return live, new, old


def extract_bundled(archive, scratch):
    # The builder emits ordinary files and directories. Do not restore owner,
    # timestamp, or other archive metadata on the card during a cold start.
    with tarfile.open(archive, "r:gz") as bundle:
        for member in bundle:
            name = PurePosixPath(member.name)
            if (name.is_absolute() or not name.parts or name.parts[0] != "PortMaster"
                    or ".." in name.parts):
                raise ValueError("Unexpected path in the bundled PortMaster payload.")
            path = scratch / name
            if member.isdir():
                path.mkdir(exist_ok=True)
            elif member.isfile() and not member.issparse():
                mode = 0o755 if member.mode & 0o111 else 0o644
                with bundle.extractfile(member) as source:
                    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, mode)
                    with os.fdopen(fd, "wb") as output:
                        shutil.copyfileobj(source, output, 256 * 1024)
            else:
                raise ValueError("Unexpected entry type in the bundled PortMaster payload.")


def tag_order(tag):
    return int(re.sub(r"\D", "", tag))


def cached_update(root, bundled_tag):
    """The online update's lock, kept so a reseed doesn't silently downgrade."""
    cache = root / UPDATE_CACHE
    try:
        release = json.loads((cache / "lock.json").read_text())
        if (isinstance(release, dict) and TAG.fullmatch(release.get("tag", ""))
                and tag_order(release["tag"]) > tag_order(bundled_tag)
                and (cache / "PortMaster.zip").is_file()):
            return release
    except (OSError, ValueError):
        pass
    return None


def archive_matches(archive, release):
    try:
        if archive.stat().st_size != release["size"]:
            return False
        with archive.open("rb") as stream:
            return hashlib.file_digest(stream, "sha256").hexdigest() == release["sha256"]
    except (OSError, KeyError, TypeError):
        return False


def keep_update(root, scratch, release):
    cache = root / UPDATE_CACHE
    work = root / f".gui-update-{uuid.uuid4().hex}"
    work.mkdir()
    try:
        (scratch / "PortMaster.zip").rename(work / "PortMaster.zip")
        atomic_write(work / "lock.json", json.dumps(release, indent=2).encode())
        if cache.is_dir():
            shutil.rmtree(cache)
        work.rename(cache)
    finally:
        if work.is_dir():
            shutil.rmtree(work)


def install(update=False, force=False):
    root = state_dir()
    with lock():
        live, new, old = recover_install(root)
        stamp = (PAK / "vendor" / STAMP).read_text().strip()
        if not force and not update and compatible_stamp(live, stamp):
            return "Your PortMaster GUI is ready."
        if force and (root / UPDATE_CACHE).is_dir():
            shutil.rmtree(root / UPDATE_CACHE)
        scratch = root / ".install-work"
        if scratch.is_dir():
            shutil.rmtree(scratch)
        scratch.mkdir()
        version = json.loads((PAK / "pak.json").read_text())["pak_version"]
        kept = None if update or force else cached_update(root, stamp.rsplit("-", 2)[0])
        try:
            staged = None
            if kept:
                # A pak update keeps the GUI the user updated to, with this
                # pak's adaptations applied to the zip it already checked.
                try:
                    if not archive_matches(root / UPDATE_CACHE / "PortMaster.zip", kept):
                        raise ValueError("the saved PortMaster.zip no longer matches")
                    staged = prepare(PAK, kept, root / UPDATE_CACHE / "PortMaster.zip", scratch, version)
                except (OSError, ValueError, zipfile.BadZipFile) as exc:
                    note(f"Couldn't keep your updated PortMaster GUI ({exc}). Restoring the bundled one.")
                    shutil.rmtree(scratch)
                    scratch.mkdir()
                    staged = kept = None
            if staged:
                pass
            elif update:
                release = latest_lock()
                staged = prepare(PAK, release, scratch / "PortMaster.zip", scratch, version)
            else:
                extract_bundled(PAK / "vendor/portmaster-payload.tar.gz", scratch)
                staged = scratch / "PortMaster"
                if (staged / STAMP).read_text().strip() != stamp:
                    raise ValueError("Your bundled PortMaster payload does not match its stamp.")
            if not compatible_stamp(staged, stamp):
                raise ValueError("Your PortMaster payload does not match this pak's adaptations.")
            staged.rename(new)
            if live.exists():
                live.rename(old)
            try:
                for name in PRESERVE:
                    if not (old / name).exists():
                        continue
                    if (new / name).is_dir():
                        shutil.rmtree(new / name)
                    (old / name).rename(new / name)
                new.rename(live)
            except BaseException:
                recover_install(root)
                raise
            if old.exists():
                shutil.rmtree(old)
            if update:
                try:
                    keep_update(root, scratch, release)
                except OSError as exc:
                    note(f"Couldn't save the update for later pak updates: {exc}")
        finally:
            shutil.rmtree(scratch)
    if update:
        return f"Your PortMaster GUI is updated to {release['tag']}."
    if kept:
        return f"Your PortMaster GUI {kept['tag']} is ready."
    return "Your bundled PortMaster GUI is ready."


def find_names(path):
    return {entry.name.casefold(): entry for entry in sorted(path.iterdir())
            if not entry.name.startswith(".")} if path.is_dir() else {}


def metadata_dirs(ports):
    result = {}
    for entry in find_names(ports).values():
        if entry.is_symlink() or not entry.is_dir() or entry.name.casefold() in ("autoinstall", "portmaster"):
            continue
        files = sorted(entry.glob("*.port.json"))
        if (entry / "port.json").is_file():
            files.insert(0, entry / "port.json")
        for path in files:
            if path.is_symlink() or path.stat().st_size > 1_000_000:
                continue
            try:
                data = json.loads(path.read_bytes())
            except (UnicodeError, ValueError):
                continue
            if isinstance(data, dict):
                result[entry] = data
                break
    return result


def safe_relative(name):
    if not isinstance(name, str) or "\\" in name:
        return None
    path = Path(name)
    return path if path.parts and not path.is_absolute() and ".." not in path.parts else None


def items(data, *keys):
    for key in keys:
        values = data.get(key)
        if isinstance(values, list):
            yield from (path for value in values if (path := safe_relative(value)))
        elif isinstance(values, dict):
            for group in values.values():
                if isinstance(group, str):
                    group = [group]
                if isinstance(group, list):
                    yield from (path for value in group if (path := safe_relative(value)))


def inventory(card, wanted=None):
    card.check()
    entries = find_names(card.ports)
    directories = {k: p for k, p in entries.items()
                   if p.is_dir() and not p.is_symlink() and k not in ("autoinstall", "portmaster")}
    declared = None
    for script in entries.values():
        if not script.is_file() or script.is_symlink() or script.suffix.casefold() != ".sh":
            continue
        if wanted is not None and not wanted(script):
            continue
        if declared is None:
            declared = metadata_dirs(card.ports)
        names = set()
        info = {}
        siblings = []
        for directory, data in declared.items():
            ownership = list(items(data, "items", "items_opt", "files"))
            if any(path.parts[0].casefold() == script.name.casefold() for path in ownership):
                names.add(directory.name.casefold())
                names.update(path.parts[0].casefold() for path in ownership)
                info = data
                siblings.extend(entries[path.parts[0].casefold()] for path in ownership
                                if path.parts[0].casefold() in entries
                                and entries[path.parts[0].casefold()].suffix.casefold() == ".sh")
        if not names:
            if script.stem.casefold() in directories:
                names.add(script.stem.casefold())
            with script.open("rb") as stream:
                snippet = stream.read(128_000).decode(errors="replace")
            for match in re.finditer(r'(?:gamedir|GAMEDIR|GAME_DIR)\s*=\s*([^\n;]+)', snippet):
                value = match[1].strip().strip("\"'").rstrip("/").rsplit("/", 1)[-1]
                if value.casefold() in directories:
                    names.add(value.casefold())
        yield script, sorted(directories[n] for n in names if n in directories), info, set(siblings)


def flatten(directory):
    count = 0
    for root, dirs, files in os.walk(directory, followlinks=False):
        for name in dirs + files:
            link = Path(root) / name
            if not link.is_symlink():
                continue
            try:
                target = link.resolve(strict=True)
            except (OSError, RuntimeError):
                continue
            # Never copy from outside the port or replace directory links with
            # a recursive tree. A directory target must itself be link-free.
            if not target.is_relative_to(directory) or link.is_relative_to(target):
                continue
            candidate = link.with_name(f".leaf-flatten-{uuid.uuid4().hex}")
            try:
                if target.is_file():
                    shutil.copy2(target, candidate)
                    candidate.replace(link)
                elif target.is_dir():
                    if any(path.is_symlink() for path in target.rglob("*")):
                        continue
                    shutil.copytree(target, candidate)
                    original = link.readlink()
                    link.unlink()
                    try:
                        candidate.rename(link)
                    except OSError:
                        link.symlink_to(original)
                        raise
                else:
                    continue
                count += 1
            finally:
                if candidate.is_dir():
                    shutil.rmtree(candidate)
                else:
                    candidate.unlink(missing_ok=True)
    return count


def art_candidates(card, script, dirs, metadata):
    def owned(value):
        path = safe_relative(value)
        if path:
            for root in [card.ports, *dirs]:
                candidate = root / path
                if (candidate.suffix.casefold() in EXTS and candidate.is_file()
                        and any(candidate.resolve().is_relative_to(directory) for directory in dirs)):
                    yield candidate

    mapped = set()
    for directory in dirs:
        xml = find_names(directory).get("gameinfo.xml")
        if not xml or xml.is_symlink() or xml.stat().st_size > 1_000_000:
            continue
        try:
            data = xml.read_bytes()
            if b"<!DOCTYPE" in data.upper() or b"<!ENTITY" in data.upper():
                continue
            for game in ET.fromstring(data).iter("game"):
                launcher = safe_relative((game.findtext("path") or "").strip())
                if launcher and str(launcher).casefold() == script.name.casefold():
                    mapped.update(owned((game.findtext("image") or "").strip()))
        except (ET.ParseError, ValueError):
            continue
    if len(mapped) == 1:
        yield next(iter(mapped))

    covers = metadata.get("files", {})
    if isinstance(covers, dict):
        value = covers.get("cover")
        if isinstance(value, str):
            yield from owned(value)

    def named(roots, stem):
        matches = [path for directory in roots for path in find_names(directory).values()
                   if path.stem.casefold() == stem.casefold() and path.suffix.casefold() in EXTS]
        if len(matches) == 1:
            yield matches[0]

    yield from named(dirs, "cover")
    cache = state_dir() / "PortMaster/config/images_pm"
    if cache.is_dir():
        slug = metadata.get("name")
        slugs = [Path(slug).stem, script.stem] if isinstance(slug, str) else [script.stem]
        entries = find_names(cache)
        for slug in slugs:
            for extension in EXTS:
                if entry := entries.get(f"{slug}.screenshot{extension}".casefold()):
                    yield entry
    attr = metadata.get("attr")
    image = attr.get("image") if isinstance(attr, dict) else metadata.get("image")
    if isinstance(image, dict):
        image = image.get("screenshot")
    yield from owned(image)
    yield from named(dirs, "screenshot")
    yield from named(dirs, "splash")


def rescan():
    path = os.environ.get("UMRK_DAEMON_SOCKET") or os.environ.get("JAWAKA_SOCKET_PATH")
    if not path and os.environ.get("UMRK_RUNTIME_PATH"):
        path = str(Path(os.environ["UMRK_RUNTIME_PATH"]) / "jawakad.sock")
    if not path:
        return False
    payload = b'{"type":"scan-library"}'
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(3)
            client.connect(path)
            client.sendall(struct.pack("!I", len(payload)) + payload)
            with client.makefile("rb") as stream:
                length, = struct.unpack("!I", stream.read(4))
                return length <= 65_536 and json.loads(stream.read(length)).get("type") == "ok"
    except (OSError, ValueError, struct.error):
        return False


def sync(repair=False, since=None):
    """Repair launchers and add cover art. With since, only for launchers that
    changed after that time; links are flattened only in Repair."""
    ports = covers = fixed = flattened = 0
    wanted = None
    if since is not None:
        # FAT and exFAT keep times to 2 s; ctime covers files a zip extract
        # gave an old mtime.
        def wanted(script):
            info = script.stat()
            return max(info.st_mtime, info.st_ctime) >= since - 2
    for card in cards().values():
        seen = set(find_names(card.images))
        if repair and card.ports.is_dir():
            card.check()
            for entry in find_names(card.ports).values():
                if (entry.is_dir() and not entry.is_symlink()
                        and entry.name.casefold() not in ("autoinstall", "portmaster")):
                    card.check()
                    flattened += flatten(entry)
        for script, dirs, info, _ in inventory(card, wanted):
            card.check()
            ports += 1
            raw = script.read_bytes()
            normalized = raw.replace(b"\r\n", b"\n").removesuffix(b"\r")
            if raw != normalized:
                atomic_write(script, normalized)
                fixed += 1
            cover = card.images / (script.stem + ".png")
            if os.path.lexists(cover) or cover.name.casefold() in seen:
                continue
            for source in art_candidates(card, script, dirs, info):
                if not source.is_file() or source.is_symlink():
                    continue
                card.check()
                card.images.mkdir(parents=True, exist_ok=True)
                candidate = cover.with_name(f".leaf-art-{uuid.uuid4().hex}")
                try:
                    command = [str(PAK / "bin/portmaster-settings"), "--cover",
                               str(source), str(candidate)]
                    if subprocess.run(command, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0:
                        try:
                            publish(candidate, cover)
                        except FileExistsError:
                            break
                        seen.add(cover.name.casefold())
                        covers += 1
                        break
                finally:
                    candidate.unlink(missing_ok=True)
    scanned = rescan()
    checked = "changed ports" if since is not None else "ports"
    return (f"{ports} {checked}, {covers} covers, {fixed} launchers repaired, {flattened} links flattened. "
            + ("Library rescan requested." if scanned else "Your library rescan was unavailable."))


def tree_size(path):
    if path.is_symlink():
        raise ValueError(f"Repair the link '{path.name}' before moving this port.")
    if path.is_file():
        return path.stat().st_size
    if not path.is_dir():
        raise ValueError(f"'{path.name}' is not a regular port file.")
    return sum(tree_size(entry) for entry in path.iterdir())


def flush_card(card):
    if not sys.platform.startswith("linux"):
        return
    card.check()
    syncfs = ctypes.CDLL(None, use_errno=True).syncfs
    fd = os.open(card.root, os.O_RDONLY | os.O_DIRECTORY)
    try:
        if syncfs(fd) != 0:
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code), card.root)
    finally:
        os.close(fd)


def status():
    return {"layout": preference("controller_layout"), "source": preference("install_source"),
            "second": "secondary_sd" in cards()}


def port_listing():
    """Every launcher with the size of its files, for the Move screen only."""
    attached = cards()
    found = []
    for card in attached.values():
        for script, dirs, _, _ in inventory(card):
            try:
                size = sum(tree_size(path) for path in [script, *dirs])
            except (ValueError, OSError):
                size = None
            found.append({"name": script.name, "source": card.id, "size": size})
    return {"second": "secondary_sd" in attached, "ports": found}


def journal(role, move_id, source, target, originals, destinations):
    """move.json: which side this is, both cards, and where each slot belongs."""
    return (json.dumps({
        "version": 1, "id": move_id, "role": role,
        "source": source.id, "target": target.id,
        "slots": [{"slot": index, "original": str(path.relative_to(source.root)),
                   "destination": str(dest.relative_to(target.root))}
                  for index, (path, dest) in enumerate(zip(originals, destinations))],
    }, indent=2) + "\n").encode()


def move(source_id, name):
    attached = cards()
    if not safe_relative(name) or Path(name).name != name or source_id not in attached or len(attached) != 2:
        raise ValueError("Insert both of your cards before moving a port.")
    source = attached[source_id]
    target = next(card for card in attached.values() if card != source)
    with lock():
        entries = list(inventory(source))
        selected = next((entry for entry in entries if entry[0].name == name), None)
        if selected is None:
            raise ValueError("That port is no longer on your card.")
        script, dirs, _, siblings = selected
        if not dirs:
            raise ValueError("Couldn't identify this port's game folder. Move it manually to keep your data together.")
        if any(other != script and (other in siblings or set(dirs).intersection(other_dirs))
               for other, other_dirs, _, _ in entries):
            raise ValueError("This port shares files with another launcher. Move them together manually.")
        cover = find_names(source.images).get(f"{script.stem}.png".casefold())
        originals = [*dirs, *([cover] if cover else []), script]
        destinations = [(target.images if path == cover else target.ports) / path.name
                        for path in originals]
        required = sum(tree_size(path) for path in originals)
        target.check()
        if required + 1_048_576 > shutil.disk_usage(target.root).free:
            raise OSError("Your destination card doesn't have enough space.")
        for dest in destinations:
            if dest.name.casefold() in find_names(dest.parent):
                raise FileExistsError(f"Your destination card already has '{dest.name}'.")
        move_id = f"{MOVE_PREFIX}{uuid.uuid4().hex}"
        incoming, outgoing = target.ports / move_id, source.ports / move_id
        target.ports.mkdir(parents=True, exist_ok=True)
        hidden, promoted = [], []
        retain = False
        try:
            # recover_moves() reads these journals after a crash or power loss.
            incoming.mkdir()
            atomic_write(incoming / "move.json",
                         journal("incoming", move_id, source, target, originals, destinations))
            for index, path in enumerate(originals):
                source.check()
                target.check()
                stage = incoming / str(index)
                if path.is_dir():
                    shutil.copytree(path, stage, symlinks=True)
                else:
                    shutil.copy2(path, stage, follow_symlinks=False)
                tree_size(stage)
            flush_card(target)
            source.check()
            outgoing.mkdir()
            atomic_write(outgoing / "move.json",
                         journal("outgoing", move_id, source, target, originals, destinations))
            flush_card(source)
            # Hide the source launcher first and publish the destination launcher last.
            for index in reversed(range(len(originals))):
                source.check()
                path, stage = originals[index], outgoing / str(index)
                path.rename(stage)
                hidden.append((path, stage))
            for index, dest in enumerate(destinations):
                target.check()
                dest.parent.mkdir(parents=True, exist_ok=True)
                if dest.name.casefold() in find_names(dest.parent):
                    raise FileExistsError(f"Your destination card already has '{dest.name}'.")
                stage = incoming / str(index)
                publish(stage, dest)
                promoted.append((dest, stage))
            flush_card(target)
        except BaseException as exc:
            for card, changed in ((target, promoted), (source, hidden)):
                for original, stage in reversed(changed):
                    try:
                        card.check()
                        if card == target:
                            original.rename(stage)
                        else:
                            publish(stage, original)
                    except OSError:
                        retain = True
            if retain:
                raise OSError(f"Move interrupted. Your recovery files are in {move_id}.") from exc
            raise
        finally:
            if not retain:
                # The source side first: an incoming journal without its
                # outgoing twin means the originals are back in place.
                for card, stage in ((source, outgoing), (target, incoming)):
                    if stage.is_dir() and mounts().get(card.root) == card.mount:
                        shutil.rmtree(stage)
    with lock():
        return "Port moved. " + sync()


def read_journal(card, folder):
    try:
        data = json.loads((folder / "move.json").read_bytes())
    except (OSError, UnicodeError, ValueError):
        return None
    if not (isinstance(data, dict) and data.get("version") == 1 and data.get("id") == folder.name
            and data.get("role") in ("incoming", "outgoing")
            and data.get("source") in PREFS["install_source"]
            and data.get("target") in PREFS["install_source"]
            and data["source"] != data["target"] and isinstance(data.get("slots"), list)
            and card.id == data["target" if data["role"] == "incoming" else "source"]):
        return None
    return data


def journal_slots(data, source, target):
    slots = []
    for index, slot in enumerate(data["slots"]):
        if not isinstance(slot, dict) or slot.get("slot") != index:
            return None
        original, destination = safe_relative(slot.get("original")), safe_relative(slot.get("destination"))
        if not original or not destination:
            return None
        original, destination = source.root / original, target.root / destination
        if (original.parent not in (source.ports, source.images)
                or destination.parent not in (target.ports, target.images)):
            return None
        slots.append((index, original, destination))
    return slots or None


def recover_moves():
    """Finish or undo a Move that a crash, power loss or kill interrupted.

    The journals' slots say where everything belongs. A Move whose launcher
    reached the destination is finished; any other is undone."""
    attached = cards()
    found, messages = {}, []
    for card in attached.values():
        if not card.ports.is_dir():
            continue
        card.check()
        for folder in sorted(card.ports.iterdir()):
            if not folder.name.startswith(MOVE_PREFIX) or folder.is_symlink() or not folder.is_dir():
                continue
            data = read_journal(card, folder)
            if data is None:
                # A Move writes its journal before it stages or hides anything.
                if all(child.name.startswith(".leaf-write-") for child in folder.iterdir()):
                    shutil.rmtree(folder)
                else:
                    note(f"Left {folder} alone: its move.json is missing or doesn't match.")
                continue
            found.setdefault(folder.name, {})[data["role"]] = (folder, data)
    for move_id, sides in found.items():
        data = (sides.get("outgoing") or sides["incoming"])[1]
        source, target = attached.get(data["source"]), attached.get(data["target"])
        slots = journal_slots(data, source, target) if source and target else None
        if not slots:
            note(f"An interrupted port move ({move_id}) waits for both of your cards.")
            continue
        incoming, outgoing = target.ports / move_id, source.ports / move_id
        launcher = slots[-1][1].name

        def published(index, destination):
            return not os.path.lexists(incoming / str(index)) and os.path.lexists(destination)

        try:
            if "incoming" in sides and all(published(i, d) for i, _, d in slots):
                for card, folder in ((source, outgoing), (target, incoming)):
                    if folder.is_dir():
                        card.check()
                        shutil.rmtree(folder)
                messages.append(f"Finished moving {launcher}.")
            elif "outgoing" in sides:
                if "incoming" in sides:
                    for index, _, destination in reversed(slots):
                        if published(index, destination):
                            target.check()
                            destination.rename(incoming / str(index))
                restored = True
                for index, original, _ in slots:
                    stage = outgoing / str(index)
                    if os.path.lexists(stage):
                        source.check()
                        try:
                            original.parent.mkdir(parents=True, exist_ok=True)
                            publish(stage, original)
                        except OSError:
                            restored = False
                if not restored:
                    note(f"Couldn't fully undo the move of {launcher}. Your files are in {move_id}.")
                    continue
                for card, folder in ((source, outgoing), (target, incoming)):
                    if folder.is_dir():
                        card.check()
                        shutil.rmtree(folder)
                messages.append(f"Undid an interrupted move of {launcher}.")
            elif any(published(i, d) for i, _, d in slots):
                note(f"Left {incoming} alone: part of {launcher} is on both cards.")
            else:
                # Nothing was hidden yet: the originals never left.
                target.check()
                shutil.rmtree(incoming)
        except OSError as exc:
            note(f"Couldn't recover the move of {launcher}: {exc}")
    if messages:
        for card in attached.values():
            try:
                flush_card(card)
            except OSError:
                pass
        # Leaf's library still has the port where the interrupted Move found
        # it: a finished Move changed its card.
        rescan()
    return messages


def main():
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupt)
    command, *args = sys.argv[1:]
    with lock():
        try:
            recovered = recover_moves()
        except OSError as exc:
            note(f"Couldn't check for interrupted port moves: {exc}")
            recovered = []
        if command in ("status", "ports"):
            result = status() if command == "status" else port_listing()
            result["notice"] = " ".join(recovered)
            say(json.dumps(result, ensure_ascii=False))
            return
        for message in recovered:
            note(message)
        if command in ("seed", "reset", "update"):
            say(install(update=command == "update", force=command == "reset"))
        elif command == "sync" and args[:1] == ["--since"] and len(args) == 2:
            say(sync(since=int(args[1])))
        elif command in ("sync", "repair") and not args:
            say(sync(repair=command == "repair"))
        elif command == "preference":
            key, value = args
            if key not in PREFS or value not in PREFS[key]:
                raise ValueError("Invalid PortMaster preference.")
            atomic_write(state_dir() / key, (value + "\n").encode())
        elif command == "select":
            say(selected_card().id)
        elif command == "cards":
            say(":".join(cards()))
        elif command == "validate-port":
            say(launch_path(args[0]))
        elif command == "move":
            say(move(*args))
        else:
            raise ValueError("Unknown PortMaster settings action.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError,
            tarfile.TarError, zipfile.BadZipFile, Interrupted) as exc:
        sys.exit(str(exc))
