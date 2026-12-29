#pragma once

/// Sends `AppEvent.Woke` to the open Quark window. Any thread may call it, and calls made before the window
/// answers count as one.
void quark_wake(void);
