#import "library.h"
#import <pthread.h>

enum { MAX_RESULTS = 1000, MAX_SPANS = 64, SNIPPET = 60 };

/* What every section is laid out for. */
@interface Job : NSObject { @public uint64_t _number; NSData *_settings; float _width, _height; BOOL _scroll; float _top, _left; }
@end
@implementation Job
@end

/* One file of the reading order, opened when it is first needed and then kept. */
@interface Section : NSObject {
@public
    /* Held while the text's handle is used, because the core lets one thread at a time do so. */
    pthread_mutex_t _lock;
    BookText *_text;
    uint64_t _handle, _laidOut;
    NSData *_utf8;
    NSDictionary *_model;
    book_cabi_LayoutInfo _info;
    /* Highlights and bookmarks found in the text, for one version of the marks. */
    NSArray<NSDictionary *> *_marks;
    uint32_t _marksVersion;
}
@end
@implementation Section
- (instancetype)init { self = [super init]; pthread_mutex_init(&_lock, NULL); return self; }
- (void)dealloc { book_text_close(_text); pthread_mutex_destroy(&_lock); }
@end

/* A part of the screen that shows one page. In scroll mode a section is one long page. */
typedef struct { uint64_t section, page; double top, height; } Shown;
typedef struct { uint32_t start, end; } FoundRange;

static uint32_t bytes_in(NSString *text, NSRange range) { return (uint32_t)[[text substringWithRange:range] lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; }

@interface Reader : NSObject {
@public
    Library *_library;
    NSString *_id;
    BookFonts *_fonts;
    BookFile *_file;
    NSDictionary *_info;
    NSUInteger _count;
    /* How far into the book each section starts, and then where the last one ends. Read from the core once,
       because a section that the background opens while the core is asked gets BOOK_BUSY and stays closed. */
    NSData *_starts;
    void (*_changed)(void *);
    void *_context;
    // Shared with the background, under @synchronized (self).
    NSMutableArray *_sections;
    NSData *_pageCounts;
    NSMutableArray<NSDictionary *> *_results;
    uint64_t _search;
    BOOL _searching;
    _Atomic BOOL _closed;
    _Atomic uint64_t _latest;
    // For the reader's own thread.
    Job *_job;
    uint64_t _section, _page;
    uint32_t _place;
    double _y;
    NSMutableArray<NSArray *> *_back;
    uint64_t _selected;
    uint32_t _start, _end, _anchorStart, _anchorEnd;
    int32_t _unit;
    NSMutableDictionary *_marks;
    uint32_t _marksVersion;
    BOOL _marksFrozen, _savePending;
    int32_t _hit;
    NSDictionary *_hitItem;
}
@end

@implementation Reader

- (void)dealloc { book_file_close(_file); }

- (void)tell { @synchronized (self) { if (!_closed && _changed) _changed(_context); } }

// Sections

- (BOOL)linear:(uint64_t)i { return [_info[@"sections"][i][@"linear"] boolValue]; }

/* A section of the book, or nil if its file is missing or damaged. */
- (Section *)section:(uint64_t)i {
    if (i >= _count) return nil;
    @synchronized (self) { if (_sections[i] != NSNull.null) return ((Section *)_sections[i])->_text ? _sections[i] : nil; }
    Section *s = [Section new];
    if (book_text_open(_file, _fonts, i, &s->_text) == BOOK_OK) {
        uint64_t handle = s->_handle = book_text_handle(s->_text);
        s->_utf8 = book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_chapter_text(handle, out, n, need); });
        NSData *json = book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_chapter_model(handle, out, n, need); });
        s->_model = json ? [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL] : nil;
    }
    @synchronized (self) {
        if (_sections[i] == NSNull.null) _sections[i] = s;
        s = _sections[i];
    }
    return s->_text ? s : nil;
}

- (BOOL)layOut:(Section *)s for:(Job *)job {
    if (!s || !job) return NO;
    pthread_mutex_lock(&s->_lock);
    // The background may come late with an older job.
    if (s->_laidOut < job->_number && book_text_layout(s->_text, job->_settings.bytes, job->_settings.length, job->_width, job->_height, &s->_info) == BOOK_OK) s->_laidOut = job->_number;
    BOOL done = s->_laidOut >= job->_number;
    pthread_mutex_unlock(&s->_lock);
    return done;
}

/* The section, laid out for the screen. */
- (Section *)ready:(uint64_t)i {
    Section *s = [self section:i];
    return [self layOut:s for:_job] ? s : nil;
}

- (uint64_t)pagesOf:(Section *)s for:(Job *)job {
    return job->_scroll ? (uint64_t)MAX(ceil(s->_info.height / MAX(job->_height, 1)), 1) : s->_info.pages;
}

/* The next section in reading order that can be shown, or -1. */
- (int64_t)after:(int64_t)i step:(int)step {
    for (i += step; i >= 0 && i < (int64_t)_count; i += step) if ([self linear:i] && [self ready:i]) return i;
    return -1;
}

- (void)countPages {
    Job *job = _job;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (self->_latest != job->_number || self->_closed) return;
        NSMutableData *counts = [NSMutableData dataWithLength:self->_count * sizeof(uint64_t)];
        uint64_t *pages = counts.mutableBytes;
        dispatch_apply(self->_count, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^(size_t i) {
            @autoreleasepool {
                if (self->_latest != job->_number || self->_closed || ![self linear:i]) return;
                Section *s = [self section:i];
                if ([self layOut:s for:job]) pages[i] = [self pagesOf:s for:job];
            }
        });
        @synchronized (self) {
            if (self->_latest != job->_number) return;
            self->_pageCounts = counts;
        }
        [self tell];
    });
}

// Places

/* Call with the section locked. */
- (NSData *)boxes:(Section *)s page:(uint64_t)page start:(uint32_t)start end:(uint32_t)end {
    return book_fetch(sizeof(book_Box), ^(void *out, size_t n, uint64_t *need) { return book_range_boxes(s->_handle, page, start, end, out, n, need); });
}

