#import <Foundation/Foundation.h>
#import <dlfcn.h>

extern void quark_wake(void);
static size_t (*command)(const uint8_t *, size_t, void (*)(void));
static void (*answer)(uint8_t *, size_t);
static uint64_t (*render)(uint32_t, const float *, size_t);

uint64_t shiori_command(const uint8_t *p, size_t n) {
    if (!command) {
        NSString *path = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"ShioriKit.dylib"];
        void *kit = dlopen(path.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        if (!kit) { NSLog(@"ShioriKit: %s", dlerror()); return 0; }
        answer = dlsym(kit, "kit_answer");
        render = dlsym(kit, "kit_render");
        if (!answer || !render) return 0;
        command = dlsym(kit, "kit_command");
    }
    return command ? command(p, n, quark_wake) : 0;
}

void shiori_answer(uint8_t *p, size_t n) { if (answer) answer(p, n); }
uint64_t shiori_render(uint32_t slot, const float *p, size_t n) { return render ? render(slot, p, n) : 0; }
