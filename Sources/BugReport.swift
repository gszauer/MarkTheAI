#if DEBUG
import AVFAudio
import CryptoKit
import Darwin
import Network
import Security
import SwiftUI

enum DebugLaunchPermissions {
  @MainActor static func requestIfNeeded(preferences: AppPreferences) async {
    if AVAudioApplication.shared.recordPermission == .undetermined {
      _ = await AVAudioApplication.requestRecordPermission()
    }
    // A system permission sheet can deactivate the scene. The next active task resumes here.
    guard !Task.isCancelled, UIApplication.shared.applicationState == .active else { return }
    guard !preferences.debug.requestedLocalNetwork else { return }
    let monitor = NWPathMonitor()
    defer { monitor.cancel() }
    for await _ in monitor {
      guard !Task.isCancelled, UIApplication.shared.applicationState == .active,
            !preferences.debug.requestedLocalNetwork else { return }
      if requestOnLocalInterfaces() {
        preferences.debug.requestedLocalNetwork = true
        return
      }
    }
  }

  // Apple TN3179: connecting a UDP socket to a link-local peer triggers the privacy check
  // without sending a packet. This works even when the report receiver is offline.
  private static func requestOnLocalInterfaces() -> Bool {
    var interfaces: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&interfaces) == 0, let first = interfaces else { return false }
    defer { freeifaddrs(first) }
    var attempted = false
    let required = UInt32(IFF_UP | IFF_BROADCAST)
    for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
      let interface = entry.pointee
      guard interface.ifa_flags & required == required, let address = interface.ifa_addr,
            address.pointee.sa_family == AF_INET6,
            address.pointee.sa_len >= MemoryLayout<sockaddr_in6>.size else { continue }
      var peer = UnsafeRawPointer(address).load(as: sockaddr_in6.self)
      let prefix = peer.sin6_addr.__u6_addr.__u6_addr8
      guard prefix.0 == 0xfe, prefix.1 & 0xc0 == 0x80 else { continue }
      peer.sin6_addr.__u6_addr.__u6_addr8.15 ^= 1 // Choose a peer distinct from this interface.
      peer.sin6_port = UInt16(9).bigEndian
      peer.sin6_scope_id = if_nametoindex(interface.ifa_name)
      let fd = socket(AF_INET6, SOCK_DGRAM, IPPROTO_UDP)
      guard fd >= 0 else { continue }
      defer { close(fd) }
      let result = withUnsafePointer(to: &peer) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.connect(fd, $0, socklen_t($0.pointee.sa_len))
        }
      }
      if result == 0 || errno == EACCES || errno == EPERM || errno == EHOSTUNREACH { attempted = true }
    }
    return attempted
  }
}

struct BugReportSnapshot {
  let id = UUID()
  /// When the report was made, by the real clock: a report is filed under this, whatever time the app was set to.
  let capturedAt: Date
  /// The app's own time when the report was made. In a Debug build the clock can be moved for testing, and the
  /// conversation's timestamps follow it, so this is kept beside the real time.
  let appTime: Date
  let book: Notebook
  let diagnostics: [String: String]

