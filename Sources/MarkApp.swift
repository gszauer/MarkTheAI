import AppIntents
import SwiftUI

/// A request from outside the app, such as the Action button, to open Talk already listening.
@MainActor final class QuickTalk: ObservableObject {
  static let shared = QuickTalk()
  @Published var pending = false
}

/// "Talk to Mark": opens Mark in Talk, listening. It is offered to Shortcuts, Siri and the Action button.
struct TalkToMarkIntent: AppIntent {
  static let title: LocalizedStringResource = "Talk to Mark"
  static let description = IntentDescription("Opens Mark in Talk, already listening.")
  static let openAppWhenRun = true
  @MainActor func perform() async throws -> some IntentResult {
    QuickTalk.shared.pending = true
    return .result()
  }
}

struct MarkShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: TalkToMarkIntent(),
      phrases: ["Talk to \(.applicationName)", "Start \(.applicationName) listening"],
      shortTitle: "Talk to Mark", systemImageName: "waveform")
  }
}

@main struct MarkApp: App {
  @StateObject private var workspace = Workspace()
  var body: some Scene {
    WindowGroup { Home().environmentObject(workspace).environmentObject(workspace.preferences) }
  }
}

private extension EnvironmentValues {
  // The minimum deployment version predates the Duo.
  var markBarEdge: HorizontalEdge? {
    if #available(iOS 27.1, *) { return toolbarVerticalEdge }
    return nil
  }
}

enum DuoBar {
  // Only the compact outer display uses the side controls. A regular iPhone
  // or a narrow Mac window has no vertical toolbar edge.
  static func useSide(edge: HorizontalEdge?, sizeClass: UserInterfaceSizeClass?, width: CGFloat) -> Bool {
    edge == .trailing && sizeClass == .compact && width >= 44
  }

  static func firstKeyTop(size: CGSize, width: CGFloat, fadeEnd: CGFloat, occlusions: [CGRect]) -> CGFloat {
    let side = CGRect(x: size.width - width, y: 0, width: width, height: size.height)
    let bottom = occlusions.filter { $0.intersects(side) && $0.minY < size.height / 2 }
      .map(\.maxY).max()
    // Leave a gap below the status items, and keep the keys clear of the halftone.
    // During a display transition the system can briefly report no regions.
    return max(fadeEnd, bottom ?? 200) + 14
  }
}

