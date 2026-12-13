# Changelog

## 0.1.3 — 2026-12-13
- Diskski now runs on macOS 15 Sequoia and later. One universal download supports Apple silicon and Intel Macs.
- The System Data shortcuts now show instructions for Sequoia’s Spoken Content settings and Siri on Intel Macs.

## 0.1.2 — 2026-12-13
- Choose **Diskski → Check for Updates…** to check for new versions without leaving the app.
- Open **Diskski → Settings** to change daily checks, automatic installation and beta releases.
- Updates use Sparkle and signed downloads. Disk scans stay on your Mac.

## 0.1.1 — 2026-12-13
- Install by dragging Diskski onto Applications in the new disk image.
- Open Siri, voice, dictionary and font controls from System Data, then rescan to check disk usage.
- Protect synced folders, app data and media libraries when a subfolder looks like build output.
- Refuse cleanup when a folder path cannot be verified and check for redirected folders before Undo.
- Restrict scan-cache permissions, reject malformed cache entries and mark file paths private in cleanup logs.
- Omit report and screenshot commands from distribution builds. Local screenshot mode no longer touches Downloads.

## 0.1.0 — 2026-12-05
First release.
- Overview of disk usage by category, reconciled with what the disk reports.
- Clean Up list with Safe / Review / Keep / System ratings; moves to the Trash with Undo (⌘Z).
- System Data broken into known locations, with what each is and how to shrink it.
- Browse any folder with ratings and explanations; Large Files list.
- Last scan shown instantly on launch while a fresh scan runs.
- Empty Trash is the only permanent delete and always asks first.
