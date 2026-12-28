#import "fonts.h"
#import <ImageIO/ImageIO.h>
#import <pthread.h>

/* Decoded pictures kept for each book, in bytes. */
static const NSUInteger PICTURE_MEMORY = 64 << 20;

// Books

@interface File : NSObject {
@public
    uint64_t _book;
    /* The core lets one thread at a time use a book. */
    pthread_mutex_t _lock;
    NSCache<NSString *, id> *_pictures;
}
@end

@implementation File

- (instancetype)init {
    self = [super init];
    pthread_mutex_init(&_lock, NULL);
    _pictures = [NSCache new];
    _pictures.totalCostLimit = PICTURE_MEMORY;
    return self;
}

- (void)dealloc {
    if (_book) book_close(_book);
    pthread_mutex_destroy(&_lock);
}

- (NSData *)resource:(NSString *)path {
    NSData *name = [path dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableData *data = nil;
    uint64_t needed = 0;
    pthread_mutex_lock(&_lock);
    if (book_resource(_book, name.bytes, name.length, NULL, 0, &needed) == BOOK_OK && needed > 0) {
        data = [NSMutableData dataWithLength:needed];
        if (book_resource(_book, name.bytes, name.length, data.mutableBytes, data.length, &needed) != BOOK_OK) data = nil;
    }
    pthread_mutex_unlock(&_lock);
    return data;
}

/* A picture decoded no larger than it is shown, or nil if ImageIO can't read it. */
- (CGImageRef)picture:(NSString *)path pixels:(size_t)pixels CF_RETURNS_NOT_RETAINED {
    NSString *key = [NSString stringWithFormat:@"%zu %@", pixels, path];
    id known = [_pictures objectForKey:key];
    if (!known) {
        NSData *data = [self resource:path];
        CGImageSourceRef source = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL) : NULL;
        NSDictionary *options = @{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(pixels), (id)kCGImageSourceShouldCacheImmediately: @YES };
        CGImageRef image = source ? CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options) : NULL;
        if (source) CFRelease(source);
        known = image ? CFBridgingRelease(image) : NSNull.null;
        [_pictures setObject:known forKey:key cost:image ? CGImageGetBytesPerRow(image) * CGImageGetHeight(image) : 0];
    }
    return known == NSNull.null ? NULL : (CGImageRef)CFAutorelease(CFRetain((__bridge CFTypeRef)known));
}

@end

// Chapters

@interface Text : NSObject {
@public
    File *_file;
    FontStore *_fonts;
    uint64_t _chapter;
    pthread_mutex_t _lock;
    NSData *_text;
    NSString *_language;
    NSArray<NSDictionary *> *_blocks, *_pictures;
    // From the settings of the last layout.
    FontChoice *_choice;
    book_cabi_Palette _palette;
    float _fontSize, _letterSpacing, _wordSpacing;
    uint32_t _fontWeight;
    // The page drawn last, which is often drawn again.
    uint64_t _page;
    NSData *_pieces, *_lines;
}
@end

@implementation Text

- (instancetype)init {
    self = [super init];
    pthread_mutex_init(&_lock, NULL);
    return self;
}

- (void)dealloc {
    if (_chapter) book_chapter_close(_chapter);
    pthread_mutex_destroy(&_lock);
}

@end

/* Calls a function of the core that fills a buffer: once for the size and once for the content. */
static NSData *fetch(size_t item, int32_t (^call)(void *out, size_t count, uint64_t *needed)) {
    uint64_t needed = 0;
    if (call(NULL, 0, &needed) != BOOK_OK) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:needed * item];
    return call(data.mutableBytes, needed, &needed) == BOOK_OK ? data : nil;
}

// Measuring