struct Home: View {
  @EnvironmentObject private var preferences: AppPreferences
  @EnvironmentObject var ws: Workspace
  @StateObject private var voice = Voice()
  @ObservedObject private var quick = QuickTalk.shared
  private var lines: Bool { preferences.values.scanlines }
  @Environment(\.scenePhase) private var phase
  @Environment(\.markBarEdge) private var barEdge
  @Environment(\.horizontalSizeClass) private var horizontalSizeClass
  @State private var page = Page.chat
  @State private var chatID = UUID()
  @State private var settings = false
  @State private var search = false
  @State private var query = ""
  @State private var newNote = false
  @State private var editor: String?
  @State private var editingSpeech = false
  @State private var speechDraft = ""
  @State private var editingNote = false
  @State private var sideActionsFrame: CGRect = .zero
  @FocusState private var composing: Bool
  @StateObject private var keyboard = SoftKeyboard()
  /// The deck gives way only to an on-screen keyboard, not to typing as such: on a Mac the deck stays.
  private var typingOverDeck: Bool { composing && keyboard.shown }
  var p: Palette { Palette(love: preferences.values.love) }
  var body: some View {
    GeometryReader { geo in
      let sideWidth = geo.safeAreaInsets.trailing
      let side = DuoBar.useSide(edge: barEdge, sizeClass: horizontalSizeClass, width: sideWidth)
      let layout = DeckLayout(width: geo.size.width, barWidth: side ? sideWidth : 0)
      ZStack(alignment: .top) {
        Backdrop(p: p)
        if ws.modelReady {
          if let name = editor, ws.book.files[name] != nil {
            NoteEditor(
              name: name, p: p, editing: $editingNote,
              close: {
                editor = nil
                editingNote = false
              },
              renamed: { editor = $0 }, top: geo.safeAreaInsets.top)
          } else {
            VStack(spacing: 0) {
              header(top: geo.safeAreaInsets.top, side: side)
              if search && page != .talk {
                SearchField(title: "Search " + page.rawValue.capitalized, p: p, text: $query)
                  .padding(.vertical, SearchField.gap)
                  .zIndex(3)
              }
              switch page {
              case .chat:
                Chat(
                  p: p, query: query, barWidth: layout.barWidth, sideActionsBottom: sideActionsFrame.maxY,
                  focus: $composing, talk: { switchTo(.talk) },
                  open: { editor = $0 }).id(chatID)
              case .notes: Notes(p: p, query: query, open: { editor = $0 })
              case .talk:
                Talk(p: p, voice: voice, send: sendVoice, edit: editSpeech, deck: layout,
                     clearance: Self.halftoneBelowHeader(top: geo.safeAreaInsets.top, lines: lines),
                     settingsFrame: sideActionsFrame)
              }
              if !typingOverDeck {
                // In Chat the message bar overlaps the deck down to where its keys begin, whatever the width.
                let deck = Deck.height(width: geo.size.width)
                Deck(page: page, p: p, insets: geo.safeAreaInsets, layout: layout, select: switchTo)
                  .frame(height: deck)
                  .padding(.top, page == .chat ? -deck * Deck.keysTop : (page == .talk ? -18 : 0))
                  .zIndex(-1)
              }
            }.ignoresSafeArea(.container, edges: typingOverDeck ? [] : .bottom).coordinateSpace(.named("screen"))
              .overlay {
                if #available(iOS 27.1, *), side {
                  sideActions(width: sideWidth, top: geo.safeAreaInsets.top)
                }
              }
          }
        } else {
          VStack(spacing: 12) {
            Spacer()
            Art("cassette-" + p.name).aspectRatio(392 / 370, contentMode: .fit).frame(maxWidth: 390)
            if ws.loadFailed {
              Button("Retry loading") { Task { await ws.prepare() } }.buttonStyle(PanelKey(p: p))
                .padding(.horizontal, 48)
            } else {
              ModelLoadMeter(p: p, progress: ws.loadProgress)
                .frame(maxWidth: 290).frame(height: 78)
            }
            Spacer()
          }.transition(.opacity)
        }
      }.animation(.easeInOut(duration: 0.35), value: ws.modelReady)      // the loading screen fades into the app, without a flash
        // Ask for light system indicators over the dark side area. Keep the
        // existing appearance of Mark's controls, sheets and text fields.
        .environment(\.colorScheme, ws.modelReady ? .light : .dark)
        .preferredColorScheme(!ws.modelReady || (side && editor == nil) ? .dark : .light)
    }.tint(p.accent)
      #if DEBUG
      .task(id: phase) {
        if phase == .active { await DebugLaunchPermissions.requestIfNeeded(preferences: preferences) }
      }
      #endif
      .task {
        // Unit tests run inside the app; they do not need Mark loaded, and loading him costs 1.7 GB.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        await ws.prepare()
        await ws.recoverStickers()
      }
      .onChange(of: quick.pending) { _, _ in openTalkIfAsked() }
      .onChange(of: ws.modelReady) { _, _ in openTalkIfAsked() }
      .onChange(of: ws.busy) { _, _ in openTalkIfAsked() }
      .onChange(of: phase) { _, _ in openTalkIfAsked() }
      .onAppear {
        #if DEBUG
          if ProcessInfo.processInfo.environment["MARK_UI_QUICK_TALK"] == "1" { quick.pending = true }
        #endif
        openTalkIfAsked()
      }
      .onChange(of: preferences.values.autoFinish) { _, enabled in
        voice.autoFinish = enabled
        if !enabled { voice.cancelAutoSend() }
      }
      .onChange(of: phase) { _, s in
        guard page == .talk else { return }
        // The first system microphone prompt can temporarily deactivate the scene.
        if s == .background || (s == .inactive && voice.startup != .permission) { voice.interrupt() }
      }
      .onChange(of: ws.error) { _, error in
        if page == .talk && error != nil { voice.interrupt() }
      }
      .accessibilityHidden(settings)
      .overlay {
        if settings { SettingsView(close: { settings = false }, reset: resetData).environmentObject(ws) }
      }
      .sheet(isPresented: $newNote) {
        CreateNote(p: p) { name in
          newNote = false
          editingNote = true
          editor = name
        }.environmentObject(ws)
      }
      .fullScreenCover(isPresented: $editingSpeech) {
        SpeechEditor(text: $speechDraft, p: p, scanlines: lines) {
          voice.edited(speechDraft)
          editingSpeech = false
        }
      }
      .alert(
        "Mark", isPresented: Binding(get: { ws.error != nil }, set: { if !$0 { ws.error = nil } })
      ) {
        Button("OK") { ws.error = nil }
      } message: {
        Text(ws.error ?? "")
      }
  }
  // The header ends 112 points below the top of the screen, whatever the top inset. The band reaches at least 106 points
  // below the inset, and always to just above the search field's lower edge, so the field sits across the band's edge
  // with any inset, including none, as in a window on a Mac.
  static func headerHeight(top: CGFloat) -> CGFloat { max(46, 112 - top) }
  static func bandHeight(top: CGFloat) -> CGFloat {
    top + max(106, headerHeight(top: top) + SearchField.gap + SearchField.height - 3)
  }
  /// Where the band's halftone ends, as a share of its height, measured from the art: the dots reach further than the lines.
  static func halftoneEnd(lines: Bool) -> CGFloat { lines ? 0.734 : 0.856 }
  /// How far the band's halftone reaches below the header.
  static func halftoneBelowHeader(top: CGFloat, lines: Bool) -> CGFloat {
    bandHeight(top: top) * halftoneEnd(lines: lines) - (top + headerHeight(top: top))
  }
  private var newNoteKey: some View {
    Key(icon: "plus", label: "New note") { newNote = true }.disabled(ws.busy)
  }

  @ViewBuilder private func pageActions(side: Bool) -> some View {
    if page == .notes && !side {
      newNoteKey
    } else {
      Key(icon: "gear", label: "Settings") {
        if page == .talk { voice.interrupt() }
        composing = false
        settings = true
      }
    }
    if page == .talk {
      if !side {
        Key(icon: "x", label: "Close Talk", fill: p.hot, ink: p.hotInk) { switchTo(.chat) }
      }
    } else {
      Key(icon: "search", label: "Search " + page.rawValue.capitalized,
          fill: p.hot, ink: p.hotInk, latched: search) {
        search.toggle()
        query = ""
      }
    }
    if page == .notes && side { newNoteKey }
  }

  @available(iOS 27.1, *)
  private func sideActions(width: CGFloat, top: CGFloat) -> some View {
    GeometryReader { full in
      let y = DuoBar.firstKeyTop(
        size: full.size, width: width,
        fadeEnd: Self.bandHeight(top: top) * Self.halftoneEnd(lines: lines),
        occlusions: full.reservedRegions(kind: .occlusion).map(\.frame))
      VStack(spacing: 18) { pageActions(side: true) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sideActionsFrame = $0 }
        .frame(width: width)
        .padding(.top, y)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
    // Read the regions in the full window, including the status area. The
    // keyboard should only resize the conversation, never the side controls.
    .ignoresSafeArea()
  }

  func header(top: CGFloat, side: Bool) -> some View {
    let height = Self.headerHeight(top: top)
    return ZStack {
      HeaderBand(name: "band-" + p.name + "-" + (lines ? "lines" : "dots"),
                 top: top, height: Self.bandHeight(top: top))
      HStack(spacing: 12) {
        #if DEBUG
        if page == .talk {
          MarkTitle(text: page.rawValue.capitalized).debugTitle(onOpen: { voice.interrupt() })
            .accessibilityIdentifier("talk-title")
        }
        else { BugReportTitle(page: page, preferences: preferences) }
        #else
        MarkTitle(text: page.rawValue.capitalized).accessibilityIdentifier(page.rawValue + "-title")
        #endif
        Spacer()
        if !side { pageActions(side: false) }
      }.padding(.horizontal, 16)
      if page == .talk {
        HStack {
          Circle().fill(voice.recording ? Color.pink : Color.muted).frame(width: 8, height: 8)
          Text(String(format: "%d:%02d", voice.seconds / 60, voice.seconds % 60))
            .monospacedDigit()
        }.font(.system(size: 16, weight: .bold, design: .monospaced)).tracking(0.9)
          .padding(.horizontal, 10).padding(.vertical, 7)
          .background(Color(hex: 0x0d0618), in: RoundedRectangle(cornerRadius: 10))
          .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(hex: 0x3d2760), lineWidth: 2))
          .background(RoundedRectangle(cornerRadius: 10).stroke(Color.edge, lineWidth: 5))
          .foregroundStyle(.white).allowsHitTesting(false)
          .accessibilityElement(children: .combine).accessibilityIdentifier("talk-timer")
          .padding(.trailing, side ? 16 : 0)
          .frame(maxWidth: .infinity, alignment: side ? .trailing : .center)
      }
    }.padding(.bottom, 4).frame(height: height).zIndex(2)
  }
  private func resetData() {
    guard ws.change({ $0 = Notebook() }) else { return }
    #if DEBUG
      preferences.debug.timeOffset = 0
    #endif
    voice.abandon()
    query = ""
    search = false
    chatID = UUID()
    page = .chat
    settings = false
  }
  func switchTo(_ next: Page) {
    guard next != page, next != .talk || !ws.busy else { return }
    if page == .talk { voice.interrupt() }
    composing = false
    query = ""
    search = false
    page = next
    if next == .talk {
      voice.autoFinish = preferences.values.autoFinish
      voice.autoSend = { text in
        if phase == .active { submitVoice(text) }
      }
      if voice.text.isEmpty && !voice.finishing { voice.start() }
    }
  }
  /// Opens Talk and starts listening once Mark is loaded, the app is in front and no turn is running. Starting the
  /// microphone while the app is still becoming active would be interrupted at once.
  func openTalkIfAsked() {
    guard quick.pending, ws.modelReady, phase == .active, !ws.busy else { return }
    quick.pending = false
    settings = false
    editingSpeech = false
    editingNote = false
    editor = nil
    if page != .talk { switchTo(.talk) }
    voice.start()
  }
  func sendVoice() {
    guard page == .talk, !voice.finishing, !voice.text.isEmpty else { return }
    let preview = voice.text
    Task {
      // If the final pass changed the draft, leave it in Talk for review.
      if await voice.confirmedForSend(preview) { submitVoice(preview) }
    }
  }
  func submitVoice(_ text: String) {
    guard page == .talk, !settings, !editingSpeech, !ws.busy, !text.isEmpty else { return }
    ws.send(text, source: .voice)
    guard ws.active != nil else { return }
    voice.abandon()
    switchTo(.chat)
  }
  func editSpeech() {
    let final = voice.interrupt()
    Task {
      await final?.value
      guard page == .talk, !settings, phase == .active else { return }
      speechDraft = voice.text
      editingSpeech = true
    }
  }
}

