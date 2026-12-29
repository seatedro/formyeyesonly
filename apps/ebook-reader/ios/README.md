# Shiori for iPhone

An EPUB reader in SwiftUI on the shared engine. 栞 (shiori) is a bookmark. It needs iOS 18. Reading needs no network.

Use the cloud button on the shelf to [sync a library with a Mac](../LIBRARY-SYNC.md). Sync is off by default.

```sh
ios/install.sh          # build, sign and install on the iPhone, from a Mac
```

The iPhone must be unlocked, and on USB or the same Wi-Fi as the Mac. The Mac needs Xcode, Blood 0.0.24 in `~/.blood/bin`, and a development certificate and profile of team VK43APAFJG that cover `com.seatedro.shiori` and the phone. The script creates neither. It puts four public-domain books from `scripts/fetch-books.sh` into the app. They go on the shelf the first time it opens.

In a simulator:

```sh
xcodebuild -project ios/Shiori.xcodeproj -scheme Shiori -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## Read along

Tap the page, then the headphones and **Add audiobook**. Choose a DRM-free M4B, M4A or one or more MP3s in Files. Select all the tracks together; they play in filename order (2 before 10). Shiori copies them into `Narration/` inside the book’s local folder, excluded from backup. It needs room for the files and, for long recordings, one temporary audio clip. The original files stay where they are. Removing the book also removes its local audio.

Play works offline on iOS 18. To follow the text, Shiori needs a supported iPhone with iOS 26 or later and Apple’s speech model for the book’s language already installed. It doesn’t request a download. The player shows preparation progress or explains why only audio is available. Keep the book open while it prepares. It starts at the current audio part and saves each completed part so it can resume later. Parts follow file and embedded chapter boundaries, splitting stretches longer than 30 minutes. Matching runs locally from these saved transcripts.

With the player showing, tap a word to play there, or long-press and choose **Play from Here** when the player is hidden. Turning a page by hand lets the voice continue without moving the page. Use **Back to the voice** to rejoin. Pause and read ahead, then press play to start on the new page if it has timings. Without a match for that page, playback resumes from its saved audio time. Open the player for speed, tracks, sentence-only highlighting, or **Return to reading**. Above 1.7× or at uncertain words only the sentence is marked.

Run `ios/scripts/test-recording.sh` on a Mac with Xcode 26 or later to check saved position, chapter priority and combining partial transcripts without audio files or a speech model.

## How it fits together

- `Engine.swift` is the only file that calls the engine. The rest sees `Book` and `Chapter`.
- `ReaderModel.swift` lays out and draws pages as pictures on one queue. While a control moves it lays out only the section being read, and skips every request but the newest. The sections beside it follow when their pages are needed.
- `PagerView.swift` turns pages and handles taps, selecting and its menu.
- A book lives in `Application Support/Books/<hash>/`: `book.epub`, `cover.jpg`, `item.json` for the shelf, and `marks.json` in the engine's own format (`core/marks.blood`).
- `Details.swift` asks Open Library about each book once, by ISBN or by title and author. It accepts only the same title by the same author. What it finds is kept in `item.json` and `cover-found.jpg` beside the book's own details, which stay as they were.
- `Lookups.swift` keeps why each book was or wasn't matched, as `lookup.json` beside the book. The latest 60 are also in `Application Support/Diagnostics/lookups.json`.
- `Bookshelves.swift` keeps the reader's shelves in `Application Support/shelves.json`. They hold only the hashes of books, so records of books know nothing of shelves.
- `SeriesView.swift` gathers two or more books of a series, named by the file or by Open Library.
- Books that Apple Books keeps as folders are packed into one file (`Packing.swift`).

## When a book isn't matched

Its Details say why, and offer to look again. "How It Was Looked Up" shows each question and its answer, and can share the report. The report has no titles, authors, ISBNs, hashes or text. Each book in it has a random code, which is also shown in the app.

From a Mac that is paired with the iPhone, with a development-signed build:

```sh
ios/scripts/lookups.sh DEVICE   # copies only that one file
ios/scripts/test-lookups.sh     # checks the matching against made-up answers
```

## Known limits

- A selection stays on its page, and is made with one press and drag: there are no handles yet.
- Define shows Apple's own dictionary view, which can't be restyled beyond light and dark. It works offline only once a dictionary is downloaded in Settings > General > Dictionary.
- No search, bookmarks, scrolling mode or custom themes yet.
