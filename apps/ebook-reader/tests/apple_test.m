/* Tests the Apple layer without a window: apple_test SAMPLE.epub BOOK.epub
   Pages are drawn into bitmaps, and compared with what CoreText draws when it is asked for each word directly. */
#import "../apple/fonts.h"

#define CHECK(x, ...) do { if (!(x)) { fprintf(stderr, "apple_test.m:%d: %s ", __LINE__, #x); fprintf(stderr, "" __VA_ARGS__); fputc('\n', stderr); exit(1); } } while (0)

static const char *const BODY = "\"version\":1,\"paragraph_indent\":1.4";

typedef struct { BookFile *file; BookFonts *fonts; BookText *text; uint64_t handle; book_cabi_LayoutInfo info; NSData *utf8; float width, height; } Page;

static BookFile *open_file(const char *path) {
    NSData *bytes = [NSData dataWithContentsOfFile:@(path)];
    BookFile *file;
    CHECK(book_file_open(bytes.bytes, bytes.length, &file) == BOOK_OK, "%s", path);
    return file;
}

static void lay_out(Page *p, NSString *settings, float width, float height) {
    p->width = width;
    p->height = height;
    NSData *s = [[NSString stringWithFormat:@"{%s%@%@}", BODY, settings.length ? @"," : @"", settings] dataUsingEncoding:NSUTF8StringEncoding];
    CHECK(book_text_layout(p->text, s.bytes, s.length, width, height, &p->info) == BOOK_OK);
}

static Page open_page(BookFile *file, BookFonts *fonts, uint64_t section, NSString *settings, float width, float height) {
    Page p = { .file = file, .fonts = fonts };
    CHECK(book_text_open(file, fonts, section, &p.text) == BOOK_OK);
    p.handle = book_text_handle(p.text);
    uint64_t n;
    book_chapter_text(p.handle, NULL, 0, &n);
    NSMutableData *utf8 = [NSMutableData dataWithLength:n];
    book_chapter_text(p.handle, utf8.mutableBytes, n, &n);
    p.utf8 = utf8;
    lay_out(&p, settings, width, height);
    return p;
}

static NSData *lines_of(Page *p, uint64_t page) {
    uint64_t n;
    CHECK(book_page_lines(p->handle, page, NULL, 0, &n) == BOOK_OK);
    NSMutableData *d = [NSMutableData dataWithLength:n * sizeof(book_Line)];
    book_page_lines(p->handle, page, d.mutableBytes, n, &n);
    return d;
}

static NSData *pieces_of(Page *p, uint64_t page) {
    uint64_t n;
    CHECK(book_page_pieces(p->handle, page, NULL, 0, &n) == BOOK_OK);
    NSMutableData *d = [NSMutableData dataWithLength:n * sizeof(book_Piece)];
    book_page_pieces(p->handle, page, d.mutableBytes, n, &n);
    return d;
}

// Bitmaps, twice the size of the page

enum { SCALE = 2 };

static CGContextRef bitmap(float width, float height) CF_RETURNS_RETAINED {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)width * SCALE, (size_t)height * SCALE, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextTranslateCTM(c, 0, height * SCALE);
    CGContextScaleCTM(c, SCALE, -SCALE);
    return c;
}

static uint32_t pixel(CGContextRef c, double x, double y) {
    return *(uint32_t *)((uint8_t *)CGBitmapContextGetData(c) + (size_t)(y * SCALE) * CGBitmapContextGetBytesPerRow(c) + (size_t)(x * SCALE) * 4);
}

/* How much the bitmaps differ, over how much ink the second one has. */
static double difference(CGContextRef a, CGContextRef b) {
    const uint8_t *p = CGBitmapContextGetData(a), *q = CGBitmapContextGetData(b);
    size_t n = CGBitmapContextGetBytesPerRow(a) * CGBitmapContextGetHeight(a);
    double off = 0, ink = 0;
    for (size_t i = 0; i < n; i++) { off += abs(p[i] - q[i]); ink += 255 - q[i]; }
    return off / ink;
}

static CGContextRef draw(Page *p, uint64_t page, const BookMark *marks, size_t n) CF_RETURNS_RETAINED {
    CGContextRef c = bitmap(p->width, p->height);
    CHECK(book_text_draw(p->text, page, marks, n, c) == BOOK_OK);
    return c;
}

// What CoreText says, without the layer

