import SwiftUI

@main
struct ShioriApp: App {
    var body: some Scene { WindowGroup { Text("probe \(probe())") } }
}
func probe() -> String {
    guard let url = Bundle.main.url(forResource: "alice-rackham", withExtension: "epub", subdirectory: "Samples") else { return "none" }
    do {
        let b = try Book(url: url)
        let c = try b.chapter(2)
        try c.layOut(Data("{\"version\":1}".utf8), size: CGSize(width: 393, height: 852))
        return "\(b.info.metadata.title) \(c.pages) \(c.image(page: 0, marks: [], size: CGSize(width: 393, height: 852), scale: 3) != nil)"
    } catch { return "\(error)" }
}
