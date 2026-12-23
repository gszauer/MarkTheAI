import AVFoundation

protocol AudioInput: AnyObject {
  func permitted() async -> Bool
  @MainActor func start(receive: @escaping @Sendable ([Float]) -> Void) async throws
  func stop()
}

/// All session, tap and route changes run on the same queue. Audio-driver setup
/// can wait on a route change or a Bluetooth device and must not hold the UI thread.
final class Microphone: AudioInput, @unchecked Sendable {
  func permitted() async -> Bool { await AVAudioApplication.requestRecordPermission() }
  private let queue = DispatchQueue(label: "ai.markthe.microphone", qos: .userInitiated)
  private var engine: AVAudioEngine?
  func start(receive: @escaping @Sendable ([Float]) -> Void) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
      queue.async {
        let session = AVAudioSession.sharedInstance()
        do {
          // Talk records dictation with the phone held away from the speaker's mouth.
          try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
          try session.setPreferredSampleRate(16000)
          try session.setActive(true)
          let engine = AVAudioEngine()
          let node = engine.inputNode
          let source = node.outputFormat(forBus: 0)
          guard source.channelCount > 0, source.sampleRate > 0,
            let mono = AVAudioFormat(
              commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false),
            let converter = AVAudioConverter(from: source, to: mono)
          else { throw MarkError("No microphone input is available.") }
          self.engine = engine
          node.installTap(onBus: 0, bufferSize: 2048, format: source) { buffer, _ in
            let count =
              AVAudioFrameCount(ceil(Double(buffer.frameLength) * 16000 / source.sampleRate)) + 16
            guard let dst = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: count) else { return }
            var given = false
            var error: NSError?
            _ = converter.convert(to: dst, error: &error) { _, status in
              if given {
                status.pointee = .noDataNow
                return nil
              }
              given = true
              status.pointee = .haveData
              return buffer
            }
            guard error == nil, let channel = dst.floatChannelData?[0], dst.frameLength > 0 else {
              return
            }
            receive(Array(UnsafeBufferPointer(start: channel, count: Int(dst.frameLength))))
          }
          engine.prepare()
          try engine.start()
          continuation.resume()
        } catch {
          self.shutdown()
          continuation.resume(throwing: error)
        }
      }
    }
  }
  func stop() { queue.async { self.shutdown() } }
  private func shutdown() {
    if let engine {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      self.engine = nil
    }
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}
