import CoreML
import Foundation

/// The meaning search behind the `find` tool. It reads and answers exactly as `mark/harness/meaning.py` does:
/// every non-empty line is embedded with the file's title and the heading or table columns above it, the phrase
/// is embedded as it is, and lines at or above `cutoff` are kept, closest first, at most `top` of them. The model
/// is IBM's Granite embedding model (English, 30M), converted to Core ML at the revision the harness pins.
enum Meaning {
  static let cutoff = 0.66
  static let top = 5
  static let maxTokens = 128

  private static let ruler = try! NSRegularExpression(pattern: #"^\s*\|?\s*:?-{2,}"#)
  private static let bullet = try! NSRegularExpression(pattern: #"^\s*(?:[-*•]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+)"#)

  private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
    re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
  }
  private static func cells(_ line: String) -> [String] {
    line.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "|"))
      .split(separator: "|", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  /// (line number, the text embedded for it) for every non-empty line that is not a table ruler.
  static func passages(_ lines: [String], name: String) -> [(Int, String)] {
    var title = name.hasSuffix(".md") ? String(name.dropLast(3)) : name
    if let first = lines.first, first.hasPrefix("# ") {
      title = String(first.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    var heading = "", columns = "", out = [(Int, String)]()
    for (k, raw) in lines.enumerated() {
      let i = k + 1
      let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if line.isEmpty || matches(ruler, line) { continue }
      if line.hasPrefix("#") {
        let text = String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespacesAndNewlines)
        if i > 1 { heading = text; columns = "" }
        out.append((i, i > 1 ? "\(title). \(text)" : text))
        continue
      }
      let content: String, context: String
      if line.hasPrefix("|") && line.hasSuffix("|") && line.count > 1 {
        let next = i < lines.count ? lines[i].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if matches(ruler, next) {
          columns = cells(line).filter { !$0.isEmpty }.joined(separator: ", ")
          out.append((i, "\(title). \(columns)"))
          continue
        }
        content = cells(line).filter { !$0.isEmpty }.joined(separator: ", ")
        context = columns
      } else {
        let range = NSRange(line.startIndex..., in: line)
        content = bullet.stringByReplacingMatches(in: line, range: range, withTemplate: "")
        context = heading
      }
      out.append((i, [title, context, content].filter { !$0.isEmpty }.joined(separator: ". ")))
    }
    return out
  }

  /// The closest lines at or above the cutoff: (file, line number, similarity), closest first.
  static func hits(_ files: [String: [String]], phrase: String, embed: ([String]) throws -> [[Float]],
                   cutoff: Double = Meaning.cutoff, top: Int = Meaning.top) rethrows -> [(String, Int, Double)] {
    let units = files.keys.sorted().flatMap { name in passages(files[name] ?? [], name: name).map { (name, $0.0, $0.1) } }
    let query = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !units.isEmpty, !query.isEmpty else { return [] }
    let vectors = try embed([query] + units.map(\.2))
    let q = vectors[0]
    var scored = [(String, Int, Double)]()
    for (unit, v) in zip(units, vectors.dropFirst()) {
      let s = (Double(zip(q, v).reduce(Float(0)) { $0 + $1.0 * $1.1 }) * 1_000_000).rounded() / 1_000_000
      if s >= cutoff { scored.append((unit.0, unit.1, s)) }
    }
    scored.sort { a, b in a.2 != b.2 ? a.2 > b.2 : (a.0 != b.0 ? a.0 < b.0 : a.1 < b.1) }
    return Array(scored.prefix(top))
  }

  /// The Granite model through Core ML, with a cache of embeddings by text.
  final class Engine: @unchecked Sendable {
    /// The model's output as floats, read by its real element type (half precision on the Neural Engine).
    static func floats(_ a: MLMultiArray) -> [Float] {
      switch a.dataType {
      case .float16:
        return a.withUnsafeBufferPointer(ofType: Float16.self) { $0.map { Float($0) } }
      case .float32:
        return a.withUnsafeBufferPointer(ofType: Float.self) { Array($0) }
      case .double:
        return a.withUnsafeBufferPointer(ofType: Double.self) { $0.map { Float($0) } }
      default:
        return (0..<a.count).map { Float(truncating: a[$0]) }
      }
    }

    static let shared = Engine()
    private let lock = NSLock()
    private var model: MLModel?
    private var tokenizer: GraniteTokenizer?
    private var cache = [String: [Float]]()

    func embed(_ texts: [String]) throws -> [[Float]] {
      lock.lock()
      defer { lock.unlock() }
      if model == nil {
        guard let url = Bundle.main.url(forResource: "Meaning", withExtension: "mlmodelc", subdirectory: "Models"),
              let vocab = Bundle.main.url(forResource: "granite-vocab", withExtension: "json", subdirectory: "Models"),
              let merges = Bundle.main.url(forResource: "granite-merges", withExtension: "txt", subdirectory: "Models")
        else { throw MarkError("find is not available here.") }
        model = try MLModel(contentsOf: url)
        tokenizer = try GraniteTokenizer(vocab: vocab, merges: merges)
      }
      guard let model, let tokenizer else { throw MarkError("find is not available here.") }
      if cache.count > 50_000 { cache.removeAll() }
      return try texts.map { text in
        if let v = cache[text] { return v }
        let ids = tokenizer.encode(text, maxLength: Meaning.maxTokens)
        let idArray = try MLMultiArray(shape: [1, NSNumber(value: Meaning.maxTokens)], dataType: .int32)
        let maskArray = try MLMultiArray(shape: [1, NSNumber(value: Meaning.maxTokens)], dataType: .int32)
        for k in 0..<Meaning.maxTokens {
          idArray[k] = NSNumber(value: k < ids.count ? ids[k] : GraniteTokenizer.pad)
          maskArray[k] = NSNumber(value: k < ids.count ? 1 : 0)
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["ids": idArray, "mask": maskArray])
        guard let out = try model.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue else {
          throw MarkError("find could not read the model's answer.")
        }
        var v = Self.floats(out)
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        if norm > 0 { v = v.map { $0 / norm } }
        cache[text] = v
        return v
      }
    }
  }
}

/// RoBERTa's byte-level BPE, as the Granite embedding model uses it: the GPT-2 pre-split, bytes mapped to
/// printable characters, merges by rank, then `<s>` ... `</s>`, cut to `maxLength` tokens.
struct GraniteTokenizer {
  static let bos: Int32 = 0, pad: Int32 = 1, eos: Int32 = 2, unk: Int32 = 3
  private let vocab: [String: Int32]
  private let ranks: [String: Int]
  private let byteChar: [Character]
  private static let split = try! NSRegularExpression(
    pattern: #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+(?!\S)|\s+"#)

  init(vocab: URL, merges: URL) throws {
    let table = try JSONSerialization.jsonObject(with: Data(contentsOf: vocab)) as? [String: Int] ?? [:]
    self.vocab = table.mapValues { Int32($0) }
    var ranks = [String: Int]()
    let text = try String(contentsOf: merges, encoding: .utf8)
    for line in text.split(separator: "\n", omittingEmptySubsequences: true) where !line.hasPrefix("#version") {
      ranks[String(line)] = ranks.count
    }
    self.ranks = ranks
    var bs = Array(33...126) + Array(161...172) + Array(174...255)
    var cs = bs
    var n = 0
    for b in 0..<256 where !bs.contains(b) {
      bs.append(b)
      cs.append(256 + n)
      n += 1
    }
    var map = [Character](repeating: " ", count: 256)
    for (b, c) in zip(bs, cs) { map[b] = Character(UnicodeScalar(UInt32(c))!) }
    byteChar = map
  }

  func encode(_ text: String, maxLength: Int) -> [Int32] {
    var ids = [Int32]()
    let ns = text as NSString
    for m in Self.split.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
      let piece = ns.substring(with: m.range)
      let mapped = piece.utf8.map { byteChar[Int($0)] }
      for token in bpe(mapped) { ids.append(vocab[token] ?? Self.unk) }
      if ids.count >= maxLength - 2 { break }
    }
    return [Self.bos] + ids.prefix(maxLength - 2) + [Self.eos]
  }

  private func bpe(_ chars: [Character]) -> [String] {
    var word = chars.map { String($0) }
    guard word.count > 1 else { return word }
    while true {
      var best: (rank: Int, at: Int)?
      for k in 0..<(word.count - 1) {
        if let r = ranks[word[k] + " " + word[k + 1]], best == nil || r < best!.rank { best = (r, k) }
      }
      guard let b = best else { break }
      let (left, right) = (word[b.at], word[b.at + 1])
      var merged = [String]()
      var k = 0
      while k < word.count {
        if k < word.count - 1 && word[k] == left && word[k + 1] == right {
          merged.append(left + right)
          k += 2
        } else {
          merged.append(word[k])
          k += 1
        }
      }
      word = merged
      if word.count == 1 { break }
    }
    return word
  }
}
