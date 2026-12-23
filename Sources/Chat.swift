import SwiftUI
import GameController

struct Chat: View {
  @EnvironmentObject var ws: Workspace
  let p: Palette, query: String
  let barWidth: CGFloat, sideActionsBottom: CGFloat
  var focus: FocusState<Bool>.Binding
  var talk: () -> Void, open: (String) -> Void
  @EnvironmentObject private var preferences: AppPreferences
  private var stickers: Bool { preferences.values.stickers }
  private var thinking: Bool { preferences.values.thinking }
  private var toolcalls: Bool { preferences.values.toolcalls }
  @State private var draft = ""
  @State private var shown = 60
  @State private var followOutput = true
  @State private var nearBottom = true
  @State private var scrollingByHand = false
  #if DEBUG
    @State private var editing: UUID?
    private var canEdit: Bool { preferences.debug.enabled }
    @State private var heldDraft = ""  // What was in the box before editing started.
  #endif
  @State private var toast: String?
  @State private var toastTask: Task<Void, Never>?
  var matches: [Exchange] {
    guard !query.isEmpty else { return ws.book.turns }
    return ws.book.turns.filter {
      ($0.user + "\n" + $0.reply + "\n" + (ws.book.appMessages[$0.id]?.text ?? ""))
        .localizedCaseInsensitiveContains(query)
    }
  }
  private static func dayLabel(_ date: Date) -> String {
    let day = Calendar.current.component(.day, from: date)
    let ordinal = NumberFormatter()
    ordinal.locale = Locale(identifier: "en_US")
    ordinal.numberStyle = .ordinal
    return MarkDates.formatter("EEEE, MMMM").string(from: date) + " " + (ordinal.string(from: day as NSNumber) ?? String(day))
  }
  var body: some View {
    let all = matches
    let visible = Array(all.suffix(shown))
    #if DEBUG
      let cut = editing.flatMap { id in visible.firstIndex { $0.id == id } }
    #endif
    return VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            if all.count > shown {
              Button("Earlier messages") { shown += 60 }.foregroundStyle(.white).frame(
                maxWidth: .infinity)
            }
            if visible.isEmpty && !query.isEmpty {
              Text("No messages found")
                .foregroundStyle(Color.dim).frame(maxWidth: .infinity).padding(.top, 42)
            }
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, t in
              // A lazy row needs one stable child, including when a day stamp is added.
              VStack(alignment: .leading, spacing: 14) {
                if index == 0
                  || !Calendar.current.isDate(visible[index - 1].started, inSameDayAs: t.started)
                {
                  Tape(Self.dayLabel(t.started), p.hot).frame(
                    maxWidth: .infinity)
                }
                VStack(alignment: .leading, spacing: 10) {
                  let live = ws.active == t.id
                  #if DEBUG
                    let undone = cut.map { index >= $0 } ?? false
                    Bubble(text: t.user, p: p, user: true, query: query, copy: copy, edit: canEdit ? { edit(t) } : nil)
                      .opacity(undone && editing != t.id ? 0.35 : 1)
                  #else
                    Bubble(text: t.user, p: p, user: true, query: query, copy: copy)
                  #endif
                  Group {
                    ForEach(t.steps) { step in
                      Thought(value: step.thought, live: live, showText: thinking, seconds: step.thoughtSeconds)
                      if toolcalls {
                        if let calls = step.fileCalls {
                          ForEach(calls, id: \.call) { child in
                            CallCard(call: child.call, result: child.result, live: live, open: open, files: Set(ws.book.files.keys))
                          }
                        } else {
                          CallCard(call: step.call, result: step.result, live: live,
                                   failed: ws.book.appMessages[t.id] != nil && t.steps.last?.id == step.id,
                                   open: open, files: Set(ws.book.files.keys))
                        }
                      }
                    }
                    Thought(value: t.thought, live: live, showText: thinking, seconds: t.thoughtSeconds,
                            isThinking: live && ws.activity.phase == .thinking)
                    if toolcalls, let call = t.pendingCall, !call.isEmpty {
                      CallCard(call: call, result: nil, live: live, open: open, files: [])
                    }
                    if stickers, let id = t.sticker, id > 0 {
                      StickerLink(id: id, p: p) {
                        Art("sticker-" + String(id)).scaledToFit().frame(width: 128, height: 128)
                          .rotationEffect(.degrees(-5))
                      }
                    }
                    if !t.reply.isEmpty && (!stickers || ws.gate != t.id || ws.released == t.id) {
                      Bubble(text: t.reply, p: p, user: false, query: query, copy: copy)
                    }
                    if let message = ws.book.appMessages[t.id] {
                      Bubble(text: message.text, p: p, user: false, copy: copy)
                        .accessibilityIdentifier("app-assistant-message")
                    } else if t.state == .stopped || t.state == .failed {
                      Text(t.state == .stopped ? "Stopped" : "Turn interrupted").font(.caption.italic())
                        .foregroundStyle(Color.muted)
                    }
                  }
                  #if DEBUG
                  .opacity(undone ? 0.35 : 1)
                  #endif
                }
              }
            }
            Color.clear.frame(height: 1).id("end")
          }.padding(.horizontal, 15).padding(.top, 40).padding(.bottom, 14)
        }.scrollDismissesKeyboard(.interactively)
          .defaultScrollAnchor(.bottom, for: .initialOffset)
          // Follow actual layout changes. Repeated scrollTo calls while the lazy
          // stack is measuring live cards can leave the viewport past its last row.
          .defaultScrollAnchor(followOutput && query.isEmpty ? .bottom : nil, for: .sizeChanges)
          .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.visibleRect.maxY >= geometry.contentSize.height - 36
          } action: { _, atBottom in
            nearBottom = atBottom
          }
          .onScrollPhaseChange { _, phase in
            switch phase {
            case .tracking, .interacting, .decelerating:
              scrollingByHand = true
              followOutput = false
            default:
              if scrollingByHand { followOutput = nearBottom }
              scrollingByHand = false
            }
          }
          .onChange(of: ws.active) { _, id in
            if id != nil && query.isEmpty {
              followOutput = true
              proxy.scrollTo("end", anchor: .bottom)
            }
          }
      }
      .overlay(alignment: .bottom) {
        if let toast {
          Tape(toast, .lime).padding(.bottom, 14).allowsHitTesting(false)
            .transition(.move(edge: .bottom).combined(with: .opacity)).accessibilityIdentifier("toast")
        }
      }
      #if DEBUG
        .onChange(of: canEdit) { _, on in
          if !on && editing != nil { cancelEdit() }
        }
        .onChange(of: ws.book.turns.count) { _, _ in
          if let id = editing, !ws.book.turns.contains(where: { $0.id == id }) { cancelEdit() }
        }
      #endif
      if let turn = ws.book.turns.last, ws.active == turn.id {
        LiveStatus(
          p: p, turn: turn, activity: ws.activity, showTool: toolcalls,
          choosingSticker: stickers && ws.gate == turn.id && ws.released != turn.id)
      }
      #if DEBUG
        if editing != nil {
          HStack(spacing: 10) {
            Image(systemName: "pencil").foregroundStyle(p.accent).accessibilityHidden(true)
            Text("Sending goes back to this message. Later messages and note changes are undone.")
              .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Cancel", action: cancelEdit).bold().foregroundStyle(p.accent)
              .accessibilityIdentifier("cancel-edit")
          }.font(.caption).foregroundStyle(Color.cream).padding(.horizontal, 18).padding(.vertical, 6)
        }
      #endif
      ComposerRow(barWidth: barWidth, sideActionsBottom: sideActionsBottom) {
        TextField(
          "Tell Mark something…", text: $draft,
          prompt: Text("Tell Mark something…").foregroundColor(Color.dim), axis: .vertical
        )
        .accessibilityIdentifier("composer").lineLimit(1...4).focused(focus).foregroundStyle(.white)
        .font(.system(size: 16, weight: .medium))
        .submitLabel(.send).onSubmit(send)
        // A hardware keyboard (the Mac app, an iPad keyboard): Return sends, Shift-Return starts a new line. The box
        // takes Return itself and adds a line break, so the break is taken out again and the message sent.
        .onChange(of: draft) { old, new in
          guard HardwareKeyboard.present, !HardwareKeyboard.shiftHeld, let typed = Self.insertedLineBreak(old, new) else { return }
          draft = typed
          sendFromKeyboard()
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background {
          Art(
            "input-" + p.name + (focus.wrappedValue ? "-focused" : "-idle"),
            caps: EdgeInsets(top: 25, leading: 30, bottom: 30, trailing: 30)
          )
          .shadow(color: .black.opacity(0.35), radius: 9, y: 8)
          .padding(EdgeInsets(top: -4, leading: -4, bottom: -9, trailing: -4))
        }
      } action: {
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        #if DEBUG
          let isEditing = editing != nil
        #else
          let isEditing = false
        #endif
        let key = isEditing ? "send" : ws.busy ? "stop" : (empty ? "mic" : "send")
        Button(action: key == "stop" ? ws.stop : (key == "mic" ? talk : send)) {
          Color.clear.frame(width: 44, height: 44).overlay {
            Art("composer-" + p.name + "-" + key).frame(width: 64, height: 70)
              .shadow(color: .black.opacity(0.35), radius: 7, y: 8).offset(y: 3)
          }.contentShape(Circle())
        }.buttonStyle(ComposerPress())
          .disabled(isEditing && empty)
          .accessibilityLabel(key == "stop" ? "Stop Mark" : (key == "mic" ? "Talk to Mark" : "Send"))
          .accessibilityIdentifier(key == "send" ? "send-message" : key)
      }
    }
  }
  /// The text without the one line break just typed, if the only change was a single line break.
  static func insertedLineBreak(_ old: String, _ new: String) -> String? {
    guard new.count == old.count + 1 else { return nil }
    let o = Array(old), n = Array(new)
    var i = 0
    while i < o.count && o[i] == n[i] { i += 1 }
    guard n[i] == "\n", Array(n[(i + 1)...]) == Array(o[i...]) else { return nil }
    return old
  }
  /// Return on a hardware keyboard: send, and keep the cursor in the box so the next message can be typed at once.
  func sendFromKeyboard() {
    guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    send()
    focus.wrappedValue = true
  }
  func send() {
    let value = draft
    #if DEBUG
      if let id = editing {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        cancelEdit()
        focus.wrappedValue = false
        ws.edit(id, to: value)
        return
      }
    #endif
    guard !ws.busy else { return }
    draft = ""
    focus.wrappedValue = false
    ws.send(value)
  }
  #if DEBUG
    private func edit(_ turn: Exchange) {
      guard ws.canRewind(to: turn.id) else { return show("Sent before editing was added") }
      if editing == nil { heldDraft = draft }
      editing = turn.id
      draft = turn.user
      focus.wrappedValue = true
    }
    private func cancelEdit() {
      editing = nil
      draft = heldDraft
      heldDraft = ""
    }
  #endif
  private func copy(_ text: String) {
    UIPasteboard.general.string = text
    UINotificationFeedbackGenerator().notificationOccurred(.success)
    show("Copied to clipboard")
  }
  private func show(_ message: String) {
    toastTask?.cancel()
    withAnimation(.spring(duration: 0.25)) { toast = message }
    UIAccessibility.post(notification: .announcement, argument: message)
    toastTask = Task {
      try? await Task.sleep(for: .seconds(1.8))
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.2)) { toast = nil }
    }
  }
}
private struct LiveStatus: View {
  let p: Palette, turn: Exchange, activity: TurnActivity
  let showTool: Bool, choosingSticker: Bool
  var title: String {
    switch activity.phase {
    case .reading: return turn.steps.isEmpty ? "Reading conversation" : "Reading tool result"
    case .thinking: return "Thinking"
    case .writingCall: return "Writing tool call"
    case .runningTool:
      if showTool, let name = turn.pendingCall?.split(whereSeparator: \.isWhitespace).first {
        return "Running " + name
      }
      return "Running tool"
    case .replying: return choosingSticker ? "Choosing sticker" : "Writing reply"
    case .stopping: return "Stopping"
    }
  }
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { _ in
      let seconds = Int(activity.started.duration(to: .now).components.seconds)
      HStack(spacing: 8) {
        ProgressView().controlSize(.small).tint(p.accent)
        Text(title).foregroundStyle(Color.cream)
        Spacer(minLength: 2)
        if let progress = activity.promptProgress, progress.totalUnitCount > 0 {
          Text("\(progress.completedUnitCount)/\(progress.totalUnitCount)")
            .accessibilityLabel("\(progress.completedUnitCount) of \(progress.totalUnitCount) context tokens ready")
        } else if activity.tokens > 0 {
          Text("\(activity.tokens) tokens")
        }
        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
      }.font(.caption.monospacedDigit()).foregroundStyle(Color.dim)
        .accessibilityElement(children: .combine).accessibilityIdentifier("generation-status")
    }.padding(.horizontal, 16).padding(.vertical, 6)
  }
}
struct ComposerRow<Field: View, Action: View>: View {
  let barWidth: CGFloat, sideActionsBottom: CGFloat
  @ViewBuilder var field: () -> Field
  @ViewBuilder var action: () -> Action
  @State private var keyTop: CGFloat = .infinity

