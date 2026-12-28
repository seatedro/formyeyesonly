#!/bin/sh
# Builds the C library for this machine and runs tests/c_test.c on a book: test-c.sh BOOK.epub
set -eu
cd "$(dirname "$0")/.."
case "$(uname)" in Darwin) platform=macosx libs= ;; *) platform=linux libs="-lm -lpthread" ;; esac
scripts/build-core.sh "$platform"
${CC:-clang} -std=c11 -Wall -Wextra -Werror -g -I"build/$platform" tests/c_test.c "build/$platform/libbook.a" $libs -o build/c_test
build/c_test "$1"
