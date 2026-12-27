#import "fonts.h"
#import <os/lock.h>

/* Where a reader's own family is missing or not set. All of these are on every Mac and iPhone. */
static NSString *const SERIF = @"Iowan Old Style", *const SANS = @"Helvetica Neue", *const MONO = @"Menlo";

/* Fonts that grow evenly are measured once at this size. */
static const double EVEN_SIZE = 1000;
/* How many fonts that don't are kept, each for one size. */
static const NSUInteger UNEVEN_FACES = 24;
/* How many words are kept for each font. */
static const uint32_t MOST_WORDS = 100000;
static const size_t LONGEST_WORD = 256;

// Words in text

static uint32_t scalar_at(const uint8_t *t, size_t i, size_t *size) {
    uint8_t c = t[i];
    if (c < 0x80) { *size = 1; return c; }
    if (c < 0xe0) { *size = 2; return (c & 0x1fu) << 6 | (t[i + 1] & 0x3fu); }
    if (c < 0xf0) { *size = 3; return (c & 0x0fu) << 12 | (t[i + 1] & 0x3fu) << 6 | (t[i + 2] & 0x3fu); }
    *size = 4;
    return (c & 0x07u) << 18 | (t[i + 1] & 0x3fu) << 12 | (t[i + 2] & 0x3fu) << 6 | (t[i + 3] & 0x3fu);
}

static bool stands_alone(uint32_t c) { return c == ' ' || c == '\n' || c == '\t' || c == 0xa0 || c == 0xfffc; }

/* Characters set one by one, which most books in Chinese, Japanese and Korean consist of. */
static bool is_square(uint32_t c) {
    return (c >= 0x3000 && c <= 0x30ff && c != 0x3099 && c != 0x309a) || (c >= 0x3400 && c <= 0x9fff) || (c >= 0xac00 && c <= 0xd7a3)
        || (c >= 0xf900 && c <= 0xfaff) || (c >= 0xff00 && c <= 0xffef) || (c >= 0x20000 && c <= 0x3ffff);
}

/* Characters that belong to the one before them. */
static bool is_joined(uint32_t c) {
    return (c >= 0x0300 && c <= 0x036f) || (c >= 0x20d0 && c <= 0x20ff) || c == 0x3099 || c == 0x309a || c == 0x200d || (c >= 0xfe00 && c <= 0xfe0f)
        || (c >= 0x1f3fb && c <= 0x1f3ff) || (c >= 0xe0100 && c <= 0xe01ef);
}

static bool words_meet(uint32_t a, uint32_t b) {
    if (stands_alone(a) || stands_alone(b)) return true;
    return (is_square(a) || is_square(b)) && !is_joined(b) && a != 0x200d;
}

size_t word_start(const uint8_t *t, size_t low, size_t at) {
    size_t size;
    uint32_t c = scalar_at(t, at, &size);
    while (at > low) {
        size_t before = at - 1;
        while (before > low && (t[before] & 0xc0) == 0x80) before--;
        uint32_t b = scalar_at(t, before, &size);
        if (words_meet(b, c)) break;
        at = before;
        c = b;
    }
    return at;
}

size_t word_end(const uint8_t *t, size_t at, size_t limit) {
    size_t size, start = at;
    uint32_t c = scalar_at(t, at, &size);
    for (at += size; at < limit; at += size) {
        uint32_t next = scalar_at(t, at, &size);
        if (words_meet(c, next) || (at - start >= LONGEST_WORD && !is_joined(next) && c != 0x200d)) break;
        c = next;
    }
    return at;
}

bool is_blank(const uint8_t *t, size_t at) { return t[at] == '\n' || (t[at] == 0xef && t[at + 1] == 0xbf && t[at + 2] == 0xbc); }

// A table of words that threads share

typedef struct { os_unfair_lock lock; uint32_t count, room; Word **slots; } Shard;
enum { SHARDS = 16 };

static uint64_t hash_of(const uint8_t *t, size_t n) {
    uint64_t h = 0xcbf29ce484222325u ^ n;
    for (size_t i = 0; i < n; i++) h = (h ^ t[i]) * 0x100000001b3u;
    return h ^ h >> 29;
}

static Word *find_in(Shard *s, uint64_t hash, const uint8_t *t, size_t n) {
    if (!s->room) return NULL;
    Word *w = s->slots[(hash >> 4) & (s->room - 1)];
    while (w && !(w->hash == hash && w->length == n && memcmp(w->text, t, n) == 0)) w = w->next;
    return w;
}

