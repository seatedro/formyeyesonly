# Shiori for iPhone

An EPUB reader in SwiftUI on the shared engine. 栞 (shiori) is a bookmark. It needs iOS 18. Reading needs no network.

```sh
ios/install.sh          # build, sign and install on the iPhone, from a Mac
```

The iPhone must be unlocked, and on USB or the same Wi-Fi as the Mac. The Mac needs Xcode, Blood 0.0.24 in `~/.blood/bin`, and a development certificate and profile of team VK43APAFJG that cover `ro.seated.shiori` and the phone. The script creates neither. It puts four public-domain books from `scripts/fetch-books.sh` into the app. They go on the shelf the first time it opens.

In a simulator:

```sh
xcodebuild -project ios/Shiori.xcodeproj -scheme Shiori -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## How it fits together

- `Engine.swift` is the only file that calls the engine. The rest sees `Book` and `Chapter`.
- `ReaderModel.swift` lays out and draws pages as pictures on one queue. While a control moves it lays out only the section being read, and skips every request but the newest. The sections beside it follow when their pages are needed.
- `PagerView.swift` turns pages and handles taps, selecting and its menu.
- A book lives in `Application Support/Books/<hash>/`: `book.epub`, `cover.jpg`, `item.json` for the shelf, and `marks.json` in the engine's own format (`core/marks.blood`).
- `Details.swift` asks Open Library about each book once, by ISBN or by title and author. It accepts only the same title by the same author. What it finds is kept in `item.json` and `cover-found.jpg` beside the book's own details, which stay as they were.
- `SeriesView.swift` gathers two or more books of a series, named by the file or by Open Library.
- Books that Apple Books keeps as folders are packed into one file (`Packing.swift`).

## Known limits

- A selection stays on its page, and is made with one press and drag: there are no handles yet.
- Define shows Apple's own dictionary view, which can't be restyled beyond light and dark. It works offline only once a dictionary is downloaded in Settings > General > Dictionary.
- No search, bookmarks, scrolling mode or custom themes yet.
