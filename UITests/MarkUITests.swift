import XCTest

final class MarkUITests: XCTestCase {
  private var microphoneAlert: XCUIElement {
    XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.containing(
      NSPredicate(format: "label CONTAINS[c] %@", "microphone")
    ).firstMatch
  }

  private func launch(_ app: XCUIApplication) {
    app.launch()
    #if DEBUG
    if microphoneAlert.waitForExistence(timeout: 2) { microphoneAlert.buttons["Allow"].firstMatch.tap() }
    #endif
  }

  func testPermissionTimingAndTitleShortcutByBuild() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.resetAuthorizationStatus(for: .microphone)
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    #if !DEBUG
    app.launchEnvironment["MARK_UI_DEBUG"] = "1"
    #endif
    app.launch()
    let title = app.descendants(matching: .any)["chat-title"].firstMatch
    #if DEBUG
    XCTAssertTrue(microphoneAlert.waitForExistence(timeout: 10))
    microphoneAlert.buttons["Don’t Allow"].firstMatch.tap()
    #endif
    XCTAssertTrue(title.waitForExistence(timeout: 90))
    XCTAssertFalse(microphoneAlert.exists)
    title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    #if DEBUG
    let report = app.alerts["Bug report"]
    XCTAssertTrue(report.waitForExistence(timeout: 4))
    report.buttons["Cancel"].tap()
    #else
    XCTAssertFalse(app.alerts["Bug report"].exists)
    app.buttons["Settings"].tap()
    XCTAssertFalse(app.staticTexts["debug-Previous turns"].exists)
    app.buttons["Done"].tap()
    #endif
    app.buttons["Talk"].tap()
    #if !DEBUG
    XCTAssertTrue(microphoneAlert.waitForExistence(timeout: 10))
    microphoneAlert.buttons["Don’t Allow"].firstMatch.tap()
    #endif
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 5))
    app.terminate()
    app.launch()
    XCTAssertTrue(title.waitForExistence(timeout: 90))
    XCTAssertFalse(microphoneAlert.exists)
    app.buttons["Talk"].tap()
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 5))
  }

  func testDoubleTapEditsOnlyInDebugModeButLongPressAlwaysCopies() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"ideas.md":"An idea"}"#
    launch(app)
    let box = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(box.waitForExistence(timeout: 120))
    box.tap()
    box.typeText("plain words")
    app.buttons["send-message"].tap()
    let stop = app.buttons["stop"]
    _ = stop.waitForExistence(timeout: 3)
    XCTAssertTrue(stop.waitForNonExistence(timeout: 180))
    let mine = app.staticTexts["plain words"]
    XCTAssertTrue(mine.exists)
    mine.tap(withNumberOfTaps: 2, numberOfTouches: 1)
    XCTAssertFalse(app.buttons["cancel-edit"].waitForExistence(timeout: 2), "double-tap edited outside debug mode")
    mine.press(forDuration: 0.8)
    XCTAssertTrue(app.staticTexts["COPIED TO CLIPBOARD"].waitForExistence(timeout: 2))
  }

  func testDoubleTapEditsAMessageAndLongPressCopiesIt() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"ideas.md":"An idea"}"#
    app.launchEnvironment["MARK_UI_DEBUG"] = "1"
    launch(app)
    let box = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(box.waitForExistence(timeout: 120))
    func say(_ text: String) {
      box.tap()
      box.typeText(text)
      app.buttons["send-message"].tap()
    }
    func settle() {
      let stop = app.buttons["stop"]
      if stop.waitForExistence(timeout: 3) { stop.tap() }
      XCTAssertTrue(stop.waitForNonExistence(timeout: 60))
    }
    func picture(_ name: String) {
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = name
      shot.lifetime = .keepAlways
      add(shot)
    }
    say("first words")
    settle()
    say("second words")
    settle()
    // The message bubble comes first; a search card may repeat the words below it.
    let first = app.staticTexts["first words"].firstMatch, second = app.staticTexts["second words"].firstMatch
    XCTAssertTrue(first.exists && second.exists)

    second.press(forDuration: 0.8)
    XCTAssertTrue(app.staticTexts["COPIED TO CLIPBOARD"].waitForExistence(timeout: 2))
    picture("copied")
    XCTAssertFalse(app.buttons["cancel-edit"].exists)

    // Cancel leaves the chat alone and gives back what was in the box.
    box.tap()
    box.typeText("half a thought")
    first.tap(withNumberOfTaps: 2, numberOfTouches: 1)
    XCTAssertTrue(app.buttons["cancel-edit"].waitForExistence(timeout: 3))
    XCTAssertEqual(box.value as? String, "first words")
    picture("editing")
    app.buttons["cancel-edit"].tap()
    XCTAssertEqual(box.value as? String, "half a thought")
    XCTAssertTrue(second.exists)

    // Sending goes back to the first message and drops everything after it.
    first.tap(withNumberOfTaps: 2, numberOfTouches: 1)
    XCTAssertTrue(app.buttons["cancel-edit"].waitForExistence(timeout: 3))
    box.typeText(" changed")
    app.buttons["send-message"].tap()
    XCTAssertTrue(app.staticTexts["first words changed"].waitForExistence(timeout: 5))
    XCTAssertFalse(first.exists || second.exists)
    settle()
    XCTAssertEqual(box.value as? String, "half a thought")
    box.tap()
    box.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 14))

    // A drag that starts on a bubble still scrolls the chat.
    let long = Array(repeating: "a long message that fills the screen", count: 24).joined(separator: ", ")
    say(long)
    settle()
    let bubble = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "a long message that")).firstMatch
    XCTAssertTrue(bubble.waitForExistence(timeout: 5))
    let before = bubble.frame.minY
    bubble.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
      .press(forDuration: 0.05, thenDragTo: bubble.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
    XCTAssertGreaterThan(bubble.frame.minY, before + 60)
    XCTAssertFalse(app.staticTexts["COPIED TO CLIPBOARD"].exists)
  }

  func testTalkToMarkOpensTalkAlreadyListening() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_QUICK_TALK"] = "1"
    launch(app)
    let status = app.staticTexts["voice-status"]
    XCTAssertTrue(status.waitForExistence(timeout: 120), "Talk did not open")
    let timer = app.descendants(matching: .any)["talk-timer"].firstMatch
    XCTAssertTrue(timer.exists)
    let settings = app.buttons["Settings"]
    XCTAssertTrue(settings.exists)
    let side = settings.frame.minY > timer.frame.maxY
    XCTAssertEqual(app.buttons["Close Talk"].exists, !side)
    let listening = NSPredicate(format: "label BEGINSWITH %@", "Listening")
    expectation(for: listening, evaluatedWith: status)
    waitForExpectations(timeout: 20)
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = "opened by Talk to Mark"
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testSendingFromALongChatShowsTheNewMessage() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"ideas.md":"An idea"}"#
    launch(app)
    let box = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(box.waitForExistence(timeout: 120))
    func send(_ text: String) {
      box.tap()
      box.typeText(text)
      app.buttons["send-message"].tap()
    }
    func settle() {
      // Wait for the reply instead of tapping Stop: a late tap lands on the microphone and opens Talk.
      let stop = app.buttons["stop"]
      _ = stop.waitForExistence(timeout: 3)
      XCTAssertTrue(stop.waitForNonExistence(timeout: 180))
    }
    let screen = app.windows.firstMatch.frame
    func onScreen(_ element: XCUIElement) -> Bool {
      element.exists && element.frame.intersects(screen) && element.frame.maxY > screen.minY + 80
    }
    for n in 1...9 {
      let words = Array(repeating: "line \(n) of a message that takes up room", count: n % 3 == 0 ? 14 : 2)
      send(words.joined(separator: ", "))
      settle()
    }
    for _ in 0..<6 { app.swipeDown(velocity: .fast) }
    send("the newest words")
    let newest = app.staticTexts["the newest words"]
    XCTAssertTrue(newest.waitForExistence(timeout: 5))
    for wait in [0.3, 1.0, 2.0] {
      Thread.sleep(forTimeInterval: wait)
      let shot = XCTAttachment(screenshot: app.screenshot())
      shot.name = "after sending, \(wait) s"
      shot.lifetime = .keepAlways
      add(shot)
      XCTAssertTrue(onScreen(newest), "the message just sent is not on screen \(wait) s after sending")
    }
    settle()
    XCTAssertTrue(onScreen(newest), "the message just sent is not on screen once the reply is done")
  }

  func testSendWhenIStopTalkingDefaultsOffAndRemembersOptIn() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    let settings = app.buttons["Settings"]
    let autoSend = app.switches["Send when I stop talking"]
    launch(app)
    XCTAssertTrue(settings.waitForExistence(timeout: 90))
    settings.tap()
    XCTAssertEqual(autoSend.value as? String, "0")
    autoSend.tap()
    XCTAssertEqual(autoSend.value as? String, "1")
    app.terminate()
    launch(app)
    XCTAssertTrue(settings.waitForExistence(timeout: 90))
    settings.tap()
    XCTAssertEqual(autoSend.value as? String, "1")
  }

  func testHiddenThinkingShowsTimedSummariesAfterRelaunch() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    launch(app)
    let settings = app.buttons["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 90))
    settings.tap()
    app.switches["Show thinking"].tap()
    app.switches["Show tool calls"].tap()
    app.buttons["Done"].tap()
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    composer.tap()
    composer.typeText("Start a grocery list with apples and milk.")
    app.buttons["send-message"].tap()
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 90))
    let summaries = app.staticTexts.matching(identifier: "thinking-summary")
    let labels = summaries.allElementsBoundByIndex.map(\.label)
    XCTAssertGreaterThanOrEqual(labels.count, 2)
    XCTAssertTrue(labels.allSatisfy { $0.hasPrefix("Thought for ") })
    let thoughts = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Mark’s thought."))
    XCTAssertFalse(thoughts.firstMatch.exists)
    XCTAssertFalse(app.descendants(matching: .any)["thinking-in-progress"].firstMatch.exists)
    app.terminate()
    launch(app)
    XCTAssertTrue(summaries.firstMatch.waitForExistence(timeout: 90))
    XCTAssertEqual(summaries.allElementsBoundByIndex.map(\.label), labels)
    settings.tap()
    app.switches["Show thinking"].tap()
    app.buttons["Done"].tap()
    XCTAssertTrue(thoughts.firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(summaries.firstMatch.exists)
  }

  func testTitleDebugControlsPersistAndKeepReportAndRenameActions() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"ideas.md":"An idea"}"#
    app.launchEnvironment["MARK_UI_FIXTURE_DATE"] = "2026-12-30 23:30"
    launch(app)
    let settings = app.buttons["Settings"]
    XCTAssertTrue(settings.waitForExistence(timeout: 90))
    let turns = app.staticTexts["debug-Previous turns"]
    let temperature = app.staticTexts["debug-Temperature"]
    let limit = app.staticTexts["debug-Tool call limit"]
    settings.tap()
    XCTAssertFalse(turns.exists)
    app.buttons["Done"].tap()
    app.descendants(matching: .any)["chat-title"].firstMatch.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    let report = app.alerts["Bug report"]
    XCTAssertTrue(report.buttons["Send"].exists)
    report.buttons["Show debug controls"].tap()
    XCTAssertTrue(turns.waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Exit debug mode"].exists)
    let time = app.staticTexts["debug-app-time"]
    XCTAssertEqual(time.label, "Wed 2026-12-30 11:30 PM")
    app.buttons["Week"].tap()
    app.buttons["Day"].tap()
    app.buttons["Hour"].tap()
    XCTAssertEqual(time.label, "Fri 2027-01-08 12:30 AM")
    app.buttons["Hour"].tap()
    XCTAssertEqual(time.label, "Fri 2027-01-08 1:30 AM")
    XCTAssertEqual(turns.label, "10")
    XCTAssertEqual(limit.label, "20")
    app.buttons["Decrease previous turns"].tap()
    app.buttons["Increase tool call limit"].tap()
    app.buttons["Increase temperature"].tap()
    XCTAssertEqual(turns.label, "9")
    XCTAssertEqual(temperature.label, "0.1")
    XCTAssertEqual(limit.label, "21")
    app.buttons["Done"].tap()
    app.terminate()
    launch(app)
    XCTAssertTrue(settings.waitForExistence(timeout: 90))
    settings.tap()
    XCTAssertFalse(turns.exists)
    XCTAssertFalse(temperature.exists)
    XCTAssertFalse(limit.exists)
    app.buttons["Done"].tap()
    app.buttons["Notes"].tap()
    app.descendants(matching: .any)["notes-title"].firstMatch.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    app.alerts["Saved bug reports"].buttons["Show debug controls"].tap()
    XCTAssertEqual(turns.label, "9")
    XCTAssertEqual(temperature.label, "0.1")
    XCTAssertEqual(limit.label, "21")
    app.buttons["Decrease tool call limit"].tap()
    XCTAssertEqual(limit.label, "20")
    XCTAssertEqual(time.label, "Fri 2027-01-08 1:30 AM")
    app.buttons["Done"].tap()
    app.buttons.containing(.staticText, identifier: "ideas.md").firstMatch.tap()
    let title = app.buttons["Rename ideas.md"]
    title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    XCTAssertTrue(turns.waitForExistence(timeout: 4))
    XCTAssertFalse(app.textFields["Filename"].exists)
    XCTAssertEqual(turns.label, "9")
    app.buttons["Done"].tap()
    title.tap()
    XCTAssertTrue(app.textFields["Filename"].waitForExistence(timeout: 4))
  }

  func testTablePreviewScrollsAndPreservesMarkdown() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let source = """
    # Recording log
    ## Sessions
    | Date | Takes |
    | :--- | ---: |
    | Nov 23 | **12** |
    | Nov 24 | 3 |

    ## Field recordings
    | Location | Recorder | Microphone | Weather | Take |
    | :--- | :--- | :--- | :--- | ---: |
    | Riverside | Zoom H4n | Stereo pair | Light drizzle | 7 |
    | Garden | Pocket recorder | Built-in mic | Clear | 2 |

    - [ ] Pack the cable
    """
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    let data = try JSONEncoder().encode(["recording-log.md": source])
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = String(decoding: data, as: UTF8.self)
    launch(app)
    XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 90))
    app.buttons["Notes"].tap()
    app.buttons.containing(.staticText, identifier: "recording-log.md").firstMatch.tap()
    let small = app.scrollViews["markdown-table-2"]
    let wide = app.scrollViews["markdown-table-8"]
    let total = small.staticTexts.matching(NSPredicate(format: "label == %@ AND value == %@", "Takes", "12")).firstMatch
    XCTAssertTrue(total.isHittable)
    let last = wide.staticTexts.matching(NSPredicate(format: "label == %@ AND value == %@", "Take", "7")).firstMatch
    let viewport = wide.frame
    XCTAssertFalse(last.exists && viewport.contains(CGPoint(x: last.frame.midX, y: last.frame.midY)))
    attach(app, "Markdown table preview")
    wide.swipeLeft()
    XCTAssertTrue(last.isHittable)
    XCTAssertTrue(viewport.contains(CGPoint(x: last.frame.midX, y: last.frame.midY)))
    XCTAssertTrue(total.isHittable)
    app.buttons["Edit note"].tap()
    XCTAssertEqual(app.textViews["Markdown"].value as? String, source)
  }

  func testStickerGalleryPreviewsAllStickersWithoutChangingTheNoteCover() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"ideas.md":"An idea"}"#
    launch(app)
    let notes = app.buttons["Notes"]
    XCTAssertTrue(notes.waitForExistence(timeout: 90))
    notes.tap()
    let cover = app.buttons["Sticker notes"]
    cover.doubleTap()
    let preview = app.staticTexts["sticker-preview-name"]
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    XCTAssertEqual(preview.label, "Notes")
    app.buttons["cooking"].tap()
    XCTAssertEqual(preview.label, "Cooking")
    let grid = app.scrollViews.containing(.button, identifier: "cooking").firstMatch
    grid.swipeUp()
    let rewind = app.buttons["rewind"]
    if !rewind.isHittable { app.scrollViews.firstMatch.swipeUp() }
    rewind.tap()
    XCTAssertEqual(preview.label, "Rewind")
    XCTAssertTrue(rewind.isSelected)
    app.buttons["Done"].tap()
    XCTAssertTrue(cover.isHittable)
    cover.tap()
    XCTAssertTrue(app.buttons["Back to Notes"].waitForExistence(timeout: 5))
    app.buttons["Note options"].tap()
    app.buttons["Customize"].tap()
    app.buttons["cooking"].doubleTap()
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    XCTAssertEqual(preview.label, "Cooking")
    app.buttons["Done"].tap()
    XCTAssertTrue(app.buttons["notes"].isSelected)
  }

  func testPaperNoteMatchesMarkdownAndPersistsTaskEdits() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    let sample = """
    # Field notes
    Pack the **recorder** and a *spare* cable.

    ## This week
    - [ ] Label the case
    - [x] Charge the batteries

    ### In the notebook
    > Keep the cable in the lid.

    ---

    Use `quiet` mode outdoors.

    1. Pick a spot
    2. Make a recording

    ```swift
    let take = "one"
      // keep indentation
    ```
    """
    let data = try JSONEncoder().encode(["field-notes.md": sample])
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = String(decoding: data, as: UTF8.self)
    launch(app)
    XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 100))
    let side = app.buttons["Search Chat"].frame.minY > app.buttons["Settings"].frame.maxY
    app.buttons["Notes"].tap()
    attach(app, "Field notes list")
    let search = app.buttons["Search Notes"]
    let add = app.buttons["New note"]
    XCTAssertTrue(add.waitForExistence(timeout: 5))
    let settings = app.buttons["Settings"]
    if side {
      XCTAssertTrue(settings.exists)
      XCTAssertLessThan(settings.frame.maxY, search.frame.minY)
      XCTAssertLessThan(search.frame.maxY, add.frame.minY)
      XCTAssertEqual(add.frame.midX, search.frame.midX, accuracy: 1)
    } else {
      XCTAssertFalse(settings.exists)
      XCTAssertLessThan(add.frame.maxX, search.frame.minX)
    }
    search.tap()
    XCTAssertTrue(search.isSelected)
    let field = app.textFields["Search Notes"]
    field.tap()
    field.typeText("recorder")
    XCTAssertTrue(app.buttons["More options for field-notes.md"].exists)
    attach(app, "Active note search")
    search.tap()
    XCTAssertFalse(search.isSelected)
    app.buttons.containing(.staticText, identifier: "field-notes.md").firstMatch.tap()
    let editor = app.textViews["Markdown"]
    let task = app.buttons["Label the case"]
    XCTAssertEqual(task.value as? String, "Unchecked")
    XCTAssertEqual(app.buttons["Charge the batteries"].value as? String, "Checked")
    XCTAssertTrue(app.staticTexts["Keep the cable in the lid."].exists)
    XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "// keep indentation")).firstMatch.exists)
    attach(app, "Paper preview")
    task.tap()
    XCTAssertEqual(task.value as? String, "Checked")
    app.buttons["Back to Notes"].tap()
    app.buttons.containing(.staticText, identifier: "field-notes.md").firstMatch.tap()
    XCTAssertEqual(task.value as? String, "Checked")
    task.tap()
    app.buttons["Edit note"].tap()
    XCTAssertTrue(editor.waitForExistence(timeout: 5))
    XCTAssertEqual(editor.value as? String, sample)
    attach(app, "Paper edit")
    app.buttons["Save note"].tap()
    app.buttons["Rename field-notes.md"].tap()
    XCTAssertTrue(app.textFields["Filename"].waitForExistence(timeout: 3))
    app.buttons["Done"].tap()
    app.buttons["Note options"].tap()
    app.buttons["Customize"].tap()
    app.buttons["Orange"].tap()
    XCTAssertTrue(app.buttons["Orange"].isSelected)
    attach(app, "Note cover choices")
    app.buttons["Back to file options"].tap()
    app.buttons["Done"].tap()
    app.buttons["Back to Notes"].tap()
    app.buttons["Chat"].tap()
    app.buttons["Settings"].tap()
    app.buttons["Love"].tap()
    app.buttons["Scanlines"].tap()
    app.buttons["Done"].tap()
    app.buttons["Notes"].tap()
    app.buttons.containing(.staticText, identifier: "field-notes.md").firstMatch.tap()
    XCTAssertEqual(task.value as? String, "Unchecked")
    attach(app, "Paper in Love")
  }

  func testConfirmedResetClosesSettingsAndEmptiesChat() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    launch(app)
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 90))
    composer.tap()
    composer.typeText("Hello Mark")
    app.buttons["send-message"].tap()
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 90))
    app.buttons["Search Chat"].tap()
    composer.tap()
    composer.typeText("Unsent draft")
    let reset = app.buttons["Reset data"]
    app.buttons["Settings"].tap()
    reset.tap()
    app.buttons["Cancel"].tap()
    app.buttons["Done"].tap()
    XCTAssertTrue(app.staticTexts["Hello Mark"].exists)
    XCTAssertTrue(app.buttons["send-message"].exists)
    app.buttons["Settings"].tap()
    reset.tap()
    reset.tap()
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 5))
    XCTAssertTrue(composer.isHittable)
    XCTAssertFalse(app.buttons["Done"].exists)
    XCTAssertFalse(app.textFields["Search Chat"].exists)
    XCTAssertFalse(app.staticTexts["Hello Mark"].exists)
  }

  func testNotesSendsSavedReportsAfterBothResetsAndRelaunch() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let fixture = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE"] = fixture
    app.launchEnvironment["MARK_FIXTURE_OFFLINE_REPORT"] = "1"
    app.launchEnvironment["MARK_UI_FIXTURE_FILES"] = #"{"example.md":"Before the reset"}"#
    let chat = app.descendants(matching: .any)["chat-title"].firstMatch
    let notes = app.descendants(matching: .any)["notes-title"].firstMatch
    let report = app.alerts["Bug report"]
    let queue = app.alerts["Saved bug reports"]
    launch(app)
    XCTAssertTrue(chat.waitForExistence(timeout: 90))
    for count in 1...2 {
      chat.tap(withNumberOfTaps: 3, numberOfTouches: 1)
      let context = report.textFields.firstMatch
      context.tap()
      context.typeText("Offline \(count) \(fixture)")
      report.buttons["Send"].tap()
      XCTAssertTrue(report.buttons["Retry"].waitForExistence(timeout: 25))
      report.buttons["OK"].tap()
    }
    for action in ["Clear chat", "Reset data"] {
      if action == "Reset data" { app.buttons["Talk"].tap() }
      app.buttons["Settings"].tap()
      app.buttons[action].tap()
      app.buttons[action].tap()
      if action == "Clear chat" { app.buttons["Done"].tap() }
      XCTAssertTrue(chat.isHittable)
      app.buttons["Notes"].tap()
      XCTAssertEqual(app.buttons["More options for example.md"].exists, action == "Clear chat")
      notes.tap(withNumberOfTaps: 3, numberOfTouches: 1)
      XCTAssertTrue(queue.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "2 saved reports")).firstMatch.exists)
      queue.buttons["Cancel"].tap()
      app.buttons["Chat"].tap()
    }
    app.terminate()
    launch(app)
    XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 90))
    app.buttons["Notes"].tap()
    notes.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    XCTAssertTrue(queue.buttons["Send all"].exists)
    guard let address = ProcessInfo.processInfo.environment["MARK_TEST_REPORT_ADDRESS"] else {
      queue.buttons["Cancel"].tap()
      return
    }
    let field = queue.textFields["Address and port"]
    field.tap()
    let previous = try XCTUnwrap(field.value as? String)
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + address)
    XCTAssertEqual(field.value as? String, address)
    queue.buttons["Send all"].tap()
    XCTAssertTrue(report.staticTexts["2 reports saved in BuggedChats on your Mac."].waitForExistence(timeout: 25))
    report.buttons["OK"].tap()
    app.terminate()
    launch(app)
    XCTAssertTrue(app.buttons["Notes"].waitForExistence(timeout: 90))
    app.buttons["Notes"].tap()
    notes.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    XCTAssertTrue(queue.buttons["Save address"].exists)
    XCTAssertEqual(field.value as? String, address)
  }

  func testBugReportCancelSaveAndRetry() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    let fixture = UUID().uuidString
    app.launchEnvironment["MARK_UI_FIXTURE"] = fixture
    app.launchEnvironment["MARK_FIXTURE_OFFLINE_REPORT"] = "1"
    launch(app)
    let title = app.descendants(matching: .any)["chat-title"].firstMatch
    XCTAssertTrue(title.waitForExistence(timeout: 90))
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    composer.tap()
    composer.typeText("Start a grocery list with apples and milk.")
    app.buttons["send-message"].tap()
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 90))
    title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    let form = app.alerts["Bug report"]
    XCTAssertTrue(form.waitForExistence(timeout: 5))
    form.buttons["Cancel"].tap()
    title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    XCTAssertFalse(form.buttons["Retry saved (1)"].exists)
    let field = form.textFields.firstMatch
    field.tap()
    field.typeText("Synthetic UI receiver test " + fixture)
    form.buttons["Send"].tap()
    XCTAssertTrue(form.buttons["Retry"].waitForExistence(timeout: 25))
    form.buttons["OK"].tap()
    app.terminate()
    app.launchEnvironment.removeValue(forKey: "MARK_FIXTURE_OFFLINE_REPORT")
    launch(app)
    XCTAssertTrue(title.waitForExistence(timeout: 90))
    title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
    let retry = form.buttons["Retry saved (1)"]
    XCTAssertTrue(retry.waitForExistence(timeout: 6))
    if ProcessInfo.processInfo.environment["MARK_TEST_LOCAL_RECEIVER"] == "1" {
      retry.tap()
      let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
      let allow = system.alerts.buttons["Allow"]
      if allow.waitForExistence(timeout: 3) { allow.tap() }
      XCTAssertTrue(form.staticTexts["Report saved in BuggedChats on your Mac."].waitForExistence(timeout: 25))
      form.buttons["OK"].tap()
      title.tap(withNumberOfTaps: 3, numberOfTouches: 1)
      XCTAssertFalse(retry.exists)
    }
    form.buttons["Cancel"].tap()
  }
  func testMultilineToolCallIsVisibleBeforeItFinishes() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    // Replay the real packing-list request that cycled through a group of camping items.
    app.launchEnvironment["MARK_UI_FIXTURE_DATE"] = "2026-12-10 09:43"
    launch(app)
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.waitForExistence(timeout: 100))
    composer.tap()
    composer.typeText("Make a packing.md checklist with 40 different items for a camping trip, one item per line.")
    app.buttons["send-message"].tap()
    let draft = app.staticTexts["live-tool-call"].firstMatch
    let notice = app.descendants(matching: .any)["app-assistant-message"].firstMatch
    // A fast simulator can stop a repeating body between accessibility snapshots.
    let visible = NSPredicate { _, _ in notice.exists || (draft.exists && draft.label.contains("\n")) }
    XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: visible, object: nil)],
                                  timeout: 60), .completed)
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 90))
    XCTAssertFalse(app.descendants(matching: .any)["generation-status"].firstMatch.exists)
    XCTAssertTrue(notice.exists)
    attach(app, "Stopped tool call")
    app.terminate()
    launch(app)
    XCTAssertTrue(notice.waitForExistence(timeout: 100))
  }
  func testDeckEditorTalkAndStickerVisibility() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.resetAuthorizationStatus(for: .microphone)
    app.launchEnvironment["MARK_UI_FIXTURE"] = UUID().uuidString
    app.launch()
    #if DEBUG
    XCTAssertTrue(microphoneAlert.waitForExistence(timeout: 8))
    microphoneAlert.buttons["Don’t Allow"].firstMatch.tap()
    #endif
    XCTAssertTrue(app.buttons["Settings"].waitForExistence(timeout: 100))
    let side = app.buttons["Search Chat"].frame.minY > app.buttons["Settings"].frame.maxY
    XCTAssertFalse(app.buttons["Try Mark"].exists)
    let composer = app.descendants(matching: .any)["composer"].firstMatch
    XCTAssertTrue(composer.exists)
    composer.tap()
    composer.typeText("What is 12 plus 7?")
    app.buttons["send-message"].tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "19")).firstMatch
        .waitForExistence(timeout: 75))
    let sticker = app.descendants(matching: .any).matching(
      NSPredicate(format: "label == %@", "Sticker added up")
    ).firstMatch
    XCTAssertTrue(sticker.waitForExistence(timeout: 10))
    attach(app, "Chat")
    sticker.doubleTap()
    let stickerName = app.staticTexts["sticker-preview-name"]
    XCTAssertTrue(stickerName.waitForExistence(timeout: 5))
    XCTAssertEqual(stickerName.label, "Added Up")
    app.buttons["Done"].tap()
    app.buttons["Settings"].tap()
    let toggle = app.switches["Show stickers"]
    XCTAssertTrue(toggle.waitForExistence(timeout: 4))
    XCTAssertFalse(app.staticTexts["Previous turns"].exists)
    XCTAssertFalse(app.buttons["Fewer previous turns"].exists)
    XCTAssertFalse(app.buttons["More previous turns"].exists)
    attach(app, "Settings")
    toggle.tap()
    app.buttons["Done"].tap()
    XCTAssertFalse(sticker.exists)
    app.buttons["Settings"].tap()
    app.switches["Show stickers"].tap()
    app.buttons["Done"].tap()
    XCTAssertTrue(sticker.waitForExistence(timeout: 4))
    composer.tap()
    composer.typeText("Start a grocery list with apples and milk.")
    app.buttons["send-message"].tap()
    XCTAssertTrue(app.buttons["mic"].waitForExistence(timeout: 90))
    app.buttons["Notes"].tap()
    XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "More options for ")).firstMatch.exists)
    attach(app, "Created note")
    app.buttons["New note"].tap()
    let name = "uitest-" + String(UUID().uuidString.lowercased().prefix(8)) + ".md"
    let field = app.textFields["Filename"]
    field.tap()
    field.press(forDuration: 1.0)
    if app.menuItems["Select All"].exists {
      app.menuItems["Select All"].tap()
    } else {
      field.typeText(
        String(
          repeating: XCUIKeyboardKey.delete.rawValue, count: (field.value as? String)?.count ?? 11))
    }
    field.typeText(name)
    app.buttons["Create note"].tap()
    XCTAssertTrue(app.buttons["Save note"].waitForExistence(timeout: 8))
    let editor = app.textViews["Markdown"]
    editor.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.04)).tap()
    editor.typeText("A device test.")
    app.buttons["Save note"].tap()
    XCTAssertTrue(
      app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "device test")).firstMatch
        .exists)
    attach(app, "Editor")
    app.buttons["Note options"].tap()
    assertFileMenuFits(app)
    app.buttons["Delete"].tap()
    app.buttons["Cancel"].tap()
    app.buttons["Done"].tap()
    app.buttons["Back to Notes"].tap()
    attach(app, "Notes")
    app.buttons["More options for " + name].tap()
    assertFileMenuFits(app)
    attach(app, "File options")
    app.buttons["Delete"].tap()
    app.buttons["Delete note"].tap()
    XCTAssertFalse(app.buttons["More options for " + name].waitForExistence(timeout: 2))
    app.buttons["Talk"].tap()
    #if !DEBUG
    XCTAssertTrue(microphoneAlert.waitForExistence(timeout: 8))
    microphoneAlert.buttons["Don’t Allow"].firstMatch.tap()
    #endif
    XCTAssertTrue(app.buttons["Open Settings"].waitForExistence(timeout: 5))
    let close = app.buttons["Close Talk"]
    let timer = app.descendants(matching: .any)["talk-timer"].firstMatch
    let settings = app.buttons["Settings"]
    XCTAssertTrue(timer.exists)
    XCTAssertTrue(settings.exists)
    if side {
      XCTAssertFalse(close.exists)
      XCTAssertLessThan(timer.frame.maxY, settings.frame.minY)
      let transcript = app.scrollViews["voice-scroll"]
      XCTAssertTrue(transcript.exists)
      let face = app.descendants(matching: .any)["talk-face"].firstMatch
      XCTAssertTrue(face.exists)
      XCTAssertEqual(face.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertLessThan(face.frame.maxX, settings.frame.minX)
      XCTAssertEqual(transcript.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertGreaterThan(transcript.frame.minX, app.frame.minX)
      XCTAssertLessThan(transcript.frame.maxX, app.frame.maxX)
    } else {
      XCTAssertTrue(close.exists)
      XCTAssertEqual(timer.frame.midX, app.frame.midX, accuracy: 1)
      XCTAssertLessThan(timer.frame.maxX, settings.frame.minX)
      XCTAssertLessThan(settings.frame.maxX, close.frame.minX)
    }
    attach(app, "Talk")
    let send = app.buttons["Send"]
    XCTAssertFalse(send.isEnabled)
    app.buttons["Tap to edit"].tap()
    let transcript = "Remember to pack a notebook."
    let speechEditor = app.textViews.firstMatch
    speechEditor.tap()
    speechEditor.typeText(transcript)
    app.buttons["Done"].tap()
    let preview = app.staticTexts["voice-transcript"]
    XCTAssertTrue(preview.waitForExistence(timeout: 5))
    XCTAssertEqual(preview.label, transcript)
    XCTAssertTrue(preview.isHittable)
    XCTAssertTrue(app.frame.contains(preview.frame))
    XCTAssertTrue(send.isEnabled)
    attach(app, "Talk transcript before send")
    settings.tap()
    XCTAssertTrue(app.switches["Send when I stop talking"].waitForExistence(timeout: 4))
    app.buttons["Done"].tap()
    XCTAssertEqual(preview.label, transcript)
    for leave in [app.buttons["Notes"], side ? app.buttons["Chat"] : close] {
      leave.tap()
      app.buttons["Talk"].tap()
      XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 4))
      XCTAssertEqual(preview.label, transcript)
      XCTAssertFalse(app.buttons["Pause"].exists)
    }
    send.tap()
    XCTAssertTrue(app.descendants(matching: .any)["chat-title"].firstMatch.waitForExistence(timeout: 3))
    XCTAssertTrue(app.staticTexts[transcript].waitForExistence(timeout: 5))
  }
  private func assertFileMenuFits(_ app: XCUIApplication) {
    for label in ["Delete", "Done"] {
      let button = app.buttons[label]
      XCTAssertTrue(button.waitForExistence(timeout: 5), label)
      XCTAssertTrue(button.isHittable, label)
      XCTAssertTrue(app.frame.contains(button.frame), label)
    }
  }
  func attach(_ app: XCUIApplication, _ name: String) {
    let attachment = XCTAttachment(screenshot: app.screenshot())
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}
