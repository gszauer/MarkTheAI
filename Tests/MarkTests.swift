import AVFoundation
import Combine
import SwiftUI
import XCTest

@testable import Mark

final class MarkTests: XCTestCase {
  func testLocalNetworkAccessAndReportReceiverAreDebugOnly() throws {
    let bundle = Bundle.main
    let info = try XCTUnwrap(bundle.infoDictionary)
    let transport = info["NSAppTransportSecurity"] as? [String: Any]
    let receiver = bundle.url(forResource: "receiver", withExtension: "json", subdirectory: "Reporting")
    XCTAssertFalse(try XCTUnwrap(info["NSMicrophoneUsageDescription"] as? String).isEmpty)
    #if DEBUG
    XCTAssertFalse(try XCTUnwrap(info["NSLocalNetworkUsageDescription"] as? String).isEmpty)
    XCTAssertEqual(transport?["NSAllowsLocalNetworking"] as? Bool, true)
    XCTAssertNotNil(receiver)
    #else
    XCTAssertNil(info["NSLocalNetworkUsageDescription"])
    XCTAssertNil(transport?["NSAllowsLocalNetworking"])
    XCTAssertNil(receiver)
    #endif
  }

  func testCreditsAndLicenseTextsShipWithTheApp() throws {
    func text(_ name: String) throws -> String {
      let file = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: "txt", subdirectory: "Licenses"))
      return try String(contentsOf: file, encoding: .utf8)
    }
    let notice = try text("NOTICE")
    XCTAssertEqual(notice.components(separatedBy: .newlines).first, "Mark")
    XCTAssertTrue(notice.contains("Mark-1.6B · Based on IBM Granite"))
    XCTAssertTrue(notice.contains("Mark-Stickers · Fine-tuned from Google"))
    XCTAssertFalse(notice.contains("huggingface.co/") && notice.contains("/Mark-1.6B/tree/"))
    XCTAssertFalse(notice.contains("/Mark-Stickers/tree/"))
    for name in ["granite-4.0-1b-base", "granite-embedding-30m-english", "google/bert_uncased_L-2_H-128_A-2",
                 "Whisper", "llama.cpp", "whisper.cpp", "Bungee Shade", "Permanent Marker"] {
      XCTAssertTrue(notice.contains(name), name)
    }
    for name in ["Apache-2.0", "bungee", "llama.cpp", "whisper.cpp", "whisper-weights"] {
      XCTAssertFalse(try text(name).isEmpty, name)
    }
    XCTAssertEqual(try text("bungee"), try text("bungeeshade"))
    XCTAssertEqual(try text("Apache-2.0"), try text("permanentmarker"))
  }

  func testDuoBarRequiresTheCompactDisplayAndATrailingSystemBar() {
    XCTAssertTrue(DuoBar.useSide(edge: .trailing, sizeClass: .compact, width: 58))
    XCTAssertFalse(DuoBar.useSide(edge: .trailing, sizeClass: .regular, width: 58))
    XCTAssertFalse(DuoBar.useSide(edge: nil, sizeClass: .compact, width: 58))
    XCTAssertFalse(DuoBar.useSide(edge: .leading, sizeClass: .compact, width: 58))
    XCTAssertFalse(DuoBar.useSide(edge: .trailing, sizeClass: .compact, width: 0))
  }

  func testDuoBarFitsAllThreeNotesKeysBelowTheSystemIndicators() {
    let size = CGSize(width: 466, height: 678)
    let camera = CGRect(x: 412, y: 6, width: 50, height: 110)
    let elsewhere = CGRect(x: 0, y: 0, width: 50, height: 300)
    let lowerCorner = CGRect(x: 430, y: 644, width: 36, height: 34)
    for end in [175, 220, 268] {
      let indicators = CGRect(x: 411, y: 116, width: 55, height: end - 116)
      let y = DuoBar.firstKeyTop(size: size, width: 58, fadeEnd: 148,
                                 occlusions: [elsewhere, indicators, lowerCorner, camera])
      XCTAssertEqual(y, indicators.maxY + 14)
      XCTAssertLessThan(y + 3 * 38 + 2 * 18, size.height - Deck.height(width: 408))
    }
    XCTAssertEqual(DuoBar.firstKeyTop(size: size, width: 58, fadeEnd: 148, occlusions: [camera]), 162)
    XCTAssertEqual(DuoBar.firstKeyTop(size: size, width: 58, fadeEnd: 148, occlusions: []), 214)
  }

  func testDuoKeysAndHitColumnsMoveTogether() {
    for width: CGFloat in [320, 370, 408, 430] {
      for bar: CGFloat in [0, 44, 58, 96] {
        let layout = DeckLayout(width: width, barWidth: bar)
        let column = (layout.fullWidth - 2 * layout.keyInset) / 3
        for i in 0..<3 {
          let index = CGFloat(i)
          let original = width * (0.15 + (index + 0.5) * 0.70 / 3)
          let center = layout.keyInset + column * (index + 0.5)
          XCTAssertEqual(center, original + (index + 1) * bar / 4, accuracy: 0.001)
        }
      }
    }
  }

  @MainActor private func pixels(_ view: some View) throws -> [UInt32] {
    let renderer = ImageRenderer(content: view.buttonStyle(.plain))
    renderer.scale = 2
    let image = try XCTUnwrap(renderer.cgImage)
    let context = try XCTUnwrap(CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
      bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt32.self)
    return withExtendedLifetime(context) {
      Array(UnsafeBufferPointer(start: data, count: image.width * image.height))
    }
  }

  @MainActor func testComposerExtendsOnlyTheFieldAndCentersTheActionInTheBar() throws {
    for width in [320, 370, 408] {
      // The last sample puts Search at the same height as the composer.
      for (bar, bottom) in [(0, 0), (44, 0), (58, 0), (96, 0), (58, 25)] {
        let row = ComposerRow(barWidth: CGFloat(bar), sideActionsBottom: CGFloat(bottom)) {
          Color.white.frame(maxWidth: .infinity).frame(height: 44)
        } action: {
          Color.red.frame(width: 44, height: 44)
        }.frame(width: CGFloat(width)).padding(.trailing, CGFloat(bar)).padding(.vertical, 20)
        let data = try pixels(row)
        let stride = (width + bar) * 2
        let mid = data.count / stride / 2 * stride
        let line = Array(data[mid..<(mid + stride)])
        let inBar = bar > 0 && bottom == 0
        let center = inBar ? width * 2 + bar : (width - 14 - 22) * 2
        let fieldEnd = inBar ? width - 10 : width - 14 - 44 - 10
        XCTAssertEqual(line.firstIndex(of: line[center]), center - 44)
        XCTAssertEqual(line.lastIndex(of: line[center]), center + 43)
        XCTAssertEqual(line.firstIndex(of: line[40]), 14 * 2)
        XCTAssertEqual(line.lastIndex(of: line[40]), fieldEnd * 2 - 1)
      }
    }
  }

  @MainActor func testTalkPanelCentersOnTheDeckAndClearsSettings() throws {
    for width in [320, 370, 408] {
      for bar in [0, 44, 58, 96] {
        // Panel starts at y = 100. Try Settings above it and alongside it.
        for bottom in [84, 110] {
          let key = CGRect(x: CGFloat(width + bar / 2 - 19), y: CGFloat(bottom - 38), width: 38, height: 38)
          let panel = Color.white.frame(height: 64)
            .modifier(TalkPanelMargins(barWidth: CGFloat(bar), settingsFrame: key))
            .padding(.horizontal, 16).padding(.trailing, -CGFloat(bar)).frame(width: CGFloat(width))
            .padding(.trailing, CGFloat(bar)).padding(.vertical, 100)
          let data = try pixels(panel)
          let stride = 2 * (width + bar)
          let mid = data.count / stride / 2 * stride
          let line = Array(data[mid..<(mid + stride)])
          let fill = line[stride / 2]
          let first = try XCTUnwrap(line.firstIndex(of: fill))
          let last = try XCTUnwrap(line.lastIndex(of: fill))
          XCTAssertEqual(first, stride - 1 - last)
          let right = bar > 0 && bottom == 110 ? Int(key.minX) : width + bar
          XCTAssertEqual(last + 1, (right - (bar > 0 ? 24 : 16)) * 2)
        }
      }
    }
  }

  @MainActor func testSideInsetExtendsThePaintWithoutMovingTheDeck() throws {
    // Match the deck PNG's native 2x scale so there is no downsampling at its last column.
    let width = 408, inset = 58, scale = 2
    for love in [false, true] {
      let palette = Palette(love: love)
      for page in Page.allCases {
        let deck = GeometryReader { geo in
          Deck(page: page, p: palette, insets: geo.safeAreaInsets,
               layout: DeckLayout(width: geo.size.width, barWidth: 0), select: { _ in })
        }
        let plain = try pixels(deck.frame(width: CGFloat(width), height: 128))
        let extended = try pixels(deck.safeAreaInset(edge: .trailing, spacing: 0) {
          Color.clear.frame(width: CGFloat(inset))
        }.frame(width: CGFloat(width + inset), height: 128))
        XCTAssertNotEqual(plain.last, 0)
        let original = width * scale, full = (width + inset) * scale
        for row in 0..<(128 * scale) {
          let a = row * original, b = row * full
          XCTAssertTrue(extended[b..<(b + original)].elementsEqual(plain[a..<(a + original)]))
          XCTAssertTrue(extended[(b + original)..<(b + full)].allSatisfy { $0 == plain[a + original - 1] })
        }
      }
    }
  }

  func testReturnOnAHardwareKeyboardIsTakenOutOfTheMessage() {
    XCTAssertEqual(Chat.insertedLineBreak("Had a plum", "Had a plum\n"), "Had a plum")
    XCTAssertEqual(Chat.insertedLineBreak("Had a plum", "Had a\n plum"), "Had a plum")
    XCTAssertNil(Chat.insertedLineBreak("Had a plum", "Had a plums"))
    XCTAssertNil(Chat.insertedLineBreak("Had a plum", "Had a plum\n\n"))
    XCTAssertNil(Chat.insertedLineBreak("", ""))
  }
  func testMarkdownTableAlignmentsAndOriginalTaskLines() throws {
    let source = [
      "# Log", "Before the table", "| Date | Pounds |", "|:---|---:|",
      "| Nov 23 | **182.4** |", "| Nov 24 | 181.5 |", "- [ ] Check again", "",
      "Place | Reading | Comment", ":--- | :---: | ---:", #"Lab \| A | | `quiet\|warm`"#,
      "| Park |", "Yard | 15 | Clear | extra", "> Summary | today",
    ].joined(separator: "\r\n")
    let blocks = NoteMarkdown(source).blocks
    XCTAssertEqual(blocks.map(\.id), [0, 1, 2, 6, 8, 13])
    guard case .table(let weight) = blocks[2].kind, case .table(let readings) = blocks[4].kind
    else { return XCTFail("Expected two tables") }
    XCTAssertEqual(weight.headers, ["Date", "Pounds"])
    XCTAssertEqual(weight.columns, [.left, .right])
    XCTAssertEqual(weight.rows, [["Nov 23", "**182.4**"], ["Nov 24", "181.5"]])
    XCTAssertEqual(readings.columns, [.left, .center, .right])
    XCTAssertEqual(readings.rows, [["Lab | A", "", "`quiet|warm`"], ["Park"], ["Yard", "15", "Clear"]])
    XCTAssertEqual(blocks[3].kind, .task(false))
    XCTAssertEqual(blocks[5].kind, .quote)
    XCTAssertEqual(NoteMarkdown.togglingTask(source, at: 6), source.replacingOccurrences(of: "[ ]", with: "[x]"))
  }

  func testLiteralPipesAndTableLookalikes() {
    let example = "| Date | Pounds |\n|---|---|"
    XCTAssertEqual(NoteMarkdown("~~~\n" + example + "\n~~~").blocks.first?.kind, .code)
    XCTAssertEqual(NoteMarkdown("    | a | b |\n    |---|---|").blocks.first?.kind, .code)
    for source in ["A | B\n--- | text", "A | B\n|---|", #"C \| D"#, "a | b\n    |---|---|"] {
      XCTAssertEqual(NoteMarkdown(source).blocks.map(\.kind), [.paragraph], source)
    }
    let single = NoteMarkdown("| Date |\n|---|\n| Nov 23 |\n\nAfter").blocks
    guard case .table(let table) = single.first?.kind else { return XCTFail("Expected single-column table") }
    XCTAssertEqual(table.rows, [["Nov 23"]])
    XCTAssertEqual(single.last?.text, "After")
    XCTAssertEqual(NoteMarkdown.PipeTable.cells(in: #"| a\\ | b |"#), [#"a\\"#, "b"])
  }

  func testMarkdownBlocksKeepLiteralCodeAndOriginalTaskLines() throws {
    let source = "first\r\nsecond\r\n\r\n## Week\r\n  * [X] A 🎧\r\n> One\r\n> Two\r\n~~~swift\r\n- [ ] literal\r\n  # literal\r\n~~~\r\n"
    let document = NoteMarkdown(source)
    XCTAssertEqual(document.blocks.map(\.kind), [.paragraph, .heading(2), .task(true), .quote, .code])
    XCTAssertEqual(document.blocks.map(\.id), [0, 3, 4, 5, 7])
    XCTAssertEqual(document.blocks.map(\.text), ["first second", "Week", "A 🎧", "One\nTwo", "- [ ] literal\n  # literal"])
    XCTAssertEqual(NoteMarkdown.togglingTask(source, at: 4), source.replacingOccurrences(of: "[X]", with: "[ ]"))
    XCTAssertEqual(NoteMarkdown("~~~\n\n  x\n~~").blocks.first?.text, "\n  x\n~~")
    XCTAssertEqual(NoteMarkdown.preview("# Week\n\n* [ ] **Pack** a cable"), "Pack a cable")
    XCTAssertEqual(NoteMarkdown("    # literal\n      next\n\ntext").blocks.first?.text, "# literal\n  next")
    XCTAssertEqual(NoteMarkdown("1. first\n1. second\n\n1. restart").blocks.map(\.kind),
                   [.number(1), .number(2), .number(1)])
    XCTAssertEqual(NoteMarkdown.preview("A first line\nA second line"), "A first line")
    XCTAssertEqual(NoteMarkdown.preview("# Title\n\n"), "Empty note")
  }

  #if DEBUG
  func testReportReceiverAddressPreservesPairing() throws {
    let receiver = ReportReceiver(url: URL(string: "https://192.168.1.20:8765/reports")!,
                                  certificateSHA256: "paired fingerprint", token: "paired token")
    for (input, address) in [(" mac.local:8383 ", "mac.local:8383"),
                             ("https://192.168.1.42:8766/reports", "192.168.1.42:8766"),
                             ("[::1]:443", "[::1]:443")] {
      let result = try receiver.at(input)
      XCTAssertEqual(result.address, address)
      XCTAssertEqual(result.url.absoluteString, "https://" + address + "/reports")
      XCTAssertEqual(result.certificateSHA256, receiver.certificateSHA256)
      XCTAssertEqual(result.token, receiver.token)
    }
    for input in ["", "mac.local", "mac.local:", "mac:0", "mac:65536", "mac:abc", "http://mac:80",
                  "https://user:pass@mac:8765", "mac:8765/wrong", "mac:8765/?x=y"] {
      XCTAssertThrowsError(try receiver.at(input), input)
    }
  }

  func testNewReceiverUsesItsBundledAddressOnUpgrade() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let prefs = AppPreferences(file: file)
    let laptop = ReportReceiver(url: URL(string: "https://192.168.1.20:8765/reports")!,
                                certificateSHA256: "old pin", token: "old token")
    let studio = ReportReceiver(url: URL(string: "https://192.168.1.40:8765/reports")!,
                                certificateSHA256: "new pin", token: "new token")
    prefs.debug.receiverAddresses[laptop.addressPreferenceKey] = "old-mac.local:8765"
    XCTAssertEqual(try studio.configured(using: prefs).url, studio.url)
    prefs.debug.receiverAddresses[studio.addressPreferenceKey] = "studio.local:9888"
    let configured = try studio.configured(using: AppPreferences(file: file))
    XCTAssertEqual(configured.address, "studio.local:9888")
    XCTAssertEqual(configured.certificateSHA256, studio.certificateSHA256)
    XCTAssertEqual(configured.token, studio.token)
  }

  @MainActor func testBatchDeletesOnlyAcknowledgedReports() async throws {
    guard let address = ProcessInfo.processInfo.environment["MARK_TEST_REPORT_ADDRESS"] else {
      throw XCTSkip("Requires an isolated local debugserver.py receiver.")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let ws = Workspace(root: folder.appendingPathComponent("notebook"))
    let valid = BugReportSnapshot(ws, preferences: ws.preferences)
    let mismatched = BugReportSnapshot(ws, preferences: ws.preferences)
    let outbox = ReportOutbox.shared
    for snapshot in [valid, mismatched] { try await outbox.save(snapshot, notes: "Receipt test", disk: ws.disk) }
    let queue = ReportOutbox.folder(for: ws.disk)
    let wrongName = queue.appendingPathComponent(UUID().uuidString + ".json")
    try FileManager.default.moveItem(at: queue.appendingPathComponent(mismatched.id.uuidString + ".json"), to: wrongName)
    let rejected = queue.appendingPathComponent(UUID().uuidString + ".json")
    try Data("{}".utf8).write(to: rejected)
    let result = try await outbox.deliver(from: queue, to: ReportReceiver.bundled().at(address))
    XCTAssertEqual(result.sent, 1)
    XCTAssertNotNil(result.failure)
    XCTAssertEqual(Set(try ReportOutbox.pending(in: queue)), Set([wrongName, rejected]))
  }

  @MainActor func testBugReportCapturesNotebookAtTapAndReplayAfterReopen() async throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let ws = Workspace(root: parent.appendingPathComponent("notebook"))
    var turn = Exchange(stamp: "Thursday", source: .keyboard, user: "Add chicken")
    turn.pendingCall = "append food.md\nchicken"
    ws.change {
      $0.files = ["food.md": "before\n"]
      $0.turns = [turn]
      $0.replay = Notebook.Replay(turn: turn.id, files: ["food.md": "original\n"], prompt: "exact model input")
    }
    let capture = BugReportSnapshot(ws, preferences: ws.preferences)
    ws.editNote("food.md", "after tap")
    let disk = ws.disk
    let restored = try disk.read(disk.root)
    XCTAssertEqual(restored.replay?.files, ["food.md": "original\n"])
    XCTAssertEqual(restored.replay?.prompt, "exact model input")
    try await ReportOutbox.shared.save(capture, notes: "My note", disk: disk)
    let queue = ReportOutbox.folder(for: disk)
    XCTAssertEqual(try queue.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    let files = try ReportOutbox.pending(in: queue)
    XCTAssertEqual(files.count, 1)
    let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: files[0])) as? [String: Any])
    XCTAssertEqual(json["files"] as? [String: String], ["food.md": "before\n"])
    XCTAssertEqual(json["before"] as? [String: String], restored.replay?.files)
    XCTAssertEqual(json["notes"] as? String, "My note")
    XCTAssertTrue((json["journal"] as? String)?.contains("pendingCall") == true)
    let exported = parent.appendingPathComponent("export")
    try disk.write(restored, at: exported)
    XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: exported.path)), ["food.md", "conversation.jsonl"])
  }

  @MainActor func testEditingAMessageTakesChatAndNotesBackToJustBeforeIt() throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    let root = parent.appendingPathComponent("notebook")
    let ws = Workspace(root: root)
    let turns = (1...3).map { Exchange(stamp: "Thursday", source: .keyboard, user: "Message \($0)") }
    let notes = [["food.md": "start"], ["food.md": "start", "gone.md": "deleted later"], ["renamed.md": "start"]]
    for (turn, files) in zip(turns, notes) {
      ws.change {
        $0.files = files
        $0.styles = files.mapValues { NoteStyle(pinned: true, color: $0.count % 6) }
      }
      try ws.rewinds.save(turn.id, files: ws.book.files, styles: ws.book.styles)
      ws.change { $0.turns.append(turn) }
    }
    ws.change {
      $0.files = ["by-hand.md": "written after the last message"]
      $0.styles = [:]
      $0.appMessages[turns[2].id] = AppAssistantMessage(afterTurn: turns[2].id, text: "A note from the app")
    }
    // Reopening the app keeps every point, and looking at the past changes nothing.
    let reopened = Workspace(root: root)
    for (index, turn) in turns.enumerated() {
      XCTAssertTrue(reopened.canRewind(to: turn.id))
      let past = try reopened.rewound(to: turn.id)
      XCTAssertEqual(past.files, notes[index])
      XCTAssertEqual(past.styles.mapValues(\.color), notes[index].mapValues { $0.count % 6 })
      XCTAssertEqual(past.turns.map(\.user), turns.prefix(index).map(\.user))
      XCTAssertTrue(past.appMessages.isEmpty)
      XCTAssertNil(past.replay)
    }
    XCTAssertEqual(reopened.book.files, ["by-hand.md": "written after the last message"])
    XCTAssertEqual(reopened.book.turns.count, 3)
    // Unchanged text is stored once, and an export holds only the live notebook.
    let stored = try FileManager.default.contentsOfDirectory(atPath: ws.rewinds.folder.path)
    XCTAssertEqual(stored.filter { $0.hasSuffix(".md") }.count, 2)
    let exported = parent.appendingPathComponent("export")
    try ws.disk.write(reopened.book, at: exported)
    XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: exported.path)), ["by-hand.md", "conversation.jsonl"])
    // A message from before this feature has nothing to go back to. Clearing the chat drops every point.
    let older = Exchange(stamp: "Wednesday", source: .keyboard, user: "An old message")
    reopened.change { $0.turns.append(older) }
    XCTAssertFalse(reopened.canRewind(to: older.id))
    XCTAssertThrowsError(try reopened.rewound(to: older.id))
    reopened.change { $0.turns.removeAll(); $0.appMessages.removeAll() }
    XCTAssertFalse(FileManager.default.fileExists(atPath: ws.rewinds.folder.path))
  }

  @MainActor func testAdvancedTimeUsesCalendarDaysAndStampsNotebookChanges() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Mark Notebook")
    let prefs = AppPreferences(file: tmp.appendingPathComponent("settings.json"))
    let ws = Workspace(root: root, preferences: prefs)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
    let base = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 3, day: 13, hour: 12)))
    ws.clock.advance(.day, at: base, calendar: calendar)
    XCTAssertEqual(ws.clock.now(at: base).timeIntervalSince(base), 23 * 3600)
    XCTAssertEqual(calendar.component(.hour, from: ws.clock.now(at: base)), 12)
    ws.editNote("first.md", "one")
    let first = try XCTUnwrap(ws.book.styles["first.md"]?.modified)
    ws.advanceTime(.hour)
    ws.editNote("second.md", "two")
    let second = try XCTUnwrap(ws.book.styles["second.md"]?.modified)
    XCTAssertEqual(second.timeIntervalSince(first), 3600, accuracy: 5)
    let report = BugReportSnapshot(ws, preferences: prefs)
    XCTAssertEqual(report.appTime.timeIntervalSince(second), 0, accuracy: 5)
    XCTAssertEqual(report.capturedAt.timeIntervalSinceNow, 0, accuracy: 5)      // filed under the real time
    ws.send("What day is it today?")
    let deadline = ContinuousClock.now.advanced(by: .seconds(90))
    while ws.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    let saved = try ws.disk.read(root)
    let turn = try XCTUnwrap(saved.turns.last)
    XCTAssertEqual(turn.state, .complete)
    XCTAssertEqual(turn.started.timeIntervalSince(second), 0, accuracy: 5)
    XCTAssertEqual(turn.stamp, MarkDates.stamp(turn.started))
    XCTAssertTrue(try XCTUnwrap(saved.replay?.prompt).contains("<|user|>" + turn.stamp))
    var tools = NoteTools(files: saved.files, now: turn.started)
    XCTAssertEqual(tools.run("date now"), turn.stamp)
    XCTAssertGreaterThanOrEqual(try XCTUnwrap(turn.finished), turn.started)
    XCTAssertEqual(try XCTUnwrap(saved.styles["first.md"]?.modified).timeIntervalSince(first), 0, accuracy: 1)
  }
  #endif

  func testWholeTurnContextAndEscapes() throws {
    let turns = (0..<6).map { n in
      var t = Exchange(stamp: "Thu", source: .keyboard, user: "question-\(n)")
      t.reply = "answer-\(n)"
      t.state = .complete
      return t
    }
    let current = Exchange(stamp: "now", source: .keyboard, user: "literal <|echo|>")
    let result = try ProtocolText.prompt(
      header: "Files: none", previous: turns, current: current, limit: 3
    ) { !$0.contains("question-3") }
    XCTAssertTrue(result.hasPrefix("<|harness|>Files: none\n"))
    for i in 0..<6 {
      XCTAssertEqual(result.contains("question-\(i)"), i >= 4)
      XCTAssertEqual(result.contains("answer-\(i)"), i >= 4)
    }
    XCTAssertTrue(result.hasSuffix("literal <| echo |>\n<|assistant|>"))
    XCTAssertThrowsError(
      try ProtocolText.prompt(header: "Files: none", previous: [], current: current, limit: 3) {
        _ in false
      })
  }
  #if DEBUG
  @MainActor func testOnlySuccessfulImportClearsRewindPoints() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    let ws = Workspace(root: tmp.appendingPathComponent("Mark Notebook"))
    let id = UUID()
    try ws.rewinds.save(id, files: ["old.md": "old"], styles: [:])
    let folder = tmp.appendingPathComponent("export")
    ws.restore(folder)
    XCTAssertNotNil(ws.error)
    XCTAssertTrue(ws.rewinds.has(id))
    ws.error = nil
    var imported = Notebook()
    imported.files = ["new.md": "new"]
    try ws.disk.write(imported, at: folder)
    ws.restore(folder)
    XCTAssertNil(ws.error)
    XCTAssertEqual(ws.book.files, imported.files)
    XCTAssertFalse(ws.rewinds.has(id))
  }
  #else
  @MainActor func testReleaseRemovesOnlyLegacyReplayDataOnOpen() throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Mark Notebook")
    let disk = NotebookDisk(root: root)
    var book = Notebook()
    var turn = Exchange(stamp: "Monday", source: .keyboard, user: "Keep this message")
    turn.state = .complete
    book.turns.append(turn)
    book.files["keep.md"] = "Current text"
    try disk.save(book)
    let journal = root.appendingPathComponent("conversation.jsonl")
    let original = try Data(contentsOf: journal)
    let history = tmp.appendingPathComponent("Mark Notebook Rewind")
    try fm.createDirectory(at: history, withIntermediateDirectories: true)
    try Data("old text".utf8).write(to: history.appendingPathComponent("old.md"))
    let export = tmp.appendingPathComponent("export")
    try disk.write(book, at: export)
    let keep = [root.appendingPathComponent(".before-unrelated"), tmp.appendingPathComponent("settings.json"),
                export.appendingPathComponent(".last-prompt")]
    for file in keep { try Data("keep".utf8).write(to: file) }
    let remove = [".last-prompt", ".before-" + turn.id.uuidString, ".before-" + UUID().uuidString]
    for name in remove { try Data("old".utf8).write(to: root.appendingPathComponent(name)) }
    for _ in 0..<2 {
      let ws = Workspace(root: root)
      XCTAssertNil(ws.error)
      XCTAssertEqual(ws.book.files, book.files)
      XCTAssertEqual(ws.book.turns.first?.user, turn.user)
      XCTAssertEqual(try Data(contentsOf: journal), original)
      XCTAssertFalse(fm.fileExists(atPath: history.path))
      for name in remove { XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent(name).path)) }
      for file in keep { XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8)) }
    }
    try fm.removeItem(at: root)
    try fm.createDirectory(at: history, withIntermediateDirectories: true)
    let fresh = Workspace(root: root)
    XCTAssertNil(fresh.error)
    XCTAssertFalse(fm.fileExists(atPath: history.path))
  }

  @MainActor func testReleaseSendDoesNotStorePromptsOrRewindPoints() async throws {
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Mark Notebook")
    let ws = Workspace(root: root, preferences: AppPreferences(file: tmp.appendingPathComponent("settings.json")))
    ws.editNote("list.md", "Milk")
    ws.send("Read list.md")
    let deadline = Date().addingTimeInterval(90)
    while ws.busy && ws.activity.promptProgress == nil && ws.activity.phase == .reading && Date() < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    ws.stop()
    while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(ws.busy)
    XCTAssertNil(ws.error)
    let saved = try ws.disk.read(root)
    let last = try XCTUnwrap(saved.turns.last)
    XCTAssertEqual(last.user, "Read list.md")
    let generation = try XCTUnwrap(last.generation)
    XCTAssertEqual(generation.previousTurns, GenerationSettings.defaultHistory)
    XCTAssertEqual(generation.toolCallLimit, 20)
    XCTAssertEqual(generation.sampling.temperature, MarkSampling().temperature)
    XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: root.path)), ["list.md", "conversation.jsonl"])
    XCTAssertFalse(fm.fileExists(atPath: tmp.appendingPathComponent("Mark Notebook Rewind").path))
  }
  #endif

  func testPreferencesPersistOutsideTheNotebook() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let file = tmp.appendingPathComponent("settings.json")
    let prefs = AppPreferences(file: file)
    XCTAssertNil(prefs.issue)
    XCTAssertEqual(prefs.values, AppPreferences.Values())
    XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    prefs.values.love = true
    prefs.values.scanlines = true
    prefs.values.stickers = false
    prefs.values.thinking = false
    prefs.values.toolcalls = false
    prefs.values.autoFinish = true
    XCTAssertNil(prefs.issue)
    let disk = NotebookDisk(root: tmp.appendingPathComponent("Mark Notebook"))
    try disk.save(Notebook())
    let export = tmp.appendingPathComponent("export")
    try disk.write(disk.read(disk.root), at: export)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: export.path), ["conversation.jsonl"])
    _ = try disk.replacing(with: export)
    let reopened = AppPreferences(file: file)
    XCTAssertEqual(reopened.values, prefs.values)
    reopened.values.stickers = true
    XCTAssertEqual(AppPreferences(file: file).values, reopened.values)
  }

  func testMalformedSettingsRecoverOnNextChange() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let broken = Data("{".utf8)
    try broken.write(to: file)
    let prefs = AppPreferences(file: file)
    XCTAssertNotNil(prefs.issue)
    XCTAssertEqual(prefs.values, AppPreferences.Values())
    XCTAssertEqual(try Data(contentsOf: file), broken)
    prefs.values.autoFinish = true
    XCTAssertNil(prefs.issue)
    XCTAssertTrue(AppPreferences(file: file).values.autoFinish)
  }

  func testNoteDatesComeFromMetadataOrImportTime() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let disk = NotebookDisk(root: tmp.appendingPathComponent("live"))
    let source = tmp.appendingPathComponent("import")
    let known = Date(timeIntervalSince1970: 1_700_000_000)
    let files = ["old.md": "Earlier note", "new.md": "Plain Markdown"]
    try disk.write(Notebook(files: files, styles: ["old.md": NoteStyle(modified: known)]), at: source)
    let before = AppClock.shared.now()
    let imported = try disk.replacing(with: source)
    let fallback = try XCTUnwrap(imported.styles["new.md"]?.modified)
    XCTAssertGreaterThanOrEqual(fallback, before)
    XCTAssertLessThanOrEqual(fallback, AppClock.shared.now())
    let saved = try disk.read(disk.root)
    XCTAssertEqual(saved.files, files)
    XCTAssertEqual(saved.styles["old.md"]?.modified, known)
    XCTAssertEqual(try XCTUnwrap(saved.styles["new.md"]?.modified).timeIntervalSince(fallback), 0, accuracy: 1)
  }

  func testRestoreReplacesEverythingAndRejectsMalformedInput() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let disk = NotebookDisk(root: tmp.appendingPathComponent("live"))
    let incoming = tmp.appendingPathComponent("incoming")
    try disk.save(Notebook(files: ["old.md": "discard"]))
    var b = Notebook(
      files: ["new.md": "# New\nA note."],
      styles: ["new.md": NoteStyle(pinned: true, color: 2, sticker: 32)])
    var t = Exchange(stamp: "Thu", source: .voice, user: "Remember this")
    t.state = .complete
    t.sticker = 32
    t.reachedEcho = true
    t.reply = "Saved."
    b.turns = [t]
    try disk.write(b, at: incoming)
    let restored = try disk.replacing(with: incoming)
    XCTAssertEqual(restored.turns.first?.sticker, 32)
    XCTAssertEqual(restored.turns.first?.source, .voice)
    XCTAssertEqual(restored.styles["new.md"]?.pinned, true)
    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: disk.root.path).sorted(),
      ["conversation.jsonl", "new.md"])
    try Data("invalid json\n".utf8).write(to: incoming.appendingPathComponent("conversation.jsonl"))
    XCTAssertThrowsError(try disk.replacing(with: incoming))
    XCTAssertEqual(try disk.read(disk.root).files, b.files)
  }
  @MainActor func testNewNoteInheritsCreationSticker() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let ws = Workspace(root: root)
    var phases = [TurnActivity.Phase]()
    var tokenCounts = [Int]()
    var streamedDraft = false
    var promptProgress: Progress?
    let observation = ws.$activity.sink { activity in
      phases.append(activity.phase)
      tokenCounts.append(activity.tokens)
      if let progress = activity.promptProgress { promptProgress = progress }
      if activity.phase == .writingCall, let turn = ws.book.turns.last,
        let draft = turn.pendingCall, !draft.isEmpty, turn.steps.isEmpty, ws.book.files.isEmpty
      {
        streamedDraft = true
      }
    }
    defer { observation.cancel() }
    ws.send("Start a grocery list with apples and milk.")
    let deadline = Date().addingTimeInterval(180)
    while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
    let book = try ws.disk.read(root)
    let turn = try XCTUnwrap(book.turns.first)
    XCTAssertEqual(turn.state, .complete, ws.error ?? "")
    let sticker = try XCTUnwrap(turn.sticker)
    XCTAssertTrue(streamedDraft)
    XCTAssertTrue(phases.contains(.thinking))
    XCTAssertTrue(try XCTUnwrap(turn.thoughtSeconds) > 0)
    for step in turn.steps {
      XCTAssertGreaterThan(try XCTUnwrap(step.thoughtSeconds), 0)
    }
    XCTAssertTrue(phases.contains(.runningTool))
    XCTAssertTrue(phases.contains(.replying))
    XCTAssertEqual(tokenCounts, tokenCounts.sorted())
    XCTAssertGreaterThan(tokenCounts.last ?? 0, 0)
    XCTAssertTrue(promptProgress?.isFinished == true)
    XCTAssertNil(turn.pendingCall)
    XCTAssertFalse(book.files.isEmpty)
    for name in book.files.keys {
      let style = try XCTUnwrap(book.styles[name])
      XCTAssertEqual(style.sticker, sticker == 0 ? 1 : sticker)
      XCTAssertNil(style.pendingCoverTurn)
      XCTAssertEqual(style.color, NoteStyle.forFile(name).color)
      ws.editNote(name, "# Revised")
      XCTAssertEqual(ws.book.styles[name]?.sticker, style.sticker)
    }
  }
  @MainActor func testStoppingDraftDoesNotRunTool() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let ws = Workspace(root: root)
    let observation = ws.$book.compactMap { $0.turns.last?.pendingCall }
      .first(where: { !$0.isEmpty }).sink { _ in Task { @MainActor in ws.stop() } }
    defer { observation.cancel() }
    ws.send("Start a grocery list with apples and milk.")
    let deadline = Date().addingTimeInterval(90)
    while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    let saved = try ws.disk.read(root)
    let turn = try XCTUnwrap(saved.turns.last)
    XCTAssertEqual(turn.state, .stopped)
    XCTAssertGreaterThan(try XCTUnwrap(turn.thoughtSeconds), 0)
    XCTAssertFalse((turn.pendingCall ?? "").isEmpty)
    XCTAssertTrue(turn.steps.isEmpty)
    XCTAssertTrue(saved.files.isEmpty)
    XCTAssertFalse(turn.reachedEcho)
  }
  func testSearchSaysWhenItAlreadyFoundNothing() {
    var tools = NoteTools(files: ["a.md": "apple", "b.md": "pear"], now: Date())
    XCTAssertEqual(tools.run("search Vet"), #"No matches for "Vet"."#)
    XCTAssertEqual(tools.run("search vet"), #"No matches for "vet". You already searched for that."#)
    XCTAssertEqual(tools.run("search VET"), #"No matches for "VET". You already searched for that. Reply to the user now."#)
    XCTAssertEqual(tools.run("search --in a.md vet"), #"No matches for "vet" in a.md."#)
    XCTAssertEqual(tools.run("search doctor"), #"No matches for "doctor"."#)
    _ = tools.run("append a.md\nplum")
    XCTAssertEqual(tools.run("search vet"), #"No matches for "vet"."#)
  }
  func testSearchShowsAShortGapInsteadOfHidingIt() {
    func found(_ gap: Int) -> String {
      let lines = ["apple"] + (0..<(10 + gap)).map { "x\($0)" } + ["apple"]
      var tools = NoteTools(files: ["a.md": lines.joined(separator: "\n")], now: Date())
      return tools.run("search apple")
    }
    for gap in [0, 1, 3] {
      XCTAssertFalse(found(gap).contains("..."))
      XCTAssertEqual(found(gap).components(separatedBy: "\n").count, 13 + gap)
    }
    XCTAssertEqual(found(4).components(separatedBy: "\n...\n").count, 2)
  }
  func testScopedSearchAndRelatedWords() {
    var tools = NoteTools(files: ["garden.md": "Rose beds", "weekly.md": "Bed rotation", "people.md": "Alfredson"], now: Date())
    let both = tools.run("search --in garden.md,weekly.md beds")
    XCTAssertTrue(both.contains("garden.md"))
    XCTAssertFalse(both.contains("people.md"))
    XCTAssertEqual(tools.run("search --in weekly.md plant beds"), "Related word matches for \"plant beds\":\nweekly.md\n1: Bed rotation")
    XCTAssertEqual(tools.run("search --in weekly.md,garden.md invoice"), "No matches for \"invoice\" in garden.md, weekly.md.")
    XCTAssertEqual(tools.run("search --in missing.md bed"), "There is no file named missing.md.")
    XCTAssertEqual(tools.run("search --in weekly.md"), "Use search --in a.md,b.md TEXT.")
    tools = NoteTools(files: ["contact.md": "Alfredson", "paint.md": "Red paint"], now: Date())
    XCTAssertEqual(tools.run("search reds"), "Related word matches for \"reds\":\npaint.md\n1: Red paint")
    XCTAssertEqual(tools.run("search INV-34"), "No matches for \"INV-34\".")
    XCTAssertNil(tools.seen["contact.md"])
  }

  func testCalcReadsClockTimesAndLengthsLikeTheHarness() throws {
    func calc(_ text: String) throws -> String {
      var c = try Calculator(text)
      return try c.result()
    }
    func error(_ text: String) -> String {
      do { _ = try calc(text) } catch { return error.localizedDescription }
      return ""
    }
    for text in ["(10:40 PM + 11:15 PM + 10:55 PM + 11:30 PM) / 4", "(10:40pm+11:15pm+10:55pm+11:30pm)/4",
                 "(10:40 p.m. + 11:15 P.M. + 10:55 pm + 11:30PM) / 4", "(22:40 + 23:15 + 22:55 + 23:30) / 4",
                 "(10.40pm + 11.15pm + 10.55pm + 11.30pm) / 4"] {
      XCTAssertEqual(try calc(text), "11:05 PM", text)
    }
    let cases: [(String, String)] = [
      ("320 + 450 + 610", "1380"), ("(181.9 + 182.4) / 2", "182.15"), ("0.1 + 0.2", "0.3"), ("1,380 - 380", "1000"),
      ("-5 + 2", "-3"), ("450 / 2000 * 100", "22.5"),
      ("(9:00 PM + 9:18 PM + 9:19 PM) / 3", "9:12 PM"), ("7:10 AM - 11:15 PM", "7 hours 55 minutes"),
      ("5:30 PM - 9:00 AM", "8 hours 30 minutes"), ("9:00 PM + 1 hour 30 minutes", "10:30 PM"),
      ("10pm + 2 hours", "12:00 AM"), ("noon - 90 min", "10:30 AM"),
      ("45 minutes + 1 hour 20 minutes", "2 hours 5 minutes"), ("1h30 + 45m", "2 hours 15 minutes"),
      ("1 hour and 30 minutes", "1 hour 30 minutes"), ("8 hours / 3", "2 hours 40 minutes"), ("2 hrs / 30 min", "4"),
      ("9:00 PM - 9:00 PM", "0 minutes"), ("(11:30 PM + 12:15 AM) / 2", "11:53 PM"),
      ("(12:31 AM + 4:32 AM + 6:32 AM + 6:32 AM) / 4", "4:32 AM"),
    ]
    for (text, want) in cases { XCTAssertEqual(try calc(text), want, text) }
    XCTAssertEqual(error("9:00 PM + 2"), Calculator.noUnit)
    XCTAssertEqual(error("9:00 PM + 9:30 PM"), Calculator.clocks)
    XCTAssertEqual(error("9:00 PM * 9:00 PM"), Calculator.clocks)
    XCTAssertEqual(error(""), "calc needs a calculation, such as 320 + 450.")
    for bad in ["12 8", "25:00", "13pm", "10:61 PM", "2 apples", "2 ** 8", "abs(3)", "a + 1", "2 +"] {
      XCTAssertEqual(error(bad), Calculator.unreadable, bad)
    }
    XCTAssertEqual(error("10:40 PM / 0"), "Cannot divide by zero.")
  }

  func testToolCalls() {
    var t = NoteTools(files: [:], now: Date())
    XCTAssertTrue(
      t.run("make errands.md\n# Errands\nThings to do.\n\n- Milk").contains(
        "Files:\nerrands.md (4 lines)"))
    XCTAssertEqual(t.run("append errands.md\n- Soup"), "5: - Soup")
    XCTAssertTrue(t.run("search milk").contains("4: - Milk"))
    XCTAssertEqual(t.run("replace errands.md 4-4\n- Bread"), "4: - Bread")
    XCTAssertEqual(t.run("calc 3 * (5 + 2)"), "21")
    XCTAssertEqual(t.run("date 2026-12-10 next Fri"), "Fri 2026-12-11")
    XCTAssertEqual(t.run("date 2026-12-10 to 2026-12-01"), "-9 days")
    XCTAssertTrue(t.run("rename errands.md todo.md").contains("Renamed"))
    XCTAssertEqual(t.run("delete todo.md"), "Deleted todo.md.\nFiles: none")
    XCTAssertTrue(t.files.isEmpty)
    XCTAssertFalse(ProtocolText.valid("../escape.md"))
  }
  func testMakeSeveralFiles() {
    var tools = NoteTools(files: [:], now: Date())
    var children = [FileToolCall]()
    let result = tools.run("make diet.md sleep.md workout.md") { children.append($0) }
    XCTAssertEqual(children.map(\.call), ["make diet.md", "make sleep.md", "make workout.md"])
    XCTAssertEqual(children.map(\.result), ["Made diet.md.", "Made sleep.md.", "Made workout.md."])
    XCTAssertEqual(result, """
      Made diet.md.
      Made sleep.md.
      Made workout.md.
      Files:
      diet.md (0 lines)
      sleep.md (0 lines)
      workout.md (0 lines)
      """)
    for name in ["diet.md", "sleep.md", "workout.md"] {
      XCTAssertEqual(tools.run("read " + name), name + " is empty.")
      XCTAssertEqual(tools.run("append " + name + "\n# Log"), "1: # Log")
    }
    let before = tools.files
    for call in [
      "make new.md sleep.md", "make new.md ../bad.md", "make new.md new.md",
      "make left.md right.md\n# Which file?", "make",
    ] {
      XCTAssertFalse(tools.run(call) { _ in XCTFail("Published an uncommitted child call") }.hasPrefix("Made "), call)
      XCTAssertEqual(tools.files, before, call)
    }
    XCTAssertTrue(tools.run("make new.md\tother.md\n\n").hasPrefix("Made new.md.\nMade other.md."))
    XCTAssertEqual(tools.files["other.md"], "")
  }
  func testTableListingRetainsColumnsFromTheStart() {
    let log = "# Books\nDaily notes.\n\n| Date | Book | Pages |\n|---|---|---|"
    let companion = "# Prices\nBook prices.\n\n| Book | Price |\n|:---|---:|"
    let row = "\n| 2026-12-18 | Private title | 15 |"
    var files = ["books.md": log, "prices.md": companion]
    XCTAssertEqual(ProtocolText.listing(files), "Files:\nbooks.md (5 lines): Books. Daily notes. Columns: Date, Book, Pages.\nprices.md (5 lines): Prices. Book prices. Columns: Book, Price.")
    files["books.md"]! += row
    XCTAssertTrue(ProtocolText.listing(files).contains("Columns: Date, Book, Pages."))
    files["books.md"]! += String(repeating: row, count: 20)
    let header = ProtocolText.listing(files)
    XCTAssertEqual(header, "Files:\nbooks.md (26 lines): Books. Daily notes. Columns: Date, Book, Pages.\nprices.md (5 lines): Prices. Book prices. Columns: Book, Price.")
    XCTAssertFalse(header.contains("Private title"))
    files["prices.md"] = companion + "\n## Remarks"
    XCTAssertFalse(ProtocolText.listing(files).contains("Columns: Book, Price."))
    files["prices.md"] = companion.replacingOccurrences(of: "Price |", with: "Price <|user|> |")
    XCTAssertFalse(ProtocolText.listing(files).contains("<|user|>"))
    files["books.md"] = log + String(repeating: row, count: 21) + "\n| broken |"
    XCTAssertFalse(ProtocolText.listing(files).contains("Columns:"))
    let many = Dictionary(uniqueKeysWithValues: (0..<32).map { ("book-\($0).md", log) })
    let hint = " Columns: Date, Book, Pages."
    let listed = ProtocolText.listing(many)
    XCTAssertEqual(listed.components(separatedBy: hint).count - 1, 512 / hint.utf8.count)
    XCTAssertEqual(listed.components(separatedBy: "\n").count, many.count + 1)
  }
  func testLoopDetectionAcrossTokensAndEndOfCall() {
    let campingItems = ["headlamp", "flashlight", "spare food", "extra water", "extra batteries",
                        "rain cover", "sleeping bag", "rain gear", "spare clothes", "spare batteries", "first aid kit"]
    for group in [["café"], ["a", "b"], ["a", "b", "c"], ["a", "b", "c", "d"],
                  campingItems, (1...32).map(String.init)] {
      let body = Array(repeating: group, count: 4).flatMap { $0 }.joined(separator: "\r\n")
      var stream = ToolCallStream()
      for byte in Data(("append list.md\n" + body).utf8) {
        XCTAssertEqual(stream.append(Data([byte])), .more)
      }
      XCTAssertEqual(stream.finishLine(), .repeatedBody)
    }
    for header in ["read list.md", "search repeat"] {
      var stream = ToolCallStream()
      XCTAssertEqual(stream.append(Data((header + "\na\na\na\na\n").utf8)), .more)
    }
    var normal = ToolCallStream()
    let distinct = (1...80).map { "- [ ] item \($0)" }.joined(separator: "\n")
    XCTAssertEqual(normal.append(Data(("make list.md\n\n\n\n\n" + distinct).utf8)), .more)
    XCTAssertEqual(normal.finishLine(), .more)
    var batch = ToolCallStream()
    XCTAssertEqual(batch.append(Data("make diet.md sl".utf8)), .more)
    XCTAssertEqual(batch.append(Data("eep.md workout.md\n# Diet".utf8)),
                   .batchMake("make diet.md sleep.md workout.md"))
  }
  func testInlineLoopDetectionBeforeNewline() {
    for pattern in ["- ", "abcde", "café ", "----------"] {
      let data = Data(("make diary.md\n# Diary\n- 2026-12-19 " + String(repeating: pattern, count: 30)).utf8)
      for size in [1, 7, data.count] {
        var stream = ToolCallStream()
        var result = ToolCallStream.Signal.more
        for offset in stride(from: 0, to: data.count, by: size) {
          result = stream.append(data.subdata(in: offset..<min(offset + size, data.count)))
          if result != .more { break }
        }
        XCTAssertEqual(result, .repeatedBody)
      }
    }
    for (header, pattern) in [("append notes.md", "|---"), ("write notes.md", "  "),
                              ("replace notes.md 1", "--"), ("search key", "- ")] {
      var stream = ToolCallStream()
      XCTAssertEqual(stream.append(Data((header + "\n" + String(repeating: pattern, count: 40) + "\n").utf8)), .more)
    }
  }
  @MainActor func testRepeatedPackingCallSavesSeparateAppMessage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let ws = Workspace(root: root)
    // A captured greedy run that previously generated 19 consecutive copies of one item.
    let time = try XCTUnwrap(MarkDates.formatter("yyyy-MM-dd HH:mm").date(from: "2026-12-10 09:26"))
    ws.send("Make a packing.md checklist with 40 different items for a camping trip, one item per line.", at: time)
    let deadline = Date().addingTimeInterval(120)
    while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
    XCTAssertFalse(ws.busy)
    let restored = try ws.disk.read(root)
    let turn = try XCTUnwrap(restored.turns.last)
    let step = try XCTUnwrap(turn.steps.last)
    XCTAssertEqual(turn.state, .failed)
    XCTAssertTrue(step.call.hasPrefix("make "))
    XCTAssertTrue(step.result.hasPrefix("Error: Repeated"))
    XCTAssertTrue(restored.files.isEmpty)
    XCTAssertNil(ws.error)
    let notice = try XCTUnwrap(restored.appMessages[turn.id])
    let rows = try String(contentsOf: root.appendingPathComponent("conversation.jsonl"), encoding: .utf8)
      .split(separator: "\n")
    XCTAssertEqual(rows.count, 3)
    XCTAssertTrue(rows[2].contains("appAssistantMessage"))
    XCTAssertFalse(rows[1].contains(notice.text))
    // Even an exchange eligible for model history cannot include the chat-only message.
    var eligible = turn
    eligible.state = .complete
    let next = Exchange(stamp: "Thu", source: .keyboard, user: "Next")
    let prompt = try ProtocolText.prompt(header: "Files: none", previous: [eligible], current: next, limit: 3) { _ in true }
    XCTAssertTrue(prompt.contains(step.result))
    XCTAssertFalse(prompt.contains(notice.text))
    XCTAssertFalse(eligible.trace.contains(notice.text))
  }
  func testInternalSamplingOptions() {
    let settings = MarkSampling(environment: ["MARK_TEMPERATURE": "0.4", "MARK_TOP_K": "16",
      "MARK_TOP_P": "0.8", "MARK_REPEAT_PENALTY": "1.05", "MARK_SEED": "123"])
    XCTAssertEqual(settings.temperature, 0.4)
    XCTAssertEqual(settings.topK, 16)
    XCTAssertEqual(settings.topP, 0.8)
    XCTAssertEqual(settings.repeatPenalty, 1.05)
    XCTAssertEqual(settings.seed, 123)
    let fallback = MarkSampling(environment: ["MARK_TEMPERATURE": "nan", "MARK_TOP_K": "-1",
      "MARK_TOP_P": "2", "MARK_REPEAT_PENALTY": "0", "MARK_SEED": "x"])
    XCTAssertEqual(fallback.temperature, 0)
    XCTAssertEqual(fallback.repeatPenalty, 1)
    XCTAssertEqual(fallback.topK, 40)
    XCTAssertEqual(fallback.topP, 0.95)
    XCTAssertEqual(fallback.seed, 42)
  }
  /// find answers as the harness does: the fixtures come from the Python harness and the original model on
  /// Hugging Face (corpus/out/granite-growth/meaning-651/convert.py).
  func testFindMatchesTheHarness() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/meaning-fixtures.json")
    let fx = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    XCTAssertEqual(fx["cutoff"] as? Double, Meaning.cutoff)
    XCTAssertEqual(fx["top"] as? Int, Meaning.top)
    let models = try XCTUnwrap(Bundle.main.url(forResource: "Models", withExtension: nil))
    let tok = try GraniteTokenizer(vocab: models.appendingPathComponent("granite-vocab.json"),
                                   merges: models.appendingPathComponent("granite-merges.txt"))
    let texts = try XCTUnwrap(fx["texts"] as? [String]), ids = try XCTUnwrap(fx["ids"] as? [[Int]])
    for (text, want) in zip(texts, ids) { XCTAssertEqual(tok.encode(text, maxLength: Meaning.maxTokens).map { Int($0) }, want, text) }
    let book = try XCTUnwrap(fx["notebook"] as? [String: [String]])
    let passages = try XCTUnwrap(fx["passages"] as? [String: [[Any]]])
    for (name, want) in passages {
      let got = Meaning.passages(book[name] ?? [], name: name)
      XCTAssertEqual(got.map(\.0), want.map { $0[0] as? Int ?? -1 }, name)
      XCTAssertEqual(got.map(\.1), want.map { $0[1] as? String ?? "" }, name)
    }
    let embeddings = try XCTUnwrap(fx["embeddings"] as? [[Double]])
    let got = try Meaning.Engine.shared.embed(texts)
    for (k, (g, w)) in zip(got, embeddings).enumerated() {
      let cos = zip(g, w).reduce(0.0) { $0 + Double($1.0) * $1.1 }
      XCTAssertGreaterThan(cos, 0.995, texts[k])
    }
    let finds = try XCTUnwrap(fx["finds"] as? [String: [[Any]]])
    for (phrase, want) in finds {
      let hits = try Meaning.hits(book, phrase: phrase, embed: Meaning.Engine.shared.embed)
      let wanted = want.map { (($0[0] as? String) ?? "", ($0[1] as? Int) ?? 0, ($0[2] as? Double) ?? 0) }
      for w in wanted where w.2 >= Meaning.cutoff + 0.01 {
        XCTAssertTrue(hits.contains { $0.0 == w.0 && $0.1 == w.1 }, "\(phrase): missing \(w)")
      }
      for h in hits {
        if let w = wanted.first(where: { $0.0 == h.0 && $0.1 == h.1 }) {
          XCTAssertEqual(h.2, w.2, accuracy: 0.01, "\(phrase): \(h)")
        } else {
          XCTAssertLessThan(h.2, Meaning.cutoff + 0.01, "\(phrase): extra \(h)")
        }
      }
    }
    var t = NoteTools(files: ["home.md": (book["home.md"] ?? []).joined(separator: "\n")], now: Date())
    let out = t.run("find what I pay each month for the flat")
    XCTAssertTrue(out.hasPrefix("Lines close in meaning to \"what I pay each month for the flat\":\nhome.md\n"), out)
    XCTAssertEqual(t.run("replace home.md 4-4\n- Rent: £1,400 a month, due on day 5"), "4: - Rent: £1,400 a month, due on day 5")
    XCTAssertEqual(t.run("find"), "find needs a phrase, such as find what I pay each month for the flat.")
  }

  @MainActor func testTalkToMarkAsksTheAppToOpenTalk() async throws {
    QuickTalk.shared.pending = false
    XCTAssertTrue(TalkToMarkIntent.openAppWhenRun)
    _ = try await TalkToMarkIntent().perform()
    XCTAssertTrue(QuickTalk.shared.pending)
    QuickTalk.shared.pending = false
  }
  #if DEBUG
  func testDebugPreferencesPersistAndRespectTheDebugSwitch() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let prefs = AppPreferences(file: file)
    prefs.debug.temperature = 0.3
    prefs.debug.timeOffset = 3600
    prefs.debug.turns = 0
    prefs.debug.toolCallLimit = 4
    XCTAssertEqual(GenerationSettings(preferences: prefs).sampling.temperature, MarkSampling().temperature)
    prefs.debug.enabled = true
    let loaded = AppPreferences(file: file)
    XCTAssertEqual(loaded.debug, prefs.debug)
    let generation = GenerationSettings(preferences: loaded)
    XCTAssertEqual(generation.sampling.temperature, 0.3)
    XCTAssertEqual(generation.previousTurns, 0)
    XCTAssertEqual(generation.toolCallLimit, 4)
    let now = Date()
    XCTAssertEqual(AppClock(preferences: loaded).now(at: now), now.addingTimeInterval(3600))
  }
  @MainActor func testSendUsesTenCompletedTurnsAndSnapshotsDebugOverrides() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Mark Notebook")
    let prefs = AppPreferences(file: tmp.appendingPathComponent("settings.json"))
    let ws = Workspace(root: root, preferences: prefs)
    ws.change { book in
      for i in 0..<13 {
        var turn = Exchange(stamp: "Mon", source: .keyboard, user: "user[\(i)]")
        turn.reply = "reply[\(i)]"
        turn.state = i == 11 ? .failed : .complete
        book.turns.append(turn)
      }
    }
    func waitForPromptAndStop() async throws -> String {
      let deadline = Date().addingTimeInterval(90)
      while ws.book.replay?.prompt == nil && ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
      let prompt = ws.book.replay?.prompt
      ws.stop()
      while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
      return try XCTUnwrap(prompt)
    }
    ws.send("First request")
    let normal = try await waitForPromptAndStop()
    for i in 0..<13 {
      XCTAssertEqual(normal.contains("user[\(i)]"), i >= 2 && i != 11)
      XCTAssertEqual(normal.contains("reply[\(i)]"), i >= 2 && i != 11)
    }
    prefs.debug.enabled = true
    prefs.debug.turns = 0
    prefs.debug.temperature = 0.6
    prefs.debug.toolCallLimit = 4
    ws.send("Second request", source: .voice)
    prefs.debug.enabled = false
    let debug = try await waitForPromptAndStop()
    XCTAssertTrue(debug.contains("<|harness|>"))
    XCTAssertTrue(debug.contains("Second request"))
    let last = try XCTUnwrap(try ws.disk.read(root).turns.last?.generation)
    XCTAssertEqual(debug.components(separatedBy: "<|user|>").count - 1, 1)
    XCTAssertEqual(last.previousTurns, 0)
    XCTAssertEqual(last.sampling.temperature, 0.6)
    XCTAssertEqual(last.toolCallLimit, 4)
    let info = BugReportSnapshot(ws, preferences: prefs).diagnostics
    XCTAssertEqual(info["previousTurnLimit"], "0")
    XCTAssertEqual(info["temperature"], "0.6")
    XCTAssertEqual(info["toolCallLimit"], "4")
    let restored = GenerationSettings(preferences: prefs)
    XCTAssertEqual(restored.toolCallLimit, 20)
    XCTAssertEqual(restored.previousTurns, 10)
    XCTAssertEqual(restored.sampling.temperature, MarkSampling().temperature)
  }
  #endif
  func testOlderGenerationSettingsUseOriginalToolCallLimit() throws {
    let json = #"{"previousTurns":3,"sampling":{"temperature":0.2,"topP":0.95,"repeatPenalty":1,"topK":40,"seed":42}}"#
    let settings = try JSONDecoder().decode(GenerationSettings.self, from: Data(json.utf8))
    XCTAssertEqual(settings.toolCallLimit, 20)
    XCTAssertEqual(settings.previousTurns, 3)
    XCTAssertEqual(settings.sampling.temperature, 0.2)
  }
  #if DEBUG
  @MainActor func testToolCallLimitAtZeroAndOne() async throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let root = tmp.appendingPathComponent("Mark Notebook")
    let prefs = AppPreferences(file: tmp.appendingPathComponent("settings.json"))
    let ws = Workspace(root: root, preferences: prefs)
    let time = try XCTUnwrap(MarkDates.formatter("yyyy-MM-dd HH:mm").date(from: "2026-12-10 09:26"))
    prefs.debug.enabled = true
    for limit in 0...1 {
      prefs.debug.toolCallLimit = limit
      ws.send("Start a grocery list with apples and milk.", at: time)
      let deadline = Date().addingTimeInterval(90)
      while ws.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
      XCTAssertFalse(ws.busy)
      let book = try ws.disk.read(root)
      let turn = try XCTUnwrap(book.turns.last)
      XCTAssertEqual(turn.generation?.toolCallLimit, limit)
      if limit == 0 {
        XCTAssertTrue(book.files.isEmpty)
        XCTAssertEqual(turn.state, .failed)
        XCTAssertTrue(try XCTUnwrap(turn.failure).contains("limit of 0 tool calls"))
      } else {
        XCTAssertFalse(book.files.isEmpty)
        XCTAssertTrue(try XCTUnwrap(turn.steps.first).result.hasSuffix("Reply to the user now."))
        XCTAssertTrue(turn.steps.dropFirst().allSatisfy { $0.result.contains("limit of 1 tool call") })
      }
    }
  }
  #endif
  func testSeededSamplingProducesRepeatableFileBody() async throws {
    actor Files {
      var values = [String: String]()
      func record(_ event: ModelEvent) {
        if case .tool(_, let files) = event { values = files }
      }
    }
    let settings = MarkSampling(environment: ["MARK_TEMPERATURE": "0.35", "MARK_TOP_K": "20",
      "MARK_TOP_P": "0.9", "MARK_REPEAT_PENALTY": "1.04", "MARK_SEED": "73"])
    let turn = Exchange(stamp: "Thu 2026-12-10 9:26 AM", source: .keyboard, user: "Start a grocery list with apples and milk.")
    func generate() async throws -> [String: String] {
      let files = Files()
      try await MarkEngine.shared.generate(previous: [], current: turn, files: [:], limit: 3,
                                           sampling: settings) { event, _ in await files.record(event) }
      return await files.values
    }
    let first = try await generate()
    let second = try await generate()
    XCTAssertTrue(first.values.contains { $0.localizedCaseInsensitiveContains("apples") })
    XCTAssertEqual(first, second)
  }
  func testMakeRoutesMarkdownByFileAndRemembersIt() {
    let call = """
      make diet.md sleep-log.md workout.md
      # Sleep Log
      Eight hours.
      # Diet
      Lunch was soup.
      ## Dinner
      Rice.
      """
    var tools = NoteTools(files: [:], now: Date())
    let result = tools.run(call)
    XCTAssertEqual(tools.files, [
      "diet.md": "# Diet\nLunch was soup.\n## Dinner\nRice.",
      "sleep-log.md": "# Sleep Log\nEight hours.",
      "workout.md": "",
    ])
    var next = NoteTools(files: tools.files, now: Date())
    next.remember([ToolStep(thought: "", call: call, result: result)])
    XCTAssertEqual(next.run("replace sleep-log.md 2-2\nNine hours."), "2: Nine hours.")
    XCTAssertEqual(next.run("replace diet.md 4-4\nBeans."), "4: Beans.")
    let before = tools.files
    for body in ["# A\nfirst\n# Unknown\nsecond", "# A\nfirst\n# A\nsecond", "unassigned text"] {
      XCTAssertFalse(tools.run("make a.md b.md\n" + body).hasPrefix("Made "))
      XCTAssertEqual(tools.files, before)
    }
  }
  func testSpeechOverlap() {
    XCTAssertEqual(
      TranscriptJoin.stitch("buy some red apples today", "red apples today and limes"),
      "buy some red apples today and limes")
    XCTAssertEqual(TranscriptJoin.stitch("bring the", "the bag"), "bring the the bag")
    XCTAssertEqual(TranscriptJoin.clean("[silence] please (noise) go"), "please go")
  }
  func testBundledWhisper() async throws {
    let url = try XCTUnwrap(
      Bundle(for: MarkTests.self).url(forResource: "request", withExtension: "wav"))
    let audio = try AVAudioFile(forReading: url)
    let buffer = try XCTUnwrap(
      AVAudioPCMBuffer(
        pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length)))
    try audio.read(into: buffer)
    let channel = try XCTUnwrap(buffer.floatChannelData?[0])
    let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    let transcript = try await SpeechEngine.shared.transcribe(samples)
    XCTAssertTrue(transcript.lowercased().contains("coffee"), transcript)
    XCTAssertTrue(transcript.lowercased().contains("grocery"), transcript)
  }
  func testBundledStickerAndTruncation() async throws {
    let trace =
      "The user wants the total. I'll add the numbers.\n<|call|>calc 2 + 3\n<|harness|>5\n<|assistant|>The total is 5."
    let guess = try await StickerEngine.shared.classify(trace)
    XCTAssertEqual(guess, 25)
    let tokenizer = try WordPieces(url: Resources.model("vocab.txt"))
    let long = tokenizer.ids(String(repeating: "today ", count: 900))
    XCTAssertEqual(long.count, 512)
    XCTAssertEqual(long.first, 101)
    XCTAssertEqual(long.last, 102)
    XCTAssertEqual(long.filter { $0 == 102 }.count, 2)
  }
  @MainActor func testRealMarkWritesClassifiesAndRestoresHiddenSticker() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let ws = Workspace(root: root)
    ws.editNote("groceries.md", "# Groceries\nWhat to buy on the next shop.\n\n- [ ] rice")
    ws.send("Add limes to my grocery list.")
    let end = Date().addingTimeInterval(180)
    while ws.busy && Date() < end { try await Task.sleep(for: .milliseconds(80)) }
    XCTAssertFalse(ws.busy)
    let raw = try ws.disk.read(root)
    let t = try XCTUnwrap(raw.turns.first)
    XCTAssertEqual(t.state, .complete, ws.error ?? "")
    XCTAssertTrue(t.reachedEcho)
    XCTAssertFalse(t.reply.isEmpty)
    XCTAssertNotNil(t.sticker)
    XCTAssertTrue(raw.files["groceries.md"]?.lowercased().contains("limes") == true)
    XCTAssertFalse(t.steps.isEmpty)
  }

  func testAStoppedTurnStillOpensWithAThoughtInTheHistory() {
    var turn = Exchange(stamp: "Wed 2026-12-16 9:00 PM", source: .keyboard, user: "hello")
    turn.reply = "Hi."
    XCTAssertTrue(turn.completedPrompt.hasSuffix("<|assistant|>" + Exchange.cutShortThought + "\n<|echo|>Hi."))
    turn.thought = "They said hello, so I'll greet them."
    XCTAssertTrue(turn.completedPrompt.hasSuffix("<|assistant|>They said hello, so I'll greet them.\n<|echo|>Hi."))
  }

}
