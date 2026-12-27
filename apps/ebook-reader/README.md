# Ebook reader core

Opens EPUB 2 and 3 books and lays them out in pages, for an app on macOS and iOS. It is written in
[Blood](https://github.com/anomalyco/blood) 0.0.24, uses no web view and no Apple framework, and has a C interface for the app.
"Ebook reader" is a working name.

- `core/`: the library. `book` and `chapter` read a book into text, blocks, spans, links, notes, pictures and tables. `layout` breaks it into lines and pages. `settings` and `marks` are what the app saves.
- `cabi/`: the C interface. Read `cabi/include/book_host.h` first.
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

`build-core.sh` leaves `libbook.a`, `book.h` and `book_host.h` in `build/<platform>/`. Its first lines say what building for Apple on Linux needs.

## How it fits together

- **The app measures text.** Layout asks it for character widths, font metrics and places to hyphenate, through three C callbacks. Everything else is decided here, so lines and pages follow only from the book, the settings and those answers.
- **A chapter's text never changes with the settings.** Places are byte offsets into it. Saved places, bookmarks and highlights also keep the words around them, so they can be found again in a corrected edition.
- **Measuring is separate from placing.** New margins, line heights, columns or window sizes only place lines again. Font settings also measure again.
- **Books are not trusted.** Sizes are limited, links can't leave the book, scripts are dropped, and nothing is fetched. A book never changes on disk.

## Not supported yet

- Fixed-layout books open as flowing text.
- Right-to-left and vertical text. The book's direction is reported, but lines run left to right.
- The book's own fonts. Only serif, sans serif and monospaced are told apart.
- Floats, so a drop-cap picture stands above its paragraph.
- SVG drawings and MathML inside a chapter: a picture inside an SVG shows, otherwise its title or text does. SVG files are given to the app to draw.
- Audio, video, scripts and media overlays.
- Ruby follows its word in brackets.
- Thai, Lao and Khmer break only at spaces.

## Still to check on a Mac

1. `scripts/test-c.sh` runs there, and all three Apple libraries build and link with Xcode's own tools.
2. An app using the library runs on a Mac, in the simulator and on an iPhone. It needs macOS 15 or iOS 17.4.
3. CoreText widths, including ligatures, small capitals and emoji, match what CoreText then draws.
4. Apple's hyphenation works through the callback.
5. Timings with CoreText. Those so far use made-up widths.
