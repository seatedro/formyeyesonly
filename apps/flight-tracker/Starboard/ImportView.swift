import SwiftUI
import UniformTypeIdentifiers

struct ImportView: View {
    let flights: [Flight]
    @State var bookings: [Booking]
    let save: ([Flight]) -> Void
    @State private var text = ""
    @State private var reading = false
    @State private var picking = false
    @State private var failed = false
    @State private var editing: Booking?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var light: Light { Light(scheme == .dark ? 0.5 : 0) }

    private var additions: [Flight] {
        var result = [Flight]()
        for booking in bookings where !flights.contains(where:booking.duplicates)
            && !result.contains(where:booking.duplicates) {
            result.append(booking.flight)
        }
        return result
    }

    var body: some View {
        NavigationStack {
            List {
                if bookings.isEmpty {
                    Section {
                        TextField("Paste your booking confirmation",text:$text,axis:.vertical)
                            .lineLimit(4...8).autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        Button("Preview flights",systemImage:"airplane") {
                            let input = text
                            load { Booking.parse(input) }
                        }.disabled(text.isEmpty)
                        Button("Choose email or PDF",systemImage:"doc") { picking = true }
                    } footer: {
                        Text("Use confirmation text, an .eml file or a PDF with selectable text. Starboard reads it on this iPhone and keeps only the flights you save.")
                    }
                    if failed {
                        Text("No complete flights found. Paste just the itinerary, including flight numbers, airport codes, dates with years and both local times. Use files under 10 MB.")
                    }
                    if reading { ProgressView() }
                } else {
                    Section {
                        ForEach(bookings) { booking in
                            Button { editing = booking } label: {
                                row(booking)
                            }.buttonStyle(.plain)
                        }
                        .onDelete { bookings.remove(atOffsets:$0) }
                    } header: {
                        Text("Airport local times")
                    } footer: {
                        Text("Compare all legs with your booking. Some may be missing. Tap to edit or swipe to remove. Ticket numbers don’t enable live tracking.")
                    }
                    Section {
                        Button {
                            save(additions)
                        } label: {
                            Text(additions.count == 1 ? "Save flight" : "Save \(additions.count) flights").bold()
                        }.disabled(additions.isEmpty || bookings.contains { booking in
                            booking.warning != nil && additions.contains { $0.id == booking.id }
                        })
                        Button("Start over") { bookings = [] }
                    }
                }
            }
            .disabled(reading)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(bookings.isEmpty ? "Import booking" : "Review flights")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("Cancel") { dismiss() } } }
            .fileImporter(isPresented:$picking,allowedContentTypes:[.pdf,.plainText,UTType(filenameExtension:"eml") ?? .data]) { result in
                guard case let .success(url) = result else { failed = true; return }
                load { Receipt.read(url) }
            }
            .sheet(item:$editing) { booking in
                Editor(draft:booking.flight) { updated in
                    if let index = bookings.firstIndex(where:{ $0.id == booking.id }) {
                        bookings[index] = Booking(flight:updated)
                    }
                    editing = nil
                }
            }
        }
    }

    private func row(_ booking: Booking) -> some View {
        let f = booking.flight
        return VStack(alignment:.leading,spacing:6) {
            HStack {
                Text("\(f.origin) → \(f.destination)").font(.system(size:21,weight:.bold,design:.rounded))
                Spacer()
                Text(f.number).bold()
            }
            .foregroundStyle(light.ink).printed(light)
            Text("Departs  " + f.departure.localTime(in:f.from?.zone ?? .current,dated:true))
            Text("Arrives   " + f.arrival.localTime(in:f.to?.zone ?? .current,dated:true))
            if !additions.contains(where:{ $0.id == booking.id }) {
                Text("Already included · won’t save twice").bold()
            } else if let warning = booking.warning {
                Label(warning + " Tap to confirm.",systemImage:"exclamationmark.triangle").bold()
            }
        }
        .font(.subheadline).monospacedDigit().padding(.vertical,5)
        .foregroundStyle(.primary)
    }

    private func load(_ parse: @escaping @Sendable () -> [Booking]) {
        reading = true
        failed = false
        Task {
            bookings = await Task.detached(priority:.userInitiated,operation:parse).value
            failed = bookings.isEmpty
            if !failed { text = "" }
            reading = false
        }
    }
}
