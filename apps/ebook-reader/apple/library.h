#import "book_reader.h"
#import <Foundation/Foundation.h>

/* Calls a function of the core that fills a buffer: once for the size and once for the content. */
NSData *book_fetch(size_t item, int32_t (^call)(void *out, size_t count, uint64_t *needed));
/* Copies as much as fits and always tells the whole length. */
int32_t book_give(NSData *data, void *out, size_t length, uint64_t *needed);
int32_t book_give_json(id object, uint8_t *out, size_t length, uint64_t *needed);
NSString *book_string(const uint8_t *text, size_t length);
uint64_t book_now(void);

@interface Library : NSObject
- (NSURL *)bookFile:(NSString *)id;
/* Saved positions and marks as the core reads them, or nil. `frozen` says that a newer app wrote them. */
- (NSMutableDictionary *)marks:(NSString *)id frozen:(BOOL *)frozen;
- (void)saveMarks:(NSDictionary *)marks book:(NSString *)id;
- (void)read:(NSString *)id progress:(double)progress;
@end
