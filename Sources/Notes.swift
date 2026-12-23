import SwiftUI

struct NamedNote: Identifiable {
  let name: String
  var id: String { name }
}
struct Notes: View {
  @EnvironmentObject var ws: Workspace
  let p: Palette, query: String, open: (String) -> Void
  @State private var menu: NamedNote?
  var screw: some View {
    Circle().fill(Color.muted).frame(width: 5, height: 5).overlay(
      Circle().stroke(Color.edge, lineWidth: 1.4))
  }
  var body: some View {
    let names = ws.book.files.keys.filter {
      query.isEmpty || $0.localizedCaseInsensitiveContains(query)
        || ws.book.files[$0]!.localizedCaseInsensitiveContains(query)
    }
    .sorted {
      (ws.book.styles[$0]?.modified ?? .distantPast)
        > (ws.book.styles[$1]?.modified ?? .distantPast)
    }
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 13) {
        if names.isEmpty && !query.isEmpty {
          Text("No matching notes")
            .foregroundStyle(Color.dim).frame(maxWidth: .infinity).padding(.top, 32)
        }
        ForEach([true, false], id: \.self) { pinned in
          let group = names.filter { (ws.book.styles[$0]?.pinned ?? false) == pinned }
          if !group.isEmpty && query.isEmpty { Tape(pinned ? "Pinned" : "All notes", pinned ? Color.gold : .teal) }
          ForEach(Array(group.enumerated()), id: \.element) { index, name in
            let style = ws.book.styles[name] ?? NoteStyle()
            let shell = Palette.shells[style.color]
            HStack(spacing: 10) {
              StickerLink(id: style.sticker, p: p, singleTap: { open(name) }) {
                NoteCover(sticker: style.sticker, shell: shell, size: 46, tilt: index.isMultiple(of: 2) ? -4 : 3)
              }
              Button {
                open(name)
              } label: {
                HStack(spacing: 11) {
                  VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                      if pinned { Image(systemName: "pin.fill").font(.system(size: 12)).foregroundStyle(Color.pink) }
                      Text(name).font(.system(size: 14.5, weight: .bold, design: .monospaced))
                        .lineLimit(1).truncationMode(.tail)
                    }.foregroundStyle(Color.noteInk).padding(.horizontal, 11).padding(.vertical, 3)
                      .background(Color.cream, in: LabelTapeShape()).rotationEffect(.degrees(-1.5))
                    Text(NoteMarkdown.preview(ws.book.files[name] ?? ""))
                      .font(.system(size: 13.5)).lineLimit(1).foregroundStyle(Color.dim)
                  }
                  Spacer(minLength: 1)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
              Button { menu = NamedNote(name: name) } label: {
                DemoGlyph("more", size: 18).frame(width: 32, height: 28)
              }.buttonStyle(Raised(radius: 16, lift: 3)).accessibilityLabel("More options for " + name)
            }.padding(.leading, 14).padding(.trailing, 10).padding(.top, 14).padding(.bottom, 12)
              .background {
                ZStack(alignment: .top) {
                  LinearGradient(colors: [Color(hex: 0x33204f), Color(hex: 0x24133b)], startPoint: .top, endPoint: .bottom)
                  Rectangle().fill(shell.mix(with: .black, by: 0.15)).frame(height: 7)
                }.clipShape(RoundedRectangle(cornerRadius: 16))
              }
              .overlay(alignment: .top) {
                HStack {
                  screw
                  Spacer()
                  screw
                }.padding(.horizontal, 8).padding(.top, 7).allowsHitTesting(false)
              }
              .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.plum, lineWidth: 2))
              .background { RoundedRectangle(cornerRadius: 16).fill(Color.edge).offset(y: 4) }
          }
        }
      }.padding(.horizontal, 12).padding(.top, 20).padding(.bottom, 18)
    }.frame(maxHeight: .infinity)
      .sheet(item: $menu) { item in
        NoteMenu(name: item.name, p: p, onRename: { _ in }, onDelete: {}).environmentObject(ws)
      }
  }
}
private struct NoteCover: View {
  let sticker: Int, shell: Color, size: CGFloat, tilt: Double
  var selectedRing: Color?
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: size / 4)
    Art("cover-" + String(sticker)).scaledToFill().frame(width: size, height: size)
      .background(shell.gradient).clipShape(shape)
      .overlay(shape.strokeBorder(Color.edge, lineWidth: 2.5))
      .background(shape.stroke(Color.cream, lineWidth: 5).shadow(color: Color.cream, radius: 0, y: 2))
      .background(shape.stroke(selectedRing ?? .clear, lineWidth: 11))
      .rotationEffect(.degrees(selectedRing == nil ? tilt : -2))
  }
}
struct CreateNote: View {
  @EnvironmentObject var ws: Workspace
  @Environment(\.dismiss) var dismiss
  let p: Palette, created: (String) -> Void
  @State private var name = "untitled.md"
  @State private var template = 0
  @State private var problem = ""
  let choices = ["Blank", "Checklist", "Meeting", "Packing list"]
  let defaults = ["untitled.md", "checklist.md", "meeting-notes.md", "packing.md"]
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      SheetHandle()
      SheetTitle(text: "New note")
      TextField("Filename", text: $name).font(.system(size: 16, weight: .semibold, design: .monospaced)).textInputAutocapitalization(.never)
        .autocorrectionDisabled().padding(12).background(
          Color.edge, in: RoundedRectangle(cornerRadius: 10))
      Tape("Start from")
      LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 14) {
        ForEach(choices.indices, id: \.self) { i in
          Button {
            template = i
            name = defaults[i]
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(choices[i]).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
              Text(["Just a header", "- [ ] things", "Who, what, next", "Never forget socks"][i])
                .font(.system(size: 12)).foregroundStyle(Color.muted)
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
              .background(p.card, in: RoundedRectangle(cornerRadius: 14))
              .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(template == i ? p.accent : Color(hex: 0x3d2760), lineWidth: 2))
              .background {
                RoundedRectangle(cornerRadius: 14).fill(Color.edge).offset(y: template == i ? 1 : 4)
              }
              .offset(y: template == i ? 3 : 0)
          }.buttonStyle(.plain).accessibilityLabel(choices[i]).accessibilityAddTraits(template == i ? .isSelected : [])
        }
      }
      if !problem.isEmpty { Text(problem).foregroundStyle(Color.gold) }
      Button("Create note") { create() }.buttonStyle(PanelKey(p: p))
      Button("Cancel") { dismiss() }.buttonStyle(MenuKey())
    }.padding(24).foregroundStyle(Color.cream).frame(maxWidth: .infinity, maxHeight: .infinity)
      .markPanel(p).presentationBackground(.clear).presentationDragIndicator(.hidden)
      .presentationDetents([.medium, .large])
  }
  func create() {
    let file = name.hasSuffix(".md") ? name : name + ".md"
    guard ProtocolText.valid(file), ws.book.files[file] == nil else {
      problem = "Choose an unused filename with lowercase letters, numbers and hyphens."
      return
    }
    let title = file.dropLast(3).replacingOccurrences(of: "-", with: " ").capitalized
    let descriptions = [
      "One sentence on what this note holds.\n\n", "Things to check off.\n\n- [ ] \n",
      "Notes from the meeting on " + MarkDates.formatter("yyyy-MM-dd").string(from: ws.clock.now())
        + ".\n\n- Who: \n\n## Notes\n- \n\n## Next steps\n- [ ] \n",
      "What to pack for the trip.\n\n- [ ] Socks\n- [ ] Charger\n- [ ] Toothbrush\n",
    ]
    ws.editNote(file, "# " + title + "\n" + descriptions[template])
    if ws.book.files[file] != nil { created(file) }
  }
}
struct PanelKey: ButtonStyle {
  let p: Palette
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.custom("Bungee-Regular", size: 14)).padding(.vertical, 12).frame(
      maxWidth: .infinity
    )
    .foregroundStyle(p.accentInk)
    .modifier(KeySurface(fill: p.accent, radius: 10, lift: 4, pressed: configuration.isPressed))
  }
}
struct NoteMenu: View {
  @EnvironmentObject var ws: Workspace
  @Environment(\.dismiss) var dismiss
  let name: String, p: Palette, onRename: (String) -> Void, onDelete: () -> Void
  var renameOnOpen = false
  @State private var sub = ""
  @State private var newName = ""
  @State private var issue = ""
  @State private var confirm = false
  @State private var share: PresentationItem?
  @State private var contentHeight: CGFloat?
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        SheetHandle()
        SheetTitle(text: sub == "rename" ? "Rename" : name)
          .overlay(alignment: .leading) {
            if sub == "custom" {
              Key(icon: "back", label: "Back to file options") { sub = "" }
            }
          }
        if confirm {
          Text("Delete " + name + "?")
          Button("Delete note") {
            ws.change {
              $0.files[name] = nil
              $0.styles[name] = nil
            }
            onDelete()
            dismiss()
          }.buttonStyle(MenuKey(fill: p.hot, ink: p.hotInk))
          Button("Cancel") { confirm = false }.buttonStyle(MenuKey())
        } else if sub == "rename" {
          TextField("Filename", text: $newName).textInputAutocapitalization(.never).autocorrectionDisabled()
            .font(.system(size: 16, weight: .semibold, design: .monospaced)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 48)
            .background(Color.edge, in: RoundedRectangle(cornerRadius: 14))
          Button("Save name") { rename() }.buttonStyle(PanelKey(p: p))
        } else if sub == "custom" {
          Tape("Color")
          HStack {
            ForEach([0, 5, 2, 4, 1, 3], id: \.self) { i in
              let selected = ws.book.styles[name]?.color == i
              Button {
                ws.change { $0.styles[name, default: NoteStyle()].color = i }
              } label: {
                Circle().fill(Palette.shells[i].gradient).frame(width: 36, height: 36)
                  .overlay(Circle().strokeBorder(Color.edge, lineWidth: 2.5))
                  .background(Circle().stroke(Color.cream, lineWidth: 5))
                  .background(Circle().stroke(selected ? p.accent : .clear, lineWidth: 10))
                  .compositingGroup().shadow(color: Color.edge, radius: 0, y: 4)
                  .overlay { if selected { DemoGlyph("check", size: 20).foregroundStyle(.white) } }
                  .frame(maxWidth: .infinity)
              }.buttonStyle(.plain).accessibilityLabel(["Pink", "Teal", "Gold", "Purple", "Lime", "Orange"][i])
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
          }.padding(.vertical, 6)
          Tape("Sticker")
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 16) {
            ForEach(1...32, id: \.self) { id in
              let style = ws.book.styles[name] ?? .forFile(name)
              StickerLink(id: id, p: p, singleTap: {
                ws.change {
                  $0.styles[name, default: .forFile(name)].sticker = id
                  $0.styles[name]?.pendingCoverTurn = nil
                }
              }) {
                NoteCover(sticker: id, shell: Palette.shells[style.color], size: 60,
                          tilt: id.isMultiple(of: 2) ? 3 : -4, selectedRing: style.sticker == id ? p.accent : nil)
              }.accessibilityLabel(StickerNames.all[id])
                .accessibilityAddTraits(style.sticker == id ? .isSelected : [])
            }
          }.padding(.vertical, 8)
        } else {
          action("Customize", "paintpalette") { sub = "custom" }
          action(ws.book.styles[name]?.pinned == true ? "Unpin" : "Pin to top", "pin") {
            ws.change { $0.styles[name, default: NoteStyle()].pinned.toggle() }
            dismiss()
          }
          action("Share", "square.and.arrow.up", mutation: false) {
            do { share = PresentationItem(url: try ws.shareNote(name)) } catch {
              issue = error.localizedDescription
            }
          }
          action("Copy as markdown", "doc.on.doc", mutation: false) {
            UIPasteboard.general.string = ws.book.files[name]
            dismiss()
          }
          action("Rename", "pencil") {
            newName = name
            sub = "rename"
          }
          action("Duplicate", "plus.square.on.square") { duplicate() }
          action("Delete", "trash") { confirm = true }
        }
        if !issue.isEmpty { Text(issue).foregroundStyle(Color.gold) }
        if !confirm { Button("Done") { dismiss() }.buttonStyle(MenuKey()) }
      }.padding(24)
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded(.up) } action: {
          contentHeight = $0
        }
    }.onAppear {
      if renameOnOpen { newName = name; sub = "rename" }
    }.scrollBounceBehavior(.basedOnSize)
      .markPanel(p).padding(.horizontal, 8).padding(.bottom, 8)
      .presentationDragIndicator(.hidden).presentationBackground(.clear)
      .foregroundStyle(Color.cream)
      .presentationDetents(sub == "custom" ? [.fraction(0.9)] : [contentHeight.map { .height($0 + 8) } ?? .large])
      .sheet(item: $share, onDismiss: { share = nil }) { Activity(item: $0.url) }

  }
  func action(_ name: String, _ icon: String, mutation: Bool = true, handler: @escaping () -> Void)
    -> some View
  {
    Button(action: handler) {
      HStack(spacing: 12) {
        Image(systemName: icon).foregroundStyle(name == "Delete" ? Color.pink : p.accent)
          .frame(width: 24)
        Text(name).foregroundStyle(name == "Delete" ? Color(hex: 0xff5d7a) : Color.cream)
        Spacer()
      }.padding(.horizontal, 15).frame(minHeight: 46)
        .background(p.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.plum, lineWidth: 2))
        .background { RoundedRectangle(cornerRadius: 14).fill(Color.edge).offset(y: 3) }
    }.foregroundStyle(Color.cream).disabled(mutation && ws.busy)
  }
  func rename() {
    guard ProtocolText.valid(newName), ws.book.files[newName] == nil else {
      issue = "Choose an unused lowercase .md filename."
      return
    }
    ws.change { b in
      b.files[newName] = b.files.removeValue(forKey: name)
      b.styles[newName] = b.styles.removeValue(forKey: name)
    }
    if ws.book.files[newName] != nil {
      onRename(newName)
      dismiss()
    }
  }
  func duplicate() {
    let stem = String(name.dropLast(3)) + "-copy"
    var n = 1
    var dest = stem + ".md"
    while ws.book.files[dest] != nil {
      n += 1
      dest = stem + "-" + String(n) + ".md"
    }
    ws.change { b in
      b.files[dest] = b.files[name]
      b.styles[dest] = b.styles[name]
      b.styles[dest, default: .forFile(dest)].modified = ws.clock.now()
      b.styles[dest]?.pendingCoverTurn = nil
    }
    dismiss()
  }
}
