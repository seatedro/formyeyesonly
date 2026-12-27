# Quark in Blood

A first slice of [Quark](https://github.com/seatedro/quark) ported to [Blood](https://github.com/anomalyco/blood): the counter app from Quark's README, in a native macOS window. Written for Blood 0.0.24, which `workspace.blood` pins.

```sh
cd quark/counter
PATH="/usr/bin:$PATH" blood build && ./counter
```

`/usr/bin` goes first because Blood refuses the headers of a Nix clang. From `quark/`, `blood check` checks everything and `blood test --all-reaching` runs every test.

| Package | What it holds |
|---|---|
| `core` (`quark`) | Geometry, colour, element identity, styles, the hit table and the scene |
| `ui` (`quark.ui`) | Elements and their builders, the dark theme, flex layout, and a frame's layout, hit test and paint |
| `app` (`quark.app`) | `UiApp` (view and update), the window, and `UiTestHarness` for tests without one |
| `counter` | The app |

## Where the code comes from

- **Ported from Quark** (MIT, see `LICENSE-quark`): the element model and builder names, identity hashing, styles, hit testing, the frame phases, the theme's values, and the `UiApp` shape.
- **Used from Blood** (MIT), as a dependency: `ui.WindowHost`, which is the AppKit window, Metal renderer, CoreText and VoiceOver bridge. Blood's own layout, widgets and state are not used.
- **New here**: `ui/layout.blood`, a single-line flex solver in place of taffy, and the adapter between Quark's scene and `ui.WindowHost`.

## Differences from Quark

- `AnyElement` is a closed enum, because Blood has no trait objects. A new kind of element is a new variant.
- Actions are typed, so containers name the type: `div<Msg>()`.
- There is no `view!` macro. Views use the builders.
- Left out: scrolling, text input, focus and keyboard, wrapped text, images, animation, retained caches, overlays, and every platform except macOS.
