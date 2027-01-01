import XCTest

/// Drives the app from a fresh install against the lab's tailnets:
///
///	TAILMUX_LAB=/tmp/lab.json go test ./internal/mux -run 'TestLab$' -timeout 0 &
///	tailmux up -config /tmp/lab.json &
///	ios/scripts/e2e.sh
///
/// The lab's alpha and bravo both have a `web` device at the same IP, so
/// a right answer from each proves tailmux sent it down the right tailnet.
final class EndToEndTests: XCTestCase {
    var app: XCUIApplication!
    let env = ProcessInfo.processInfo.environment

    /// Slows the run down so the recording can be followed. 0 in CI.
    var pause: UInt32 { UInt32(env["E2E_PAUSE"] ?? "1") ?? 1 }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["-reset"]
    }

    /// tailmux on the phone itself: onboarding joins two lab tailnets, and
    /// the app reaches devices in both through its own tailmux.
    func testOnThisIPhone() throws {
        let alpha = try XCTUnwrap(env["LAB_ALPHA"], "LAB_ALPHA: alpha's control URL")
        let bravo = try XCTUnwrap(env["LAB_BRAVO"], "LAB_BRAVO: bravo's control URL")
        onboard(alpha: alpha)

        // Then bravo.
        sleep(pause)
        tap("add-another")
        type("tn-name", "bravo")
        app.buttons["Headscale"].tap()
        type("tn-server", bravo)
        tap("sheet-add")
        XCTAssertTrue(wait(element("signin-bravo"), labelContains: " online", timeout: 60), "bravo connects")
        sleep(pause * 2)
        tap("finish")

        // The header counts the connected tailnets and says where tailmux runs.
        XCTAssertTrue(wait(element("summary"), labelContains: "2 of 2 connected", timeout: 30))
        XCTAssertTrue(element("summary").label.contains("In the app"))
        sleep(pause * 2)

        // The lab's control server doesn't say who is online, so its devices
        // are folded away as offline.
        app.tabBars.buttons["Devices"].tap()
        tap("offline-alpha")
        XCTAssertTrue(element("peer-web.alpha").waitForExistence(timeout: 20))
        XCTAssertTrue(element("peer-web.alpha").firstMatch.label.contains("macOS"), "shows what the device runs")
        sleep(pause)
        tap("offline-bravo")
        XCTAssertTrue(element("peer-web.bravo").waitForExistence(timeout: 10))
        sleep(pause)

        app.tabBars.buttons["Reach"].tap()
        reach("web.alpha", expect: "alpha web", tailnet: "alpha")
        reach("web.bravo", expect: "bravo web", tailnet: "bravo")

        app.tabBars.buttons["Settings"].tap()
        XCTAssertTrue(element("reset").waitForExistence(timeout: 5))
        XCTAssertTrue(element("version").label.contains("Version "), "the end of Settings names the version")
        sleep(pause * 2)

        // A tailnet's policies change on its page, and it reconnects.
        app.tabBars.buttons["Tailnets"].tap()
        tap("tailnet-alpha")
        let shields = app.switches["policy-shields"], peers = app.switches["policy-peers"]
        XCTAssertTrue(shields.waitForExistence(timeout: 5))
        XCTAssertEqual(shields.value as? String, "1", "new tailnets start with Shields Up")
        XCTAssertEqual(peers.value as? String, "0")
        flip(peers)
        XCTAssertTrue(wait(peers, value: "1"))
        let dns = app.switches["policy-dns"]
        XCTAssertFalse(dns.isEnabled, "peers only already ignores the tailnet's DNS")
        flip(peers)
        XCTAssertTrue(wait(peers, value: "0"))
        flip(dns)
        XCTAssertTrue(wait(dns, value: "1"))
        flip(shields)
        app.buttons["Turn off Shields Up"].tap()
        XCTAssertTrue(wait(shields, value: "0"))
        app.tabBars.buttons["Tailnets"].tap()
        XCTAssertTrue(wait(element("summary"), labelContains: "2 of 2 connected", timeout: 60), "alpha reconnects")
        app.tabBars.buttons["Reach"].tap()
        reach("web.alpha", expect: "alpha web", tailnet: "alpha")
    }

    /// Taildrop: the lab's laptop sends a file here, and a photo goes back.
    func testFiles() throws {
        let alpha = try XCTUnwrap(env["LAB_ALPHA"], "LAB_ALPHA: alpha's control URL")
        // With Shields Up nothing could send files here.
        onboard(alpha: alpha, shieldsUp: false)
        tap("finish")

        app.tabBars.buttons["Devices"].firstMatch.tap() // two elements once it has a badge
        tap("files")
        XCTAssertTrue(app.staticTexts["hello.txt"].firstMatch.waitForExistence(timeout: 60), "the laptop's file arrives")
        XCTAssertTrue(app.staticTexts[".env"].firstMatch.waitForExistence(timeout: 20), "so does one with a hidden name")
        sleep(pause * 2)

        tap("send-laptop.alpha")
        app.buttons["Photos and videos"].tap()
        let photo = app.images.matching(NSPredicate(format: "label CONTAINS[c] 'photo'")).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 20), "the photo library opens")
        photo.tap()
        app.buttons["Add"].firstMatch.tap()
        let sent = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Sent ' AND label CONTAINS 'to laptop'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 30), "the photo is sent")
        sleep(pause * 2)
    }

    /// Removing the only tailnet leaves the app usable: its devices go
    /// away, tailmux starts again without it, and another can be added.
    func testRemoveEveryTailnet() throws {
        let alpha = try XCTUnwrap(env["LAB_ALPHA"], "LAB_ALPHA: alpha's control URL")
        let bravo = try XCTUnwrap(env["LAB_BRAVO"], "LAB_BRAVO: bravo's control URL")
        onboard(alpha: alpha)
        tap("finish")
        XCTAssertTrue(wait(element("summary"), labelContains: "1 of 1 connected", timeout: 30))
        app.tabBars.buttons["Devices"].tap()
        XCTAssertTrue(element("offline-alpha").waitForExistence(timeout: 20))

        app.tabBars.buttons["Tailnets"].tap()
        tap("tailnet-alpha")
        tap("remove-tailnet")
        app.buttons.matching(NSPredicate(format: "label == 'Remove' AND identifier != 'remove-tailnet'")).firstMatch.tap()
        XCTAssertTrue(element("no-tailnets").waitForExistence(timeout: 30), "alpha leaves Tailnets")
        app.tabBars.buttons["Devices"].tap()
        XCTAssertTrue(element("offline-alpha").waitForNonExistence(timeout: 20), "alpha's devices go with it")

        // A fresh start, from the config without tailnets.
        app.terminate()
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(element("no-tailnets").waitForExistence(timeout: 20), "tailmux starts without tailnets")
        tap("add-tailnet")
        type("tn-name", "bravo")
        app.buttons["Headscale"].tap()
        type("tn-server", bravo)
        tap("sheet-add")
        XCTAssertTrue(element("sheet-add").waitForNonExistence(timeout: 20), "the sheet closes")
        XCTAssertTrue(wait(element("tailnet-bravo"), labelContains: " online", timeout: 60), "bravo connects")
        sleep(pause * 2)
    }

    /// The app as a remote for a Mac's tailmux (the lab daemon).
    func testOnMyMac() {
        app.launch()
        tap("get-started")
        tap("data-use-continue")
        tap("mode-mac")
        type("mac-address", env["MAC_API"] ?? "127.0.0.1:21056")
        XCTAssertTrue(element("mac-found").waitForExistence(timeout: 20), "finds the Mac's tailnets")
        sleep(pause * 2)
        tap("finish")

        XCTAssertTrue(wait(element("summary"), labelContains: "3 of 3 connected", timeout: 30))
        sleep(pause)

        // Same IP, two tailnets, two different answers.
        app.tabBars.buttons["Reach"].tap()
        reach("web.alpha", expect: "alpha web", tailnet: "alpha")
        reach("web.bravo", expect: "bravo web", tailnet: "bravo")

        // Turn bravo off on the Mac: the fetch fails.
        app.tabBars.buttons["Tailnets"].tap()
        flip("bravo")
        XCTAssertTrue(wait(element("summary"), labelContains: "2 of 3 connected", timeout: 20))
        XCTAssertEqual(element("tailnet-bravo").label, "bravo, Off")
        sleep(pause)
        app.tabBars.buttons["Reach"].tap()
        submit("web.bravo")
        XCTAssertTrue(element("fetch-error").waitForExistence(timeout: 20), "fetch fails with bravo off")
        sleep(pause * 2)

        // And back on: it works again.
        app.tabBars.buttons["Tailnets"].tap()
        flip("bravo")
        XCTAssertTrue(wait(element("summary"), labelContains: "3 of 3 connected", timeout: 60))
        sleep(pause)
        app.tabBars.buttons["Reach"].tap()
        reach("web.bravo", expect: "bravo web", tailnet: "bravo")
    }

    // MARK: helpers

    /// Goes through onboarding on the phone up to the sign-in step, with
    /// alpha connected.
    private func onboard(alpha: String, shieldsUp: Bool = true) {
        app.launch()

        tap("get-started")
        tap("data-use-continue")
        tap("mode-phone")

        // The first tailnet: alpha, on the lab's control server.
        type("tn-name", "alpha")
        app.buttons["Headscale"].tap()
        type("tn-server", alpha)
        if !shieldsUp {
            let shields = app.switches["tn-shields"]
            shields.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
            XCTAssertEqual(shields.value as? String, "0")
        }
        tap("tn-add")

        // The simulator can't run VPNs: installing fails with an
        // explanation, and tailmux runs in the app instead.
        tap("vpn-install")
        XCTAssertTrue(element("vpn-error").waitForExistence(timeout: 20), "explains the VPN can't be installed here")
        sleep(pause * 2)
        tap("vpn-skip")

        // alpha signs in by itself (the lab needs no login).
        XCTAssertTrue(wait(element("signin-alpha"), labelContains: " online", timeout: 60), "alpha connects")
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func tap(_ id: String) {
        let e = element(id)
        XCTAssertTrue(e.waitForExistence(timeout: 15), "\(id) exists")
        e.tap()
    }

    /// Types into a field and presses Return. Return dismisses the
    /// keyboard: snapshots taken while the iOS 27 simulator keyboard is
    /// up can hang.
    private func type(_ id: String, _ text: String) {
        let field = element(id)
        XCTAssertTrue(field.waitForExistence(timeout: 10), "\(id) exists")
        field.tap()
        if let v = field.value as? String, !v.isEmpty, v != field.placeholderValue {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: v.count))
        }
        field.typeText(text + "\n")
    }

    private func wait(_ e: XCUIElement, labelContains s: String, timeout: TimeInterval) -> Bool {
        let p = NSPredicate(format: "label CONTAINS %@", s)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: e)], timeout: timeout) == .completed
    }

    private func submit(_ host: String) {
        type("host", host)
    }

    private func reach(_ host: String, expect body: String, tailnet: String) {
        submit(host)
        XCTAssertTrue(app.staticTexts[body].waitForExistence(timeout: 20), "\(host) answers \(body)")
        XCTAssertTrue(element("route-tailnet").label.contains(tailnet), "\(host) routes via \(tailnet)")
        sleep(pause * 2)
    }

    private func flip(_ name: String) {
        let s = app.switches["toggle-\(name)"]
        XCTAssertTrue(s.waitForExistence(timeout: 5))
        flip(s, at: 0.7)
    }

    /// Waits for the change to be applied: the switch is off limits until then.
    private func wait(_ s: XCUIElement, value: String) -> Bool {
        let p = NSPredicate(format: "value == %@ AND enabled == true", value)
        return XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: p, object: s)], timeout: 30) == .completed
    }

    /// `at` is how far along the element the switch sits: one with a label
    /// spans the whole row.
    private func flip(_ s: XCUIElement, at x: CGFloat = 0.92) {
        // The switch's own hit area is its right half on iOS 26+.
        s.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
    }
}
