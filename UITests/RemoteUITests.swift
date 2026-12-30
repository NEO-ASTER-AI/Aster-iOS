import XCTest
import UIKit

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
        // This is an expiring credential for the isolated simulator only.
        // Keep it off external clipboards and away from Password AutoFill.
        let pasteboard = UIPasteboard.general
        pasteboard.setItems([["public.utf8-plain-text": credential]], options: [
            .localOnly: true, .expirationDate: Date().addingTimeInterval(600)
        ])
        defer {
            pasteboard.items = []
            app.terminate()
        }
        app.launch()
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
        let paste = app.descendants(matching: .any).matching(identifier: "pasteBearer").firstMatch
        let pasteButton = paste.waitForExistence(timeout: 4) ? paste : app.buttons["Paste"].firstMatch
        XCTAssertTrue(pasteButton.waitForExistence(timeout: 10))
        pasteButton.tap()
        let connect = control("connect")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == YES"), object: connect)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        pasteboard.items = []
        connect.tap()
        _ = control("openSession")
        signedIn = true
        if activity {
            control("inbox").tap()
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
