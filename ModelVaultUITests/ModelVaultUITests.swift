import XCTest

final class ModelVaultUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Any element with this label — the inspector shows the shape name as a rename button.
    private func labeled(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Launches the app with the CAD editor's first-launch intro suppressed (the launch
    /// argument overrides the `@AppStorage` flag via NSArgumentDomain) — tests that aren't
    /// about the intro shouldn't have to dismiss it.
    private func launchApp() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-hasSeenCADEditorIntro", "YES"]
        app.launch()
        return app
    }

    /// Creates a minimal named model via the CAD editor so tests don't depend on shared,
    /// order-sensitive seed data — each test that needs "some model in the library" makes
    /// its own with a unique name.
    @discardableResult
    private func createSimpleModel(_ app: XCUIApplication, name: String) -> XCUIElement {
        element(app, "libraryAddMenu").tap()
        let createModel = element(app, "menuCreateModel")
        XCTAssertTrue(createModel.waitForExistence(timeout: 5))
        createModel.tap()

        let sceneView = element(app, "cadSceneView")
        XCTAssertTrue(sceneView.waitForExistence(timeout: 10))

        let boxButton = element(app, "shapeButton.box")
        XCTAssertTrue(boxButton.waitForExistence(timeout: 5))
        boxButton.tap()

        let saveButton = element(app, "cadSaveButton")
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        saveButton.tap()

        let nameField = element(app, "cadModelNameField")
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.tap()
        // Plain SwiftUI TextField has no built-in clear button — back-space out the default
        // text before typing our own unique name.
        if let currentValue = nameField.value as? String, !currentValue.isEmpty {
            let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: currentValue.count)
            nameField.typeText(deleteString)
        }
        nameField.typeText(name)

        let saveConfirm = element(app, "cadSaveConfirm")
        XCTAssertTrue(saveConfirm.waitForExistence(timeout: 5))
        let mergeFinished = NSPredicate(format: "enabled == true")
        expectation(for: mergeFinished, evaluatedWith: saveConfirm)
        waitForExpectations(timeout: 30)
        saveConfirm.tap()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let card = app.staticTexts[name]
        XCTAssertTrue(card.waitForExistence(timeout: 15), "Newly created model '\(name)' should appear in the library")
        return card
    }

    func testLibraryLaunches() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10), "Library title should appear on launch")
        XCTAssertTrue(element(app, "libraryAddMenu").waitForExistence(timeout: 5), "Add menu button should be visible")
    }

    /// End-to-end: open the CAD editor, add a solid box and a hole cylinder, save, and verify
    /// the merged model shows up back in the library. Exercises the full pipeline (touch UI →
    /// CADDocument → background CSG merge → SCNScene.write → LibraryStore.rescan → grid).
    func testCreateSaveAndSeeModelInLibrary() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))

        element(app, "libraryAddMenu").tap()
        let createModel = element(app, "menuCreateModel")
        XCTAssertTrue(createModel.waitForExistence(timeout: 5), "Create-model menu item should appear")
        createModel.tap()

        let sceneView = element(app, "cadSceneView")
        XCTAssertTrue(sceneView.waitForExistence(timeout: 10), "CAD editor scene should appear")

        let boxButton = element(app, "shapeButton.box")
        XCTAssertTrue(boxButton.waitForExistence(timeout: 5), "Box shape button should be visible in the shape library panel")
        boxButton.tap()

        // Adding a shape selects it — the inspector's role picker should now be visible.
        XCTAssertTrue(labeled(app, "Quader").waitForExistence(timeout: 5), "Inspector should show the newly added box")

        // The inspector replaces the shape bar; "+" brings it back.
        element(app, "addShapeButton").tap()
        let cylinderButton = element(app, "shapeButton.cylinder")
        XCTAssertTrue(cylinderButton.waitForExistence(timeout: 5))
        cylinderButton.tap()
        XCTAssertTrue(labeled(app, "Zylinder").waitForExistence(timeout: 5), "Inspector should show the newly added cylinder")

        // Mark the cylinder as a hole so the merge exercises subtract, not just union.
        let holeToggle = app.buttons["Aussparung (Loch)"]
        XCTAssertTrue(holeToggle.waitForExistence(timeout: 5))
        holeToggle.tap()

        let saveButton = element(app, "cadSaveButton")
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        XCTAssertTrue(saveButton.isEnabled, "Save should be enabled once shapes exist")
        saveButton.tap()

        let nameField = element(app, "cadModelNameField")
        XCTAssertTrue(nameField.waitForExistence(timeout: 5), "Save sheet should appear")

        let saveConfirm = element(app, "cadSaveConfirm")
        XCTAssertTrue(saveConfirm.waitForExistence(timeout: 5))
        // The CSG merge runs in the background on sheet appearance; wait for it to finish
        // (button re-enables) before confirming — this is the actual CSG correctness/perf path.
        let mergeFinished = NSPredicate(format: "enabled == true")
        expectation(for: mergeFinished, evaluatedWith: saveConfirm)
        waitForExpectations(timeout: 30)
        saveConfirm.tap()

        // Saving dismisses back to the library; the new model (default name "Mein Modell")
        // should now be scanned in and visible in the grid.
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        // Earlier runs leave "Mein Modell", "Mein Modell 2", … behind; the newest is listed first.
        let saved = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Mein Modell'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "Saved CAD model should appear in the library")
    }

    /// Opens an existing model, enters the CAD editor via "Bearbeiten" (which loads the model's
    /// own mesh as a base shape — the code path with the millimeter-scale bug fixed earlier),
    /// and checks it doesn't crash and returns cleanly without saving.
    func testEditExistingModelOpensEditor() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let card = createSimpleModel(app, name: "EditFlow\(Int.random(in: 1000...9999))")
        card.tap()

        let editButton = app.buttons["Bearbeiten"]
        XCTAssertTrue(editButton.waitForExistence(timeout: 10), "Viewer should show an Edit button")
        editButton.tap()

        let sceneView = element(app, "cadSceneView")
        XCTAssertTrue(sceneView.waitForExistence(timeout: 10), "CAD editor should open with the model loaded as a base shape")

        let cancelButton = app.buttons["Abbrechen"]
        XCTAssertTrue(cancelButton.waitForExistence(timeout: 5))
        cancelButton.tap()

        // The CAD editor is a fullScreenCover presented from the model viewer (which itself is
        // pushed on the library's nav stack) — cancelling returns one level, to the viewer, not
        // all the way to the library root.
        XCTAssertTrue(editButton.waitForExistence(timeout: 10), "Cancelling should return to the model viewer without crashing")
    }

    /// Long-press a model card's context menu and delete it — verifies the destructive action
    /// actually removes the file and updates the grid.
    func testDeleteModel() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let name = "DeleteFlow\(UUID().uuidString.prefix(6))"
        let card = createSimpleModel(app, name: name)
        card.tap()
        let actions = app.buttons["Weitere Aktionen"]
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        let deleteMenuItem = app.buttons["Löschen"]
        XCTAssertTrue(deleteMenuItem.waitForExistence(timeout: 5), "Context menu should offer Löschen")
        deleteMenuItem.tap()

        // Deleting is now confirmed first, so a stray tap can't destroy a file.
        let confirm = element(app, "confirmDelete")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Delete should ask for confirmation")
        confirm.tap()

        let predicate = NSPredicate(format: "exists == false")
        expectation(for: predicate, evaluatedWith: card)
        waitForExpectations(timeout: 10)

        app.terminate()
        app.launch()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryViewMenu").tap()
        element(app, "libraryTrash").tap()
        let entryActions = app.buttons["Aktionen für \(name)"]
        XCTAssertTrue(entryActions.waitForExistence(timeout: 5))
        entryActions.tap()
        app.buttons["Wiederherstellen"].tap()
        app.buttons["Fertig"].tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 10))
    }

    /// Types an exact width into the new dimension field and checks it takes effect and the
    /// model still saves cleanly — the precise "TinkerCAD-style" edge-length editing path.
    func testEditExactWidthDimension() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryAddMenu").tap()
        element(app, "menuCreateModel").tap()

        let sceneView = element(app, "cadSceneView")
        XCTAssertTrue(sceneView.waitForExistence(timeout: 10))

        let boxButton = element(app, "shapeButton.box")
        XCTAssertTrue(boxButton.waitForExistence(timeout: 5))
        boxButton.tap()

        let widthField = element(app, "dimensionField.width")
        XCTAssertTrue(widthField.waitForExistence(timeout: 5), "Width field should appear once a shape is selected")
        let initialValue = widthField.value as? String ?? ""
        XCTAssertTrue(initialValue.contains("20"), "Default box width should read 20 mm, got '\(initialValue)'")

        widthField.tap()
        if !initialValue.isEmpty {
            widthField.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: initialValue.count))
        }
        widthField.typeText("55\n")

        let updatedValue = widthField.value as? String ?? ""
        XCTAssertTrue(updatedValue.contains("55"), "Width field should reflect the typed exact value, got '\(updatedValue)'")

        let saveButton = element(app, "cadSaveButton")
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        saveButton.tap()

        let saveConfirm = element(app, "cadSaveConfirm")
        XCTAssertTrue(saveConfirm.waitForExistence(timeout: 5))
        let mergeFinished = NSPredicate(format: "enabled == true")
        expectation(for: mergeFinished, evaluatedWith: saveConfirm)
        waitForExpectations(timeout: 30)
        saveConfirm.tap()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
    }

    /// First open of the CAD editor shows the controls explainer; dismissing it lands in a
    /// usable editor. The launch argument forces the "not seen yet" state regardless of what
    /// earlier runs stored, so this stays deterministic.
    func testEditorIntroShownOnFirstOpen() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-hasSeenCADEditorIntro", "NO"]
        app.launch()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryAddMenu").tap()
        element(app, "menuCreateModel").tap()

        XCTAssertTrue(app.staticTexts["So funktioniert der Editor"].waitForExistence(timeout: 10),
                      "Controls intro sheet should appear on first editor open")
        XCTAssertTrue(app.staticTexts["Oranger Kegel"].exists, "Intro should explain the lift handle")

        let introShot = XCTAttachment(screenshot: app.screenshot())
        introShot.name = "editor-intro-sheet"
        introShot.lifetime = .keepAlways
        add(introShot)

        element(app, "introDismissButton").tap()

        let boxButton = element(app, "shapeButton.box")
        XCTAssertTrue(boxButton.waitForExistence(timeout: 5), "Editor should be usable after dismissing the intro")
        boxButton.tap()
        XCTAssertTrue(labeled(app, "Quader").waitForExistence(timeout: 5))
    }


    /// Writes a 10×10×40 mm binary STL (Z-up, like every slicer export) to a temp file.
    private func makeTowerSTL(reverseFirstFace: Bool = false) throws -> URL {
        let (w, d, h): (Float, Float, Float) = (10, 10, 40)
        var v: [SIMD3<Float>] = []
        for x in [0, w] { for y in [0, d] { for z in [0, h] { v.append(SIMD3(x, y, z)) } } }
        let faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        var data = Data(count: 80)
        var count = UInt32(faces.count * 2)
        data.append(Data(bytes: &count, count: 4))
        for (face, (a, b, c, e)) in faces.enumerated() {
            let first = reverseFirstFace && face == 0 ? (a, c, b) : (a, b, c)
            for tri in [first, (a, c, e)] {
                var floats: [Float] = [0, 0, 0]
                for i in [tri.0, tri.1, tri.2] { floats += [v[i].x, v[i].y, v[i].z] }
                data.append(floats.withUnsafeBytes { Data($0) })
                data.append(contentsOf: [0, 0])
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(reverseFirstFace ? "UITestTurmNetzfehler.stl" : "UITestTurm.stl")
        try data.write(to: url)
        return url
    }

    /// Imports an STL through the real import pipeline (debug launch env instead of the system
    /// document picker), checks the single import opens the viewer and the info panel reports
    /// the true millimeter dimensions with the tall axis as height.
    func testImportedSTLOpensViewerWithDimensions() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-hasSeenCADEditorIntro", "YES"]
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL().path
        app.launch()

        let info = app.buttons["Infos"]
        XCTAssertTrue(info.waitForExistence(timeout: 15), "A single imported model should open in the viewer")
        info.tap()

        XCTAssertTrue(app.staticTexts["40 mm"].waitForExistence(timeout: 10), "Height of the tower should read 40 mm")
        XCTAssertTrue(app.staticTexts["10 mm"].exists)
        XCTAssertTrue(app.staticTexts["12"].exists, "A box STL has 12 triangles")
        XCTAssertTrue(element(app, "printabilityLabel").exists, "A closed box should be checked for printability")
        XCTAssertTrue(app.staticTexts["Keine Kantenfehler erkannt"].exists, "The tower STL is watertight")
        let volume = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'cm³'")).firstMatch
        XCTAssertTrue(volume.exists, "Volume should be shown")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "viewer-info-panel"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testPrintCheckFlagsInconsistentWinding() throws {
        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL(reverseFirstFace: true).path
        app.launch()
        let info = app.buttons["Infos"]
        XCTAssertTrue(info.waitForExistence(timeout: 15))
        info.tap()
        XCTAssertTrue(app.staticTexts["Netzfehler erkannt"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Uneinheitlich orientierte Kanten"].exists)
        XCTAssertFalse(app.staticTexts["Volumen"].exists)
    }

    /// The empty library must explain how to add models instead of showing a blank screen.
    func testEmptyLibraryOffersImportOptions() throws {
        let app = launchApp()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryAddMenu").tap()
        let help = app.buttons["Alle Möglichkeiten …"]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        help.tap()
        XCTAssertTrue(app.staticTexts["Aus Dateien wählen"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Teilen-Menü"].exists, "Help should explain the share-sheet route")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "add-models-sheet"
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func launchWithImportedTower() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += ["-hasSeenCADEditorIntro", "YES"]
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL().path
        app.launch()
        XCTAssertTrue(app.buttons["Infos"].waitForExistence(timeout: 15))
        return app
    }

    func testImportHistorySurvivesRelaunchAndOpensModel() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try makeTowerSTL()
        let suffix = String(UUID().uuidString.prefix(6))
        let first = folder.appendingPathComponent("ImportA-\(suffix).stl")
        let second = folder.appendingPathComponent("ImportB-\(suffix).stl")
        let unsupported = folder.appendingPathComponent("Installationsnotiz.txt")
        try FileManager.default.copyItem(at: fixture, to: first)
        try FileManager.default.copyItem(at: fixture, to: second)
        try Data("Test".utf8).write(to: unsupported)

        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = [first, second, unsupported].map(\.path).joined(separator: ":")
        app.launch()
        XCTAssertTrue(app.staticTexts[first.deletingPathExtension().lastPathComponent].firstMatch.waitForExistence(timeout: 15))
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "MV_DEBUG_IMPORT")
        app.launch()

        let menu = element(app, "libraryViewMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        element(app, "libraryImportHistory").tap()
        app.buttons["Mit Hinweisen"].tap()
        let report = app.buttons["2 Modelle importiert"].firstMatch
        let reportRow = report.exists ? report : app.staticTexts["2 Modelle importiert"].firstMatch
        XCTAssertTrue(reportRow.waitForExistence(timeout: 5))
        reportRow.tap()

        XCTAssertTrue(app.staticTexts[unsupported.lastPathComponent].waitForExistence(timeout: 5))
        app.buttons[first.lastPathComponent].tap()
        XCTAssertTrue(app.buttons["Infos"].waitForExistence(timeout: 10))
    }

    func testLibrarySourceFilterAndFormatSearch() throws {
        let app = XCUIApplication()
        let fixtures = [try makeTowerSTL(), try makeTowerSTL(reverseFirstFace: true)]
        app.launchEnvironment["MV_DEBUG_IMPORT"] = fixtures.map(\.path).joined(separator: ":")
        app.launch()

        let menu = element(app, "libraryViewMenu")
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        app.buttons["Bibliotheksquellen"].tap()
        let local = app.buttons["libraryLocalSource"]
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        local.tap()

        let removeFilter = app.buttons["clearSourceFilter"]
        XCTAssertTrue(removeFilter.waitForExistence(timeout: 5))
        removeFilter.tap()
        XCTAssertFalse(removeFilter.exists)

        let openSearch = app.buttons["Suchen"]
        if openSearch.exists { openSearch.tap() }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Turm STL")
        XCTAssertTrue(app.staticTexts["UITestTurm"].firstMatch.waitForExistence(timeout: 5))
        search.typeText(" TXT")
        XCTAssertTrue(app.staticTexts["Keine Treffer"].waitForExistence(timeout: 5))
    }

    func testPinnedModelSurvivesRelaunchAndOpensFromShelf() throws {
        let fixture = try makeTowerSTL()
        let name = "Pin-" + UUID().uuidString.prefix(6)
        let url = fixture.deletingLastPathComponent().appendingPathComponent(name + ".stl")
        try FileManager.default.copyItem(at: fixture, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = url.path
        app.launch()
        let actions = app.buttons["Weitere Aktionen"]
        XCTAssertTrue(actions.waitForExistence(timeout: 15))
        actions.tap()
        let pin = app.buttons["toggleModelPin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        pin.tap()

        app.terminate()
        app.launchEnvironment.removeValue(forKey: "MV_DEBUG_IMPORT")
        app.launch()
        let pinned = app.buttons["pinnedModel." + name]
        XCTAssertTrue(pinned.waitForExistence(timeout: 10))
        pinned.tap()
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        XCTAssertTrue(pin.waitForExistence(timeout: 5))
        XCTAssertEqual(pin.label, "Anheftung lösen")
        pin.tap()
    }

    func testBatchExportSharesZIPWithTwoConvertedModels() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fixture = try makeTowerSTL()
        let suffix = String(UUID().uuidString.prefix(6))
        let names = ["SerieA-" + suffix, "SerieB-" + suffix]
        let urls = names.map { folder.appendingPathComponent($0).appendingPathExtension("stl") }
        for url in urls { try FileManager.default.copyItem(at: fixture, to: url) }

        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = urls.map(\.path).joined(separator: ":")
        app.launch()
        XCTAssertTrue(app.staticTexts[names[0]].firstMatch.waitForExistence(timeout: 15))
        let select = app.buttons["quickStartSelection"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        for name in names {
            app.staticTexts[name].firstMatch.tap()
        }
        element(app, "selectionShareMenu").tap()
        element(app, "openBatchExport").tap()
        let start = app.buttons["startBatchExport"]
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()

        let share = app.buttons["shareBatchExport"]
        XCTAssertTrue(share.waitForExistence(timeout: 15))
        XCTAssertEqual(element(app, "batchExportSummary").label, "2 von 2 exportiert")
        let zip = app.buttons["shareBatchZIP"]
        XCTAssertTrue(zip.exists)
        zip.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5))
    }

    func testViewerSectionFlipsVisibleHalfAndCloses() throws {
        let app = try launchWithImportedTower()
        app.buttons["Ansicht"].tap()
        app.buttons["Vorne"].tap()
        let section = app.buttons["toggleViewerSection"]
        XCTAssertTrue(section.waitForExistence(timeout: 5))
        section.tap()
        let slider = app.sliders["viewerSectionSlider"]
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "viewerSectionPosition").label, "50 %")

        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        capture("section-lower-half")
        let flip = app.buttons["flipViewerSection"]
        flip.tap()
        XCTAssertEqual(flip.value as? String, "Größere Koordinaten sichtbar")
        capture("section-upper-half")

        slider.adjust(toNormalizedSliderPosition: 0.7)
        XCTAssertNotEqual(element(app, "viewerSectionPosition").label, "50 %")
        section.tap()
        XCTAssertFalse(slider.exists)
        XCTAssertTrue(app.buttons["toggleViewerMeasurement"].isEnabled)

        // Picking another tool replaces the section view.
        section.tap()
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        app.buttons["Farbe"].tap()
        XCTAssertTrue(app.staticTexts["Filamentfarbe"].waitForExistence(timeout: 5))
        XCTAssertFalse(slider.exists)
    }

    func testViewerMeasuresRightAngleOnModelSurface() throws {
        let app = try launchWithImportedTower()
        app.buttons["Ansicht"].tap()
        app.buttons["Vorne"].tap()
        app.buttons["toggleViewerMeasurement"].tap()
        app.buttons["Winkel"].tap()

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.46)).tap()
        XCTAssertTrue(app.staticTexts["Tippe auf den Scheitelpunkt."].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.50)).tap()
        XCTAssertTrue(app.staticTexts["Tippe auf den dritten Punkt am Modell."].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.53, dy: 0.50)).tap()

        let result = element(app, "viewerMeasurementResult")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(result.label.hasSuffix("°"))
        let degrees = Double(result.label.dropLast().replacingOccurrences(of: ",", with: "."))
        XCTAssertEqual(degrees ?? -1, 90, accuracy: 2)
        let savedValue = result.label
        app.buttons["Messoptionen"].tap()
        app.buttons["Messbericht speichern"].tap()
        XCTAssertTrue(app.staticTexts["Messbericht gespeichert."].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        let actions = app.buttons["Weitere Aktionen"]
        XCTAssertTrue(actions.waitForExistence(timeout: 15))
        actions.tap()
        app.buttons["Messberichte"].tap()
        let row = element(app, "measurementReportRow")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let saved = element(app, "savedMeasurement.1")
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        XCTAssertEqual(saved.value as? String, savedValue)
        XCTAssertTrue(app.buttons["Bericht als Text teilen"].exists)
        let csv = app.buttons["shareMeasurementCSV"]
        XCTAssertTrue(csv.waitForExistence(timeout: 5))
        csv.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5))
    }

    func testViewerMeasuresTwoSurfacePointsAndClearsResult() throws {
        let app = try launchWithImportedTower()
        let measurement = app.buttons["toggleViewerMeasurement"]
        XCTAssertTrue(measurement.waitForExistence(timeout: 5))
        measurement.tap()
        XCTAssertTrue(app.staticTexts["Tippe auf den ersten Punkt am Modell."].waitForExistence(timeout: 5))

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.47)).tap()
        XCTAssertTrue(app.staticTexts["Tippe auf den zweiten Punkt am Modell."].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.53)).tap()

        let result = element(app, "viewerMeasurementResult")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        let value = result.label.replacingOccurrences(of: " mm", with: "")
        XCTAssertGreaterThan(Double(value.replacingOccurrences(of: ",", with: ".")) ?? 0, 0)

        let firstValue = result.label
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.48)).tap()
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.51)).tap()
        let first = app.buttons["viewerMeasurement.1"]
        let second = app.buttons["viewerMeasurement.2"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        let secondValue = result.label
        XCTAssertNotEqual(firstValue, secondValue)
        first.tap()
        XCTAssertEqual(result.label, firstValue)

        app.buttons["clearViewerMeasurement"].tap()
        XCTAssertEqual(result.label, secondValue)
        app.buttons["Messoptionen"].tap()
        app.buttons["Messwerte kopieren"].tap()
        XCTAssertTrue(app.staticTexts["Messwerte kopiert."].waitForExistence(timeout: 5))

        app.buttons["clearViewerMeasurement"].tap()
        XCTAssertFalse(result.exists)
        measurement.tap()
        XCTAssertTrue(app.buttons["Infos"].isEnabled)
    }

    func testExportTemplateSurvivesRelaunch() throws {
        let app = try launchWithImportedTower()
        let name = "Halbmaß " + UUID().uuidString.prefix(6)
        func openExport() {
            app.buttons["Weitere Aktionen"].tap()
            app.buttons["Für 3D-Druck exportieren …"].tap()
            XCTAssertTrue(element(app, "openExportTemplates").waitForExistence(timeout: 10))
        }

        openExport()
        app.buttons["50 %"].tap()
        element(app, "openExportTemplates").tap()
        let save = app.buttons["saveExportTemplate"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let alert = app.alerts["Exportvorlage sichern"]
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(name)
        alert.buttons["Sichern"].tap()
        let template = app.buttons["applyExportTemplate." + name]
        XCTAssertTrue(template.waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["Infos"].waitForExistence(timeout: 15))
        openExport()
        XCTAssertTrue(element(app, "exportResultSize").label.contains("40 mm"))
        element(app, "openExportTemplates").tap()
        XCTAssertTrue(template.waitForExistence(timeout: 5))
        template.tap()
        XCTAssertTrue(element(app, "exportResultSize").label.contains("20 mm"))
    }

    func testExportPreviewUpdatesOrientationInExportForm() throws {
        let app = try launchWithImportedTower()
        app.buttons["Weitere Aktionen"].tap()
        app.buttons["Für 3D-Druck exportieren …"].tap()

        let openPreview = element(app, "openExportPreview")
        XCTAssertTrue(openPreview.waitForExistence(timeout: 10))
        openPreview.tap()

        let previewBar = app.navigationBars["3D-Exportvorschau"]
        XCTAssertTrue(previewBar.waitForExistence(timeout: 5))
        let topView = app.buttons["Von oben"]
        XCTAssertTrue(topView.waitForExistence(timeout: 10))
        topView.tap()
        XCTAssertTrue(app.buttons["Perspektive"].waitForExistence(timeout: 5))

        element(app, "previewOrientation").tap()
        app.buttons["Breite nach oben"].tap()
        element(app, "previewPlacement").tap()
        app.buttons["Bei (0, 0, 0) beginnen"].tap()
        XCTAssertTrue(app.staticTexts["Markierung: Ursprung der Exportdatei"].waitForExistence(timeout: 5))
        let close = app.buttons["closeExportPreview"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "3D-Exportvorschau"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        close.tap()

        let size = element(app, "exportResultSize")
        XCTAssertTrue(size.waitForExistence(timeout: 5))
        XCTAssertEqual(size.label, "40 mm × 10 mm × 10 mm")
        XCTAssertTrue(app.staticTexts["Die kleinsten Koordinaten liegen auf allen drei Achsen bei 0."].exists)
        let confirm = app.buttons["exportConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5))
    }

    func testExportRotatesToFitWithoutScaling() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-printerBuildVolume", "1|220|220|20"]
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL().path
        app.launch()

        let info = app.buttons["Infos"]
        XCTAssertTrue(info.waitForExistence(timeout: 15))
        info.tap()
        let prepare = app.buttons["Druckexport vorbereiten"]
        XCTAssertTrue(prepare.waitForExistence(timeout: 5))
        prepare.tap()

        let rotate = app.buttons["exportRotateToFit"]
        XCTAssertTrue(rotate.waitForExistence(timeout: 10))
        rotate.tap()
        XCTAssertTrue(element(app, "exportPrintVolumeStatus").label.contains("Passt in den Druckraum"))
        XCTAssertEqual(element(app, "exportResultSize").label, "40 mm × 10 mm × 10 mm")
        XCTAssertFalse(rotate.exists)

        let confirm = app.buttons["exportConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5))
    }

    func testExportFitsConfiguredPrintVolume() throws {
        let app = XCUIApplication()
        app.launchArguments += ["-printerBuildVolume", "1|220|220|20"]
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL().path
        app.launch()

        XCTAssertTrue(app.buttons["Weitere Aktionen"].waitForExistence(timeout: 15))
        app.buttons["Weitere Aktionen"].tap()
        app.buttons["Für 3D-Druck exportieren …"].tap()

        let fit = app.buttons["exportFitPrintVolume"]
        XCTAssertTrue(fit.waitForExistence(timeout: 10))
        fit.tap()

        let status = element(app, "exportPrintVolumeStatus")
        XCTAssertTrue(status.label.contains("Passt in den Druckraum"))
        XCTAssertTrue(element(app, "exportResultSize").label.contains("20 mm"))
        XCTAssertFalse(fit.exists)
    }

    /// The export sheet previews the scaled size before anything is written.
    func testExportSheetShowsScaledSize() throws {
        let app = try launchWithImportedTower()
        app.buttons["Weitere Aktionen"].tap()
        let export = app.buttons["Für 3D-Druck exportieren …"]
        XCTAssertTrue(export.waitForExistence(timeout: 5))
        export.tap()

        let result = element(app, "exportResultSize")
        XCTAssertTrue(result.waitForExistence(timeout: 10))
        XCTAssertTrue(result.label.contains("40 mm"), "100 % keeps the 40 mm height, got '\(result.label)'")
        app.buttons["50 %"].tap()
        let halved = NSPredicate(format: "label CONTAINS '20 mm'")
        expectation(for: halved, evaluatedWith: result)
        waitForExpectations(timeout: 5)

        app.buttons["Zielmaß"].tap()
        let target = app.textFields["exportTargetSize"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        target.typeText("30")
        let targetPreview = NSPredicate(format: "label CONTAINS '30 mm'")
        expectation(for: targetPreview, evaluatedWith: result)
        waitForExpectations(timeout: 5)
        app.buttons["exportKeyboardDone"].tap()

        let confirm = app.buttons["exportConfirm"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        // The share sheet follows once the export sheet is gone.
        XCTAssertTrue(app.otherElements["ActivityListView"].waitForExistence(timeout: 15)
                      || app.navigationBars["UIActivityContentView"].waitForExistence(timeout: 5),
                      "Exported file should be offered in the share sheet")
    }

    /// Selecting models, putting them in a new collection and filtering by it.
    func testSelectionAddsModelsToNewCollection() throws {
        let app = launchApp()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let name = "CollectionTest\(Int.random(in: 1000...9999))"
        let card = createSimpleModel(app, name: name)

        XCTAssertTrue(card.exists)
        element(app, "libraryViewMenu").tap()
        let select = element(app, "startSelection")
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        XCTAssertTrue(element(app, "endSelection").waitForExistence(timeout: 5))
        let selectableCard = app.staticTexts[name].firstMatch
        XCTAssertTrue(selectableCard.waitForExistence(timeout: 5))
        selectableCard.tap()
        let collectionMenu = element(app, "selectionCollectionMenu")
        XCTAssertTrue(collectionMenu.waitForExistence(timeout: 5))
        XCTAssertTrue(collectionMenu.isEnabled)
        collectionMenu.tap()
        let newCollection = app.buttons["Neue Sammlung …"]
        XCTAssertTrue(newCollection.waitForExistence(timeout: 5))
        newCollection.tap()

        let field = element(app, "textPromptField")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let collectionName = "Halter \(Int.random(in: 100...999))"
        field.typeText(collectionName)
        element(app, "textPromptSubmit").tap()

        let chip = app.buttons[collectionName]
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "New collection should appear as a filter chip")
        chip.tap()
        XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 5), "The model should be in its collection")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "library-collection-filter"
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testSettingsOpenWithPrintEstimate() throws {
        let app = launchApp()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryViewMenu").tap()
        let settings = element(app, "openSettings")
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(app.staticTexts["Druckabschätzung"].waitForExistence(timeout: 5) || app.staticTexts["DRUCKABSCHÄTZUNG"].exists)
        XCTAssertTrue(app.staticTexts["Füllgrad (Infill)"].exists)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "settings"
        shot.lifetime = .keepAlways
        add(shot)
    }

    // MARK: CAD workspace

    private func openNewEditor(_ app: XCUIApplication) {
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        element(app, "libraryAddMenu").tap()
        let create = element(app, "menuCreateModel")
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        XCTAssertTrue(element(app, "cadSceneView").waitForExistence(timeout: 10))
    }

    /// A model saved from the editor reopens as its editable shapes, not as a frozen mesh.
    func testSavedDesignReopensEditable() throws {
        let app = launchApp()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let name = "Design\(Int.random(in: 1000...9999))"
        createSimpleModel(app, name: name).tap()

        let edit = app.buttons["Bearbeiten"]
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        edit.tap()
        XCTAssertTrue(element(app, "cadSceneView").waitForExistence(timeout: 10))
        element(app, "outlinerButton").tap()
        XCTAssertTrue(element(app, "outlinerRow.Quader").waitForExistence(timeout: 5),
                      "The original box should come back as an editable shape")
        XCTAssertFalse(element(app, "outlinerRow.Basis-Modell").exists, "It must not be imported as a fixed mesh")
    }

    /// Pattern creates copies as one timeline step, and the timeline can jump back to the start.
    func testPatternAndHistoryTimeline() throws {
        let app = launchApp()
        openNewEditor(app)
        element(app, "shapeButton.box").tap()
        XCTAssertTrue(labeled(app, "Quader").waitForExistence(timeout: 5))

        app.buttons["Form"].tap()
        let pattern = element(app, "patternButton")
        XCTAssertTrue(pattern.waitForExistence(timeout: 5))
        pattern.tap()
        let create = element(app, "patternCreate")
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        XCTAssertTrue(app.staticTexts["4 Formen"].waitForExistence(timeout: 5), "A 4× pattern selects all four shapes")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "cad-pattern"
        shot.lifetime = .keepAlways
        add(shot)

        element(app, "historyButton").tap()
        XCTAssertTrue(app.staticTexts["Muster: 4× linear"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Quader hinzugefügt"].exists)
        element(app, "historyStep.0").tap()
        app.navigationBars["Verlauf"].buttons["Fertig"].tap()
        let back = XCTAttachment(screenshot: app.screenshot())
        back.name = "cad-history-start"
        back.lifetime = .keepAlways
        add(back)
        XCTAssertTrue(element(app, "shapeButton.box").waitForExistence(timeout: 5), "Back at the start nothing is selected, so the shape bar returns")
        XCTAssertFalse(app.staticTexts["4 Formen"].exists, "The pattern copies are gone at the start of the timeline")
    }

    /// Rounded box exposes its corner radius as an editable parameter.
    func testRoundedBoxHasCornerRadius() throws {
        let app = launchApp()
        openNewEditor(app)
        element(app, "shapeButton.roundedBox").tap()
        XCTAssertTrue(labeled(app, "Abgerundet").waitForExistence(timeout: 5))
        app.buttons["Form"].tap()
        let stepper = element(app, "cornerRadiusStepper")
        XCTAssertTrue(stepper.waitForExistence(timeout: 5))
        XCTAssertTrue(stepper.label.contains("3"), "Default radius is 3 mm, got '\(stepper.label)'")
        stepper.buttons.element(boundBy: 1).tap()
        XCTAssertTrue(stepper.label.contains("3,5") || stepper.label.contains("3.5"), "Increment adds 0.5 mm, got '\(stepper.label)'")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "cad-inspector-rounded"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Cancelling with unsaved shapes asks before throwing the work away.
    func testCancelWithChangesAsksToDiscard() throws {
        let app = launchApp()
        openNewEditor(app)

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "cad-empty-workspace"
        shot.lifetime = .keepAlways
        add(shot)

        element(app, "shapeButton.cylinder").tap()
        app.buttons["Abbrechen"].firstMatch.tap()
        let discard = app.buttons["Verwerfen"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5), "Unsaved work should trigger a discard confirmation")
        discard.tap()
        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 5))
    }

    // MARK: Redesign

    /// Dragging the model in the very moment it appears used to crash SceneKit.
    func testDraggingWhileViewerOpensDoesNotCrash() throws {
        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = try makeTowerSTL().path
        for _ in 0..<6 {
            app.launch()
            let scene = element(app, "interactiveModelScene")
            XCTAssertTrue(scene.waitForExistence(timeout: 15))
            for offset in [0.65, 0.35, 0.6] {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                    .press(forDuration: 0, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: offset)))
            }
            XCTAssertEqual(app.state, .runningForeground)
            XCTAssertTrue(app.buttons["Infos"].exists)
        }
    }

    /// Notes, favorites and print list entries come back with a restored model.
    func testUndoDeleteKeepsFavoriteAndPrintList() throws {
        let fixture = try makeTowerSTL()
        let name = "Undo-" + UUID().uuidString.prefix(6)
        let url = fixture.deletingLastPathComponent().appendingPathComponent(name + ".stl")
        try FileManager.default.copyItem(at: fixture, to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let app = XCUIApplication()
        app.launchEnvironment["MV_DEBUG_IMPORT"] = url.path
        app.launch()
        let info = app.buttons["Infos"]
        XCTAssertTrue(info.waitForExistence(timeout: 15))
        app.buttons["Zu Favoriten"].tap()
        info.tap()
        let enqueue = app.buttons["viewerEnqueue"]
        XCTAssertTrue(enqueue.waitForExistence(timeout: 5))
        enqueue.tap()

        app.buttons["Weitere Aktionen"].tap()
        app.buttons["Löschen"].tap()
        element(app, "confirmDelete").tap()
        let undo = app.buttons["bannerUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        undo.tap()

        let card = app.staticTexts[name].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.buttons["Aus Favoriten entfernen"].waitForExistence(timeout: 10), "The favorite must survive delete and undo")
        app.buttons["Zurück"].tap()
        app.buttons["Druckliste"].firstMatch.tap()
        let toggle = app.buttons["togglePrinted." + name]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "The print list entry must survive delete and undo")
        toggle.tap()
        XCTAssertTrue(app.buttons["\(name) wieder einplanen"].waitForExistence(timeout: 5))
    }
}
