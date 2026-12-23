import CoreML
import Accelerate
import Foundation

enum Resources {
  static func model(_ name: String) throws -> URL {
    guard let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Models")
    else {
      throw MarkError("The bundled model \(name) is missing.")
    }
    return url
  }
}

struct WordPieces {
  let vocab: [String: Int]
  init(url: URL) throws {
    let rows = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
    var dict = [String: Int]()
    for (i, token) in rows.enumerated() { dict[token] = i }
    vocab = dict
  }
  func ids(_ trace: String) -> [Int] {
    var words = [String]()
    var current = ""
    func flush() {
      if !current.isEmpty {
        words.append(current)
        current = ""
      }
    }
    func addText(_ substring: Substring) {
      let normalized = substring.lowercased().decomposedStringWithCanonicalMapping
      for c in normalized.unicodeScalars {
        let v = c.value
        if CharacterSet.nonBaseCharacters.contains(c) { continue }
        if CharacterSet.whitespacesAndNewlines.contains(c) {
          flush()
          continue
        }
        if CharacterSet.controlCharacters.contains(c) || v == 0xfffd { continue }
        let punctuation =
          (33...47).contains(v) || (58...64).contains(v) || (91...96).contains(v)
          || (123...126).contains(v) || CharacterSet.punctuationCharacters.contains(c)
        let ideograph =
          (0x3400...0x4dbf).contains(v) || (0x4e00...0x9fff).contains(v)
          || (0x20000...0x2fa1f).contains(v) || (0xf900...0xfaff).contains(v)
        if punctuation || ideograph {
          flush()
          words.append(String(c))
        } else {
          current.unicodeScalars.append(c)
        }
      }
      flush()
    }
    var cursor = trace.startIndex
    for match in trace.matches(of: /\[(?:UNK|PAD|CLS|SEP|MASK)\]/) {
      addText(trace[cursor..<match.range.lowerBound])
      words.append(String(trace[match.range]))
      cursor = match.range.upperBound
    }
    addText(trace[cursor...])
    var tokens = [(id: Int, word: Int)]()
    for (i, word) in words.enumerated() {
      let chars = Array(word)
      var start = 0
      var pieces = [Int]()
      if chars.count <= 100 {
        while start < chars.count {
          var end = chars.count
          var found = false
          while end > start {
            let sub = (start == 0 ? "" : "##") + String(chars[start..<end])
            if let id = vocab[sub] {
              pieces.append(id)
              start = end
              found = true
              break
            }
            end -= 1
          }
          if !found {
            pieces = []
            break
          }
        }
      }
      for id in pieces.isEmpty ? [100] : pieces { tokens.append((id, i)) }
    }
    if tokens.count <= 510 { return [101] + tokens.map(\.id) + [102] }
    var left = 254
    var right = tokens.count - 255
    while left > 0 && tokens[left - 1].word == tokens[254].word { left -= 1 }
    while right < tokens.count && tokens[right].word == tokens[tokens.count - 256].word {
      right += 1
    }
    return [101] + tokens[..<left].map(\.id) + [102] + tokens[right...].map(\.id) + [102]
  }
}

actor StickerEngine {
  static let shared = StickerEngine()
  private var model: MLModel?
  private var tokenizer: WordPieces?
  func classify(_ trace: String) throws -> Int {
    if model == nil {
      let conf = MLModelConfiguration()
      #if targetEnvironment(simulator)
        conf.computeUnits = .cpuOnly
      #else
        conf.computeUnits = .all
      #endif
      model = try MLModel(contentsOf: Resources.model("Stickers.mlmodelc"), configuration: conf)
    }
    if tokenizer == nil { tokenizer = try WordPieces(url: Resources.model("vocab.txt")) }
    let values = tokenizer!.ids(trace)
    let ids = try MLMultiArray(shape: [1, 512], dataType: .int32)
    let mask = try MLMultiArray(shape: [1, 512], dataType: .int32)
    let ip = ids.dataPointer.assumingMemoryBound(to: Int32.self)
    let mp = mask.dataPointer.assumingMemoryBound(to: Int32.self)
    for i in 0..<512 {
      ip[i] = i < values.count ? Int32(values[i]) : 0
      mp[i] = i < values.count ? 1 : 0
    }
    let features = try MLDictionaryFeatureProvider(dictionary: ["ids": ids, "mask": mask])
    guard
      let logits = try model?.prediction(from: features).featureValue(for: "logits")?
        .multiArrayValue, logits.count == 33
    else { throw MarkError("The sticker classifier returned no scores.") }
    return (0..<33).max { logits[$0].doubleValue < logits[$1].doubleValue } ?? 0
  }
}

