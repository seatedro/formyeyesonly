import BackgroundTasks
import SwiftUI

@MainActor
final class Inbox: ObservableObject {
    static let shared = Inbox()
    static let taskID = "ro.seated.starboard.inbox"
    @Published var flights: [Flight] {
        didSet {
            if let encoded = try? JSONEncoder().encode(flights) {
                UserDefaults.standard.set(encoded,forKey:"flights")
            }
        }
    }
    @Published private(set) var sync: MailSync {
        didSet {
            if let encoded = try? JSONEncoder().encode(sync) {
                UserDefaults.standard.set(encoded,forKey:"mailSync")
            }
        }
    }
    @Published private(set) var connected: Bool
    @Published private(set) var busy = false
    @Published var notice: String?
    @Published var revokeFailed = false
    private var provider: MailProvider?
    private var active: Task<[MailCandidate],Error>?
    private var generation = UUID()

    private init() {
        let defaults = UserDefaults.standard
        flights = (try? JSONDecoder().decode([Flight].self,from:defaults.data(forKey:"flights") ?? Data())) ?? []
        sync = (try? JSONDecoder().decode(MailSync.self,from:defaults.data(forKey:"mailSync") ?? Data())) ?? MailSync()
        if defaults.bool(forKey:"gmailEnabled"), let token = MailToken.read() {
            provider = Gmail(refresh:token)
            connected = true
        } else {
            connected = false
        }
    }

