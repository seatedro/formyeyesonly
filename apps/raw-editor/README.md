# RAW editor engine

One RAW photo engine for Mac and iPhone, with a thin test app for each. The name and the test apps are
placeholders.

```text
core/      Blood: edit maths, white balance, sidecars, and a CPU copy of the shader for tests
engine/    Objective-C and Metal: decoding, drawing, histogram, JPEG export. C API in include/raw_engine.h
shells/    SwiftUI test apps for Mac and iPhone
tests/     engine tests for both platforms, and a slider test for the iPhone app
bench/     timings without a window
```

## How it works

1. Core Image decodes the RAW file to half-float linear Rec. 2020 with Apple's tone curve off. Light
   above white is kept, so lowering exposure brings it back.
2. The decode is kept as a texture of up to 2560 pixels. Moving a slider only reruns one Metal shader.
3. Export decodes again at full size, in tiles, and writes an sRGB JPEG.
4. Edits are saved as versioned JSON beside the photo: `photo.NEF.edits.json`. A sidecar that is
   damaged or from a newer version is never overwritten, and the RAW file is never written to.

The caller supplies the Metal device, texture and command buffer. To show the result in Blood's
`pkg/ui` without a copy, use its device, a `BGRA8Unorm_sRGB` texture with shader read usage and
`RE_OUTPUT_SRGB`, and hand the texture over once the command buffer has completed. A texture without
`_sRGB` is accepted there but shows the wrong colours.

## Build and test

Needs Xcode, XcodeGen and Blood 0.0.24 in `~/.blood`.

```sh
./scripts/fetch-samples.sh          # CC0 photos from raw.pixls.us, about 250 MB, not in git
(cd core && PATH="/usr/bin:$PATH" blood test)
xcodegen generate
xcodebuild test -project RawEditor.xcodeproj -scheme MacTests -destination 'platform=macOS,arch=arm64'
xcodebuild test -project RawEditor.xcodeproj -scheme PhoneTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
./scripts/bench.sh                  # timings, and before and after JPEGs in build/exports
```

These open no window on the Mac. The `MacShell` app does. `PhoneUITests` needs `sony-a7iii.arw` in the
iPhone app's Documents folder and is skipped without it.

Both apps accept `-open PATH`, and `-sweep N` to move exposure N times and write the time from each
change to the screen to `raw-editor-timing.txt` in the temporary folder. macOS reports no times for a
covered window.
