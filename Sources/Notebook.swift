#if DEBUG
import CryptoKit
#endif
import Darwin
import Foundation

struct MarkError: LocalizedError {
  var errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

struct ToolStep: Codable, Equatable, Identifiable {
  var id = UUID()
  var thought: String
  var thoughtSeconds: TimeInterval?
  var call: String
  var result: String
  var fileCalls: [FileToolCall]?
}

struct FileToolCall: Codable, Equatable {
  let call: String
  let result: String
}

// A separate journal record for a message authored by the app in Mark's voice.
// Only Exchange values can be passed to the prompt builder or sticker classifier.
struct AppAssistantMessage: Codable, Equatable, Identifiable {
  enum Kind: String, Codable { case appAssistantMessage }
  var kind = Kind.appAssistantMessage
  var id = UUID()
  let afterTurn: UUID
  var date = AppClock.shared.now()
  let text: String
}

struct Exchange: Codable, Identifiable, Equatable {
  enum State: String, Codable { case generating, complete, stopped, failed }
  enum Source: String, Codable { case keyboard, voice }
  var id = UUID()
  var started = AppClock.shared.now()
  var finished: Date?
  var stamp: String
  var source: Source
  var user: String
  var steps = [ToolStep]()
  var thought = ""
  var thoughtSeconds: TimeInterval?
  var pendingCall: String?
  var reply = ""
  var sticker: Int?
  var state: State = .generating
  var reachedEcho = false
  var failure: String?
  var generation: GenerationSettings?

  mutating func finishTool(_ step: ToolStep) {
    var completed = step
    completed.thoughtSeconds = thoughtSeconds
    steps.append(completed)
    thought = ""
    thoughtSeconds = nil
    pendingCall = nil
  }

  var trace: String {
    (steps.map {
      $0.thought + "\n<|call|>" + $0.call + "\n<|harness|>" + $0.result + "\n<|assistant|>"
    }.joined() + thought)
  }
  var prompt: String {
    "<|user|>" + stamp + "\n" + ProtocolText.plain(user) + "\n<|assistant|>" + trace
  }
  /// The thought a turn gets in the history when it was stopped before Mark wrote one: every assistant turn of Mark's
  /// training opens with a thought, so none he reads later should lack one. The harness uses the same sentence.
  static let cutShortThought = "I'll stop here and reply."
  var completedPrompt: String {
    (thought.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? prompt + Self.cutShortThought : prompt) + "\n<|echo|>" + reply
  }
}

struct NoteStyle: Codable, Equatable {
  var modified = AppClock.shared.now()
  var pinned = false
  var color = 0
  var sticker = 1
  var pendingCoverTurn: UUID?

  static func forFile(_ name: String, createdBy turn: UUID? = nil) -> NoteStyle {
    // A stable palette choice also works when importing Markdown without cover metadata.
    let hash = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    return NoteStyle(color: Int(hash % UInt32(Palette.shells.count)), pendingCoverTurn: turn)
  }
}
struct Notebook {
  var turns = [Exchange]()
  var files = [String: String]()
  var styles = [String: NoteStyle]()
  var appMessages = [UUID: AppAssistantMessage]()
  #if DEBUG
    struct Replay {
      let turn: UUID
      let files: [String: String]
      var prompt: String?
    }
    var replay: Replay?
  #endif