static void measure_advances(void *context, const uint8_t *text, size_t length, const book_Font *font, float *widths, size_t count) {
    (void)count;
    Text *t = (__bridge Text *)context;
    @autoreleasepool {
        SizedFont *f = [t->_fonts font:*font choice:t->_choice];
        float space = f.spaceWidth;
        memset(widths, 0, length * sizeof *widths);
        for (size_t at = 0, end; at < length; at = end) {
            if (text[at] == ' ') { widths[at] = space; end = at + 1; continue; }
            end = word_end(text, at, length);
            if (is_blank(text, at)) continue;
            const Word *w = [f word:text + at length:end - at];
            float scale = (float)[f scaleOf:w];
            for (size_t i = 0; i < w->length; i++) widths[at + i] = w->advances[i] * scale;
            word_done(w);
        }
    }
}

static void measure_metrics(void *context, const book_Font *font, book_Metrics *metrics) {
    Text *t = (__bridge Text *)context;
    @autoreleasepool { *metrics = [t->_fonts font:*font choice:t->_choice].metrics; }
}

static void measure_hyphens(void *context, const uint8_t *word, size_t length, const uint8_t *language, size_t language_length, uint8_t *marks, size_t count) {
    (void)language; (void)language_length; (void)count;
    Text *t = (__bridge Text *)context;
    @autoreleasepool { [t->_fonts hyphenate:word length:length language:t->_language marks:marks]; }
}

// Drawing

static void set_color(CGContextRef c, uint32_t argb) {
    CGColorRef color = CGColorCreateSRGB((argb >> 16 & 255) / 255.0, (argb >> 8 & 255) / 255.0, (argb & 255) / 255.0, (argb >> 24) / 255.0);
    CGContextSetFillColorWithColor(c, color);
    CGColorRelease(color);
}

static double luminance(uint32_t rgb) {
    double sum = 0;
    const double share[3] = { 0.0722, 0.7152, 0.2126 };
    for (int i = 0; i < 3; i++) {
        double v = (rgb >> 8 * i & 255) / 255.0;
        sum += share[i] * (v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4));
    }
    return sum;
}

/* A book that sets black text knows nothing of a dark theme. */
static bool can_be_read(uint32_t text, uint32_t background) {
    double a = luminance(text) + 0.05, b = luminance(background) + 0.05;
    return MAX(a, b) / MIN(a, b) >= 3;
}

/* Glyphs of one font that wait to be drawn together. */
typedef struct { CGContextRef context; CTFontRef font; size_t count; CGGlyph glyphs[128]; CGPoint positions[128]; } Pen;

static void pen_flush(Pen *p) {
    if (p->count) CTFontDrawGlyphs(p->font, p->glyphs, p->positions, p->count, p->context);
    p->count = 0;
}

/* The width of a character in a line, as the core counts it. */
static double spaced(double width, double letter) { return width > 0 ? MAX(width + letter, 0) : 0; }

/* Draws the bytes `from..to` of a word, stretched by `extra` at each character. Returns how wide they are. */
static double draw_word(Pen *pen, SizedFont *font, const Word *w, size_t from, size_t to, double x, double y, double letter, double extra) {
    double scale = [font scaleOf:w], before = 0, width = 0;
    // How far each character moves from where CoreText put it.
    double shifts[w->length + 1];
    for (size_t i = 0, moved = 0; i < w->length; i++) {
        double a = w->advances[i] * scale;
        shifts[i] = moved * (letter + extra);
        if (i < from) before += a; else if (i < to) width += a > 0 ? spaced(a, letter) + extra : 0;
        if (a > 0 && i >= from) moved++;
    }
    for (uint32_t r = 0, g = 0; r < w->run_count; g = w->runs[r++].end) {
        CTFontRef sized = [font fontOf:w run:r];
        if (pen->font != sized) { pen_flush(pen); pen->font = sized; }
        for (uint32_t k = g; k < w->runs[r].end; k++) {
            size_t source = w->sources[k];
            if (source < from || source >= to) continue;
            if (pen->count == 128) pen_flush(pen);
            pen->glyphs[pen->count] = w->glyphs[k];
            // The context's y grows downwards and the text matrix turns the glyphs back up.
            pen->positions[pen->count++] = CGPointMake(x - before + w->positions[k].x * scale + shifts[source], -y + w->positions[k].y * scale);
        }
    }
    return width;
}