static CTFontRef font_named(NSString *name, double size) CF_RETURNS_RETAINED {
    CTFontRef f = CTFontCreateWithName((__bridge CFStringRef)name, size, NULL);
    CHECK([(NSString *)CFBridgingRelease(CTFontCopyPostScriptName(f)) isEqualToString:name], "%s is missing", name.UTF8String);
    return f;
}

static CTLineRef line_of(NSString *text, CTFontRef font, NSString *language) CF_RETURNS_RETAINED {
    NSDictionary *a = @{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTLanguageAttributeName: language, (id)kCTForegroundColorFromContextAttributeName: @YES };
    return CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:a]);
}

static double sum_widths(SizedFont *font, NSString *text) {
    NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding];
    double sum = 0;
    for (size_t at = 0, end; at < d.length; at = end) {
        end = word_end(d.bytes, at, d.length);
        size_t last = end - 1;
        while ((((const uint8_t *)d.bytes)[last] & 0xc0) == 0x80) last--;
        CHECK(word_start(d.bytes, 0, last) == at);
        const Word *w = [font word:(const uint8_t *)d.bytes + at length:end - at];
        for (size_t i = 0; i < w->length; i++) sum += w->advances[i] * [font scaleOf:w];
        word_done(w);
    }
    return sum;
}

// Tests

static void widths_are_those_of_coretext(void) {
    NSArray *fonts = @[@[@"", @"IowanOldStyle-Roman"], @[@"Georgia", @"Georgia"], @[@"Palatino", @"Palatino-Roman"], @[@"Charter", @"Charter-Roman"], @[@"Baskerville", @"Baskerville"],
        @[@"Hoefler Text", @"HoeflerText-Regular"], @[@"Times New Roman", @"TimesNewRomanPSMT"], @[@"Helvetica Neue", @"HelveticaNeue"], @[@"Menlo", @"Menlo-Regular"], @[@".AppleSystemUIFontSerif", @".NewYork-Regular"]];
    NSArray *words = @[@"officially", @"baffling", @"fjord", @"“AVAST!”", @"To.", @"P.A.", @"cafe\u0301s", @"Vie\u0323\u0302t", @"Ελληνικά", @"Русский", @"שלום", @"\U0001F469\u200D\U0001F469\u200D\U0001F467", @"\U0001F1EF\U0001F1F5", @"\u2764\uFE0F",
        @"wave\U0001F44B\U0001F3FD", @"日", @"。", @"が", @"한", @"x²", @"1½"];
    FontStore *store = [FontStore new];
    FontChoice *choice = [FontChoice new];
    choice.language = @"en";
    choice.ligatures = YES;
    double worst = 0;
    for (NSArray *f in fonts) {
        choice = [FontChoice new];
        choice.family = f[0];
        choice.language = @"en";
        choice.ligatures = YES;
        for (NSNumber *size in @[@9, @13.5, @18, @18.25, @27, @64]) {
            SizedFont *font = [store font:(book_Font){ size.floatValue, 400, 0, 0 } choice:choice];
            CTFontRef own = [f[0] hasPrefix:@"."] ? CFRetain(font.font) : font_named(f[1], size.doubleValue);
            for (NSString *w in words) {
                CTLineRef line = line_of(w, own, @"en");
                double off = fabs(CTLineGetTypographicBounds(line, NULL, NULL, NULL) - sum_widths(font, w));
                CHECK(off < 0.01, "%s at %g in %s is off by %g", w.UTF8String, size.doubleValue, [f[1] UTF8String], off);
                worst = MAX(worst, off);
                CFRelease(line);
            }
            CFRelease(own);
        }
    }
    printf("widths: at most %.5f points from CoreText's\n", worst);
}

static void a_comma_follows_a_hebrew_word(void) {
    FontChoice *choice = [FontChoice new];
    choice.family = @"";
    choice.language = @"en";
    SizedFont *font = [[FontStore new] font:(book_Font){ 18, 400, 0, 0 } choice:choice];
    const Word *w = [font word:(const uint8_t *)"שלום," length:9];
    for (uint32_t i = 0; i < w->glyph_count; i++) for (uint32_t k = 0; k < w->glyph_count; k++) {
        if (w->sources[i] < w->sources[k]) CHECK((w->positions[i].x > w->positions[k].x) == (w->sources[k] != 8));
    }
    word_done(w);
}