static Word *table_find(Shard *table, uint64_t hash, const uint8_t *t, size_t n) {
    Shard *s = &table[hash & (SHARDS - 1)];
    os_unfair_lock_lock(&s->lock);
    Word *w = find_in(s, hash, t, n);
    os_unfair_lock_unlock(&s->lock);
    return w;
}

static void word_free(Word *w) {
    for (uint32_t i = 0; i < w->run_count; i++) CFRelease(w->runs[i].font);
    free(w);
}

/* Keeps a new word, unless another thread was faster or the table is full. */
static const Word *table_keep(Shard *table, Word *w) {
    Shard *s = &table[w->hash & (SHARDS - 1)];
    os_unfair_lock_lock(&s->lock);
    Word *other = find_in(s, w->hash, w->text, w->length);
    if (!other && s->count < MOST_WORDS / SHARDS) {
        if (s->count >= s->room) {
            uint32_t room = s->room ? s->room * 2 : 64;
            Word **slots = calloc(room, sizeof *slots);
            for (uint32_t i = 0; i < s->room; i++) {
                for (Word *o = s->slots[i], *next; o; o = next) {
                    next = o->next;
                    Word **slot = &slots[(o->hash >> 4) & (room - 1)];
                    o->next = *slot;
                    *slot = o;
                }
            }
            free(s->slots);
            s->slots = slots;
            s->room = room;
        }
        Word **slot = &s->slots[(w->hash >> 4) & (s->room - 1)];
        w->next = *slot;
        w->cached = true;
        *slot = w;
        s->count++;
    }
    os_unfair_lock_unlock(&s->lock);
    if (other) { word_free(w); return other; }
    return w;
}

static void table_clear(Shard *table) {
    for (int i = 0; i < SHARDS; i++) {
        for (uint32_t k = 0; k < table[i].room; k++) {
            for (Word *w = table[i].slots[k], *next; w; w = next) { next = w->next; word_free(w); }
        }
        free(table[i].slots);
        table[i].slots = NULL;
        table[i].count = table[i].room = 0;
    }
}

void word_done(const Word *w) { if (!w->cached) word_free((Word *)w); }

// Choosing a font

/* CoreText's weights for 100 to 900. */
static const double WEIGHTS[9] = { -0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62 };

static double trait(CTFontDescriptorRef d, CFStringRef name) {
    NSDictionary *traits = CFBridgingRelease(CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute));
    return [traits[(__bridge id)name] doubleValue];
}

static bool is_italic(CTFontDescriptorRef d) {
    NSDictionary *traits = CFBridgingRelease(CTFontDescriptorCopyAttribute(d, kCTFontTraitsAttribute));
    return [traits[(id)kCTFontSymbolicTrait] unsignedIntValue] & kCTFontTraitItalic || [traits[(id)kCTFontSlantTrait] doubleValue] > 0.01;
}

/* The member of a family nearest to a weight and slant, or NULL if there is no such family. */
static CTFontRef copy_member(NSString *family, uint32_t weight, bool italic, double size) CF_RETURNS_RETAINED;
static CTFontRef copy_member(NSString *family, uint32_t weight, bool italic, double size) {
    CTFontDescriptorRef wanted = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{ (id)kCTFontFamilyNameAttribute: family });
    NSArray *members = CFBridgingRelease(CTFontDescriptorCreateMatchingFontDescriptors(wanted, (__bridge CFSetRef)[NSSet setWithObject:(id)kCTFontFamilyNameAttribute]));
    CFRelease(wanted);
    double target = WEIGHTS[MIN(MAX(weight, 100u), 900u) / 100 - 1];
    id best = nil;
    double least = INFINITY;
    for (id m in members) {
        CTFontDescriptorRef d = (__bridge CTFontDescriptorRef)m;
        double w = trait(d, kCTFontWeightTrait);
        double off = fabs(w - target) + fabs(trait(d, kCTFontWidthTrait)) * 10 + (is_italic(d) == italic ? 0 : 5);
        // Bold text must stand out, even if the family's nearest weight is its normal one.
        if (weight >= 600 && w < 0.25) off += 2;
        if (off < least) { least = off; best = m; }
    }
    if (!best) return NULL;
    CGAffineTransform slant = CGAffineTransformMake(1, 0, 0.2, 1, 0, 0);
    bool lean = italic && !is_italic((__bridge CTFontDescriptorRef)best);
    return CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)best, size, lean ? &slant : NULL);
}

