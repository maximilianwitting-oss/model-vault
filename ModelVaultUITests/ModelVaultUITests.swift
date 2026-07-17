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

}
