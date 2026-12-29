# Ebook reader core

Opens EPUB 2 and 3 books and lays them out in pages, for an app on macOS and iOS. It is written in
[Blood](https://github.com/anomalyco/blood) 0.0.24, uses no web view and no Apple framework, and has a C interface for the app.
A layer in Objective-C measures its text with CoreText and draws its pages.
"Ebook reader" is a working name.

- `core/`: the library. `book` and `chapter` read a book into text, blocks, spans, links, notes, pictures and tables. `layout` breaks it into lines and pages. `settings` and `marks` are what the app saves.
- `sync/`: ties an audiobook to the text, so that a page can follow the voice. See [Reading along](#reading-along).
- `cabi/`: the C interface. Read `cabi/include/book_host.h` first, and `cabi/include/book_sync.h` for audiobooks.
- `apple/`: measuring and drawing on Apple systems, without a UI toolkit. An app reads `apple/include/book_apple.h` first.
- `tool/`: `booktool`, which prints what the library makes of a book.

## Build and test

```sh
blood test core sync                  # add --seeds 1500 for more random books
scripts/fetch-books.sh                # test books, into books/ (not in git)
scripts/test-c.sh books/alice.epub    # the C interface, from C
blood build booktool.main --release -o build/booktool
build/booktool check books/*.epub books/w3c/*.epub
scripts/build-core.sh macosx          # or iphoneos, iphonesimulator, linux
```

On a Mac with Xcode:

```sh
scripts/build-apple.sh macosx         # or iphoneos, iphonesimulator
scripts/test-apple.sh macosx books/pride-and-prejudice.epub
xcrun simctl boot "iPhone 17 Pro"     # a simulator needs no window
scripts/test-apple.sh SIMULATOR-ID books/pride-and-prejudice.epub
build/macosx/appletool draw books/alice.epub 3 0 393 852 3 '{"version":1,"theme":"Sepia"}' page.png
build/macosx/appletool bench books/war-and-peace.epub
```

`build-apple.sh` leaves `libbookapple.a`, which holds the core too, and its headers. An app links it with Foundation, CoreText, CoreGraphics and ImageIO.

`build-core.sh` leaves `libbook.a`, `book.h` and `book_host.h` in `build/<platform>/`. Its first lines say what building for Apple on Linux needs.

## How it fits together

- **The app measures text.** Layout asks it for character widths, font metrics and places to hyphenate, through three C callbacks. Everything else is decided here, so lines and pages follow only from the book, the settings and those answers.
- **Measuring and drawing share the same shaped words.** The Apple layer shapes text a word at a time and keeps the result, so what is drawn is as wide as what was measured. Most fonts grow evenly, so a new font size needs no shaping. Emoji and fonts that adapt to their size are shaped again for each size.
- **A chapter's text never changes with the settings.** Places are byte offsets into it. Saved places, bookmarks and highlights also keep the words around them, so they can be found again in a corrected edition.
- **Measuring is separate from placing.** New margins, line heights, columns or window sizes only place lines again. Font settings also measure again.
- **Books are not trusted.** Sizes are limited, links can't leave the book, scripts are dropped, and nothing is fetched. A book never changes on disk.

## Reading along

`sync/` says which word of the book is read out at any moment of a recording, and where a word is read out. The app plays the audio, and marks and turns the pages. There are two ways to get the times:

- **From the book.** EPUB 3 books can bring their own narration (Media Overlays). Nothing has to be recognised.
- **From an audiobook.** The app runs speech recognition on the audio and passes on the words it heard with their times. The library compares them with the book's text. Any recogniser will do. `cabi/include/book_sync.h` has the JSON it hands over.

```sh
build/booktool align BOOK.epub heard.json BOOK.sync    # and prints what it could not place
build/booktool narration BOOK.epub BOOK.sync
build/booktool timed BOOK.epub BOOK.sync               # every word with its time
```

- **Each audio file is placed by itself**, so files can be missing, in any order, or one long M4B. Runs of five words that occur once in the book show where a file belongs. The words between them are compared one by one.
- **Nothing is guessed at length.** Every match is judged by its neighbours and dropped if too few agree. Credits, skipped passages and another translation stay unmatched. A few words missed between two sure ones get a time from those, with a confidence below 50.
- **It says when the recording is a different one.** The summary has a verdict: "good", "loose" for another translation, or "none" for another book.
- **Times belong to byte offsets in a chapter's text**, like highlights, so no setting or window size changes them. The file also keeps a check of each chapter's text, to notice a changed edition.
- **The result is a file of its own**, about five bytes a word. `sync/file.blood` describes it. The EPUB and the audio are never changed.

`apple/listen/Listener.swift` is the recogniser for Apple systems, on SpeechAnalyzer (macOS 26, iOS 26). It downloads no speech model and says so if one is missing. A command-line tool around it measures how well it does. It opens no window:

```sh
scripts/build-listen.sh check                     # does the code fit the SDK?
scripts/build-listen.sh                           # leaves build/macosx/listen
build/macosx/listen --status en-US                # is the speech model there?
tests/listening/bench.py FIXTURES OUT --listen build/macosx/listen
```

Apple's recogniser leaves no gaps, so a pause counts as part of the word after it and long words seem to start early. `Listener` marks its result with `pauses_in_words`, and `sync` then works such starts out from the ends. Only set it for a recogniser that does this.

`bench.py` says what FIXTURES holds. The recordings are not in git.

Limits: numbers and titles are only spelled out in English, so "21" and "einundzwanzig" don't match by themselves. Japanese and Chinese are compared character by character and have not been tried on a real recording. Thai, Lao and Khmer don't work yet. Copy-protected audiobooks can't be used.

## Not supported yet

- Fixed-layout books open as flowing text.
- Right-to-left and vertical text. The book's direction is reported, but lines run left to right. A single Hebrew or Arabic word is drawn correctly.
- Kerning between a word and the space beside it.
- The book's own fonts. Only serif, sans serif and monospaced are told apart.
- Floats, so a drop-cap picture stands above its paragraph.
- SVG drawings and MathML inside a chapter: a picture inside an SVG shows, otherwise its title or text does. For SVG files the Apple layer draws a frame with their description.
- Audio, video and scripts inside a page.
- Ruby follows its word in brackets.
- Thai, Lao and Khmer break only at spaces.

## Still to check

1. An app on a real iPhone. The library links for one, but has only run on a Mac and in the simulator.
2. Timings on an iPhone.
3. `apple/listen` on an iPhone. It has run on a Mac, and only been compiled for iOS.
