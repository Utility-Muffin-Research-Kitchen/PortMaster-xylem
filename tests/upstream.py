import os
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import sys

from harbourmaster import leaf_sources
from harbourmaster.hm_ports import PortsMixin
from pugwash.autoinstall import run_autoinstall

primary, secondary = (Path(p) / "Roms/PORTS" for p in sys.argv[1:])
os.environ.update(HM_PORTS_READ_SOURCE_IDS="primary:secondary_sd",
                  HM_PORTS_SOURCE_primary_PATH=str(primary),
                  HM_PORTS_SOURCE_secondary_sd_PATH=str(secondary),
                  LEAF_PM_SELECTED_SOURCE_ID="secondary_sd")


class Manager(PortsMixin):
    def __init__(self):
        self.ports_dir = self.scripts_dir = secondary
        self.callback = SimpleNamespace(message_box=lambda text: None)
        self.last_install_error = None
        self.removed = None
        leaf_sources.configure(self)

    def _leaf_load_one_card(self):
        name = "first.zip" if self.ports_dir == primary else "second.zip"
        self.installed_ports = {name: {}}
        self.broken_ports, self.unknown_ports = {}, []

    def _leaf_uninstall_one_card(self, name):
        assert name in self.installed_ports
        self.removed = self.ports_dir, name
        return 0


with patch.object(leaf_sources, "mount_id", return_value=(1, "1:2", 42)):
    hm = Manager()
    hm.load_ports()
    assert set(hm.installed_ports) == {"first.zip", "second.zip"}
    assert not leaf_sources.allow_install(hm, "first.zip")
    assert leaf_sources.allow_install(hm, "third.zip")
    assert leaf_sources.uninstall(hm, "first.zip") == 0
    assert hm.removed == (primary, "first.zip")
    assert hm.ports_dir == secondary
    hidden = secondary / ".leaf-move-fixture"
    hidden.mkdir()
    (hidden / "port.json").touch()
    assert hidden not in list(hm._iter_ports_dir())
    assert not list(hm._leaf_port_files())

public = secondary / "autoinstall"
public.mkdir()
archive = public / "PoRtMaStEr.ZiP"
archive.touch()
result, = run_autoinstall(hm, SimpleNamespace(message=lambda text: None), [public])
assert not result.ok and "PortMaster Settings" in result.reason and archive.is_file()
