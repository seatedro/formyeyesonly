/* Draws pages into PNG files and takes timings. No window opens.
   appletool draw BOOK SECTION PAGE WIDTH HEIGHT SCALE SETTINGS OUT.png [START END COLOR]...
   appletool bench BOOK [SETTINGS]
   SETTINGS is JSON as the core saves it, "" for the defaults. COLOR is as in BookMark. */
#import "book_apple.h"
#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <mach/mach.h>

static void need(bool ok, const char *what) { if (!ok) { fprintf(stderr, "appletool: %s\n", what); exit(1); } }

static NSData *settings_from(const char *json) { return [@(*json ? json : "{\"version\":1}") dataUsingEncoding:NSUTF8StringEncoding]; }

static CGContextRef bitmap(double width, double height, double scale) CF_RETURNS_RETAINED {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)(width * scale), (size_t)(height * scale), 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextTranslateCTM(c, 0, (size_t)(height * scale));
    CGContextScaleCTM(c, scale, -scale);
    return c;
}

static int draw(int argc, char **argv) {
    NSData *bytes = [NSData dataWithContentsOfFile:@(argv[2])], *settings = settings_from(argv[8]);
    BookFile *file;
    BookText *text;
    book_cabi_LayoutInfo info;
    need(book_file_open(bytes.bytes, bytes.length, &file) == BOOK_OK, "can't open the book");
    BookFonts *fonts = book_fonts_create();
    need(book_text_open(file, fonts, strtoull(argv[3], NULL, 10), &text) == BOOK_OK, "no such section");
    float width = strtof(argv[5], NULL), height = strtof(argv[6], NULL);
    need(book_text_layout(text, settings.bytes, settings.length, width, height, &info) == BOOK_OK, "bad settings");
    BookMark marks[32];
    size_t n = 0;
    for (int i = 10; i + 2 < argc && n < 32; i += 3) marks[n++] = (BookMark){ (uint32_t)atoi(argv[i]), (uint32_t)atoi(argv[i + 1]), atoi(argv[i + 2]) };
    CGContextRef c = bitmap(width, height, strtod(argv[7], NULL));
    need(book_text_draw(text, strtoull(argv[4], NULL, 10), marks, n, c) == BOOK_OK, "no such page");
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:@(argv[9])], CFSTR("public.png"), 1, NULL);
    need(out, "can't write the picture");
    CGImageDestinationAddImage(out, image, NULL);
    need(CGImageDestinationFinalize(out), "can't write the picture");
    uint32_t start = 0, end = 0;
    uint64_t page = strtoull(argv[4], NULL, 10);
    book_page_start(book_text_handle(text), page, &start);
    book_page_start(book_text_handle(text), page + 1, &end);
    printf("page %llu of %llu, text from %u to %u\n", page, info.pages, start, end);
    return 0;
}

// Timings

enum { ROUNDS = 9 };
static double now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6; }
static int by_size(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return x < y ? -1 : x > y; }
static void report(const char *what, double *times) {
    qsort(times, ROUNDS, sizeof *times, by_size);
    printf("%-62s %8.2f ms   (%.2f to %.2f)\n", what, times[ROUNDS / 2], times[0], times[ROUNDS - 1]);
}
static double megabytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t n = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &n);
    return info.phys_footprint / 1048576.0;
}

static const float WIDTH = 393, HEIGHT = 852;

/* The settings with another font size and left margin. */
static NSData *sized(NSData *settings, double size, double margin) {
    NSMutableDictionary *s = [NSJSONSerialization JSONObjectWithData:settings options:NSJSONReadingMutableContainers error:NULL];
    s[@"font_size"] = @(size);
    s[@"margin_left"] = @(margin);
    return [NSJSONSerialization dataWithJSONObject:s options:0 error:NULL];
}

/* Lays out all sections but `except`, on one thread or on as many as there are cores. */
static uint64_t lay_out(BookText **texts, size_t count, size_t except, NSData *settings, bool together) {
    __block _Atomic uint64_t pages = 0;
    void (^one)(size_t) = ^(size_t i) {
        if (i == except) return;
        book_cabi_LayoutInfo info;
        need(book_text_layout(texts[i], settings.bytes, settings.length, WIDTH, HEIGHT, &info) == BOOK_OK, "layout failed");
        pages += info.pages;
    };
    if (together) dispatch_apply(count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), one);
    else for (size_t i = 0; i < count; i++) one(i);
    return pages;
}

