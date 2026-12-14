# etf-tools

Small standalone tools for ETF, starting with a simple updater that works
before the full launcher exists.

## Download

Download the latest updater package:

```text
https://github.com/ensiform/etf-tools/releases/latest/download/ETF-Update.zip
```

Extract it and double-click `Update-ETF.cmd`.

Windows-only for now. PowerShell 7 is supported, but automatic Linux install
detection is intentionally deferred until the launcher exists.

## ETF updater

Double-click `Update-ETF.cmd`, or run the PowerShell script directly:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\etf-update.ps1
```

Options:

```powershell
.\Update-ETF.cmd -Channel dev
.\Update-ETF.cmd -Check
.\Update-ETF.cmd -Channel dev -InstallPath "C:\Path\To\Wolfenstein - Enemy Territory"
.\Update-ETF.cmd -Launch
```

- `-Channel stable` uses the latest stable ETF release.
- `-Channel dev` uses the rolling dev pre-release.
- If omitted, the script prompts and defaults based on the installed version.
- If no stable release exists yet, stable automatically falls back to dev.
- `-Check` downloads and verifies the selected build without changing files.
- `-Yes` skips the install confirmation prompt.
- `-KeepBackups <n>` sets how many recent backups to retain (default 3).
- `-AllowForeignModules` continues if another pak/loose file could shadow ETF cgame/ui modules.
- `-Launch` starts the game after a successful update.

Double-clicking `Update-ETF.cmd` is interactive: it prompts for the install
folder if it cannot detect one, offers the channel when both stable and dev are
available, shows installed/available versions, and asks before changing files.
Windows PowerShell 5.1+ is enough; PowerShell 7 also works.

## What it does

1. Finds the ET install (or prompts for it) and remembers it in
   `%LOCALAPPDATA%\ETF\updater.json`.
2. Downloads the selected channel's `manifest.json`.
3. Downloads the single ETF bundle and verifies its SHA-256.
4. Extracts and verifies every file listed in the manifest `content`.
5. Refuses to update while ET/ETe is running.
6. Backs up files that will be replaced under
   `%LOCALAPPDATA%\ETF\backups\<timestamp>` and keeps only the newest three
   backups by default.
7. Quarantines legacy/renamed ETF and base paks in the same backup folder:
   `zetf-*.pk3`, `zetf_client.*.pk3`, `zetf_client_*.pk3`,
   `etf_pak6-*.pk3`, `etf_pak6.*.pk3`, `etf_pak6_*.pk3`, and a mod-folder
   copy of legacy `mp_bin.pk3`. Filename patterns are only candidates; the
   pak is quarantined only if it actually contains cgame/ui/qagame modules
   (or `pak6.dat` for an asset pak). A custom `zetf_mymap.pk3` or
   `zetf_client_textures.pk3` with no modules is left alone.
8. Checks `etf\` for other `.pk3` files or loose `cgame`/`ui` files that could
   shadow ETF's client modules. It warns and aborts unless
   `-AllowForeignModules` is specified. Known legacy/base paks are quarantined
   rather than reported as foreign.
9. Installs the bundle into `etf\` and verifies the installed hashes.
10. Rolls back the overwritten files if installation fails.

The bundle currently contains the universal `zetf_client.pk3`, the platform
qagame modules, `version.json`, and the pinned `etf_pak6.pk3`.

## Server use

Use the same updater for server installs. The bundle includes `qagame` plus the
client pak and pak6 that servers need for FastDL/in-game downloads.

1. Stop the ETF/ETe dedicated server.
2. Run `Update-ETF.cmd -Yes` (optionally with `-Channel dev`).
3. Restart the server.

Do not use `-Launch` on a dedicated server. The updater refuses to run while
`etded`, `eted`, `etlded`, or `ete.ded` is running.

## Notes

- The stable channel returns a friendly error until the first real stable ETF
  release exists; use `-Channel dev` for now.
- The script verifies SHA-256 hashes from the release manifest, but the
  manifest itself is not signed yet.
- The updater does not update itself.
- This is intended as a stopgap until the full launcher is ready.
- License: GPLv3, same as ETF.