/* What is lost by shaping words apart: kerning with the spaces between them. */
static void words_apart_are_close_to_words_together(void) {
    NSString *text = @"To. Wa was “AWAY” at Yarmouth, T. A. Vance said. You left Valery’s fjord office; an official affidavit of five waffles";
    for (NSString *family in @[@"Iowan Old Style", @"Georgia", @"Times New Roman", @"Palatino", @"Charter", @"Helvetica Neue"]) {
        FontChoice *choice = [FontChoice new];
        choice.family = family;
        choice.language = @"en";
        choice.ligatures = YES;
        SizedFont *font = [[FontStore new] font:(book_Font){ 18, 400, 0, 0 } choice:choice];
        CTLineRef line = line_of(text, font.font, @"en");
        double whole = CTLineGetTypographicBounds(line, NULL, NULL, NULL), off = sum_widths(font, text) - whole;
        printf("words apart: %s is %+.2f points over %.0f\n", family.UTF8String, off, whole);
        CHECK(fabs(off) < whole * 0.01);
        CFRelease(line);
    }
}

/* Draws every piece again word by word with CTLineDraw, at the places the core gives. */
static CGContextRef draw_reference(Page *p, uint64_t page, NSDictionary *faces, int *skipped) CF_RETURNS_RETAINED {
    CGContextRef c = bitmap(p->width, p->height);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 0, p->width, p->height));
    const uint8_t *text = p->utf8.bytes;
    NSData *pieces = pieces_of(p, page);
    const book_Piece *all = pieces.bytes;
    for (size_t i = 0; i < pieces.length / sizeof *all; i++) {
        book_Piece q = all[i];
        if (q.flags & (BOOK_PICTURE | BOOK_RULE)) continue;
        NSString *key = [NSString stringWithFormat:@"%u %u %u", q.font.family, q.font.weight, q.font.flags];
        CHECK(faces[key], "no font for %s", key.UTF8String);
        CTFontRef font = font_named(faces[key], q.font.size);
        double x = q.x;
        for (size_t at = q.start, end; at < q.end; at = end) {
            end = at + 1;
            if (text[at] == ' ') continue;
            while (end < q.end && text[end] != ' ') end++;
            book_Box box;
            uint64_t n;
            CHECK(book_range_boxes(p->handle, page, (uint32_t)at, (uint32_t)end, &box, 1, &n) == BOOK_OK && n == 1);
            x = box.x;
            NSString *word = [[NSString alloc] initWithBytes:text + at length:end - at encoding:NSUTF8StringEncoding];
            if (end == q.end && q.flags & BOOK_HYPHEN) word = [word stringByAppendingString:@"-"];
            CTLineRef line = line_of([word stringByReplacingOccurrencesOfString:@"\u00ad" withString:@""], font, @"en");
            // A box ends with its line, so it holds the hyphen too.
            double off = fabs(CTLineGetTypographicBounds(line, NULL, NULL, NULL) - box.width);
            // Only where the line ends inside a word can a kern or ligature be cut.
            bool cut = (end == q.end && (q.flags & BOOK_HYPHEN || (end < p->utf8.length && text[end] > ' '))) || (at == q.start && at > 0 && text[at - 1] > ' ');
            CHECK(off < (cut ? q.font.size * 0.12 : 0.02), "%s is off by %g", word.UTF8String, off);
            if (off >= 0.02) ++*skipped;
            CGContextSaveGState(c);
            CGColorRef ink = CGColorCreateSRGB(0x1a / 255.0, 0x1a / 255.0, 0x1a / 255.0, 1);
            CGContextSetFillColorWithColor(c, ink);
            CGColorRelease(ink);
            CGContextTranslateCTM(c, x, q.baseline);
            CGContextScaleCTM(c, 1, -1);
            CGContextSetTextMatrix(c, CGAffineTransformIdentity);
            CGContextSetTextPosition(c, 0, 0);
            CTLineDraw(line, c);
            CGContextRestoreGState(c);
            CFRelease(line);
        }
        CFRelease(font);
    }
    return c;
}

static NSDictionary *iowan(void) {
    return @{ @"0 400 0": @"IowanOldStyle-Roman", @"0 400 1": @"IowanOldStyle-Italic", @"0 700 0": @"IowanOldStyle-Bold", @"0 700 1": @"IowanOldStyle-BoldItalic", @"3 400 0": @"Menlo-Regular", @"3 700 0": @"Menlo-Bold", @"3 400 1": @"Menlo-Italic", @"3 700 1": @"Menlo-BoldItalic" };
}

