import Darwin
import XCTest

@MainActor
final class SaneBooksLaunchUITests: XCTestCase {
    private let sessionID = UUID().uuidString
    private static let fixtureMainnetUFVK =
        "uview1qqqsyqcyq5rqwzqfpg9scrgwpugpzysnzs23v9ccrydpk8qarc0jqgfzyvjz2f389q5j52ev95hz7vp3xgengdfkxuurjw3m8s7nu06qg9pyx3z99c744z"

    func testAbbreviatedOnboardingExplainsCriticalBoundariesAndRoutesBothUsers() {
        let owner = makeApp(scene: "onboarding")
        owner.launch()
        XCTAssertTrue(owner.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(owner.descendants(matching: .any)["sanebooks.onboarding"].exists)
        XCTAssertTrue(owner.staticTexts["View activity without moving money"].exists)
        XCTAssertTrue(owner.staticTexts["SAFE, READ-ONLY ACCESS"].exists)
        keepWindow(owner.windows.firstMatch, name: "onboarding-first")

        let next = owner.buttons["Continue"]
        XCTAssertTrue(waitForHittability(of: next, timeout: 5))
        next.click()
        XCTAssertTrue(owner.staticTexts["Keep your books on your Mac"].waitForExistence(timeout: 5))
        XCTAssertTrue(owner.buttons["Back"].isHittable)
        next.click()
        XCTAssertTrue(owner.staticTexts["Share only what is needed"].waitForExistence(timeout: 5))
        keepWindow(owner.windows.firstMatch, name: "onboarding-final")

        let startOwner = owner.buttons["Import Viewing Key"]
        XCTAssertTrue(startOwner.isHittable)
        startOwner.click()
        XCTAssertTrue(owner.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        let setupTitle = owner.staticTexts["Set Up Your Books"]
        XCTAssertTrue(setupTitle.exists)
        XCTAssertLessThan(setupTitle.frame.height, 40, "The standard setup heading should not dominate the form.")
        let liveSample = owner.buttons["See live sample"]
        let offlineDemo = owner.buttons["Open offline demo"]
        XCTAssertTrue(liveSample.waitForExistence(timeout: 5))
        XCTAssertTrue(liveSample.isHittable, "The setup footer must not cover the sample actions.")
        XCTAssertTrue(offlineDemo.isHittable, "The setup footer must not cover the demo action.")
        keepWindow(owner.windows.firstMatch, name: "setup-books")
        owner.terminate()

        let reader = makeApp(
            scene: "onboarding",
            extraArguments: ["--e2e-accessibility-text", "--e2e-layout-rtl"]
        )
        defer { reader.terminate() }
        reader.launch()
        XCTAssertTrue(reader.windows.firstMatch.waitForExistence(timeout: 10))
        let readerScroll = reader.scrollViews.firstMatch
        for _ in 0 ..< 2 {
            let continueButton = reader.buttons["Continue"]
            if !continueButton.isHittable {
                readerScroll.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(waitForHittability(of: continueButton, timeout: 5))
            continueButton.click()
        }
        let startReader = reader.buttons["Open Accountant Reader"]
        XCTAssertTrue(startReader.waitForExistence(timeout: 5))
        if !startReader.isHittable {
            readerScroll.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(startReader.isHittable)
        let finalHeading = reader.staticTexts["Share only what is needed"]
        XCTAssertTrue(finalHeading.exists)
        XCTAssertLessThan(finalHeading.frame.height, 90, "Large text must remain readable without overwhelming the screen.")
        keepWindow(reader.windows.firstMatch, name: "onboarding-extra-large-rtl")
        startReader.click()
        XCTAssertTrue(reader.buttons["Choose File…"].waitForExistence(timeout: 5))
    }

    func testSetupFitsTheWindowAndKeepsActionsInReach() {
        let app = makeApp(scene: "onboarding", extraArguments: ["--e2e-marketing"])
        defer { app.terminate() }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let headings = ["View activity without moving money", "Keep your books on your Mac", "Share only what is needed"]
        var gaps: [CGFloat] = []
        var firstActionY: CGFloat?
        for (index, heading) in headings.enumerated() {
            let action = app.buttons[index == 2 ? "Import Viewing Key" : "Continue"]
            XCTAssertTrue(app.staticTexts[heading].waitForExistence(timeout: 5))
            XCTAssertTrue(waitForHittability(of: action, timeout: 5))
            if index > 0 { XCTAssertTrue(app.buttons["Back"].isHittable) }
            if index == 2 { XCTAssertTrue(app.buttons["Open Accountant Reader"].isHittable) }
            keepWindow(window, name: "setup-step-\(index + 1)")
            gaps.append((window.frame.maxY - action.frame.maxY) / window.frame.height)
            if let firstActionY {
                XCTAssertEqual(action.frame.midY, firstActionY, accuracy: 2, "Keep navigation stationary between steps.")
            } else {
                firstActionY = action.frame.midY
            }
            action.click()
        }
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open offline demo"].isHittable)
        XCTAssertTrue(app.buttons["See live sample"].isHittable)
        keepWindow(window, name: "setup-import")
        app.buttons["Cancel"].click()
        XCTAssertTrue(app.buttons["Open Proof Pack Reader"].waitForExistence(timeout: 5))
        let importButton = app.buttons["Import Viewing Key"]
        XCTAssertTrue(importButton.isHittable)
        keepWindow(window, name: "setup-welcome")
        let offset = abs(importButton.frame.midX - window.frame.midX)
        app.buttons["Open Proof Pack Reader"].click()
        XCTAssertTrue(app.buttons["Choose File…"].waitForExistence(timeout: 5))
        keepWindow(window, name: "setup-reader")

        app.buttons["sanebooks.reader.close"].click()
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.click()
        XCTAssertTrue(app.buttons["Open offline demo"].waitForExistence(timeout: 5))
        app.buttons["Open offline demo"].click()
        let submit = app.buttons["Continue"]
        XCTAssertTrue(waitForHittability(of: submit, timeout: 5))
        submit.click()
        XCTAssertTrue(app.buttons["sanebooks.nav.vault"].waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(window.frame.width, 820)
        XCTAssertGreaterThanOrEqual(window.frame.height, 600)
        let vault = app.buttons["sanebooks.nav.vault"]
        let newFile = app.buttons["New Proof Pack"]
        XCTAssertTrue(waitForHittability(of: newFile, timeout: 5))
        XCTAssertTrue(vault.isHittable)
        XCTAssertGreaterThan(vault.frame.minY - window.frame.minY, 32, "Keep navigation below the title bar.")
        XCTAssertLessThan(newFile.frame.maxY, window.frame.maxY, "Keep the footer inside the ledger.")
        keepWindow(window, name: "setup-ledger")
        XCTAssertLessThan(offset, 4, "The welcome actions should be centered in the actual window.")
        for gap in gaps {
            XCTAssertGreaterThan(gap, 0, "Setup actions must stay inside the window.")
            XCTAssertLessThan(gap, 0.22, "Avoid leaving the lower part of setup empty.")
        }
    }

    private func keepWindow(_ window: XCUIElement, name: String) {
        // The rest of the display can include other apps and private notifications.
        let shot = XCTAttachment(screenshot: window.screenshot())
        shot.name = "SaneBooks-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testForcedWelcomeScenePresentsPrimaryJourneys() {
        let app = makeApp(scene: "welcome")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["ZecBooks"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Test data — not saved"].exists)
        XCTAssertTrue(app.staticTexts["Private books for shielded Zcash"].exists)
        XCTAssertTrue(app.buttons["Import Viewing Key"].isHittable)
        XCTAssertTrue(app.buttons["Open Proof Pack Reader"].isHittable)
        XCTAssertTrue(app.staticTexts["This app cannot spend ZEC. Never paste a seed phrase."].exists)
        keepScreenshot(app, name: "welcome-minimum")
    }

    func testPrimaryWelcomeJourneysAreReachable() {
        let app = makeApp(scene: "welcome")
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))

        app.buttons["Import Viewing Key"].click()
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Or enter a viewing key — never recovery words"].exists)
        XCTAssertTrue(app.staticTexts["Wallet start date (optional — speeds up first sync)"].exists)

        app.buttons["Cancel"].click()
        XCTAssertTrue(app.buttons["Open Proof Pack Reader"].waitForExistence(timeout: 5))
        app.buttons["Open Proof Pack Reader"].click()
        let chooseFile = app.buttons["Choose File…"]
        XCTAssertTrue(chooseFile.waitForExistence(timeout: 5))
        XCTAssertTrue(chooseFile.isHittable)
        XCTAssertTrue(
            app.staticTexts["Open a proof pack your accountant shared with you. No wallet key needed."].exists
        )
        XCTAssertFalse(app.buttons["Unlock"].isEnabled)
        keepScreenshot(app, name: "reader-minimum")
    }

    func testImportValidationRejectsSeedAndSpendingKeysAndAcceptsMockViewingKey() {
        let app = makeApp(scene: "welcome")
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.buttons["Import Viewing Key"].click()
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        let revealButton = app.buttons["Reveal viewing key"]
        if revealButton.waitForExistence(timeout: 3), revealButton.isHittable { revealButton.click() }
        let keyField = app.textFields["Viewing key"].exists
            ? app.textFields["Viewing key"]
            : app.secureTextFields["Viewing key"]
        let continueButton = app.buttons["Continue"]
        XCTAssertTrue(keyField.waitForExistence(timeout: 5))
        XCTAssertTrue(continueButton.waitForExistence(timeout: 5))
        clearAndType("alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima", into: keyField)
        XCTAssertTrue(waitForHittability(of: continueButton, timeout: 5))
        continueButton.click()
        XCTAssertTrue(findStatusElement(in: app, containing: "That looks like a seed phrase").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].exists)
        keepScreenshot(app, name: "import-seed-rejected")
        clearAndType("secret-extended-key-main1mocktestplaceholder00000000", into: keyField)
        XCTAssertTrue(waitForHittability(of: continueButton, timeout: 5))
        continueButton.click()
        XCTAssertTrue(findStatusElement(in: app, containing: "That looks like a spending key").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].exists)
        keepScreenshot(app, name: "import-spending-key-rejected")
        clearAndType(Self.fixtureMainnetUFVK, into: keyField)
        XCTAssertTrue(waitForHittability(of: continueButton, timeout: 5))
        continueButton.click()
        XCTAssertTrue(app.staticTexts["sanebooks.vault.name"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sanebooks.nav.vault"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Viewing-key books — cannot spend"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["sanebooks.ledger.note-row"].firstMatch.waitForExistence(timeout: 5))
        keepScreenshot(app, name: "import-complete-ledger")
    }

    func testLedgerPrimaryNavigationRemainsVisible() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(window.frame.width, 820)
        XCTAssertGreaterThanOrEqual(window.frame.height, 600)
        let vaultButton = app.buttons["sanebooks.nav.vault"]
        XCTAssertTrue(vaultButton.waitForExistence(timeout: 10))
        XCTAssertTrue(vaultButton.isHittable)
        XCTAssertTrue(app.buttons["sanebooks.nav.proof-packs"].isHittable)
        XCTAssertTrue(app.buttons["sanebooks.nav.settings"].isHittable)
        XCTAssertTrue(app.buttons["New Proof Pack"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["New Proof Pack"].isHittable)
        keepScreenshot(app, name: "ledger-minimum")
    }

    func testLedgerFiltersAndDiscreetControlHaveAccessibleTargets() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["sanebooks.filter.kind"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["sanebooks.filter.year"].isHittable)
        XCTAssertTrue(app.descendants(matching: .any)["sanebooks.filter.untagged-only"].isHittable)
        XCTAssertTrue(app.textFields["sanebooks.filter.search"].isHittable)
        XCTAssertTrue(app.buttons["sanebooks.privacy.discreet-mode"].isHittable)
        keepScreenshot(app, name: "ledger-accessibility-targets")
    }

    func testLedgerSearchSelectClassifyAndSaveUpdatesVisibleRow() {
        let app = makeApp(scene: "ledger")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SaneBooksUITests-" + sessionID)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        app.launchEnvironment["SANEBOOKS_UI_PERSIST"] = "1"
        defer { try? FileManager.default.removeItem(at: root) }
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        let noteRows = app.descendants(matching: .any).matching(identifier: "sanebooks.ledger.note-row")
        XCTAssertTrue(noteRows.firstMatch.waitForExistence(timeout: 10))
        let initialRowCount = noteRows.count
        XCTAssertGreaterThan(initialRowCount, 1)
        let searchField = app.textFields["sanebooks.filter.search"]
        XCTAssertTrue(waitForHittability(of: searchField, timeout: 5))
        searchField.click()
        searchField.typeText("VPN")
        let narrowed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 1"), object: noteRows)
        XCTAssertEqual(XCTWaiter.wait(for: [narrowed], timeout: 5), .completed)
        XCTAssertLessThan(noteRows.count, initialRowCount)
        let matchingRow = noteRows.firstMatch
        XCTAssertTrue(matchingRow.label.localizedCaseInsensitiveContains("VPN"))
        XCTAssertTrue(waitForHittability(of: matchingRow, timeout: 5))
        matchingRow.click()
        XCTAssertTrue(app.staticTexts["Transaction"].waitForExistence(timeout: 5))
        let categoryPicker = app.descendants(matching: .any)["sanebooks.transaction.category"].firstMatch
        XCTAssertTrue(categoryPicker.waitForExistence(timeout: 5))
        categoryPicker.click()
        let incomeItem = app.menuItems["Income"]
        XCTAssertTrue(incomeItem.waitForExistence(timeout: 5))
        incomeItem.click()
        let memoEditor = app.textViews["sanebooks.transaction.memo"]
        XCTAssertTrue(memoEditor.waitForExistence(timeout: 5))
        clearAndType("VPN — reviewed for books", into: memoEditor)
        let packToggle = app.checkBoxes["Include in proof packs by default"]
        if packToggle.waitForExistence(timeout: 3), packToggle.isHittable {
            packToggle.click()
            packToggle.click()
        }
        let saveButton = app.buttons["Save"]
        XCTAssertTrue(waitForHittability(of: saveButton, timeout: 5))
        saveButton.click()
        XCTAssertTrue(app.buttons["sanebooks.nav.vault"].waitForExistence(timeout: 5))
        let updatedRow = app.descendants(matching: .any)
            .matching(
                NSPredicate(
                    format: "identifier == %@ AND label CONTAINS[c] %@",
                    "sanebooks.ledger.note-row",
                    "VPN — reviewed for books"
                )
            )
            .firstMatch
        XCTAssertTrue(updatedRow.waitForExistence(timeout: 5))
        XCTAssertTrue(updatedRow.label.localizedCaseInsensitiveContains("Income"))
        keepScreenshot(app, name: "ledger-classify-saved")
        app.terminate()
        app.launchArguments.removeAll { $0.hasPrefix("--e2e-scene=") }
        waitForLaunchCapacity()
        app.launch()
        XCTAssertTrue(updatedRow.waitForExistence(timeout: 10))
        XCTAssertTrue(updatedRow.label.localizedCaseInsensitiveContains("Income"))
        keepScreenshot(app, name: "ledger-classify-reloaded")
    }

    func testProofPackDatesAndNestedBackNavigationHaveAccessibleTargets() {
        let pack = makeApp(scene: "pack")
        defer { pack.terminate() }
        pack.launch()
        XCTAssertTrue(pack.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(pack.buttons["sanebooks.nav.back-to-ledger"].isHittable)
        XCTAssertTrue(pack.buttons["sanebooks.pack.date.from"].isHittable)
        XCTAssertTrue(pack.buttons["sanebooks.pack.date.to"].isHittable)
        keepScreenshot(pack, name: "proof-pack-minimum")
    }

    func testShareFlowKeepsDisclosureAndExportControlsReachable() {
        let app = makeApp(scene: "share")
        defer { app.terminate() }
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Share Proof Pack"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Disclosure audit"].exists)
        let saveFile = app.buttons["Save File…"]
        XCTAssertTrue(saveFile.waitForExistence(timeout: 5))
        XCTAssertTrue(saveFile.isHittable)
        let encryptedFormat = app.radioButtons["Encrypted pack for your accountant"]
        if !encryptedFormat.isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(encryptedFormat.waitForExistence(timeout: 5))
        XCTAssertTrue(encryptedFormat.isHittable)
        let incompleteHistory = app.checkBoxes["I understand these totals may be incomplete"]
        XCTAssertTrue(incompleteHistory.waitForExistence(timeout: 5))
        XCTAssertTrue(incompleteHistory.isHittable)
        keepScreenshot(app, name: "share-minimum")
    }

    func testProofPackShareValidationSaveAndReaderRoundTrip() throws {
        let ephemeralDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SaneBooksUITests-Pack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ephemeralDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ephemeralDir) }
        let savedPackURL = ephemeralDir.appendingPathComponent("TaxYear.sanebooks")
        let passphrase = "ephemeral-audit-pack-2026"
        let app = makeApp(scene: "ledger")
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["New Proof Pack"].waitForExistence(timeout: 10))
        app.buttons["New Proof Pack"].click()
        XCTAssertTrue(app.staticTexts["New Proof Pack"].waitForExistence(timeout: 5))
        let continueStep = app.buttons["Continue →"]
        XCTAssertTrue(continueStep.waitForExistence(timeout: 5))
        continueStep.click()
        XCTAssertTrue(continueStep.waitForExistence(timeout: 5))
        continueStep.click()
        XCTAssertTrue(app.staticTexts["Summary preview"].waitForExistence(timeout: 5))
        let partialAck = app.checkBoxes["I acknowledge partial history"]
        if partialAck.waitForExistence(timeout: 3), (partialAck.value as? Int) == 0 { partialAck.click() }
        let buildPackButton = app.buttons["Build pack"]
        XCTAssertTrue(waitForHittability(of: buildPackButton, timeout: 5))
        buildPackButton.click()

        XCTAssertTrue(app.staticTexts["Share Proof Pack"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Disclosure audit"].waitForExistence(timeout: 5))
        let incompleteHistory = app.checkBoxes["I understand these totals may be incomplete"]
        if incompleteHistory.waitForExistence(timeout: 3), (incompleteHistory.value as? Int) == 0 {
            incompleteHistory.click()
        }
        let passphraseField = app.secureTextFields["Passphrase"]
        let confirmField = app.secureTextFields["Confirm passphrase"]
        if !passphraseField.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(passphraseField.waitForExistence(timeout: 5))
        XCTAssertTrue(confirmField.waitForExistence(timeout: 5))

        let saveFileButton = app.buttons["Save File…"]
        clearAndType("too-short", into: passphraseField)
        clearAndType("too-short", into: confirmField)
        saveFileButton.click()
        XCTAssertTrue(findStatusElement(in: app, containing: "at least 12 characters").waitForExistence(timeout: 5))

        clearAndType(passphrase, into: passphraseField)
        clearAndType(passphrase, into: confirmField)
        saveFileButton.click()
        XCTAssertTrue(confirmSavePanel(in: app, directoryURL: ephemeralDir))
        XCTAssertTrue(waitForFileExistence(at: savedPackURL, timeout: 5))
        XCTAssertTrue(findStatusElement(in: app, containing: "Saved TaxYear.sanebooks").waitForExistence(timeout: 5))
        keepScreenshot(app, name: "share-pack-saved")
        app.terminate()

        let readerApp = makeApp(scene: "reader")
        defer { readerApp.terminate() }
        readerApp.launch()
        XCTAssertTrue(readerApp.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(readerApp.staticTexts["ZecBooks Reader · Proof Pack"].waitForExistence(timeout: 5))

        readerApp.buttons["Choose File…"].click()
        XCTAssertTrue(confirmOpenPanel(in: readerApp, fileURL: savedPackURL))

        let readerPassphrase = readerApp.secureTextFields["Passphrase"]
        let unlockButton = readerApp.buttons["Unlock"]
        XCTAssertTrue(readerPassphrase.waitForExistence(timeout: 5))
        clearAndType("wrong-ephemeral-passphrase", into: readerPassphrase)
        unlockButton.click()
        XCTAssertTrue(findStatusElement(in: readerApp, containing: "Wrong passphrase").waitForExistence(timeout: 5))

        clearAndType(passphrase, into: readerPassphrase)
        unlockButton.click()
        XCTAssertTrue(findStatusElement(in: readerApp, containing: "Pack unlocked").waitForExistence(timeout: 5))
        XCTAssertTrue(readerApp.staticTexts["Category rollup"].waitForExistence(timeout: 5))
        XCTAssertTrue(findStatusElement(in: readerApp, containing: "Income").waitForExistence(timeout: 5))
        keepScreenshot(readerApp, name: "reader-unlocked")
    }

    func testDiscreetModeMasksAmountsInLedgerAndDetail() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        let discreetButton = app.buttons["sanebooks.privacy.discreet-mode"]
        XCTAssertTrue(waitForHittability(of: discreetButton, timeout: 5))
        if (discreetButton.value as? String)?.localizedCaseInsensitiveContains("On") == true {
            discreetButton.click()
        }
        XCTAssertFalse(app.staticTexts["•••• ZEC"].exists)

        discreetButton.click()
        XCTAssertTrue(app.staticTexts["•••• ZEC"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["•••• USD*"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue((discreetButton.value as? String)?.localizedCaseInsensitiveContains("masked") == true)

        let firstRow = app.descendants(matching: .any)["sanebooks.ledger.note-row"].firstMatch
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5))
        XCTAssertTrue(firstRow.label.localizedCaseInsensitiveContains("masked"))
        keepScreenshot(app, name: "discreet-ledger")

        firstRow.click()
        XCTAssertTrue(app.staticTexts["Transaction"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["•••• ZEC"].waitForExistence(timeout: 5))
        keepScreenshot(app, name: "discreet-detail")

        app.buttons["sanebooks.nav.back-to-ledger"].click()
        XCTAssertTrue(discreetButton.waitForExistence(timeout: 5))
        discreetButton.click()
        XCTAssertTrue((discreetButton.value as? String)?.localizedCaseInsensitiveContains("Off") == true)
    }

    func testSettingsTextSizeChangePersistsAcrossRelaunch() {
        let firstLaunch = makeApp(scene: "ledger")
        firstLaunch.launch()
        XCTAssertTrue(firstLaunch.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(firstLaunch.buttons["sanebooks.nav.settings"].waitForExistence(timeout: 10))
        firstLaunch.buttons["sanebooks.nav.settings"].click()

        let appearanceTab = firstLaunch.buttons["Appearance"]
        XCTAssertTrue(appearanceTab.waitForExistence(timeout: 5))
        appearanceTab.click()

        let textSizePicker = firstLaunch.popUpButtons["sanebooks.appearance.text-size"]
        XCTAssertTrue(textSizePicker.waitForExistence(timeout: 5))
        textSizePicker.click()
        let extraLargeItem = firstLaunch.menuItems["Extra Large"]
        XCTAssertTrue(extraLargeItem.waitForExistence(timeout: 5))
        extraLargeItem.click()

        firstLaunch.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(firstLaunch.scrollViews["sanebooks.ledger.large-text-scroll"].waitForExistence(timeout: 5))
        XCTAssertTrue(firstLaunch.buttons["sanebooks.nav.vault"].isHittable)
        XCTAssertTrue(firstLaunch.buttons["New Proof Pack"].isHittable)
        keepScreenshot(firstLaunch, name: "settings-text-size-extra-large")
        firstLaunch.terminate()

        let relaunched = makeApp(scene: "ledger")
        defer { relaunched.terminate() }
        relaunched.launch()
        XCTAssertTrue(relaunched.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(relaunched.staticTexts["sanebooks.vault.name"].waitForExistence(timeout: 5))
        XCTAssertTrue(relaunched.scrollViews["sanebooks.ledger.large-text-scroll"].waitForExistence(timeout: 5))
        XCTAssertTrue(relaunched.buttons["sanebooks.nav.vault"].isHittable)
        XCTAssertTrue(relaunched.buttons["sanebooks.nav.proof-packs"].isHittable)
        XCTAssertTrue(relaunched.buttons["sanebooks.nav.settings"].isHittable)
        XCTAssertTrue(relaunched.buttons["New Proof Pack"].isHittable)

        relaunched.buttons["sanebooks.nav.settings"].click()
        XCTAssertTrue(relaunched.buttons["Appearance"].waitForExistence(timeout: 5))
        relaunched.buttons["Appearance"].click()
        let relaunchedPicker = relaunched.popUpButtons["sanebooks.appearance.text-size"]
        XCTAssertTrue(relaunchedPicker.waitForExistence(timeout: 5))
        XCTAssertEqual(relaunchedPicker.value as? String, "Extra Large")
        keepScreenshot(relaunched, name: "settings-text-size-relaunch")

        relaunchedPicker.click()
        let standardItem = relaunched.menuItems["Standard"]
        if standardItem.waitForExistence(timeout: 5) { standardItem.click() }
        relaunched.typeKey("w", modifierFlags: .command)
    }

    func testRemoveVaultRequiresConfirmationAndClearsLocalState() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sanebooks.nav.settings"].waitForExistence(timeout: 10))
        app.buttons["sanebooks.nav.settings"].click()

        let vaultTab = app.buttons["Vault"]
        if vaultTab.waitForExistence(timeout: 3), vaultTab.isHittable { vaultTab.click() }

        let removeTrigger = app.buttons["sanebooks.settings.remove-vault"]
        XCTAssertTrue(removeTrigger.waitForExistence(timeout: 5))
        removeTrigger.click()
        XCTAssertTrue(app.staticTexts["Remove this vault?"].waitForExistence(timeout: 5))
        findAlertButton(in: app, title: "Cancel").click()
        XCTAssertTrue(app.staticTexts["Active"].waitForExistence(timeout: 5))

        removeTrigger.click()
        XCTAssertTrue(app.staticTexts["Remove this vault?"].waitForExistence(timeout: 5))
        let confirmRemove = findAlertButton(in: app, title: "Remove vault")
        XCTAssertTrue(confirmRemove.waitForExistence(timeout: 5))
        confirmRemove.click()

        XCTAssertTrue(app.staticTexts["No vault imported"].waitForExistence(timeout: 5))
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Import Viewing Key"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["sanebooks.vault.name"].exists)
        keepScreenshot(app, name: "remove-vault-cleared")
    }

    func testAdaptiveEnvironmentMatrixKeepsCoreControlsReachable() {
        let baseline = makeApp(scene: "ledger")
        baseline.launch()
        XCTAssertTrue(baseline.windows.firstMatch.waitForExistence(timeout: 10))
        let baselineVaultName = baseline.staticTexts["sanebooks.vault.name"]
        XCTAssertTrue(baselineVaultName.waitForExistence(timeout: 5))
        let baselineTextHeight = baselineVaultName.frame.height
        baseline.terminate()

        let configurations: [(name: String, arguments: [String])] = [
            ("rtl", ["--e2e-layout-rtl"]),
            ("accessibility-text", ["--e2e-accessibility-text"]),
        ]

        for configuration in configurations {
            let app = makeApp(scene: "ledger", extraArguments: configuration.arguments)
            app.launch()

            XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["sanebooks.nav.vault"].isHittable)
            XCTAssertTrue(app.buttons["sanebooks.nav.proof-packs"].isHittable)
            XCTAssertTrue(app.buttons["sanebooks.nav.settings"].isHittable)
            XCTAssertTrue(app.buttons["New Proof Pack"].isHittable)
            keepScreenshot(app, name: "ledger-\(configuration.name)")
            if configuration.name == "accessibility-text" {
                let enlargedVaultName = app.staticTexts["sanebooks.vault.name"]
                XCTAssertTrue(enlargedVaultName.waitForExistence(timeout: 5))
                XCTAssertGreaterThan(
                    enlargedVaultName.frame.height,
                    baselineTextHeight * 1.2,
                    "Accessibility text must visibly scale, not only keep controls reachable."
                )

                let outerScrollView = app.scrollViews["sanebooks.ledger.large-text-scroll"]
                XCTAssertTrue(outerScrollView.waitForExistence(timeout: 5))
                let rowsScrollView = app.scrollViews["sanebooks.ledger.rows-scroll"]
                XCTAssertTrue(rowsScrollView.waitForExistence(timeout: 5))
                let ledgerRow = app.descendants(matching: .any)["sanebooks.ledger.note-row"].firstMatch
                XCTAssertTrue(ledgerRow.waitForExistence(timeout: 5))
                for _ in 0 ..< 4 where !ledgerRow.isHittable {
                    outerScrollView.swipeUp(velocity: .slow)
                }
                XCTAssertTrue(
                    waitForHittability(of: ledgerRow, timeout: 5),
                    "Large-text users must reach rows by scrolling the ledger once, without a nested vertical scroller."
                )
                XCTAssertTrue(rowsScrollView.isHittable)
                keepScreenshot(app, name: "ledger-accessibility-text-scrolled")
            }
            app.terminate()
        }
    }

    func testKeyboardShortcutsReachPrimaryJourneys() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(app.staticTexts["New Proof Pack"].waitForExistence(timeout: 5))

        app.typeKey("i", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))

        app.typeKey("o", modifierFlags: .command)
        XCTAssertTrue(app.buttons["Choose File…"].waitForExistence(timeout: 5))
        keepScreenshot(app, name: "keyboard-reader-journey")
    }

    func testDockMenuRoutesReachCoreActionsWithoutDuplicateWindows() {
        let app = makeApp(scene: "ledger")
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sanebooks.nav.vault"].waitForExistence(timeout: 10))
        let dock = XCUIApplication(bundleIdentifier: "com.apple.dock")
        let tile = dock.dockItems["ZecBooks"]
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        func selectDockRoute(_ title: String) {
            tile.rightClick()
            let item = dock.menuItems[title]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            XCTAssertFalse(item.frame.isEmpty)
            XCTAssertTrue(item.isEnabled)
            item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        }
        selectDockRoute("New Proof Pack")
        XCTAssertTrue(app.staticTexts["New Proof Pack"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
        selectDockRoute("Import Viewing Key…")
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
        selectDockRoute("Open Proof Pack…")
        XCTAssertTrue(app.buttons["Choose File…"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
        selectDockRoute("Settings…")
        XCTAssertTrue(app.buttons["About"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 2)
        keepScreenshot(app, name: "dock-menu-settings")
        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)
    }

    func testAppMenuRoutesReachCoreActionsWithoutDuplicateWindows() {
        let app = makeApp(scene: "ledger")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sanebooks.nav.vault"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.windows.count, 1)

        let fileMenu = app.menuBars.menuBarItems["File"]
        XCTAssertTrue(fileMenu.waitForExistence(timeout: 5))

        fileMenu.click()
        app.menuItems["New Proof Pack"].click()
        XCTAssertTrue(app.staticTexts["New Proof Pack"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)

        fileMenu.click()
        app.menuItems["Import Viewing Key…"].click()
        XCTAssertTrue(app.buttons["Import from Zashi / Zodl…"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)

        fileMenu.click()
        app.menuItems["Open Proof Pack…"].click()
        XCTAssertTrue(app.buttons["Choose File…"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)

        let appMenu = app.menuBars.menuBarItems["ZecBooks"].exists
            ? app.menuBars.menuBarItems["ZecBooks"]
            : app.menuBars.menuBarItems.element(boundBy: 1)
        XCTAssertTrue(appMenu.waitForExistence(timeout: 5))
        appMenu.click()
        app.menuItems["Settings…"].click()
        XCTAssertTrue(app.buttons["About"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 2)
        keepScreenshot(app, name: "app-menu-routes")

        app.typeKey("w", modifierFlags: .command)
        XCTAssertEqual(app.windows.count, 1)
    }

    func testAboutDonationControlIsVisibleAndReachable() {
        let app = makeApp(scene: "welcome")
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        app.typeKey(",", modifierFlags: .command)

        let about = app.buttons["About"]
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        XCTAssertTrue(about.isHittable)
        about.click()

        let donate = app.buttons["Donate on GitHub"]
        XCTAssertTrue(donate.waitForExistence(timeout: 5))
        XCTAssertTrue(donate.isHittable)

        let report = app.buttons["Report Public Issue"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertTrue(report.isHittable)
        report.click()

        let feedbackTitle = app.staticTexts["Report an Issue"]
        XCTAssertTrue(feedbackTitle.waitForExistence(timeout: 5))
        keepScreenshot(app, name: "about-bug-report")

        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 3))
        cancel.click()

        XCTAssertTrue(donate.waitForExistence(timeout: 5))
        keepScreenshot(app, name: "about-donation")
        app.typeKey("w", modifierFlags: .command)
    }

    func testPrivateZashiImportScenesWhenFixtureProvided() throws {
        guard let fixturePath = ProcessInfo.processInfo.environment["SANEBOOKS_E2E_ZASHI_DB"],
              FileManager.default.fileExists(atPath: fixturePath)
        else {
            throw XCTSkip("Set SANEBOOKS_E2E_ZASHI_DB to run the private wallet-import scene matrix.")
        }

        verifyPrivateZashiScene("zashi-ledger", expectedText: "ZecBooks", fixturePath: fixturePath)
        verifyPrivateZashiScene("zashi-detail", expectedText: "Transaction", fixturePath: fixturePath)
        verifyPrivateZashiScene("zashi-pack", expectedText: "New Proof Pack", fixturePath: fixturePath)
        verifyPrivateZashiScene("zashi-share", expectedText: "Share Proof Pack", fixturePath: fixturePath)
    }

    private func verifyPrivateZashiScene(
        _ scene: String,
        expectedText: String,
        fixturePath: String
    ) {
        let app = makeApp(
            scene: scene,
            extraArguments: ["--e2e-import-db=\(fixturePath)"]
        )
        defer { app.terminate() }
        app.launch()

        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts[expectedText].waitForExistence(timeout: 15))

        keepScreenshot(app, name: scene)
    }

    /// AX and LaunchServices work can outlive each window. Give the Mini
    /// a quiet interval between launches, including the layout matrix.
    private static var lastLaunchAdmission: TimeInterval?

    private func waitForLaunchCapacity() {
        let host = ProcessInfo.processInfo
        let deadline = host.systemUptime + 60
        let threshold = Double(host.activeProcessorCount) * 0.625
        while host.systemUptime < deadline {
            let now = host.systemUptime
            var load = 0.0
            let measured = getloadavg(&load, 1) == 1 && load.isFinite && load >= 0
            let spaced = Self.lastLaunchAdmission.map { now - $0 >= 12 } ?? true
            if measured, load < threshold, spaced {
                Self.lastLaunchAdmission = now
                return
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
        }
        XCTFail("Mini launch held after one minute waiting for spare CPU capacity.")
    }

    private func makeApp(
        scene: String,
        extraArguments: [String] = []
    ) -> XCUIApplication {
        continueAfterFailure = false
        waitForLaunchCapacity()
        let app = XCUIApplication()
        let id = sessionID
        app.launchEnvironment["SANEBOOKS_UI_SESSION"] = id
        addTeardownBlock {
            let suite = "SaneBooksUITests." + id
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        app.launchEnvironment["SANEBOOKS_FORCE_MOCK"] = "1"
        app.launchEnvironment["SANEAPPS_DISABLE_KEYCHAIN"] = "1"
        app.launchArguments = [
            "-ApplePersistenceIgnoreState",
            "YES",
            "--e2e-scene=\(scene)",
            "--sane-no-keychain",
        ] + extraArguments
        addTeardownBlock {
            app.terminate()
        }
        return app
    }

    private func keepScreenshot(_ app: XCUIApplication, name: String) {
        keepWindow(app.windows.firstMatch, name: name)
    }

    private func waitForHittability(of element: XCUIElement, timeout: TimeInterval) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hittable == true"),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    private func clearAndType(_ text: String, into element: XCUIElement) {
        element.click()
        element.typeKey("a", modifierFlags: .command)
        element.typeKey(XCUIKeyboardKey.delete.rawValue, modifierFlags: [])
        element.typeText(text)
    }

    private func findStatusElement(in app: XCUIApplication, containing fragment: String) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", fragment, fragment))
            .firstMatch
    }

    private func findAlertButton(in app: XCUIApplication, title: String) -> XCUIElement {
        if app.dialogs.buttons[title].exists { return app.dialogs.buttons[title] }
        if app.sheets.buttons[title].exists { return app.sheets.buttons[title] }
        return app.buttons[title].firstMatch
    }

    private func confirmSavePanel(in app: XCUIApplication, directoryURL: URL) -> Bool {
        let saveButton = app.dialogs.buttons["Save"].waitForExistence(timeout: 5)
            ? app.dialogs.buttons["Save"]
            : app.buttons["Save"]
        guard saveButton.waitForExistence(timeout: 5) else { return false }
        app.typeKey("g", modifierFlags: [.command, .shift])
        guard enterGoToPath(directoryURL.path, in: app),
              waitForHittability(of: saveButton, timeout: 5)
        else { return false }
        saveButton.click()
        return true
    }

    private func confirmOpenPanel(in app: XCUIApplication, fileURL: URL) -> Bool {
        let openButton = app.dialogs.buttons["Open"].waitForExistence(timeout: 5)
            ? app.dialogs.buttons["Open"]
            : app.buttons["Open"]
        guard openButton.waitForExistence(timeout: 5) else { return false }
        app.typeKey("g", modifierFlags: [.command, .shift])
        guard enterGoToPath(fileURL.path, in: app) else { return false }
        if openButton.waitForExistence(timeout: 3), openButton.isHittable {
            openButton.click()
        }
        return true
    }

    private func enterGoToPath(_ path: String, in app: XCUIApplication) -> Bool {
        let candidates: [XCUIElement] = [
            app.sheets.firstMatch.comboBoxes.firstMatch,
            app.sheets.firstMatch.textFields.firstMatch,
            app.dialogs.firstMatch.sheets.firstMatch.textFields.firstMatch,
            app.dialogs.firstMatch.comboBoxes.firstMatch,
        ]
        var targetField: XCUIElement?
        for _ in 0 ..< 30 {
            if let found = candidates.first(where: { $0.exists }) {
                targetField = found
                break
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        guard let field = targetField else { return false }
        field.click()
        field.typeKey("a", modifierFlags: .command)
        field.typeText(path)
        field.typeKey(XCUIKeyboardKey.return.rawValue, modifierFlags: [])
        return true
    }

    private func waitForFileExistence(at url: URL, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if FileManager.default.fileExists(atPath: url.path) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return FileManager.default.fileExists(atPath: url.path)
    }
}