// Xcode scheme environment overrides for device experiments.
struct MarkSampling: Codable, Equatable {
  var temperature: Float
  let topP: Float, repeatPenalty: Float
  let topK: Int32, seed: UInt32

  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    func number(_ key: String, _ fallback: Float, valid: (Float) -> Bool) -> Float {
      guard let raw = environment[key], let n = Float(raw), n.isFinite, valid(n) else { return fallback }
      return n
    }
    temperature = number("MARK_TEMPERATURE", 0) { $0 >= 0 }
    topP = number("MARK_TOP_P", 0.95) { $0 > 0 && $0 <= 1 }
    repeatPenalty = number("MARK_REPEAT_PENALTY", 1) { $0 > 0 }
    topK = environment["MARK_TOP_K"].flatMap(Int32.init).flatMap { $0 > 0 ? $0 : nil } ?? 40
    seed = environment["MARK_SEED"].flatMap(UInt32.init) ?? 42
  }
}

struct GenerationSettings: Codable, Equatable {
  static let defaultHistory = 10
  static let defaultToolCallLimit = 20
  let previousTurns: Int
  let toolCallLimit: Int
  let sampling: MarkSampling

  init(preferences: AppPreferences) {
    #if DEBUG
    var sampling = MarkSampling()
    let debug = preferences.debug
    let temperature = Float(debug.temperature)
    if debug.enabled, temperature.isFinite, temperature >= 0 { sampling.temperature = temperature }
    previousTurns = debug.enabled && debug.turns >= 0 ? debug.turns : Self.defaultHistory
    toolCallLimit = debug.enabled && debug.toolCallLimit >= 0 ? debug.toolCallLimit : Self.defaultToolCallLimit
    self.sampling = sampling
    #else
    previousTurns = Self.defaultHistory
    toolCallLimit = Self.defaultToolCallLimit
    sampling = MarkSampling()
    #endif
  }

  init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    previousTurns = try values.decode(Int.self, forKey: .previousTurns)
    sampling = try values.decode(MarkSampling.self, forKey: .sampling)
    // Older conversation.jsonl entries used a fixed limit of 20.
    toolCallLimit = try values.decodeIfPresent(Int.self, forKey: .toolCallLimit) ?? Self.defaultToolCallLimit
  }
}

struct ToolCallStream {
  enum Signal: Equatable { case more, repeatedBody, batchMake(String) }
  private static let copies = 4
  private static let maxBlockLines = 32
  private var line = Data()
  private var bodyIsWritable: Bool?
  private var recent = [String]()
  var inFileBody: Bool { bodyIsWritable == true }

  mutating func append(_ bytes: Data) -> Signal {
    guard bodyIsWritable != false else { return .more }
    for byte in bytes {
      if byte == 10 {
        let signal = finishLine()
        if signal != .more { return signal }
      } else {
        line.append(byte)
        if inFileBody && repeatingSuffix() { return .repeatedBody }
      }
    }
    return .more
  }

  // Catch a loop before its first newline, even across decoder chunks. Compare
  // only complete UTF-8 patterns. Leave room for Markdown rules and alignment.
  private func repeatingSuffix() -> Bool {
    guard line.count >= 32, let last = line.last, last < 128 else { return false }
    return line.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> Bool in
      let end = bytes.count
      for width in 1...12 where bytes[end - width - 1] == last {
        let start = end - max(32, 5 * width)
        guard start >= 0, bytes[end - width] & 0xc0 != 0x80 else { continue }
        let pattern = bytes[(end - width)..<end]
        if pattern.contains(124) || pattern.allSatisfy({ $0 == 32 || $0 == 9 }) { continue }
        if pattern.allSatisfy({ $0 == last }) && (last == 45 || last == 42 || last == 95) {
          if end < 128 || !bytes[(end - 128)..<end].allSatisfy({ $0 == last }) { continue }
        }
        if bytes[start..<(end - width)].elementsEqual(bytes[(start + width)..<end]) {
          return true
        }
      }
      return false
    }
  }

  // Also called on the last line when the model emits a turn delimiter.
  mutating func finishLine() -> Signal {
    let text = String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    line.removeAll(keepingCapacity: true)
    if bodyIsWritable == nil {
      let words = text.split(whereSeparator: \.isWhitespace)
      guard let verb = words.first else { return .more }
      if verb == "make", words.count > 2, words.dropFirst().allSatisfy({ ProtocolText.valid(String($0)) }) {
        return .batchMake(text)
      }
      bodyIsWritable = ["make", "write", "append", "insert", "replace"].contains(String(verb))
      return .more
    }
    guard inFileBody, !text.isEmpty else { return .more }
    recent.append(text)
    if recent.count > Self.maxBlockLines * Self.copies { recent.removeFirst() }
    let largest = min(Self.maxBlockLines, recent.count / Self.copies)
    guard largest > 0 else { return .more }
    for width in 1...largest {
      let start = recent.count - Self.copies * width
      if recent[(start + width)...].elementsEqual(recent[start..<(recent.count - width)]) {
        return .repeatedBody
      }
    }
    return .more
  }
}

