// Blood's UIKit view, unmodified, with what its stock controller leaves out: flicks that keep moving,
// ends that pull and spring back, and textures from other code.
#import "QuarkViewController.h"
#import "BloodViewController.m"

@interface QuarkSurface : BloodSurface
@end

@implementation QuarkSurface {
    BOOL _scrolling, _flinging;
    CGFloat _velocity;       // points a second; positive moves the content down
    CFTimeInterval _last;    // of the last drag sample or fling step
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    self.link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
}

- (void)scrollBy:(CGFloat)dy phase:(uint32_t)phase shift:(uint32_t)shift {
    [self send:Scroll mods:UI_WHEEL_PRECISE | (phase << shift) a:0 b:fixed(dy) text:nil];
}

- (void)stopFling {
    if (!_flinging) return;
    _flinging = NO;
    [self scrollBy:0 phase:UI_WHEEL_PHASE_ENDED shift:UI_WHEEL_MOMENTUM_SHIFT];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (self.finger) return;
    _scrolling = NO;
    _velocity = 0;
    if (!_flinging) { [super touchesBegan:touches withEvent:event]; return; }
    // A touch that stops a moving list is not a tap.
    [self stopFling];
    self.finger = touches.anyObject;
    self.origin = self.previous = [self.finger locationInView:self];
    self.controlDrag = NO;
    self.dragging = YES;
}

- (void)track:(UITouch *)touch {
    if (self.controlDrag) { [super track:touch]; return; }
    CGPoint p = [touch locationInView:self];
    if (!self.dragging) {
        if (hypot(p.x - self.origin.x, p.y - self.origin.y) <= 7) return;
        self.dragging = YES;
        self.previous = p;
        [self point:UI_EV_BLUR at:self.origin];
    }
    CGFloat dy = p.y - self.previous.y;
    CFTimeInterval dt = touch.timestamp - _last;
    _last = touch.timestamp;
    self.previous = p;
    if (!_scrolling) {
        _scrolling = YES;
        [self scrollBy:dy phase:UI_WHEEL_PHASE_BEGAN shift:UI_WHEEL_PHASE_SHIFT];
        return;
    }
    if (dt > 0) _velocity += (dy / dt - _velocity) * (dt > 0.05 ? 1 : 0.6);
    if (dy != 0) [self scrollBy:dy phase:UI_WHEEL_PHASE_CHANGED shift:UI_WHEEL_PHASE_SHIFT];
}

- (void)endScroll:(BOOL)fling {
    if (!_scrolling) return;
    _scrolling = NO;
    [self scrollBy:0 phase:UI_WHEEL_PHASE_ENDED shift:UI_WHEEL_PHASE_SHIFT];
    if (!fling || fabs(_velocity) < 80) return;
    _flinging = YES;
    _last = CACurrentMediaTime();
    [self scrollBy:0 phase:UI_WHEEL_PHASE_BEGAN shift:UI_WHEEL_MOMENTUM_SHIFT];
    self.link.paused = NO;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BOOL ours = self.finger && [touches containsObject:self.finger];
    [super touchesEnded:touches withEvent:event];
    if (ours) [self endScroll:YES];
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [super touchesCancelled:touches withEvent:event];
    if (!self.finger) [self endScroll:NO];
}

- (void)suspend:(NSNotification *)notification {
    _flinging = _scrolling = NO;
    [super suspend:notification];
}

// UIScrollView's normal deceleration keeps 0.998 of the speed each millisecond.
- (void)tick:(CADisplayLink *)link {
    if (_flinging) {
        CFTimeInterval now = CACurrentMediaTime(), dt = MIN(now - _last, 0.05);
        _last = now;
        CGFloat keep = pow(0.998, dt * 1000);
        CGFloat dy = _velocity * (keep - 1) / (1000 * log(0.998));
        _velocity *= keep;
        [self scrollBy:dy phase:UI_WHEEL_PHASE_CHANGED shift:UI_WHEEL_MOMENTUM_SHIFT];
        if (fabs(_velocity) < 15) [self stopFling];
    }
    [super tick:link];
    if (_flinging) self.link.paused = NO;
}
@end

bool quark_ios_bind_surface(uint64_t handle, uint32_t slot, uint64_t texture) {
    BloodSurface *s = surface(handle);
    return s && ui_metal_set_external(s.renderer, slot, ExternalSource_MetalTexture, (void *)(uintptr_t)texture, UI_EXT_PREMULTIPLIED);
}

@implementation QuarkViewController
- (UIStatusBarStyle)preferredStatusBarStyle { return UIStatusBarStyleLightContent; }

- (void)viewDidLoad {
    [super viewDidLoad];
    QuarkSurface *s = [[QuarkSurface alloc] initWithFrame:CGRectZero];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:s];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [s.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [s.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [s.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [s.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor]
    ]];
}
@end
