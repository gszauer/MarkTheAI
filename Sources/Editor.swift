import SwiftUI

struct NoteEditor: View {
  @EnvironmentObject var ws: Workspace
  @Environment(\.scenePhase) private var phase
  @EnvironmentObject private var preferences: AppPreferences
  let name: String, p: Palette
  @Binding var editing: Bool
  let close: () -> Void, renamed: (String) -> Void, top: CGFloat
  @State private var draft = ""
  @State private var selection = NSRange()
  private enum Sheet: String, Identifiable { case options, rename; var id: Self { self } }
  @State private var menu: Sheet?
  @State private var undo = [String]()
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 12) {
        Key(icon: "back", label: "Back to Notes") { if save() { close() } }
        Color.clear.frame(maxWidth: .infinity).frame(height: 40)
          .debugTitle(singleTap: { if !ws.busy, save() { menu = .rename } })
          .accessibilityLabel("Rename " + name)
        Key(icon: "more", label: "Note options") {
          if save() { menu = .options }
        }
        Key(icon: editing ? "check" : "pencil", label: editing ? "Save note" : "Edit note",
            fill: p.hot, ink: p.hotInk) {
          if editing { _ = save() }
          else {
            draft = ws.book.files[name] ?? ""
            selection = NSRange(location: 0, length: 0)
            editing = true
          }
        }.disabled(ws.busy)
      }.padding(.leading, 16).padding(.trailing, 14).padding(.bottom, 6)
        .frame(height: max(44, 107 - top))
        .background {
          HeaderBand(name: "editor-band-" + p.name + "-" + (preferences.values.scanlines ? "lines" : "dots"),
                     top: top, height: max(168, top + 104))
        }.zIndex(1)
      if editing {
        RawEditor(text: $draft, selection: $selection).padding(.top, 24)
        toolbar
      } else {
        ScrollView {
          MarkdownPage(document: NoteMarkdown(ws.book.files[name] ?? ""), p: p, onTask: ws.busy ? nil : tick)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 54).padding(.trailing, 18).padding(.top, 30).padding(.bottom, 28)
        }.scrollIndicators(.hidden)
      }
    }.background { NotebookPaper().ignoresSafeArea(.container) }
      .onAppear { draft = ws.book.files[name] ?? "" }
      .task(id: draft) {
        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
        persistDraft()
      }
      .onChange(of: phase) { _, value in if value != .active { persistDraft() } }
      .sheet(item: $menu) { sheet in
        NoteMenu(name: name, p: p, onRename: renamed, onDelete: close, renameOnOpen: sheet == .rename).environmentObject(ws)
      }
  }
  private var toolbar: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 7) {
        ForEach(["H", "B", "I", "•", "☐", "❝", "</>", "↶", "Tidy"], id: \.self) { key in
          Button { format(key) } label: {
            Group {
              if key == "Tidy" {
                HStack(spacing: 4) { DemoGlyph("sparkle", size: 13); Text("Tidy") }
                  .font(.custom("Bungee-Regular", size: 12)).padding(.horizontal, 9)
              } else if key == "↶" { DemoGlyph("restart", size: 16) }
              else { Text(verbatim: key).italic(key == "I") }
            }.font(.system(size: 15, weight: .bold, design: .monospaced))
              .frame(minWidth: 31, minHeight: 30)
          }.buttonStyle(Raised(fill: key == "Tidy" ? p.hot : Color.plum,
                               ink: key == "Tidy" ? p.hotInk : Color.cream, radius: 9, lift: 3))
            .accessibilityLabel(["H": "Heading", "B": "Bold", "I": "Italic", "•": "List", "☐": "Checkbox",
                                 "❝": "Quote", "</>": "Code", "↶": "Undo"][key] ?? key)
        }
      }.padding(.horizontal, 12).padding(.vertical, 12)
    }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
      .background {
        LinearGradient(colors: [p.accent.mix(with: .white, by: 0.28), p.accent,
                                p.accent.mix(with: .black, by: 0.16)], startPoint: .top, endPoint: .bottom)
          .ignoresSafeArea(.container, edges: [.horizontal, .bottom])
          .shadow(color: .black.opacity(0.22), radius: 6, y: -3)
      }.overlay(alignment: .top) {
        Rectangle().fill(Color.edge).frame(height: 2.5)
          .ignoresSafeArea(.container, edges: .horizontal).allowsHitTesting(false)
      }
  }
  private func persistDraft() {
    if editing, ws.book.files[name] != nil, ws.book.files[name] != draft {
      ws.editNote(name, draft)
    }
  }
  func save() -> Bool {
    if editing {
      persistDraft()
      guard ws.book.files[name] == draft else { return false }
      editing = false
    }
    return true
  }
  func tick(_ i: Int) {
    guard let source = ws.book.files[name], let updated = NoteMarkdown.togglingTask(source, at: i) else { return }
    ws.editNote(name, updated)
  }
  func format(_ key: String) {
    if key == "↶" {
      if let previous = undo.popLast() { draft = previous }
      return
    }
    undo.append(draft)
    if key == "Tidy" {
      var result = [String]()
      var open = [String]()
      var done = [String]()
      func flushTasks() {
        result += open
        result += done
        open = []
        done = []
      }
      var fence: NoteMarkdown.Fence?
      for raw in draft.components(separatedBy: "\n") {
        if let active = fence {
          result.append(raw)
          if active.closes(raw) { fence = nil }
          continue
        }
        if NoteMarkdown.unindent(raw) != nil {
          flushTasks()
          result.append(raw)
          continue
        }
        if let opening = NoteMarkdown.Fence(raw) {
          flushTasks()
          fence = opening
          result.append(raw)
          continue
        }
        var line = raw.replacingOccurrences(of: #"[ \t]+$"#, with: "", options: .regularExpression)
        if let letter = line.firstMatch(of: /^\s*[-*]\s+(?:\[[ xX]\]\s+)?([a-z])/)?.1 {
          line.replaceSubrange(letter.startIndex..<letter.endIndex, with: letter.uppercased())
        }
        if let task = line.firstMatch(of: /^\s*[-*]\s+\[([ xX])\]/) {
          if task.1 == " " { open.append(line) } else { done.append(line) }
        } else {
          flushTasks()
          if !line.isEmpty || result.last != "" { result.append(line) }
        }
      }
      flushTasks()
      draft = result.joined(separator: "\n")
      return
    }
    let text = draft as NSString
    let start = min(selection.location, text.length)
    let r = NSRange(location: start, length: min(selection.length, text.length - start))
    let wrapped = ["B": "**", "I": "*", "</>": "\u{60}"]
    if let delimiter = wrapped[key] {
      let selected =
        r.length == 0
        ? (["B": "bold", "I": "italic", "</>": "code"][key] ?? "") : text.substring(with: r)
      if key == "</>", selected.contains("\n") {
        let fence = String(repeating: "\u{60}", count: max(3, (selected.matches(of: /\x60+/).map { $0.output.count }.max() ?? 0) + 1))
        let before = start == 0 || text.character(at: start - 1) == 10 ? "" : "\n"
        let end = NSMaxRange(r)
        let after = end == text.length || text.character(at: end) == 10 ? "" : "\n"
        let opening = before + fence + "\n"
        draft = text.replacingCharacters(in: r, with: opening + selected + (selected.hasSuffix("\n") ? "" : "\n") + fence + after)
        selection = NSRange(location: start + opening.utf16.count, length: selected.utf16.count)
        return
      }
      draft = text.replacingCharacters(in: r, with: delimiter + selected + delimiter)
      selection = NSRange(location: start + delimiter.utf16.count, length: selected.utf16.count)
    } else {
      let range = text.lineRange(for: r)
      let line = text.substring(with: range)
      var prefix = ["H": "## ", "•": "- ", "☐": "- [ ] ", "❝": "> "][key] ?? ""
      var rest = line
      if key == "☐" && (line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ")) {
        prefix = line.hasPrefix("- [ ] ") ? "- [x] " : "- [ ] "
        rest = String(line.dropFirst(6))
      } else if line.hasPrefix(prefix) {
        rest = String(line.dropFirst(prefix.count))
        prefix = ""
      }
      draft = text.replacingCharacters(in: range, with: prefix + rest)
      selection = NSRange(
        location: min((draft as NSString).length, start + prefix.utf16.count), length: 0)
    }
  }
}
struct RawEditor: UIViewRepresentable {
  @Binding var text: String
  @Binding var selection: NSRange
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> UITextView {
    let v = PaperTextView()
    v.isEditable = true
    v.isSelectable = true
    v.delegate = context.coordinator
    v.backgroundColor = .clear
    v.smartQuotesType = .no
    v.smartDashesType = .no
    v.smartInsertDeleteType = .no
    v.autocorrectionType = .no
    v.autocapitalizationType = .none
    v.tintColor = UIColor(Color.pink)
    v.textContainerInset = UIEdgeInsets(top: 6, left: 54, bottom: 26, right: 18)
    v.textContainer.lineFragmentPadding = 0
    v.contentInsetAdjustmentBehavior = .never
    v.accessibilityLabel = "Markdown"
    v.attributedText = NSAttributedString(string: text, attributes: PaperTextView.attributes)
    v.typingAttributes = PaperTextView.attributes
    return v
  }
  func updateUIView(_ v: UITextView, context: Context) {
    context.coordinator.parent = self
    context.coordinator.synchronizing = true
    defer { context.coordinator.synchronizing = false }
    if v.text != text {
      v.attributedText = NSAttributedString(string: text, attributes: PaperTextView.attributes)
      v.typingAttributes = PaperTextView.attributes
    }
    if NSMaxRange(selection) <= (text as NSString).length && v.selectedRange != selection {
      v.selectedRange = selection
    }
  }
  class Coordinator: NSObject, UITextViewDelegate {
    var synchronizing = false
    var parent: RawEditor
    init(_ p: RawEditor) { parent = p }
    func textViewDidChange(_ v: UITextView) {
      parent.text = v.text
      parent.selection = v.selectedRange
    }
    func textViewDidChangeSelection(_ v: UITextView) {
      if !synchronizing && parent.selection != v.selectedRange {
        parent.selection = v.selectedRange
      }
    }
  }
}

