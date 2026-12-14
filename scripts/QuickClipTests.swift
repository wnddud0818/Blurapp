import XCTest

final class QuickClipTests: XCTestCase {
    @MainActor func testSharing() throws {
        continueAfterFailure = false
        let clip = XCUIApplication(bundleIdentifier: "com.wnddud0818.BlurApp.Clip")
        clip.launchArguments = ["-clipSample"]
        clip.launch()
        let share = clip.buttons["clip.share"]
        XCTAssertTrue(share.waitForExistence(timeout: 25), clip.debugDescription)
        sleep(2)
        let first = clip.buttons["clip.region.0"].firstMatch
        XCTAssertTrue(first.exists)
        first.tap()
        sleep(1)
        XCTAssertEqual(first.value as? String, "보임")
        XCTAssertTrue(share.isEnabled)
        share.tap()
        let sheet = clip.otherElements["ActivityListView"]
        _ = sheet.waitForExistence(timeout: 10)
        sleep(2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(clip.otherElements["ActivityListView"].exists || clip.otherElements["ActivityListViewController"].exists || clip.buttons["복사"].exists || clip.buttons["Copy"].exists, clip.debugDescription)
    }
}
