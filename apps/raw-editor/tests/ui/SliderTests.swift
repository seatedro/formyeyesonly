import XCTest

/// Drags the real sliders. Needs `-open` photos in the app's Documents; see the README.
final class SliderTests: XCTestCase {
    @MainActor
    func testSlidersChangeThePhotoAndAreRemembered() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-open", "sony-a7iii.arw"]
        app.launch()
        let exposure = app.sliders["Exposure"]
        XCTAssert(exposure.waitForExistence(timeout: 10))
        try XCTSkipUnless(app.staticTexts["sony-a7iii.arw  6000 x 4000"].waitForExistence(timeout: 20), "copy the sample into the app first")
        app.buttons["Reset"].tap()
        keep(app.screenshot(), "before")
        let neutral = exposure.value as? String
        exposure.adjust(toNormalizedSliderPosition: 0.62)
        app.sliders["Highlights"].adjust(toNormalizedSliderPosition: 0.15)
        app.sliders["Shadows"].adjust(toNormalizedSliderPosition: 0.75)
        app.sliders["Temperature"].adjust(toNormalizedSliderPosition: 0.28)
        let moved = exposure.value as? String
        XCTAssertNotEqual(moved, neutral)
        keep(app.screenshot(), "after")
        sleep(1)
        app.terminate()
        app.launch()
        XCTAssert(app.staticTexts["sony-a7iii.arw  6000 x 4000"].waitForExistence(timeout: 20))
        XCTAssertEqual(exposure.value as? String, moved)
        app.buttons["Reset"].tap()
        sleep(1)
    }

    @MainActor
    private func keep(_ screenshot: XCUIScreenshot, _ name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