private struct SpeechEditor: View {
  @Binding var text: String
  let p: Palette, scanlines: Bool, done: () -> Void
  @FocusState private var focused: Bool
  var body: some View {
    GeometryReader { geometry in
      VStack(spacing: 0) {
        HStack {
          MarkTitle(text: "Edit").debugTitle()
          Spacer()
          Key(icon: "check", label: "Done", fill: p.hot, ink: p.hotInk, action: done)
        }.padding(.horizontal, 16).frame(height: 58).background {
          HeaderBand(name: "band-" + p.name + "-" + (scanlines ? "lines" : "dots"),
                     top: geometry.safeAreaInsets.top, height: geometry.safeAreaInsets.top + 106)
        }.zIndex(1)
        TextEditor(text: $text).scrollContentBackground(.hidden).foregroundStyle(.white)
          .font(.system(size: 25, weight: .bold)).tracking(-0.25).lineSpacing(4)
          .tint(.lime).accessibilityLabel("What you said").focused($focused)
          .padding(.horizontal, 17).padding(.top, 18)
      }
    }.background { Backdrop(p: p) }.onAppear { focused = true }
  }
}

private struct ModelLoadMeter: View {
  let p: Palette, progress: Progress
  @State private var units: Int64 = 0
  var body: some View {
    // Only the label and a spinner under it, both centered, from start to finish: nothing appears, goes or moves while
    // Mark loads. How far along the weights are is still told to VoiceOver.
    VStack(spacing: 14) {
      Tape("Loading Mark", Color.teal)
      ProgressView().tint(p.accent)
    }.frame(maxWidth: .infinity).rotationEffect(.degrees(-2))
      .accessibilityElement(children: .ignore).accessibilityLabel("Loading Mark")
      .accessibilityValue(units > 0 && units < 1000 ? "\(units / 10) percent" : "In progress")
      .accessibilityIdentifier("model-load-status")
      .onReceive(progress.publisher(for: \.completedUnitCount).removeDuplicates().receive(on: RunLoop.main)) {
        units = $0
      }
  }
}

