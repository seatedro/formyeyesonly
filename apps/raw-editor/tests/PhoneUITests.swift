import XCTest

/// Uses the app as a person would. scripts/phone-ui.sh puts a folder named Shoot in "On My iPhone" first.
@MainActor final class PhoneUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func tile(_ name: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    /// The whole way through: choose a folder outside the app, edit, crop, rate, and find it again next time.
    func testEditsAFolderFromFiles() {
        app.launch()
        XCTAssert(app.buttons["Choose a folder"].waitForExistence(timeout: 10))
        keep("1-welcome")
        app.buttons["Choose a folder"].tap()
        let shoot = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Shoot'")).firstMatch
        if !shoot.waitForExistence(timeout: 8) {
            if app.buttons["Browse"].exists { app.buttons["Browse"].firstMatch.tap() }
            let local = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'On My iPhone'")).firstMatch
            if local.waitForExistence(timeout: 5) { local.tap() }
        }
        XCTAssert(shoot.waitForExistence(timeout: 8), app.debugDescription)
        // Files opens at the folder used last, which may be Shoot itself.
        if !tile("canon-eos-r6").waitForExistence(timeout: 2) { shoot.tap() }
        app.buttons["Open"].firstMatch.tap()

        XCTAssert(tile("canon-eos-r6.cr3").waitForExistence(timeout: 15))
        sleep(6)
        keep("2-grid")
        tile("canon-eos-r6.cr3").tap()
        let photo = app.descendants(matching: .any)["photo"].firstMatch
        XCTAssert(photo.waitForExistence(timeout: 5))
        sleep(3)
        let dial = app.descendants(matching: .any)["dial"].firstMatch
        XCTAssertEqual(dial.value as? String, "0.00")
        dial.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.7)).press(forDuration: 0.05, thenDragTo: dial.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.7)))
        XCTAssert((dial.value as? String ?? "").hasPrefix("+"), "\(dial.value ?? "")")
        keep("3-develop")
        app.buttons["Undo"].tap()
        XCTAssertEqual(dial.value as? String, "0.00")
        app.buttons["Redo"].tap()
        XCTAssertNotEqual(dial.value as? String, "0.00")

        app.buttons["Curve"].tap()
        let curve = app.descendants(matching: .any)["curve"].firstMatch
        curve.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.72)).press(forDuration: 0.1, thenDragTo: curve.coordinate(withNormalizedOffset: CGVector(dx: 0.27, dy: 0.8)))
        XCTAssert(app.buttons["Clear"].waitForExistence(timeout: 2))
        keep("4-curve")

        app.buttons["Crop"].tap()
        photo.pinch(withScale: 1.5, velocity: 1)
        photo.swipeLeft(velocity: .slow)
        keep("5-crop")
        app.buttons["Done"].tap()

        photo.doubleTap()
        sleep(3)
        keep("6-full-size")
        photo.doubleTap()

        app.buttons["Rate"].tap()
        app.buttons["4 stars"].tap()
        keep("7-rate")
        app.buttons["Presets"].tap()
        app.buttons["Save preset"].tap()
        XCTAssert(app.textFields["Name"].waitForExistence(timeout: 3))
        app.textFields["Name"].typeText("Clay")
        keep("8-save-preset")
        app.buttons["Save"].tap()
        XCTAssert(app.buttons["Clay"].waitForExistence(timeout: 3))

        photo.swipeLeft(velocity: .fast)
        XCTAssert(app.navigationBars["fujifilm-x-t4.raf"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()

        app.buttons["Select"].tap()
        tile("nikon-d850.nef").tap()
        tile("sony-a7iii.arw").tap()
        XCTAssert(app.navigationBars["2 selected"].waitForExistence(timeout: 2))
        app.buttons["Presets"].tap()
        app.buttons["Clay"].tap()
        sleep(1)
        keep("9-select")
        app.buttons["Export"].tap()
        XCTAssert(app.navigationBars["Export 2 photos"].waitForExistence(timeout: 3))
        keep("10-export")
        app.navigationBars["Export 2 photos"].buttons["Export"].tap()
        XCTAssert(app.descendants(matching: .any)["ActivityListView"].firstMatch.waitForExistence(timeout: 30))
        sleep(1)
        keep("11-share")

        app.terminate()
        app.launch()
        XCTAssert(tile("canon-eos-r6.cr3, 4 stars").waitForExistence(timeout: 15), "the folder should open again by itself")
    }
}