    func connect() async {
        guard !busy, !connected, Gmail.configured,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where:{ $0.activationState == .foregroundActive })?.keyWindow else { return }
        busy = true
        notice = nil
        do {
            let token = try await GmailSignIn(window:window).authorize()
            try MailToken.clear()
            try MailToken.store(token)
            UserDefaults.standard.set(true,forKey:"gmailEnabled")
            provider = Gmail(refresh:token)
            connected = true
            revokeFailed = false
            sync = MailSync()
        } catch is CancellationError {
        } catch {
            notice = "Couldn’t connect Gmail. Check access and try again."
        }
        busy = false
        if connected { await refresh() }
    }

    func disconnect() async {
        guard let provider else { return }
        do { try MailToken.clear() }
        catch { notice = "Couldn’t remove the local sign-in. Unlock the phone and try again."; return }
        generation = UUID()
        active?.cancel()
        active = nil
        UserDefaults.standard.removeObject(forKey:"gmailEnabled")
        self.provider = nil
        connected = false
        busy = true
        notice = nil
        sync = MailSync()
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier:Self.taskID)
        do { try await provider.revoke() }
        catch { revokeFailed = true }
        busy = false
    }

    private func schedule() {
        let request = BGAppRefreshTaskRequest(identifier:Self.taskID)
        request.earliestBeginDate = Date().addingTimeInterval(3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func refresh(automatic: Bool = false) async {
        guard let provider, !busy else { return }
        schedule()
        let now = Date()
        if automatic, let checked = sync.checked, now.timeIntervalSince(checked) < 300 { return }
        let session = generation
        busy = true
        defer { if session == generation { busy = false; active = nil } }
        notice = nil
        let since = sync.checked?.addingTimeInterval(-3600) ?? now.addingTimeInterval(-180*86400)
        do {
            let excluded = Set(sync.processed.keys)
            let fetch = Task { try await provider.messages(since:since,excluding:excluded) }
            active = fetch
            let mail = try await withTaskCancellationHandler {
                try await fetch.value
            } onCancel: { fetch.cancel() }
            guard generation == session, !Task.isCancelled else { return }
            var current = flights
            sync.apply(mail,to:&current,at:now)
            if sync.added > 0 {
                if flights.isEmpty, let next = current.first {
                    UserDefaults.standard.set(next.id.uuidString,forKey:"selected")
                }
                flights = current
            }
        } catch {
            guard generation == session, !Task.isCancelled else { return }
            switch error {
            case MailFailure.signIn: notice = "Gmail access expired. Disconnect and connect again."
            case MailFailure.tooMany: notice = "Too many matching emails to check in one pass."
            default: notice = "Couldn’t check Gmail. Your saved flights haven’t changed."
            }
        }
    }

    func resolve(_ review: MailReview, replacingWith replacement: Flight? = nil, remove: Bool = false) {
        if let original = review.original, remove || replacement != nil {
            guard let index = flights.firstIndex(where:{ $0.id == original.id }),
                  flights[index].departure == original.departure, flights[index].arrival == original.arrival else {
                notice = "The saved flight changed. Check it in My flights."
                return
            }
            if let replacement {
                flights[index] = Flight(id:original.id,number:replacement.number,origin:replacement.origin,
                                        destination:replacement.destination,departure:replacement.departure,
                                        arrival:replacement.arrival,callsign:replacement.callsign)
            } else {
                flights.remove(at:index)
                if UserDefaults.standard.string(forKey:"selected") == original.id.uuidString {
                    UserDefaults.standard.removeObject(forKey:"selected")
                }
            }
        } else if let replacement, !flights.contains(where:Booking(flight:replacement).duplicates) {
            flights.insert(replacement,at:0)
        }
        sync.reviews.removeAll { $0.id == review.id }
    }
}

struct InboxView: View {
    @ObservedObject var inbox: Inbox
    @State private var disconnect = false
    @State private var editing: MailReview?
    @State private var removing: MailReview?

    var body: some View {
        List {
            Section {
                if inbox.connected {
                    Button("Check now",systemImage:"arrow.clockwise") {
                        Task { await inbox.refresh() }
                    }.disabled(inbox.busy)
                    if let checked = inbox.sync.checked {
                        Text("Last checked \(checked.formatted()) · \(inbox.sync.added) added")
                            .font(.subheadline)
                    }
                } else {
                    Button("Connect Gmail",systemImage:"envelope") {
                        Task { await inbox.connect() }
                    }.disabled(inbox.busy || !Gmail.configured)
                    if !Gmail.configured {
                        Text("This build needs a Google iOS client ID to connect Gmail.")
                    }
                }
                if inbox.busy { ProgressView() }
                if let notice = inbox.notice { Text(notice) }
                if inbox.revokeFailed {
                    Link("Disconnected here. Remove access at Google.",destination:URL(string:"https://myaccount.google.com/connections")!)
                }
            } footer: {
                if inbox.connected {
                    Text("Checks when you open Starboard and when iOS allows background refresh. Changes and cancellations need your approval.")
                } else {
                    Text("Google grants read-only access to your entire mailbox. Starboard searches 180 days of booking-related subjects, then checks for new mail. It reads matching messages and itinerary PDFs on this iPhone. Only schedules and sync status are kept. Confirmed flights are added automatically, without live tracking.")
                }
            }
            if !inbox.sync.reviews.isEmpty {
                Section("Check against your email") {
                    ForEach(inbox.sync.reviews) { review in
                        VStack(alignment:.leading,spacing:8) {
                            Text(review.reason.rawValue).bold()
                            Text("Received \(review.received.formatted())").font(.caption)
                            if let original = review.original {
                                Text("Saved · " + describe(original))
                            }
                            if let booking = review.booking {
                                Text(describe(booking.flight))
                                if let warning = booking.warning { Text(warning) }
                                if review.reason != .cancelled {
                                    Button(review.original == nil ? "Review flight" : "Review replacement") {
                                        editing = review
                                    }
                                }
                            }
                            if review.reason == .cancelled, review.original != nil {
                                Button("Remove saved flight",role:.destructive) { removing = review }
                            }
                            Button("Dismiss") { inbox.resolve(review) }
                        }.buttonStyle(.borderless)
                    }
                }
            }
            if inbox.connected {
                Button("Disconnect and revoke access",role:.destructive) { disconnect = true }
            }
        }
        .navigationTitle("Inbox")
        .refreshable { await inbox.refresh() }
        .sheet(item:$editing) { item in
            if let booking = item.booking {
                Editor(draft:booking.flight) { flight in
                    inbox.resolve(item,replacingWith:flight)
                    editing = nil
                }
            }
        }
        .confirmationDialog("Remove this flight from My flights?",isPresented:Binding(
            get:{ removing != nil },set:{ if !$0 { removing = nil } }),titleVisibility:.visible,presenting:removing) { item in
                Button("Remove flight",role:.destructive) { inbox.resolve(item,remove:true) }
        }
        .confirmationDialog("Keep saved flights and stop checking Gmail? Pending reviews will be cleared.",
                            isPresented:$disconnect,titleVisibility:.visible) {
            Button("Disconnect",role:.destructive) { Task { await inbox.disconnect() } }
        }
    }

    private func describe(_ flight: Flight) -> String {
        "\(flight.number) · \(flight.origin) → \(flight.destination)\n" +
        flight.departure.localTime(in:flight.from?.zone ?? .current,dated:true) + " → " +
        flight.arrival.localTime(in:flight.to?.zone ?? .current,dated:true)
    }
}