  mutating func classify(turn index: Int, as label: Int) {
    let id = turns[index].id
    turns[index].sticker = label
    for name in Array(styles.keys) where styles[name]?.pendingCoverTurn == id {
      styles[name]?.sticker = label == 0 ? 1 : label
      styles[name]?.pendingCoverTurn = nil
    }
  }
}
enum ProtocolText {
  static let tags = ["user", "assistant", "harness", "echo", "call"]
  static func plain(_ s: String) -> String {
    tags.reduce(s) { $0.replacingOccurrences(of: "<|\($1)|>", with: "<| \($1) |>") }
  }
  static func lines(_ text: String) -> [String] {
    guard !text.isEmpty else { return [] }
    return (text.hasSuffix("\n") ? String(text.dropLast()) : text).components(separatedBy: "\n")
  }
  static func valid(_ name: String) -> Bool {
    name.utf8.count <= 255
      && name.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*\.md\z"#, options: .regularExpression) != nil
  }
  static func count(_ n: Int) -> String { "\(n) line" + (n == 1 ? "" : "s") }
  // Long reads can push a companion table's header out of the conversation.
  // Only summarize simple single-table notes. Never copy data rows into the listing.
  private static func tableColumns(_ lines: [String]) -> String? {
    guard lines.count >= 5, lines[0].hasPrefix("# "),
          !lines[1].trimmingCharacters(in: .whitespaces).isEmpty,
          lines[2].trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    func cells(_ line: String) -> [String] {
      guard line.hasPrefix("|"), line.hasSuffix("|") else { return [] }
      return line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespaces) }
    }
    let columns = cells(lines[3]), rule = cells(lines[4])
    guard (2...8).contains(columns.count), rule.count == columns.count,
          rule.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }),
          columns.allSatisfy({ $0.range(of: #"^[a-zA-Z][a-zA-Z0-9 /()_%-]{0,29}$"#, options: .regularExpression) != nil })
    else { return nil }
    var ended = false
    for line in lines.dropFirst(5) {
      if line.trimmingCharacters(in: .whitespaces).isEmpty { ended = true; continue }
      guard !ended, line.hasPrefix("|"), line.hasSuffix("|"),
            line.utf8.count(where: { $0 == 124 }) == columns.count + 1 else { return nil }
    }
    return " Columns: " + columns.joined(separator: ", ") + "."
  }

  static func listing(_ files: [String: String]) -> String {
    var remaining = 512
    let rows = files.keys.sorted().map { name in
      let lines = lines(files[name] ?? "")
      var row = "\(name) (\(count(lines.count)))"
      if let first = lines.first, first.hasPrefix("# ") {
        let title = String(first.dropFirst(2)).trimmingCharacters(in: .whitespaces)
          .replacingOccurrences(of: #"\.+$"#, with: "", options: .regularExpression)
        if !title.isEmpty {
          row += ": " + title + "."
          if lines.count > 1 && !lines[1].isEmpty {
            row += " " + lines[1].trimmingCharacters(in: .whitespaces)
          }
          if remaining > 0, let hint = tableColumns(lines), hint.utf8.count <= remaining {
            row += hint
            remaining -= hint.utf8.count
          }
        }
      }
      return row
    }
    return rows.isEmpty ? "Files: none" : plain("Files:\n" + rows.joined(separator: "\n"))
  }
  static func prompt(
    header: String, previous: [Exchange], current: Exchange, limit: Int,
    fits: (String) -> Bool
  ) throws -> String {
    var history = Array(previous.filter { $0.state == .complete }.suffix(max(0, limit)))
    while true {
      let text = (["<|harness|>" + header] + history.map(\.completedPrompt) + [current.prompt])
        .joined(separator: "\n")
      if fits(text) { return text }
      guard !history.isEmpty else {
        throw MarkError("This request and its files exceed Mark’s context window.")
      }
      history.removeFirst()
    }
  }
}

private func rewindFolder(beside root: URL) -> URL {
  root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + " Rewind", isDirectory: true)
}

#if DEBUG
/// Every note as it was just before each message, so an edited message can go back to that point.
/// This sits beside the notebook. Exports and bug reports carry only the live notes.
struct RewindStore {
  let folder: URL
  private let fm = FileManager.default
  private struct Point: Codable {
    var notes: [String: String]  // Filename to the hash of its text, so unchanged notes are stored once.
    var styles: [String: NoteStyle]
  }
  init(beside root: URL) {
    folder = rewindFolder(beside: root)
  }
  private func point(_ turn: UUID) -> URL { folder.appendingPathComponent(turn.uuidString + ".json") }
  private func note(_ hash: String) -> URL { folder.appendingPathComponent(hash + ".md") }
  func has(_ turn: UUID) -> Bool { fm.fileExists(atPath: point(turn).path) }
  func save(_ turn: UUID, files: [String: String], styles: [String: NoteStyle]) throws {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let notes = try files.mapValues { text in
      let data = Data(text.utf8)
      let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
      if !fm.fileExists(atPath: note(hash).path) { try data.write(to: note(hash), options: .atomic) }
      return hash
    }
    try JSONEncoder().encode(Point(notes: notes, styles: styles)).write(to: point(turn), options: .atomic)
  }
  func load(_ turn: UUID) throws -> (files: [String: String], styles: [String: NoteStyle]) {
    let saved = try JSONDecoder().decode(Point.self, from: Data(contentsOf: point(turn)))
    return (try saved.notes.mapValues { try String(contentsOf: note($0), encoding: .utf8) }, saved.styles)
  }
  func clear() { try? fm.removeItem(at: folder) }
}
#endif

struct NotebookDisk {
  let root: URL
  private let fm = FileManager.default

  #if !DEBUG
    /// Clean up a previous build on this installation. Never inspect an import or an export.
    func removeLegacyReplayData() throws {
      let folder = rewindFolder(beside: root)
      if fm.fileExists(atPath: folder.path) { try fm.removeItem(at: folder) }
      guard fm.fileExists(atPath: root.path) else { return }
      let prefix = ".before-"
      for name in try fm.contentsOfDirectory(atPath: root.path) {
        let snapshot = name.hasPrefix(prefix) && UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
        if name == ".last-prompt" || snapshot {
          try fm.removeItem(at: root.appendingPathComponent(name))
        }
      }
    }
  #endif

  private struct Metadata: Codable {
    var format = "mark-ios-1"
    var notes: [String: NoteStyle]
  }
  private func encoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return e
  }
  func read(_ folder: URL) throws -> Notebook {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let entries = try fm.contentsOfDirectory(
      at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
      options: [.skipsHiddenFiles])
    var book = Notebook()
    var found = false
    var seen = Set<UUID>()
    var gotMeta = false
    for url in entries {
      let flags = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard flags.isRegularFile == true, flags.isSymbolicLink != true else {
        throw MarkError("Unexpected item in the notebook: " + url.lastPathComponent)
      }
      let name = url.lastPathComponent
      if name == "conversation.jsonl" {
        found = true
        let raw = try String(contentsOf: url, encoding: .utf8)
        for (index, line) in raw.split(separator: "\n").enumerated() {
          let data = Data(line.utf8)
          if let meta = try? decoder.decode(Metadata.self, from: data) {
            guard meta.format == "mark-ios-1", !gotMeta, index == 0,
              meta.notes.allSatisfy({
                ProtocolText.valid($0.key) && (0..<6).contains($0.value.color)
                  && (1...32).contains($0.value.sticker)
              })
            else { throw MarkError("Invalid notebook metadata.") }
            book.styles = meta.notes
            gotMeta = true
          } else if let notice = try? decoder.decode(AppAssistantMessage.self, from: data) {
            guard book.turns.last?.id == notice.afterTurn, book.appMessages[notice.afterTurn] == nil,
              seen.insert(notice.id).inserted
            else { throw MarkError("Invalid app message on line \(index+1).") }
            book.appMessages[notice.afterTurn] = notice
          } else {
            var turn = try decoder.decode(Exchange.self, from: data)
            guard seen.insert(turn.id).inserted, turn.sticker.map({ (0...32).contains($0) }) ?? true
            else { throw MarkError("Invalid chat record on line \(index+1).") }
            if turn.state == .generating { turn.state = .stopped }
            book.turns.append(turn)
          }
        }
      } else {
        guard ProtocolText.valid(name) else {
          throw MarkError("Unsupported notebook file: " + name)
        }
        book.files[name] = try String(contentsOf: url, encoding: .utf8)
      }
    }
    guard found else {
      throw MarkError("Choose the folder containing conversation.jsonl and the Markdown notes.")
    }
    book.styles = book.styles.filter { book.files[$0.key] != nil }
    for name in book.files.keys where book.styles[name] == nil {
      // A Markdown file without Mark metadata starts with the import time.
      book.styles[name] = .forFile(name)
    }
    #if DEBUG
      if folder.standardizedFileURL == root.standardizedFileURL, let id = book.turns.last?.id,
         let data = try? Data(contentsOf: root.appendingPathComponent(".before-" + id.uuidString)),
         let files = try? decoder.decode([String: String].self, from: data) {
        book.replay = Notebook.Replay(turn: id, files: files, prompt: try? String(
          contentsOf: root.appendingPathComponent(".last-prompt"), encoding: .utf8))
      }
    #endif
    return book
  }
  func journal(_ book: Notebook) throws -> Data {
    let enc = encoder()
    var journal = try enc.encode(Metadata(notes: book.styles))
    journal.append(10)
    for turn in book.turns {
      journal.append(try enc.encode(turn))
      journal.append(10)
      if let notice = book.appMessages[turn.id] {
        journal.append(try enc.encode(notice))
        journal.append(10)
      }
    }
    return journal
  }
  func write(_ book: Notebook, at folder: URL, reusing old: [String: String] = [:]) throws {
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    try journal(book).write(to: folder.appendingPathComponent("conversation.jsonl"), options: .atomic)
    for (name, text) in book.files {
      guard ProtocolText.valid(name) else { throw MarkError("Invalid Markdown filename.") }
      let destination = folder.appendingPathComponent(name)
      if old[name] == text,
        (try? fm.linkItem(at: root.appendingPathComponent(name), to: destination)) != nil
      {
        continue
      }
      try text.write(to: destination, atomically: true, encoding: .utf8)
    }
  }
  func save(_ book: Notebook, reusing old: [String: String] = [:]) throws {
    let staging = root.deletingLastPathComponent().appendingPathComponent(
      ".stage-" + UUID().uuidString)
    defer { try? fm.removeItem(at: staging) }
    try write(book, at: staging, reusing: old)
    #if DEBUG
      if let replay = book.replay, replay.turn == book.turns.last?.id {
        let name = ".before-" + replay.turn.uuidString
        let destination = staging.appendingPathComponent(name)
        if (try? fm.linkItem(at: root.appendingPathComponent(name), to: destination)) == nil {
          try encoder().encode(replay.files).write(to: destination)
        }
        try replay.prompt?.write(to: staging.appendingPathComponent(".last-prompt"), atomically: true, encoding: .utf8)
      }
    #endif
    if fm.fileExists(atPath: root.path) {
      guard renamex_np(staging.path, root.path, UInt32(RENAME_SWAP)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    } else {
      try fm.moveItem(at: staging, to: root)
    }
  }
  func replacing(with url: URL) throws -> Notebook {
    let book = try read(url)
    try save(book)
    return book
  }
}
