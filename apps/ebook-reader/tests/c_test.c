/* Uses the library from C the way an app would. Usage: c_test BOOK.epub */
#include "book_sync.h"
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "c_test.c:%d: %s (last trap: %s)\n", __LINE__, #x, blood_last_trap_msg()); exit(1); } } while (0)

typedef struct { uint64_t chapter; long calls, reentered; } Host;

static void advances(void *context, const uint8_t *text, size_t n, const book_Font *font, float *widths, size_t count) {
    Host *h = context;
    h->calls++;
    CHECK(n == count);
    uint64_t needed;
    if (h->chapter && book_chapter_text(h->chapter, NULL, 0, &needed) == BOOK_BUSY) h->reentered++;
    for (size_t i = 0; i < n; i++) widths[i] = (text[i] & 0xc0) == 0x80 ? 0 : font->size * 0.5f;
}
static void metrics(void *context, const book_Font *font, book_Metrics *m) { (void)context; m->ascent = font->size * 0.8f; m->descent = font->size * 0.2f; }
static void hyphens(void *context, const uint8_t *word, size_t n, const uint8_t *language, size_t ln, uint8_t *marks, size_t count) {
    (void)context; (void)word; (void)language; (void)ln;
    CHECK(n == count);
    if (n > 6) marks[n / 2] = 1;
}

static uint8_t *file; static size_t file_length;