/* Whether twice the size means twice the width. Not so for bitmaps and for fonts that adapt to their size. */
static bool grows_evenly(CTFontRef font) {
    if (CTFontGetSymbolicTraits(font) & kCTFontTraitColorGlyphs) return false;
    NSData *tracking = CFBridgingRelease(CTFontCopyTable(font, kCTFontTableTrak, 0));
    if (tracking.length > 0) return false;
    for (NSDictionary *axis in (NSArray *)CFBridgingRelease(CTFontCopyVariationAxes(font))) {
        if ([axis[(id)kCTFontVariationAxisIdentifierKey] unsignedIntValue] == 'opsz') return false;
    }
    return true;
}

static bool has_small_capitals(CTFontRef font) {
    for (NSDictionary *f in (NSArray *)CFBridgingRelease(CTFontCopyFeatures(font))) {
        if ([f[(id)kCTFontFeatureTypeIdentifierKey] intValue] == kLowerCaseType) return true;
    }
    return false;
}

@implementation FontChoice
@end

// A face: one member of a family, and the words shaped with it

@interface Face : NSObject {
@public
    book_Font _key;
    FontChoice *_choice;
    /* 0 if it grows evenly. */
    float _onlySize;
    CTFontRef _font;
    /* For small capitals that the font doesn't have. */
    CTFontRef _smaller;
    NSDictionary *_attributes, *_smallerAttributes;
    NSLocale *_locale;
    Shard _words[SHARDS];
    float _space;
    /* Each a font of a word, and the same at the size to draw. */
    NSMutableDictionary<NSString *, NSArray *> *_drawn;
    os_unfair_lock _drawnLock;
}
@end

@implementation Face

- (instancetype)initWithKey:(book_Font)key choice:(FontChoice *)choice size:(float)size {
    self = [super init];
    _key = key;
    _choice = choice;
    NSString *family = key.family == BOOK_FAMILY_MONO ? MONO : key.family == BOOK_FAMILY_SANS ? SANS : key.family == BOOK_FAMILY_SERIF || !choice.family.length ? SERIF : choice.family;
    double at = size > 0 ? size : EVEN_SIZE;
    _font = copy_member(family, key.weight, key.flags & BOOK_ITALIC, at);
    if (!_font) _font = copy_member(SERIF, key.weight, key.flags & BOOK_ITALIC, at);
    if (!_font) _font = CTFontCreateUIFontForLanguage(kCTFontUIFontUser, at, NULL);
    if (size == 0 && !grows_evenly(_font)) return nil;
    _onlySize = size;
    if (key.flags & BOOK_SMALL_CAPITALS) {
        CGAffineTransform m = CTFontGetMatrix(_font);
        if (has_small_capitals(_font)) {
            NSDictionary *more = @{ (id)kCTFontFeatureSettingsAttribute: @[@{ (id)kCTFontFeatureTypeIdentifierKey: @(kLowerCaseType), (id)kCTFontFeatureSelectorIdentifierKey: @(kLowerCaseSmallCapsSelector) }] };
            CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)more);
            CTFontRef small = CTFontCreateCopyWithAttributes(_font, at, &m, d);
            CFRelease(d);
            CFRelease(_font);
            _font = small;
        } else {
            _smaller = CTFontCreateCopyWithAttributes(_font, at * 0.8, &m, NULL);
        }
    }
    _locale = choice.language.length ? [NSLocale localeWithLocaleIdentifier:choice.language] : nil;
    _attributes = [self attributesOf:_font];
    if (_smaller) _smallerAttributes = [self attributesOf:_smaller];
    _drawn = [NSMutableDictionary new];
    _drawnLock = OS_UNFAIR_LOCK_INIT;
    const Word *space = [self word:(const uint8_t *)" " length:1];
    _space = space->advances[0];
    word_done(space);
    return self;
}

- (void)dealloc {
    table_clear(_words);
    if (_font) CFRelease(_font);
    if (_smaller) CFRelease(_smaller);
}

