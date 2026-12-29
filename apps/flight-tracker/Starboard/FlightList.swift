import SwiftUI

struct FlightList: View {
    @Binding var flights: [Flight]
    @State var selected: String
    @Binding var shared: [Booking]
    @ObservedObject var inbox: Inbox
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Flight?
    @State private var importing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        save("")
                        dismiss()
                    } label: {
                        HStack {
                            Text("Lisbon → Tokyo")
                            Spacer()
                            Text("Demo").foregroundStyle(.secondary)
                            if selected.isEmpty { Image(systemName:"checkmark") }
                        }
                    }
                }
                Section {
                    NavigationLink {
                        InboxView(inbox:inbox)
                    } label: {
                        HStack {
                            Label(inbox.connected ? "Inbox" : "Connect Gmail",systemImage:"envelope.badge")
                            Spacer()
                            if inbox.busy { ProgressView() }
                            else if inbox.notice != nil { Image(systemName:"exclamationmark.triangle") }
                            else if !inbox.sync.reviews.isEmpty { Text("\(inbox.sync.reviews.count) to review") }
                        }
                    }
                }
                Section {
                    ForEach(flights) { flight in
                        Button {
                            save(flight.id.uuidString)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:5) {
                                    Text("\(flight.number) · \(flight.origin) → \(flight.destination)").bold()
                                    Text(flight.departure.localTime(in: flight.from?.zone ?? .current, dated:true))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selected == flight.id.uuidString { Image(systemName:"checkmark") }
                            }
                        }
                        .swipeActions {
                            Button("Delete",role:.destructive) {
                                flights.removeAll { $0.id == flight.id }
                                if selected == flight.id.uuidString { selected = "" }
                                save(selected)
                            }
                            Button("Edit") { editing = flight }.tint(.blue)
                        }
                    }
                    Button("Import booking",systemImage:"envelope") { importing = true }
                    Button("Add flight",systemImage:"plus") {
                        editing = Flight(id:UUID(),number:"",origin:"",destination:"",
                                         departure:Date(),arrival:Date().addingTimeInterval(7200))
                    }
                } footer: {
                    Text("Swipe to edit or delete. Flights are stored locally. Only flights with a tracking callsign request live positions. Window scenes are illustrated.")
                }
            }
            .navigationTitle("My flights")
            .refreshable { await inbox.refresh() }
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { importing = !shared.isEmpty }
            .onChange(of:shared.first?.id) { if !shared.isEmpty { importing = true } }
            .sheet(isPresented:$importing,onDismiss:{ shared = [] }) {
                ImportView(flights:flights,bookings:shared) { additions in
                    guard let first = additions.first else { return }
                    flights.insert(contentsOf:additions.filter { flight in
                        !flights.contains(where:Booking(flight:flight).duplicates)
                    },at:0)
                    selected = first.id.uuidString
                    save(selected)
                    importing = false
                }
            }
            .sheet(item:$editing) { flight in
                Editor(draft:flight) { updated in
                    flights.removeAll { $0.id == updated.id }
                    flights.insert(updated,at:0)
                    save(updated.id.uuidString)
                    editing = nil
                    dismiss()
                }
            }
        }
    }
}

struct Editor: View {
    @State var draft: Flight
    let save: (Flight) -> Void
    @Environment(\.dismiss) private var dismiss

    private var cleaned: Flight {
        var flight = draft
        for key in [\Flight.number, \Flight.origin, \Flight.destination] {
            flight[keyPath:key] = flight[keyPath:key].trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        }
        let code = draft.callsign?.trimmingCharacters(in:.whitespacesAndNewlines).uppercased() ?? ""
        flight.callsign = code.isEmpty ? nil : code
        return flight
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Flight number",text:$draft.number)
                    TextField("From · airport code",text:$draft.origin)
                    TextField("To · airport code",text:$draft.destination)
                }.textInputAutocapitalization(.characters).autocorrectionDisabled()
                Section("Local airport times") {
                    DatePicker("Departure",selection:$draft.departure)
                        .environment(\.timeZone, cleaned.from?.zone ?? .current)
                    Text(cleaned.from?.zone.identifier ?? "Enter a valid origin IATA code").font(.caption)
                    DatePicker("Arrival",selection:$draft.arrival)
                        .environment(\.timeZone, cleaned.to?.zone ?? .current)
                    Text(cleaned.to?.zone.identifier ?? "Enter a valid destination IATA code").font(.caption)
                    if draft.duration < 60 { Text("Arrival must follow departure. Check both local dates.").foregroundStyle(.red) }
                }
                Section {
                    TextField("ICAO callsign · optional", text: Binding(get: { draft.callsign ?? "" },
                                                                         set: { draft.callsign = $0 }))
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                } header: {
                    Text("Live tracking")
                } footer: {
                    Text("Enter the operating aircraft’s confirmed radio callsign (e.g. BAW9HL), not the ticket number or codeshare. This sends the callsign to adsb.lol while viewing this flight during scheduled hours. Leave blank for offline use.")
                }
            }
            .navigationTitle("Flight schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") {
                        var flight = cleaned
                        flight.planStart = nil
                        save(flight)
                    }.disabled(!cleaned.isValid || cleaned.from == nil || cleaned.to == nil ||
                               (cleaned.callsign.map { !Signal.valid($0) } ?? false))
                }
            }
        }
    }
}