struct FailedToolCall: LocalizedError {
  let step: ToolStep
  let notice: String
  var errorDescription: String? { step.result }
}

enum ModelEvent {
  case preparing(Progress)
  #if DEBUG
    case debugPrompt(String)
  #endif
  case thought(String)
  case beganCall(thought: String)
  case callDraft(String)
  case runningTool(String)
  case tool(ToolStep, [String: String])
  case echo(String)
  case reply(String)
}
actor MarkEngine {
  static let shared = MarkEngine()
  static let context = 16384
  private var decoder: MarkDecoder?
  func prepare(progress: Progress? = nil) throws {
    if decoder != nil { return }
    decoder = MarkDecoder(
      path: try Resources.model("Mark-1.6B-Q8.gguf").path, context: Int32(Self.context),
      progress: progress)
    if decoder == nil { throw MarkError("Mark-1.6B could not load.") }
  }
  func generate(
    previous: [Exchange], current: Exchange, files: [String: String], limit: Int,
    toolCallLimit: Int = GenerationSettings.defaultToolCallLimit,
    sampling: MarkSampling = MarkSampling(),
    event: @Sendable (ModelEvent, Int) async throws -> Void
  ) async throws {
    try prepare()
    guard let decoder else { throw MarkError("Mark is unavailable.") }
    decoder.configureSampling(sampling.temperature, topK: sampling.topK, topP: sampling.topP,
                              repeatPenalty: sampling.repeatPenalty, seed: sampling.seed)
    let header = ProtocolText.listing(files)
    var tools = NoteTools(files: files, now: current.started)
    var turn = current
    var generatedTokens = 0
    while true {
      try Task.checkCancellation()
      let promptProgress = Progress(totalUnitCount: 0)
      let prompt = try ProtocolText.prompt(
        header: header, previous: previous, current: turn, limit: limit
      ) {
        decoder.tokenCount($0) <= Self.context - 4096
      }
      #if DEBUG
        try await event(.debugPrompt(prompt), generatedTokens)
      #endif
      try await event(.preparing(promptProgress), generatedTokens)
      if turn.steps.isEmpty {
        for exchange in previous where prompt.contains(exchange.completedPrompt) {
          tools.remember(exchange.steps)
        }
      }
      let ready = decoder.start(prompt, progress: promptProgress)
      try Task.checkCancellation()
      guard ready else { throw MarkError("Mark could not read this conversation.") }
      enum Output { case thought, call, reply }
      var mode = Output.thought
      var thinking = ""
      var raw = Data()
      var stream = ToolCallStream()
      func failedCall(_ reason: String, repeating: Bool = false) -> FailedToolCall {
        let step = ToolStep(thought: thinking, call: String(decoding: raw, as: UTF8.self),
                            result: "Error: " + reason)
        let notice = repeating
          ? "I started repeating myself while writing my last tool call, so I stopped before applying it."
          : "I ran into a problem with my last tool call and stopped before applying it."
        return FailedToolCall(step: step, notice: notice)
      }
      let repetitionError = "Repeated text within a line or repeated the same lines. This call was not executed."
      var lastUpdate = Date.distantPast
      var terminated = false
      try await event(.thought(""), generatedTokens)
      // Every turn opens with a thought. If Mark would open this one straight with a tag (a call or a reply), the tags are
      // held back for its first ThoughtLead.tokens tokens, and then he writes on freely: the harness does the same
      // (mark/adapters/mark_native.py), so the app and the scores agree.
      var leadLeft = 0
      var leadChecked = false
      decoding: for _ in 0..<4096 {
        try Task.checkCancellation()
        if mode == .thought && !leadChecked
          && String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
          let next = decoder.peekToken()
          if next == 100350 || next == 100351 { leadLeft = ThoughtLead.tokens; leadChecked = true }
          else if next >= 0
            && !String(decoding: decoder.bytes(for: next), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          { leadChecked = true }      // newlines before the first word do not count as the start yet
        }
        let avoid = leadLeft > 0
        if avoid { leadLeft -= 1 }
        let token = decoder.nextToken(sampleBody: mode == .call && stream.inFileBody, avoidingTags: avoid)
        if token == -2 {
          if mode == .call { throw failedCall("The decoder could not finish the tool call.") }
          throw MarkError("Mark ran out of working context.")
        }
        if token >= 0 { generatedTokens += 1 }
        if token == -1 || (100347...100349).contains(token) {
          terminated = true
          break
        }
        if token == 100350 || token == 100351 {
          if mode == .call { throw failedCall("Unexpected delimiter inside a tool call.") }
          guard mode == .thought else { throw MarkError("Mark produced an incomplete tool or reply.") }
          thinking = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .newlines)
          raw.removeAll(keepingCapacity: true)
          lastUpdate = .distantPast
          mode = token == 100350 ? .call : .reply
          if mode == .reply {
            turn.thought = thinking
            try await event(.echo(turn.trace), generatedTokens)
          } else {
            try await event(.beganCall(thought: thinking), generatedTokens)
          }
        } else {
          let bytes = decoder.bytes(for: token)
          raw.append(bytes)
          if mode == .call {
            switch stream.append(bytes) {
            case .more: break
            case .repeatedBody: throw failedCall(repetitionError, repeating: true)
            case .batchMake(let header):
              // Dispatch as soon as the names are known. The next inference sees
              // the actual tool result and can fill each file independently.
              raw = Data(header.utf8)
              terminated = true
              break decoding
            }
          }
          if Date().timeIntervalSince(lastUpdate) > 0.075,
            let s = String(data: raw, encoding: .utf8)
          {
            switch mode {
            case .thought: try await event(.thought(s), generatedTokens)
            case .call: try await event(.callDraft(s), generatedTokens)
            case .reply: try await event(.reply(s.trimmingCharacters(in: .newlines)), generatedTokens)
            }
            lastUpdate = Date()
          }
        }
      }
      if mode == .call && stream.finishLine() == .repeatedBody {
        throw failedCall(repetitionError, repeating: true)
      }
      guard terminated else {
        if mode == .call { throw failedCall("The tool call reached its output limit.") }
        throw MarkError("Mark reached the output limit before completing the turn.")
      }
      let content = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .newlines)
      if mode == .reply {
        try await event(.reply(content), generatedTokens)
        return
      }
      if mode == .call && content.isEmpty { throw failedCall("Empty tool call.") }
      guard mode == .call else {
        throw MarkError("Mark ended the turn before emitting a reply.")
      }
      guard turn.steps.count < toolCallLimit else {
        throw failedCall("Mark reached its limit of \(toolCallLimit) tool \(toolCallLimit == 1 ? "call" : "calls") for this message.")
      }
      try await event(.runningTool(content), generatedTokens)
      try Task.checkCancellation()
      var fileCalls = [FileToolCall]()
      var result = tools.run(content) { fileCalls.append($0) }
      if !fileCalls.isEmpty {
        result += "\nFor any requested contents, use one write FILE call per file."
      }
      if turn.steps.count + 1 == toolCallLimit {
        result += "\nThat was the last call allowed for this message. Reply to the user now."
      }
      let step = ToolStep(thought: thinking, call: content, result: result,
                          fileCalls: fileCalls.isEmpty ? nil : fileCalls)
      turn.steps.append(step)
      turn.thought = ""
      try await event(.tool(step, tools.files), generatedTokens)
    }
  }
}