- (double)topOf:(uint32_t)offset in:(Section *)s {
    if (!offset) return 0;
    pthread_mutex_lock(&s->_lock);
    NSData *boxes = [self boxes:s page:0 start:offset end:offset + 1];
    pthread_mutex_unlock(&s->_lock);
    return boxes.length ? MAX(((const book_Box *)boxes.bytes)->y - _job->_top, 0) : 0;
}

- (BOOL)place:(uint64_t)section at:(uint32_t)offset {
    Section *s = [self ready:section];
    if (!s) return NO;
    _section = section;
    _place = (uint32_t)MIN(offset, s->_utf8.length);
    _page = 0;
    _y = 0;
    if (_job->_scroll) {
        _y = [self topOf:_place in:s];
        [self settle];
    } else {
        pthread_mutex_lock(&s->_lock);
        book_page_of(s->_handle, _place, &_page);
        pthread_mutex_unlock(&s->_lock);
    }
    return YES;
}

/* Moves up into earlier sections while the place is above its own. */
- (void)climb {
    while (_y < 0) {
        int64_t before = [self after:_section step:-1];
        if (before < 0) { _y = 0; break; }
        _section = before;
        _y += [self ready:before]->_info.height;
    }
}

/* Brings a scrolled place back into its section, and stops at the ends of the book. */
- (void)settle {
    if (![self ready:_section]) return;
    [self climb];
    Section *s = [self ready:_section];
    while (_y >= s->_info.height) {
        int64_t next = [self after:_section step:1];
        if (next < 0) break;
        _y -= s->_info.height;
        _section = next;
        s = [self ready:next];
    }
    // The last screen of the book is a full one.
    double left = s->_info.height - _y;
    int64_t i = _section;
    while (left < _job->_height && (i = [self after:i step:1]) >= 0) left += [self ready:i]->_info.height;
    if (left < _job->_height) { _y -= _job->_height - left; [self climb]; }
}

/* Takes the first text on the screen as the place, after moving. */
- (void)takePlace {
    Section *s = [self ready:_section];
    if (!s) return;
    pthread_mutex_lock(&s->_lock);
    if (_job->_scroll) book_offset_at(s->_handle, 0, _job->_left, (float)(_y + _job->_top), &_place);
    else book_page_start(s->_handle, _page, &_place);
    pthread_mutex_unlock(&s->_lock);
    [self moved];
}

- (void)moved {
    _hit = BOOK_HIT_NOTHING;
    if (_savePending) return;
    _savePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self->_savePending && !self->_closed) [self savePlace];
    });
}

- (BOOL)go:(uint64_t)section at:(uint32_t)offset {
    uint64_t was = _section, page = _page;
    double y = _y;
    NSArray *here = @[@(_section), @(_place)];
    if (![self place:section at:offset]) return NO;
    BOOL changed = was != _section || page != _page || fabs(y - _y) > 0.5;
    if (changed && ![_back.lastObject isEqual:here]) [_back addObject:here];
    if (_back.count > 100) [_back removeObjectAtIndex:0];
    [self moved];
    return changed;
}

/* In page mode, the page "ahead" of the one shown. */
- (BOOL)shown:(int32_t)ahead out:(Shown *)out {
    if (![self ready:_section]) return NO;
    int64_t section = _section, page = (int64_t)_page + ahead;
    while (page < 0) {
        section = [self after:section step:-1];
        if (section < 0) return NO;
        page += [self ready:section]->_info.pages;
    }
    while (page >= (int64_t)[self ready:section]->_info.pages) {
        page -= [self ready:section]->_info.pages;
        section = [self after:section step:1];
        if (section < 0) return NO;
    }
    *out = (Shown){ section, page, 0, _job->_height };
    return YES;
}

- (BOOL)scroll:(double)down {
    if (!_job || !_job->_scroll) return NO;
    uint64_t section = _section;
    double y = _y;
    _y += down;
    [self settle];
    if (section == _section && y == _y) return NO;
    [self takePlace];
    return YES;
}

- (BOOL)turn:(int32_t)pages {
    if (!_job) return NO;
    if (_job->_scroll) return [self scroll:pages * MAX(_job->_height - _job->_top - 40, _job->_height / 2)];
    BOOL moved = NO;
    for (; pages; pages += pages > 0 ? -1 : 1) {
        Shown next;
        if (![self shown:pages > 0 ? 1 : -1 out:&next]) break;
        _section = next.section;
        _page = next.page;
        moved = YES;
    }
    if (moved) [self takePlace];
    return moved;
}

/* Everything on the screen, from the top. */
- (int)onScreen:(Shown *)out {
    if (!_job || ![self ready:_section]) return 0;
    if (!_job->_scroll) { out[0] = (Shown){ _section, _page, 0, _job->_height }; return 1; }
    int n = 0;
    double top = -_y;
    for (int64_t i = _section; i >= 0 && top < _job->_height && n < MAX_SPANS; i = [self after:i step:1]) {
        double height = [self ready:i]->_info.height;
        out[n++] = (Shown){ i, 0, top, height };
        top += height;
    }
    return n;
}

- (BOOL)at:(float)y out:(Shown *)out {
    Shown all[MAX_SPANS];
    int n = [self onScreen:all];
    for (int i = 0; i < n; i++) if (y < all[i].top + all[i].height || i == n - 1) { *out = all[i]; return YES; }
    return NO;
}

/* The part of the first section that can be seen. */
- (void)visible:(uint32_t *)start end:(uint32_t *)end {
    *start = *end = _place;
    Section *s = [self ready:_section];
    if (!s) return;
    pthread_mutex_lock(&s->_lock);
    if (_job->_scroll) {
        *end = (uint32_t)s->_utf8.length;
        if (_y + _job->_height < s->_info.height) book_offset_at(s->_handle, 0, 1e5f, (float)(_y + _job->_height), end);
    } else {
        book_page_start(s->_handle, _page, start);
        if (_page + 1 >= s->_info.pages || book_page_start(s->_handle, _page + 1, end) != BOOK_OK) *end = (uint32_t)s->_utf8.length;
    }
    pthread_mutex_unlock(&s->_lock);
}