/* Draws the text of a piece. `low` and `high` are how far a word may reach beyond it with the same font. */
static double draw_text(Pen *pen, Text *t, SizedFont *font, const uint8_t *text, size_t low, size_t start, size_t end, size_t high, double x, double y, double space, float size) {
    double letter = t->_letterSpacing * size, word = t->_wordSpacing * size;
    for (size_t at = word_start(text, low, start), next; at < end; at = next) {
        if (text[at] == ' ') {
            next = at + 1;
            x += MAX(spaced(font.spaceWidth, letter) + word, 0) + space;
            continue;
        }
        next = word_end(text, at, high);
        if (next <= start || is_blank(text, at)) continue;
        size_t from = MAX(at, start) - at, to = MIN(next, end) - at;
        const Word *w = [font word:text + at length:next - at];
        if ((from == 0 && to == w->length) || (w->divisible && w->edges[from] && w->edges[to])) {
            x += draw_word(pen, font, w, from, to, x, y, letter, 0);
        } else {
            // The line ends inside a ligature. The part is shaped by itself and fitted to the width it was given.
            const Word *part = [font word:text + at + from length:to - from];
            double given = 0, own = 0, scale = [font scaleOf:w], part_scale = [font scaleOf:part];
            int characters = 0;
            for (size_t i = from; i < to; i++) given += spaced(w->advances[i] * scale, letter);
            for (size_t i = 0; i < part->length; i++) if (part->advances[i] > 0) { own += spaced(part->advances[i] * part_scale, letter); characters++; }
            draw_word(pen, font, part, 0, part->length, x, y, letter, characters ? (given - own) / characters : 0);
            x += given;
            pen_flush(pen);
            word_done(part);
        }
        if (!w->cached) { pen_flush(pen); pen->font = NULL; }
        word_done(w);
    }
    return x;
}

static bool same_run(const book_Piece *a, const book_Piece *b) {
    return a->end == b->start && a->baseline == b->baseline && a->color == b->color && a->background == b->background && memcmp(&a->font, &b->font, sizeof a->font) == 0
        && ((a->flags ^ b->flags) & (BOOK_UNDERLINE | BOOK_STRIKE | BOOK_PICTURE)) == 0;
}

static void draw_picture(Text *t, const book_Piece *p, CGContextRef c) {
    NSDictionary *picture = t->_pictures[p->picture];
    CGRect box = CGRectMake(p->x, p->baseline - p->height, p->width, p->height);
    CGSize pixels = CGContextConvertSizeToDeviceSpace(c, box.size);
    CGImageRef image = [t->_file picture:picture[@"path"] pixels:(size_t)MAX(ceil(MAX(fabs(pixels.width), fabs(pixels.height))), 1)];
    if (image) {
        CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
        // Line drawings are often black on nothing, which a dark page would swallow.
        if (t->_palette.dark && alpha != kCGImageAlphaNone && alpha != kCGImageAlphaNoneSkipFirst && alpha != kCGImageAlphaNoneSkipLast) {
            set_color(c, 0xffffffff);
            CGContextFillRect(c, box);
        }
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 0, CGRectGetMaxY(box));
        CGContextScaleCTM(c, 1, -1);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(box.origin.x, 0, box.size.width, box.size.height), image);
        CGContextRestoreGState(c);
        return;
    }
    // What can't be decoded, such as SVG, shows its description in a frame.
    set_color(c, t->_palette.secondary);
    CGContextFillRect(c, CGRectMake(box.origin.x, box.origin.y, box.size.width, 1));
    CGContextFillRect(c, CGRectMake(box.origin.x, CGRectGetMaxY(box) - 1, box.size.width, 1));
    CGContextFillRect(c, CGRectMake(box.origin.x, box.origin.y, 1, box.size.height));
    CGContextFillRect(c, CGRectMake(CGRectGetMaxX(box) - 1, box.origin.y, 1, box.size.height));
    CGRect inside = CGRectInset(box, t->_fontSize / 2, t->_fontSize / 2);
    if (inside.size.width < t->_fontSize * 4 || inside.size.height < t->_fontSize) return;
    CTFontRef font = [[t->_fonts font:(book_Font){ t->_fontSize * 0.8f, t->_fontWeight, 0, 0 } choice:t->_choice] font];
    NSDictionary *look = @{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTForegroundColorFromContextAttributeName: @YES };
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:picture[@"alt"] attributes:look]);
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 0, CGRectGetMaxY(inside));
    CGContextScaleCTM(c, 1, -1);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CGPathRef path = CGPathCreateWithRect(CGRectMake(inside.origin.x, 0, inside.size.width, inside.size.height), NULL);
    CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
    CTFrameDraw(frame, c);
    CFRelease(frame);
    CGPathRelease(path);
    CGContextRestoreGState(c);
    CFRelease(setter);
}

