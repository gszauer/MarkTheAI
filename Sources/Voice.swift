import AVFoundation
import Accelerate
import SwiftUI

enum TranscriptJoin {
  static func clean(_ s: String) -> String {
    s.replacingOccurrences(
      of: #"\[[^\]]*\]|\([^)]*\)|[♪♫]"#, with: " ", options: .regularExpression
    )
    .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
  static func stitch(_ previous: String, _ next: String) -> String {
    let a = previous.split(separator: " ").map(String.init)
    let b = next.split(separator: " ").map(String.init)
    let offset = max(0, a.count - 18)
    func norm(_ word: String) -> String {
      word.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" }
    }
    let left = a.suffix(18).map(norm)
    let right = b.prefix(18).map(norm)
    var best = (n: 0, i: 0, j: 0)
    for i in left.indices {
      for j in right.indices {
        var k = 0
        while i + k < left.count && j + k < right.count && !left[i + k].isEmpty
          && left[i + k] == right[j + k]
        { k += 1 }
        if k > best.n || (k > 0 && k == best.n && i > best.i) { best = (k, i, j) }
      }
    }
    if best.n >= 2 || (best.n == 1 && left[best.i].count >= 5) {
      return (Array(a.prefix(offset + best.i + best.n)) + Array(b.dropFirst(best.j + best.n)))
        .joined(separator: " ")
    }
    return (a + b).joined(separator: " ")
  }
}

@MainActor final class Voice: ObservableObject {
  enum Startup { case permission, microphone }
  @Published var text = ""
  @Published var recording = false
  @Published var finishing = false
  @Published var seconds = 0
  @Published var problem: String?
  @Published private(set) var startup: Startup?
  @Published private(set) var transcribing = false
  @Published private(set) var permissionDenied = false
  @Published private(set) var sendCountdown: Int?
  var autoSend: ((String) -> Void)?
  var autoFinish = false
  private let microphone: AudioInput
  private var silenceTask: Task<Void, Never>?
  private var finalPass: Task<Void, Never>?
  private var interruptionID = UUID()
  private var capture = UUID(), take = UUID()
  private var activePass: UUID?
  private var samples = [Float](), committed = "", lastPreview = 0, overlapOnly = 0
  private var lastSpeechEnd = 0
  private static let silenceSamples = 3 * 16000
  private var quiet = 0, heard = false, elapsed = 0
  private var job: Task<Void, Never>?
  private var interruption: NSObjectProtocol?
  init(microphone: AudioInput = Microphone()) {
    self.microphone = microphone
    interruption = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard
        (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
          == AVAudioSession.InterruptionType.began.rawValue
      else { return }
      MainActor.assumeIsolated { _ = self?.interrupt() }
    }
  }
  @discardableResult func start() -> Task<Void, Never>? {
    guard !recording && !finishing && startup == nil else { return nil }
    cancelAutoSend()
    startup = .permission
    permissionDenied = false
    problem = nil
    let id = UUID()
    capture = id
    return Task { await openMicrophone(id) }
  }
  private func openMicrophone(_ id: UUID) async {
    guard capture == id else { return }
    Task { try? await SpeechEngine.shared.prepare() }
    defer { if capture == id { startup = nil } }
    guard await microphone.permitted() else {
      guard capture == id else { return }
      permissionDenied = true
      problem = "Allow microphone access in iOS Settings to use Talk."
      return
    }
    guard capture == id else { return }
    startup = .microphone
    do {
      try await microphone.start { [weak self] chunk in
        guard !chunk.isEmpty else { return }
        let level = vDSP.rootMeanSquare(chunk)
        Task { @MainActor in self?.receive(chunk, level: level, from: id) }
      }
      guard capture == id else { return }
      problem = nil
      recording = true
    } catch {
      if capture == id {
        stopEngine()
        problem = error.localizedDescription
      }
    }
  }
  private func receive(_ chunk: [Float], level: Float, from id: UUID) {
    guard id == capture, recording || startup == .microphone else { return }
    samples += chunk
    elapsed += chunk.count
    if elapsed / 16000 != seconds { seconds = elapsed / 16000 }
    if level > 0.012 {
      heard = true
      lastSpeechEnd = samples.count
      quiet = 0
    } else if heard {
      quiet += chunk.count
    }
    if autoFinish && heard && quiet >= Self.silenceSamples && silenceTask == nil {
      finishAfterSilence()
      return
    }
    if job == nil && previewDue { schedule() }
  }
  private var previewDue: Bool {
    // Start with enough speech for a word, then refresh after 400 ms of new audio.
    samples.count >= 320000 ||
      (lastSpeechEnd > lastPreview && samples.count - lastPreview >= (lastPreview == 0 ? 12800 : 6400))
  }
  private func finishAfterSilence() {
    let id = take
    silenceTask = Task {
      guard !Task.isCancelled, id == take else { return }
      defer { if !Task.isCancelled && id == take { silenceTask = nil; sendCountdown = nil } }
      guard autoFinish, heard, quiet >= Self.silenceSamples else { return }
      await finishCapture()?.value
      guard !Task.isCancelled, id == take, problem == nil, !text.isEmpty, autoFinish else { return }
      // Keep the final words visible, including when the first Whisper pass was slow.
      let preview = text
      for seconds in [2, 1] {
        sendCountdown = seconds
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
      }
      guard !Task.isCancelled, id == take, autoFinish, text == preview else { return }
      autoSend?(preview)
    }
  }
  func cancelAutoSend() {
    silenceTask?.cancel()
    silenceTask = nil
    sendCountdown = nil
  }
  private func schedule() {
    let id = take
    transcribing = true
    job = Task {
      do { try await decode(final: false, id: id) } catch {
        if id == take {
          stopEngine()
          problem = error.localizedDescription
        }
      }
      if id == take {
        job = nil
        transcribing = false
        if recording && previewDue { schedule() }
      }
    }
  }
  private func decode(final: Bool, id: UUID) async throws {
    repeat {
      let size = min(samples.count, 320000)
      let whole = size == 320000
      guard size > overlapOnly && size >= 1600 else { return }
      lastPreview = size
      let pass = UUID()
      activePass = pass
      defer { if activePass == pass { activePass = nil } }
      let transcript = try await SpeechEngine.shared.transcribeWindow(
        samples.prefix(size), overlap: overlapOnly, prefix: committed, draft: !whole && !final
      ) { [weak self] candidate in
        Task { @MainActor in
          guard let self, self.take == id, self.activePass == pass else { return }
          // Each pass starts at the beginning of the window. Leave the last preview
          // visible until this pass has caught up.
          if candidate.count > self.text.count { self.text = candidate }
        }
      }
      guard take == id else { return }
      if let transcript { text = transcript }
      else if whole { text = committed }
      if whole {
        committed = text
        samples.removeFirst(256000)
        lastSpeechEnd = max(0, lastSpeechEnd - 256000)
        overlapOnly = 64000
        lastPreview = 64000
      } else if final {
        committed = text
        samples.removeAll()
        overlapOnly = 0
        lastPreview = 0
      }
      if !whole || !final { return }
    } while !samples.isEmpty
  }
  private func stopEngine() {
    capture = UUID()
    recording = false
    startup = nil
    microphone.stop()
  }
  @discardableResult func interrupt() -> Task<Void, Never>? {
    interruptionID = UUID()
    cancelAutoSend()
    return finishCapture()
  }
  func confirmedForSend(_ preview: String) async -> Bool {
    guard startup == nil, !finishing, !preview.isEmpty else { return false }
    let id = take
    let final = interrupt()
    let request = interruptionID
    await final?.value
    return id == take && request == interruptionID && text == preview
  }
  private func finishCapture() -> Task<Void, Never>? {
    if let finalPass { return finalPass }
    guard recording || startup != nil || job != nil || !samples.isEmpty else { return nil }
    let id = take
    stopEngine()
    finishing = true
    finalPass = Task { await finishTranscript(id) }
    return finalPass
  }
  private func finishTranscript(_ id: UUID) async {
    await job?.value
    guard id == take else { return }
    do { try await decode(final: true, id: id) } catch {
      if id == take { problem = error.localizedDescription }
    }
    guard id == take else { return }
    committed = text
    samples = []
    lastSpeechEnd = 0
    overlapOnly = 0
    lastPreview = 0
    quiet = 0
    heard = false
    finalPass = nil
    finishing = false
  }
  func clear() {
    cancelAutoSend()
    take = UUID()
    finalPass?.cancel()
    finalPass = nil
    activePass = nil
    job?.cancel()
    job = nil
    text = ""
    committed = ""
    samples = []
    lastSpeechEnd = 0
    elapsed = 0
    seconds = 0
    quiet = 0
    heard = false
    lastPreview = 0
    overlapOnly = 0
    finishing = false
    transcribing = false
  }
  func edited(_ value: String) {
    cancelAutoSend()
    committed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    text = committed
  }
  func abandon() {
    stopEngine()
    clear()
    problem = nil
    permissionDenied = false
  }
}