struct TalkPanelMargins: ViewModifier {
  let barWidth: CGFloat, settingsFrame: CGRect
  @State private var panelTop: CGFloat = .infinity

  func body(content: Content) -> some View {
    // Add eight points to Talk's 16-point margins on the closed Duo.
    // If Settings reaches the panel, clear it equally on both sides.
    let besideSettings = barWidth > 0 && !settingsFrame.isEmpty && panelTop < settingsFrame.maxY + 16
    content
      .onGeometryChange(for: CGFloat.self) { barWidth > 0 ? $0.frame(in: .global).minY : 0 }
        action: { panelTop = $0 }
      .padding(.horizontal, besideSettings ? (barWidth + settingsFrame.width) / 2 : 0)
      .padding(.horizontal, barWidth > 0 ? 8 : 0)
  }
}

struct Talk: View {
  let p: Palette
  @ObservedObject var voice: Voice
  var send: () -> Void, edit: () -> Void
  let deck: DeckLayout
  let clearance: CGFloat
  var settingsFrame: CGRect = .zero
  @Environment(\.openURL) private var openURL
  @State private var row: CGRect = .zero
  private var status: String {
    if voice.startup == .permission { return "Waiting for microphone access…" }
    if voice.startup == .microphone { return "Starting microphone…" }
    if voice.finishing { return "Finishing transcript…" }
    if let seconds = voice.sendCountdown { return "Sending in \(seconds)s" }
    if let problem = voice.problem { return problem }
    if voice.transcribing && voice.text.isEmpty { return "Transcribing…" }
    if voice.recording { return "Listening…" }
    return voice.text.isEmpty ? "Paused" : "Ready to send"
  }
  var body: some View {
    // Mark's head starts just below the header's halftone: the face is drawn as large as it fits, up to 320 by 158, and its
    // art is clear above the head for a share of its height.
    // Settings sits in the center of the side bar. Leave the same clearance
    // opposite it so the face stays centered even on a narrow display.
    let keyWidth = deck.barWidth > 0 ? settingsFrame.width : 0
    let faceWidth = min(TalkFace.maxWidth, max(0, deck.width - 32 - keyWidth))
    let face = min(TalkFace.maxHeight, faceWidth / TalkFace.aspect)
    VStack(spacing: 0) {
      TalkFace(recording: voice.recording).frame(maxWidth: faceWidth, maxHeight: TalkFace.maxHeight)
        .padding(.top, max(0, clearance - face * TalkFace.clearAbove))
        .background {
          AngularGradient(colors: [.pink, .purple, .teal, .lime, .gold, .pink], center: .center)
            .frame(width: 185, height: 165).clipShape(Circle()).blur(radius: 48).opacity(0.26)
        }.accessibilityLabel(voice.recording ? "Mark listening" : "Mark paused")
        .accessibilityIdentifier("talk-face")
        .padding(.bottom, 4)
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          if voice.startup != nil || voice.finishing || (voice.transcribing && voice.text.isEmpty) {
            ProgressView().controlSize(.small).tint(p.accent)
          }
          Text(status).font(.subheadline.weight(.semibold)).foregroundStyle(Color.dim)
            .accessibilityIdentifier("voice-status")
        }
        ScrollView {
          Text(voice.text.isEmpty ? "Your words appear here." : voice.text)
            .foregroundStyle(Color.white.opacity(voice.text.isEmpty ? 0.5 : 1))
            .font(voice.text.isEmpty ? .system(size: 21, weight: .medium).italic() : .system(size: 25, weight: .bold))
            .tracking(-0.25).lineSpacing(4).multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("voice-transcript")
        }.defaultScrollAnchor(.bottom, for: .sizeChanges)
          .defaultScrollAnchor(.topLeading, for: .alignment)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
          .accessibilityIdentifier("voice-scroll")
          .contentShape(Rectangle()).onTapGesture {
            if !voice.finishing && voice.startup == nil { edit() }
          }
        HStack {
          if voice.permissionDenied {
            Button("Open Settings") {
              if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }.foregroundStyle(p.accent)
          }
          Spacer()
          Button(action: edit) {
            Label("Tap to edit", systemImage: "pencil").font(
              .custom("PermanentMarker-Regular", size: 14)
            ).foregroundStyle(Color.edge).padding(.horizontal, 14).padding(.vertical, 5)
              .background(Color.cream, in: LabelTapeShape()).rotationEffect(.degrees(-3))
              .frame(minHeight: 44).contentShape(Rectangle())
          }.buttonStyle(.plain).disabled(voice.finishing || voice.startup != nil)
        }
      }.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 10).background {
        ZStack {
          LinearGradient(
            colors: [Color(hex: 0x1b0d31), Color(hex: 0x130822), Color(hex: 0x170a2b)],
            startPoint: .top, endPoint: .bottom)
          Canvas { ctx, size in
            var points = Path()
            for x in stride(from: 0, to: size.width, by: 8) {
              for y in stride(from: 0, to: size.height, by: 8) {
                points.addEllipse(in: CGRect(x: x, y: y, width: 3, height: 3))
              }
            }
            ctx.fill(points, with: .color(Color.pink.opacity(voice.recording ? 0.28 : 0.12)))
          }.mask(
            LinearGradient(
              stops: [.init(color: .clear, location: 0.55), .init(color: .white, location: 1)],
              startPoint: .top, endPoint: .bottom))
        }.clipShape(RoundedRectangle(cornerRadius: 26))
          .background(RoundedRectangle(cornerRadius: 26).stroke(Color.edge, lineWidth: 6))
          .background(RoundedRectangle(cornerRadius: 26).fill(Color(hex: 0x352149))
            .background(RoundedRectangle(cornerRadius: 26).stroke(Color.edge, lineWidth: 6)).offset(y: 8))
      }
      .overlay(
        RoundedRectangle(cornerRadius: 26).strokeBorder(
          voice.recording ? Color.lime : Color(hex: 0x3d2760), lineWidth: 2))
      .modifier(TalkPanelMargins(barWidth: deck.barWidth, settingsFrame: settingsFrame))
      // The three keys stand over the Chat, Talk and Notes keys of the deck below, in the same three columns: the row is
      // measured where it lies on the screen, and padded in to where the deck's keys begin and end.
      HStack(spacing: 0) {
        control("Clear", "restart", Color.plum) { voice.clear() }
          .disabled(voice.seconds == 0 && voice.text.isEmpty).frame(maxWidth: .infinity)
        if voice.sendCountdown != nil {
          control("Keep draft", "pause", Color.plum) { voice.cancelAutoSend() }.frame(maxWidth: .infinity)
        } else {
          control(
            voice.recording ? "Pause" : (voice.text.isEmpty ? "Record" : "Resume"),
            voice.recording ? "pause" : "mic", voice.recording ? Color.plum : Color.cream
          ) {
            if voice.recording { voice.interrupt() } else { voice.start() }
          }.frame(maxWidth: .infinity)
        }
        control("Send", "send", voice.text.isEmpty ? Color.plum : p.accent, action: send)
          .disabled(voice.text.isEmpty).frame(maxWidth: .infinity)
      }.padding(.leading, max(0, deck.keyInset - row.minX))
        .padding(.trailing, max(0, row.maxX - (deck.fullWidth - deck.keyInset))).frame(maxWidth: .infinity)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("screen")) } action: { row = $0 }
        .disabled(voice.finishing || voice.startup != nil).padding(.horizontal, 16).padding(.top, 30)
    }.padding(.horizontal, 16)
      .padding(.trailing, -deck.barWidth)
  }
  func control(_ name: String, _ icon: String, _ color: Color, action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      DemoGlyph(icon, size: 25).frame(width: 66, height: 62)
    }.buttonStyle(VoiceControlStyle(name: name, key: Raised(
      fill: color, ink: name == "Clear" ? p.hot : (color == p.accent ? p.accentInk : (color == Color.plum ? Color.cream : Color.edge)),
      radius: 34, lift: 6))).accessibilityLabel(name)
  }
}