static void draw_piece(Text *t, const book_Piece *all, size_t i, size_t count, CGContextRef c) {
    const book_Piece *p = &all[i];
    if (p->flags & BOOK_RULE) {
        set_color(c, t->_palette.secondary);
        CGContextFillRect(c, CGRectMake(p->x + p->width / 3, p->baseline, p->width / 3, 1));
        return;
    }
    if (p->flags & BOOK_PICTURE) return draw_picture(t, p, c);
    const uint8_t *text = t->_text.bytes;
    bool first = i == 0 || all[i - 1].baseline != p->baseline || all[i - 1].end != p->start;
    bool last = i + 1 == count || all[i + 1].baseline != p->baseline || all[i + 1].start != p->end;
    size_t low = first || same_run(&all[i - 1], p) ? 0 : p->start, high = last || same_run(p, &all[i + 1]) ? t->_text.length : p->end;
    uint32_t behind = p->background ? p->background : t->_palette.background;
    uint32_t color = p->color && can_be_read(p->color, behind) ? p->color : p->link >= 0 ? t->_palette.link : t->_palette.text;
    set_color(c, color);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    SizedFont *font = [t->_fonts font:p->font choice:t->_choice];
    Pen pen = { .context = c };
    CGContextSaveGState(c);
    CGContextScaleCTM(c, 1, -1);
    draw_text(&pen, t, font, text, low, p->start, p->end, high, p->x, p->baseline, p->space, p->font.size);
    if (p->flags & BOOK_HYPHEN) {
        const Word *hyphen = [font word:(const uint8_t *)"-" length:1];
        draw_word(&pen, font, hyphen, 0, 1, p->x + p->width - hyphen->advances[0] * [font scaleOf:hyphen], p->baseline, 0, 0);
        word_done(hyphen);
    }
    pen_flush(&pen);
    CGContextRestoreGState(c);
    if (p->flags & (BOOK_UNDERLINE | BOOK_STRIKE)) {
        double thick = MAX(CTFontGetUnderlineThickness(font.font), 0.5);
        if (p->flags & BOOK_UNDERLINE) CGContextFillRect(c, CGRectMake(p->x, p->baseline - CTFontGetUnderlinePosition(font.font), p->width, thick));
        if (p->flags & BOOK_STRIKE) CGContextFillRect(c, CGRectMake(p->x, p->baseline - CTFontGetXHeight(font.font) / 2, p->width, thick));
    }
}