- (double)progress:(uint64_t)section at:(uint32_t)offset {
    Section *s = [self section:section];
    const double *starts = _starts.bytes;
    double part = s && s->_utf8.length ? MIN((double)offset / s->_utf8.length, 1) : 0;
    return starts[section] + (starts[section + 1] - starts[section]) * part;
}

- (double)progress {
    Section *s = [self ready:_section];
    if (!s) return 0;
    BOOL last = _job->_scroll ? _y + _job->_height >= s->_info.height - 1 : _page + 1 >= s->_info.pages;
    return last && [self after:_section step:1] < 0 ? 1 : [self progress:_section at:_place];
}

// Text

- (NSString *)text:(Section *)s from:(uint32_t)start to:(uint32_t)end {
    end = (uint32_t)MIN(end, s->_utf8.length);
    if (start >= end) return @"";
    return book_string((const uint8_t *)s->_utf8.bytes + start, end - start);
}

- (void)paragraph:(Section *)s at:(uint32_t)offset start:(uint32_t *)start end:(uint32_t *)end {
    const uint8_t *text = s->_utf8.bytes;
    uint32_t n = (uint32_t)s->_utf8.length, a = MIN(offset, n), b = a;
    while (a > 0 && text[a - 1] != '\n') a--;
    while (b < n && text[b] != '\n') b++;
    *start = a;
    *end = b;
}

- (void)word:(Section *)s at:(uint32_t)offset start:(uint32_t *)start end:(uint32_t *)end {
    uint32_t a, b;
    [self paragraph:s at:offset start:&a end:&b];
    offset = MIN(offset, b);
    *start = *end = offset;
    NSString *line = [self text:s from:a to:b];
    if (!line.length) return;
    NSUInteger at = [self text:s from:a to:offset].length;
    CFStringTokenizerRef words = CFStringTokenizerCreate(NULL, (__bridge CFStringRef)line, CFRangeMake(0, line.length), kCFStringTokenizerUnitWord, NULL);
    // A point in the right half of a word's last letter is nearest to the word's end.
    for (NSUInteger back = 0; back < 2; back++) {
        if (at < back || at - back >= line.length || CFStringTokenizerGoToTokenAtIndex(words, at - back) == kCFStringTokenizerTokenNone) continue;
        CFRange r = CFStringTokenizerGetCurrentTokenRange(words);
        *start = a + bytes_in(line, NSMakeRange(0, r.location));
        *end = *start + bytes_in(line, NSMakeRange(r.location, r.length));
        break;
    }
    CFRelease(words);
}

- (void)unit:(Section *)s at:(uint32_t)offset start:(uint32_t *)start end:(uint32_t *)end {
    if (_unit == BOOK_BY_WORD) [self word:s at:offset start:start end:end];
    else if (_unit == BOOK_BY_PARAGRAPH) [self paragraph:s at:offset start:start end:end];
    else *start = *end = offset;
}

- (uint32_t)offset:(Shown)at x:(float)x y:(float)y {
    Section *s = [self ready:at.section];
    uint32_t offset = 0;
    pthread_mutex_lock(&s->_lock);
    book_offset_at(s->_handle, at.page, x, (float)(y - at.top), &offset);
    pthread_mutex_unlock(&s->_lock);
    return offset;
}

- (uint32_t)offset:(NSString *)fragment in:(Section *)s {
    uint32_t offset = 0;
    if (!s || !fragment.length) return 0;
    NSData *name = [fragment dataUsingEncoding:NSUTF8StringEncoding];
    pthread_mutex_lock(&s->_lock);
    book_chapter_anchor(s->_handle, name.bytes, name.length, &offset);
    pthread_mutex_unlock(&s->_lock);
    return offset;
}

/* The line of the table of contents a place is under, or -1. */
- (int32_t)entry:(uint64_t)section at:(uint32_t)offset {
    int32_t found = -1;
    int64_t nearest = -1;
    NSArray *contents = _info[@"contents"];
    for (NSUInteger i = 0; i < contents.count; i++) {
        int64_t there = [contents[i][@"section"] longLongValue];
        if (there < nearest || there < 0 || there > (int64_t)section) continue;
        if (there == (int64_t)section && [self offset:contents[i][@"fragment"] in:[self section:section]] > offset) continue;
        nearest = there;
        found = (int32_t)i;
    }
    return found;
}

- (NSString *)titleOf:(uint64_t)section at:(uint32_t)offset {
    int32_t i = [self entry:section at:offset];
    return i < 0 ? @"" : _info[@"contents"][i][@"title"];
}

- (int64_t)sectionNamed:(NSString *)path {
    NSArray *sections = _info[@"sections"];
    for (NSUInteger i = 0; i < sections.count; i++) if ([sections[i][@"path"] isEqual:path]) return i;
    return -1;
}

// Marks

- (int64_t)sectionOf:(NSDictionary *)anchor {
    int64_t named = [self sectionNamed:anchor[@"path"]], numbered = [anchor[@"section"] longLongValue];
    return named >= 0 ? named : numbered < (int64_t)_count ? numbered : -1;
}

- (FoundRange)find:(NSDictionary *)anchor in:(Section *)s {
    NSData *json = [NSJSONSerialization dataWithJSONObject:anchor options:0 error:NULL];
    book_cabi_FoundPlace place = { 0 };
    pthread_mutex_lock(&s->_lock);
    book_anchor_find(s->_handle, json.bytes, json.length, &place);
    pthread_mutex_unlock(&s->_lock);
    return (FoundRange){ place.start, place.end };
}

- (NSDictionary *)anchor:(Section *)s from:(uint32_t)start to:(uint32_t)end {
    pthread_mutex_lock(&s->_lock);
    NSData *json = book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_anchor_make(s->_handle, start, end, out, n, need); });
    pthread_mutex_unlock(&s->_lock);
    return [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
}

