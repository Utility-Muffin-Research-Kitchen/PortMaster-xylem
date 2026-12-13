#!/usr/bin/env python3
import contextlib
import hashlib
import json
import os
from pathlib import Path
import shutil
import signal
import socket
import struct
import subprocess
import sys
import tarfile
import threading
import time
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parent.parent
PAYLOAD = ROOT / "build/payload"
BINARY = ROOT / "build/native/bin/portmaster-settings"
sys.path.insert(0, str(ROOT / "pak/scripts"))
import maintenance as pm

# xylem's board file and its key, then the name images built before the rename use.
BOARD_FILES = {"etc/xylem/board": "XYLEM_BOARD", "etc/gg/board": "GG_BOARD"}

@contextlib.contextmanager
def daemon_requests(path):
    """Record the requests a stand-in jawakad gets while the block runs."""
    seen, stop = [], threading.Event()
    path.unlink(missing_ok=True)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(path))
    server.listen(4)
    server.settimeout(0.1)
    def serve():
        while not stop.is_set():
            try:
                client = server.accept()[0]
            except socket.timeout:
                continue
            with client, client.makefile("rb") as stream:
                size, = struct.unpack("!I", stream.read(4))
                seen.append(json.loads(stream.read(size)))
                data = b'{"type":"ok","action":"scan-library queued"}'
                client.sendall(struct.pack("!I", len(data)) + data)
    worker = threading.Thread(target=serve, daemon=True)
    worker.start()
    try:
        yield seen
    finally:
        stop.set()
        worker.join(2)
        server.close()
        path.unlink(missing_ok=True)



