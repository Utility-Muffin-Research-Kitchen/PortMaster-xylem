# SPDX-License-Identifier: MIT
"""Keep HarbourMaster's writes and ownership checks scoped to one card."""
from contextlib import contextmanager
import os
from pathlib import Path
import re

from .util import name_cleaner


def mount_id(root):
    found = None
    with open("/proc/self/mountinfo", encoding="utf-8", errors="replace") as stream:
        for line in stream:
            fields = line.split()
            mountpoint = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m[1], 8)), fields[4])
            if mountpoint == str(root):
                found = (fields[0], fields[2], root.stat().st_dev)
    return found


def configure(hm):
    hm.leaf_selected = os.environ.get("LEAF_PM_SELECTED_SOURCE_ID")
    hm.leaf_cards = {}
    hm.leaf_owners = {}
    if not hm.leaf_selected:
        return
    for source in os.environ.get("HM_PORTS_READ_SOURCE_IDS", "").split(":"):
        if source not in ("primary", "secondary_sd"):
            continue
        value = os.environ.get(f"HM_PORTS_SOURCE_{source}_PATH")
        if not value:
            continue
        ports = Path(value)
        root = ports.parent.parent
        if ports != root / "Roms/PORTS" or ports.resolve() != ports:
            continue
        identity = mount_id(root)
        if identity is not None:
            hm.leaf_cards[source] = (ports, root, identity)
    if available(hm, hm.leaf_selected) != hm.ports_dir:
        raise OSError("Your selected port card is no longer mounted.")


def available(hm, source):
    card = hm.leaf_cards.get(source)
    if card is not None:
        ports, root, identity = card
        if mount_id(root) == identity and ports.resolve() == ports:
            return ports
    return None


@contextmanager
def use_card(hm, ports):
    original = hm.ports_dir, hm.scripts_dir
    hm.ports_dir = hm.scripts_dir = ports
    try:
        yield
    finally:
        hm.ports_dir, hm.scripts_dir = original


def load_ports(hm):
    if not hm.leaf_selected:
        return hm._leaf_load_one_card()
    installed, broken, unknown, owners = {}, {}, [], {}
    for source in sorted(hm.leaf_cards, key=lambda s: s != hm.leaf_selected):
        ports = available(hm, source)
        if ports is None or not ports.is_dir():
            continue
        with use_card(hm, ports):
            hm._leaf_load_one_card()
            for store, entries in ((installed, hm.installed_ports), (broken, hm.broken_ports)):
                for name, info in entries.items():
                    if name not in owners or (name in broken and store is installed):
                        if store is installed:
                            broken.pop(name, None)
                        owners[name] = source
                        store[name] = info
            unknown.extend(hm.unknown_ports)
    hm.installed_ports, hm.broken_ports = installed, broken
    hm.unknown_ports, hm.leaf_owners = unknown, owners


def allow_install(hm, name):
    if not hm.leaf_selected:
        return True
    destination = available(hm, hm.leaf_selected)
    owner = hm.leaf_owners.get(name_cleaner(name))
    if destination is None:
        reason = "Your selected port card is no longer mounted."
    elif owner is not None and owner != hm.leaf_selected:
        reason = "Choose the card that already has this port in PortMaster Settings before reinstalling it."
    else:
        return True
    hm.last_install_error = reason
    hm.callback.message_box(reason)
    return False


def uninstall(hm, name):
    if not hm.leaf_selected:
        return hm._leaf_uninstall_one_card(name)
    source = hm.leaf_owners.get(name.casefold())
    ports = available(hm, source)
    if ports is None:
        hm.callback.message_box("The card with this port is no longer available.")
        return 255
    try:
        with use_card(hm, ports):
            hm._leaf_load_one_card()
            if available(hm, source) != ports:
                return 255
            return hm._leaf_uninstall_one_card(name)
    finally:
        load_ports(hm)