/* The marks of a section with where they are now: mark, kind, start and end. */
- (NSArray<NSDictionary *> *)marksOf:(uint64_t)section {
    Section *s = [self section:section];
    if (!s) return @[];
    if (s->_marks && s->_marksVersion == _marksVersion) return s->_marks;
    NSMutableArray *found = [NSMutableArray new];
    for (NSString *kind in @[@"highlights", @"bookmarks"]) for (NSDictionary *m in _marks[kind]) {
        if ([m[@"deleted"] boolValue] || [self sectionOf:m[@"anchor"]] != (int64_t)section) continue;
        FoundRange r = [self find:m[@"anchor"] in:s];
        [found addObject:@{ @"mark": m, @"kind": kind, @"start": @(r.start), @"end": @(r.end) }];
    }
    [found sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES]]];
    s->_marks = found;
    s->_marksVersion = _marksVersion;
    return found;
}

- (NSMutableDictionary *)mark:(NSString *)id {
    for (NSString *kind in @[@"highlights", @"bookmarks"]) for (NSMutableDictionary *m in _marks[kind]) if ([m[@"id"] isEqual:id]) return m;
    return nil;
}

- (void)marksChanged {
    _marksVersion++;
    if (!_marksFrozen) [_library saveMarks:_marks book:_id];
}

- (NSMutableDictionary *)addMark:(NSString *)kind in:(uint64_t)section from:(uint32_t)start to:(uint32_t)end {
    NSString *id = [[NSUUID.UUID.UUIDString stringByReplacingOccurrencesOfString:@"-" withString:@""] lowercaseString];
    NSNumber *now = @(book_now());
    NSMutableDictionary *m = [@{ @"id": id, @"anchor": [self anchor:[self section:section] from:start to:end], @"created": now, @"updated": now, @"deleted": @NO } mutableCopy];
    [_marks[kind] addObject:m];
    return m;
}

- (NSArray *)bookmarksHere {
    uint32_t start, end;
    [self visible:&start end:&end];
    NSMutableArray *here = [NSMutableArray new];
    for (NSDictionary *m in [self marksOf:_section]) {
        uint32_t at = [m[@"start"] unsignedIntValue];
        if ([m[@"kind"] isEqual:@"bookmarks"] && at >= start && (at < end || at == start)) [here addObject:m[@"mark"]];
    }
    return here;
}

- (void)savePlace {
    if (!_savePending && _marks[@"position"]) {
        [_library read:_id progress:[_marks[@"position"][@"progress"] doubleValue]];
        return;
    }
    _savePending = NO;
    Section *s = [self section:_section];
    if (!s || !_job) return;
    double progress = [self progress];
    _marks[@"position"] = @{ @"anchor": [self anchor:s from:_place to:_place], @"progress": @(progress), @"updated": @(book_now()), @"device": @"" };
    if (!_marksFrozen) [_library saveMarks:_marks book:_id];
    [_library read:_id progress:progress];
}

// Drawing

/* A small dot after a highlight that has a note. */
- (void)drawNoteSign:(NSDictionary *)m in:(Section *)s page:(uint64_t)page context:(CGContextRef)c {
    uint32_t start = [m[@"start"] unsignedIntValue], end = [m[@"end"] unsignedIntValue];
    if (start >= end) return;
    uint64_t last = 0;
    pthread_mutex_lock(&s->_lock);
    NSData *all = [self boxes:s page:page start:start end:end];
    book_page_of(s->_handle, end - 1, &last);
    pthread_mutex_unlock(&s->_lock);
    book_cabi_Palette palette;
    if (!all.length || last != page || book_settings_palette(_job->_settings.bytes, _job->_settings.length, &palette) != BOOK_OK) return;
    const book_Box *b = (const book_Box *)all.bytes + all.length / sizeof(book_Box) - 1;
    CGContextSetRGBFillColor(c, (palette.link >> 16 & 255) / 255.0, (palette.link >> 8 & 255) / 255.0, (palette.link & 255) / 255.0, 1);
    CGContextFillEllipseInRect(c, CGRectMake(b->x + b->width - 1, b->y, 5, 5));
}

- (int32_t)draw:(int32_t)ahead in:(CGContextRef)c {
    if (!_job) return BOOK_NOT_LAID_OUT;
    Shown all[MAX_SPANS];
    int n = _job->_scroll ? (ahead ? 0 : [self onScreen:all]) : [self shown:ahead out:&all[0]];
    if (!n) return BOOK_OUT_OF_RANGE;
    int32_t code = BOOK_OK;
    for (int i = 0; i < n && code == BOOK_OK; i++) {
        Section *s = [self ready:all[i].section];
        NSArray *marks = [self marksOf:all[i].section];
        BookMark drawn[marks.count + 1];
        size_t count = 0;
        for (NSDictionary *m in marks) if ([m[@"kind"] isEqual:@"highlights"]) drawn[count++] = (BookMark){ [m[@"start"] unsignedIntValue], [m[@"end"] unsignedIntValue], [m[@"mark"][@"color"] intValue] };
        if (_start < _end && _selected == all[i].section) drawn[count++] = (BookMark){ _start, _end, BOOK_MARK_SELECTION };
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 0, all[i].top);
        // The last section also paints what is left of the screen below it.
        double low = MAX(0, -all[i].top), high = i == n - 1 ? _job->_height - all[i].top : all[i].height;
        CGContextClipToRect(c, CGRectMake(0, low, _job->_width, high - low));
        pthread_mutex_lock(&s->_lock);
        code = book_text_draw(s->_text, all[i].page, drawn, count, c);
        pthread_mutex_unlock(&s->_lock);
        for (NSDictionary *m in marks) if ([m[@"mark"][@"note"] length]) [self drawNoteSign:m in:s page:all[i].page context:c];
        CGContextRestoreGState(c);
    }
    return code;
}

// What is at a point

