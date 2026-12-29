import SwiftUI

struct FlightList: View {
    @State var flights: [Flight]
    @State var selected: String
    let save: ([Flight], String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Flight?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        save(flights,"")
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
                    ForEach(flights) { flight in
                        Button {
                            save(flights,flight.id.uuidString)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:5) {
                                    Text("\(flight.number) · \(flight.origin) → \(flight.destination)").bold()
                                    Text(flight.departure.formatted(date:.abbreviated,time:.shortened))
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
                                save(flights,selected)
                            }
                            Button("Edit") { editing = flight }.tint(.blue)
                        }
                    }
                    Button("Add flight",systemImage:"plus") {
                        editing = Flight(id:UUID(),number:"",origin:"",destination:"",
                                         departure:Date(),arrival:Date().addingTimeInterval(7200))
                    }
                } footer: {
                    Text("Saved on this iPhone. Progress follows your schedule, not live aircraft data. Views are illustrated. Swipe a flight to edit or delete.")
                }
            }
            .navigationTitle("My flights")
            .toolbar { Button("Done") { dismiss() } }
            .sheet(item:$editing) { flight in
                Editor(draft:flight) { updated in
                    flights.removeAll { $0.id == updated.id }
                    flights.insert(updated,at:0)
                    save(flights,updated.id.uuidString)
                    editing = nil
                    dismiss()
                }
            }
        }
    }
}

private struct Editor: View {
    @State var draft: Flight
    let save: (Flight) -> Void
    @Environment(\.dismiss) private var dismiss

    private var cleaned: Flight {
        var flight = draft
        for key in [\Flight.number, \Flight.origin, \Flight.destination] {
            flight[keyPath:key] = flight[keyPath:key].trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        }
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
                Section {
                    DatePicker("Departure",selection:$draft.departure)
                    DatePicker("Arrival",selection:$draft.arrival)
                } footer: {
                    Text("Use device time (\(TimeZone.current.identifier)) for both dates. Arrival must be after departure.")
                }
            }
            .navigationTitle("Flight schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("Save") { save(cleaned) }.disabled(!cleaned.isValid)
                }
            }
        }
    }
}