- (NSDictionary *)attributesOf:(CTFontRef)font {
    NSMutableDictionary *a = [@{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTLigatureAttributeName: @(_choice.ligatures ? 1 : 0) } mutableCopy];
    if (_choice.language.length) a[(id)kCTLanguageAttributeName] = _choice.language;
    // Lines run left to right, so the comma after a Hebrew word goes to its right.
    CTWritingDirection direction = kCTWritingDirectionLeftToRight;
    CTParagraphStyleRef style = CTParagraphStyleCreate(&(CTParagraphStyleSetting){ kCTParagraphStyleSpecifierBaseWritingDirection, sizeof direction, &direction }, 1);
    a[(id)kCTParagraphStyleAttributeName] = CFBridgingRelease(style);
    return a;
}

- (const Word *)word:(const uint8_t *)text length:(size_t)length {
    uint64_t hash = hash_of(text, length);
    const Word *known = table_find(_words, hash, text, length);
    if (known) return known;
    @autoreleasepool { return table_keep(_words, [self shape:text length:length hash:hash]); }
}

/* Asks CoreText for the glyphs of a word. */
- (Word *)shape:(const uint8_t *)text length:(size_t)length hash:(uint64_t)hash {
    // CoreText counts in UTF-16 units and the core in bytes. `from` leads back from one to the other.
    NSMutableAttributedString *string = [NSMutableAttributedString new];
    uint32_t *from = malloc((length * 3 + 1) * sizeof *from);
    size_t units = 0, size;
    bool simple = true;
    uint32_t change = _key.flags & (BOOK_ALL_CAPITALS | (_smaller ? BOOK_SMALL_CAPITALS : 0));
    if (!change && !memchr(text, 0xc2, length)) {
        NSString *all = [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding];
        for (size_t i = 0; i < length; i += size) {
            uint32_t c = scalar_at(text, i, &size);
            if (c >= 0x80) simple = false;
            from[units++] = (uint32_t)i;
            if (c >= 0x10000) from[units++] = (uint32_t)i;
        }
        [string appendAttributedString:[[NSAttributedString alloc] initWithString:all attributes:_attributes]];
    } else {
        for (size_t i = 0; i < length; i += size) {
            uint32_t c = scalar_at(text, i, &size);
            if (c == 0xad) continue;
            if (c >= 0x80) simple = false;
            NSString *one = [[NSString alloc] initWithBytes:text + i length:size encoding:NSUTF8StringEncoding];
            NSString *big = change ? [one uppercaseStringWithLocale:_locale] : one;
            bool small = _smaller && !(change & BOOK_ALL_CAPITALS) && ![big isEqualToString:one];
            for (NSUInteger k = 0; k < big.length; k++) from[units++] = (uint32_t)i;
            [string appendAttributedString:[[NSAttributedString alloc] initWithString:big attributes:small ? _smallerAttributes : _attributes]];
        }
    }
    from[units] = (uint32_t)length;

    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)string);
    NSArray *runs = (__bridge NSArray *)CTLineGetGlyphRuns(line);
    size_t glyphs = CTLineGetGlyphCount(line), run_count = runs.count;
    // One block of memory holds the word and all of its arrays, the most strictly aligned first.
    Word *w = calloc(1, sizeof *w + glyphs * (sizeof(CGPoint) + sizeof(uint32_t) + sizeof(CGGlyph)) + run_count * sizeof(WordRun) + length * (sizeof(float) + 2) + 1);
    CGPoint *positions = (CGPoint *)(w + 1);
    WordRun *kept = (WordRun *)(positions + glyphs);
    float *advances = (float *)(kept + run_count);
    uint32_t *sources = (uint32_t *)(advances + length);
    CGGlyph *ids = (CGGlyph *)(sources + glyphs);
    uint8_t *edges = (uint8_t *)(ids + glyphs), *copy = edges + length + 1;
    memcpy(copy, text, length);
    *w = (Word){ .hash = hash, .length = (uint32_t)length, .glyph_count = (uint32_t)glyphs, .run_count = (uint32_t)run_count, .divisible = true, .text = copy,
        .advances = advances, .edges = edges, .glyphs = ids, .positions = positions, .sources = sources, .runs = kept };

    CFIndex *indices = malloc((glyphs + 1) * sizeof *indices);
    CGSize *sizes = malloc((glyphs + 1) * sizeof *sizes);
    double *widths = calloc(units + 1, sizeof *widths);
    bool *starts = calloc(units + 1, sizeof *starts);
    size_t n = 0;
    for (size_t r = 0; r < run_count; r++) {
        CTRunRef run = (__bridge CTRunRef)runs[r];
        CFIndex count = CTRunGetGlyphCount(run);
        CTFontRef font = (__bridge CTFontRef)((__bridge NSDictionary *)CTRunGetAttributes(run))[(id)kCTFontAttributeName];
        kept[r] = (WordRun){ CFRetain(font), (uint32_t)(n + count) };
        if (_onlySize != 0 || (!CFEqual(font, _font) && !(_smaller && CFEqual(font, _smaller)) && !grows_evenly(font))) w->uneven = true;
        if (CTRunGetStatus(run) & kCTRunStatusRightToLeft) w->divisible = false;
        CTRunGetGlyphs(run, CFRangeMake(0, 0), ids + n);
        CTRunGetPositions(run, CFRangeMake(0, 0), positions + n);
        CTRunGetAdvances(run, CFRangeMake(0, 0), sizes + n);
        CTRunGetStringIndices(run, CFRangeMake(0, 0), indices + n);
        for (size_t end = n + count; n < end; n++) {
            size_t at = MIN((size_t)indices[n], units);
            widths[at] += sizes[n].width;
            starts[at] = true;
            sources[n] = from[at];
            edges[from[at]] = 1;
        }
    }
    edges[length] = 1;
    // A soft hyphen has no glyph. The word can be divided there if a glyph starts after it.
    for (size_t i = length; i-- > 0;) if (text[i] == 0xc2 && text[i + 1] == 0xad) edges[i] = edges[i + 2];

    // A glyph covers all characters up to the next one that has a glyph. They share its width evenly, and
    // accents and other joined characters get none of it.
    CFStringRef plain = (__bridge CFStringRef)string.string;
    for (size_t i = 0; i < units;) {
        size_t end = i + 1, parts = 1;
        while (end < units && !starts[end]) end++;
        if (!simple) {
            size_t first = CFStringGetRangeOfComposedCharactersAtIndex(plain, i).location;
            for (size_t k = i + 1; k < end; k++) if ((size_t)CFStringGetRangeOfComposedCharactersAtIndex(plain, k).location == k) parts++;
            for (size_t k = i; k < end; k++) {
                size_t start = k == i ? first : (size_t)CFStringGetRangeOfComposedCharactersAtIndex(plain, k).location;
                if (k == i || start == k) advances[from[start]] += widths[i] / parts;
            }
        } else {
            parts = end - i;
            for (size_t k = i; k < end; k++) advances[from[k]] += widths[i] / parts;
        }
        i = end;
    }
    free(indices); free(sizes); free(widths); free(starts); free(from);
    CFRelease(line);
    return w;
}