- (int32_t)hitX:(float)x y:(float)y box:(book_Box *)box {
    _hit = BOOK_HIT_NOTHING;
    _hitItem = nil;
    *box = (book_Box){ 0 };
    Shown at;
    if (![self at:y out:&at]) return _hit;
    Section *s = [self ready:at.section];
    float inside = (float)(y - at.top);
    // Note numbers are small, so a near miss of a link counts.
    BOOL (^covers)(uint32_t, uint32_t, float) = ^BOOL(uint32_t start, uint32_t end, float least) {
        pthread_mutex_lock(&s->_lock);
        NSData *boxes = [self boxes:s page:at.page start:start end:end];
        pthread_mutex_unlock(&s->_lock);
        const book_Box *b = boxes.bytes;
        for (size_t i = 0; i < boxes.length / sizeof *b; i++) {
            float slack = MAX((least - b[i].width) / 2, 0);
            if (x >= b[i].x - slack && x <= b[i].x + b[i].width + slack && inside >= b[i].y && inside <= b[i].y + b[i].height) {
                *box = (book_Box){ b[i].x, (float)(b[i].y + at.top), b[i].width, b[i].height };
                return YES;
            }
        }
        return NO;
    };
    uint32_t offset = [self offset:at x:x y:y];
    for (NSDictionary *l in s->_model[@"links"]) {
        uint32_t start = [l[@"start"] unsignedIntValue], end = [l[@"end"] unsignedIntValue];
        if (offset + 12 < start || offset > end + 12 || !covers(start, end, 24)) continue;
        _hitItem = @{ @"link": l };
        return _hit = [l[@"url"] length] ? BOOK_HIT_WEB : [l[@"note"] boolValue] ? BOOK_HIT_NOTE : BOOK_HIT_LINK;
    }
    for (NSDictionary *m in [self marksOf:at.section]) {
        if (![m[@"kind"] isEqual:@"highlights"] || !covers([m[@"start"] unsignedIntValue], [m[@"end"] unsignedIntValue], 0)) continue;
        _hitItem = m[@"mark"];
        return _hit = BOOK_HIT_HIGHLIGHT;
    }
    for (NSDictionary *p in s->_model[@"pictures"]) {
        uint32_t start = [p[@"at"] unsignedIntValue];
        if (!covers(start, start + 1, 0)) continue;
        _hitItem = p;
        return _hit = BOOK_HIT_PICTURE;
    }
    return _hit;
}

- (NSString *)hitText {
    if (_hit == BOOK_HIT_WEB) return _hitItem[@"link"][@"url"];
    if (_hit == BOOK_HIT_PICTURE) return _hitItem[@"alt"];
    if (_hit == BOOK_HIT_HIGHLIGHT) return _hitItem[@"id"];
    if (_hit != BOOK_HIT_NOTE) return @"";
    NSDictionary *l = _hitItem[@"link"];
    int64_t there = [self sectionNamed:l[@"path"]];
    Section *s = there < 0 ? nil : [self section:there];
    if (!s) return @"";
    NSData *name = [l[@"fragment"] dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t start = 0, end = 0;
    pthread_mutex_lock(&s->_lock);
    book_chapter_note(s->_handle, name.bytes, name.length, &start, &end);
    pthread_mutex_unlock(&s->_lock);
    // The arrow back to the text is of no use in a popover.
    NSMutableCharacterSet *ends = [NSCharacterSet.whitespaceAndNewlineCharacterSet mutableCopy];
    [ends addCharactersInString:@"\u21A9\u21B5\u2191\uFE0E\uFE0F"];
    return [[self text:s from:start to:end] stringByTrimmingCharactersInSet:ends];
}

// Searching

- (NSArray *)find:(NSString *)query section:(uint64_t)i {
    Section *s = [self section:i];
    NSMutableArray *found = [NSMutableArray new];
    if (!s) return found;
    NSString *text = book_string(s->_utf8.bytes, s->_utf8.length);
    NSUInteger from = 0, counted = 0;
    uint32_t bytes = 0;
    while (found.count < MAX_RESULTS && !_closed) {
        NSRange r = [text rangeOfString:query options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch range:NSMakeRange(from, text.length - from) locale:NSLocale.currentLocale];
        if (r.location == NSNotFound || !r.length) break;
        bytes += bytes_in(text, NSMakeRange(counted, r.location - counted));
        counted = r.location;
        from = NSMaxRange(r);
        NSUInteger low = r.location > SNIPPET ? r.location - SNIPPET : 0, high = MIN(from + SNIPPET, text.length);
        if (low) low = [text rangeOfComposedCharacterSequenceAtIndex:low].location;
        if (high < text.length) high = [text rangeOfComposedCharacterSequenceAtIndex:high].location;
        // A snippet stays in its paragraph.
        NSString *before = [[text substringWithRange:NSMakeRange(low, r.location - low)] componentsSeparatedByString:@"\n"].lastObject;
        NSString *after = high > from ? [[text substringWithRange:NSMakeRange(from, high - from)] componentsSeparatedByString:@"\n"].firstObject : @"";
        [found addObject:@{ @"section": @(i), @"start": @(bytes), @"end": @(bytes + bytes_in(text, r)), @"before": before, @"match": [text substringWithRange:r], @"after": after, @"title": [self titleOf:i at:bytes] }];
    }
    return found;
}

- (void)search:(NSString *)query {
    uint64_t number;
    @synchronized (self) {
        number = ++_search;
        _results = [NSMutableArray new];
        _searching = query.length > 0;
    }
    if (!query.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CFAbsoluteTime told = 0;
        for (uint64_t i = 0; i < self->_count; i++) @autoreleasepool {
            NSArray *found = [self find:query section:i];
            @synchronized (self) {
                if (self->_search != number || self->_closed) return;
                [self->_results addObjectsFromArray:[found subarrayWithRange:NSMakeRange(0, MIN(found.count, MAX_RESULTS - self->_results.count))]];
                if (self->_results.count >= MAX_RESULTS) break;
            }
            if (found.count && CFAbsoluteTimeGetCurrent() - told > 0.1) { told = CFAbsoluteTimeGetCurrent(); [self tell]; }
        }
        @synchronized (self) { if (self->_search != number) return; self->_searching = NO; }
        [self tell];
    });
}

