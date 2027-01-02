import XCTest
import Foundation

final class RemoteUITests: XCTestCase {
    @MainActor
    func testWorkspace() async throws { try await exercise(activity: false) }

    @MainActor
    func testWorkspaceActivity() async throws { try await exercise(activity: true) }

    @MainActor
    private func exercise(activity: Bool) async throws {
        continueAfterFailure = false
        guard let file = Bundle(for: type(of: self)).url(forResource: "LocalFixture", withExtension: "plist"),
              let config = NSDictionary(contentsOf: file) as? [String: String],
              let url = config["origin"], let proof = config["proof"] else {
            throw XCTSkip("This suite needs a temporary loopback host from tests/mobile_fixture.py")
        }
        let app = XCUIApplication()
        if app.state != .notRunning { app.terminate() }
        defer { app.terminate() }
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

        // Exercise normal device registration, then reuse its Keychain entry
        // on the next app launch. Only this test bundle can ask the loopback
        // fixture for a fresh single-use ticket.
        let paired = app.buttons["pairedHost"].firstMatch
        if !paired.waitForExistence(timeout: 5) {
            var invitation = URLRequest(url: try XCTUnwrap(URL(string: url + "/fixture/invitation")))
            invitation.setValue("Bearer " + proof, forHTTPHeaderField: "Authorization")
            let (_, response) = try await URLSession.shared.data(for: invitation)
            guard let reply = response as? HTTPURLResponse, reply.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            // The host fixture opens the one-time aster://pair link via simctl.
            // On iOS 26 opening may still show SpringBoard confirmation and report
            // LSApplicationWorkspace error 115. The link only fills the form; the
            // user confirms the host below, which inviteLink verifies.
            let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
            let field = app.descendants(matching: .any).matching(identifier: "inviteLink").firstMatch
            for _ in 0..<10 {
                if field.exists { break }
                var tapped = false
                for label in ["Open", "打开"] {
                    let button = springboard.buttons[label].firstMatch
                    if button.exists { button.tap(); tapped = true; break }
                }
                if !tapped { try? await Task.sleep(for: .milliseconds(500)) }
            }
            app.activate()
            _ = control("inviteLink")
            XCTAssertFalse(app.alerts.firstMatch.exists)
            fill("deviceName", "Simulator")
            // Enabled requires a non-empty name and deep-link link value.
            let enabled = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "isEnabled == true"),
                object: control("requestPairing"))
            XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
            control("requestPairing").tap()
            let confirm = app.alerts.buttons["提交"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 15))
            confirm.tap()
            XCTAssertTrue(paired.waitForExistence(timeout: 30))
        }
        paired.tap()
        _ = control("openSession")
        signedIn = true
        if activity {
            let inbox = app.buttons["inbox"].firstMatch
            guard inbox.waitForExistence(timeout: 15), inbox.isHittable else {
                shot("activity-failure")
                XCTFail("Inbox control is not visible")
                return
            }
            inbox.tap()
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
            app.navigationBars.buttons.firstMatch.tap()
            let writer = app.buttons["createAgent.writer"].firstMatch
            for _ in 0..<3 {
                if writer.exists && writer.isHittable { break }
                app.swipeUp()
            }
            control("createAgent.writer").tap()
            fill("sessionTitle", "Questions")
            control("saveSession").tap()
            fill("prompt", "mobile")
            control("send").tap()
            _ = control("reviewQuestion")
            let progress = control("progress.toggle")
            XCTAssertTrue((progress.value as? String)?.contains("1 / 4") == true)
            progress.tap()
            _ = control("progress.plan")
            shot("progress-plan")
            progress.tap()
            control("reviewQuestion").tap()
            XCTAssertFalse(control("sendAnswer").isEnabled)
            control("answer.scope.both").tap()
            fill("answer.title", "notes")
            control("backToThread").tap()
            control("reviewQuestion").tap()
            XCTAssertTrue(control("sendAnswer").isEnabled)
            shot("agent-question")
            control("sendAnswer").tap()
            _ = control("question.accepted")
            XCTAssertTrue(app.staticTexts["已完成"].firstMatch.waitForExistence(timeout: 18))
            XCTAssertTrue((control("progress.toggle").value as? String)?.contains("4 / 4") == true)
            shot("progress-done")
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
        await fulfillment(of: [resized], timeout: 15)
        shot("terminal")
    }
}
