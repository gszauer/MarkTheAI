import Foundation

struct AppClock {
  let preferences: AppPreferences
  static let shared = AppClock(preferences: .shared)

  func now(at realDate: Date = Date()) -> Date {
    #if DEBUG
      return (Self.fixtureDate ?? realDate).addingTimeInterval(preferences.debug.timeOffset)
    #else
      return realDate
    #endif
  }

  #if DEBUG
    private static let fixtureDate: Date? = {
      let env = ProcessInfo.processInfo.environment
      guard let id = env["MARK_UI_FIXTURE"], UUID(uuidString: id) != nil,
        let date = env["MARK_UI_FIXTURE_DATE"] else { return nil }
      return MarkDates.formatter("yyyy-MM-dd HH:mm").date(from: date)
    }()

    func advance(_ unit: Calendar.Component, at realDate: Date = Date(), calendar: Calendar = .current) {
      let start = now(at: realDate)
      guard let end = calendar.date(byAdding: unit, value: 1, to: start) else { return }
      preferences.debug.timeOffset += end.timeIntervalSince(start)
    }
  #endif
}

enum MarkDates {
  static func formatter(_ pattern: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.calendar = Calendar(identifier: .gregorian)
    f.timeZone = .current
    f.dateFormat = pattern
    f.isLenient = false
    return f
  }
  static func stamp(_ date: Date) -> String {
    formatter("EEE yyyy-MM-dd h:mm a").string(from: date)
  }
  static func run(_ args: [String], now: Date) throws -> String {
    let invalid = MarkError("That date request could not be read.")
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .current
    func point(_ words: ArraySlice<String>) throws -> (Date, Bool, Int) {
      guard let word = words.first else { throw invalid }
      switch word.lowercased() {
      case "today": return (cal.startOfDay(for: now), false, 1)
      case "now": return (now, true, 1)
      default:
        let list = Array(words)
        guard word.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
          let date = formatter("yyyy-MM-dd").date(from: word)
        else { throw invalid }
        if list.count >= 3, ["AM", "PM"].contains(list[2].uppercased()),
          let d = formatter("yyyy-MM-dd h:mm a").date(from: list.prefix(3).joined(separator: " "))
        {
          return (d, true, 3)
        }
        return (date, false, 1)
      }
    }
    var (start, timed, consumed) = try point(args[...])
    let rest = Array(args.dropFirst(consumed)).map { $0.lowercased() }
    switch rest.first {
    case nil: break
    case "+", "-":
      let units: [String: Calendar.Component] = [
        "minute": .minute, "hour": .hour, "day": .day, "week": .weekOfYear, "month": .month,
        "year": .year,
      ]
      guard rest.count == 3, let n = Int(rest[1]), (0...3_650_000).contains(n),
        let unit = units[rest[2].hasSuffix("s") ? String(rest[2].dropLast()) : rest[2]]
      else { throw invalid }
      if !timed && (unit == .minute || unit == .hour) {
        start = now
        timed = true
      }
      guard let end = cal.date(byAdding: unit, value: rest[0] == "+" ? n : -n, to: start) else {
        throw invalid
      }
      start = end
    case "to":
      let (end, _, used) = try point(rest.dropFirst())
      guard used + 1 == rest.count else { throw invalid }
      let n =
        cal.dateComponents([.day], from: cal.startOfDay(for: start), to: cal.startOfDay(for: end))
        .day ?? 0
      return "\(n) day" + (abs(n) == 1 ? "" : "s")
    case "next", "last":
      let weekdays = [
        ["sun", "sunday"], ["mon", "monday"], ["tue", "tues", "tuesday"], ["wed", "wednesday"],
        ["thu", "thur", "thurs", "thursday"], ["fri", "friday"], ["sat", "saturday"],
      ]
      guard rest.count == 2, let day = weekdays.firstIndex(where: { $0.contains(rest[1]) }) else {
        throw invalid
      }
      let current = cal.component(.weekday, from: start) - 1
      let forward = rest[0] == "next"
      let delta = forward ? (day - current + 6) % 7 + 1 : -((current - day + 6) % 7 + 1)
      guard let end = cal.date(byAdding: .day, value: delta, to: start) else { throw invalid }
      start = end
      timed = false
    default: throw invalid
    }
    return timed ? stamp(start) : formatter("EEE yyyy-MM-dd").string(from: start)
  }
}

