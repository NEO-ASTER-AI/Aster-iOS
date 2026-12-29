import XCTest

final class RemoteUITests: XCTestCase {
    @MainActor
    func testWorkspace() throws {
        continueAfterFailure = false
        guard let file = Bundle(for: type(of: self)).url(forResource: "LocalFixture", withExtension: "plist"),
              let config = NSDictionary(contentsOf: file) as? [String: String],
              let url = config["origin"], let credential = config["credential"] else {
            throw XCTSkip("This suite needs a temporary loopback host from tests/mobile_fixture.py")
        }
        let app = XCUIApplication()
        app.launch()
        func control(_ id: String) -> XCUIElement {
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 18), "Expected \(id)")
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
        _ = control("openSession")
        shot("board")
        control("openSession").tap()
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
