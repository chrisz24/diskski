# Security

## Reporting a problem
Please don't open a public issue for security problems. Use GitHub's **private vulnerability reporting** (Security tab › "Report a vulnerability") on this repository. You'll get a reply within a week.

Especially welcome: any way to make Diskski move or delete something its rules say it must not (a path rated Keep or System, a protected folder, anything outside the item you selected).

## What Diskski does with your data
- Scan results stay on your Mac. There is no telemetry. Sparkle contacts `updates.chrisziko.net` over HTTPS for update checks, release notes and downloads. The server receives ordinary request metadata such as IP address and app version. Turn off daily checks in Diskski → Settings to check manually.
- The last scan includes names, sizes, file counts, modification dates and access flags. The cache is unencrypted and restricted to your account (mode `0600`). It lives at `~/Library/Application Support/Diskski/last-scan.bin`.
- Local development builds include report and screenshot commands. Treat their output as private. Release builds omit these commands.
- It never asks for admin rights. Files it can't move as you are left alone.
- Everything it removes goes to the Trash first. Only **Empty Trash** deletes permanently, after asking.

## Update verification
Diskski uses Sparkle to verify EdDSA signatures against the public key in the app bundle. The private key stays off the update server. Distribution builds are signed with Developer ID and notarized by Apple.

## Supported versions
Only the latest release gets fixes.
