# Shiori for Mac

The Quark app lives in the **repository-root** Blood workspace. `app.blood` handles input and queues work, `view.blood` and `reader.blood` build screens, and `settings.blood` edits the shared `book.Settings`. The app loads its bundled `ShioriKit.dylib` for files, metadata, AppKit and Metal. `Kit/Volume.m` adapts a book folder to `apple/reader.m`, not the older `library.json` catalog. Pages come from the Blood EPUB engine and CoreText, not a web view.

## Build without launching

Apple silicon, macOS 15+, Xcode and Blood 0.0.24. From the repository root:

```sh
export PATH="/usr/bin:$PATH:$HOME/.blood/bin"
blood pkg fetch
(cd apps/ebook-reader && blood pkg fetch)
blood check shiori
apps/ebook-reader/mac/tests/run.sh
apps/ebook-reader/scripts/build-mac.sh
```

The last command builds `apps/ebook-reader/build/Shiori.app` with a local ad hoc signature. It does not open the app or install anything. `apps/ebook-reader/scripts/pictures-mac.sh` separately runs Quark's headless renderer over the repo's synthetic sample and any books from `scripts/fetch-books.sh`, with a throwaway library and networking disabled. It writes the library and reader views under `apps/ebook-reader/build/pictures/`, and again with the dark library in `dark/`. It needs Metal. Never point the test root at a personal library.

On Linux, use Blood 0.0.24, Swift 6.1+ and `zip`. Run through `mac/tests/run.sh` above, plus `blood test book` and `blood build shiori.main --emit ir -o /tmp/shiori-ir`. The harness uses neither fonts nor a GPU; only Apple builds exercise the native bridge and page textures.

## Use

Add DRM-free `.epub` files with **⌘O**, Finder or drop. The original isn't edited. Click the front book to resume or a series stack to choose a volume. The **…** beside a book opens details, including original versus found metadata, retry and shelf membership. Add shelves with **+** beside Shelves. Selecting one shows rename, reorder and delete controls. Deleting a shelf never deletes its books.

In a book, **← / →**, **Space / ⇧Space** or the wheel move through the text. **⌘T** opens contents, **⌘F** searches, **⌘[** returns from a jump, **⌘B** toggles a bookmark, **⌘,** opens Appearance, **⌘+ / ⌘−** resize type and **⌘L** returns to the library. Escape closes a panel first. Drag through text or double-click a word for Copy, **Define** (⌘D), a note (⌘N) or a highlight color. Without a selection, ⌘N lists marks. Click a highlight to edit its note.

## Files and privacy

`~/Library/Application Support/com.seatedro.shiori/` contains `Books/<64-character hash>/{book.epub,item.json,marks.json,cover.jpg,cover-found.jpg,lookup.json}`, `shelves.json`, `settings.json` and a bounded `Diagnostics/lookups.json`. Optional files appear as needed. Book record dates use Swift's reference date; mark and shelf timestamps are Unix milliseconds. The app retains deleted marks and shelves, and refuses to replace newer or unreadable data. [Library sync](../LIBRARY-SYNC.md) is optional and starts off.

As on iPhone, automatic Open Library matching uses the ISBN or title and author, with a language hint. A match requires title and author agreement. Work and cover requests use Open Library identifiers. The EPUB, highlights, notes, progress and shelf membership are not sent. Found details stay separate from the originals. Diagnostics record outcomes, timing and match scores, not titles, names, hashes or paths. Web links require confirmation.