static int bench(int argc, char **argv) {
    NSData *bytes = [NSData dataWithContentsOfFile:@(argv[2])], *settings = settings_from(argc > 3 ? argv[3] : "");
    enum { OPEN, FIRST, READ_ALL, NEW, NEW_TOGETHER, SIZE, SIZE_TOGETHER, MARGIN, CURRENT, CURRENT_DRAW, REST, REDRAW, LONGEST, KINDS };
    double times[KINDS][ROUNDS];
    CGContextRef c = bitmap(WIDTH, HEIGHT, 3);
    size_t count = 0;
    uint64_t pages = 0, text_bytes = 0, most = 0;
    double memory = 0;
    for (int r = 0; r < ROUNDS; r++) @autoreleasepool {
        double t = now();
        BookFile *file;
        need(book_file_open(bytes.bytes, bytes.length, &file) == BOOK_OK, "can't open the book");
        times[OPEN][r] = now() - t;

        // New fonts each round, so that no word is known yet.
        BookFonts *fonts = book_fonts_create();
        BookText *text, *texts[4096];
        book_cabi_LayoutInfo info;
        need(book_text_open(file, fonts, 3, &text) == BOOK_OK, "too few sections");
        book_text_layout(text, settings.bytes, settings.length, WIDTH, HEIGHT, &info);
        book_text_draw(text, 0, NULL, 0, c);
        times[FIRST][r] = now() - t;
        book_text_close(text);
        book_fonts_release(fonts);

        t = now();
        fonts = book_fonts_create();
        for (count = 0; count < 4096 && book_text_open(file, fonts, count, &texts[count]) == BOOK_OK; count++) {}
        times[READ_ALL][r] = now() - t;
        t = now();
        lay_out(texts, count, SIZE_MAX, settings, false);
        times[NEW][r] = now() - t;
        for (size_t i = 0; i < count; i++) book_text_close(texts[i]);
        book_fonts_release(fonts);
        fonts = book_fonts_create();
        for (size_t i = 0; i < count; i++) book_text_open(file, fonts, i, &texts[i]);
        t = now();
        lay_out(texts, count, SIZE_MAX, settings, true);
        times[NEW_TOGETHER][r] = now() - t;

        NSData *bigger = sized(settings, 20 + r * 0.25, 32);
        t = now();
        lay_out(texts, count, SIZE_MAX, bigger, false);
        times[SIZE][r] = now() - t;
        bigger = sized(settings, 20 + r * 0.25 + 0.125, 32);
        t = now();
        pages = lay_out(texts, count, SIZE_MAX, bigger, true);
        times[SIZE_TOGETHER][r] = now() - t;
        NSData *narrower = sized(settings, 20 + r * 0.25 + 0.125, 40);
        t = now();
        lay_out(texts, count, SIZE_MAX, narrower, true);
        times[MARGIN][r] = now() - t;

        size_t longest = 0, reading = count / 2;
        text_bytes = most = 0;
        for (size_t i = 0; i < count; i++) {
            uint64_t n;
            book_chapter_text(book_text_handle(texts[i]), NULL, 0, &n);
            text_bytes += n;
            if (n > most) { most = n; longest = i; }
        }
        // The section being read first, then the others.
        uint32_t place;
        uint64_t page;
        book_page_start(book_text_handle(texts[reading]), 0, &place);
        bigger = sized(settings, 26 + r * 0.25, 32);
        t = now();
        book_text_layout(texts[reading], bigger.bytes, bigger.length, WIDTH, HEIGHT, &info);
        times[CURRENT][r] = now() - t;
        book_page_of(book_text_handle(texts[reading]), place, &page);
        book_text_draw(texts[reading], page, NULL, 0, c);
        times[CURRENT_DRAW][r] = now() - t;
        t = now();
        lay_out(texts, count, reading, bigger, true);
        times[REST][r] = now() - t;
        t = now();
        book_text_draw(texts[reading], page, NULL, 0, c);
        times[REDRAW][r] = now() - t;
        bigger = sized(settings, 30 + r * 0.25, 32);
        t = now();
        book_text_layout(texts[longest], bigger.bytes, bigger.length, WIDTH, HEIGHT, &info);
        times[LONGEST][r] = now() - t;

        memory = MAX(memory, megabytes());
        for (size_t i = 0; i < count; i++) book_text_close(texts[i]);
        book_fonts_release(fonts);
        book_file_close(file);
    }
    printf("%zu sections, %.1f MB of text, the longest %.0f KB, %llu pages at about 22 points, %ld cores, at most %.0f MB of memory\n", count, text_bytes / 1e6, most / 1e3, pages, NSProcessInfo.processInfo.activeProcessorCount, memory);
    report("open the book", times[OPEN]);
    report("open it, lay out a section and draw its first page at 3x", times[FIRST]);
    report("read every section", times[READ_ALL]);
    report("lay out the whole book, no word known yet, one thread", times[NEW]);
    report("  on all cores", times[NEW_TOGETHER]);
    report("the whole book at a new font size, one thread", times[SIZE]);
    report("  on all cores", times[SIZE_TOGETHER]);
    report("new margins, on all cores", times[MARGIN]);
    report("new font size, only the section being read", times[CURRENT]);
    report("  and draw its page at 3x", times[CURRENT_DRAW]);
    report("  then all other sections, on all cores", times[REST]);
    report("draw the same page again", times[REDRAW]);
    report("the longest section at a new font size", times[LONGEST]);
    return 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc >= 10 && !strcmp(argv[1], "draw")) return draw(argc, argv);
        if (argc >= 3 && !strcmp(argv[1], "bench")) return bench(argc, argv);
        fputs("usage: appletool draw BOOK SECTION PAGE WIDTH HEIGHT SCALE SETTINGS OUT.png [START END COLOR]...\n       appletool bench BOOK [SETTINGS]\n", stderr);
        return 2;
    }
}
