import XCTest

final class RemoteUITests: XCTestCase {
    @MainActor
    func testWorkspace() throws { try exercise(activity: false) }

    @MainActor
    func testWorkspaceActivity() throws { try exercise(activity: true) }

    @MainActor
    private func exercise(activity: Bool) throws {
        continueAfterFailure = false
        guard let file = Bundle(for: type(of: self)).url(forResource: "LocalFixture", withExtension: "plist"),
              let config = NSDictionary(contentsOf: file) as? [String: String],
              let url = config["origin"], let credential = config["credential"] else {
            throw XCTSkip("This suite needs a temporary loopback host from tests/mobile_fixture.py")
        }
        let app = XCUIApplication()
        if app.state != .notRunning { app.terminate() }
        let monitor = addUIInterruptionMonitor(withDescription: "Decline password storage for the temporary device") { popup in
            let decline = popup.buttons["Not Now"].firstMatch
            guard popup.staticTexts["Save Password?"].exists || popup.label.contains("Save Password") else { return false }
            guard decline.isHittable else { return false }
            decline.tap()
            return true
        }
        defer {
            removeUIInterruptionMonitor(monitor)
            app.terminate()
        }
        app.launch()
        func declinePasswordSave() {
            // iOS can present the system sheet after the app already navigated.
            // It may live in SpringBoard or in the app's remote view hierarchy.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            for ui in [springboard, app] {
                let decline = ui.buttons["Not Now"].firstMatch
                if decline.waitForExistence(timeout: 3), decline.isHittable,
                   ui.staticTexts["Save Password?"].exists || ui.buttons["Save"].exists {
                    decline.tap()
                    break
                }
            }
        }
        var signedIn = false
        func control(_ id: String) -> XCUIElement {
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            if !element.waitForExistence(timeout: 18) {
                if signedIn { shot(activity ? "activity-failure" : "failure") }
                XCTFail("Expected \(id)")
            }
            return element
        }
        func fill(_ id: String, _ value: String) {
            let element = control(id)
            element.tap()
            element.typeText(value)
        }
        func shot(_ name: String) {
            let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            image.name = "aster-" + name
            image.lifetime = .keepAlways
            add(image)
        }

        fill("origin", url)
        fill("bearer", credential)
        control("connect").tap()
        declinePasswordSave()
        _ = control("openSession")
        signedIn = true
        if activity {
            control("inbox").tap()
            declinePasswordSave()
            _ = control("notice.WorkflowQuestion")
            shot("inbox")
            control("notice.WorkflowQuestion").tap()
            fill("workflowAnswer", "core")
            shot("question")
            control("submitAnswer").tap()
            XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 18))
            app.navigationBars.buttons.firstMatch.tap()
            _ = control("notice.WorkflowCompleted")
            app.navigationBars.buttons.firstMatch.tap()
            control("usage").tap()
            XCTAssertTrue(app.staticTexts["每日用量"].waitForExistence(timeout: 18))
            shot("usage")
            app.navigationBars.buttons.firstMatch.tap()
            control("agents").tap()
            control("drain.local").tap()
            _ = control("resume.local")
            shot("agents")
            control("resume.local").tap()
            _ = control("drain.local")
            let create = app.buttons["createAgent.steering"]
            if !create.exists || !create.isHittable { app.swipeUp() }
            control("createAgent.steering").tap()
            fill("sessionTitle", "Steering")
            control("saveSession").tap()
            fill("prompt", "one")
            control("send").tap()
            _ = control("steer")
            fill("prompt", "ReviewTests")
            control("steer").tap()
            _ = control("receipt.injected")
            XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 18))
            shot("steering")
            return
        }
        shot("board")
        control("openSession").tap()
        _ = control("workspace")
        declinePasswordSave()
        shot("opened")
        control("library").tap()
        _ = control("attachNote")
        shot("library")
        control("attachNote").tap()
        _ = control("removeNote")
        control("notesDone").tap()
        fill("prompt", "Review")
        control("send").tap()
        XCTAssertTrue(app.staticTexts["已完成"].waitForExistence(timeout: 18))
        shot("thread")
        control("workspace").tap()
        control("item.README.md").tap()
        let editor = control("editor")
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.06)).tap()
        editor.typeText("Ready")
        control("requestEdit").tap()
        _ = control("approve")
        shot("approval")
        control("approve").tap()
        control("workspace").tap()
        control("terminals").tap()
        control("newTerminal").tap()
        _ = control("terminalSize")
        fill("terminalInput", "pwd")
        control("terminalSend").tap()
        control("terminalOptions").tap()
        app.buttons["40 × 18"].firstMatch.tap()
        let size = control("terminalSize")
        let resized = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '40 × 18'"), object: size)
        XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 15), .completed)
        shot("terminal")
    }
}