@end

// The C interface

static Reader *R(BookReader *r) { return (__bridge Reader *)r; }

int32_t book_reader_open(BookLibrary *library, BookFonts *fonts, const uint8_t *id, size_t length, void (*changed)(void *context), void *context, BookReader **reader) {
    *reader = NULL;
    @autoreleasepool {
        Reader *r = [Reader new];
        r->_library = (__bridge Library *)library;
        r->_fonts = fonts;
        r->_id = book_string(id, length);
        r->_changed = changed;
        r->_context = context;
        NSData *bytes = [NSData dataWithContentsOfURL:[r->_library bookFile:r->_id] options:NSDataReadingMappedIfSafe error:NULL];
        if (!bytes) return BOOK_CANNOT_READ;
        int32_t code = book_file_open(bytes.bytes, bytes.length, &r->_file);
        if (code != BOOK_OK) return code;
        uint64_t book = book_file_handle(r->_file);
        r->_info = [NSJSONSerialization JSONObjectWithData:book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_info(book, out, n, need); }) options:0 error:NULL];
        if (r->_id.length == 64 && ![r->_info[@"identity"][@"hash"] isEqual:r->_id]) return BOOK_DAMAGED;
        r->_count = [r->_info[@"sections"] count];
        NSMutableData *starts = [NSMutableData dataWithLength:(r->_count + 1) * sizeof(double)];
        double *from = starts.mutableBytes;
        for (NSUInteger i = 0; i < r->_count; i++) from[i] = book_progress(book, i, 0);
        if (r->_count) from[r->_count] = book_progress(book, r->_count - 1, 1);
        r->_starts = starts;
        r->_sections = [NSMutableArray new];
        for (NSUInteger i = 0; i < r->_count; i++) [r->_sections addObject:NSNull.null];
        r->_back = [NSMutableArray new];
        r->_results = [NSMutableArray new];
        r->_marks = [r->_library marks:r->_id frozen:&r->_marksFrozen] ?: [@{ @"version": @1, @"book": r->_info[@"identity"], @"bookmarks": [NSMutableArray new], @"highlights": [NSMutableArray new] } mutableCopy];
        NSDictionary *anchor = r->_marks[@"position"][@"anchor"];
        int64_t section = anchor ? [r sectionOf:anchor] : -1;
        Section *s = section >= 0 ? [r section:section] : nil;
        if (s) {
            r->_section = section;
            r->_place = [r find:anchor in:s].start;
        }
        for (NSUInteger i = 0; !s && i < r->_count; i++) if ([r linear:i] && (s = [r section:i])) r->_section = i;
        if (!s) return BOOK_DAMAGED;
        *reader = (BookReader *)CFBridgingRetain(r);
        return BOOK_OK;
    }
}

void book_reader_save(BookReader *reader) { @autoreleasepool { [R(reader) savePlace]; } }

void book_reader_close(BookReader *reader) {
    if (!reader) return;
    @autoreleasepool {
        Reader *r = R(reader);
        [r savePlace];
        @synchronized (r) { r->_closed = YES; r->_search++; r->_latest++; }
        CFRelease(reader);
    }
}

int32_t book_reader_layout(BookReader *reader, const uint8_t *settings, size_t length, float width, float height) {
    @autoreleasepool {
        Reader *r = R(reader);
        uint64_t needed;
        int32_t code = book_settings_tidy(settings, length, NULL, 0, &needed);
        if (code != BOOK_OK) return code;
        Job *job = [Job new];
        job->_settings = book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_settings_tidy(settings, length, out, n, need); });
        NSDictionary *s = [NSJSONSerialization JSONObjectWithData:job->_settings options:0 error:NULL];
        job->_width = width;
        job->_height = height;
        job->_scroll = [s[@"flow"] isEqual:@"scroll"];
        job->_top = [s[@"margin_top"] floatValue];
        job->_left = [s[@"margin_left"] floatValue];
        @synchronized (r) { job->_number = ++r->_latest; r->_pageCounts = nil; }
        r->_job = job;
        BOOL placed = [r place:r->_section at:r->_place];
        [r countPages];
        return placed ? BOOK_OK : BOOK_DAMAGED;
    }
}

void book_reader_state(BookReader *reader, BookState *state) {
    @autoreleasepool {
        Reader *r = R(reader);
        *state = (BookState){ .section = r->_section, .entry = -1, .selection_section = (uint32_t)r->_selected, .selection_start = r->_start, .selection_end = r->_end, .can_go_back = r->_back.count > 0, .marks_version = r->_marksVersion };
        NSData *counts;
        @synchronized (r) { counts = r->_pageCounts; state->searching = r->_searching; state->results = (uint32_t)r->_results.count; }
        Section *s = r->_job ? [r ready:r->_section] : nil;
        if (!s) return;
        state->pages = [r pagesOf:s for:r->_job];
        state->page = r->_job->_scroll ? MIN((uint64_t)((r->_y + r->_job->_height / 2) / MAX(r->_job->_height, 1)), state->pages - 1) : r->_page;
        const uint64_t *n = counts.bytes;
        if (n && [r linear:r->_section]) {
            for (NSUInteger i = 0; i < r->_count; i++) { state->book_pages += n[i]; if (i < r->_section) state->book_page += n[i]; }
            state->book_page += state->page + 1;
        }
        state->progress = [r progress];
        [r visible:&state->start end:&state->end];
        state->entry = [r entry:r->_section at:state->end > state->start ? state->end - 1 : state->start];
        state->bookmarked = [r bookmarksHere].count > 0;
    }
}

int32_t book_reader_contents(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool { return book_give_json(R(reader)->_info[@"contents"], out, length, needed); }
}

int32_t book_reader_turn(BookReader *reader, int32_t pages) { @autoreleasepool { return [R(reader) turn:pages]; } }
int32_t book_reader_scroll(BookReader *reader, float down) { @autoreleasepool { return [R(reader) scroll:down]; } }
int32_t book_reader_go(BookReader *reader, uint64_t section, uint32_t offset) { @autoreleasepool { return R(reader)->_job && [R(reader) go:section at:offset]; } }