  @MainActor init(_ ws: Workspace, preferences: AppPreferences) {
    capturedAt = Date()
    appTime = ws.clock.now(at: capturedAt)
    book = ws.book
    let settings = book.turns.last?.generation ?? GenerationSettings(preferences: preferences)
    let sampling = settings.sampling
    let bundle = Bundle.main
    var system = utsname()
    uname(&system)
    let hardware = withUnsafeBytes(of: &system.machine) {
      String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    var info = [
      "appVersion": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
      "device": hardware, "os": ProcessInfo.processInfo.operatingSystemVersionString,
      "model": "Mark-1.6B-Q8.gguf", "contextTokens": String(MarkEngine.context),
      "previousTurnLimit": String(settings.previousTurns),
      "toolCallLimit": String(settings.toolCallLimit),
      "generationSettingsSource": book.turns.last?.generation == nil ? "current preferences" : "recorded at send",
      "temperature": String(sampling.temperature), "topP": String(sampling.topP),
      "topK": String(sampling.topK), "repeatPenalty": String(sampling.repeatPenalty), "seed": String(sampling.seed),
      "timeZone": TimeZone.current.identifier, "locale": Locale.current.identifier,
      "phase": ws.busy ? String(describing: ws.activity.phase) : "idle",
      "latestTurn": book.turns.last?.id.uuidString ?? "", "activeTurn": ws.active?.uuidString ?? "",
      "latestTurnState": book.turns.last?.state.rawValue ?? "",
      "lastError": ws.error ?? book.turns.last?.failure ?? "",
      "tokensSinceLaunchInLastTurn": String(ws.activity.tokens),
      "beforeAndPromptReferToTurn": book.replay?.turn.uuidString ?? "",
    ]
    let saved = preferences.values
    info["stickers"] = String(saved.stickers)
    info["toolcalls"] = String(saved.toolcalls)
    info["thinking"] = String(saved.thinking)
    info["autoFinish"] = String(saved.autoFinish)
    info["love"] = String(saved.love)
    info["scanlines"] = String(saved.scanlines)
    if let path = bundle.url(forResource: "NOTICE", withExtension: "txt", subdirectory: "Licenses") {
      info["bundledModelsAndRevisions"] = try? String(contentsOf: path, encoding: .utf8)
    }
    diagnostics = info
  }
}

struct ReportReceiver: Decodable {
  let url: URL
  let certificateSHA256: String
  let token: String

  var address: String {
    guard let host = url.host() else { return "" }
    let name = host.contains(":") && !host.hasPrefix("[") ? "[" + host + "]" : host
    return name + ":" + String(url.port ?? 443)
  }

  var addressPreferenceKey: String {
    "bugReportReceiverAddress.\(certificateSHA256).\(address)"
  }

  func configured(using preferences: AppPreferences) throws -> Self {
    guard let saved = preferences.debug.receiverAddresses[addressPreferenceKey] else { return self }
    return try at(saved)
  }

  func at(_ address: String) throws -> Self {
    let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
    let input = text.contains("://") ? text : "https://" + text
    guard var parts = URLComponents(string: input), parts.scheme?.lowercased() == "https",
          let host = parts.host, !host.isEmpty, let port = parts.port, (1...65535).contains(port),
          parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
          ["", "/", "/reports"].contains(parts.path) else {
      throw MarkError("Enter a host and port, such as mac.local:8765.")
    }
    parts.path = "/reports"
    guard let url = parts.url else { throw MarkError("Could not read that receiver address.") }
    return Self(url: url, certificateSHA256: certificateSHA256, token: token)
  }

  static func bundled() throws -> Self {
    guard let file = Bundle.main.url(forResource: "receiver", withExtension: "json", subdirectory: "Reporting"),
          let config = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file)),
          config.url.scheme == "https", config.url.host != nil, config.certificateSHA256.count == 64,
          !config.token.isEmpty else {
      throw MarkError("This build has no report receiver. Copy the Mac Studio receiver configuration into the app and rebuild Mark.")
    }
    #if targetEnvironment(simulator)
      let environment = ProcessInfo.processInfo.environment
      if let fixture = environment["MARK_UI_FIXTURE"], UUID(uuidString: fixture) != nil,
        environment["MARK_FIXTURE_OFFLINE_REPORT"] == "1" {
        return try config.at("127.0.0.1:1")
      }
    #endif
    return config
  }
}

private final class ReportTLS: NSObject, URLSessionTaskDelegate {
  let fingerprint: String
  init(_ fingerprint: String) { self.fingerprint = fingerprint }

