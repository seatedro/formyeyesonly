/* What the Mac and iPhone apps share: a library kept in one folder, and a book being read.

   The apps draw their own controls. Everything about books, pages, marks and saved files is here.

   Text goes in as UTF-8 with its length, and comes out as in book_host.h: ask with a NULL `out` of length 0
   for the size, make room, and call again. JSON lists are arrays of objects with the fields named beside
   each function. Functions return BOOK_OK or a code of book_host.h unless they say otherwise.

   A BookLibrary may be used from any thread. A BookReader is for one thread, usually the main one. It counts
   pages and searches in the background and calls `changed` from there when there is something new. */
#ifndef BOOK_READER_H
#define BOOK_READER_H

#include "book_apple.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct BookLibrary BookLibrary;
typedef struct BookReader BookReader;

enum { BOOK_CANNOT_READ = -20, BOOK_CANNOT_WRITE = -21 };
enum { BOOK_ID_LENGTH = 32 };

/* The library in `folder`, which is made if needed. The books in it are copies. */
int32_t book_library_open(const uint8_t *folder, size_t length, BookLibrary **library);
void book_library_close(BookLibrary *library);
/* The books, the one read last first: id, title, author, progress (0 to 1), added, opened (ms since 1970, or 0). */
int32_t book_library_list(BookLibrary *library, uint8_t *out, size_t length, uint64_t *needed);
/* Copies an EPUB into the library and never changes the original. A book already there is kept as it is. */
int32_t book_library_add(BookLibrary *library, const uint8_t *path, size_t length, uint8_t id[BOOK_ID_LENGTH]);
/* Deletes the library's copy and what was marked in it. */
int32_t book_library_remove(BookLibrary *library, const uint8_t *id, size_t length);
/* Draws a book's cover as large as fits at the bottom of the box, or its title and author if it has none.
   The context is as for book_text_draw. */
void book_library_draw_cover(BookLibrary *library, const uint8_t *id, size_t length, float width, float height, CGContextRef context);

/* The reading settings of book_host.h. Without saved ones these are the defaults. */
int32_t book_library_settings(BookLibrary *library, uint8_t *out, size_t length, uint64_t *needed);
int32_t book_library_save_settings(BookLibrary *library, const uint8_t *settings, size_t length);
/* An app's own JSON object, such as its shortcuts. `{}` if none is saved. */
int32_t book_library_preferences(BookLibrary *library, const uint8_t *name, size_t name_length, uint8_t *out, size_t length, uint64_t *needed);
int32_t book_library_save_preferences(BookLibrary *library, const uint8_t *name, size_t name_length, const uint8_t *json, size_t length);

/* The names of the installed font families, as a JSON array of strings. */
int32_t book_font_families(uint8_t *out, size_t length, uint64_t *needed);

/* Opens a book of the library where it was left. Nothing can be shown before book_reader_layout. */
int32_t book_reader_open(BookLibrary *library, BookFonts *fonts, const uint8_t *id, size_t length, void (*changed)(void *context), void *context, BookReader **reader);
/* Saves the place now, such as before the app is suspended. It is also saved a second after each move, if
   the main queue runs. */
void book_reader_save(BookReader *reader);
/* Saves the place. `changed` is not called afterwards. */
void book_reader_close(BookReader *reader);
/* Lays out what is shown now, and the rest of the book once no call has come for a moment. The place stays. */
int32_t book_reader_layout(BookReader *reader, const uint8_t *settings, size_t length, float width, float height);

typedef struct {
    uint64_t section, page, pages; /* in the section */
    uint64_t book_page, book_pages; /* from 1; 0 until the book is counted */
    double progress; /* 0 to 1 */
    uint32_t start, end; /* the text shown of `section` */
    uint32_t selection_section, selection_start, selection_end; /* nothing is selected if start == end */
    int32_t entry; /* the line of the table of contents this is under, or -1 */
    uint32_t bookmarked, can_go_back, searching, results;
    uint32_t marks_version; /* grows when bookmarks or highlights change */
} BookState;
void book_reader_state(BookReader *reader, BookState *state);

/* The table of contents: title, depth, section (-1 for a line that leads nowhere). */
int32_t book_reader_contents(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed);