actor SpeechEngine {
  static let shared = SpeechEngine()
  private var decoder: WhisperDecoder?
  func prepare() throws {
    guard decoder == nil else { return }
    guard let loaded = WhisperDecoder(path: try Resources.model("whisper-small.en-q8.bin").path) else {
      throw MarkError("Whisper small.en could not load.")
    }
    decoder = loaded
  }
  func transcribeWindow(_ window: ArraySlice<Float>, overlap: Int, prefix: String, draft: Bool,
                        onPartial: @escaping @Sendable (String) -> Void) throws -> String? {
    var first: Int?, last: Int?
    for start in stride(from: window.startIndex, to: window.endIndex, by: 800) {
      let frame = window[start..<min(start + 800, window.endIndex)]
      if vDSP.rootMeanSquare(frame) > 0.009 {
        if first == nil { first = start }
        last = start
      }
    }
    guard let first, let last, last + 800 > window.startIndex + overlap else { return nil }
    let speech = window[max(window.startIndex, first - 4000)..<min(window.endIndex, last + 4800)]
    let raw = try transcribe(Array(speech), draft: draft) { partial in
      onPartial(TranscriptJoin.stitch(prefix, TranscriptJoin.clean(partial)))
    }
    let words = TranscriptJoin.clean(raw)
    return words.isEmpty ? nil : TranscriptJoin.stitch(prefix, words)
  }
  func transcribe(_ audio: [Float], draft: Bool = false,
                  onPartial: (@Sendable (String) -> Void)? = nil) throws -> String {
    guard audio.count >= 1600 else { return "" }
    try prepare()
    guard
      let text = audio.withUnsafeBufferPointer({ buf in
        decoder?.transcribe(buf.baseAddress!, length: Int32(buf.count), draft: draft, onPartial: onPartial)
      })
    else { throw MarkError("Whisper could not transcribe this recording.") }
    return text
  }
}

/// How many tokens a turn that would skip its thought is made to think for before it may call or reply.
enum ThoughtLead {
  static let tokens = 12
}