/* The bullet or number of a list item, to the left of its first line. */
static void draw_marker(Text *t, const book_Line *line, CGContextRef c) {
    NSDictionary *block = t->_blocks[line->block];
    NSString *marker = block[@"marker"];
    if (!marker.length || [block[@"start"] unsignedIntValue] != line->start) return;
    book_Font look = { t->_fontSize, t->_fontWeight, 0, 0 };
    SizedFont *font = [t->_fonts font:look choice:t->_choice];
    NSData *text = [marker dataUsingEncoding:NSUTF8StringEncoding];
    float widths[text.length];
    measure_advances((__bridge void *)t, text.bytes, text.length, &look, widths, text.length);
    double width = 0;
    for (size_t i = 0; i < text.length; i++) width += spaced(widths[i], t->_letterSpacing * look.size);
    set_color(c, t->_palette.text);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CGContextSaveGState(c);
    CGContextScaleCTM(c, 1, -1);
    Pen pen = { .context = c };
    draw_text(&pen, t, font, text.bytes, 0, 0, text.length, text.length, line->x - width - look.size * 0.45, line->top + line->baseline, 0, look.size);
    pen_flush(&pen);
    CGContextRestoreGState(c);
}

static int32_t draw_page(Text *t, uint64_t page, const BookMark *marks, size_t mark_count, CGContextRef c) {
    uint64_t chapter = t->_chapter, needed;
    if (!t->_pieces || t->_page != page) {
        // Asked for by itself first, to return the core's own code.
        int32_t code = book_page_pieces(chapter, page, NULL, 0, &needed);
        if (code != BOOK_OK) return code;
        t->_pieces = fetch(sizeof(book_Piece), ^(void *out, size_t n, uint64_t *need) { return book_page_pieces(chapter, page, out, n, need); });
        t->_lines = fetch(sizeof(book_Line), ^(void *out, size_t n, uint64_t *need) { return book_page_lines(chapter, page, out, n, need); });
        t->_page = page;
        if (!t->_pieces || !t->_lines) { t->_pieces = nil; return BOOK_BUSY; }
    }
    const book_Piece *pieces = t->_pieces.bytes;
    const book_Line *lines = t->_lines.bytes;
    size_t piece_count = t->_pieces.length / sizeof *pieces, line_count = t->_lines.length / sizeof *lines;
    CGRect clip = CGContextGetClipBoundingBox(c);
    CGContextSaveGState(c);
    set_color(c, t->_palette.background);
    CGContextFillRect(c, clip);
    for (size_t i = 0; i < mark_count; i++) {
        BookMark m = marks[i];
        if (m.color >= (int32_t)t->_palette.highlight_count) continue;
        NSData *boxes = fetch(sizeof(book_Box), ^(void *out, size_t n, uint64_t *need) { return book_range_boxes(chapter, page, m.start, m.end, out, n, need); });
        set_color(c, m.color < 0 ? t->_palette.selection : t->_palette.highlights[m.color]);
        const book_Box *b = boxes.bytes;
        for (size_t k = 0; k < boxes.length / sizeof *b; k++) CGContextFillRect(c, CGRectMake(b[k].x, b[k].y, b[k].width, b[k].height));
    }
    double top = CGRectGetMinY(clip), bottom = CGRectGetMaxY(clip);
    for (size_t i = 0; i < line_count; i++) {
        if (lines[i].top + lines[i].height * 2 >= top && lines[i].top - lines[i].height <= bottom) draw_marker(t, &lines[i], c);
    }
    for (size_t i = 0; i < piece_count; i++) {
        const book_Piece *p = &pieces[i];
        double reach = MAX(p->height, p->font.size * 2);
        if (p->baseline + reach < top || p->baseline - reach > bottom) continue;
        if (p->background) {
            book_Metrics m = [t->_fonts font:p->font choice:t->_choice].metrics;
            set_color(c, p->background);
            CGContextFillRect(c, CGRectMake(p->x, p->baseline - m.ascent, p->width, m.ascent + m.descent));
        }
        @autoreleasepool { draw_piece(t, pieces, i, piece_count, c); }
    }
    CGContextRestoreGState(c);
    return BOOK_OK;
}

// The C interface

