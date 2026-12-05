# PortMaster for Leaf on xylem

Browse and download Linux and indie ports on your Miniloong Pocket 1 or RG DS
Plus running Leaf on xylem. Open **PortMaster** in **Apps** and press **A**.
Your installed ports appear under **Games > Ports**.
Your first launch sets up the bundled PortMaster files on your primary card.
PortMaster reuses them on later launches.

This pak runs only on Leaf on xylem. On stock firmware, install PortMaster from
Pak Rat instead.

Press **X** on **PortMaster** in **Apps** to open **PortMaster Settings**. You
can change your button layout or default install card, move a port between
cards, update or restore the bundled PortMaster GUI, and repair a manual port
drop. Updating or restoring keeps your configuration, downloaded runtimes,
themes, and queued installs. An update you installed stays in place when Pak
Rat updates this pak. **Reset PortMaster to Bundled** goes back to the bundled
GUI.
Choose **Sync Artwork & Rescan Library** to refresh cover art and your list
of installed ports without opening PortMaster.

## Sideloading a port

To sideload a PortMaster ZIP, put it in `Roms/PORTS/autoinstall/` on the card
you selected in **Default Install Card**, then open **PortMaster** to install
it. PortMaster reads `autoinstall/` only on that card:

- If you chose your second card and it isn't inserted, PortMaster reads
  `Roms/PORTS/autoinstall/` on your primary card instead.
- A ZIP in the `autoinstall/` folder on your other card stays there. Move it to
  the card you selected, or change **Default Install Card**.

Use **Update PortMaster GUI** for updates to PortMaster itself.

## Your second card isn't inserted

PortMaster installs to your primary card until your second card is inserted
again. Insert both cards before you move a port and leave them inserted until
the move completes.

## A move was interrupted

If your handheld loses power or PortMaster is closed during a move, the next
time you open PortMaster or **PortMaster Settings** with both cards inserted,
the move is finished if your port already reached the other card, and undone if
it didn't. Until then, don't delete the `.leaf-move-*` folders in
`Roms/PORTS/`. Their `move.json` files map the staged files back to their
original paths.

## A manual port isn't showing up

Choose **Repair Manual Port Drops** in **PortMaster Settings**. Your port's
launch script belongs directly in `Roms/PORTS/`, alongside its game folder.
You may need game files you own to start some ports.

## Build

Run `make dist-pakrat` with Docker, Python 3.12 or later, curl, git, and zip to
build both packages under `dist/`. To build a single pak directory, run
`make package-platform PLATFORM=mlp1` or `make package-platform PLATFORM=rgdsplus`.
The build fetches the pinned Catastrophe commit into `build/deps/`, and fetches
again when the pin changes. `CATASTROPHE_DIR` and `XYLEM_IMAGE` override the
Catastrophe checkout and the Docker toolchain, which is pinned by digest.

Run `make test` with native SDL2, SDL2_ttf, SDL2_image, pkg-config, and a Leaf
checkout for its validators (`LEAF_DIR`, `../Leaf` by default) to check pak
behavior and Westonpack launch compatibility. It also checks that the Makefile,
`pak/pak.json`, and `pakrat.json` give the same version. Run
`make test-runtime` to check both PWM guard ABIs, the input hotplug watcher, and
a port launch in Docker. These tests do not require a handheld.

## Credits

PortMaster is developed by [the PortMaster team](https://portmaster.games/).
This pak is maintained by UMRK. Ask Leaf for help with this pak and xylem
integration.
