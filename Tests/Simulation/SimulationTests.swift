import XCTest

/// Uses the app like a person: a fixed place, from there by bike or by train, and with
/// everything that can go wrong. Whether the location held and never jumped is judged
/// by fake_iphone.py, which sees what the iPhone gets.
final class SimulationTests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private let folder = ProcessInfo.processInfo.environment["TEST_FOLDER"] ?? "/tmp/routesim-test"
    private var shots = 0
    private var timeLapse = 1

    override func setUp() { continueAfterFailure = false }

    private func write(_ name: String, _ text: String) {
        XCTAssertNoThrow(try text.write(toFile: "\(folder)/\(name)", atomically: true, encoding: .utf8))
    }
    private func mark(_ text: String) { write("mark", text); usleep(700_000) }
    private func fault(_ text: String) { write("fault", text); usleep(700_000) }

    private func shot(_ name: String) {
        shots += 1
        // A slow machine may not manage the picture in time. That says nothing about the app.
        let options = XCTExpectedFailure.Options()
        options.isStrict = false
        XCTExpectFailure("Bildschirmfoto", options: options) {
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try? png.write(to: URL(fileURLWithPath: String(format: "%@/%02d-%@.png", folder, shots, name)))
        }
    }

    private func launch() {
        app.launchEnvironment = ["ROUTESIM_TEST_NETWORK": folder + "/network", "ROUTESIM_TEST_TIMELAPSE": "\(timeLapse)"]
        app.launchArguments = ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
        app.launch()
    }

    private func allowAlerts() {
        for _ in 0..<4 {
            let alert = springboard.alerts.firstMatch
            guard alert.waitForExistence(timeout: 2) else { return }
            for t in ["Allow While Using App", "Beim Verwenden der App erlauben", "Change to Always Allow", "Always Allow", "Allow", "Erlauben", "OK"]
            where alert.buttons[t].exists {
                alert.buttons[t].tap()
                break
            }
        }
    }

    private func tap(_ label: String, timeout: Double = 15) {
        let b = app.buttons[label].firstMatch
        if !b.waitForExistence(timeout: timeout) { shot("missing"); XCTFail("Knopf fehlt: \(label)") }
        b.tap()
    }

    private func expect(_ label: String, timeout: Double) {
        let found = app.staticTexts[label].firstMatch.waitForExistence(timeout: timeout)
        if !found { shot("missing") }
        XCTAssertTrue(found, "fehlt: \(label)")
    }

    private func chooseDestination(_ text: String) {
        tap("Ziel wählen")
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText(text)
        sleep(4)
        app.cells.firstMatch.tap()
    }

    private func speed(_ position: CGFloat) {
        let slider = app.sliders.firstMatch
        if slider.waitForExistence(timeout: 5) { slider.adjust(toNormalizedSliderPosition: position) }
    }

    /// `firstTime`: on mobile data and without the developer disk image, like after a restart
    /// of the iPhone. Mounting needs the internet, connecting needs it to be off for a moment.
    private func startAtFixedPlace(firstTime: Bool = false) {
        if firstTime { write("no-image", "") }
        write("network", firstTime ? "cellular" : "wifi")
        launch()
        allowAlerts()
        sleep(2)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
        tap("Standort setzen")
        allowAlerts()
        if firstTime {
            expect("Mobile Daten kurz ausschalten", timeout: 60)
            write("network", "offline")
            expect("Jetzt wieder einschalten", timeout: 60)
            shot("image-missing")
            write("network", "cellular")
        }
        expect("Bestätigt", timeout: 240)
        mark("simulation runs: fixed place [stands]")
        shot("fixed")
    }

    private func stop() {
        mark("stop pressed")
        tap("Stopp")
        sleep(12)
        shot("stopped")
        XCTAssertFalse(app.staticTexts["Echter Standort noch nicht zurück"].exists)
        mark("end")
    }

    /// Fixed place -> bike, with lost connections, closed app and mobile data.
    func testBike() {
        startAtFixedPlace(firstTime: true)
        write("network", "wifi")
        sleep(6)
        fault("drop")
        sleep(10)
        fault("stall 6")
        sleep(12)
        fault("forget")
        sleep(12)
        expect("Bestätigt", timeout: 20)

        tap("Von hier losfahren")
        tap("Fahrrad")
        chooseDestination("Potsdamer Platz Berlin")
        XCTAssertTrue(app.buttons["Losfahren"].waitForExistence(timeout: 60))
        shot("bike-planned")
        tap("Losfahren")
        mark("bike [needs 40 m]")
        sleep(20)
        shot("bike")
        speed(1)
        mark("bike at top speed [needs 80 m]")
        sleep(15)
        mark("bike, lost connection and errors [needs 120 m]")
        fault("drop")
        sleep(10)
        fault("motion 2")
        sleep(10)
        fault("stall 6")
        sleep(14)

        // A break, and the app is closed during it.
        tap("Anhalten")
        sleep(14)
        mark("break, app closed and opened again [stands]")
        app.terminate()
        sleep(6)
        launch()
        XCTAssertTrue(app.buttons["Weiterfahren"].waitForExistence(timeout: 30), "die Pause muss bleiben")
        sleep(8)
        shot("break-after-restart")
        mark("bike goes on [needs 40 m]")
        tap("Weiterfahren")
        sleep(12)

        // Mobile data: new connections are refused until it is switched off for a moment.
        mark("mobile data")
        write("network", "cellular")
        sleep(2)
        fault("drop")
        expect("Mobile Daten kurz ausschalten", timeout: 40)
        shot("mobile-off")
        write("network", "offline")
        expect("Jetzt wieder einschalten", timeout: 40)
        shot("mobile-on")
        write("network", "cellular")
        expect("Fertig", timeout: 15)
        mark("bike with mobile data [needs 40 m]")
        sleep(15)
        // A dead spot: nothing comes through for a while. The connection must be kept, because
        // there is no other one over mobile data.
        mark("mobile data, dead spot of 40 s")
        fault("stall 40")
        sleep(75)
        mark("bike after the dead spot [needs 40 m]")
        sleep(15)
        XCTAssertFalse(app.staticTexts["Mobile Daten kurz ausschalten"].exists)
        shot("mobile-done")
        stop()
    }

    /// Hours in a few minutes: standing, by bike to the end, standing there, by car from there.
    func testTimeLapse() {
        timeLapse = 30
        write("timelapse", "30")
        startAtFixedPlace()
        sleep(50)
        fault("drop")
        sleep(10)
        tap("Von hier losfahren")
        tap("Fahrrad")
        chooseDestination("Potsdamer Platz Berlin")
        XCTAssertTrue(app.buttons["Losfahren"].waitForExistence(timeout: 60))
        tap("Losfahren")
        mark("bike to the destination [needs 1500 m]")
        arrive(timeout: 90)
        mark("at the destination [stands]")
        sleep(40)
        mark("planning")
        tap("Von hier losfahren")
        tap("Auto")
        chooseDestination("Potsdam Hauptbahnhof")
        XCTAssertTrue(app.buttons["Losfahren"].waitForExistence(timeout: 60))
        tap("Losfahren")
        mark("car to Potsdam [needs 20000 m]")
        sleep(20)
        fault("drop")
        arrive(timeout: 200)
        mark("at the second destination [stands]")
        sleep(40)
        shot("arrived")
        stop()
    }

    /// Seven hours at a fixed place in seven minutes, the app in the background all the time.
    func testNight() {
        timeLapse = 60
        startAtFixedPlace()
        write("timelapse", "60")
        sleep(2)
        mark("seven hours at the fixed place [stands]")
        XCUIDevice.shared.press(.home)
        let began = Date()
        // Minutes in the test are hours in the app.
        let events: [(minute: Double, what: () -> Void)] = [
            (1, { self.fault("drop") }),
            (2, { self.write("network", "cellular") }),
            (3, { self.fault("stall 20") }),
            (4.2, { self.write("network", "wifi") }),
            (5, { self.fault("drop") }),
            (6, { self.fault("stall 6") }),
        ]
        for e in events {
            while Date().timeIntervalSince(began) < e.minute * 60 { sleep(1) }
            e.what()
        }
        while Date().timeIntervalSince(began) < 7 * 60 + 10 { sleep(1) }
        app.activate()
        XCTAssertTrue(app.buttons["Stopp"].waitForExistence(timeout: 30), "RouteSim läuft nicht mehr")
        expect("Bestätigt", timeout: 60)
        shot("after-seven-hours")
        stop()
    }

    private func arrive(timeout: Double) {
        let arrived = app.buttons["Von hier losfahren"].firstMatch.waitForExistence(timeout: timeout)
        if !arrived { shot("missing") }
        XCTAssertTrue(arrived, "nicht angekommen")
        sleep(1)
    }

    /// Fixed place -> way to the station -> train, at high speed, in the background.
    func testTrain() {
        startAtFixedPlace()
        tap("Von hier losfahren")
        tap("Zug")
        chooseDestination("Berlin-Spandau Bahnhof")
        let found = app.buttons["Losfahren"].waitForExistence(timeout: 120)
        shot("train-planned")
        XCTAssertTrue(found, "kein Zug gefunden")
        mark("to the station")
        tap("Losfahren")
        sleep(6)
        speed(1)
        shot("to-the-station")
        let left = Date()
        while !app.buttons["Sofort abfahren"].exists, Date().timeIntervalSince(left) < 240 { sleep(2) }
        shot("at-the-station")
        tap("Sofort abfahren")
        mark("train [needs 150 m]")
        sleep(35)
        shot("train")

        let minutes = Double(ProcessInfo.processInfo.environment["BACKGROUND_MINUTES"] ?? "") ?? 1.5
        XCUIDevice.shared.press(.home)
        mark("train in the background [needs 250 m]")
        let began = Date()
        let faults = ["late 30", "drop", "forget", "stall 14", "motion 2"]
        for f in faults {
            sleep(UInt32(max(5, minutes * 60 / Double(faults.count + 1))))
            fault(f)
        }
        while Date().timeIntervalSince(began) < minutes * 60 { sleep(2) }
        sleep(8)

        mark("train, app closed and opened again")
        app.terminate()
        sleep(6)
        launch()
        XCTAssertTrue(app.buttons["Stopp"].waitForExistence(timeout: 30))
        sleep(15)
        shot("after-restart")
        stop()
    }
}
