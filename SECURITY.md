# Security

## Reporting a problem
Please don't open a public issue for security problems. Use GitHub's **private vulnerability reporting** (Security tab › "Report a vulnerability") on this repository. You'll get a reply within a week.

Especially welcome: any way to make Diskski move or delete something its rules say it must not (a path rated Keep or System, a protected folder, anything outside the item you selected).

## What Diskski does with your data
- It reads file names and sizes on your Mac. Nothing leaves the machine: the app makes no network connections and has no telemetry.
- The last scan includes names, sizes, file counts, modification dates and access flags. The cache is unencrypted and restricted to your account (mode `0600`). It lives at `~/Library/Application Support/Diskski/last-scan.bin`.
- Local development builds include report and screenshot commands. Treat their output as private. Release builds omit these commands.
- It never asks for admin rights. Files it can't move as you are left alone.
- Everything it removes goes to the Trash first. Only **Empty Trash** deletes permanently, after asking.

## Supported versions
Only the latest release gets fixes.