int32_t book_reader_go_entry(BookReader *reader, uint64_t entry) {
    @autoreleasepool {
        Reader *r = R(reader);
        NSArray *contents = r->_info[@"contents"];
        if (!r->_job || entry >= contents.count || [contents[entry][@"section"] intValue] < 0) return 0;
        uint64_t section = [contents[entry][@"section"] unsignedLongLongValue];
        return [r go:section at:[r offset:contents[entry][@"fragment"] in:[r section:section]]];
    }
}

int32_t book_reader_go_progress(BookReader *reader, double progress) {
    @autoreleasepool {
        Reader *r = R(reader);
        if (!r->_job) return 0;
        const double *starts = r->_starts.bytes;
        uint64_t found = 0;
        for (uint64_t i = 0; i < r->_count; i++) if ([r linear:i] && starts[i] <= progress) found = i;
        double from = starts[found], to = starts[found + 1];
        Section *s = [r section:found];
        double part = to > from ? MIN(MAX((progress - from) / (to - from), 0), 1) : 0;
        return s && [r go:found at:(uint32_t)(part * s->_utf8.length)];
    }
}

int32_t book_reader_back(BookReader *reader) {
    @autoreleasepool {
        Reader *r = R(reader);
        NSArray *there = r->_back.lastObject;
        if (!there || !r->_job) return 0;
        [r->_back removeLastObject];
        BOOL moved = [r place:[there[0] unsignedLongLongValue] at:[there[1] unsignedIntValue]];
        [r moved];
        return moved;
    }
}

int32_t book_reader_draw(BookReader *reader, int32_t ahead, CGContextRef context) { @autoreleasepool { return [R(reader) draw:ahead in:context]; } }

int32_t book_reader_hit(BookReader *reader, float x, float y, book_Box *box) { @autoreleasepool { return [R(reader) hitX:x y:y box:box]; } }
int32_t book_reader_hit_text(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool { return book_give([[R(reader) hitText] dataUsingEncoding:NSUTF8StringEncoding], out, length, needed); }
}
int32_t book_reader_follow(BookReader *reader) {
    @autoreleasepool {
        Reader *r = R(reader);
        if (r->_hit != BOOK_HIT_LINK && r->_hit != BOOK_HIT_NOTE) return 0;
        NSDictionary *l = r->_hitItem[@"link"];
        int64_t there = [r sectionNamed:l[@"path"]];
        return there >= 0 && [r go:there at:[r offset:l[@"fragment"] in:[r section:there]]];
    }
}

int32_t book_reader_offset_at(BookReader *reader, float x, float y, uint64_t *section, uint32_t *offset) {
    @autoreleasepool {
        Shown at;
        if (![R(reader) at:y out:&at]) return BOOK_NOT_LAID_OUT;
        *section = at.section;
        *offset = [R(reader) offset:at x:x y:y];
        return BOOK_OK;
    }
}

int32_t book_reader_boxes(BookReader *reader, uint64_t section, uint32_t start, uint32_t end, book_Box *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Reader *r = R(reader);
        Shown all[MAX_SPANS];
        int n = [r onScreen:all];
        NSMutableData *found = [NSMutableData new];
        for (int i = 0; i < n; i++) {
            if (all[i].section != section) continue;
            Section *s = [r ready:section];
            pthread_mutex_lock(&s->_lock);
            NSData *boxes = [r boxes:s page:all[i].page start:start end:end];
            pthread_mutex_unlock(&s->_lock);
            const book_Box *b = boxes.bytes;
            for (size_t k = 0; k < boxes.length / sizeof *b; k++) {
                book_Box moved = b[k];
                moved.y += all[i].top;
                if (moved.y + moved.height > 0 && moved.y < r->_job->_height) [found appendBytes:&moved length:sizeof moved];
            }
        }
        *needed = found.length / sizeof(book_Box);
        if (out) memcpy(out, found.bytes, MIN(length, *needed) * sizeof(book_Box));
        return BOOK_OK;
    }
}

int32_t book_reader_lines(BookReader *reader, book_Line *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Reader *r = R(reader);
        Shown all[MAX_SPANS];
        *needed = 0;
        if (![r onScreen:all]) return BOOK_NOT_LAID_OUT;
        uint64_t page = all[0].page;
        Section *s = [r ready:all[0].section];
        pthread_mutex_lock(&s->_lock);
        NSData *lines = book_fetch(sizeof(book_Line), ^(void *o, size_t n, uint64_t *need) { return book_page_lines(s->_handle, page, o, n, need); });
        pthread_mutex_unlock(&s->_lock);
        const book_Line *l = lines.bytes;
        for (size_t i = 0; i < lines.length / sizeof *l; i++) {
            book_Line moved = l[i];
            moved.top += all[0].top;
            if (moved.top + moved.height <= 0 || moved.top >= r->_job->_height) continue;
            if (out && *needed < length) out[*needed] = moved;
            ++*needed;
        }
        return BOOK_OK;
    }
}

int32_t book_reader_text(BookReader *reader, uint64_t section, uint32_t start, uint32_t end, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Section *s = [R(reader) section:section];
        *needed = 0;
        if (!s) return BOOK_OUT_OF_RANGE;
        return book_give([[R(reader) text:s from:start to:end] dataUsingEncoding:NSUTF8StringEncoding], out, length, needed);
    }
}

void book_reader_select_at(BookReader *reader, float x, float y, int32_t unit) {
    @autoreleasepool {
        Reader *r = R(reader);
        Shown at;
        if (![r at:y out:&at]) return;
        r->_selected = at.section;
        r->_unit = unit;
        [r unit:[r section:at.section] at:[r offset:at x:x y:y] start:&r->_anchorStart end:&r->_anchorEnd];
        r->_start = r->_anchorStart;
        r->_end = r->_anchorEnd;
    }
}