/* Moving. All return 1 if the place changed, else 0. */
int32_t book_reader_turn(BookReader *reader, int32_t pages); /* in scroll mode, by almost a screen */
int32_t book_reader_scroll(BookReader *reader, float down); /* only in scroll mode */
int32_t book_reader_go(BookReader *reader, uint64_t section, uint32_t offset); /* can be undone with back */
int32_t book_reader_go_entry(BookReader *reader, uint64_t entry);
int32_t book_reader_go_progress(BookReader *reader, double progress);
int32_t book_reader_back(BookReader *reader);

/* Draws what is shown, or in page mode the page `ahead` of it: 1 for the next, -1 for the one before.
   BOOK_OUT_OF_RANGE past either end of the book. */
int32_t book_reader_draw(BookReader *reader, int32_t ahead, CGContextRef context);

/* What is at a point of the screen. */
enum { BOOK_HIT_NOTHING = 0, BOOK_HIT_LINK = 1, BOOK_HIT_NOTE = 2, BOOK_HIT_WEB = 3, BOOK_HIT_PICTURE = 4, BOOK_HIT_HIGHLIGHT = 5 };
int32_t book_reader_hit(BookReader *reader, float x, float y, book_Box *box);
/* For the last hit: a note's text, a web address, a picture's description or a highlight's id. */
int32_t book_reader_hit_text(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed);
/* Goes where the link or note of the last hit leads. Returns 1 if it did. */
int32_t book_reader_follow(BookReader *reader);

/* Text on the screen. */
int32_t book_reader_offset_at(BookReader *reader, float x, float y, uint64_t *section, uint32_t *offset);
int32_t book_reader_boxes(BookReader *reader, uint64_t section, uint32_t start, uint32_t end, book_Box *out, size_t length, uint64_t *needed);
/* The lines of the section at the top, where they are on the screen. */
int32_t book_reader_lines(BookReader *reader, book_Line *out, size_t length, uint64_t *needed);
/* A picture in the text is U+FFFC, so that lengths match the offsets. */
int32_t book_reader_text(BookReader *reader, uint64_t section, uint32_t start, uint32_t end, uint8_t *out, size_t length, uint64_t *needed);

/* Selecting. A selection stays in the section it began in. */
enum { BOOK_BY_CHARACTER = 0, BOOK_BY_WORD = 1, BOOK_BY_PARAGRAPH = 2 };
void book_reader_select_at(BookReader *reader, float x, float y, int32_t unit);
void book_reader_select_to(BookReader *reader, float x, float y);
void book_reader_select(BookReader *reader, uint64_t section, uint32_t start, uint32_t end);
/* The word around an offset, or an empty range. */
void book_reader_word(BookReader *reader, uint64_t section, uint32_t offset, uint32_t *start, uint32_t *end);

/* Marks, saved as they are made. Bookmarks and highlights in the order of the book: id, kind ("bookmark" or
   "highlight"), section, start, end, text, note, color, title, progress. */
int32_t book_reader_marks(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed);
int32_t book_reader_toggle_bookmark(BookReader *reader);
/* Highlights the selection, or gives a highlight of just that text the new colour. */
int32_t book_reader_highlight(BookReader *reader, uint32_t color, uint8_t id[BOOK_ID_LENGTH]);
/* Like highlight, but also returns existing variable-length IDs (including iPhone UUIDs).
   This mutates the selection: supply space for the ID on the first call. */
int32_t book_reader_highlight_id(BookReader *reader, uint32_t color, uint8_t *out, size_t length, uint64_t *needed);
int32_t book_reader_set_color(BookReader *reader, const uint8_t *id, size_t length, uint32_t color);
int32_t book_reader_set_note(BookReader *reader, const uint8_t *id, size_t length, const uint8_t *note, size_t note_length);
int32_t book_reader_remove_mark(BookReader *reader, const uint8_t *id, size_t length);

/* Looks for words in the whole book, ignoring case and accents. An empty query stops and clears. */
void book_reader_search(BookReader *reader, const uint8_t *query, size_t length);
/* What was found so far, at most 1,000: section, start, end, before, match, after, title. */
int32_t book_reader_results(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed);

#ifdef __cplusplus
}
#endif

#endif
