# Starboard

Open `Starboard.xcodeproj` in Xcode and run the Starboard scheme on an iPhone simulator running iOS 18 or later. The demo, schedules and sleep plans work offline. No credentials required.

The first flight is a fictional Lisbon–Tokyo journey. Tap play for a 16-second trip or drag the plane to explore. Pull the shade down to reset the demo, then lift it to start again. The landscape, wing, weather, local times, places and altitude are illustrations, not observations.

**My flights** (top left) stores schedules locally. Enter IATA airport codes first, then each date in that airport’s local time. Changing airports preserves the absolute times, so recheck the displayed dates. Swipe a saved row to edit or delete it. Scrub to preview, then tap **Now**. “Past ETA” does not confirm landing.

**Import booking** in My flights accepts pasted confirmation text, an `.eml` message or a PDF with selectable text. Alternatively, select the itinerary text or open the attachment in your mail app, choose Share → Starboard → Send to Starboard, then open Starboard. If the mail app shares only a link, copy the text or save the attachment to Files instead. No mailbox permissions, automatic clipboard reads or network requests for import. The extension queues one parsed itinerary in this device’s Keychain until Starboard reads it. Neither target saves the source message.

Review all legs before saving. Tap a row to check the time zones or confirm a suggested arrival day; swipe to exclude a row. Matching routes departing within a minute of each other are treated as duplicates. Imported ticket numbers never turn on tracking.

The parser expects an uppercase airline number per leg, airport codes, local times with minutes and an unambiguous date including a four-digit year. For example:

```text
BA 286 SFO to LHR Dec 31, 2027 8:30 PM 3:15 PM +1
BA456 LHR to CDG 01 Jan 2028 17:30 19:45
```

Complex layouts may omit or misread legs. Ambiguous numeric dates and invalid or repeated local times aren't resolved automatically. Files are limited to 10 MB; PDFs to 40 pages. Scans, encrypted files and attachments inside `.eml` files aren't parsed. Choose the PDF separately.

**Signing:** Sign both the app and embedded `ro.seated.starboard.share` target with the same App ID prefix. Provisioning must cover both identifiers and allow `$(AppIdentifierPrefix)ro.seated.starboard.booking` in `keychain-access-groups` (a matching wildcard can cover this; see [TN3125](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles)). No App Group container required. Keep simulator ad hoc signing enabled to test the handoff.

**Sleep plan** uses the usual bedtime and wake-up you enter, not Health data. It chooses the shorter clock shift using both airports’ UTC offsets at arrival, including the date line. The last three eligible nights move by at most 45 minutes per night, conserving elapsed sleep through clock changes. This conservative rule, the three-hour departure buffer and the 7–12-hour adult routine range are app heuristics, not CDC prescriptions. No prediction of individual circadian phase or guarantee of avoiding jet lag. [CDC Yellow Book: Jet Lag Disorder](https://www.cdc.gov/yellow-book/hcp/travel-air-sea/jet-lag-disorder.html).

**Optional tracking** sends only the confirmed operating ICAO callsign in the request path to [adsb.lol](https://www.adsb.lol/docs/open-data/api/), which can also see the requesting IP. Data © adsb.lol contributors, [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). The keyless tier allows 500 requests per IP per day. Starboard checks about every 195 seconds during scheduled hours while the selected flight is open in the foreground. It respects rate-limit responses. No background tracking or persisted location history.

The user must verify the radio callsign: a ticket number or codeshare does not establish it. A single exact match pins an aircraft address for the current tracking session. No match, multiple matches, a changed aircraft, a fix older than four minutes or an unavailable feed falls back to elapsed scheduled time. Live progress estimates route fraction from great-circle distances to both airports, not the actual flight path. Time left is always scheduled. No airline status, cancellation or delay feed. Not for navigation.

`Starboard/Airports.csv` contains IATA codes, coordinates and time-zone identifiers extracted from [mwgg/Airports](https://github.com/mwgg/Airports), under the [MIT license](Airports-LICENSE.txt). Coverage and time-zone assignments can be incomplete; check the zones against the itinerary.

Run schedule checks from this directory on macOS:

```sh
xcrun swiftc Starboard/{Airport,Flight,Signal,SleepPlan}.swift Tests/main.swift -o /tmp/starboard-checks && /tmp/starboard-checks
dir=$(mktemp -d)
cp Starboard/Airports.csv "$dir/"
xcrun swiftc Starboard/{Airport,Flight,Booking,Receipt}.swift Tests/Bookings/main.swift -o "$dir/bookings" && "$dir/bookings"
```