BookFonts *book_fonts_create(void) { return (BookFonts *)CFBridgingRetain([FontStore new]); }
void book_fonts_forget(BookFonts *fonts) { [(__bridge FontStore *)fonts forget]; }
void book_fonts_release(BookFonts *fonts) { if (fonts) CFRelease(fonts); }

int32_t book_file_open(const uint8_t *bytes, size_t length, BookFile **file) {
    *file = NULL;
    File *f = [File new];
    int32_t code = book_open(bytes, length, &f->_book);
    if (code == BOOK_OK) *file = (BookFile *)CFBridgingRetain(f);
    return code;
}
uint64_t book_file_handle(const BookFile *file) { return ((__bridge File *)file)->_book; }
void book_file_close(BookFile *file) { if (file) CFRelease(file); }

int32_t book_text_open(BookFile *file, BookFonts *fonts, uint64_t section, BookText **text) {
    *text = NULL;
    @autoreleasepool {
        Text *t = [Text new];
        t->_file = (__bridge File *)file;
        t->_fonts = (__bridge FontStore *)fonts;
        pthread_mutex_lock(&t->_file->_lock);
        int32_t code = book_chapter_open(t->_file->_book, section, &t->_chapter);
        pthread_mutex_unlock(&t->_file->_lock);
        if (code != BOOK_OK) return code;
        uint64_t chapter = t->_chapter;
        t->_text = fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_chapter_text(chapter, out, n, need); });
        NSData *json = fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_chapter_model(chapter, out, n, need); });
        NSDictionary *model = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
        if (!t->_text || !model) return BOOK_TRAP;
        t->_language = model[@"language"];
        t->_blocks = model[@"blocks"];
        t->_pictures = model[@"pictures"];
        *text = (BookText *)CFBridgingRetain(t);
        return BOOK_OK;
    }
}
uint64_t book_text_handle(const BookText *text) { return ((__bridge Text *)text)->_chapter; }
void book_text_close(BookText *text) { if (text) CFRelease(text); }

int32_t book_text_layout(BookText *text, const uint8_t *settings, size_t settings_length, float width, float height, book_cabi_LayoutInfo *info) {
    @autoreleasepool {
        Text *t = (__bridge Text *)text;
        uint64_t needed = 0;
        // The core tidies the settings, so that both sides use the same numbers.
        int32_t code = book_settings_tidy(settings, settings_length, NULL, 0, &needed);
        if (code != BOOK_OK) return code;
        NSData *tidy = fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_settings_tidy(settings, settings_length, out, n, need); });
        NSDictionary *s = [NSJSONSerialization JSONObjectWithData:tidy options:0 error:NULL];
        FontChoice *choice = [FontChoice new];
        choice.family = s[@"font_family"];
        choice.language = t->_language;
        // Letters set apart must not be joined.
        choice.ligatures = [s[@"letter_spacing"] floatValue] == 0;
        pthread_mutex_lock(&t->_lock);
        t->_choice = choice;
        t->_fontSize = [s[@"font_size"] floatValue];
        t->_fontWeight = [s[@"font_weight"] unsignedIntValue];
        t->_letterSpacing = [s[@"letter_spacing"] floatValue];
        t->_wordSpacing = [s[@"word_spacing"] floatValue];
        t->_pieces = nil;
        book_settings_palette(settings, settings_length, &t->_palette);
        book_Measurer m = { measure_advances, measure_metrics, measure_hyphens, (__bridge void *)t };
        code = book_layout_with(t->_chapter, tidy.bytes, tidy.length, width, height, &m, info);
        pthread_mutex_unlock(&t->_lock);
        return code;
    }
}

int32_t book_text_draw(BookText *text, uint64_t page, const BookMark *marks, size_t mark_count, CGContextRef context) {
    @autoreleasepool {
        Text *t = (__bridge Text *)text;
        pthread_mutex_lock(&t->_lock);
        int32_t code = draw_page(t, page, marks, mark_count, context);
        pthread_mutex_unlock(&t->_lock);
        return code;
    }
}