static void pages_look_as_coretext_draws_them(BookFile *book, BookFonts *fonts) {
    double worst = 0, sum = 0;
    int pages = 0, cut = 0;
    for (uint64_t section = 2; section < 6; section++) {
        for (NSString *settings in @[@"", @"\"font_size\":13.7,\"margin_left\":20.3", @"\"font_size\":26"]) {
            @autoreleasepool {
                Page p = open_page(book, fonts, section, settings, 393, 700);
                for (uint64_t i = 0; i < MIN(p.info.pages, 4u); i++, pages++) {
                    CGContextRef ours = draw(&p, i, NULL, 0), theirs = draw_reference(&p, i, iowan(), &cut);
                    double d = difference(ours, theirs);
                    CHECK(d < 0.03, "section %llu page %llu %s: %.4f", section, i, settings.UTF8String, d);
                    worst = MAX(worst, d);
                    sum += d;
                    CGContextRelease(ours);
                    CGContextRelease(theirs);
                }
                book_text_close(p.text);
            }
        }
    }
    printf("pages: %d drawn as CoreText does, %.3f%% different on average and %.3f%% at most, %d words cut inside a kern or ligature\n", pages, sum / pages * 100, worst * 100, cut);
}

/* The rightmost ink of a line. */
static double ink_end(CGContextRef c, book_Line line, float width) {
    uint32_t paper = pixel(c, width - 1, 1);
    for (double x = width - 1; x > line.x; x -= 1.0 / SCALE) {
        for (double y = line.top; y < line.top + line.height; y += 1.0 / SCALE) if (pixel(c, x, y) != paper) return x;
    }
    return 0;
}

static void justified_lines_end_at_the_edge(BookFile *sample, BookFonts *fonts) {
    int full = 0;
    for (NSString *settings in @[@"\"font_size\":17", @"\"font_size\":17,\"letter_spacing\":0.08,\"word_spacing\":0.2", @"\"font_size\":17,\"font_family\":\"Hoefler Text\"", @"\"font_size\":17,\"letter_spacing\":-0.03"]) {
        Page p = open_page(sample, fonts, 0, settings, 360, 1400);
        for (uint64_t i = 0; i < p.info.pages; i++) {
            CGContextRef c = draw(&p, i, NULL, 0);
            NSData *lines = lines_of(&p, i);
            const book_Line *l = lines.bytes;
            for (size_t k = 0; k < lines.length / sizeof *l; k++) {
                if (l[k].space <= 0) continue;
                double end = ink_end(c, l[k], p.width), edge = l[k].x + l[k].width;
                CHECK(fabs(edge - (32 + p.info.column_width)) < 0.1);
                // The last letter's own margin, and an italic f that leans over the edge.
                CHECK(end < edge + 5 && end > edge - 4, "%s: “%.*s” ends at %g, not %g", settings.UTF8String, (int)(l[k].end - l[k].start), (const char *)p.utf8.bytes + l[k].start, end, edge);
                full++;
            }
            CGContextRelease(c);
        }
        book_text_close(p.text);
    }
    printf("justified: %d lines end at the edge\n", full);
}

static void hyphens_tighten_justified_text(BookFile *book, BookFonts *fonts) {
    double mean[2], worst[2];
    int loose[2], ragged[2], count[2];
    for (int on = 0; on < 2; on++) {
        double sum = 0;
        worst[on] = loose[on] = ragged[on] = count[on] = 0;
        for (uint64_t section = 2; section < 8; section++) {
            Page p = open_page(book, fonts, section, on ? @"\"hyphenation\":true" : @"\"hyphenation\":false", 393, 852);
            for (uint64_t i = 0; i < p.info.pages; i++) {
                NSData *lines = lines_of(&p, i);
                const book_Line *l = lines.bytes;
                for (size_t k = 0; k < lines.length / sizeof *l; k++) {
                    if (l[k].space > 0) { sum += l[k].space; count[on]++; if (l[k].space > 6) loose[on]++; }
                    worst[on] = MAX(worst[on], l[k].space);
                    if (l[k].space == 0 && k + 1 < lines.length / sizeof *l && l[k + 1].block == l[k].block && p.info.column_width - l[k].width > 40) ragged[on]++;
                }
            }
            book_text_close(p.text);
        }
        mean[on] = sum / count[on];
        printf("hyphens %s: %d lines, spaces stretched by %.2f points on average and %.1f at most, %d by more than 6\n", on ? "on" : "off", count[on], mean[on], worst[on], loose[on]);
    }
    CHECK(mean[1] < mean[0] * 0.8 && loose[1] < loose[0] * 0.7 && ragged[1] <= ragged[0]);
}