  var body: some View {
    // If the keyboard lifts the key into Settings or Search, keep it beside the field.
    let inBar = barWidth > 0 && keyTop >= sideActionsBottom + 12
    HStack(spacing: 10) {
      field()
      action()
        .onGeometryChange(for: CGFloat.self) { barWidth > 0 ? $0.frame(in: .global).minY : 0 }
          action: { keyTop = $0 }
        .frame(width: inBar ? barWidth : nil)
    }
    .padding(.leading, 14).padding(.trailing, inBar ? -barWidth : 14)
    .padding(.top, 5).padding(.bottom, 10)
  }
}

private struct ComposerPress: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.offset(y: configuration.isPressed ? 4 : 0)
  }
}
enum StickerNames {
  static let all: [String] =
    (try? JSONDecoder().decode(
      [String].self, from: Data(contentsOf: Resources.model("labels.json"))))
    ?? (0...32).map(String.init)
}

struct StickerLink<Label: View>: View {
  let id: Int, p: Palette
  var singleTap: (() -> Void)? = nil
  @ViewBuilder var label: () -> Label
  @State private var browsing = false

  var body: some View {
    label().contentShape(Rectangle())
      .gesture(TapGesture(count: 2).onEnded { browsing = true }
        .exclusively(before: TapGesture().onEnded { singleTap?() }))
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("Sticker " + StickerNames.all[id])
      .accessibilityAddTraits(.isButton)
      .accessibilityAction { if let singleTap { singleTap() } else { browsing = true } }
      .accessibilityAction(named: "Browse stickers") { browsing = true }
      .sheet(isPresented: $browsing) { StickerGallery(selected: id, p: p) }
  }
}

