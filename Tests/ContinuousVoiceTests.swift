import AVFoundation
import Combine
import SwiftUI
import XCTest

@testable import Mark

private final class RecordedInput: AudioInput {
  var receiver: (@Sendable ([Float]) -> Void)?
  var permission: () async -> Bool = { true }
  func permitted() async -> Bool { await permission() }
  func start(receive: @escaping @Sendable ([Float]) -> Void) async throws { receiver = receive }
  func stop() { receiver = nil }
}

final class ContinuousVoiceTests: XCTestCase {
  private func samples(_ name: String) throws -> [Float] {
    let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "wav"))
    let file = try AVAudioFile(forReading: url)
    let buffer = try XCTUnwrap(
      AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: buffer)
    let ch = try XCTUnwrap(buffer.floatChannelData?[0])
    return Array(UnsafeBufferPointer(start: ch, count: Int(buffer.frameLength)))
  }
  @MainActor func testLiveWordsAppearDuringSpeech() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    voice.autoFinish = false
    let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    let palette = Palette(love: false)
    let layout = DeckLayout(width: window.bounds.width, barWidth: 0)
    let talk = Talk(p: palette, voice: voice, send: {}, edit: {}, deck: layout, clearance: 0).background(palette.bg)
    window.rootViewController = UIHostingController(rootView: talk)
    window.isHidden = false
    defer { window.isHidden = true }
    let audio = try samples("request") + [Float](repeating: 0, count: 6400) + samples("continuation")
    let clock = ContinuousClock()
    let start = clock.now
    var earlyWords = [String]()
    var firstDraft: Duration?
    let observer = voice.$text.sink { words in
      if voice.recording, voice.transcribing, !words.isEmpty, earlyWords.last != words {
        earlyWords.append(words)
        if firstDraft == nil { firstDraft = start.duration(to: clock.now) }
      }
    }
    defer { observer.cancel() }
    await voice.start()?.value
    func findReel(in layer: CALayer) -> CALayer? {
      if layer.animation(forKey: "spin") != nil { return layer }
      for child in layer.sublayers ?? [] {
        if let reel = findReel(in: child) { return reel }
      }
      return nil
    }
    var reel: CALayer?
    var previousAngle: Double?
    var movingSamples = 0
    let watchEyes = Task { @MainActor in
      while !Task.isCancelled {
        try await Task.sleep(for: .milliseconds(16))
        guard voice.transcribing else { previousAngle = nil; continue }
        if reel == nil { reel = findReel(in: window.layer) }
        if let angle = reel?.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double {
          if let previousAngle, abs(angle - previousAngle) > 0.001 { movingSamples += 1 }
          previousAngle = angle
        }
      }
    }
    defer { watchEyes.cancel() }
    let micStart = clock.now
    var capturedPreview = false
    for offset in stride(from: 0, to: audio.count, by: 1600) {
      let end = min(offset + 1600, audio.count)
      try await clock.sleep(until: micStart.advanced(by: .seconds(Double(end) / 16000)))
      source.receiver?(Array(audio[offset..<end]))
      if !capturedPreview && voice.text.localizedCaseInsensitiveContains("coffee") {
        let shot = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
          window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let attachment = XCTAttachment(image: shot)
        attachment.name = "Live Whisper words while recording"
        attachment.lifetime = .keepAlways
        add(attachment)
        capturedPreview = true
      }
    }
    let spoken = clock.now - micStart
    XCTAssertGreaterThanOrEqual(earlyWords.count, 2)
    XCTAssertTrue(capturedPreview)
    XCTAssertTrue(earlyWords.contains { $0.localizedCaseInsensitiveContains("coffee") })
    XCTAssertGreaterThan(movingSamples, 8, "Reels should keep rotating during live Whisper passes")
    XCTAssertEqual(reel?.animation(forKey: "spin")?.duration, 3.2)
    print("Distinct reel positions observed during active transcription: \(movingSamples)")
    print("Live Whisper fixture: first draft \(String(describing: firstDraft)), speech duration \(spoken), \(earlyWords.count) distinct drafts during capture")
    await voice.interrupt()?.value
    XCTAssertTrue(voice.text.localizedCaseInsensitiveContains("coffee"), voice.text)
    XCTAssertTrue(voice.text.localizedCaseInsensitiveContains("apple"), voice.text)
  }
  @MainActor func testFirstPermissionAndSilenceShowFinalWordsBeforeSend() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    voice.autoFinish = true
    var grant: CheckedContinuation<Bool, Never>?
    source.permission = { await withCheckedContinuation { grant = $0 } }
    let start = voice.start()
    while grant == nil { await Task.yield() }
    XCTAssertEqual(voice.startup, .permission)
    XCTAssertFalse(voice.recording)
    grant?.resume(returning: true)
    await start?.value
    XCTAssertTrue(voice.recording)
    var sent: String?
    voice.autoSend = { sent = $0 }
    source.receiver?(try samples("request"))
    source.receiver?([Float](repeating: 0, count: 48000))
    let deadline = Date().addingTimeInterval(50)
    while voice.sendCountdown == nil && sent == nil && Date() < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    let preview = voice.text
    XCTAssertTrue(preview.lowercased().contains("coffee"), preview)
    XCTAssertFalse(voice.recording)
    XCTAssertNotNil(voice.sendCountdown)
    XCTAssertNil(sent)
    try await Task.sleep(for: .milliseconds(400))
    XCTAssertNil(sent)
    while sent == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(30)) }
    XCTAssertEqual(sent, preview)
  }
  @MainActor func testInterruptedPermissionCannotStartMicrophoneLater() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    var answer: CheckedContinuation<Bool, Never>?
    source.permission = { await withCheckedContinuation { answer = $0 } }
    let start = voice.start()
    while answer == nil { await Task.yield() }
    await voice.interrupt()?.value
    answer?.resume(returning: true)
    await start?.value
    XCTAssertNil(source.receiver)
    XCTAssertFalse(voice.recording)
    XCTAssertNil(voice.startup)
  }
  @MainActor func testAudioInterruptionCancelsPendingSendAndPreservesDraft() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    voice.autoFinish = true
    var sends = [String]()
    voice.autoSend = { sends.append($0) }
    await voice.start()?.value
    source.receiver?(try samples("request"))
    source.receiver?(Array(repeating: 0, count: 48000))
    let deadline = Date().addingTimeInterval(50)
    while voice.sendCountdown == nil && Date() < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    let words = voice.text
    XCTAssertTrue(words.localizedCaseInsensitiveContains("coffee"))
    XCTAssertNotNil(voice.sendCountdown)
    NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
      userInfo: [AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
    XCTAssertNil(voice.sendCountdown)
    XCTAssertNil(source.receiver)
    try await Task.sleep(for: .milliseconds(2200))
    XCTAssertTrue(sends.isEmpty)
    XCTAssertEqual(voice.text, words)
    await voice.start()?.value
    source.receiver?(Array(repeating: 0, count: 64000))
    while voice.seconds < 7 && Date() < deadline { await Task.yield() }
    XCTAssertTrue(voice.recording)
    XCTAssertNil(voice.sendCountdown)
    XCTAssertTrue(sends.isEmpty)
    voice.interrupt()
    XCTAssertFalse(voice.recording)
    XCTAssertNil(source.receiver)
  }
  @MainActor func testWhisperAcrossTwoOverlappingWindows() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    voice.autoFinish = false
    await voice.start()?.value
    let first = try samples("request")
    let second = try samples("continuation")
    // Place the first request inside the four seconds seen by both windows.
    let leading = [Float](repeating: 0, count: 320000 - first.count - 3200)
    source.receiver?(leading + first + [Float](repeating: 0, count: 3200))
    let until = Date().addingTimeInterval(60)
    while !voice.text.lowercased().contains("coffee"), Date() < until {
      try await Task.sleep(for: .milliseconds(50))
    }
    XCTAssertTrue(voice.text.lowercased().contains("coffee"), voice.text)
    source.receiver?(second)
    while voice.seconds < (320000 + second.count) / 16000 && Date() < until {
      try await Task.sleep(for: .milliseconds(20))
    }
    await voice.interrupt()?.value
    let text = voice.text.lowercased()
    XCTAssertTrue(text.contains("apple"), text)
    XCTAssertEqual(text.components(separatedBy: "coffee").count, 2, text)
    XCTAssertFalse(voice.recording)
    voice.abandon()
    XCTAssertEqual(voice.text, "")
  }
  @MainActor func testManualSendRequiresReviewWhenFinalWordsChange() async throws {
    let source = RecordedInput()
    let voice = Voice(microphone: source)
    XCTAssertFalse(voice.autoFinish)
    voice.edited("Shopping.")
    let original = voice.text
    await voice.start()?.value
    source.receiver?(try samples("request"))
    while voice.seconds == 0 { await Task.yield() }
    let sentImmediately = await voice.confirmedForSend(original)
    XCTAssertFalse(sentImmediately)
    XCTAssertTrue(voice.text.lowercased().contains("coffee"), voice.text)
    let sentAfterReview = await voice.confirmedForSend(voice.text)
    XCTAssertTrue(sentAfterReview)
  }
}
