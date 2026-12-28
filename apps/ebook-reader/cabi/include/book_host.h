/* The library as a C program, or Swift, sees it. book.h beside this file is written by the compiler and
   has every function and struct. This file adds what the compiler can't say: the callbacks' types, the
   codes, and the rules.

   Rules
   - Most functions return BOOK_OK or a negative code. BOOK_TRAP means a bug in the library stopped the
     call: close the handle and open the book again. blood_last_trap_msg() says more.
   - Functions with `out` and `needed` copy as much as fits and set `needed` to the whole length, in bytes
     or items. Call once with a NULL `out` of length 0, make room, and call again.
   - Offsets and lengths count bytes of the chapter's UTF-8 text. JSON is UTF-8 without a closing zero.
   - A handle may be used from any thread, but by one at a time: a second call gets BOOK_BUSY. A callback
     must not use the handle that called it. Different chapters can be laid out at the same time.
   - A chapter handle stays good after its book is closed. Close every handle once.
   - A pointer given to a callback is only good until the callback returns.

   Usual order: book_open, book_info, book_chapter_open, book_layout, then book_page_pieces for each page
   shown. After a settings change call book_layout again; it only measures again if a font setting changed.
   Call book_forget_widths if the font itself changed, such as after a font was installed. */
#ifndef BOOK_HOST_H
#define BOOK_HOST_H

#include "book.h"

enum {
    BOOK_TRAP = 0,
    BOOK_OK = 1,
    BOOK_BAD_HANDLE = -1,
    BOOK_BUSY = -2,
    BOOK_NOT_AN_EPUB = -3,
    BOOK_DAMAGED = -4,
    BOOK_PROTECTED = -5,
    BOOK_TOO_LARGE = -6,
    BOOK_MISSING = -7,
    BOOK_MALFORMED = -8,
    BOOK_NEWER = -9, /* saved by a newer version of the app: don't overwrite it */
    BOOK_NOT_LAID_OUT = -10,
    BOOK_OUT_OF_RANGE = -11
};

/* book_Font.family */
enum { BOOK_FAMILY_READER = 0, BOOK_FAMILY_SERIF = 1, BOOK_FAMILY_SANS = 2, BOOK_FAMILY_MONO = 3 };
/* book_Font.flags */
enum { BOOK_ITALIC = 1, BOOK_SMALL_CAPITALS = 2, BOOK_ALL_CAPITALS = 4 };
/* book_Piece.flags */
enum { BOOK_UNDERLINE = 1, BOOK_STRIKE = 2, BOOK_HYPHEN = 4, BOOK_PICTURE = 8, BOOK_RULE = 16 };

/* The compiler only writes structs that functions take directly, and this one is only used in a callback. */
typedef struct book_Metrics { float ascent, descent; } book_Metrics;

/* Write one width for each byte of `text`: a character's width at its first byte, 0 at the others. Where
   several characters make one shape, the first takes the whole width. `width_count` equals `text_length`. */
typedef void (*book_advances_fn)(void *context, const uint8_t *text, size_t text_length, const book_Font *font, float *widths, size_t width_count);
/* Write how far the font reaches above and below the baseline, both positive. */
typedef void (*book_metrics_fn)(void *context, const book_Font *font, book_Metrics *metrics);
/* Set marks[i] to 1 if the word may be divided before byte i. The marks start as 0. May be NULL. */
typedef void (*book_hyphens_fn)(void *context, const uint8_t *word, size_t word_length, const uint8_t *language, size_t language_length, uint8_t *marks, size_t mark_count);

typedef struct {
    book_advances_fn advances;
    book_metrics_fn metrics;
    book_hyphens_fn hyphens;
    void *context;
} book_Measurer;

/* book_layout with checked callback types. `settings` is JSON; sizes are in points. */
static inline int32_t book_layout_with(uint64_t chapter, const uint8_t *settings, size_t settings_length, float width, float height, const book_Measurer *m, book_cabi_LayoutInfo *info) {
    return book_layout(chapter, settings, settings_length, width, height, (blood_cfn_t)m->advances, (blood_cfn_t)m->metrics, (blood_cfn_t)m->hyphens, m->context, info);
}

#endif
