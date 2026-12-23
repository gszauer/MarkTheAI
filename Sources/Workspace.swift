import SwiftUI

struct TurnActivity: Equatable {
  enum Phase { case reading, thinking, writingCall, runningTool, replying, stopping }
  var started = ContinuousClock.now
  var phase: Phase = .reading
  var tokens = 0
  var promptProgress: Progress?
}

@MainActor final class Workspace: ObservableObject {
  let clock: AppClock
  var preferences: AppPreferences { clock.preferences }
  @Published private(set) var book = Notebook()
  @Published var busy = false
  @Published var error: String?
  @Published var gate: UUID?
  @Published var released: UUID?
  @Published var modelReady = false
  @Published var loading = false
  @Published var loadFailed = false
  @Published var active: UUID?
  @Published private(set) var activity = TurnActivity()
  let loadProgress = Progress(totalUnitCount: 1000)
  let disk: NotebookDisk
  #if DEBUG
    let rewinds: RewindStore
  #endif
  private var task: Task<Void, Never>?, stickerTask: Task<Void, Never>?
  private var thoughtStarted: ContinuousClock.Instant?
  private var epoch = UUID()
  private var available = true
  private var savedFiles = [String: String]()
  init(root: URL? = nil, preferences: AppPreferences = .shared) {
    clock = AppClock(preferences: preferences)
    var standard = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[
      0
    ].appendingPathComponent("Mark Notebook")
    #if DEBUG
      if let fixture = ProcessInfo.processInfo.environment["MARK_UI_FIXTURE"],
        let id = UUID(uuidString: fixture)
      {
        standard = FileManager.default.temporaryDirectory.appendingPathComponent(id.uuidString)
      }
    #endif
    disk = NotebookDisk(root: root ?? standard)
    #if DEBUG
      rewinds = RewindStore(beside: disk.root)
    #else
      do {
        try disk.removeLegacyReplayData()
      } catch {
        self.error = "Could not remove old debugging files. " + error.localizedDescription
      }
    #endif
    do {
      if FileManager.default.fileExists(atPath: disk.root.path) {
        book = try disk.read(disk.root)
      } else {
        #if DEBUG
          if root == nil, let fixtureID = ProcessInfo.processInfo.environment["MARK_UI_FIXTURE"],
            UUID(uuidString: fixtureID) != nil,
            let json = ProcessInfo.processInfo.environment["MARK_UI_FIXTURE_FILES"]
          {
            let files = try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
            for (name, text) in files where ProtocolText.valid(name) {
              book.files[name] = text
              book.styles[name] = .forFile(name)
            }
          }
        #endif
        try disk.save(book)
      }
      savedFiles = book.files
    } catch {
      available = false
      self.error = "Could not open the notebook. " + error.localizedDescription
    }
  }
  private func persist(_ next: Notebook) throws {
    try disk.save(next, reusing: savedFiles)
    savedFiles = next.files
  }
  func prepare() async {
    guard !loading, !modelReady else { return }
    loadFailed = false
    loadProgress.completedUnitCount = 0
    loading = true
    defer { loading = false }
    do {
      try await MarkEngine.shared.prepare(progress: loadProgress)
      modelReady = true
    } catch {
      loadFailed = true
      self.error = error.localizedDescription
    }
  }
  func recoverStickers() async {
    let generation = epoch
    for turn in book.turns where turn.reachedEcho && turn.sticker == nil {
      guard let label = try? await StickerEngine.shared.classify(turn.trace), generation == epoch,
        let i = book.turns.firstIndex(where: { $0.id == turn.id })
      else { continue }
      book.classify(turn: i, as: label)
      do { try persist(book) } catch {
        self.error = error.localizedDescription
        return
      }
    }
  }
  @discardableResult func change(_ body: (inout Notebook) throws -> Void) -> Bool {
    guard available, !busy else { return false }
    do {
      var next = book
      try body(&next)
      #if DEBUG
        if next.replay?.turn != next.turns.last?.id { next.replay = nil }
      #endif
      try persist(next)
      #if DEBUG
        if next.turns.isEmpty && !book.turns.isEmpty { rewinds.clear() }
      #endif
      book = next
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func restore(_ url: URL) {
    guard !busy else { return }
    let access = url.startAccessingSecurityScopedResource()
    defer { if access { url.stopAccessingSecurityScopedResource() } }
    do {
      var failure: Error?
      var restored: Notebook?
      var coordination: NSError?
      NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordination) {
        selected in
        do { restored = try disk.replacing(with: selected) } catch { failure = error }
      }
      if let problem = failure ?? coordination { throw problem }
      guard let restored else { throw MarkError("Files could not open this folder.") }
      epoch = UUID()
      #if DEBUG
        rewinds.clear()
      #endif
      savedFiles = restored.files
      book = restored
      available = true
      Task { await recoverStickers() }
    } catch { self.error = error.localizedDescription }
  }
  func snapshot() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathComponent("Mark Notebook")
    try disk.write(book, at: url)
    return url
  }
  func shareNote(_ name: String) throws -> URL {
    guard let text = book.files[name], ProtocolText.valid(name) else {
      throw MarkError("This note no longer exists.")
    }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name)
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
  #if DEBUG
    func advanceTime(_ unit: Calendar.Component) {
      objectWillChange.send()
      clock.advance(unit)
    }
  #endif
  func editNote(_ name: String, _ content: String) {
    change { b in
      b.files[name] = content
      b.styles[name, default: .forFile(name)].modified = clock.now()
    }
  }
  #if DEBUG
    func canRewind(to id: UUID) -> Bool { rewinds.has(id) || book.replay?.turn == id }
    /// The chat and the notes as they were just before a message. That message and everything after it are gone.
    func rewound(to id: UUID) throws -> Notebook {
      guard let index = book.turns.firstIndex(where: { $0.id == id }) else {
        throw MarkError("This message is no longer in the chat.")
      }
      var past = book
      if rewinds.has(id) {
        (past.files, past.styles) = try rewinds.load(id)
      } else if let replay = book.replay, replay.turn == id {
        past.files = replay.files
        past.styles = past.styles.filter { replay.files[$0.key] != nil }
        for name in replay.files.keys where past.styles[name] == nil { past.styles[name] = .forFile(name) }
      } else {
        throw MarkError("Mark has no copy of your notes from before this message.")
      }
      past.turns.removeSubrange(index...)
      let kept = Set(past.turns.map(\.id))
      past.appMessages = past.appMessages.filter { kept.contains($0.key) }
      past.replay = nil
      return past
    }
    /// Goes back to just before a message and sends it again with new words. A reply still being written stops first.
    func edit(_ id: UUID, to input: String) {
      func resend() {
        do { startTurn(input, source: .keyboard, at: nil, from: try rewound(to: id)) }
        catch { self.error = error.localizedDescription }
      }
      guard busy else { return resend() }
      let running = task
      stop()
      Task {
        await running?.value
        resend()
      }
    }
  #endif
  func send(_ input: String, source: Exchange.Source = .keyboard, at date: Date? = nil) {
    startTurn(input, source: source, at: date, from: book)
  }
  private func startTurn(_ input: String, source: Exchange.Source, at date: Date?, from notebook: Notebook) {
    let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !busy, available, !input.isEmpty else { return }
    let now = date ?? clock.now()
    let settings = GenerationSettings(preferences: preferences)
    let turn = Exchange(started: now, stamp: MarkDates.stamp(now), source: source, user: input, generation: settings)
    let history: [Exchange]
    let files: [String: String]
    do {
      var next = notebook
      history = Array(next.turns.lazy.filter { $0.state == .complete }.suffix(settings.previousTurns))
      files = next.files
      next.turns.append(turn)
      #if DEBUG
        next.replay = Notebook.Replay(turn: turn.id, files: files)
        try rewinds.save(turn.id, files: files, styles: next.styles)
      #endif
      try persist(next)
      book = next
    } catch {
      self.error = error.localizedDescription
      return
    }
    busy = true
    activity = TurnActivity()
    active = turn.id
    released = nil
    gate = nil
    task = Task {
      var state = Exchange.State.complete
      var failedCall: FailedToolCall?
      do {
        try await MarkEngine.shared.generate(
          previous: history, current: turn, files: files, limit: settings.previousTurns,
          toolCallLimit: settings.toolCallLimit, sampling: settings.sampling
        ) { [weak self] event, tokens in
          try Task.checkCancellation()
          try await self?.receive(event, for: turn.id, tokens: tokens)
        }
      } catch is CancellationError { state = .stopped } catch let failure as FailedToolCall {
        state = .failed
        failedCall = failure
      } catch {
        state = .failed
        self.error = error.localizedDescription
      }
      guard active == turn.id, let i = book.turns.firstIndex(where: { $0.id == turn.id }) else {
        return
      }
      finishThinking(in: i)
      if state == .complete { await stickerTask?.value }
      if let failedCall {
        book.turns[i].finishTool(failedCall.step)
        book.appMessages[turn.id] = AppAssistantMessage(afterTurn: turn.id, date: clock.now(), text: failedCall.notice)
      }
      book.turns[i].state = state
      if state == .failed { book.turns[i].failure = failedCall?.step.result ?? self.error }
      book.turns[i].finished = clock.now()
      do { try persist(book) } catch { self.error = error.localizedDescription }
      gate = nil
      busy = false
      active = nil
      task = nil
    }
  }
  func stop() {
    guard busy else { return }
    activity.promptProgress?.cancel()
    if let i = book.turns.indices.last { finishThinking(in: i) }
    activity.phase = .stopping
    task?.cancel()
  }
  private func finishThinking(in index: Int) {
    guard let start = thoughtStarted else { return }
    book.turns[index].thoughtSeconds = start.duration(to: .now) / .seconds(1)
    thoughtStarted = nil
  }
  private func receive(_ event: ModelEvent, for id: UUID, tokens: Int) throws {
    try Task.checkCancellation()
    guard active == id, let i = book.turns.indices.last, book.turns[i].id == id else {
      throw CancellationError()
    }
    let phase: TurnActivity.Phase
    var promptProgress: Progress?
    switch event {
    #if DEBUG
    case .debugPrompt(let prompt):
      book.replay?.prompt = prompt
      // Keep the exact input even if iOS terminates the app during decoding.
      try? prompt.write(to: disk.root.appendingPathComponent(".last-prompt"), atomically: true, encoding: .utf8)
      return
    #endif
    case .preparing(let progress):
      phase = .reading
      promptProgress = progress
    case .thought(let value):
      if thoughtStarted == nil { thoughtStarted = .now }
      phase = .thinking
      book.turns[i].thought = value
    case .beganCall(let thought):
      finishThinking(in: i)
      phase = .writingCall
      book.turns[i].thought = thought
      book.turns[i].pendingCall = ""
    case .callDraft(let text):
      phase = .writingCall
      book.turns[i].pendingCall = text
    case .runningTool(let text):
      phase = .runningTool
      book.turns[i].pendingCall = text
    case .tool(let step, let files):
      phase = .reading
      var next = book
      let changes = files.keys.filter { files[$0] != book.files[$0] }
      let command =
        step.call.split(separator: "\n").first?.split(separator: " ").map(String.init) ?? []
      if command.count == 3 && command[0] == "rename", files[command[1]] == nil,
        let style = next.styles[command[1]]
      {
        next.styles[command[2]] = style
      }
      next.files = files
      next.styles = next.styles.filter { files[$0.key] != nil }
      for name in changes {
        next.styles[name, default: .forFile(name, createdBy: book.files[name] == nil ? id : nil)]
          .modified = clock.now()
      }
      next.turns[i].finishTool(step)
      try persist(next)
      book = next
    case .echo(let trace):
      finishThinking(in: i)
      phase = .replying
      book.turns[i].thought = trace.components(separatedBy: "<|assistant|>").last ?? trace
      book.turns[i].reachedEcho = true
      gate = id
      try persist(book)
      let generation = epoch
      stickerTask = Task {
        do {
          let label = try await StickerEngine.shared.classify(trace)
          guard epoch == generation, let index = book.turns.firstIndex(where: { $0.id == id })
          else { return }
          book.classify(turn: index, as: label)
          try persist(book)
          if label > 0 { try? await Task.sleep(for: .milliseconds(110)) }
        } catch { self.error = "Sticker classification failed. " + error.localizedDescription }
        if active == id { released = id }
      }
    case .reply(let text):
      phase = .replying
      book.turns[i].reply = text
    }
    activity = TurnActivity(started: activity.started, phase: phase, tokens: tokens, promptProgress: promptProgress)
  }
}
