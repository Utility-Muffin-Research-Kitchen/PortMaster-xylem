# PortMaster for Leaf on Xylem

Browse and download Linux and indie ports on your Miniloong Pocket 1 or RG DS
Plus running Leaf on Xylem. Open **PortMaster** in **Apps** and press **A**.
Your installed ports appear under **Games > Ports**.
Your first launch sets up the bundled PortMaster files on your primary card.
PortMaster reuses them on later launches.

Press **X** on **PortMaster** in **Apps** to open **PortMaster Settings**. You
can change your button layout or default install card, move a port between
cards, update or restore the bundled PortMaster GUI, and repair a manual port
drop. Updating or restoring keeps your configuration, downloaded runtimes,
themes, and queued installs.
Choose **Sync Artwork & Rescan Library** to refresh cover art and your list
of installed ports without opening PortMaster.

To sideload a PortMaster ZIP, put it in `Roms/PORTS/autoinstall/` on the card
you selected in **Default Install Card**. Open **PortMaster** to install it.
Use **Update PortMaster GUI** for updates to PortMaster itself.

## Your second card isn't inserted

PortMaster installs to your primary card until your second card is inserted
again. Insert both cards before you move a port and leave them inserted until
the move completes. If a move is interrupted, don't delete the `.leaf-move-*`
folders. Their `move.json` files map the staged files back to their original
paths.

## A manual port isn't showing up

Choose **Repair Manual Port Drops** in **PortMaster Settings**. Your port's
launch script belongs directly in `Roms/PORTS/`, alongside its game folder.
You may need game files you own to start some ports.

## Build

Run `make dist-pakrat` with Docker, Python 3.12 or later, curl, and zip to build
both packages under `dist/`. To build a single pak directory, run
`make package-platform PLATFORM=mlp1` or `make package-platform PLATFORM=rgdsplus`.
`CATASTROPHE_DIR` and `XYLEM_IMAGE` override the Catastrophe checkout and Docker
toolchain. A clean checkout fetches pinned Catastrophe if the workspace
worktree is absent.

Run `make test` with native SDL2, SDL2_ttf, SDL2_image, pkg-config, and the
Leaf validator checkout (`LEAF_DIR`) to check pak behavior and Westonpack
launch compatibility. Run `make test-runtime` to check both
PWM guard ABIs and the input hotplug binder in Docker. These tests do not
require a handheld.

## Credits

PortMaster is developed by [the PortMaster team](https://portmaster.games/).
This pak is maintained by UMRK. Ask Leaf for help with this pak and Xylem
integration.
