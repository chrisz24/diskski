# Contributing

Thanks for helping. Before opening a pull request:

1. `make check` must pass (warnings are errors, every test passes).
2. Changes to the safety rules (`Sources/DiskskiKit/Safety.swift`) need a test row in `Tests/DiskskiKitTests/SafetyTests.swift`. A rule may only rate something **Safe** if the app or macOS rebuilds or re-downloads it on its own.
3. Never add a code path that deletes without going through the Trash. `Cleaner.emptyTrash()` is the only permanent delete.
4. Tests must not touch your real home folder; use the fixtures in `Tests/DiskskiKitTests/Fixtures.swift`.

Bug reports: include your macOS version and, for a wrong rating, the path (with your username replaced) and what you expected.
