/* Tests the library and the reader without a window: reader_test FOLDER SAMPLE.epub BOOK.epub
   FOLDER is emptied first. BOOK is Pride and Prejudice or another long novel. */
#import "book_reader.h"
#import <Foundation/Foundation.h>
#import <stdatomic.h>

#define CHECK(x, ...) do { if (!(x)) { fprintf(stderr, "reader_test.m:%d: %s ", __LINE__, #x); fprintf(stderr, "" __VA_ARGS__); fputc('\n', stderr); exit(1); } } while (0)

static NSString *folder;
static atomic_int_fast32_t changes;
static void changed(void *context) { (void)context; atomic_fetch_add(&changes, 1); }

static id json(int32_t (^call)(uint8_t *out, size_t n, uint64_t *needed)) {
    uint64_t n = 0;
    CHECK(call(NULL, 0, &n) == BOOK_OK);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    CHECK(call(d.mutableBytes, n, &n) == BOOK_OK);
    return [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingFragmentsAllowed error:NULL];
}
static NSString *string(int32_t (^call)(uint8_t *out, size_t n, uint64_t *needed)) {
    uint64_t n = 0;
    CHECK(call(NULL, 0, &n) == BOOK_OK);
    NSMutableData *d = [NSMutableData dataWithLength:n];
    CHECK(call(d.mutableBytes, n, &n) == BOOK_OK);
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}
#define BYTES(s) (const uint8_t *)(s).UTF8String, strlen((s).UTF8String)

static BookLibrary *library(void) {
    BookLibrary *l;
    CHECK(book_library_open(BYTES(folder), &l) == BOOK_OK);
    return l;
}
static NSArray *list(BookLibrary *l) { return json(^(uint8_t *o, size_t n, uint64_t *need) { return book_library_list(l, o, n, need); }); }

static void lay_out(BookReader *r, NSString *more) {
    NSString *s = [NSString stringWithFormat:@"{\"version\":1%@}", more];
    CHECK(book_reader_layout(r, BYTES(s), 700, 900) == BOOK_OK);
}
static BookState state(BookReader *r) { BookState s; book_reader_state(r, &s); return s; }
static NSString *text(BookReader *r, uint64_t section, uint32_t a, uint32_t b) { return string(^(uint8_t *o, size_t n, uint64_t *need) { return book_reader_text(r, section, a, b, o, n, need); }); }
static NSArray *marks(BookReader *r) { return json(^(uint8_t *o, size_t n, uint64_t *need) { return book_reader_marks(r, o, n, need); }); }

static void wait_for(BookReader *r, BOOL (^done)(BookState)) {
    for (int i = 0; i < 1000; i++) { if (done(state(r))) return; usleep(10000); }
    CHECK(false, "waited ten seconds");
}

