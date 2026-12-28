#import "library.h"
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>

enum { LIBRARY_VERSION = 1 };

// Helpers

NSData *book_fetch(size_t item, int32_t (^call)(void *out, size_t count, uint64_t *needed)) {
    uint64_t needed = 0;
    if (call(NULL, 0, &needed) != BOOK_OK) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:needed * item];
    return call(data.mutableBytes, needed, &needed) == BOOK_OK ? data : nil;
}

int32_t book_give(NSData *data, void *out, size_t length, uint64_t *needed) {
    *needed = data.length;
    if (out) memcpy(out, data.bytes, MIN(length, data.length));
    return BOOK_OK;
}

int32_t book_give_json(id object, uint8_t *out, size_t length, uint64_t *needed) {
    return book_give([NSJSONSerialization dataWithJSONObject:object options:0 error:NULL], out, length, needed);
}

NSString *book_string(const uint8_t *text, size_t length) {
    return [[NSString alloc] initWithBytes:text length:length encoding:NSUTF8StringEncoding] ?: @"";
}

uint64_t book_now(void) { return (uint64_t)(NSDate.date.timeIntervalSince1970 * 1000); }

typedef int32_t (*Tidy)(const uint8_t *, size_t, uint8_t *, size_t, uint64_t *);

static NSData *tidied(Tidy tidy, NSData *json, int32_t *code) {
    uint64_t needed;
    *code = tidy(json.bytes, json.length, NULL, 0, &needed);
    return *code == BOOK_OK ? book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return tidy(json.bytes, json.length, out, n, need); }) : nil;
}

/* A file that can't be read is kept under another name, so that saving doesn't destroy it. */
static void set_aside(NSURL *file) {
    [NSFileManager.defaultManager moveItemAtURL:file toURL:[file URLByAppendingPathExtension:[NSString stringWithFormat:@"damaged-%llu", book_now()]] error:NULL];
}

// The library

@implementation Library {
    NSURL *_folder;
    NSMutableArray<NSMutableDictionary *> *_books;
    NSCache<NSString *, id> *_covers;
    BOOL _settingsFrozen;
}

- (NSURL *)file:(NSString *)path { return [_folder URLByAppendingPathComponent:path]; }
- (NSURL *)bookFile:(NSString *)id { return [self file:[NSString stringWithFormat:@"books/%@.epub", id]]; }
- (NSURL *)marksFile:(NSString *)id { return [self file:[NSString stringWithFormat:@"marks/%@.json", id]]; }
- (NSURL *)coverFile:(NSString *)id { return [self file:[NSString stringWithFormat:@"covers/%@", id]]; }

- (int32_t)openFolder:(NSString *)folder {
    _folder = [NSURL fileURLWithPath:folder isDirectory:YES];
    _covers = [NSCache new];
    _covers.totalCostLimit = 64 << 20;
    _books = [NSMutableArray new];
    for (NSString *part in @[@"books", @"marks", @"covers"]) {
        if (![NSFileManager.defaultManager createDirectoryAtURL:[self file:part] withIntermediateDirectories:YES attributes:nil error:NULL]) return BOOK_CANNOT_WRITE;
    }
    NSURL *list = [self file:@"library.json"];
    NSData *data = [NSData dataWithContentsOfURL:list];
    if (data) {
        NSDictionary *saved = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:NULL];
        BOOL sound = [saved isKindOfClass:NSDictionary.class] && [saved[@"version"] isKindOfClass:NSNumber.class] && [saved[@"books"] isKindOfClass:NSArray.class];
        if (sound && [saved[@"version"] intValue] > LIBRARY_VERSION) return BOOK_NEWER;
        if (sound) for (NSMutableDictionary *b in saved[@"books"]) {
            if ([b isKindOfClass:NSDictionary.class] && [b[@"id"] isKindOfClass:NSString.class] && [b[@"title"] isKindOfClass:NSString.class]) [_books addObject:b];
        }
        if (!sound) set_aside(list);
        if (sound) return BOOK_OK;
    }
    // The list is gone but the books may not be.
    for (NSURL *file in [NSFileManager.defaultManager contentsOfDirectoryAtURL:[self file:@"books"] includingPropertiesForKeys:nil options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL]) {
        NSString *id;
        if ([file.pathExtension isEqual:@"epub"]) [self addFile:file id:&id];
    }
    return BOOK_OK;
}