/// The calculator tool: arithmetic, and clock times and lengths of time. It reads and answers
/// exactly as `mark/harness/calc.py` does, where the forms it reads are listed: the text is
/// lowercased and its spaces dropped, so `10:40 PM`, `10:40pm` and `10:40 p.m.` are one time.
struct Calculator {
  static let unreadable = "That calculation could not be read."
  static let noUnit = "Give a length of time its unit, like 9:00 PM + 2 hours."
  static let clocks =
    "Clock times can be averaged, like (9:00 PM + 9:20 PM) / 2, or subtracted, like 9:20 PM - 9:00 PM."
  static let day = 1440.0
  static let eps = 1e-9
  static let hourUnits = ["hours", "hour", "hrs", "hr", "h"]
  static let minuteUnits = ["minutes", "minute", "mins", "min", "m"]

  /// A number, a length of time in minutes, or a sum of clock times in minutes after midnight.
  /// `degree` counts the clock times in it: 1 for a time, 2 for two times added, 0 for a length.
  struct Value {
    var v: Double
    var degree = 0.0
    var length = false
    var plain: Bool { abs(degree) < Calculator.eps && !length }
    static func timed(_ v: Double, _ degree: Double) -> Value {
      abs(degree) < Calculator.eps ? Value(v: v, length: true) : Value(v: v, degree: degree)
    }
  }

  let chars: [Character]
  var pos = 0
  var shift = false
  var clocksSeen: [Double] = []
  private let invalid = MarkError(Calculator.unreadable)