private final class PaperTextView: UITextView {
  static var attributes: [NSAttributedString.Key: Any] {
    let paragraph = NSMutableParagraphStyle()
    paragraph.minimumLineHeight = 26
    paragraph.maximumLineHeight = 26
    return [.font: UIFont.monospacedSystemFont(ofSize: 15, weight: .medium),
            .paragraphStyle: paragraph, .foregroundColor: UIColor(Color.noteInk)]
  }

  private let ruling = PaperRuling()
  override func layoutSubviews() {
    super.layoutSubviews()
    if ruling.superview == nil { insertSubview(ruling, at: 0) }
    ruling.frame = bounds
    ruling.scrollOffset = bounds.minY
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil else { return }
      self.becomeFirstResponder()
    }
  }
}


private final class PaperRuling: UIView {
  var scrollOffset: CGFloat = 0 {
    didSet { if oldValue != scrollOffset { setNeedsDisplay() } }
  }
  init() {
    super.init(frame: .zero)
    isOpaque = false
    contentMode = .redraw
    isUserInteractionEnabled = false
    isAccessibilityElement = false
  }
  required init?(coder: NSCoder) { super.init(coder: coder) }

  override func draw(_ rect: CGRect) {
    guard let ctx = UIGraphicsGetCurrentContext() else { return }
    ctx.setFillColor(UIColor(Color.noteInk.opacity(0.14)).cgColor)
    let start = 5 - scrollOffset.truncatingRemainder(dividingBy: 26)
    for y in stride(from: start, through: rect.maxY, by: 26) {
      ctx.fill(CGRect(x: 0, y: y, width: bounds.width, height: 1))
    }
  }
}
