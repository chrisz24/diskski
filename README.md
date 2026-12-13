<img src="assets/icon.svg" width="64" height="64" alt="">

# Diskski

A Mac app that shows what's taking up space on your disk, says whether each thing is safe to remove, and takes apart the mysterious "System Data" category.

![Overview](docs/overview.png)

## Features
- **Overview**: the disk split into categories (Applications, Documents, Developer, System Data…) that add up to what the disk reports, plus how much is safe to remove and how much is purgeable.
- **Clean Up**: caches, build data, installers, `node_modules` and leftovers of uninstalled apps, found anywhere on the disk and sorted by safety. Tick items and move them to the Trash.
- **System Data**: every known piece of System Data (caches, logs, Xcode, simulators, device backups, Docker, temp files, swap, snapshots, hidden APFS volumes), what it is and the right way to shrink it.
- **Browse**: drill into any folder, biggest first, with a safety rating and explanation for every item.
- **Large Files**: the 300 biggest files on the Mac, filterable by rating.
- **Undo**: after a move, Undo (⌘Z) puts everything back. **Empty Trash** is the only permanent delete and always asks first.
- The last scan is saved and shown instantly on the next launch while a fresh scan runs.

![System Data](docs/systemdata.png)

## Safety ratings

| Rating | Meaning |
|---|---|
| Safe to remove | Rebuilt or re-downloaded automatically (caches, logs, DerivedData, installers). |
| Review first | Your files or app data. Fine to remove if you don't need it. |
| Keep | An app needs it; manage it from inside the app (Mail, Photos, iCloud Drive…). |
| System | Part of macOS. Diskski refuses to touch it. |

The rules live in [`Sources/DiskskiKit/Safety.swift`](Sources/DiskskiKit/Safety.swift) and are pinned by tests. Diskski never deletes outright: everything goes to the Trash. `Cleaner` re-checks every request against the rules, so protected folders, anything not rated removable, `..` paths and symlinked folders are refused in code, whatever the UI asks.

## How it works
- Scans `/System/Volumes/Data` with `fts(3)` in parallel. Sizes are space actually used on disk (allocated blocks); hard links are counted once.
- Reads volume figures from `diskutil` and local snapshots from `tmutil`, so the categories reconcile with what macOS reports. Anything the scan couldn't see shows as "Not measured".
- Scanning and cleanup run locally. Sparkle contacts the update server to check for releases and download updates.

## Requirements
- macOS 26 or later on Apple silicon (release builds are arm64; Intel Macs can build from source).
- To build from source: Xcode 26.4 or later (Swift 6.3+).
- **Full Disk Access** (recommended): without it macOS hides some folders, so System Data is shown as a lower bound (marked ≥).

## Install

