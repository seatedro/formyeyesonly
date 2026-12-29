import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    private let label = UILabel()
    private let send = UIButton(configuration:.filled())
    private var bookings = [Booking]()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        label.font = .preferredFont(forTextStyle:.headline)
        label.numberOfLines = 0
        label.textAlignment = .center
        label.text = "Reading itinerary…"
        send.setTitle("Send to Starboard",for:.normal)
        send.isHidden = true
        send.addTarget(self,action:#selector(submit),for:.touchUpInside)
        let close = UIButton(configuration:.plain())
        close.setTitle("Close",for:.normal)
        close.addTarget(self,action:#selector(finish),for:.touchUpInside)
        let stack = UIStackView(arrangedSubviews:[label,send,close])
        stack.axis = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo:view.safeAreaLayoutGuide.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo:view.leadingAnchor,constant:28),
            stack.trailingAnchor.constraint(equalTo:view.trailingAnchor,constant:-28)
        ])
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = item.attachments?.first,
              let type = provider.registeredTypeIdentifiers.first(where:{
                  guard let t = UTType($0) else { return false }
                  return t.conforms(to:.pdf) || t.conforms(to:.plainText) || t.conforms(to:.emailMessage)
              }) else { display([]); return }
        provider.loadDataRepresentation(forTypeIdentifier:type) { data, _ in
            let found = data.map(Receipt.read) ?? []
            DispatchQueue.main.async { self.display(found) }
        }
    }

    private func display(_ found: [Booking]) {
        bookings = found
        send.isHidden = found.isEmpty
        label.text = found.isEmpty ? "No complete flights found. Try pasting the itinerary in My flights → Import booking." :
            "Found \(found.count) flight\(found.count == 1 ? "" : "s").\n\nOnly schedule details will be queued on this iPhone. Open Starboard to review and save."
    }

    @objc private func submit() {
        switch BookingInbox.send(bookings) {
        case errSecSuccess: finish()
        case errSecDuplicateItem:
            label.text = "Open Starboard to review your previous booking, then share again."
        default:
            label.text = "Couldn’t send. Paste or choose the file in My flights → Import booking."
        }
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems:nil)
    }
}