static void taps_and_ranges_agree(BookFile *file, BookFonts *fonts, uint64_t section, NSString *settings) {
    Page p = open_page(file, fonts, section, settings, 393, 852);
    NSString *text = [[NSString alloc] initWithData:p.utf8 encoding:NSUTF8StringEncoding];
    int taps = 0;
    for (uint64_t i = 0; i < p.info.pages; i++) {
        NSData *lines = lines_of(&p, i);
        const book_Line *l = lines.bytes;
        for (size_t k = 0; k < lines.length / sizeof *l; k++) {
            NSString *before = [[NSString alloc] initWithBytes:p.utf8.bytes length:l[k].start encoding:NSUTF8StringEncoding];
            NSString *shown = [[NSString alloc] initWithBytes:(const uint8_t *)p.utf8.bytes + l[k].start length:l[k].end - l[k].start encoding:NSUTF8StringEncoding];
            __block uint32_t at = l[k].start;
            __block double x = l[k].x;
            [text enumerateSubstringsInRange:NSMakeRange(before.length, shown.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *stop) {
                (void)r; (void)e; (void)stop;
                uint32_t next = at + (uint32_t)[c lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
                book_Box box;
                uint64_t n;
                uint32_t left, right;
                CHECK(book_range_boxes(p.handle, i, at, next, &box, 1, &n) == BOOK_OK && n == 1);
                CHECK(fabs(box.x - x) < 0.02 && box.y == l[k].top && box.height == l[k].height);
                double width = next == l[k].end && l[k].hyphen ? 2 : box.width;
                if (box.width > 0.1) {
                    double y = box.y + box.height / 2;
                    CHECK(book_offset_at(p.handle, i, (float)(box.x + width * 0.25), (float)y, &left) == BOOK_OK && left == at, "%s: %u, not %u", c.UTF8String, left, at);
                    CHECK(book_offset_at(p.handle, i, (float)(box.x + box.width * 0.9), (float)y, &right) == BOOK_OK && right >= next && right <= next + 2, "%s: %u, not %u", c.UTF8String, right, next);
                } else CHECK([c isEqualToString:@"\u00ad"], "%s at %u has no width", c.UTF8String, at);
                at = next;
                x = box.x + box.width;
                (void)width;
            }];
            CHECK(fabs(x - l[k].x - l[k].width) < 0.05);
            taps += shown.length;
        }
    }
    printf("taps: %d characters found again\n", taps);
    book_text_close(p.text);
}

static void marks_and_themes(BookFile *sample, BookFonts *fonts) {
    for (NSArray *theme in @[@[@"Paper", @0xffffffffu, @0xfffff1a8u, @0xffcfe0fbu], @[@"Night", @0xff000000u, @0xff574a12u, @0xff30405cu]]) {
        NSString *settings = [NSString stringWithFormat:@"\"theme\":\"%@\",\"book_style\":\"keep\"", theme[0]];
        Page p = open_page(sample, fonts, 0, settings, 393, 852);
        NSData *lines = lines_of(&p, 0);
        const book_Line *l = lines.bytes;
        BookMark marks[] = { { l[1].start, l[2].end, 0 }, { l[3].start, l[3].start + 4, BOOK_MARK_SELECTION }, { 0, 5, 99 }, { 4000000000u, 4100000000u, 1 } };
        CGContextRef c = draw(&p, 0, marks, 4);
        CHECK(pixel(c, 2, 2) == [theme[1] unsignedIntValue]);
        CHECK(pixel(c, l[1].x + 1, l[1].top + 0.5) == [theme[2] unsignedIntValue] && pixel(c, l[2].x + l[2].width - 1, l[2].top + l[2].height - 1) == [theme[2] unsignedIntValue]);
        CHECK(pixel(c, l[3].x + 1, l[3].top + 0.5) == [theme[3] unsignedIntValue] && pixel(c, l[3].x + l[3].width - 1, l[3].top + 0.5) == [theme[1] unsignedIntValue]);
        CGContextRelease(c);
        book_text_close(p.text);

        // The other section has black text, a picture that is mostly clear, one that can't be decoded, a list and a rule.
        p = open_page(sample, fonts, 1, settings, 393, 852);
        c = draw(&p, 0, NULL, 0);
        lines = lines_of(&p, 0);
        l = lines.bytes;
        int bright = 0;
        for (double x = l[0].x; x < l[0].x + l[0].width; x += 0.5) for (double y = l[0].top; y < l[0].top + l[0].height; y += 0.5) if (pixel(c, x, y) != [theme[1] unsignedIntValue]) bright++;
        CHECK(bright > 200, "text is invisible in %s", [theme[0] UTF8String]);
        NSData *pieces = pieces_of(&p, 0);
        const book_Piece *q = pieces.bytes;
        int pictures = 0;
        for (size_t i = 0; i < pieces.length / sizeof *q; i++) {
            if (!(q[i].flags & BOOK_PICTURE)) continue;
            double x = q[i].x + q[i].width / 2, y = q[i].baseline - q[i].height / 2;
            if (pictures++ == 0) CHECK(pixel(c, x, y) == 0xff000000u && pixel(c, q[i].x + 5, y) == 0xffffffffu);
            else CHECK(pixel(c, q[i].x + 60, q[i].baseline - q[i].height) != [theme[1] unsignedIntValue]);
        }
        CHECK(pictures == 2);
        CHECK(book_text_draw(p.text, p.info.pages, NULL, 0, c) == BOOK_OUT_OF_RANGE);
        CGContextRelease(c);
        book_text_close(p.text);
    }
}

static void a_clip_changes_nothing_inside_it(BookFile *sample, BookFonts *fonts) {
    Page p = open_page(sample, fonts, 0, @"\"flow\":\"scroll\"", 393, 800);
    CGContextRef whole = draw(&p, 0, NULL, 0), parts = bitmap(393, 800);
    for (int i = 0; i < 8; i++) {
        CGContextSaveGState(parts);
        CGContextClipToRect(parts, CGRectMake(0, i * 100, 393, 100));
        CHECK(book_text_draw(p.text, 0, NULL, 0, parts) == BOOK_OK);
        CGContextRestoreGState(parts);
    }
    CHECK(difference(whole, parts) == 0);
    CGContextRelease(whole);
    CGContextRelease(parts);
    book_text_close(p.text);
}

static void threads_agree(BookFile *book, BookFonts *shared) {
    enum { N = 24 };
    BookFonts *fresh = book_fonts_create();
    static uint64_t lines[2][N], hash[2][N];
    void (^one)(int, size_t, BookFonts *) = ^(int round, size_t i, BookFonts *fonts) {
        @autoreleasepool {
            NSString *settings = i % 3 ? @"\"font_size\":17" : @"\"font_family\":\"Hoefler Text\"";
            Page p = open_page(book, fonts, i % 8, settings, 393, 852);
            lines[round][i] = p.info.lines;
            for (uint64_t k = 0; k < p.info.pages; k++) hash[round][i] = hash[round][i] * 31 + pieces_of(&p, k).hash;
            CGContextRelease(draw(&p, 0, NULL, 0));
            book_text_close(p.text);
        }
    };
    dispatch_apply(N, DISPATCH_APPLY_AUTO, ^(size_t i) { one(0, i, fresh); });
    for (size_t i = 0; i < N; i++) one(1, i, shared);
    CHECK(memcmp(lines[0], lines[1], sizeof lines[0]) == 0 && memcmp(hash[0], hash[1], sizeof hash[0]) == 0);
    book_fonts_release(fresh);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 3);
        BookFonts *fonts = book_fonts_create();
        BookFile *sample = open_file(argv[1]), *book = open_file(argv[2]);
        BookFile *none;
        CHECK(book_file_open((const uint8_t *)"no", 2, &none) == BOOK_NOT_AN_EPUB && none == NULL);
        widths_are_those_of_coretext();
        a_comma_follows_a_hebrew_word();
        words_apart_are_close_to_words_together();
        pages_look_as_coretext_draws_them(book, fonts);
        justified_lines_end_at_the_edge(sample, fonts);
        hyphens_tighten_justified_text(book, fonts);
        taps_and_ranges_agree(sample, fonts, 0, @"");
        taps_and_ranges_agree(sample, fonts, 0, @"\"font_family\":\"Georgia\",\"letter_spacing\":0.05");
        taps_and_ranges_agree(book, fonts, 4, @"");
        marks_and_themes(sample, fonts);
        a_clip_changes_nothing_inside_it(sample, fonts);
        threads_agree(book, fonts);
        book_file_close(sample);
        book_file_close(book);
        book_fonts_release(fonts);
        puts("ok");
    }
    return 0;
}
