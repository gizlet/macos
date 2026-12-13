import SwiftUI
@testable import GizletUI
import Testing

@MainActor struct CardDoneViewTests {
    /// A long list must not push the title and the Done / Eject Again controls outside the detail pane.
    @Test func manyAppsFitTheDetailPane() throws {
        let model = englishModel(try scratchRoot())
        let apps = (1...60).map { index in
            CardModel.AppResult(id: "app-\(index)", name: "Example \(index)", action: .install,
                                version: "1.0", status: .done, starred: true)
        }
        let size = CGSize(width: 416, height: 548)
        for warning in [nil, "The card is in use by Finder", String(repeating: "In use. ", count: 160)] {
            let done = CardModel.Done(title: "SD Card is written and verified", detail: "The apps are installed.",
                                      apps: apps, ejectProblem: warning)
            let host = NSHostingController(rootView: CardDoneView(done: done).environment(model))
            let fitted = host.sizeThatFits(in: size)
            #expect(fitted.height <= size.height)
            #expect(fitted.width <= size.width)
        }
    }
}
