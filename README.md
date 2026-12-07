# Lucid LAN

An experimental LAN mod for Lucid Blocks 5.2.0 for Windows. Each player needs the same game build and the same mod package.

## Install and play

1. Copy `dist/lucid-lan.pck` into the `mods` folder beside `lucid-blocks.exe` on each computer. Create the folder if needed.
2. The host loads a world, opens **LAN Multiplayer** from the pause menu, and selects **Host**. The zone starts at the largest supported half-width for the host's render distance. The host can reduce it in the same panel.
3. Guests open **LAN Multiplayer** from the title screen and click a world under **Nearby hosts**. If the world does not appear, enter the host's LAN IP and select **Join**. If Windows asks about network access on the host, allow it on the private network. Gameplay uses UDP port `27631` and discovery uses UDP port `27632`.
4. Open **LAN Multiplayer** and select **Disconnect** to leave. **F8** also opens the LAN menu.

The playable zone follows the host. Guests collide with six invisible walls around the zone. If the host moves the boundary past a guest, the mod moves the guest back inside. The host can resize the zone while playing. Guests receive a new world offer when the host finishes loading a dimension.

| Host render distance | Maximum full zone width |
| --- | ---: |
| 48 blocks | 32 blocks |
| 64 or 80 blocks | 64 blocks |
| 128 blocks | 96 blocks |

## Prototype limits

Use a fresh test world. Guests generate terrain from the host's seed and receive ordinary block placements and breaks made during the current visit. Existing save edits, explosions, creatures, dropped items, inventories, and water and fire simulation can differ between computers. Each player gets a randomly chosen creature avatar for the session. A guest uses a separate local LAN save slot, which can persist if the game saves it.

## Build

Use [Godot RE Tools](https://github.com/GDRETools/gdsdecomp/releases/tag/v2.7.4) to package the contents of `pack/` for the game's mod loader.

```powershell
New-Item -ItemType Directory -Force dist
gdre_tools.exe --headless --pck-create=pack --pck-version=2 --pck-engine-version=4.6.0 --output=dist/lucid-lan.pck
```