/* Runs a function that fills a buffer, asking for its length first. */
#define FETCH(name, call) uint64_t name##_n = 0; { uint8_t *o = NULL; size_t o_len = 0; uint64_t *need = &name##_n; CHECK((call) == BOOK_OK); } \
    uint8_t *name = calloc(1, name##_n + 1); { uint8_t *o = name; size_t o_len = name##_n; uint64_t *need = &name##_n; CHECK((call) == BOOK_OK); }

/* Reads the first long section aloud, a word every 300 ms, and follows it. */
static void follow(uint64_t b) {
    uint64_t ch = 0, sync = 0, again = 0;
    for (uint64_t s = 0; book_chapter_open(b, s, &ch) == BOOK_OK; s++) {
        FETCH(text, book_chapter_text(ch, o, o_len, need));
        if (text_n < 4000) { free(text); book_chapter_close(ch); continue; }
        char *json = malloc(text_n * 24 + 400), *p = json;
        p += sprintf(p, "{\"version\":1,\"recogniser\":\"test\",\"language\":\"en\",\"tracks\":[{\"name\":\"a\",\"duration\":9000000,\"words\":[");
        int words = 0;
        for (uint64_t i = 0; i < text_n; ) {
            while (i < text_n && text[i] <= ' ') i++;
            if (i == text_n) break;
            p += sprintf(p, words++ ? ",\"" : "\"");
            for (; i < text_n && text[i] > ' '; i++) if (text[i] != '"' && text[i] != '\\') *p++ = text[i];
            *p++ = '"';
        }
        p += sprintf(p, "],\"starts\":[");
        for (int i = 0; i < words; i++) p += sprintf(p, i ? ",%d" : "%d", i * 300);
        p += sprintf(p, "],\"ends\":[");
        for (int i = 0; i < words; i++) p += sprintf(p, i ? ",%d" : "%d", i * 300 + 280);
        p += sprintf(p, "]}]}");
        CHECK(book_sync_align(b, (uint8_t *)json, p - json, &sync) == BOOK_OK);
        FETCH(file, book_sync_save(sync, o, o_len, need));
        CHECK(book_sync_close(sync) == BOOK_OK && book_sync_open(file, file_n, &again) == BOOK_OK);
        FETCH(summary, book_sync_summary(again, o, o_len, need));
        CHECK(strstr((char *)summary, "\"sections\":["));
        uint32_t fits = 0;
        CHECK(book_sync_fits(again, ch, &fits) == BOOK_OK && fits == 1);
        book_cabi_Spoken w; book_cabi_Moment m; uint64_t n = 0;
        int known = 0;
        for (int i = 0; i < words; i++) {
            CHECK(book_sync_spoken(again, 0, i * 300 + 100, &w) == BOOK_OK);
            if (!w.known) continue;
            CHECK(w.start < w.end && w.end <= text_n && w.sentence_start <= w.start && w.sentence_end >= w.end && w.until > (uint32_t)i * 300 + 100);
            CHECK(book_sync_moment(again, w.section, w.start, &m) == BOOK_OK && m.known && m.start == w.start);
            known++;
        }
        CHECK(known > words * 95 / 100);
        CHECK(book_sync_words(again, w.section, 0, text_n, NULL, 0, &n) == BOOK_OK && n > 100);
        CHECK(book_sync_spoken(again, 5, 0, &w) == BOOK_MISSING);
        CHECK(book_sync_open(file, file_n - 1, &sync) == BOOK_MALFORMED && sync == 0);
        CHECK(book_sync_align(b, (uint8_t *)"{}", 2, &sync) == BOOK_MALFORMED);
        CHECK(book_sync_close(again) == BOOK_OK && book_sync_close(again) == BOOK_BAD_HANDLE);
        printf("followed %d of %d words\n", known, words);
        free(text); free(json); free(file); free(summary);
        book_chapter_close(ch);
        return;
    }
}

static void *read_all(void *unused) {
    (void)unused;
    uint64_t b = 0, ch = 0;
    CHECK(book_open(file, file_length, &b) == BOOK_OK);
    FETCH(info, book_info(b, o, o_len, need));
    CHECK(strstr((char *)info, "\"sections\":["));
    FETCH(settings, book_settings_default(o, o_len, need));
    book_Measurer m = { advances, metrics, hyphens, NULL };
    book_cabi_LayoutInfo l;
    long pages = 0, pieces = 0;
    for (uint64_t s = 0; ; s++) {
        int32_t code = book_chapter_open(b, s, &ch);
        if (code == BOOK_MISSING) break;
        CHECK(code == BOOK_OK);
        Host h = { ch, 0, 0 };
        m.context = &h;
        CHECK(book_layout_with(ch, settings, settings_n, 393, 852, &m, &l) == BOOK_OK);
        CHECK(h.reentered == h.calls);
        long before = h.calls;
        CHECK(book_layout_with(ch, settings, settings_n, 700, 500, &m, &l) == BOOK_OK);
        CHECK(h.calls == before);
        FETCH(text, book_chapter_text(ch, o, o_len, need));
        for (uint64_t p = 0; p < l.pages; p++, pages++) {
            uint64_t n = 0, got = 0, page = 99;
            uint32_t at = 0;
            CHECK(book_page_pieces(ch, p, NULL, 0, &n) == BOOK_OK);
            book_Piece *all = calloc(n + 1, sizeof *all);
            CHECK(book_page_pieces(ch, p, all, n, &got) == BOOK_OK && got == n);
            for (uint64_t i = 0; i < n; i++) CHECK(all[i].start <= all[i].end && all[i].end <= text_n);
            pieces += n;
            free(all);
            CHECK(book_page_start(ch, p, &at) == BOOK_OK && book_page_of(ch, at, &page) == BOOK_OK && page == p);
        }
        if (text_n > 20) {
            FETCH(anchor, book_anchor_make(ch, 3, 9, o, o_len, need));
            book_cabi_FoundPlace found = { 0 };
            CHECK(book_anchor_find(ch, anchor, anchor_n, &found) == BOOK_OK && found.found == 0);
            free(anchor);
        }
        FETCH(model, book_chapter_model(ch, o, o_len, need));
        free(model); free(text);
        CHECK(book_chapter_close(ch) == BOOK_OK);
    }
    CHECK(book_close(b) == BOOK_OK);
    free(info); free(settings);
    printf("%ld pages, %ld pieces\n", pages, pieces);
    return NULL;
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    FILE *f = fopen(argv[1], "rb");
    CHECK(f);
    fseek(f, 0, SEEK_END); file_length = ftell(f); rewind(f);
    file = malloc(file_length);
    CHECK(fread(file, 1, file_length, f) == file_length);
    fclose(f);

    CHECK(book_abi_version() == 1);
    uint64_t b = 7, needed = 0, ch = 0;
    CHECK(book_open(NULL, 0, &b) == BOOK_NOT_AN_EPUB && b == 0);
    CHECK(book_open((const uint8_t *)"PK\3\4", 4, &b) == BOOK_DAMAGED);
    CHECK(book_info(0, NULL, 0, &needed) == BOOK_BAD_HANDLE && book_info(12345, NULL, 0, &needed) == BOOK_BAD_HANDLE);
    CHECK(book_open(file, file_length, &b) == BOOK_OK);
    CHECK(book_chapter_text(b, NULL, 0, &needed) == BOOK_BAD_HANDLE);
    CHECK(book_resource(b, (const uint8_t *)"../../etc/passwd", 16, NULL, 0, &needed) == BOOK_MISSING);
    uint8_t few[4] = { 9, 9, 9, 9 };
    CHECK(book_resource(b, (const uint8_t *)"META-INF/container.xml", 22, few, 3, &needed) == BOOK_OK && needed > 3 && few[3] == 9);
    CHECK(book_chapter_open(b, 0, &ch) == BOOK_OK);
    follow(b);
    CHECK(book_sync_narration(b, &(uint64_t){ 0 }) == BOOK_MISSING);
    CHECK(book_close(b) == BOOK_OK && book_close(b) == BOOK_BAD_HANDLE);
    CHECK(book_page_start(ch, 0, &(uint32_t){ 0 }) == BOOK_NOT_LAID_OUT);
    book_cabi_LayoutInfo l;
    book_Measurer m = { advances, metrics, NULL, &(Host){ 0 } };
    CHECK(book_layout_with(ch, (const uint8_t *)"{\"version\":1}", 13, 300, 400, &m, &l) == BOOK_OK && l.pages > 0);
    CHECK(book_layout_with(ch, (const uint8_t *)"{\"version\":9}", 13, 300, 400, &m, &l) == BOOK_NEWER);
    CHECK(book_layout_with(ch, (const uint8_t *)"\xff", 1, 300, 400, &m, &l) == BOOK_MALFORMED);
    CHECK(book_layout_with(ch, (const uint8_t *)"{\"version\":1}", 13, 0.0f / 0.0f, 400, &m, &l) == BOOK_OUT_OF_RANGE);
    CHECK(book_page_start(ch, l.pages, &(uint32_t){ 0 }) == BOOK_OUT_OF_RANGE);
    CHECK(book_chapter_close(ch) == BOOK_OK && book_chapter_close(ch) == BOOK_BAD_HANDLE);
    book_cabi_Palette p;
    CHECK(book_settings_palette((const uint8_t *)"{\"version\":1,\"theme\":\"Night\"}", 29, &p) == BOOK_OK && p.dark == 1 && p.background == 0xff000000u && p.highlight_count == 5);

    /* Four at once, each on a stack as small as an Apple background thread's. */
    pthread_t t[4];
    pthread_attr_t small;
    pthread_attr_init(&small);
    pthread_attr_setstacksize(&small, 512 * 1024);
    for (int i = 0; i < 4; i++) CHECK(pthread_create(&t[i], &small, read_all, NULL) == 0);
    for (int i = 0; i < 4; i++) pthread_join(t[i], NULL);
    puts("ok");
    return 0;
}