- (NSMutableDictionary *)record:(NSString *)id {
    for (NSMutableDictionary *b in _books) if ([b[@"id"] isEqual:id]) return b;
    return nil;
}

- (int32_t)save {
    NSData *data = [NSJSONSerialization dataWithJSONObject:@{ @"version": @(LIBRARY_VERSION), @"books": _books } options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:NULL];
    return [data writeToURL:[self file:@"library.json"] options:NSDataWritingAtomic error:NULL] ? BOOK_OK : BOOK_CANNOT_WRITE;
}

- (NSArray *)list {
    @synchronized (self) {
        return [_books sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            uint64_t x = MAX([a[@"opened"] unsignedLongLongValue], [a[@"added"] unsignedLongLongValue]), y = MAX([b[@"opened"] unsignedLongLongValue], [b[@"added"] unsignedLongLongValue]);
            return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : [a[@"title"] localizedStandardCompare:b[@"title"]];
        }];
    }
}

- (int32_t)addFile:(NSURL *)url id:(NSString **)id {
    NSData *bytes = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL];
    if (!bytes) return BOOK_CANNOT_READ;
    BookFile *file;
    int32_t code = book_file_open(bytes.bytes, bytes.length, &file);
    if (code != BOOK_OK) return code;
    uint64_t book = book_file_handle(file);
    NSData *json = book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_info(book, out, n, need); });
    NSDictionary *info = [NSJSONSerialization JSONObjectWithData:json options:0 error:NULL];
    *id = [info[@"identity"][@"hash"] substringToIndex:BOOK_ID_LENGTH];
    NSData *path = [info[@"cover"] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *cover = path.length ? book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_resource(book, path.bytes, path.length, out, n, need); }) : nil;
    book_file_close(file);
    NSMutableArray *authors = [NSMutableArray new];
    for (NSDictionary *p in info[@"metadata"][@"authors"]) [authors addObject:p[@"name"]];
    NSString *title = info[@"metadata"][@"title"];
    @synchronized (self) {
        if ([self record:*id]) return BOOK_OK;
        if (![url isEqual:[self bookFile:*id]] && ![bytes writeToURL:[self bookFile:*id] options:NSDataWritingAtomic error:NULL]) return BOOK_CANNOT_WRITE;
        [cover writeToURL:[self coverFile:*id] options:NSDataWritingAtomic error:NULL];
        // Marks survive a lost list, and so does the place.
        BOOL frozen = NO;
        NSNumber *progress = [self marks:*id frozen:&frozen][@"position"][@"progress"] ?: @0;
        [_books addObject:[@{ @"id": *id, @"title": title.length ? title : url.URLByDeletingPathExtension.lastPathComponent, @"author": [authors componentsJoinedByString:@", "], @"added": @(book_now()), @"opened": @0, @"progress": progress } mutableCopy]];
        return [self save];
    }
}

- (int32_t)removeBook:(NSString *)id {
    @synchronized (self) {
        NSMutableDictionary *b = [self record:id];
        if (!b) return BOOK_MISSING;
        [_books removeObject:b];
        int32_t code = [self save];
        if (code != BOOK_OK) { [_books addObject:b]; return code; }
        for (NSURL *file in @[[self bookFile:id], [self marksFile:id], [self coverFile:id]]) [NSFileManager.defaultManager removeItemAtURL:file error:NULL];
        [_covers removeAllObjects];
        return BOOK_OK;
    }
}

- (void)read:(NSString *)id progress:(double)progress {
    @synchronized (self) {
        NSMutableDictionary *b = [self record:id];
        b[@"progress"] = @(progress);
        b[@"opened"] = @(book_now());
        if (b) [self save];
    }
}

- (NSMutableDictionary *)marks:(NSString *)id frozen:(BOOL *)frozen {
    NSData *saved = [NSData dataWithContentsOfURL:[self marksFile:id]];
    if (!saved) return nil;
    int32_t code;
    NSData *tidy = tidied(book_marks_tidy, saved, &code);
    *frozen = code == BOOK_NEWER;
    if (!tidy && !*frozen) set_aside([self marksFile:id]);
    NSMutableDictionary *marks = tidy ? [NSJSONSerialization JSONObjectWithData:tidy options:NSJSONReadingMutableContainers error:NULL] : nil;
    if (marks[@"position"] == NSNull.null) [marks removeObjectForKey:@"position"];
    return marks;
}

