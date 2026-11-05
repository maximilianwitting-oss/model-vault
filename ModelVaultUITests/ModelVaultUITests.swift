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
        let card = createSimpleModel(app, name: "DeleteFlow\(Int.random(in: 1000...9999))")
        card.press(forDuration: 1.0)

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
    private func makeTowerSTL() throws -> URL {
        let (w, d, h): (Float, Float, Float) = (10, 10, 40)
        var v: [SIMD3<Float>] = []
        for x in [0, w] { for y in [0, d] { for z in [0, h] { v.append(SIMD3(x, y, z)) } } }
        let faces = [(0, 1, 3, 2), (4, 6, 7, 5), (0, 4, 5, 1), (2, 3, 7, 6), (0, 2, 6, 4), (1, 5, 7, 3)]
        var data = Data(count: 80)
        var count = UInt32(faces.count * 2)
        data.append(Data(bytes: &count, count: 4))
        for (a, b, c, e) in faces {
            for tri in [(a, b, c), (a, c, e)] {
                var floats: [Float] = [0, 0, 0]
                for i in [tri.0, tri.1, tri.2] { floats += [v[i].x, v[i].y, v[i].z] }
                data.append(floats.withUnsafeBytes { Data($0) })
                data.append(contentsOf: [0, 0])
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UITestTurm.stl")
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
        XCTAssertTrue(app.staticTexts["Geschlossenes Modell – bereit für den Slicer"].exists, "The tower STL is watertight")
        let volume = app.staticTexts.containing(NSPredicate(format: "label CONTAINS 'cm³'")).firstMatch
        XCTAssertTrue(volume.exists, "Volume should be shown")

        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "viewer-info-panel"
        shot.lifetime = .keepAlways
        add(shot)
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

        element(app, "exportConfirm").tap()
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

        card.press(forDuration: 1.0)
        let select = app.buttons["Auswählen"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        XCTAssertTrue(app.staticTexts["1 ausgewählt"].waitForExistence(timeout: 5))

        element(app, "selectionCollectionMenu").tap()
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
}