class Fixture(unittest.TestCase):
    def setUp(self):
        base = ROOT / "build" / "fixtures"
        base.mkdir(exist_ok=True)
        self.root = base / self._testMethodName
        self.root.mkdir()
        self.addCleanup(shutil.rmtree, self.root)
        self.pak = self.root / "pak"
        shutil.copytree(ROOT / "pak", self.pak, ignore=shutil.ignore_patterns("__pycache__"))
        for name in ("patches", "overlays"):
            shutil.copytree(ROOT / name, self.pak / name, ignore=shutil.ignore_patterns("__pycache__"))
        (self.pak / "bin").mkdir()
        (self.pak / "bin/portmaster-settings").symlink_to(BINARY)
        (self.pak / "vendor").mkdir()
        for source in (PAYLOAD / pm.STAMP, PAYLOAD / "portmaster-payload.tar.gz"):
            (self.pak / "vendor" / source.name).symlink_to(source)
        self.primary = self.root / "primary card"
        self.secondary = self.root / "secondary"
        for card in (self.primary, self.secondary):
            (card / "Roms/PORTS").mkdir(parents=True)
        self.mount_file = self.root / "mounts"
        self.mount_secondary(True)
        self.xylem = self.root / "xylem"
        for name in ("usr/bin/pm-floor", "usr/share/portmaster-floor/env"):
            (self.xylem / name).parent.mkdir(parents=True, exist_ok=True)
            (self.xylem / name).write_text("mlp1\n")
        (self.xylem / "usr/bin/pm-floor").chmod(0o755)
        self.use_board("etc/xylem/board")
        self.userdata = self.primary / ".userdata/mlp1"
        self.live = self.userdata / "portmaster/PortMaster"
        env = patch.dict(os.environ, {
            "USERDATA_PATH": str(self.userdata), "SDCARD_PATH": str(self.primary),
            "UMRK_SECONDARY_SDCARD_PATH": str(self.secondary),
            "LEAF_PM_TEST_MOUNTINFO": str(self.mount_file),
            "LEAF_PM_TEST_ROOT": str(self.xylem),
            "UMRK_DAEMON_SOCKET": str(base / "scan.sock"), "PYTHONDONTWRITEBYTECODE": "1",
        })
        env.start()
        self.addCleanup(env.stop)
        package = patch.object(pm, "PAK", self.pak)
        package.start()
        self.addCleanup(package.stop)

    def mount_secondary(self, attached):
        primary = str(self.primary).replace(" ", "\\040")
        self.mount_file.write_text(f"24 1 8:1 / {primary} rw - exfat /dev/sda1 rw\n" + (
            f"25 1 8:2 / {self.secondary} rw - ext4 /dev/sda2 rw\n" if attached else ""))

    def use_board(self, board):
        """Leave only this board file in the xylem root, or none."""
        for name in BOARD_FILES:
            (self.xylem / name).unlink(missing_ok=True)
        if board:
            (self.xylem / board).parent.mkdir(parents=True, exist_ok=True)
            (self.xylem / board).write_text(f"{BOARD_FILES[board]}=mlp1\n")

    def call(self, script, *args, check=True):
        shell = "/bin/bash" if script.startswith("scripts/") else "/bin/sh"
        return subprocess.run([shell, str(self.pak / script), *args], check=check,
                              text=True, capture_output=True)

    def cli(self, *args):
        return self.call("settings.sh", "--cli", *args).stdout

    def port(self, card=None, script_name="A Port.sh", game_name="game"):
        path = (card or self.primary) / "Roms/PORTS"
        game = path / game_name
        game.mkdir()
        (path / script_name).write_bytes(b"#!/bin/bash\r\nexit 0\r\n")
        (path / script_name).chmod(0o755)
        (game / "port.json").write_text(json.dumps({"items": [script_name, game_name]}))
        (game / "game.dat").write_bytes(b"game data")
        return path / script_name, game

    def test_seed_fast_upgrade_preserve_and_reset(self):
        self.call("scripts/ensure-portmaster.sh")
        stamp = self.live / pm.STAMP
        expected = (PAYLOAD / pm.STAMP).read_text()
        self.assertEqual(stamp.read_text(), expected)
        self.assertFalse((self.live / "pylibs.zip").exists())
        self.assertTrue((self.live / "pylibs/harbourmaster/leaf_sources.py").is_file())
        keep = {"libs/godot.squashfs": b"runtime", "config/config.json": b"preferences",
                "themes/demo": b"theme", "autoinstall/My Port.zip": b"queued"}
        for name, value in keep.items():
            path = self.live / name
            path.parent.mkdir(exist_ok=True)
            path.write_bytes(value)
        before = stamp.stat().st_mtime_ns
        timings = []
        for _ in range(5):
            start = time.monotonic()
            result = self.call("scripts/ensure-portmaster.sh")
            timings.append((time.monotonic() - start) * 1000)
        self.assertEqual(result.stdout, "")
        self.assertEqual(before, stamp.stat().st_mtime_ns)
        print(f"  seed fast path median: {sorted(timings)[2]:.1f} ms", flush=True)
        stamp.write_text("old-pak\n")
        self.call("scripts/ensure-portmaster.sh")
        self.assertEqual(stamp.read_text(), expected)
        stamp.write_text("2026.12.01-0700-" + expected.split("-", 2)[2])
        (self.live / "custom-code").touch()
        self.call("scripts/ensure-portmaster.sh")
        self.assertTrue((self.live / "custom-code").exists(), "opening the pak must not undo an update")
        self.cli("reset")
        self.assertEqual(stamp.read_text(), expected)
        self.assertFalse((self.live / "custom-code").exists())
        for name, value in keep.items():
            self.assertEqual((self.live / name).read_bytes(), value)

    def test_failed_update_leaves_existing_install(self):
        self.call("scripts/ensure-portmaster.sh")
        stamp = self.live / pm.STAMP
        original = stamp.read_bytes()
        with patch.object(pm, "latest_lock", return_value={}), \
             patch.object(pm, "prepare", side_effect=ValueError("patch drift")):
            with self.assertRaisesRegex(ValueError, "patch drift"):
                pm.install(update=True)
        self.assertEqual(stamp.read_bytes(), original)
        self.assertFalse((self.live.parent / ".install-work").exists())

    def test_reset_rejects_link_or_escape_in_bundled_archive(self):
        self.call("scripts/ensure-portmaster.sh")
        stamp = (self.live / pm.STAMP).read_bytes()
        archive = self.pak / "vendor/portmaster-payload.tar.gz"
        archive.unlink()
        link = tarfile.TarInfo("PortMaster/outside")
        link.type = tarfile.SYMTYPE
        link.linkname = "../../outside"
        escape = tarfile.TarInfo("PortMaster/../../outside")
        for entry in (link, escape):
            with self.subTest(entry=entry.name):
                with tarfile.open(archive, "w:gz") as bundle:
                    bundle.addfile(entry)
                with self.assertRaisesRegex(ValueError, "Unexpected"):
                    pm.install(force=True)
                self.assertEqual((self.live / pm.STAMP).read_bytes(), stamp)
                self.assertFalse((self.live.parent / ".install-work").exists())
                self.assertFalse((self.live.parent / "outside").exists())

    def test_update_real_preparation_preserves_downloaded_runtimes(self):
        self.call("scripts/ensure-portmaster.sh")
        runtime = self.live / "libs/keep.squashfs"
        runtime.touch()
        release = json.loads((ROOT / "locks/portmaster-gui.lock.json").read_text())
        release["tag"] = "2026.12.01-0700"
        def cached_download(lock, archive):
            shutil.copyfile(ROOT / "build/cache/PortMaster.zip", archive)
            self.assertEqual(hashlib.sha256(archive.read_bytes()).hexdigest(), lock["sha256"])
        with patch.object(pm, "latest_lock", return_value=release), \
             patch("prepare_payload.get_archive", side_effect=cached_download):
            self.assertIn(release["tag"], pm.install(update=True))
        self.assertTrue(runtime.is_file())
        self.assertTrue((self.live / pm.STAMP).read_text().startswith(release["tag"] + "-"))
        self.assertFalse((self.live / "pylibs.zip").exists())

    def test_sync_repairs_cover_and_sends_framed_rescan(self):
        first, game = self.port()
        second, _ = self.port(self.secondary, "Other.sh")
        (game / "data-link").symlink_to("game.dat")
        (game / "outside-link").symlink_to("../A Port.sh")
        (game / "loop").symlink_to(".")
        shutil.copyfile(ROOT / "pak/res/icon.png", game / "screenshot.png")
        (game / "cover.png").write_bytes(b"invalid image")
        seen = []
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
            server.settimeout(5)
            sock_path = Path(os.environ["UMRK_DAEMON_SOCKET"])
            sock_path.unlink(missing_ok=True)
            self.addCleanup(sock_path.unlink, missing_ok=True)
            server.bind(str(sock_path))
            server.listen(1)
            def daemon():
                with server.accept()[0] as client, client.makefile("rb") as stream:
                    size, = struct.unpack("!I", stream.read(4))
                    seen.append(json.loads(stream.read(size)))
                    data = b'{"type":"ok","action":"scan-library queued"}'
                    client.sendall(struct.pack("!I", len(data)) + data)
            worker = threading.Thread(target=daemon, daemon=True)
            worker.start()
            result = self.call("scripts/sync-ports.sh").stdout
            worker.join(5)
        self.assertEqual(seen, [{"type": "scan-library"}])
        self.assertIn("2 ports, 1 covers, 2 launchers repaired, 0 links flattened", result)
        self.assertIn("Library rescan requested.", result)
        self.assertNotIn(b"\r", first.read_bytes())
        self.assertNotIn(b"\r", second.read_bytes())
        self.assertTrue(first.stat().st_mode & 0o111)
        self.assertTrue((game / "data-link").is_symlink(), "only Repair walks port folders")
        self.assertIn("1 links flattened", self.cli("repair"))
        self.assertEqual((game / "data-link").read_bytes(), b"game data")
        self.assertFalse((game / "data-link").is_symlink())
        self.assertTrue((game / "outside-link").is_symlink())
        self.assertTrue((game / "loop").is_symlink())
        self.assertTrue((self.primary / "Images/PORTS/A Port.png").read_bytes().startswith(b"\x89PNG"))

    def test_preferences_and_removed_card(self):
        self.assertEqual(json.loads(self.cli("status"))["layout"], "nintendo")
        self.cli("preference", "controller_layout", "x360")
        self.cli("preference", "install_source", "secondary_sd")
        self.assertEqual(self.cli("select").strip(), "secondary_sd")
        self.mount_secondary(False)
        info = json.loads(self.cli("status"))
        self.assertFalse(info["second"])
        self.assertEqual((info["layout"], info["source"]), ("x360", "secondary_sd"))
        self.assertEqual(self.cli("select").strip(), "primary")
        self.mount_secondary(True)
        self.assertEqual(self.cli("select").strip(), "secondary_sd")

    def test_sh_entry_point_rejects_a_non_port_path(self):
        not_a_port = self.primary / "Roms/not-a-port.sh"
        not_a_port.touch()
        result = self.call("launch-port.sh", str(not_a_port), check=False)
        self.assertEqual(result.returncode, 2)
        self.assertIn("Choose a port script on one of your mounted cards.", result.stdout)

    def test_move_file_data_and_artwork(self):
        script, game = self.port()
        cover = self.primary / "Images/PORTS/A Port.png"
        cover.parent.mkdir(parents=True)
        shutil.copyfile(ROOT / "pak/res/icon.png", cover)
        self.assertNotIn("ports", json.loads(self.cli("status")), "sizes only for the Move screen")
        listed = json.loads(self.cli("ports"))
        self.assertTrue(listed["second"])
        self.assertEqual(listed["ports"][0]["source"], "primary")
        self.assertEqual(listed["ports"][0]["size"], script.stat().st_size + 9 + (game / "port.json").stat().st_size)
        self.assertIn("Port moved", self.cli("move", "primary", script.name))
        for original in (script, game, cover):
            self.assertFalse(original.exists())
            self.assertTrue((self.secondary / original.relative_to(self.primary)).exists())
        self.assertEqual(json.loads(self.cli("ports"))["ports"][0]["source"], "secondary_sd")

    def test_move_rollback_after_promoting_data(self):
        script, game = self.port()
        dest_script = self.secondary / script.relative_to(self.primary)
        original_publish = pm.publish
        def fail_launcher(src, dst):
            if dst == dest_script:
                raise OSError("fixture: destination disappeared")
            return original_publish(src, dst)
        with patch.object(pm, "publish", side_effect=fail_launcher):
            with self.assertRaisesRegex(OSError, "destination disappeared"):
                pm.move("primary", script.name)
        self.assertTrue(script.is_file())
        self.assertEqual((game / "game.dat").read_bytes(), b"game data")
        for card in (self.primary, self.secondary):
            self.assertEqual(list((card / "Roms/PORTS").glob(".leaf-move-*")), [])
        self.assertFalse((self.secondary / game.relative_to(self.primary)).exists())

    def test_move_collision_leaves_both_cards_untouched(self):
        script, _ = self.port()
        other, _ = self.port(self.secondary, script.name, "othergame")
        other.write_bytes(b"another port")
        result = self.call("settings.sh", "--cli", "move", "primary", script.name, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("already has", result.stderr)
        self.assertTrue(script.is_file())
        self.assertEqual(other.read_bytes(), b"another port")

    def test_patched_upstream_inventory_and_autoinstall(self):
        tree = PAYLOAD / "PortMaster"
        result = subprocess.run([sys.executable, "-B", str(ROOT / "tests/upstream.py"),
                                 str(self.primary), str(self.secondary)], cwd=self.root,
                                env={**os.environ, "PYTHONPATH": f"{tree}/pylibs:{tree}/exlibs",
                                     "LEAF_PM_DISABLE_SELF_UPDATE": "1"}, text=True,
                                capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_patched_device_info_names_rockchip_chips_as_ports_test_them(self):
        # Ports test for "RK3566"; the device tree, which device_info.txt reads on
        # xylem, says "rk3566". Run the lines the patch adds, as shipped.
        lines = (PAYLOAD / "PortMaster/device_info.txt").read_text().splitlines()
        start = lines.index('export DEVICE_CPU="$(detect_dynamic_cpu)"') + 1
        block = "\n".join(lines[start:lines.index("esac", start) + 1])
        self.assertIn("rk[0-9]*)", block)
        for detected, expected in (("rk3566", "RK3566"), ("rk3568", "RK3568"),
                                   ("rk3326", "RK3326"), ("RK3566", "RK3566"),
                                   ("a133plus", "a133plus"), ("h700", "h700"),
                                   ("rknot", "rknot"), ("aarch64", "aarch64"), ("", "")):
            result = subprocess.run(["/bin/sh", "-c", block + '\nprintf %s "$DEVICE_CPU"'],
                                    env={**os.environ, "DEVICE_CPU": detected}, text=True,
                                    capture_output=True)
            self.assertEqual((result.returncode, result.stdout), (0, expected), result.stderr)

    def test_patched_gui_finds_the_battery_by_type(self):
        # Mainline names the battery after its driver; PortMaster's fixed paths
        # miss "rk817-battery". sysfs entries are links to the device folders.
        devices, supplies = self.root / "devices", self.root / "power_supply"
        supplies.mkdir()
        for name, attrs in (("ac", {"type": "Mains"}),
                            ("pad-battery", {"type": "Battery", "scope": "Device",
                                             "capacity": "12"}),
                            ("rk817-battery", {"type": "Battery", "capacity": "73"}),
                            ("rk817-charger", {"type": "USB"})):
            (devices / name).mkdir(parents=True)
            for attr, value in attrs.items():
                (devices / name / attr).write_text(value + "\n")
            (supplies / name).symlink_to(devices / name)
        missing = self.root / "missing"
        tree = PAYLOAD / "PortMaster"
        code = (f"from pugwash.util import battery_level\n"
                f"print(battery_level((), {str(supplies)!r}),\n"
                f"      battery_level(({str(missing)!r},), {str(missing)!r}))\n")
        result = subprocess.run([sys.executable, "-B", "-c", code], cwd=self.root, text=True,
                                env={**os.environ, "PYTHONPATH": f"{tree}/pylibs:{tree}/exlibs"},
                                capture_output=True)
        self.assertEqual((result.returncode, result.stdout), (0, "73 None\n"), result.stderr)

    def tree(self):
        return sorted((str(p), p.is_symlink() or p.read_bytes()) for p in self.root.rglob("*")
                      if not p.is_dir())

    def test_entry_points_refuse_outside_xylem_before_writing(self):
        self.use_board(None)
        port = str(self.port()[0])
        before = self.tree()
        for script, args in (("launch.sh", ()), ("launch-port.sh", (port,)),
                             ("settings.sh", ("--cli", "status"))):
            with self.subTest(script=script):
                result = self.call(script, *args, check=False)
                self.assertEqual(result.returncode, 1)
                self.assertIn("runs only on Leaf on xylem", result.stdout + result.stderr)
                self.assertFalse(self.userdata.exists(), f"{script} wrote before its guard")
                self.assertEqual(self.tree(), before, f"{script} changed a file")

    def test_entry_points_accept_either_board_file(self):
        port = str(self.port()[0])
        for board in BOARD_FILES:
            self.use_board(board)
            with self.subTest(board=board):
                result = self.call("settings.sh", "--cli", "status", check=False)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn("layout", json.loads(result.stdout))
                # Past the guard, both launchers seed PortMaster before they
                # stop at the host's missing /usr/bin/pm-floor.
                for script, args in (("launch.sh", ()), ("launch-port.sh", (port,))):
                    shutil.rmtree(self.userdata, ignore_errors=True)
                    result = self.call(script, *args, check=False)
                    output = result.stdout + result.stderr
                    self.assertNotIn("runs only on Leaf on xylem", output)
                    self.assertTrue((self.live / pm.STAMP).is_file(), f"{script} stopped: {output}")

    def test_exit_sync_touches_only_launchers_changed_during_the_gui(self):
        old, _ = self.port()
        # Leaf passes whole seconds and FAT keeps 2 s: allow for both.
        time.sleep(3.2)
        since = int(time.time())
        new, _ = self.port(script_name="New Port.sh", game_name="newgame")
        result = self.call("scripts/sync-ports.sh", "sync", "--since", str(since)).stdout
        self.assertIn("1 changed ports", result)
        self.assertIn(b"\r", old.read_bytes())
        self.assertNotIn(b"\r", new.read_bytes())

    def test_online_update_survives_a_pak_reseed(self):
        self.call("scripts/ensure-portmaster.sh")
        release = json.loads((ROOT / "locks/portmaster-gui.lock.json").read_text())
        release["tag"] = "2026.12.01-0700"
        def cached_download(lock, archive):
            if not archive.is_file():
                shutil.copyfile(ROOT / "build/cache/PortMaster.zip", archive)
        with patch.object(pm, "latest_lock", return_value=release), \
             patch("prepare_payload.get_archive", side_effect=cached_download):
            pm.install(update=True)
        self.assertTrue((self.live.parent / pm.UPDATE_CACHE / "PortMaster.zip").is_file())
        # A new pak version: the stamp suffix changes and the seed runs again.
        pakjson = self.pak / "pak.json"
        version = json.loads(pakjson.read_text())["pak_version"]
        newer = version + ".1"
        pakjson.unlink()
        pakjson.write_text(json.dumps({"pak_version": newer}))
        vendor = self.pak / "vendor" / pm.STAMP
        original = vendor.read_text()
        vendor.unlink()
        vendor.write_text(original.replace(f"-{version}-", f"-{newer}-"))
        (self.live / pm.STAMP).write_text(release["tag"] + f"-{version}-old\n")
        with patch("prepare_payload.get_archive", side_effect=cached_download):
            self.assertIn(release["tag"], pm.install())
        self.assertTrue((self.live / pm.STAMP).read_text().startswith(f"{release['tag']}-{newer}-"))
        vendor.write_text(original)
        pm.install(force=True)
        self.assertFalse((self.live.parent / pm.UPDATE_CACHE).exists())
        self.assertEqual((self.live / pm.STAMP).read_text(), original)

    def test_sigterm_during_move_rolls_back(self):
        script, game = self.port()
        original_publish = pm.publish
        def term_then_publish(src, dst):
            os.kill(os.getpid(), signal.SIGTERM)
            return original_publish(src, dst)
        handlers = {sig: signal.getsignal(sig) for sig in (signal.SIGTERM, signal.SIGHUP)}
        self.addCleanup(lambda: [signal.signal(sig, h) for sig, h in handlers.items()])
        for sig in handlers:
            signal.signal(sig, pm.interrupt)
        with patch.object(pm, "publish", side_effect=term_then_publish):
            with self.assertRaises(pm.Interrupted):
                pm.move("primary", script.name)
        self.assertTrue(script.is_file())
        self.assertEqual((game / "game.dat").read_bytes(), b"game data")
        self.assertFalse((self.secondary / "Roms/PORTS/game").exists())
        for card in (self.primary, self.secondary):
            self.assertEqual(list((card / "Roms/PORTS").glob(".leaf-move-*")), [])

    def crash_move(self, point):
        """Kill a Move outright at a point, as a power cut would."""
        code = f"""
import os, shutil, sys
from pathlib import Path
sys.path.insert(0, {str(self.pak / "scripts")!r})
import maintenance as pm
pm.PAK = Path({str(self.pak)!r})
point = {point!r}
calls = {{"publish": 0, "flush": 0}}
real_publish, real_copy2 = pm.publish, shutil.copy2
def publish(src, dst):
    calls["publish"] += 1
    if (point, calls["publish"]) in (("hidden", 1), ("data", 2)):
        os._exit(9)
    return real_publish(src, dst)
def flush(card):
    calls["flush"] += 1
    if point == "done" and calls["flush"] == 3:
        os._exit(9)
def copy2(src, dst, **kwargs):
    if point == "stage":
        os._exit(9)
    return real_copy2(src, dst, **kwargs)
pm.publish, pm.flush_card, shutil.copy2 = publish, flush, copy2
pm.move("primary", "A Port.sh")
"""
        result = subprocess.run([sys.executable, "-B", "-c", code], capture_output=True, text=True)
        self.assertEqual(result.returncode, 9, result.stderr)

    def staged(self):
        return [p for card in (self.primary, self.secondary)
                for p in (card / "Roms/PORTS").glob(".leaf-move-*")]

    def test_interrupted_move_recovers_at_next_action(self):
        for point, finished in (("stage", False), ("hidden", False), ("data", False), ("done", True)):
            with self.subTest(point=point):
                script, game = self.port()
                self.crash_move(point)
                self.assertTrue(self.staged())
                if point != "stage":
                    self.assertFalse(script.exists(), "the launcher is hidden mid-move")
                    # The second card is away: recovery waits for it.
                    self.mount_secondary(False)
                    self.cli("status")
                    self.assertTrue(self.staged())
                    self.mount_secondary(True)
                with daemon_requests(Path(os.environ["UMRK_DAEMON_SOCKET"])) as seen:
                    notice = json.loads(self.cli("status"))["notice"]
                self.assertEqual(self.staged(), [])
                # A recovered Move asks Leaf to rescan; a cleaned-up staging alone doesn't.
                self.assertEqual(seen, [] if point == "stage" else [{"type": "scan-library"}])
                here, there = (self.secondary, self.primary) if finished else (self.primary, self.secondary)
                self.assertTrue((here / "Roms/PORTS/A Port.sh").is_file())
                self.assertEqual((here / "Roms/PORTS/game/game.dat").read_bytes(), b"game data")
                self.assertFalse((there / "Roms/PORTS/A Port.sh").exists())
                self.assertFalse((there / "Roms/PORTS/game").exists())
                if point != "stage":
                    self.assertIn("Finished moving" if finished else "Undid an interrupted move", notice)
                for card in (self.primary, self.secondary):
                    shutil.rmtree(card / "Roms/PORTS")
                    (card / "Roms/PORTS").mkdir()


if __name__ == "__main__":
    unittest.main(verbosity=2)