- (void)saveMarks:(NSDictionary *)marks book:(NSString *)id {
    @synchronized (self) {
        if ([self record:id]) [[NSJSONSerialization dataWithJSONObject:marks options:0 error:NULL] writeToURL:[self marksFile:id] options:NSDataWritingAtomic error:NULL];
    }
}

- (NSData *)settings {
    NSURL *file = [self file:@"settings.json"];
    NSData *saved = [NSData dataWithContentsOfURL:file];
    int32_t code = BOOK_OK;
    NSData *tidy = saved ? tidied(book_settings_tidy, saved, &code) : nil;
    _settingsFrozen = code == BOOK_NEWER;
    if (saved && !tidy && !_settingsFrozen) set_aside(file);
    return tidy ?: book_fetch(1, ^(void *out, size_t n, uint64_t *need) { return book_settings_default(out, n, need); });
}

- (int32_t)saveSettings:(NSData *)settings {
    if (_settingsFrozen) return BOOK_NEWER;
    int32_t code;
    NSData *tidy = tidied(book_settings_tidy, settings, &code);
    if (!tidy) return code;
    return [tidy writeToURL:[self file:@"settings.json"] options:NSDataWritingAtomic error:NULL] ? BOOK_OK : BOOK_CANNOT_WRITE;
}

- (NSURL *)preferencesFile:(NSString *)name { return [self file:[NSString stringWithFormat:@"preferences-%@.json", name.lastPathComponent]]; }

- (CGImageRef)cover:(NSString *)id pixels:(size_t)pixels CF_RETURNS_NOT_RETAINED {
    NSString *key = [NSString stringWithFormat:@"%zu %@", pixels, id];
    NSObject *known = [_covers objectForKey:key];
    if (!known) {
        CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[self coverFile:id], NULL);
        NSDictionary *options = @{ (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(pixels), (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES };
        CGImageRef image = source ? CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options) : NULL;
        if (source) CFRelease(source);
        known = image ? CFBridgingRelease(image) : NSNull.null;
        [_covers setObject:known forKey:key cost:image ? CGImageGetBytesPerRow(image) * CGImageGetHeight(image) : 0];
    }
    return known == NSNull.null ? NULL : (CGImageRef)CFAutorelease(CFRetain((__bridge CFTypeRef)known));
}

/* Lines of text from `y` down, centred. Returns where the next would start. */
static CGFloat draw_lines(CGContextRef c, NSString *text, CGFloat size, CGFloat grey, CGFloat width, CGFloat y, CGFloat room) {
    CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL);
    CGColorRef ink = CGColorCreateSRGB(grey, grey, grey, 1);
    CTTextAlignment middle = kCTTextAlignmentCenter;
    CTLineBreakMode wrap = kCTLineBreakByWordWrapping;
    CTParagraphStyleSetting looks[] = { { kCTParagraphStyleSpecifierAlignment, sizeof middle, &middle }, { kCTParagraphStyleSpecifierLineBreakMode, sizeof wrap, &wrap } };
    CTParagraphStyleRef paragraph = CTParagraphStyleCreate(looks, 2);
    NSDictionary *look = @{ (__bridge NSString *)kCTFontAttributeName: (__bridge id)font, (__bridge NSString *)kCTForegroundColorAttributeName: (__bridge id)ink, (__bridge NSString *)kCTParagraphStyleAttributeName: (__bridge id)paragraph };
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:look]);
    CGSize used = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(width * 0.84, room), NULL);
    CGPathRef path = CGPathCreateWithRect(CGRectMake(width * 0.08, 0, width * 0.84, ceil(used.height) + 1), NULL);
    CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 0, y + ceil(used.height) + 1);
    CGContextScaleCTM(c, 1, -1);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    CTFrameDraw(frame, c);
    CGContextRestoreGState(c);
    CFRelease(frame); CGPathRelease(path); CFRelease(setter); CFRelease(paragraph); CGColorRelease(ink); CFRelease(font);
    return y + ceil(used.height);
}

