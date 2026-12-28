# Ebook reader core

Opens EPUB 2 and 3 books and lays them out in pages, for an app on macOS and iOS. It is written in
[Blood](https://github.com/anomalyco/blood) 0.0.24, uses no web view and no Apple framework, and has a C interface for the app.
A layer in Objective-C measures its text with CoreText and draws its pages.
"Ebook reader" is a working name.

- `core/`: the library. `book` and `chapter` read a book into text, blocks, spans, links, notes, pictures and tables. `layout` breaks it into lines and pages. `settings` and `marks` are what the app saves.
- `cabi/`: the C interface. Read `cabi/include/book_host.h` first.
- `apple/`: measuring and drawing on Apple systems, without a UI toolkit. An app reads `apple/include/book_apple.h` first.
- `tool/`: `booktool`, which prints what the library makes of a book.

## Build and test

```sh
blood test core                       # add --seeds 1500 for more random books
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

## Not supported yet

- Fixed-layout books open as flowing text.
- Right-to-left and vertical text. The book's direction is reported, but lines run left to right. A single Hebrew or Arabic word is drawn correctly.
- Kerning between a word and the space beside it.
- The book's own fonts. Only serif, sans serif and monospaced are told apart.
- Floats, so a drop-cap picture stands above its paragraph.
- SVG drawings and MathML inside a chapter: a picture inside an SVG shows, otherwise its title or text does. For SVG files the Apple layer draws a frame with their description.
- Audio, video, scripts and media overlays.
- Ruby follows its word in brackets.
- Thai, Lao and Khmer break only at spaces.

## Still to check

1. An app on a real iPhone. The library links for one, but has only run on a Mac and in the simulator.
2. Timings on an iPhone.
