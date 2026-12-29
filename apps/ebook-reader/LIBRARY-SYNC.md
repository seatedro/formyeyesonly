# One library on iPhone and Mac

Turn on **Sync with iCloud** in Shiori on each device using the same Apple Account. On iPhone tap the cloud beside **+**. On Mac click **iCloud Sync** at the bottom of the sidebar. The switch starts off. There is no folder to choose.

The first sync merges the books already on each device, including pre-shelf iPhone libraries and copies previously transferred to Mac. Leave Shiori open at the library for the initial transfer. Identical EPUBs and mark IDs merge without reimporting; editions with different bytes stay separate. Original files aren't edited. iCloud delivery is asynchronous: “Last checked” is a local check, not confirmation from another device.

## Privacy and migration

- The app uses iCloud Documents in `iCloud.ro.seated.shiori`, outside the public Documents directory. It stores a private `Library-v1` directory there. Only the app and the signed-in account are meant to access it. This is not a public document browser or a CloudKit database.
- Upgrades from folder sync start off too. No old bookmark is resolved, no pending folder removal is replayed and no folder is altered. Only local books participate. If you previously removed downloads, use **Download All Books** in the previous version before upgrading. Keep any previous copy until both libraries have been checked.
- A local account token binds the library to the original account. Signing out or switching accounts pauses transfers; sign back into the original account to continue. Turning off sync leaves the downloads and iCloud copies in place. An unavailable account, missing capability or offline connection doesn't prevent local reading.
- Books, both covers, original/found details and series, text anchors, bookmarks, highlights, notes, shelves, typography and custom themes travel. Margins, column settings, reading mode, narration and transcripts from read-along, diagnostics and lookup logs stay local.
- Shiori checks on launch, periodically while open and when returning to the library. Device edits stay on disk until sync succeeds. Changes don't replace the position of an open reader. The most recently edited text anchor wins even when reading backwards. Mark IDs, metadata fields, shelf memberships, names, order and preferences merge separately. Two edits to one record use timestamps, then stable bytes to break ties. Keep device clocks correct.
- **Remove Download** waits for a matching uploaded EPUB and removes the local copy. **Download All Books** brings it back. **Remove from All Libraries** removes the book from linked shelves at sync. It isn't permanent erasure: iCloud keeps the original and reading records. The app retains replaced files in local `Sync Recovery`. There is no automatic cleanup.
- Each installation writes a distinct library record. EPUBs and covers are addressed by hash. Shiori stages and verifies new books, protects unsupported records and retries local edits made during a sync. It keeps its cursor, account binding and explicit removals in `iCloudState` in Application Support.

## Building with iCloud

Ordinary simulator, local development and ad hoc builds keep their existing signing settings. They do not request iCloud entitlements. The switch cannot start sync without a provisioned build and iCloud Drive.

The personal Apple Developer team must register or reuse the explicit `ro.seated.shiori` App ID and the persistent `iCloud.ro.seated.shiori` container, enable iCloud Documents and associate the same container with both platforms. Generate development profiles for the registered iPhone and Mac with the correct Apple Development certificate. Install the iPhone profile in Xcode. See [Apple's configuration guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services). No CloudKit schema, key-value store, push service or public document declaration is required.

From `apps/ebook-reader` on a prepared Mac, after the usual Blood dependencies are fetched:

```sh
scripts/build-icloud.sh ios /path/to/installed.mobileprovision
SHIORI_MAC_IDENTITY='<Apple Development certificate SHA-1>' scripts/build-icloud.sh mac /path/to/mac.provisionprofile
```

These commands build into `build/icloud`, validate the supplied profile and check the final signed entitlements. They don't register anything, update profiles, launch the apps, install them or turn on sync. The Mac helper signs the framework and app and embeds the Mac development profile. This is a development build, not a Developer ID distribution build.

Run `python3 scripts/test-icloud-profile.py` and `scripts/test-library-sync.sh` with Swift, Blood and zip. They use synthetic profiles, libraries and a temporary simulated container; macOS exercises file coordination and injected account changes. Real iCloud delivery needs a separate approved two-device test.