void book_reader_select_to(BookReader *reader, float x, float y) {
    @autoreleasepool {
        Reader *r = R(reader);
        Shown at;
        if (![r at:y out:&at]) return;
        Section *s = [r section:r->_selected];
        uint32_t start, end, offset = at.section < r->_selected ? 0 : at.section > r->_selected ? (uint32_t)s->_utf8.length : [r offset:at x:x y:y];
        [r unit:s at:offset start:&start end:&end];
        r->_start = MIN(r->_anchorStart, start);
        r->_end = MAX(r->_anchorEnd, end);
    }
}

void book_reader_select(BookReader *reader, uint64_t section, uint32_t start, uint32_t end) {
    @autoreleasepool {
        Reader *r = R(reader);
        Section *s = [r section:section];
        r->_selected = section;
        r->_start = r->_anchorStart = (uint32_t)MIN(start, s->_utf8.length);
        r->_end = r->_anchorEnd = (uint32_t)MIN(MAX(end, start), s->_utf8.length);
    }
}

void book_reader_word(BookReader *reader, uint64_t section, uint32_t offset, uint32_t *start, uint32_t *end) {
    @autoreleasepool {
        Section *s = [R(reader) section:section];
        *start = *end = offset;
        if (s) [R(reader) word:s at:offset start:start end:end];
    }
}

int32_t book_reader_marks(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Reader *r = R(reader);
        NSMutableIndexSet *marked = [NSMutableIndexSet new];
        for (NSString *kind in @[@"highlights", @"bookmarks"]) for (NSDictionary *m in r->_marks[kind]) {
            int64_t i = [m[@"deleted"] boolValue] ? -1 : [r sectionOf:m[@"anchor"]];
            if (i >= 0) [marked addIndex:i];
        }
        NSMutableArray *all = [NSMutableArray new];
        [marked enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
            (void)stop;
            for (NSDictionary *m in [r marksOf:i]) {
                NSDictionary *mark = m[@"mark"];
                BOOL highlight = [m[@"kind"] isEqual:@"highlights"];
                uint32_t start = [m[@"start"] unsignedIntValue];
                NSString *text = [highlight ? mark[@"anchor"][@"text"] : mark[@"anchor"][@"after"] stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
                [all addObject:@{ @"id": mark[@"id"], @"kind": highlight ? @"highlight" : @"bookmark", @"section": @(i), @"start": @(start), @"end": m[@"end"],
                    @"text": [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "], @"note": mark[@"note"] ?: @"", @"color": mark[@"color"] ?: @0,
                    @"title": [r titleOf:i at:start], @"progress": @([r progress:i at:start]) }];
            }
        }];
        return book_give_json(all, out, length, needed);
    }
}

int32_t book_reader_toggle_bookmark(BookReader *reader) {
    @autoreleasepool {
        Reader *r = R(reader);
        if (!r->_job) return BOOK_NOT_LAID_OUT;
        if (r->_marksFrozen) return BOOK_NEWER;
        NSArray *here = [r bookmarksHere];
        for (NSMutableDictionary *m in here) { m[@"deleted"] = @YES; m[@"updated"] = @(book_now()); }
        if (!here.count) {
            uint32_t start, end;
            [r visible:&start end:&end];
            [r addMark:@"bookmarks" in:r->_section from:start to:start][@"title"] = @"";
        }
        [r marksChanged];
        return BOOK_OK;
    }
}

int32_t book_reader_highlight_id(BookReader *reader, uint32_t color, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Reader *r = R(reader);
        if (r->_marksFrozen) return BOOK_NEWER;
        if (r->_start >= r->_end) return BOOK_OUT_OF_RANGE;
        NSMutableDictionary *mark = nil;
        for (NSDictionary *m in [r marksOf:r->_selected]) {
            if ([m[@"kind"] isEqual:@"highlights"] && [m[@"start"] unsignedIntValue] == r->_start && [m[@"end"] unsignedIntValue] == r->_end) mark = m[@"mark"];
        }
        if (!mark) {
            mark = [r addMark:@"highlights" in:r->_selected from:r->_start to:r->_end];
            mark[@"note"] = @"";
            mark[@"tags"] = @[];
        }
        mark[@"color"] = @(color);
        mark[@"updated"] = @(book_now());
        book_give([mark[@"id"] dataUsingEncoding:NSUTF8StringEncoding], out, length, needed);
        r->_start = r->_end = 0;
        [r marksChanged];
        return BOOK_OK;
    }
}

int32_t book_reader_highlight(BookReader *reader, uint32_t color, uint8_t id[BOOK_ID_LENGTH]) {
    uint64_t needed;
    return book_reader_highlight_id(reader, color, id, BOOK_ID_LENGTH, &needed);
}

static int32_t change_mark(BookReader *reader, const uint8_t *id, size_t length, NSString *field, NSObject *value) {
    @autoreleasepool {
        Reader *r = R(reader);
        if (r->_marksFrozen) return BOOK_NEWER;
        NSMutableDictionary *m = [r mark:book_string(id, length)];
        if (!m) return BOOK_MISSING;
        m[field] = value;
        m[@"updated"] = @(book_now());
        [r marksChanged];
        return BOOK_OK;
    }
}
int32_t book_reader_set_color(BookReader *reader, const uint8_t *id, size_t length, uint32_t color) { return change_mark(reader, id, length, @"color", @(color)); }
int32_t book_reader_set_note(BookReader *reader, const uint8_t *id, size_t length, const uint8_t *note, size_t note_length) { return change_mark(reader, id, length, @"note", book_string(note, note_length)); }
int32_t book_reader_remove_mark(BookReader *reader, const uint8_t *id, size_t length) { return change_mark(reader, id, length, @"deleted", @YES); }

void book_reader_search(BookReader *reader, const uint8_t *query, size_t length) { @autoreleasepool { [R(reader) search:book_string(query, length)]; } }
int32_t book_reader_results(BookReader *reader, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        Reader *r = R(reader);
        NSArray *results;
        @synchronized (r) { results = [r->_results copy]; }
        return book_give_json(results, out, length, needed);
    }
}
