import XCTest

/// Runs the app for the App Store screenshots, one command at a time.
///
/// `metadata/screenshots/capture.sh` starts this test with
/// `TEST_RUNNER_DRIVER_DIR` set to a folder on the Mac (the Simulator shares the
/// Mac's file system), writes a command to `<dir>/cmd`, and waits for
/// `<dir>/done`. Screens are taken from the Mac with `simctl io`, so the status
/// bar override shows. Commands:
///
///     launch <language>          relaunch the app in that interface language
///     tap <x> <y>                tap at a point, in device points
///     tapid <label> [index]      tap the element with this label or identifier
///     tapat <dx> <dy> <label>    tap at an offset from that element's centre
///     wait <label>               wait up to 10 s for that element
///     scrollto <label>           swipe up until that element is on screen
///     drag <x> <y> <x2> <y2> [seconds]
///     alert <label>              tap a system alert button (Open, Allow …)
///     type <text>                type into the focused field
///     dump                       write the element tree to <dir>/out
///     quit                       end the test
final class ScreenshotDriver: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func testDrive() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DRIVER_DIR"] else { throw XCTSkip("DRIVER_DIR is not set") }
        let dir = URL(fileURLWithPath: path)
        let cmdURL = dir.appendingPathComponent("cmd")
        let doneURL = dir.appendingPathComponent("done")
        let outURL = dir.appendingPathComponent("out")
        continueAfterFailure = true

        while true {
            guard let raw = try? String(contentsOf: cmdURL, encoding: .utf8) else {
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            try? FileManager.default.removeItem(at: cmdURL)
            var output = "ok"
            for line in raw.split(separator: "\n").map(String.init) where !line.isEmpty {
                let result = run(line)
                if result == "quit" {
                    try? "ok".write(to: doneURL, atomically: true, encoding: .utf8)
                    return
                }
                if result != "ok" { output = result }
            }
            try? output.write(to: outURL, atomically: true, encoding: .utf8)
            try? "ok".write(to: doneURL, atomically: true, encoding: .utf8)
        }
    }

    private func run(_ line: String) -> String {
        let parts = line.split(separator: " ").map(String.init)
        let args = Array(parts.dropFirst())
        let rest = args.joined(separator: " ")
        switch parts.first {
        case "launch":
            let language = args.first ?? "en"
            app.terminate()
            app.launchArguments = [
                "-AppleLanguages", "(\(language))",
                "-AppleLocale", language.replacingOccurrences(of: "-", with: "_"),
                "-onboarding.completed.v1", "YES",
            ]
            app.launch()
            return "ok"
        case "tap":
            point(Double(args[0]) ?? 0, Double(args[1]) ?? 0).tap()
            return "ok"
        case "tapid":
            var label = rest
            var index = 0
            if let last = args.last, args.count > 1, let n = Int(last) {
                index = n
                label = args.dropLast().joined(separator: " ")
            }
            let matches = app.descendants(matching: .any).matching(identifier: label)
            _ = matches.firstMatch.waitForExistence(timeout: 5)
            guard matches.count > index else { return "no element: \(label)" }
            matches.element(boundBy: index).tap()
            return "ok"
        case "tapat":
            let label = args.dropFirst(2).joined(separator: " ")
            let element = app.descendants(matching: .any).matching(identifier: label).firstMatch
            guard element.waitForExistence(timeout: 5) else { return "no element: \(label)" }
            element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: Double(args[0]) ?? 0, dy: Double(args[1]) ?? 0)).tap()
            return "ok"
        case "wait":
            return app.descendants(matching: .any).matching(identifier: rest).firstMatch
                .waitForExistence(timeout: 10) ? "ok" : "no element: \(rest)"
        case "scrollto":
            let element = app.descendants(matching: .any).matching(identifier: rest).firstMatch
            for _ in 0..<8 where !(element.exists && element.isHittable) {
                point(200, 650).press(forDuration: 0.05, thenDragTo: point(200, 250))
            }
            return element.exists ? "ok" : "no element: \(rest)"
        case "drag":
            let v = args.compactMap(Double.init)
            point(v[0], v[1]).press(forDuration: 0.05, thenDragTo: point(v[2], v[3]),
                                    withVelocity: v.count > 4 ? XCUIGestureVelocity(v[4]) : .default,
                                    thenHoldForDuration: 0.3)
            return "ok"
        case "alert":
            let button = springboard.buttons[rest]
            guard button.waitForExistence(timeout: 5) else { return "no alert button: \(rest)" }
            button.tap()
            return "ok"
        case "type":
            app.typeText(rest)
            return "ok"
        case "dump":
            return app.debugDescription
        case "quit":
            return "quit"
        default:
            return "unknown: \(line)"
        }
    }

    private func point(_ x: Double, _ y: Double) -> XCUICoordinate {
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y))
    }
}
