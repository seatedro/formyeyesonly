import SwiftUI

struct SleepView: View {
    let flight: Flight
    @AppStorage("usualBed") private var bed = 23 * 60
    @AppStorage("usualWake") private var wake = 7 * 60
    @AppStorage("routineChanged") private var changed = 0.0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 60)) { tick in
                List {
                    if let from = flight.from, let to = flight.to {
                        let start = max(flight.planStart ?? tick.date, Date(timeIntervalSince1970: changed))
                        let plan = SleepPlan(origin: from.zone, destination: to.zone, departure: flight.departure,
                                             arrival: flight.arrival, bedtime: bed, wakeTime: wake, start: start)
                        Section {
                            HStack {
                                Text("\(flight.origin) → \(flight.destination)").bold()
                                Spacer()
                                Text(flight.departure.localTime(in: from.zone, dated: true))
                            }
                            DatePicker("Usual bedtime", selection: clock($bed), displayedComponents: .hourAndMinute)
                            DatePicker("Usual wake-up", selection: clock($wake), displayedComponents: .hourAndMinute)
                        } footer: {
                            Text("Use your usual sleep hours in \(from.zone.identifier). This routine applies to all flights.")
                        }
                        if tick.date >= flight.departure {
                            Text("The scheduled departure has passed. There’s no preflight adjustment left to make.")
                        } else if !(420...720).contains(plan.duration) {
                            Text("This adult guide supports 7–12 hours of sleep. Protect enough rest rather than shortening a night to shift your clock.")
                        } else {
                            guidance(plan, now: tick.date, zone: from.zone)
                        }
                    } else {
                        Text("Edit the flight and enter both three-letter airport codes to identify local time zones.")
                    }
                    Section {
                        Link("CDC Yellow Book · Jet Lag Disorder",
                             destination: URL(string:"https://www.cdc.gov/yellow-book/hcp/travel-air-sea/jet-lag-disorder.html")!)
                    } footer: {
                        Text("General travel guidance for adults, not medical advice. Gradual changes may ease jet lag, not prevent it.")
                    }
                }
            }
            .navigationTitle("Sleep plan")
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func clock(_ value: Binding<Int>) -> Binding<Date> {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let base = calendar.startOfDay(for: Date(timeIntervalSince1970: 1705363200))
        return Binding {
            base.addingTimeInterval(TimeInterval(value.wrappedValue * 60))
        } set: { time in
            value.wrappedValue = calendar.component(.hour, from: time)*60 + calendar.component(.minute, from: time)
            changed = Date().timeIntervalSince1970
        }
    }

    @ViewBuilder private func guidance(_ plan: SleepPlan, now: Date, zone: TimeZone) -> some View {
        let upcoming = plan.nights.filter { $0.bed >= now }
        let advance = plan.shift > 0
        let hold = plan.shift == 0 || (plan.early && !advance)
        Section {
            if upcoming.isEmpty {
                Text("Too little time for another full night. Keep your usual sleep when possible and prioritize rest over a last-minute shift.")
            } else {
                ForEach(upcoming, id:\.bed) { night in
                    VStack(spacing: 8) {
                        LabeledContent("Bed", value: night.bed.localTime(in: zone, dated: true))
                        LabeledContent("Wake", value: night.wake.localTime(in: zone, dated: true))
                    }.font(.subheadline.monospacedDigit())
                }
            }
        } header: {
            Text("Before departure · \(flight.origin) time")
        } footer: {
            Text("Allow at least three hours before departure. Adjust for your actual check-in and travel time. Clock changes can affect the times shown.")
        }
        Section("Why these times") {
            if plan.shift == 0 {
                Text("Your clocks line up. Keep your regular hours, even if the calendar date changes.")
            } else {
                let amount = abs(plan.shift)
                let difference = amount % 60 == 0 ? "\(amount/60) h" : "\(amount/60) h \(amount%60) min"
                Text("The destination clock is \(difference) \(advance ? "ahead" : "behind") on a 24-hour clock. \(hold ? "Keep your usual routine to protect rest before an early flight." : "Ease into it by sleeping up to 45 minutes \(advance ? "earlier" : "later") each night for up to three nights.")")
                if !hold && !upcoming.isEmpty {
                    Text(advance ? "Seek daylight after waking. Dim the lights before bed." :
                         "Get some late afternoon or early evening daylight to help stay up a little later.")
                }
            }
            if plan.early {
                Text("Your flight leaves too early for a full final night on this routine. That night is omitted. Avoid staying up later; make time for rest before leaving.")
            }
        }
    }
}
