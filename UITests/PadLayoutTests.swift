import UIKit
import XCTest

final class PadLayoutTests: XCTestCase {
    func testSessionControlStaysReachableAcrossIPadRotations() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "iPad layout check")
        let app = XCUIApplication()
        app.launch()
        let done = app.buttons["onboarding.done"]
        if done.waitForExistence(timeout: 4) { done.tap() }
        let start = app.buttons["session.start"]
        defer { XCUIDevice.shared.orientation = .portrait }
        for orientation: UIDeviceOrientation in [.landscapeLeft, .portraitUpsideDown, .landscapeRight, .portrait] {
            XCUIDevice.shared.orientation = orientation
            let layout = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let frame = app.windows.firstMatch.frame
                return (frame.width > frame.height) == orientation.isLandscape && start.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [layout], timeout: 10), .completed, "Orientation: \(orientation.rawValue)")
        }

    }
}

final class ModelPickerPresentationTests: XCTestCase {
    func testAllFiveOfflineProfilesAreBuiltIn() {
        let app = XCUIApplication()
        app.launch()
        let done = app.buttons["onboarding.done"]
        if done.waitForExistence(timeout: 4) { done.tap() }
        let models = app.buttons["session.model"]
        XCTAssertTrue(models.waitForExistence(timeout: 10))
        models.tap()
        for id in ["english.fast", "english.live", "english.accurate", "hindiEnglish.fast", "hindiEnglish.accurate"] {
            let row = app.buttons["models.\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.label.contains("Built in"), row.label)
        }
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "offline-models"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
