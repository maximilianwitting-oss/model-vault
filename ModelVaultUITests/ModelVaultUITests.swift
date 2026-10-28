import XCTest

final class ModelVaultUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    private func element(_ app: XCUIApplication, _ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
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
        XCTAssertTrue(app.staticTexts["Quader"].waitForExistence(timeout: 5), "Inspector should show the newly added box")

        let cylinderButton = element(app, "shapeButton.cylinder")
        XCTAssertTrue(cylinderButton.waitForExistence(timeout: 5))
        cylinderButton.tap()
        XCTAssertTrue(app.staticTexts["Zylinder"].waitForExistence(timeout: 5), "Inspector should show the newly added cylinder")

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
        XCTAssertTrue(app.staticTexts["Mein Modell"].waitForExistence(timeout: 15), "Saved CAD model should appear in the library")
    }

    /// Opens an existing model, enters the CAD editor via "Bearbeiten" (which loads the model's
    /// own mesh as a base shape — the code path with the millimeter-scale bug fixed earlier),
    /// and checks it doesn't crash and returns cleanly without saving.
    func testEditExistingModelOpensEditor() throws {
        let app = launchApp()

        XCTAssertTrue(app.navigationBars["ModelVault"].waitForExistence(timeout: 10))
        let card = createSimpleModel(app, name: "EditFlowTestModel")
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
        let card = createSimpleModel(app, name: "DeleteFlowTestModel")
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
        XCTAssertTrue(app.staticTexts["Quader"].waitForExistence(timeout: 5))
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
}