- (void)drawCover:(NSString *)id width:(CGFloat)width height:(CGFloat)height in:(CGContextRef)c {
    CGSize pixels = CGContextConvertSizeToDeviceSpace(c, CGSizeMake(width, height));
    CGImageRef image = [self cover:id pixels:(size_t)ceil(MAX(fabs(pixels.width), fabs(pixels.height)))];
    CGRect box = CGRectMake(0, 0, width, height);
    if (image) {
        CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image), scale = MIN(width / w, height / h);
        box = CGRectMake((width - w * scale) / 2, height - h * scale, w * scale, h * scale);
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 0, CGRectGetMaxY(box));
        CGContextScaleCTM(c, 1, -1);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        CGContextDrawImage(c, CGRectMake(box.origin.x, 0, box.size.width, box.size.height), image);
        CGContextRestoreGState(c);
    } else {
        NSDictionary *book;
        @synchronized (self) { book = [[self record:id] copy]; }
        CGContextSetRGBFillColor(c, 0.91, 0.90, 0.88, 1);
        CGContextFillRect(c, box);
        CGFloat y = draw_lines(c, book[@"title"] ?: @"", width / 10, 0.15, width, height * 0.16, height * 0.5);
        draw_lines(c, book[@"author"] ?: @"", width / 14, 0.42, width, y + width / 14, height * 0.2);
    }
    // Pale covers need an edge on a pale page.
    CGFloat line = 1 / MAX(fabs(CGContextConvertSizeToDeviceSpace(c, CGSizeMake(1, 1)).width), 1);
    CGContextSetRGBStrokeColor(c, 0.5, 0.5, 0.5, 0.35);
    CGContextStrokeRectWithWidth(c, CGRectInset(box, line / 2, line / 2), line);
}

@end

// The C interface

int32_t book_library_open(const uint8_t *folder, size_t length, BookLibrary **library) {
    *library = NULL;
    @autoreleasepool {
        Library *l = [Library new];
        int32_t code = [l openFolder:book_string(folder, length)];
        if (code == BOOK_OK) *library = (BookLibrary *)CFBridgingRetain(l);
        return code;
    }
}
void book_library_close(BookLibrary *library) { if (library) CFRelease(library); }

int32_t book_library_list(BookLibrary *library, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool { return book_give_json([(__bridge Library *)library list], out, length, needed); }
}

int32_t book_library_add(BookLibrary *library, const uint8_t *path, size_t length, uint8_t id[BOOK_ID_LENGTH]) {
    @autoreleasepool {
        NSString *name = nil;
        int32_t code = [(__bridge Library *)library addFile:[NSURL fileURLWithPath:book_string(path, length)] id:&name];
        if (code == BOOK_OK) memcpy(id, name.UTF8String, BOOK_ID_LENGTH);
        return code;
    }
}

int32_t book_library_remove(BookLibrary *library, const uint8_t *id, size_t length) {
    @autoreleasepool { return [(__bridge Library *)library removeBook:book_string(id, length)]; }
}

void book_library_draw_cover(BookLibrary *library, const uint8_t *id, size_t length, float width, float height, CGContextRef context) {
    @autoreleasepool { [(__bridge Library *)library drawCover:book_string(id, length) width:width height:height in:context]; }
}

int32_t book_library_settings(BookLibrary *library, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool { return book_give([(__bridge Library *)library settings], out, length, needed); }
}
int32_t book_library_save_settings(BookLibrary *library, const uint8_t *settings, size_t length) {
    @autoreleasepool { return [(__bridge Library *)library saveSettings:[NSData dataWithBytes:settings length:length]]; }
}

int32_t book_library_preferences(BookLibrary *library, const uint8_t *name, size_t name_length, uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        NSData *data = [NSData dataWithContentsOfURL:[(__bridge Library *)library preferencesFile:book_string(name, name_length)]];
        return book_give(data ?: [@"{}" dataUsingEncoding:NSUTF8StringEncoding], out, length, needed);
    }
}
int32_t book_library_save_preferences(BookLibrary *library, const uint8_t *name, size_t name_length, const uint8_t *json, size_t length) {
    @autoreleasepool {
        NSURL *file = [(__bridge Library *)library preferencesFile:book_string(name, name_length)];
        return [[NSData dataWithBytes:json length:length] writeToURL:file options:NSDataWritingAtomic error:NULL] ? BOOK_OK : BOOK_CANNOT_WRITE;
    }
}

int32_t book_font_families(uint8_t *out, size_t length, uint64_t *needed) {
    @autoreleasepool {
        NSMutableArray *names = [CFBridgingRelease(CTFontManagerCopyAvailableFontFamilyNames()) mutableCopy];
        // Names with a dot are the system's own.
        [names filterUsingPredicate:[NSPredicate predicateWithFormat:@"NOT SELF BEGINSWITH '.'"]];
        [names sortUsingSelector:@selector(localizedStandardCompare:)];
        return book_give_json(names, out, length, needed);
    }
}
