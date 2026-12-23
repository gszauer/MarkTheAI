import Combine
import Foundation

/// Shared by all windows. The file sits beside the notebook so imports, exports
/// and notebook resets never include or replace device preferences.
final class AppPreferences: ObservableObject {
  struct Values: Codable, Equatable {
    var love = false
    var scanlines = false
    var stickers = true
    var thinking = true
    var toolcalls = true
    var autoFinish = false

    #if DEBUG
      var debug: DebugSettings?
    #endif
  }

  #if DEBUG
    struct DebugSettings: Codable, Equatable {
      var enabled = false
      var turns = GenerationSettings.defaultHistory
      var toolCallLimit = GenerationSettings.defaultToolCallLimit
      var temperature = Double(MarkSampling().temperature)
      var timeOffset: TimeInterval = 0
      var requestedLocalNetwork = false
      var receiverAddresses: [String: String] = [:]
    }

    var debug: DebugSettings {
      get { values.debug ?? DebugSettings() }
      set { values.debug = newValue }
    }
  #endif

  static let shared: AppPreferences = {
    #if DEBUG
      let env = ProcessInfo.processInfo.environment
      if let fixture = env["MARK_UI_FIXTURE"], let id = UUID(uuidString: fixture) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString + ".json")
        let preferences = AppPreferences(file: file)
        if env["MARK_UI_DEBUG"] == "1" { preferences.debug.enabled = true }
        return preferences
      }
    #endif
    return AppPreferences(file: URL.applicationSupportDirectory.appendingPathComponent("settings.json"))
  }()

  private let file: URL
  @Published private(set) var issue: String?
  @Published var values: Values {
    didSet {
      guard values != oldValue else { return }
      do {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file, options: .atomic)
        issue = nil
      } catch {
        issue = "Could not save settings. " + error.localizedDescription
      }
    }
  }

  init(file: URL) {
    self.file = file
    do {
      values = try JSONDecoder().decode(Values.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      values = Values()
    } catch {
      values = Values()
      issue = "Could not load settings. " + error.localizedDescription
    }
  }
}
