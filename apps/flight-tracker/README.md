# Portlight

Open `Portlight.xcodeproj` in Xcode and run the Portlight scheme on an iPhone simulator running iOS 18 or later. No dependencies, network connection or credentials are needed.

The first flight is a fictional Lisbon–Tokyo journey. Tap play for a 16-second trip or drag the plane to explore. Pull the shade down to reset the demo, then lift it to start again. The landscape, wing, weather, local times, places and altitude are illustrations, not observations.

**My flights** (top left) stores schedules locally. Enter both dates in the phone’s time zone, accounting for any date change. Swipe a saved row to edit or delete it. The plane shows the fraction of scheduled time elapsed, not distance flown. Scrub to preview, then tap **Now** to return to the clock. “Past ETA” does not confirm landing. There is no airline lookup, live position, delay or cancellation feed.

Run schedule checks from this directory on macOS:

```sh
xcrun swiftc Portlight/Flight.swift Tests/main.swift -o /tmp/portlight-checks && /tmp/portlight-checks
```