### Download
1. Download `Diskski-<version>.dmg` from [Releases](https://github.com/chrisz24/diskski/releases).
2. Open the disk image and drag **Diskski** onto the **Applications** shortcut.
3. Eject the disk image and open Diskski from Applications.

### Updates
If you have 0.1.0 or 0.1.1, install the new DMG once. Starting with 0.1.2, choose **Diskski → Check for Updates…** to check manually. In **Diskski → Settings**, you can turn daily checks off, enable automatic installation or opt into beta releases.

### Build from source
```sh
git clone https://github.com/chrisz24/diskski.git
cd diskski
make run       # runs the tests, builds, signs, installs to ~/Applications and opens it
```
`make run` signs with your **Apple Development** certificate if you have one (any free Apple ID signed into Xcode gives you one), otherwise ad hoc. A stable signature matters: Full Disk Access is tied to it, so an ad-hoc build loses the permission on every rebuild.

## Give it Full Disk Access
1. Open **System Settings › Privacy & Security › Full Disk Access**.
2. Click **+**, choose **Diskski** in Applications (or `~/Applications` for a source build), and turn it on.
3. Quit and reopen Diskski. The banner on the Overview disappears once access is granted.

Without Full Disk Access, macOS may ask separately for access to Desktop, Documents and Downloads.

## Usage
- Open the app; the first scan of a full disk takes about a minute. Use the ↻ button to rescan.
- **Clean Up** › tick items (or **Select All Safe**, ⌘A) › **Move to Trash…** (⌘⌫). Undo with ⌘Z.
- **System Data** › **Managed by macOS** › **macOS downloadable assets** opens controls for Siri, voices, dictionaries and fonts. Make changes in the system app, then click **Rescan** to check usage.
- **Browse**: double-click or Return opens a folder; ⌘[ / ⌘] go back and forward; ⌘↑ goes to the enclosing folder.

Local builds installed with `make install` include two diagnostics. Their output can contain personal paths. GitHub release builds omit both commands.
```sh
make report    # prints this Mac's Clean Up list as text, to audit the rules
Diskski.app/Contents/MacOS/Diskski --capture DIR   # renders every screen (light and dark) into DIR as PNGs
```

## Development
```sh
make check     # warnings-as-errors build + every test (make install runs this first)
make test      # tests only
make icon      # regenerate the app icon from scripts/make-icon.swift
make clean
```
Layout: `Sources/DiskskiKit` is the scanner, safety rules, cleaner and accounting (no UI, fully tested); `Sources/Diskski` is the SwiftUI app; `Tests/DiskskiKitTests` uses fake home folders under a temp directory.

Personal build settings go in an untracked `local.mk`, for example:
```make
BUNDLE_ID := com.example.diskski
```

### Release build
```sh
# Packaging dependency only. Run in an active Python virtual environment.
python3 -m pip install dmgbuild==2.0.0
make release                          # test and sign the app
make notarize NOTARY_PROFILE=notary   # submit the zipped app to Apple and staple it
make dmg                              # build the signed drag-to-install disk image
make notarize-dmg NOTARY_PROFILE=notary  # submit the DMG, staple and update its SHA-256
```
`make release` uses the first **Developer ID Application** identity in your keychain (needs the paid Apple Developer Program). To sign from a keychain that isn't in your search list, set `DIST_KEYCHAIN` (its path) and `DIST_PW` (a file holding its password) in `local.mk`. `NOTARY_PROFILE` is a profile saved with `xcrun notarytool store-credentials`.

Logs: `log stream --predicate 'subsystem == "com.zikopoulos.diskski"'` (use your own `BUNDLE_ID` if you changed it). Every move, refusal and Empty Trash is logged.

### In-app update feed
After notarizing the app, run `make update-manifest UPDATE_MANIFEST_TOOL=/path/to/make_update_manifest.py` with the update host’s manifest generator and the Sparkle signing key in your login keychain. This verifies the signature, archive digest and version. Attach the final ZIP and `update.json` to the GitHub release alongside the DMG and checksum. The mirror imports these into the [Diskski appcast](https://updates.chrisziko.net/diskski/appcast.xml). Never replace the ZIP after signing it.

Forks should use their own bundle identifier, feed URL and EdDSA key pair. Update the feed check in `scripts/verify-update.swift` accordingly.

## Uninstall
1. Quit Diskski and delete **Diskski.app** (or run `make uninstall` for a source build).
2. Delete the saved scan: `rm -rf ~/Library/Application\ Support/Diskski`.
3. Remove it from **System Settings › Privacy & Security › Full Disk Access**.

## Troubleshooting
| What you see | Fix |
|---|---|
| Banner "Give Diskski Full Disk Access for complete results", sizes marked ≥ | Grant Full Disk Access (above), then quit and reopen. |
| Full Disk Access is on but the banner is back after rebuilding | The build's signature changed. Remove Diskski from the list, add the new build again. Build with an Apple Development certificate to avoid this. |
| "Owned by the system — needs your password" on a Clean Up row | Diskski never asks for admin rights. Use **Show in Finder** and remove it there. |
| "The scan counted more than the disk reports" | APFS clones (copies that share space) are counted once per copy, so some figures are upper bounds. |
| macOS and volume sizes show as Unknown | `diskutil` couldn't be read; the rest of the numbers are still correct. |
| `make release`: "No 'Developer ID Application' signing identity found" | You need a Developer ID certificate (Apple Developer Program). For your own Mac, use `make run` instead. |

## Privacy
- Diskski reads file names and sizes on your Mac and keeps them on your Mac. Scan results stay local. There are no analytics or telemetry.
- The last scan (file metadata, no file contents) is saved in `~/Library/Application Support/Diskski/last-scan.bin`.
- It runs `diskutil` and `tmutil` read-only to get volume and snapshot figures.

## Limitations
- APFS cloned files are counted at full size each, so totals can exceed what the disk reports (the app says so when it happens).
- Not sandboxed (a disk-usage tool must read the whole disk), so it can't be on the Mac App Store.
- Items owned by root aren't moved; Diskski points you to Finder instead.

## Contributing
See [CONTRIBUTING.md](CONTRIBUTING.md). Security problems: see [SECURITY.md](SECURITY.md).

## License
[MIT](LICENSE)
