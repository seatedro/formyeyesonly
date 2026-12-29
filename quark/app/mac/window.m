// What Blood's window leaves out: files dropped on it or opened from Finder, and a wake-up for other code.
#import "window.h"
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <stdatomic.h>

extern uint64_t blood_ui_post_event(uint64_t host, uint64_t kind, uint64_t mods, int64_t a, int64_t b);

enum { EventWake = 1000 };

static _Atomic uint64_t window_handle;
static atomic_bool waiting;
static NSMutableArray<NSString *> *files;

void quark_wake(void) {
    uint64_t handle = atomic_load(&window_handle);
    if (handle && !atomic_exchange(&waiting, true)) blood_ui_post_event(handle, EventWake, 0, 0, 0);
}

static BOOL take(NSArray<NSURL *> *urls) {
    for (NSURL *url in urls) if (url.isFileURL) [files addObject:url.path];
    if (files.count) quark_wake();
    return files.count > 0;
}

static NSArray<NSURL *> *dragged(id<NSDraggingInfo> info) {
    return [info.draggingPasteboard readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
}

@interface QuarkFiles : NSObject
@end

@implementation QuarkFiles
- (void)open:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    NSAppleEventDescriptor *list = [event paramDescriptorForKeyword:keyDirectObject];
    NSMutableArray<NSURL *> *urls = [NSMutableArray new];
    for (NSInteger i = 1; i <= list.numberOfItems; i++) {
        NSURL *url = [list descriptorAtIndex:i].fileURLValue;
        if (url) [urls addObject:url];
    }
    take(urls);
}
@end

void quark_window_attach(uint64_t handle) {
    static QuarkFiles *opener;
    atomic_store(&window_handle, handle);
    files = [NSMutableArray new];
    // Without an application object this is a test, which gets no files.
    if (!NSApp) return;
    opener = [QuarkFiles new];
    [NSAppleEventManager.sharedAppleEventManager setEventHandler:opener andSelector:@selector(open:reply:) forEventClass:kCoreEventClass andEventID:kAEOpenDocuments];
    // A window passes drags on to its delegate, which is Blood's and doesn't handle them.
    NSWindow *window = NSApp.windows.lastObject;
    Class delegate = [(NSObject *)window.delegate class];
    class_addMethod(delegate, @selector(draggingEntered:), imp_implementationWithBlock(^NSDragOperation(id self, id<NSDraggingInfo> info) {
        return dragged(info).count ? NSDragOperationCopy : NSDragOperationNone;
    }), "Q@:@");
    class_addMethod(delegate, @selector(performDragOperation:), imp_implementationWithBlock(^BOOL(id self, id<NSDraggingInfo> info) {
        return take(dragged(info));
    }), "B@:@");
    [window registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
}

uint64_t quark_window_next_file(uint8_t *out, size_t length) {
    atomic_store(&waiting, false);
    NSString *path = files.firstObject;
    if (!path) return 0;
    [files removeObjectAtIndex:0];
    NSData *bytes = [path dataUsingEncoding:NSUTF8StringEncoding];
    if (bytes.length <= length) memcpy(out, bytes.bytes, bytes.length);
    return bytes.length;
}