private struct StickerGallery: View {
  @Environment(\.dismiss) private var dismiss
  @State var selected: Int
  let p: Palette

  var body: some View {
    GeometryReader { geo in
      VStack(spacing: 10) {
        SheetHandle()
        Text("Stickers").font(.custom("PermanentMarker-Regular", size: 19))
          .foregroundStyle(Color.noteInk).padding(.horizontal, 18).padding(.vertical, 4)
          .background(Color.cream, in: LabelTapeShape()).rotationEffect(.degrees(-2))
          .accessibilityAddTraits(.isHeader)
        Art("sticker-" + String(selected)).scaledToFit()
          .frame(maxWidth: .infinity).frame(height: min(240, geo.size.height * 0.32))
        Text(StickerNames.all[selected].capitalized).font(.headline)
          .accessibilityIdentifier("sticker-preview-name")
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
            ForEach(1..<StickerNames.all.count, id: \.self) { id in
              Button { selected = id } label: {
                Art("sticker-" + String(id)).scaledToFit().padding(4)
                  .frame(maxWidth: .infinity).frame(height: 64)
                  .background(p.card, in: RoundedRectangle(cornerRadius: 12))
                  .overlay(RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected == id ? p.accent : Color.plum, lineWidth: selected == id ? 3 : 1))
              }.buttonStyle(.plain).accessibilityLabel(StickerNames.all[id])
                .accessibilityAddTraits(selected == id ? .isSelected : [])
            }
          }.padding(2)
        }
        Button("Done") { dismiss() }.buttonStyle(MenuKey())
      }.foregroundStyle(Color.cream).padding(16).markPanel(p).padding(8)
    }.presentationDetents([.fraction(0.85)]).presentationDragIndicator(.hidden).presentationBackground(.clear)
  }
}
struct Bubble: View {
  let text: String, p: Palette, user: Bool
  var query = ""
  let copy: (String) -> Void
  #if DEBUG
    var edit: (() -> Void)?
  #endif