  func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                  completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
          let trust = challenge.protectionSpace.serverTrust,
          let certificates = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
          let leaf = certificates.first,
          SHA256.hash(data: SecCertificateCopyData(leaf) as Data).map({ String(format: "%02x", $0) }).joined() == fingerprint
    else { completionHandler(.cancelAuthenticationChallenge, nil); return }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

actor ReportOutbox {
  static let shared = ReportOutbox()
  private var uploading = Set<URL>()

  static func folder(for disk: NotebookDisk) -> URL {
    // Keep the outbox in the app's container, alongside the notebook that Settings replaces.
    disk.root.deletingLastPathComponent().appendingPathComponent(disk.root.lastPathComponent + " Reports", isDirectory: true)
  }
  static func pending(in folder: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
      .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }
  func save(_ snapshot: BugReportSnapshot, notes: String, disk: NotebookDisk) throws {
    var folder = Self.folder(for: disk)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try folder.setResourceValues(values)
    let book = snapshot.book
    var info = snapshot.diagnostics
    if let executable = Bundle.main.executableURL, let data = try? Data(contentsOf: executable, options: .mappedIfSafe) {
      info["executableSHA256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    var body: [String: Any] = [
      "format": 1, "id": snapshot.id.uuidString.lowercased(),
      "capturedAt": ISO8601DateFormatter().string(from: snapshot.capturedAt),
      "appTime": ISO8601DateFormatter().string(from: snapshot.appTime),
      "notes": notes, "journal": String(decoding: try disk.journal(book), as: UTF8.self),
      "files": book.files, "diagnostics": info,
    ]
    if let replay = book.replay, replay.turn == book.turns.last?.id {
      body["before"] = replay.files
      body["prompt"] = replay.prompt
    }
    let url = folder.appendingPathComponent(snapshot.id.uuidString + ".json")
    try JSONSerialization.data(withJSONObject: body).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }

  struct Delivery {
    var sent = 0
    var failure: Error?
  }

  func deliver(from folder: URL, to receiver: ReportReceiver, only id: UUID? = nil) async throws -> Delivery {
    guard uploading.insert(folder).inserted else { throw MarkError("An upload is already in progress.") }
    defer { uploading.remove(folder) }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 12
    config.timeoutIntervalForResource = 90
    config.waitsForConnectivity = false
    config.allowsCellularAccess = false
    let session = URLSession(configuration: config, delegate: ReportTLS(receiver.certificateSHA256), delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: receiver.url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer " + receiver.token, forHTTPHeaderField: "Authorization")
    var result = Delivery()
    struct Receipt: Decodable { let id: UUID }
    for url in try Self.pending(in: folder) {
      let reportID = UUID(uuidString: url.deletingPathExtension().lastPathComponent)
      if let id, id != reportID { continue }
      do {
        let (data, response) = try await session.upload(for: request, fromFile: url)
        guard let http = response as? HTTPURLResponse else { throw MarkError("The receiver did not respond.") }
        guard http.statusCode == 200 else {
          throw MarkError(http.statusCode == 413
            ? "A report exceeds the receiver’s size limit. Restart debugserver.py with a larger --max-mib value."
            : "The receiver returned HTTP \(http.statusCode).")
        }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.id == reportID
        else { throw MarkError("The Mac did not confirm this report.") }
        try FileManager.default.removeItem(at: url)
        result.sent += 1
      } catch {
        result.failure = error
        if error is URLError { break } // A disconnected Mac cannot accept the rest of the queue.
      }
    }
    return result
  }
}

struct BugReportTitle: View {
  @EnvironmentObject private var ws: Workspace
  @Environment(\.openURL) private var openURL
  let page: Page
  let preferences: AppPreferences
  @State private var drafting = false
  @State private var choosingReceiver = false
  @State private var debugControls = false
  @State private var address = ""
  @State private var snapshot: BugReportSnapshot?
  @State private var notes = ""
  @State private var pending = 0
  @State private var sending = false
  @State private var feedback = false
  @State private var offerNetworkSettings = false
  @State private var message = ""
  var body: some View {
    HStack(spacing: 8) {
      MarkTitle(text: page.rawValue.capitalized)
        .debugTitle(tripleTap: open)
        .accessibilityIdentifier(page.rawValue + "-title")
        .accessibilityAction(named: page == .notes ? "Send saved bug reports" : "Submit bug report", open)
      if sending { ProgressView().tint(Color.cream).accessibilityLabel("Sending bug report") }
    }
    .alert("Bug report", isPresented: $drafting) {
      TextField("Context or notes (optional)", text: $notes)
      Button("Send") { submit(snapshot) }
      if pending > 0 { Button("Retry saved (\(pending))") { submit(nil) } }
      Button("Show debug controls") { snapshot = nil; notes = ""; debugControls = true }
      Button("Cancel", role: .cancel) { snapshot = nil; notes = "" }
    } message: {
      Text("Send the chat history, notebook files, and debugging details to your Mac?")
    }
    .alert("Saved bug reports", isPresented: $choosingReceiver) {
      TextField("Address and port", text: $address)
        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
      Button(pending == 0 ? "Save address" : "Send all") { sendToAddress() }
      Button("Show debug controls") { debugControls = true }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(pending == 0 ? "No saved reports. You can set the Mac’s address and port here."
           : "\(pending) saved \(pending == 1 ? "report" : "reports") on this device. Send to the Mac at this address and port?")
    }
    .alert("Bug report", isPresented: $feedback) {
      if offerNetworkSettings, let url = URL(string: UIApplication.openSettingsURLString) {
        Button("Open Settings") { openURL(url) }
      }
      if page == .notes { Button("Edit address") { choosingReceiver = true } }
      else if pending > 0 { Button("Retry") { submit(nil) } }
      Button("OK", role: .cancel) {}
    } message: { Text(message) }
    .sheet(isPresented: $debugControls) { ModelDebugSheet() }
  }
  private func open() {
    guard !sending else { return }
    offerNetworkSettings = false
    do {
      pending = try ReportOutbox.pending(in: ReportOutbox.folder(for: ws.disk)).count
      if page == .notes {
        address = (try? ReportReceiver.bundled().configured(using: preferences).address) ?? ""
        choosingReceiver = true
      } else {
        if snapshot == nil { snapshot = BugReportSnapshot(ws, preferences: preferences) }
        drafting = true
      }
    } catch {
      message = "Could not read the saved reports. " + error.localizedDescription
      feedback = true
    }
  }
  private func sendToAddress() {
    offerNetworkSettings = false
    do {
      let paired = try ReportReceiver.bundled()
      let receiver = try paired.at(address)
      preferences.debug.receiverAddresses[paired.addressPreferenceKey] = receiver.address
      if pending > 0 { submit(nil) }
    } catch {
      message = error.localizedDescription
      feedback = true
    }
  }
  private func submit(_ captured: BugReportSnapshot?) {
    guard !sending else { return }
    offerNetworkSettings = false
    sending = true
    let comment = notes, disk = ws.disk
    let folder = ReportOutbox.folder(for: disk)
    Task {
      defer { sending = false; feedback = true }
      if let captured {
        do { try await ReportOutbox.shared.save(captured, notes: comment, disk: disk) }
        catch { message = "Could not save the report on this device. " + error.localizedDescription; return }
      }
      snapshot = nil
      notes = ""
      var sent = 0
      var failure: Error?
      do {
        let receiver = try ReportReceiver.bundled().configured(using: preferences)
        let result = try await ReportOutbox.shared.deliver(from: folder, to: receiver, only: captured?.id)
        sent = result.sent
        failure = result.failure
      } catch { failure = error }
      var lines = [String]()
      if sent > 0 {
        lines.append(sent == 1 ? "Report saved in BuggedChats on your Mac." : "\(sent) reports saved in BuggedChats on your Mac.")
      }
      do {
        pending = try ReportOutbox.pending(in: folder).count
        if pending > 0 {
          lines.append("\(pending) \(pending == 1 ? "report stays" : "reports stay") on this device. Triple-tap Notes to send saved reports.")
        } else if sent == 0 { lines.append("No saved reports.") }
      } catch { lines.append("Could not read the saved reports. " + error.localizedDescription) }
      if let failure { lines.append(failure.localizedDescription) }
      if let error = failure as? URLError, [.notConnectedToInternet, .dataNotAllowed].contains(error.code) {
        offerNetworkSettings = true
        lines.append("Check that this device is on the Mac’s network and Local Network is enabled for Mark in Settings.")
      }
      message = lines.joined(separator: "\n\n")
    }
  }
}
#endif