static uint64_t drawn(BookReader *r, int ahead) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, 700, 900, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    CGContextTranslateCTM(c, 0, 900);
    CGContextScaleCTM(c, 1, -1);
    uint64_t hash = 14695981039346656037ull;
    if (book_reader_draw(r, ahead, c) != BOOK_OK) hash = 0;
    const uint8_t *p = CGBitmapContextGetData(c);
    for (size_t i = 0; hash && i < CGBitmapContextGetBytesPerRow(c) * 900; i++) hash = (hash ^ p[i]) * 1099511628211ull;
    CGContextRelease(c);
    return hash;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        CHECK(argc == 4);
        folder = @(argv[1]);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        BookFonts *fonts = book_fonts_create();
        BookLibrary *l = library();
        CHECK(list(l).count == 0);

        // Adding copies the file, and the same book is kept once.
        NSData *original = [NSData dataWithContentsOfFile:@(argv[3])];
        uint8_t raw[BOOK_ID_LENGTH], again[BOOK_ID_LENGTH], sample[BOOK_ID_LENGTH];
        CHECK(book_library_add(l, BYTES(@(argv[3])), raw) == BOOK_OK);
        CHECK(book_library_add(l, BYTES(@(argv[3])), again) == BOOK_OK && memcmp(raw, again, sizeof raw) == 0);
        CHECK(book_library_add(l, BYTES(@(argv[2])), sample) == BOOK_OK);
        CHECK(book_library_add(l, BYTES(@"/nowhere.epub"), again) == BOOK_CANNOT_READ);
        CHECK(list(l).count == 2);
        CHECK([original isEqual:[NSData dataWithContentsOfFile:@(argv[3])]]);

        // Pages turn both ways, through sections, and are counted in the background.
        BookReader *r;
        CHECK(book_reader_open(l, fonts, raw, sizeof raw, changed, NULL, &r) == BOOK_OK);
        CHECK(book_reader_turn(r, 1) == 0);
        lay_out(r, @"");
        CHECK(book_reader_turn(r, -1) == 0 && drawn(r, -1) == 0);
        wait_for(r, ^BOOL(BookState s) { return s.book_pages > 0; });
        CHECK(atomic_load(&changes) > 0);
        uint64_t all = state(r).book_pages, turns = 0;
        CHECK(state(r).book_page == 1);
        for (int i = 0; i < 40; i++) {
            uint64_t next = drawn(r, 1);
            CHECK(book_reader_turn(r, 1) == 1 && next == drawn(r, 0));
            CHECK(state(r).book_page == (uint64_t)i + 2);
        }
        BookState there = state(r);
        for (int i = 0; i < 7; i++) CHECK(book_reader_turn(r, 1) == 1);
        CHECK(book_reader_turn(r, -7) == 1 && state(r).book_page == there.book_page && state(r).start == there.start);
        while (book_reader_turn(r, 1)) turns++;
        CHECK(turns + 41 == all && state(r).book_page == all && state(r).progress == 1);
        CHECK(book_reader_go(r, there.section, there.start) == 1 && state(r).can_go_back);

        // A new size keeps the place.
        lay_out(r, @",\"font_size\":31");
        CHECK(state(r).section == there.section && state(r).start <= there.start && state(r).end > there.start);
        lay_out(r, @"");
        CHECK(state(r).start == there.start);

        // Selecting by word and paragraph, and highlighting.
        uint64_t n;
        CHECK(book_reader_lines(r, NULL, 0, &n) == BOOK_OK && n > 10);
        book_Line lines[n];
        book_reader_lines(r, lines, n, &n);
        book_Line line = lines[n / 2];
        book_reader_select_at(r, line.x + 60, line.top + line.height / 2, BOOK_BY_WORD);
        BookState s = state(r);
        NSString *word = text(r, s.selection_section, s.selection_start, s.selection_end);
        CHECK(word.length > 0 && [word rangeOfString:@" "].location == NSNotFound, "%s", word.UTF8String);
        book_reader_select_to(r, line.x + 260, line.top + line.height / 2);
        s = state(r);
        NSString *passage = text(r, s.selection_section, s.selection_start, s.selection_end);
        CHECK([passage hasPrefix:word] && passage.length > word.length);
        uint64_t plain = drawn(r, 0);
        uint8_t id[BOOK_ID_LENGTH];
        CHECK(book_reader_highlight(r, 2, id) == BOOK_OK);
        CHECK(state(r).selection_start == state(r).selection_end && drawn(r, 0) != plain);
        CHECK(book_reader_highlight(r, 2, id) == BOOK_OUT_OF_RANGE);
        CHECK(book_reader_set_note(r, id, sizeof id, BYTES(@"Why does she say this?")) == BOOK_OK);
        CHECK(book_reader_toggle_bookmark(r) == BOOK_OK && state(r).bookmarked);
        book_Box box;
        CHECK(book_reader_hit(r, line.x + 100, line.top + line.height / 2, &box) == BOOK_HIT_HIGHLIGHT);
        CHECK(marks(r).count == 2);

        // Everything is still there after closing.
        book_reader_close(r);
        book_library_close(l);
        l = library();
        CHECK([list(l)[0][@"progress"] doubleValue] > 0.01 && [list(l)[0][@"opened"] doubleValue] > 0);
        CHECK(book_reader_open(l, fonts, raw, sizeof raw, changed, NULL, &r) == BOOK_OK);
        lay_out(r, @"");
        CHECK(state(r).section == there.section && state(r).start == there.start && state(r).bookmarked);
        NSDictionary *highlight = nil;
        for (NSDictionary *m in marks(r)) if ([m[@"kind"] isEqual:@"highlight"]) highlight = m;
        CHECK([highlight[@"text"] isEqual:passage] && [highlight[@"note"] isEqual:@"Why does she say this?"] && [highlight[@"color"] intValue] == 2);
        CHECK(book_reader_toggle_bookmark(r) == BOOK_OK && !state(r).bookmarked);
        CHECK(book_reader_remove_mark(r, BYTES((NSString *)highlight[@"id"])) == BOOK_OK && marks(r).count == 0);

        // Searching ignores case and accents, and a result can be opened.
        book_reader_search(r, BYTES(@"DÁRCY"));
        wait_for(r, ^BOOL(BookState now) { return !now.searching; });
        NSArray *found = json(^(uint8_t *o, size_t k, uint64_t *need) { return book_reader_results(r, o, k, need); });
        CHECK(found.count > 20);
        for (NSDictionary *f in @[found[0], found.lastObject]) {
            uint64_t section = [f[@"section"] unsignedLongLongValue];
            uint32_t a = [f[@"start"] unsignedIntValue], b = [f[@"end"] unsignedIntValue];
            CHECK([[text(r, section, a, b) lowercaseString] isEqual:@"darcy"]);
            book_reader_go(r, section, a);
            CHECK(state(r).section == section && state(r).start <= a && state(r).end > a);
        }
        book_reader_search(r, NULL, 0);
        CHECK(state(r).results == 0);

        // Asking for the state while the book is searched and counted loses no section.
        for (int i = 0; i < 20; i++) {
            BookReader *other;
            CHECK(book_reader_open(l, fonts, raw, sizeof raw, changed, NULL, &other) == BOOK_OK);
            lay_out(other, @",\"flow\":\"scroll\"");
            book_reader_search(other, BYTES(@"the"));
            BookState now;
            do { now = state(other); CHECK(now.progress >= 0, "run %d", i); } while (now.searching || !now.book_pages);
            while (book_reader_scroll(other, -5000)) ;
            CHECK(state(other).section == 0, "run %d", i);
            book_reader_close(other);
        }

        // The table of contents agrees with where it leads.
        NSArray *contents = json(^(uint8_t *o, size_t k, uint64_t *need) { return book_reader_contents(r, o, k, need); });
        CHECK(contents.count > 10);
        int right = 0;
        for (NSUInteger i = 0; i < contents.count; i++) { book_reader_go_entry(r, i); right += state(r).entry >= (int)i; }
        CHECK(right > (int)contents.count * 9 / 10, "%d of %d", right, (int)contents.count);
        book_reader_go_progress(r, 0.5);
        CHECK(fabs(state(r).progress - 0.5) < 0.01);

        // Scrolling down and up again comes back to the same place, across sections.
        lay_out(r, @",\"flow\":\"scroll\"");
        book_reader_go(r, 3, 0);
        CHECK(book_reader_scroll(r, 137) == 1);
        uint64_t before = drawn(r, 0), section = state(r).section;
        int steps = 0;
        while (state(r).section < section + 2) { CHECK(book_reader_scroll(r, 611) == 1); steps++; }
        for (int i = 0; i < steps; i++) book_reader_scroll(r, -611);
        CHECK(drawn(r, 0) == before);
        while (book_reader_scroll(r, 5000)) ;
        CHECK(state(r).progress == 1);
        while (book_reader_scroll(r, -5000)) ;
        CHECK(state(r).section == 0);

        // Settings are saved, and damaged ones are set aside instead of lost.
        CHECK(book_library_save_settings(l, BYTES(@"{\"version\":1,\"font_size\":23}")) == BOOK_OK);
        CHECK([json(^(uint8_t *o, size_t k, uint64_t *need) { return book_library_settings(l, o, k, need); })[@"font_size"] intValue] == 23);
        CHECK(book_library_save_settings(l, BYTES(@"{")) == BOOK_MALFORMED);
        NSString *file = [folder stringByAppendingPathComponent:@"settings.json"];
        [@"{\"version\":99}" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        CHECK([json(^(uint8_t *o, size_t k, uint64_t *need) { return book_library_settings(l, o, k, need); })[@"font_size"] intValue] == 18);
        CHECK(book_library_save_settings(l, BYTES(@"{\"version\":1}")) == BOOK_NEWER);
        CHECK([json(^(uint8_t *o, size_t k, uint64_t *need) { return book_library_preferences(l, BYTES(@"mac"), o, k, need); }) count] == 0);
        CHECK([json(^(uint8_t *o, size_t k, uint64_t *need) { return book_font_families(o, k, need); }) count] > 10);

        // A lost list is rebuilt from the books.
        book_reader_close(r);
        book_library_close(l);
        [@"not json" writeToFile:[folder stringByAppendingPathComponent:@"library.json"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        l = library();
        CHECK(list(l).count == 2);
        CHECK(book_library_remove(l, raw, sizeof raw) == BOOK_OK && list(l).count == 1);
        CHECK(book_library_remove(l, raw, sizeof raw) == BOOK_MISSING);
        CHECK([original isEqual:[NSData dataWithContentsOfFile:@(argv[3])]]);
        book_library_close(l);
        book_fonts_release(fonts);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
        printf("reader_test: ok, %llu pages\n", all);
    }
    return 0;
}