private struct TalkFace: View {
  static let aspect: CGFloat = 320.0 / 180, maxWidth: CGFloat = 320, maxHeight: CGFloat = 158
  /// The art is clear above Mark's head for this share of its height (27 of its 360 rows).
  static let clearAbove: CGFloat = 27.0 / 360
  let recording: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  var body: some View {
    Color.clear.aspectRatio(Self.aspect, contentMode: .fit).overlay {
      if recording {
        ZStack {
          Art("face-listening")
          ListeningReels(rotating: !reduceMotion)
          Art("face-label")
        }
      } else {
        Art("face-paused")
      }
    }
    .accessibilityElement(children: .ignore)
  }
}

private struct ListeningReels: UIViewRepresentable {
  let rotating: Bool
  func makeUIView(context: Context) -> ReelView { ReelView() }
  func updateUIView(_ view: ReelView, context: Context) { view.setRotating(rotating) }

  final class ReelView: UIView {
    private let reels = [CALayer(), CALayer()]
    private let tilt = -2.0 * Double.pi / 180
    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      let url = Bundle.main.url(forResource: "face-reel", withExtension: "png", subdirectory: "Art")
      let image = url.flatMap { UIImage(contentsOfFile: $0.path)?.cgImage }
      for reel in reels {
        reel.contents = image
        reel.setAffineTransform(CGAffineTransform(rotationAngle: tilt))
        layer.addSublayer(reel)
      }
    }
    required init?(coder: NSCoder) { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      // Reel centers in the demo's 320 × 180 face plate after its two-degree tilt.
      let centers = [CGPoint(x: 117.562, y: 99.572), CGPoint(x: 203.212, y: 96.581)]
      let scale = bounds.width / 320
      let side = 52 * (242.0 / 240) * scale
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for (reel, center) in zip(reels, centers) {
        reel.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        reel.position = CGPoint(x: center.x * scale, y: center.y * scale)
      }
      CATransaction.commit()
    }
    func setRotating(_ rotating: Bool) {
      guard rotating != (reels[0].animation(forKey: "spin") != nil) else { return }
      if rotating {
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = tilt
        spin.toValue = tilt + 2 * Double.pi
        spin.duration = 3.2
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        spin.repeatCount = .infinity
        for reel in reels { reel.add(spin, forKey: "spin") }
      } else {
        for reel in reels { reel.removeAnimation(forKey: "spin") }
      }
    }
  }
}

private struct VoiceControlStyle: ButtonStyle {
  let name: String, key: Raised
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    VStack(spacing: 7) {
      Text(name.uppercased()).font(.custom("Bungee-Regular", size: 11)).foregroundStyle(Color.dim)
      key.makeBody(configuration: configuration)
    }.contentShape(Rectangle()).opacity(enabled ? 1 : 0.48)
  }
}
