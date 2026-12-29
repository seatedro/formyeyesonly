# Quark's API on Blood's ui

[Quark](https://github.com/seatedro/quark)'s way of writing an app, in [Blood](https://github.com/anomalyco/blood), drawn by Blood's own `ui` package. One demo, `gallery`, runs from the same source in a macOS window and in the iOS simulator. Written for Blood 0.0.24, which `workspace.blood` pins.

```sh
cd quark/gallery
PATH="/usr/bin:$PATH" blood build && ./gallery   # macOS; opens a window
ios/build.sh                                     # build/Gallery.app for the iOS simulator
```

`/usr/bin` goes first because Blood refuses the headers of a Nix clang. From `quark/`, `blood check` checks everything and `blood test gallery` runs the tests, which open no window.

| Folder | What it holds |
|---|---|
| `core` (`quark`) | Geometry, colour and styles |
| `ui` (`quark.ui`) | Elements and their builders, the dark and light themes, and `lower.blood`, which declares them to Blood's `ui` |
| `app` (`quark.app`) | `UiApp` (view and update), the macOS window, the iOS view, `UiTestHarness`, and `Offscreen` |
| `gallery` | 1,000 photos in a virtual list, a live preview, a slider and a text field; `gallery/ios` is its iOS library and app bundle |

## Where the code comes from

- **From Quark** (MIT, see `LICENSE-quark`): the element model and builder names, styles, the theme's values, and the `UiApp` shape.
- **From Blood** (MIT), as an unmodified dependency: layout, hit testing, input, scrolling, text editing, the slider, the Metal renderer, the AppKit window and the UIKit view.
- **New here**: the lowering, list windows, drawn surfaces, and `app/ios/QuarkViewController.m`. That file includes Blood's UIKit view and adds flicks that keep moving, ends that spring back, and textures from other code.

## Showing pixels from other code

`cx.draw_surface(slot, params)` in an update asks the app's `SurfaceSource` for an `id<MTLTexture>`, and `surface(slot, width, height)` shows it. The renderer samples the texture in place. It must:

- come from the system's default Metal device, with shader-read usage;
- be finished rendering before it is returned;
- sample as linear light, so use an `_sRGB` format or a linear float one. Plain `BGRA8Unorm` is accepted and shows wrong colours.

`gallery/engine.m` stands in for a photo engine and renders 1536 x 1024 half-float textures.

## Input and the window

An app's `event` is offered what happens to its window, and answers with an action or `.None`:

- **Keys**, up and down, before any element sees them. `target` says what holds the keyboard. While it is a text field, only Escape, Enter and chords that don't edit text arrive.
- **The first size and each new one**, with the pixel scale.
- **Files** dropped on the window or opened from Finder.
- **`Woke`**, after other code called `quark_wake()` (`app/mac/window.h`) from any thread. Return an action for it to draw surfaces in the update.
- **Timers** asked for with `cx.after(ms, id)`, and the window closing.

`div().on_pointer(id)` sends presses, moves, drags and wheel turns to `InputAction.pointer`, measured from the element's corner.

These work in the macOS window. The iOS view offers only sizes and timers, and ignores requests such as `set_title` and `set_clipboard`.

## Files and other services

Blood lets only `main` give out services such as files, so `update` can't use them. An app notes what it wants in its own state, and `run_ui_with` hands that to a closure in `main`, which does it and answers with an action:

```blood
quark.app.run_ui_with<Editor, Msg>(Editor {}, .None, options) { mut app => do_work(mut app) }
```

## Lines and shapes

`plot(width, height)` draws lines and filled shapes, such as a histogram or a curve, from points a view computes.

## Pictures without a window

`Offscreen` runs a real `UiApp` with the real fonts, renderer and surfaces, but draws into memory, so it can run while someone uses the Mac:

```blood
if quark.app.Offscreen.open<Gallery, Msg>(Gallery {}, .Some(.Open(3)), options) is .Some(o) {
    o.click_node("photo.5")
    o.picture("gallery.png")
    o.close()
}
```

## Differences from Quark

- `AnyElement` is a closed enum, because Blood has no trait objects. A new kind of element is a new variant.
- Actions are typed, so containers name the type: `div<Msg>()`.
- Sliders and text fields hold no callback. The app's action type implements `InputAction`, which turns an element's id and new value into an action.
- Clicks fire on release, not on press.
- There is no `view!` macro. Views use the builders.