  private var highlightedText: AttributedString {
    var result = AttributedString()
    var rest = text[...]
    while let range = rest.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
      result += AttributedString(rest[..<range.lowerBound])
      var hit = AttributedString(rest[range])
      hit.backgroundColor = .gold
      hit.foregroundColor = .edge
      result += hit
      rest = rest[range.upperBound...]
    }
    result += AttributedString(rest)
    return result
  }
  var body: some View {
    let corners = UnevenRoundedRectangle(
      topLeadingRadius: 18, bottomLeadingRadius: user ? 18 : 4, bottomTrailingRadius: user ? 4 : 18,
      topTrailingRadius: 18)
    HStack {
      if user { Spacer(minLength: 0) }
      Group {
        if !query.isEmpty { Text(highlightedText) }
        else if user { Text(verbatim: text) }
        else { MarkdownPage(document: NoteMarkdown(text), p: p, chat: true) }
      }.foregroundStyle(.white).font(.system(size: 15.5, weight: .medium))
      .shadow(color: query.isEmpty ? Color.edge : .clear, radius: 0.7).padding(.horizontal, 14).padding(
        .vertical, 10
      )
      .background {
        if p.love {
          corners.fill(
            LinearGradient(
              colors: user
                ? [.pink, Color(hex: 0x9f21ae), Color(hex: 0x6f2fd6)]
                : [Color(hex: 0x6f2fd6), Color(hex: 0x9f21ae), .pink], startPoint: .topLeading,
              endPoint: .bottomTrailing))
        } else {
          Canvas { context, size in
            context.scaleBy(x: size.width * 0.85, y: size.height * 1.1)
            let center = CGPoint(x: (user ? 0.24 : 0.76) / 0.85, y: 0.38 / 1.1)
            context.fill(
              Path(CGRect(x: 0, y: 0, width: 1 / 0.85, height: 1 / 1.1)),
              with: .radialGradient(
                Gradient(stops: [
                  .init(color: Color(hex: 0xa8d638), location: 0),
                  .init(color: Color(hex: 0x53a33c), location: 0.28),
                  .init(color: Color(hex: 0x188365), location: 0.60),
                  .init(color: Color(hex: 0x154b60), location: 1),
                ]), center: center, startRadius: 0, endRadius: 1))
          }.clipShape(corners)
        }
      }
      .overlay {
        if !user {
          ZStack {
            corners.fill(.white.opacity(0.35))
            corners.fill(.white).offset(y: 2).blendMode(.destinationOut)
          }.compositingGroup()
            .allowsHitTesting(false)
        }
      }
      .background(corners.stroke(Color.edge, lineWidth: 5))
      .background(
        corners.fill(p.love ? Color(hex: 0x74163f) : Color(hex: 0x103d48))
          .background(corners.stroke(Color.edge, lineWidth: 5)).offset(y: 4)
      )
      .contentShape(corners)
      #if DEBUG
        .gesture(TapGesture(count: 2).onEnded { edit?() }, including: edit == nil ? .subviews : .all)
      #endif
      .onLongPressGesture(minimumDuration: 0.45) { copy(text) }
      .accessibilityAction(named: "Copy") { copy(text) }
      #if DEBUG
        .accessibilityActions { if let edit { Button("Edit", action: edit) } }
      #endif
      .containerRelativeFrame(.horizontal, alignment: user ? .trailing : .leading) { length, _ in
        (length - 30) * 0.8
      }
      if !user { Spacer(minLength: 0) }
    }
  }
}
struct Thought: View {
  let value: String, live: Bool, showText: Bool, seconds: TimeInterval?
  var isThinking = false
  @State private var selection: Bool?
  private var expanded: Bool { selection ?? live }
  private var summary: String {
    guard let seconds else { return "Thought" }
    let rounded = (seconds * 10).rounded() / 10
    if rounded == 0 { return "Thought for less than 0.1 seconds" }
    return "Thought for " + rounded.formatted(.number.precision(.fractionLength(0...1)))
      + (rounded == 1 ? " second" : " seconds")
  }
  var body: some View {
    Group {
      if showText {
        if !value.isEmpty {
          Button {
            selection = !expanded
          } label: {
            Text(value).lineLimit(expanded ? nil : 2).multilineTextAlignment(.leading)
          }.buttonStyle(.plain).accessibilityLabel("Mark’s thought. " + value)
        }
      } else if isThinking {
        HStack(spacing: 7) {
          ProgressView().controlSize(.small).tint(Color.muted).accessibilityHidden(true)
          Text("Thinking…")
        }.accessibilityElement(children: .combine).accessibilityIdentifier("thinking-in-progress")
      } else if seconds != nil || !value.isEmpty {
        Text(verbatim: summary).accessibilityIdentifier("thinking-summary")
      }
    }.font(.system(size: 13).italic()).foregroundStyle(Color.muted)
  }
}
struct CallCard: View {
  let call: String, result: String?, live: Bool
  var failed = false
  let open: (String) -> Void, files: Set<String>
  @State private var selection: Bool?
  private var expanded: Bool { selection ?? live }
  var body: some View {
    let line = String(call.split(separator: "\n").first ?? "")
    let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
    let tool = String(parts.first ?? "")
    let arg = String(parts.dropFirst().first ?? "")
    VStack(alignment: .leading, spacing: 7) {
      Button {
        selection = !expanded
      } label: {
        HStack {
          Tape(
            tool,
            ["read", "search", "find"].contains(tool)
              ? .teal : ["calc", "date"].contains(tool) ? Color.gold : Color.lime)
          Text(arg).font(.system(size: 12, design: .monospaced)).lineLimit(1)
          if failed { Text("Error").font(.caption.bold()).foregroundStyle(Color.pink) }
          Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption2)
        }
      }.buttonStyle(.plain)
      if expanded {
        Text(result == nil && !live ? "UNFINISHED CALL" : "CALL")
          .font(.caption2.bold()).foregroundStyle(Color.muted)
        Text(verbatim: call).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
          .accessibilityIdentifier(result == nil && live ? "live-tool-call" : "tool-call")
        if let result {
          Text("RESULT").font(.caption2.bold()).foregroundStyle(Color.muted)
          Text(verbatim: result).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
          let args = arg.split(whereSeparator: \.isWhitespace)
          let names = tool == "make" ? args[...] : args.prefix(1)
          ForEach(Set(names.map(String.init)).intersection(files).sorted(), id: \.self) { name in
            Button("Open " + name) { open(name) }
          }
        }
      }
    }.padding(8).background(Color.edge, in: RoundedRectangle(cornerRadius: 9)).overlay(
      RoundedRectangle(cornerRadius: 9).stroke(Color.plum, lineWidth: 1.5)
    ).foregroundStyle(Color.cream)
  }
}

/// Whether a hardware keyboard types into the app: always in the Mac app, and on a phone or iPad when one is connected.
enum HardwareKeyboard {
  static var present: Bool { ProcessInfo.processInfo.isiOSAppOnMac || GCKeyboard.coalesced != nil }
  static var shiftHeld: Bool {
    guard let keys = GCKeyboard.coalesced?.keyboardInput else { return false }
    return (keys.button(forKeyCode: .leftShift)?.isPressed ?? false) || (keys.button(forKeyCode: .rightShift)?.isPressed ?? false)
  }
}
