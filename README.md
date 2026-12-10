# Lucid LAN

An experimental LAN mod for Lucid Blocks 5.2.0 for Windows. Each player needs the same game build and the same mod package.

## Install

1. Download [lucid-lan.pck](./lucid-lan.pck) from this repository.
2. Close Lucid Blocks. In Steam, right-click **Lucid Blocks** and select **Manage → Browse local files**.
3. Copy `lucid-lan.pck` into the `mods` folder beside `lucid-blocks.exe`. Create `mods` if needed, and replace the old LAN PCK if you're updating.
4. Install the same PCK on every player's computer, then restart the game.

```text
lucid-blocks/
  lucid-blocks.exe
  mods/
    lucid-lan.pck
```

## Play on LAN

1. **Host** opens or creates a local world. Hosting starts automatically.
2. **Guests** open **LAN Multiplayer** from the title screen and click the world under **Nearby hosts**. If it does not appear, enter the address shown under **Your LAN IP** in the host's menu and select **Join**.
3. Open **LAN Multiplayer** from the pause menu or press **F8** to disconnect. Returning to the title screen ends the host's session.

If Windows Firewall prompts the host, allow access on **Private networks**. Gameplay uses UDP `27631` and discovery uses UDP `27632`.

Players can explore independently in the host's current dimension. Each computer streams terrain around its own player. Guests receive a new world offer when the host finishes loading a dimension.

Guests have a small HUD arrow pointing toward the host. The host's arrow points toward the average position of guests in the current dimension and hides when nobody has joined. Guest inventory, hotbar, equipment, and fusion slots persist after death and reconnect. The mod stores those items on the guest's computer separately for each hosted world.

When guests join or respawn, the mod repairs any Mudra or Sword they already carry and adds a Mudra, Sword, or Bubblebear Capsule they are missing if a hotbar or backpack slot is free.

Guests use **Leave LAN World** in the pause menu. This saves their inventory and returns to the title screen without adding a local world to the save list. The host manages the world save.

Aim at another player's avatar and use the normal **Attack** control to hit them in melee. PvP uses a fixed damage value with the game's armor and invulnerability rules. Projectiles still use the game's single-player behavior.

## Prototype limits

When guests join an existing world, they receive the host's modified terrain chunks for the current dimension before spawning. Each computer generates the remaining terrain from the host's seed. Ordinary block placements and breaks sync during play. Edits outside the host's loaded terrain are queued until the host loads those chunks during the session. Creatures, dropped items, and water and fire simulation can differ between computers. Each player gets a randomly chosen creature avatar for the session.

Leylines use the host's story progress and challenge selection. A guest can use a Leyline while its area is loaded on the host. If it opens a challenge, everyone loads the same arena and follows the host back out. Story rewards are recorded in the host's save.

## Build

Use [Godot RE Tools](https://github.com/GDRETools/gdsdecomp/releases/tag/v2.7.4) to package the contents of `pack/` for the game's mod loader.

```powershell
New-Item -ItemType Directory -Force dist
gdre_tools.exe --headless --pck-create=pack --pck-version=2 --pck-engine-version=4.6.0 --output=dist/lucid-lan.pck
Copy-Item -LiteralPath dist/lucid-lan.pck -Destination lucid-lan.pck
```
