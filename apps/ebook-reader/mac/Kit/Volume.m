#import "Volume.h"
#import "library.h"

@interface Volume : Library
@property(nonatomic, copy) NSURL *file;
@property(nonatomic, copy) NSData *saved;
@property(nonatomic) BOOL frozen;
@property(nonatomic, copy) void (^write)(NSData *);
@property(nonatomic, copy) void (^progress)(double);
@end

@implementation Volume
- (NSURL *)bookFile:(NSString *)key { return self.file; }
- (NSMutableDictionary *)marks:(NSString *)key frozen:(BOOL *)frozen {
    *frozen = self.frozen;
    if (!self.saved || *frozen) return nil;
    NSMutableDictionary *m = [NSJSONSerialization JSONObjectWithData:self.saved options:NSJSONReadingMutableContainers error:NULL];
    if (m[@"position"] == NSNull.null) [m removeObjectForKey:@"position"];
    if (!m) *frozen = YES;
    return m;
}
- (void)saveMarks:(NSDictionary *)marks book:(NSString *)key {
    self.write([NSJSONSerialization dataWithJSONObject:marks options:0 error:NULL]);
}
- (void)read:(NSString *)key progress:(double)value {
    if (!self.frozen) self.progress(value);
}
@end

BookReader *shiori_open(NSURL *file, NSString *key, BookFonts *fonts, NSData *marks, BOOL frozen,
                        void (^save)(NSData *), void (^progress)(double), void (*wake)(void *)) {
    Volume *volume = [Volume new];
    volume.file = file;
    volume.saved = marks;
    volume.frozen = frozen;
    volume.write = save;
    volume.progress = progress;
    BookReader *reader = NULL;
    book_reader_open((__bridge BookLibrary *)volume, fonts, (const uint8_t *)key.UTF8String,
                     [key lengthOfBytesUsingEncoding:NSUTF8StringEncoding], wake, NULL, &reader);
    return reader;
}
