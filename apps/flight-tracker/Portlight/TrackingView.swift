import SwiftUI

struct TrackingView: View {
    let flight: Flight
    let signal: Signal
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("ICAO callsign", value: flight.callsign ?? "Not set")
                    LabeledContent("Source", value: signal.title)
                    if let fix = signal.fix, let from = flight.from, let to = flight.to {
                        LabeledContent("Aircraft", value: fix.hex.uppercased())
                        LabeledContent("Position", value: String(format: "%.4f°, %.4f°", fix.lat, fix.lon))
                        LabeledContent("Barometric altitude", value: fix.altitude)
                        LabeledContent("Position time", value: fix.time.formatted(date:.omitted,time:.standard))
                        LabeledContent("Route estimate", value: "\(Int(fix.progress(from:from,to:to)*100))%")
                    } else {
                        if case let .stale(time) = signal {
                            LabeledContent("Old position", value: time.formatted(date:.abbreviated,time:.standard))
                        }
                        Text("Using the schedule. Positions require a unique matching callsign during scheduled hours and a report no more than four minutes old. Coverage varies.")
                    }
                } footer: {
                    Text("A callsign identifies a broadcast, not your booking. Verify the operating flight. The plane uses distance from origin divided by the sum of distances to each airport. Time left is scheduled, not a live arrival prediction.")
                }
                Section {
                    Link("Aircraft data · adsb.lol", destination: URL(string:"https://www.adsb.lol/")!)
                    Link("Open Database License 1.0", destination: URL(string:"https://opendatacommons.org/licenses/odbl/1-0/")!)
                } footer: {
                    Text("Checks about every 3¼ minutes while viewing this flight. Not for navigation.")
                }
            }
            .navigationTitle("Tracking")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}
