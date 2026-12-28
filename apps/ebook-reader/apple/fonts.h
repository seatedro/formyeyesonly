/* How text becomes glyphs. Text is shaped one word at a time, and measuring and drawing use the same words. */
#import "book_apple.h"
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>

/* A word as CoreText shaped it. All lengths are for a font of its face's size. */
typedef struct Word {
    struct Word *next;
    uint64_t hash;
    uint32_t length, glyph_count, run_count;
    bool cached;
    /* Its font doesn't grow evenly, as with emoji, so it has to be shaped at the size it is shown at. */
    bool uneven;
    /* It runs left to right, so a part of it can be drawn by leaving glyphs out. */
    bool divisible;
    const uint8_t *text;
    /* For each byte. A ligature's width is shared out among its characters. */
    const float *advances;
    /* For each byte and the end: whether a glyph starts there. */
    const uint8_t *edges;
    /* For each glyph, in runs of one font. */
    const CGGlyph *glyphs;
    const CGPoint *positions;
    const uint32_t *sources;
    const struct WordRun *runs;
} Word;
typedef struct WordRun { CTFontRef font; uint32_t end; } WordRun;

/* What the settings and the chapter say about fonts, beside what is in a book_Font. */
@interface FontChoice : NSObject
@property(nonatomic) NSString *family, *language;
@property(nonatomic) BOOL ligatures;
@end

/* A font at the size it is shown at. */
@interface SizedFont : NSObject
/* From the lengths in a word to points. */
- (double)scaleOf:(const Word *)word;
- (const Word *)word:(const uint8_t *)text length:(size_t)length;
- (float)spaceWidth;
- (book_Metrics)metrics;
/* The face at the size it is shown at. */
- (CTFontRef)font CF_RETURNS_NOT_RETAINED;
/* The font of a run of `word`, at the size to draw it. */
- (CTFontRef)fontOf:(const Word *)word run:(uint32_t)run CF_RETURNS_NOT_RETAINED;
@end

@interface FontStore : NSObject
- (SizedFont *)font:(book_Font)font choice:(FontChoice *)choice;
/* Marks where a word may be divided, as book_hyphens_fn. */
- (void)hyphenate:(const uint8_t *)word length:(size_t)length language:(NSString *)language marks:(uint8_t *)marks;
- (void)forget;
@end

void word_done(const Word *word);

/* The start of the word that holds the byte `at`, not looking before `low`. */
size_t word_start(const uint8_t *text, size_t low, size_t at);
/* The end of the word that starts at `at`. A space, a line end and a picture are words by themselves. */
size_t word_end(const uint8_t *text, size_t at, size_t limit);
/* Whether the word at `at` is a line end or a picture, which have no glyphs. */
bool is_blank(const uint8_t *text, size_t at);
