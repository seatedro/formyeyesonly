/* Draws a book on Apple systems. CoreText measures its text for the core and draws it, so both agree.

   It uses CoreText, CoreGraphics and ImageIO and no UI toolkit. A page can be drawn into any CGContext: a
   view's, a bitmap's or a PDF's. Swift and Blood call it as C.

   Usual order: book_fonts_create once for the app, book_file_open, book_text_open for each chapter,
   book_text_layout, then book_text_draw for each page shown.

   Everything here may be called from any thread. Calls on one BookText wait for each other, and different
   ones run at the same time. Functions of book_host.h may be called with the handles below, but return
   BOOK_BUSY while another thread uses the same handle. */
#ifndef BOOK_APPLE_H
#define BOOK_APPLE_H

#include "book_host.h"
#include <CoreGraphics/CoreGraphics.h>

#ifdef __cplusplus
extern "C" {
#endif

/* The fonts in use and the widths of the words seen so far. Books and chapters share it. */
typedef struct BookFonts BookFonts;
/* An open book, with its pictures. */
typedef struct BookFile BookFile;
/* One chapter of a book. */
typedef struct BookText BookText;

BookFonts *book_fonts_create(void);
/* Forgets every font and width, such as after a font was installed. */
void book_fonts_forget(BookFonts *fonts);
void book_fonts_release(BookFonts *fonts);

/* Copies the bytes of an EPUB and opens it. Returns BOOK_OK or a code of book_host.h. */
int32_t book_file_open(const uint8_t *bytes, size_t length, BookFile **file);
/* For book_info, book_progress and book_resource. */
uint64_t book_file_handle(const BookFile *file);
/* Its chapters may stay open. */
void book_file_close(BookFile *file);

int32_t book_text_open(BookFile *file, BookFonts *fonts, uint64_t section, BookText **text);
/* For the book_chapter_, book_page_, book_anchor_, book_offset_at and book_range_boxes functions. */
uint64_t book_text_handle(const BookText *text);
void book_text_close(BookText *text);

/* Like book_layout, measured with CoreText. */
int32_t book_text_layout(BookText *text, const uint8_t *settings, size_t settings_length, float width, float height, book_cabi_LayoutInfo *info);

/* A stretch of text to mark. `color` is an index into the theme's highlights, or BOOK_MARK_SELECTION. */
enum { BOOK_MARK_SELECTION = -1 };
typedef struct { uint32_t start, end; int32_t color; } BookMark;

/* Draws a page of the last layout, with its background. The context's origin must be the page's top left
   corner, with y growing downwards and one unit to a point. Only what is inside the clip is drawn. */
int32_t book_text_draw(BookText *text, uint64_t page, const BookMark *marks, size_t mark_count, CGContextRef context);

#ifdef __cplusplus
}
#endif

#endif
