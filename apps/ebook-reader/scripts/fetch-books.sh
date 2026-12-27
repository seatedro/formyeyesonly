#!/bin/sh
# Downloads the test books listed in books.tsv to books/, which git ignores. Books already there are kept.
set -eu
cd "$(dirname "$0")/.."
mkdir -p books
tab=$(printf '\t')
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

get() { curl -fsSL --proto '=https' --retry 3 --max-time 300 -o "$2" "$1"; }

# pack FOLDER FILE: an EPUB has its mimetype first and not compressed.
pack() {
    (cd "$1" && rm -f "$work/out.epub" && { [ ! -f mimetype ] || zip -qX0 "$work/out.epub" mimetype; } && zip -qXr9 "$work/out.epub" . -x mimetype)
    mv "$work/out.epub" "$2"
}

grep -v '^#' books.tsv | while IFS="$tab" read -r name kind source version; do
    [ -n "$name" ] || continue
    case "$kind" in
        gutenberg)
            [ -f "books/$name.epub" ] && continue
            case "$version" in epub2) form=epub.images ;; *) form=epub3.images ;; esac
            get "https://www.gutenberg.org/ebooks/$source.$form" "$work/book"
            mv "$work/book" "books/$name.epub" ;;
        standard)
            [ -f "books/$name.epub" ] && continue
            get "https://github.com/standardebooks/$source/archive/$version.tar.gz" "$work/book.tgz"
            rm -rf "$work/src" && mkdir "$work/src"
            tar -xzf "$work/book.tgz" -C "$work/src" --strip-components 1
            pack "$work/src/src" "$PWD/books/$name.epub" ;;
        w3c)
            [ -d "books/$name" ] && continue
            get "https://github.com/$source/archive/$version.tar.gz" "$work/tests.tgz"
            rm -rf "$work/src" && mkdir "$work/src" "books/$name"
            tar -xzf "$work/tests.tgz" -C "$work/src" --strip-components 1
            for folder in "$work"/src/tests/*/; do
                pack "$folder" "$PWD/books/$name/$(basename "$folder").epub"
            done ;;
        *) echo "unknown kind $kind" >&2; exit 2 ;;
    esac
    echo "$name"
done