- (CTFontRef)drawn:(CTFontRef)font size:(double)size CF_RETURNS_NOT_RETAINED {
    NSString *key = [NSString stringWithFormat:@"%p %.4f", font, size];
    os_unfair_lock_lock(&_drawnLock);
    NSArray *pair = _drawn[key];
    os_unfair_lock_unlock(&_drawnLock);
    if (!pair) {
        CGAffineTransform m = CTFontGetMatrix(font);
        pair = @[(__bridge id)font, CFBridgingRelease(CTFontCreateCopyWithAttributes(font, size, &m, NULL))];
        os_unfair_lock_lock(&_drawnLock);
        if (_drawn.count > 64) [_drawn removeAllObjects];
        _drawn[key] = pair;
        os_unfair_lock_unlock(&_drawnLock);
    }
    return (CTFontRef)CFAutorelease(CFRetain((__bridge CTFontRef)pair[1]));
}

@end

@interface FontStore ()
- (Face *)unevenFace:(book_Font)font choice:(FontChoice *)choice;
@end

@implementation SizedFont {
@public
    FontStore *_store;
    FontChoice *_choice;
    book_Font _font;
    Face *_face, *_uneven;
}

- (double)scaleOf:(const Word *)word { return word->uneven ? 1 : _font.size / EVEN_SIZE; }

- (const Word *)word:(const uint8_t *)text length:(size_t)length {
    const Word *w = [_face word:text length:length];
    if (!w->uneven || _face->_onlySize != 0) return w;
    word_done(w);
    if (!_uneven) _uneven = [_store unevenFace:_font choice:_choice];
    return [_uneven word:text length:length];
}

- (double)faceScale { return _face->_onlySize != 0 ? 1 : _font.size / EVEN_SIZE; }