  init(_ text: String) throws {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw MarkError("calc needs a calculation, such as 320 + 450.") }
    guard trimmed.count <= 500 else { throw MarkError(Calculator.unreadable) }
    chars = Array(Calculator.normalize(trimmed))
  }

  /// Lowercase, drop spaces (two numbers with only a space between them stay apart, and so cannot
  /// be read), and spell am and pm one way.
  static func normalize(_ text: String) -> String {
    func sub(_ s: String, _ pattern: String, _ with: String) -> String {
      s.replacingOccurrences(of: pattern, with: with, options: .regularExpression)
    }
    var s = sub(text, #"(?<=\d),(?=\d{3}(?!\d))"#, "")
    s = s.replacingOccurrences(of: "×", with: "*").replacingOccurrences(of: "÷", with: "/")
      .replacingOccurrences(of: "−", with: "-").lowercased()
    s = sub(s, #"(?<=[\d.])\s+(?=[\d.])"#, "~")
    s = sub(s, #"\s+"#, "")
    s = s.replacingOccurrences(of: "a.m.", with: "am").replacingOccurrences(of: "p.m.", with: "pm")
      .replacingOccurrences(of: "a.m", with: "am").replacingOccurrences(of: "p.m", with: "pm")
    return sub(s, #"(?<=[a-z])and(?=\d)"#, "")
  }

  private var peek: Character? { pos < chars.count ? chars[pos] : nil }
  private mutating func take(_ word: String) -> Bool {
    let w = Array(word)
    guard pos + w.count <= chars.count, Array(chars[pos..<pos + w.count]) == w else { return false }
    pos += w.count
    return true
  }
  private mutating func digits() -> String {
    let begin = pos
    while let c = peek, c.isASCII, c.isNumber { pos += 1 }
    return String(chars[begin..<pos])
  }
  private mutating func clock(_ minutes: Double) -> Value {
    clocksSeen.append(minutes)
    return Value(v: shift && minutes < Calculator.day / 2 ? minutes + Calculator.day : minutes, degree: 1)
  }
  private mutating func suffix(short: Bool) -> Character? {
    for word in ["am", "pm"] + (short ? ["a", "p"] : []) where take(word) { return word.first }
    return nil
  }
  private mutating func hourMinute(_ hour: Int, _ minute: Int, _ half: Character?) throws -> Value {
    guard minute <= 59 else { throw invalid }
    var h = hour
    if let half {
      guard (1...12).contains(hour) else { throw invalid }
      h = hour % 12 + (half == "p" ? 12 : 0)
    } else if hour > 23 {
      throw invalid
    }
    return clock(Double(h * 60 + minute))
  }
  private mutating func literal() throws -> Value {
    for (word, minutes) in [("noon", 720.0), ("midnight", 0.0)] where take(word) { return clock(minutes) }
    let whole = digits()
    var frac = ""
    if peek == "." {
      pos += 1
      frac = digits()
    }
    guard !whole.isEmpty || !frac.isEmpty else { throw invalid }
    if frac.isEmpty && peek == ":" {
      pos += 1
      let mm = digits()
      guard mm.count == 2, whole.count <= 2, let h = Int(whole), let m = Int(mm) else { throw invalid }
      return try hourMinute(h, m, suffix(short: true))
    }
    if frac.count == 2 && whole.count <= 2 {
      let mark = pos
      if let half = suffix(short: false) { return try hourMinute(Int(whole) ?? 0, Int(frac) ?? 0, half) }
      pos = mark
    }
    if frac.isEmpty && whole.count <= 2, let half = suffix(short: false) {
      return try hourMinute(Int(whole) ?? 0, 0, half)
    }
    guard let n = Double((whole.isEmpty ? "0" : whole) + (frac.isEmpty ? "" : "." + frac)) else { throw invalid }
    for unit in Calculator.hourUnits where take(unit) {
      let total = n * 60
      let mark = pos
      let more = digits()
      if !more.isEmpty {
        _ = take("and")
        var unitAfter = false
        for u in Calculator.minuteUnits where take(u) {
          unitAfter = true
          break
        }
        if unitAfter || !(peek?.isLetter ?? false) { return Value(v: total + (Double(more) ?? 0), length: true) }
      }
      pos = mark
      return Value(v: total, length: true)
    }
    for unit in Calculator.minuteUnits where take(unit) { return Value(v: n, length: true) }
    if peek?.isLetter ?? false { throw invalid }
    return Value(v: n)
  }
  private mutating func atom() throws -> Value {
    guard let c = peek else { throw invalid }
    if c == "+" || c == "-" {
      pos += 1
      let v = try atom()
      return c == "+" ? v : Value(v: -v.v, degree: -v.degree, length: v.length)
    }
    if c == "(" {
      pos += 1
      let v = try sum()
      guard peek == ")" else { throw invalid }
      pos += 1
      return v
    }
    return try literal()
  }
  private mutating func product() throws -> Value {
    var v = try atom()
    while let op = peek, op == "*" || op == "/" {
      pos += 1
      let w = try atom()
      if op == "*" {
        if v.plain && w.plain {
          v = Value(v: v.v * w.v)
        } else if v.plain || w.plain {
          let (t, n) = v.plain ? (w, v.v) : (v, w.v)
          v = t.length ? Value(v: t.v * n, length: true) : .timed(t.v * n, t.degree * n)
        } else {
          throw MarkError(Calculator.clocks)
        }
      } else {
        if abs(w.v) < Calculator.eps && (w.plain || w.length) { throw MarkError("Cannot divide by zero.") }
        if w.plain {
          v = v.length ? Value(v: v.v / w.v, length: true)
            : v.plain ? Value(v: v.v / w.v) : .timed(v.v / w.v, v.degree / w.v)
        } else if v.length && w.length {
          v = Value(v: v.v / w.v)
        } else {
          throw MarkError(Calculator.clocks)
        }
      }
    }
    return v
  }
  private mutating func sum() throws -> Value {
    var v = try product()
    while let op = peek, op == "+" || op == "-" {
      pos += 1
      let w = try product()
      if v.plain && w.plain {
        v = Value(v: op == "+" ? v.v + w.v : v.v - w.v)
        continue
      }
      if v.plain || w.plain { throw MarkError(Calculator.noUnit) }
      if op == "+" {
        v = .timed(v.v + w.v, v.degree + w.degree)
      } else {
        var gap = v.v - w.v
        if abs(v.degree - 1) < Calculator.eps && abs(w.degree - 1) < Calculator.eps && gap < 0 {
          gap += Calculator.day
        }
        v = .timed(gap, v.degree - w.degree)
      }
    }
    return v
  }
  private mutating func whole() throws -> Value {
    pos = 0
    clocksSeen = []
    let v = try sum()
    guard pos == chars.count, v.v.isFinite else { throw invalid }
    return v
  }

  static func rounded(_ x: Double) -> Int { Int((x + 0.5).rounded(.down)) }
  static func number(_ n: Double) -> String {
    String(format: "%.10g", locale: Locale(identifier: "en_US_POSIX"), n)
  }
  static func clockText(_ minutes: Double) -> String {
    let m = ((rounded(minutes) % 1440) + 1440) % 1440
    let hour = m / 60
    return "\(hour % 12 == 0 ? 12 : hour % 12):" + String(format: "%02d", m % 60) + (hour < 12 ? " AM" : " PM")
  }
  static func lengthText(_ minutes: Double) -> String {
    let m = rounded(abs(minutes))
    let (hours, rest) = (m / 60, m % 60)
    var parts = hours > 0 ? ["\(hours) hour\(hours == 1 ? "" : "s")"] : []
    if rest > 0 || hours == 0 { parts.append("\(rest) minute\(rest == 1 ? "" : "s")") }
    return (minutes < 0 && m > 0 ? "-" : "") + parts.joined(separator: " ")
  }

  mutating func result() throws -> String {
    var v = try whole()
    if v.plain { return Calculator.number(v.v) }
    if v.length { return Calculator.lengthText(v.v) }
    guard abs(v.degree - 1) < Calculator.eps else { throw MarkError(Calculator.clocks) }
    if clocksSeen.count > 1, let lo = clocksSeen.min(), let hi = clocksSeen.max(), hi - lo > Calculator.day / 2 {
      shift = true
      v = try whole()
    }
    return Calculator.clockText(v.v)
  }
}
