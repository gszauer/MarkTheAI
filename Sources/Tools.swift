import Foundation

struct NoteTools {
  var files: [String: String]
  var seen = [String: Set<Int>]()
  let now: Date
  private var missed = [String: Int]()  // How often each search found nothing since the request or the last edit.

  init(files: [String: String], now: Date) {
    self.files = files
    self.now = now
  }

  private static func makeBodies(_ names: [String], lines: [String]) throws -> [String: [String]] {
    if names.count == 1 { return [names[0]: lines] }
    let destinations = Set(names)
    var bodies = [String: [String]]()
    var current: String?
    for line in lines {
      if line.hasPrefix("# ") {
        let title = line.dropFirst(2).trimmingCharacters(in: .whitespaces).lowercased()
        let stem = title.hasSuffix(".md") ? String(title.dropLast(3)) : title
        let name = stem.split(whereSeparator: \.isWhitespace).joined(separator: "-") + ".md"
        guard destinations.contains(name), bodies[name] == nil else {
          throw MarkError("Use one matching # heading per file, or use a separate make call for each file.")
        }
        current = name
      }
      if let current {
        bodies[current, default: []].append(line)
      } else if !line.allSatisfy(\.isWhitespace) {
        throw MarkError("For text under several file names, start each file with its matching # heading or use a separate make call.")
      }
    }
    return bodies
  }

