# One library on iPhone and Mac

Turn on **Sync with iCloud** in Shiori on each device using the same Apple Account. On iPhone tap the cloud beside **+**. On Mac click **iCloud Sync** at the bottom of the sidebar. The switch starts off. There is no folder to choose.

The first sync merges the books already on each device, including pre-shelf iPhone libraries and copies previously transferred to Mac. Leave Shiori open at the library for the initial transfer. Identical EPUBs and mark IDs merge without reimporting; editions with different bytes stay separate. Original files aren't edited. iCloud delivery is asynchronous: “Last checked” is a local check, not confirmation from another device.

## Privacy and migration

- **Changing the app ID is not an in-place iPhone update.** Keep the previous app installed and back it up. Its private files are not accessible to the new app. Check the existing Mac copy against the phone, including recent positions, highlights and any phone-only books, before relying on it. The new phone library starts separately; a later, explicitly enabled library sync can bring over the Mac copy, not changes that exist only in the previous phone app. Keep that app and backup until those changes are transferred and verified. Do not enable sync just to test the connection.
- On Mac, quit the previous app first. If `~/Library/Application Support/com.seatedro.shiori` doesn't exist, Shiori stages a local copy of the previous library, shelves, settings, recovery files and diagnostics, then publishes the directory in one move. Allow space for another copy. A copy error leaves the original intact; fix permissions or free space and retry. The app never merges into an existing destination or carries over sync consent, account state or queued removals.
- The app uses iCloud Documents in `iCloud.com.seatedro.shiori`, outside the public Documents directory. It stores a private `Library-v1` directory there. Only the app and the signed-in account are meant to access it. This is not a public document browser or a CloudKit database.
- Upgrades from folder sync start off too. No old bookmark is resolved, no pending folder removal is replayed and no folder is altered. Only local books participate. If you previously removed downloads, use **Download All Books** in the previous version before upgrading. Keep any previous copy until both libraries have been checked.
- A local account token binds the library to the original account. Signing out or switching accounts pauses transfers; sign back into the original account to continue. Turning off sync leaves the downloads and iCloud copies in place. An unavailable account, missing capability or offline connection doesn't prevent local reading.
- Books, both covers, original/found details and series, text anchors, bookmarks, highlights, notes, shelves, typography and custom themes travel. Margins, column settings, reading mode, narration and transcripts from read-along, diagnostics and lookup logs stay local.
- Shiori checks on launch, periodically while open and when returning to the library. Device edits stay on disk until sync succeeds. Changes don't replace the position of an open reader. The most recently edited text anchor wins even when reading backwards. Mark IDs, metadata fields, shelf memberships, names, order and preferences merge separately. Two edits to one record use timestamps, then stable bytes to break ties. Keep device clocks correct.
- **Remove Download** waits for a matching uploaded EPUB and removes the local copy. **Download All Books** brings it back. **Remove from All Libraries** removes the book from linked shelves at sync. It isn't permanent erasure: iCloud keeps the original and reading records. The app retains replaced files in local `Sync Recovery`. There is no automatic cleanup.
- Each installation writes a distinct library record. EPUBs and covers are addressed by hash. Shiori stages and verifies new books, protects unsupported records and retries local edits made during a sync. It keeps its cursor, account binding and explicit removals in `iCloudState` in Application Support.

## Building with iCloud

Ordinary simulator, local development and ad hoc builds keep their existing signing settings. They do not request iCloud entitlements. The switch cannot start sync without a provisioned build and iCloud Drive.

The personal Apple Developer team must register or reuse the explicit `com.seatedro.shiori` App ID and the persistent `iCloud.com.seatedro.shiori` container, enable iCloud Documents and associate the same container with both platforms. Generate development profiles for the registered iPhone and Mac with the correct Apple Development certificate. Install the iPhone profile in Xcode. See [Apple's configuration guide](https://developer.apple.com/documentation/xcode/configuring-icloud-services). No CloudKit schema, key-value store, push service or public document declaration is required.

From `apps/ebook-reader` on a prepared Mac, after the usual Blood dependencies are fetched:

```sh
scripts/build-icloud.sh ios /path/to/installed.mobileprovision
SHIORI_MAC_IDENTITY='<Apple Development certificate SHA-1>' scripts/build-icloud.sh mac /path/to/mac.provisionprofile
```

These commands build into `build/icloud`, validate the supplied profile and check the final signed entitlements. They don't register anything, update profiles, launch the apps, install them or turn on sync. The Mac helper signs the framework and app and embeds the Mac development profile. This is a development build, not a Developer ID distribution build.

Both profiles must authorize `CloudDocuments` and the named container in the iCloud and ubiquity container arrays. A legacy team-prefixed ubiquity wildcard and key-value store grant alone cannot authorize this build. Associate the container and regenerate the profiles rather than changing the app entitlements to match a wildcard. See [Apple's provisioning profile allowlist](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).

Run `python3 scripts/test-icloud-profile.py` and `scripts/test-library-sync.sh` with Swift, Blood and zip. They use synthetic profiles, libraries and a temporary simulated container; macOS exercises file coordination and injected account changes. Real iCloud delivery needs a separate approved two-device test.

## Verify delivery without sending books

1. Use signed builds with verified entitlements on two devices signed into the same Apple Account with iCloud Drive enabled. Leave **Sync with iCloud** off on both. Relaunch each app for fresh codes.
2. In **Library Sync**, choose **Test iCloud with Random Code** on iPhone, then Mac. Each request writes only its own random six digits to `DeliveryTest-v1/phone.txt` or `DeliveryTest-v1/mac.txt` in the private container. The last test codes remain until overwritten. No device identifier, library files or sync settings are sent.
3. Repeat the test in the same sessions until each device shows the other device's current code. Only matching **both** directions proves delivery. Waiting, a previous code or a local write is not success. Allow time for iCloud and retry with network access. If unavailable, check account, Drive, profiles and signed entitlements. If the account changed, restart on the intended account. Stop on damaged or conflicting files; don't switch on library sync as a workaround.
