# RAW editor

A RAW photo editor for Mac and iPhone. It opens folders as they are, with no import and no catalogue,
and saves what you do beside each photo. The name is a placeholder.

```text
core/      Blood: everything both apps decide the same way. The open folder, selection, filters,
           ratings, edits, crop, curve, undo, presets, sidecars, and a CPU copy of the shader for tests
engine/    Objective-C and Metal. raw_engine.h decodes, draws and exports one photo;
           photo_store.h loads a folder's photos in the background and keeps the near ones ready
mac/       Blood: the Mac app, on Quark. app.blood holds its state and what keys and the pointer do,
           stage.blood where pictures go, view.blood the interface, work.blood files and the engine
phone/     SwiftUI: the iPhone app. Library.swift passes every action to the core, through the C functions
           in core/c_library.blood
tests/     engine tests for both platforms, and a run through the iPhone app
bench/     timings without a window
```

## How it works

1. Core Image decodes the RAW file to half-float linear Rec. 2020 with Apple's tone curve off. Light
   above white is kept, so lowering exposure brings it back.
2. `core` turns a photo's edits into one block of numbers, and a single Metal shader develops the
   decode with it. Moving a slider only reruns that shader.
3. The store shows the first version of a photo it has: the camera's small JPEG, then a 512 pixel
   decode, then one for the window, then the whole photo when zoomed in. The open photo's neighbours are
   decoded ahead.
4. An export decodes again at the size asked for, in tiles, and writes an sRGB JPEG. It never replaces a
   file.

Small decodes are kept on disk between launches, in the app's cache folder. Deleting them is harmless.

## Sidecars

What you do to `photo.NEF` is saved as JSON in `photo.NEF.edits.json`. The RAW file is never written to.

- **Version 1** holds the sliders. **Version 2** adds the rating, the reject flag, the curve, the crop,
  straightening and quarter turns, each only when used. A photo that uses none of them is still saved as
  version 1.
- A sidecar that is damaged or from a newer version is never overwritten, and its photo can't be changed.
- When a photo's folder can't be written, as on a locked card, its sidecar goes to the app's own folder.
  The next change that can be saved beside the photo moves it there.

## The Mac app

```sh
./scripts/build-mac.sh              # build/RAW Editor.app, signed for this Mac only
open "build/RAW Editor.app"
```

The keys are listed in the app, under the keyboard button. The main ones: press **E**, **C**, **H**, **S**, **V** or
**T**, move the mouse, and click to keep the change. In the grid that changes every selected photo.

- The engine paints the whole grid, or the open photo, into one texture. Names, stars and frames are
  elements above it. The app scrolls the grid itself for that reason.
- `update` only changes state. `do_work` runs between updates for what needs files or the engine, on the main
  thread. Decoding and exports run on the engine's own threads.
- Presets, the last folder's path and sidecars that can't be saved beside their photos are in
  `~/Library/Application Support/dev.local.raweditor`. Thumbnails are in `~/Library/Caches/dev.local.raweditor`.

## The iPhone app

It opens a folder chosen in the Files picker, and opens it again on the next launch. Edits are saved beside
the photos, as on the Mac. Exports go to the share sheet.

```sh
xcodegen generate
./scripts/phone-ui.sh SIMULATOR-ID  # uses the app in a booted simulator; pictures in the test result
```

Full size stops at 6048 pixels on the long edge, because a decode takes 8 bytes a pixel. Exports are always
made from the whole photo.

## Drawing into another renderer

The caller supplies the Metal device, texture and command buffer. To show the result in Blood's `pkg/ui`
without a copy, use its device and a `BGRA8Unorm_sRGB` texture with shader read usage, solve for sRGB,
and hand the texture over once the command buffer has completed. A texture without `_sRGB` is accepted
there but shows the wrong colours.

## Build and test

Needs Xcode, XcodeGen and Blood 0.0.24 in `~/.blood`. None of this opens a window.

```sh
./scripts/fetch-samples.sh          # CC0 photos from raw.pixls.us, about 250 MB, not in git
(cd core && PATH="/usr/bin:$PATH" blood test)     # the core, the Mac app and Quark
./scripts/pictures.sh               # runs the Mac app offscreen: a picture of each screen, and timings
xcodegen generate
xcodebuild test -project RawEditor.xcodeproj -scheme MacTests -destination 'platform=macOS,arch=arm64'
xcodebuild test -project RawEditor.xcodeproj -scheme PhoneTests -destination 'platform=iOS Simulator,name=iPhone 17 Pro'
./scripts/bench.sh                  # timings, and before and after JPEGs in build/exports
```