  // Carry forward visible line numbers only when the current Markdown still
  // matches what Mark saw. A manual edit between requests invalidates stale text.
  mutating func remember(_ steps: [ToolStep]) {
    for step in steps {
      let command = step.call.components(separatedBy: "\n")
      let args = (command.first ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
      guard let op = args.first, args.count >= 2 else { continue }
      var name = args[1]
      if op == "make" || op == "write" {
        let ok = step.result.hasPrefix(op == "make" ? "Made " + name + "." : "Wrote " + name + ".")
        guard ok else { continue }
        let names = Array(args.dropFirst())
        let body = ProtocolText.lines(command.dropFirst().joined(separator: "\n"))
        guard let bodies = try? Self.makeBodies(names, lines: body) else { continue }
        for name in names {
          guard let text = files[name] else { continue }
          let lines = ProtocolText.lines(text)
          seen[name] = []
          for (i, line) in (bodies[name] ?? []).enumerated() {
            if lines.indices.contains(i), lines[i] == line { seen[name, default: []].insert(i + 1) }
          }
        }
        continue
      }
      guard ["read", "search", "find", "append", "insert", "replace"].contains(op) else { continue }
      var lines = ProtocolText.lines(files[name] ?? "")
      for row in step.result.components(separatedBy: "\n") {
        if op == "search" || op == "find", let text = files[row] {
          name = row
          lines = ProtocolText.lines(text)
          continue
        }
        guard let split = row.firstIndex(of: ":"), let n = Int(row[..<split]), n > 0,
          n <= lines.count
        else { continue }
        var shown = row[row.index(after: split)...]
        if shown.first == " " { shown = shown.dropFirst() }
        if shown == ProtocolText.plain(lines[n - 1]) { seen[name, default: []].insert(n) }
      }
    }
  }

  mutating func run(_ raw: String, recordFileCall: (FileToolCall) -> Void = { _ in }) -> String {
    let previous = Set(files.keys), contents = files
    do {
      let result = try execute(raw, recordFileCall: recordFileCall)
      if files != contents { missed = [:] }
      return ProtocolText.plain(result)
        + (previous == Set(files.keys) ? "" : "\n" + ProtocolText.listing(files))
    } catch { return ProtocolText.plain(error.localizedDescription) }
  }
  private mutating func createFile(_ name: String, lines: [String]) throws -> FileToolCall {
    guard ProtocolText.valid(name) else {
      throw MarkError("File names use lowercase letters, digits and hyphens, and end in .md.")
    }
    guard files[name] == nil else { throw MarkError("\(name) already exists.") }
    let contents = lines.joined(separator: "\n")
    files[name] = contents
    seen[name] = Set(lines.indices.map { $0 + 1 })
    return FileToolCall(call: "make " + name + (lines.isEmpty ? "" : "\n" + contents),
                        result: "Made \(name).")
  }

  private static let searchStopWords = Set("a an and are as at by do does for from how i in is it my of on or the to what which with".split(separator: " ").map(String.init))

  private static func searchTerm(_ word: String) -> String {
    if word.count > 4 && word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
    if word.count > 3 && word.hasSuffix("s") && !["ss", "us", "is"].contains(where: word.hasSuffix) {
      return String(word.dropLast())
    }
    return word
  }

  private static func searchWords(_ text: String) -> [String] {
    text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }

  /// Lines whose meaning is closest to a phrase: the step after a search that found nothing. Answers exactly as
  /// the harness's `find` does.
  private mutating func find(_ rest: String) throws -> String {
    let phrase = rest.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !phrase.isEmpty else { throw MarkError("find needs a phrase, such as find what I pay each month for the flat.") }
    var books = [String: [String]]()
    for name in files.keys { books[name] = ProtocolText.lines(files[name] ?? "") }
    let hits = try Meaning.hits(books, phrase: phrase, embed: Meaning.Engine.shared.embed)
    guard !hits.isEmpty else {
      let key = "find\n" + phrase.lowercased(), times = missed[key, default: 0]
      missed[key] = times + 1
      let again = ["", " You already looked for that.", " You already looked for that. Reply to the user now."][min(times, 2)]
      return "Nothing close in meaning to \"\(phrase)\".\(again)"
    }
    var order = [String]()
    for hit in hits where !order.contains(hit.0) { order.append(hit.0) }
    var out = ["Lines close in meaning to \"\(phrase)\":"]
    for name in order {
      let lines = books[name] ?? []
      let numbers = hits.filter { $0.0 == name }.map(\.1).sorted()
      out.append(name)
      out += numbers.map { "\($0):" + (lines[$0 - 1].isEmpty ? "" : " " + lines[$0 - 1]) }
      seen[name, default: []].formUnion(numbers)
    }
    return out.joined(separator: "\n")
  }

  private mutating func search(_ rest: String) throws -> String {
    var names = files.keys.sorted()
    var query = rest
    let parts = rest.split(maxSplits: 2, whereSeparator: \.isWhitespace)
    if parts.first == "--in" {
      guard parts.count == 3 else { throw MarkError("Use search --in a.md,b.md TEXT.") }
      let selected = parts[1].split(separator: ",", omittingEmptySubsequences: false).map(String.init)
      for name in selected where files[name] == nil { throw MarkError("There is no file named \(name).") }
      names = Set(selected).sorted()
      query = String(parts[2])
    }
    guard !query.isEmpty else { throw MarkError("search needs some text to look for.") }
    let needle = query.lowercased()
    let books = names.map { (name: $0, lines: ProtocolText.lines(files[$0] ?? "")) }
    var hits = [(book: Int, line: Int)]()
    for (book, entry) in books.enumerated() {
      for (i, line) in entry.lines.enumerated() where line.lowercased().contains(needle) { hits.append((book, i)) }
    }
    let plural = needle.allSatisfy(\.isLetter) && Self.searchTerm(needle) != needle
    let words = Self.searchWords(needle)
    var related = false
    if (hits.isEmpty || (plural && !hits.contains { Self.searchWords(books[$0.book].lines[$0.line]).contains(needle) })),
       needle.allSatisfy({ $0.isLetter || $0.isWhitespace || "'’-".contains($0) }),
       words.count > 1 || plural {
      let terms = Set(words.filter { $0.count > 1 && !Self.searchStopWords.contains($0) }.map(Self.searchTerm))
      var matches = [(book: Int, line: Int)]()
      var best = 0
      for (book, entry) in books.enumerated() {
        for (i, line) in entry.lines.enumerated() {
          let score = terms.intersection(Self.searchWords(line).map(Self.searchTerm)).count
          if score > best { best = score; matches = [] }
          if score > 0 && score == best { matches.append((book, i)) }
        }
      }
      if !matches.isEmpty { hits = matches; related = true }
    }
    guard !hits.isEmpty else {
      let key = ([needle] + names).joined(separator: "\n"), times = missed[key, default: 0]
      missed[key] = times + 1
      let again = ["", " You already searched for that.",
                   " You already searched for that. Reply to the user now."][min(times, 2)]
      if names.count < files.count {
        let places = names.joined(separator: ", ")
        return "No matches for \"\(query)\" in \(places)." + again
      }
      return "No matches for \"\(query)\"." + again
    }
    var out = related ? ["Related word matches for \"\(query)\":"] : []
    let groups = Dictionary(grouping: hits.prefix(20), by: \.book)
    for book in groups.keys.sorted() {
      let (name, lines) = books[book]
      var indices = Set<Int>()
      for hit in groups[book] ?? [] { indices.formUnion(max(0, hit.line - 5)..<min(lines.count, hit.line + 6)) }
      // A gap of three lines or fewer is shown, so a short list is never cut in the middle.
      let found = indices.sorted()
      for (a, b) in zip(found, found.dropFirst()) where b - a <= 4 { indices.formUnion(a...b) }
      out.append(name)
      var last = -1
      for i in indices.sorted() {
        if last >= 0 && last + 1 < i { out.append("...") }
        out.append("\(i + 1):" + (lines[i].isEmpty ? "" : " " + lines[i]))
        seen[name, default: []].insert(i + 1)
        last = i
      }
    }
    if hits.count > 20 { out.append("Showing the first 20 of \(hits.count) matches.") }
    return out.joined(separator: "\n")
  }

  mutating private func execute(_ raw: String, recordFileCall: (FileToolCall) -> Void) throws -> String {
    let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
    let head = (parts.first ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
    let body = parts.count == 2 ? ProtocolText.lines(String(parts[1])) : []
    guard let tool = head.first else { throw MarkError("A call needs a tool name.") }
    let args = Array(head.dropFirst())
    let commandLine = (parts.first ?? "").trimmingCharacters(in: .whitespaces)
    let rest = commandLine.dropFirst(tool.count).trimmingCharacters(in: .whitespaces)
    if tool == "calc" {
      var calc = try Calculator(rest)
      return try calc.result()
    }
    if tool == "date" { return try MarkDates.run(args, now: now) }
    if tool == "find" { return try find(rest) }
    func numbered(_ n: Int, _ line: String) -> String { "\(n):" + (line.isEmpty ? "" : " " + line) }
    let badName = "File names use lowercase letters, digits and hyphens, and end in .md."
    if tool == "make" {
      guard !args.isEmpty else { throw MarkError("make needs at least one file name.") }
      if args.count == 1 { return try createFile(args[0], lines: body).result }
      var names = Set<String>()
      for name in args where !names.insert(name).inserted {
        throw MarkError("\(name) is listed twice.")
      }
      let bodies = try Self.makeBodies(args, lines: body)
      // Each child uses ordinary single-file semantics. Publish the edits and
      // their receipts together only after the last child succeeds.
      var staged = self
      let calls = try args.map { name in try staged.createFile(name, lines: bodies[name] ?? []) }
      self = staged
      calls.forEach(recordFileCall)
      return calls.map(\.result).joined(separator: "\n")
    }
    if tool == "search" { return try search(rest) }
    let counts = [
      "read": 1...2, "write": 1...1, "append": 1...1, "insert": 2...2,
      "replace": 2...2, "delete": 1...1, "rename": 2...2,
    ]
    guard let expected = counts[tool] else { throw MarkError("There is no tool named \(tool).") }
    guard expected.contains(args.count), let name = args.first else {
      throw MarkError("Invalid arguments for \(tool).")
    }
    guard let text = files[name] else { throw MarkError("There is no file named \(name).") }
    var lines = ProtocolText.lines(text)
    func bounds(_ s: String) throws -> (Int, Int) {
      let r = s.split(separator: "-", omittingEmptySubsequences: false)
      guard r.count == 2, let a = Int(r[0]), let b = Int(r[1]) else {
        throw MarkError("Write the lines as two numbers, such as 12-17.")
      }
      guard a <= b else {
        throw MarkError("The first line number cannot be larger than the second.")
      }
      return (a, b)
    }
    func absent(_ i: Int) -> MarkError {
      MarkError("\(name) has \(ProtocolText.count(lines.count)). There is no line \(i).")
    }
    switch tool {
    case "read":
      if lines.isEmpty && args.count == 1 { return "\(name) is empty." }
      let (first, end) = try args.count == 2 ? bounds(args[1]) : (1, lines.count)
      guard (1...max(1, lines.count)).contains(first), first <= lines.count else {
        throw absent(first)
      }
      let last = min(lines.count, end, first + 199)
      seen[name, default: []].formUnion(first...last)
      var result = (first...last).map { numbered($0, lines[$0 - 1]) }.joined(separator: "\n")
      if last < min(lines.count, end) {
        result += "\nShowing lines \(first) to \(last) of \(lines.count)."
      }
      return result
    case "delete":
      files[name] = nil
      seen[name] = nil
      return "Deleted \(name)."
    case "rename":
      let to = args[1]
      guard ProtocolText.valid(to) else { throw MarkError(badName) }
      guard files[to] == nil else { throw MarkError("\(to) already exists.") }
      files[to] = files.removeValue(forKey: name)
      seen[to] = seen.removeValue(forKey: name)
      return "Renamed \(name) to \(to)."
    case "write":
      files[name] = body.joined(separator: "\n")
      seen[name] = Set(body.indices.map { $0 + 1 })
      return "Wrote \(name). It now has \(ProtocolText.count(body.count))."
    default: break
    }
    var range = lines.count..<lines.count
    if tool == "insert" {
      guard let n = Int(args[1]), n >= 0 else {
        throw MarkError("Write the line as one number, such as 14.")
      }
      guard n <= lines.count else { throw absent(n) }
      guard n == 0 || seen[name, default: []].contains(n) else {
        throw MarkError("Read line \(n) of \(name) before inserting after it.")
      }
      range = n..<n
    } else if tool == "replace" {
      let (a, b) = try bounds(args[1])
      guard a >= 1 else { throw absent(a) }
      guard b <= lines.count else { throw absent(b) }
      guard (a...b).allSatisfy({ seen[name, default: []].contains($0) }) else {
        throw MarkError(
          a == b
            ? "Read line \(a) of \(name) before changing it."
            : "Read lines \(a)-\(b) of \(name) before changing them.")
      }
      range = (a - 1)..<b
    }
    guard !body.isEmpty || tool == "replace" else {
      throw MarkError("\(tool) needs text on the lines after the call.")
    }
    lines.replaceSubrange(range, with: body)
    files[name] = lines.joined(separator: "\n")
    seen[name] = Set(seen[name, default: []].filter { $0 <= range.lowerBound }).union(
      body.indices.map { range.lowerBound + $0 + 1 })
    if body.isEmpty {
      let span =
        range.count == 1
        ? "line \(range.lowerBound+1)" : "lines \(range.lowerBound+1)-\(range.upperBound)"
      return "Removed \(span) of \(name). It now has \(ProtocolText.count(lines.count))."
    }
    return body.enumerated().map { numbered(range.lowerBound + $0.offset + 1, $0.element) }.joined(
      separator: "\n")
  }
}