- (float)spaceWidth { return (float)(_face->_space * self.faceScale); }

- (book_Metrics)metrics {
    double scale = self.faceScale;
    return (book_Metrics){ (float)(CTFontGetAscent(_face->_font) * scale), (float)(CTFontGetDescent(_face->_font) * scale) };
}

- (CTFontRef)font { return _face->_onlySize != 0 ? _face->_font : [_face drawn:_face->_font size:_font.size]; }

- (CTFontRef)fontOf:(const Word *)word run:(uint32_t)run {
    CTFontRef font = word->runs[run].font;
    return word->uneven ? font : [_face drawn:font size:CTFontGetSize(font) * _font.size / EVEN_SIZE];
}

@end

@implementation FontStore {
    os_unfair_lock _lock;
    /* The most recently used is last. */
    NSMutableArray<Face *> *_faces;
    NSCache<NSString *, NSData *> *_divisions;
}

- (instancetype)init {
    self = [super init];
    _lock = OS_UNFAIR_LOCK_INIT;
    _faces = [NSMutableArray new];
    _divisions = [NSCache new];
    return self;
}

- (Face *)known:(book_Font)f choice:(FontChoice *)c size:(float)size {
    Face *found = nil;
    os_unfair_lock_lock(&_lock);
    for (NSUInteger i = _faces.count; i-- > 0 && !found;) {
        Face *k = _faces[i];
        if (k->_onlySize == size && k->_key.weight == f.weight && k->_key.family == f.family && k->_key.flags == f.flags && k->_choice.ligatures == c.ligatures
            && [k->_choice.family isEqualToString:c.family] && [k->_choice.language isEqualToString:c.language]) {
            found = k;
            [_faces removeObjectAtIndex:i];
            [_faces addObject:k];
        }
    }
    os_unfair_lock_unlock(&_lock);
    return found;
}

- (void)keep:(Face *)face {
    os_unfair_lock_lock(&_lock);
    [_faces addObject:face];
    NSUInteger uneven = 0;
    for (NSUInteger i = _faces.count; i-- > 0;) if (_faces[i]->_onlySize != 0 && ++uneven > UNEVEN_FACES) [_faces removeObjectAtIndex:i];
    os_unfair_lock_unlock(&_lock);
}

- (Face *)unevenFace:(book_Font)font choice:(FontChoice *)choice {
    Face *face = [self known:font choice:choice size:font.size];
    if (!face) {
        face = [[Face alloc] initWithKey:font choice:choice size:font.size];
        [self keep:face];
    }
    return face;
}

- (SizedFont *)font:(book_Font)font choice:(FontChoice *)choice {
    SizedFont *f = [SizedFont new];
    f->_store = self;
    f->_choice = choice;
    f->_font = font;
    f->_face = [self known:font choice:choice size:0] ?: [self known:font choice:choice size:font.size];
    if (!f->_face) {
        f->_face = [[Face alloc] initWithKey:font choice:choice size:0];
        if (f->_face) [self keep:f->_face]; else f->_face = [self unevenFace:font choice:choice];
    }
    return f;
}

- (void)hyphenate:(const uint8_t *)word length:(size_t)length language:(NSString *)language marks:(uint8_t *)marks {
    NSString *text = [[NSString alloc] initWithBytes:word length:length encoding:NSUTF8StringEncoding];
    if (!text) return;
    NSString *key = [NSString stringWithFormat:@"%@ %@", language, text];
    NSData *known = [_divisions objectForKey:key];
    if (!known) {
        NSMutableData *found = [NSMutableData dataWithLength:length];
        CFLocaleRef locale = (__bridge CFLocaleRef)[NSLocale localeWithLocaleIdentifier:language];
        if (CFStringIsHyphenationAvailableForLocale(locale)) {
            uint8_t *bytes = found.mutableBytes;
            CFIndex units = text.length, at = units;
            while ((at = CFStringGetHyphenationLocationBeforeIndex((__bridge CFStringRef)text, at, CFRangeMake(0, units), 0, locale, NULL)) > 0) {
                bytes[[[text substringToIndex:at] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]] = 1;
            }
        }
        known = found;
        [_divisions setObject:known forKey:key];
    }
    memcpy(marks, known.bytes, length);
}

- (void)forget {
    os_unfair_lock_lock(&_lock);
    [_faces removeAllObjects];
    os_unfair_lock_unlock(&_lock);
}

@end
