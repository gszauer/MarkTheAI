import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
  @EnvironmentObject var ws: Workspace
  @EnvironmentObject private var preferences: AppPreferences
  @State private var importing = false
  @State private var showingCredits = false
  @State private var confirm = ""
  @State private var ask = false
  @State private var export: PresentationItem?
  @State private var issue: String?
  var theme: Palette { Palette(love: preferences.values.love) }
  let close: () -> Void
  let reset: () -> Void
  private var confirmAction: String {
    if confirm.hasPrefix("Replace") { return "Choose notebook folder" }
    return confirm.hasPrefix("Clear") ? "Clear chat" : "Reset data"
  }
  private var confirmMessage: String {
    if confirm.hasPrefix("Replace") {
      return "Import replaces every message and note with the contents of the selected folder."
    }
    if confirm.hasPrefix("Clear") {
      return "All messages will be removed. Your Markdown notes stay on this device."
    }
    #if DEBUG
    return "All messages and Markdown notes will be removed. Queued bug reports stay on this device."
    #else
    return "All messages and Markdown notes will be removed."
    #endif
  }
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .bottom) {
        Color.black.opacity(0.55).onTapGesture(perform: close).accessibilityHidden(true)
        ViewThatFits(in: .vertical) {
          panel(bottom: g.safeAreaInsets.bottom) {
            contents.fixedSize(horizontal: false, vertical: true)
          }
          panel(bottom: g.safeAreaInsets.bottom) { ScrollView { contents } }
        }
        .frame(maxHeight: g.size.height - 72, alignment: .bottom).padding(8)
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .ignoresSafeArea(.container)
    .foregroundStyle(Color.cream)
    .accessibilityAddTraits(.isModal).accessibilityAction(.escape, close)
    .sheet(isPresented: $showingCredits) { CreditsView(theme: theme) }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
      switch result {
      case .success(let url):
        ws.restore(url)
        if ws.error == nil {
          close()
        } else {
          issue = ws.error
          ws.error = nil
        }
      case .failure(let e):
        if (e as NSError).code != NSUserCancelledError { issue = e.localizedDescription }
      }
    }
    .sheet(item: $export) { item in
      ExportFolder(folder: item.url).ignoresSafeArea().onDisappear {
        try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent())
      }
    }
  }
  private func panel<Body: View>(bottom: CGFloat, @ViewBuilder body: () -> Body) -> some View {
    VStack(spacing: 0) {
      SheetHandle()
        .padding(.top, 14).padding(.bottom, 10)
      body()
    }.padding(.horizontal, 18).padding(.bottom, max(20, bottom)).markPanel(theme)
  }
  @ViewBuilder private var contents: some View {
    VStack(alignment: .leading, spacing: 15) {
      if ask {
        Tape(confirm, Color.gold)
        Text(confirmMessage).padding(.vertical, 6)
        Button(confirmAction) {
          ask = false
          if confirm.hasPrefix("Replace") {
            importing = true
          } else if confirm.hasPrefix("Clear") {
            ws.change {
              $0.turns.removeAll()
              $0.appMessages.removeAll()
            }
          } else {
            reset()
          }
        }.buttonStyle(MenuKey(fill: theme.hot, ink: theme.hotInk))
        Button("Cancel") { ask = false }.buttonStyle(MenuKey())
      } else {
        group("Talk") { slider("Send when I stop talking", $preferences.values.autoFinish) }
        group("Chat") {
          slider("Show stickers", $preferences.values.stickers)
          slider("Show thinking", $preferences.values.thinking)
          slider("Show tool calls", $preferences.values.toolcalls)
        }
        group("Appearance") {
          choices("Theme", "Thunder", "Love", $preferences.values.love)
          choices("Header fade", "Halftone", "Scanlines", $preferences.values.scanlines)
        }
        group("Notes") {
          action("Export data") {
            do { export = PresentationItem(url: try ws.snapshot()) } catch {
              issue = error.localizedDescription
            }
          }
          action("Import data") { confirmation("Replace this notebook?") }
        }.disabled(ws.busy)
        group("System") {
          documentLink("Support", url: URL(string: "https://markthe.ai/support.html")!)
          documentLink("Privacy policy", url: URL(string: "https://markthe.ai/privacy.html")!)
          action("Credits & licenses") { showingCredits = true }
          action("Clear chat") { confirmation("Clear the chat?") }.disabled(ws.busy)
          action("Reset data") { confirmation("Reset all data?") }.disabled(ws.busy)
        }
        if let issue = issue ?? preferences.issue { Text(issue).foregroundStyle(Color.gold) }
        Button("Done", action: close).buttonStyle(MenuKey()).padding(.top, 6)
      }
    }.font(.system(size: 15.5)).padding(.horizontal, 3).padding(.bottom, 5)
  }
  func group<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Tape(title)
      VStack(spacing: 2, content: content)
        .background(Color(hex: 0x3d2760)).clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color(hex: 0x49305e), lineWidth: 2))
        .background {
          RoundedRectangle(cornerRadius: 16).fill(Color(hex: 0x10071b)).offset(y: 4)
        }
    }
  }
  func row<C: View>(_ title: String, @ViewBuilder control: () -> C) -> some View {
    HStack(spacing: 9) {
      Text(title).multilineTextAlignment(.leading)
      Spacer(minLength: 2)
      control()
    }.padding(.horizontal, 14).frame(minHeight: 44).background(theme.card).contentShape(Rectangle())
  }
  func slider(_ title: String, _ value: Binding<Bool>) -> some View {
    Button {
      value.wrappedValue.toggle()
    } label: {
      row(title) {
        Art("switch-" + theme.name + (value.wrappedValue ? "-on" : "-off"))
          .frame(width: 60, height: 40)
      }
    }.buttonStyle(.plain)
      .accessibilityRepresentation { Toggle(title, isOn: value) }
  }
  func choices(_ title: String, _ a: String, _ b: String, _ value: Binding<Bool>) -> some View {
    row(title) {
      SettingsKey(title: a, theme: theme, selected: !value.wrappedValue) { value.wrappedValue = false }
      SettingsKey(title: b, theme: theme, selected: value.wrappedValue) { value.wrappedValue = true }
    }
  }
  private func documentLink(_ title: String, url: URL) -> some View {
    Link(destination: url) {
      row(title) { Image(systemName: "arrow.up.right").accessibilityHidden(true) }
    }.buttonStyle(.plain)
  }
  func action(_ title: String, perform: @escaping () -> Void) -> some View {
    Button(action: perform) { row(title) { EmptyView() } }.buttonStyle(.plain)
  }
  func confirmation(_ s: String) {
    confirm = s
    ask = true
  }
}

private struct CreditsView: View {
  @Environment(\.dismiss) private var dismiss
  let theme: Palette

  var body: some View {
    VStack(spacing: 16) {
      SheetHandle()
      Tape("Credits & licenses")
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          Text("Mark").font(.headline)
          Text("Mark-1.6B is fine-tuned from IBM Granite 4.0 1B Base. Search uses IBM Granite Embedding 30M English. Mark-Stickers is fine-tuned from Google BERT-Tiny.")
          Text("Talk uses OpenAI Whisper. The ggml authors provide llama.cpp and whisper.cpp.")
          Text("Bungee and Bungee Shade by the Bungee Project Authors. Permanent Marker by Font Diner, Inc.")
          document("Model and software notices", file: "NOTICE")
          document("Granite, BERT and Permanent Marker · Apache 2.0", file: "Apache-2.0")
          document("Whisper · MIT", file: "whisper-weights")
          document("llama.cpp · MIT", file: "llama.cpp")
          document("whisper.cpp · MIT", file: "whisper.cpp")
          document("Bungee and Bungee Shade · SIL OFL 1.1", file: "bungee")
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
      Button("Done") { dismiss() }.buttonStyle(MenuKey())
    }.padding(20).foregroundStyle(Color.cream).tint(theme.accent)
      .markPanel(theme).presentationBackground(.clear)
  }

  private func document(_ title: String, file: String) -> some View {
    DisclosureGroup(title) {
      if let url = Bundle.main.url(forResource: file, withExtension: "txt", subdirectory: "Licenses"),
         let text = try? String(contentsOf: url, encoding: .utf8) {
        Text(verbatim: text).font(.footnote).textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
      } else {
        Text("Could not open the bundled document.").foregroundStyle(Color.gold)
      }
    }.padding(12).background(theme.card, in: RoundedRectangle(cornerRadius: 14))
  }
}

private struct SettingsKey: View {
  let title: String, theme: Palette
  var selected = false
  let tap: () -> Void
  var body: some View {
    Button(action: tap) {
      Text(title).font(.custom("Bungee-Regular", size: 11)).padding(.horizontal, 10)
        .frame(minHeight: 26)
    }.buttonStyle(
      Raised(
        fill: selected ? theme.accent : Color.plum,
        ink: selected ? theme.accentInk : Color.cream, radius: 8, lift: 3, latched: selected)
    )
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

#if DEBUG
private struct ModelDebugControls: View {
  let p: Palette
  @EnvironmentObject private var ws: Workspace
  @EnvironmentObject private var preferences: AppPreferences

  var body: some View {
    let turns = preferences.debug.turns
    let toolCallLimit = preferences.debug.toolCallLimit
    let temperature = preferences.debug.temperature
    VStack(alignment: .leading, spacing: 2) {
      counter("Previous turns", value: String(turns), canDecrease: turns > 0,
              less: { preferences.debug.turns = max(0, turns - 1) },
              more: { if turns < Int.max { preferences.debug.turns += 1 } })
      counter("Tool call limit", value: String(toolCallLimit), canDecrease: toolCallLimit > 0,
              less: { preferences.debug.toolCallLimit = max(0, toolCallLimit - 1) },
              more: { if toolCallLimit < Int.max { preferences.debug.toolCallLimit += 1 } })
      counter("Temperature", value: temperature.formatted(.number.precision(.fractionLength(1...3))),
              canDecrease: temperature > 0,
              less: { preferences.debug.temperature = max(0, ((temperature * 10).rounded() - 1) / 10) },
              more: { preferences.debug.temperature = ((temperature * 10).rounded() + 1) / 10 })
      Text("Temperature applies to text inside file-writing tool calls.")
        .font(.footnote).foregroundStyle(Color.dim).padding(.horizontal, 14).padding(.vertical, 5)
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 9) {
          Text("Advance Time")
          Spacer(minLength: 2)
          SettingsKey(title: "Week", theme: p) { ws.advanceTime(.weekOfYear) }
          SettingsKey(title: "Day", theme: p) { ws.advanceTime(.day) }
          SettingsKey(title: "Hour", theme: p) { ws.advanceTime(.hour) }
        }.frame(minHeight: 44)
        TimelineView(.everyMinute) { _ in
          Text(MarkDates.stamp(ws.clock.now())).font(.footnote.monospacedDigit())
            .foregroundStyle(Color.dim).accessibilityIdentifier("debug-app-time")
        }
      }.padding(.horizontal, 14).padding(.bottom, 8)
    }.foregroundStyle(Color.cream).background(p.card)
  }

  private func counter(_ title: String, value: String, canDecrease: Bool,
                       less: @escaping () -> Void, more: @escaping () -> Void) -> some View {
    HStack(spacing: 6) {
      Text(title)
      Spacer(minLength: 4)
      Button(action: less) { Text("−").frame(width: 34, height: 30) }
        .buttonStyle(Raised(fill: Color.plum, ink: Color.cream, radius: 8, lift: 2))
        .accessibilityLabel("Decrease " + title.lowercased()).disabled(!canDecrease)
      Text(value).monospacedDigit().frame(minWidth: 38).accessibilityIdentifier("debug-" + title)
      Button(action: more) { Text("+").frame(width: 34, height: 30) }
        .buttonStyle(Raised(fill: Color.plum, ink: Color.cream, radius: 8, lift: 2))
        .accessibilityLabel("Increase " + title.lowercased())
    }.padding(.horizontal, 14).frame(minHeight: 45)
  }
}

struct ModelDebugSheet: View {
  @Environment(\.dismiss) private var dismiss
  @EnvironmentObject private var preferences: AppPreferences
  private var p: Palette { Palette(love: preferences.values.love) }
  private var versionTitle: String {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    guard let build = info?["CFBundleVersion"] as? String else { return "Version \(version)" }
    return "Version \(version) (\(build))"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      SheetHandle()
      Tape(versionTitle)
      ModelDebugControls(p: p).clipShape(RoundedRectangle(cornerRadius: 12))
      Button("Done") { dismiss() }.buttonStyle(MenuKey())
    }.padding(16).markPanel(p).presentationBackground(.clear).onAppear { preferences.debug.enabled = true }
      .presentationDetents([.height(395), .large]).presentationDragIndicator(.hidden)
  }
}

#endif

extension View {
  @ViewBuilder func debugTitle(singleTap: (() -> Void)? = nil, tripleTap: (() -> Void)? = nil,
                               onOpen: (() -> Void)? = nil) -> some View {
    #if DEBUG
    modifier(DebugTitleGesture(singleTap: singleTap, tripleTap: tripleTap, onOpen: onOpen))
    #else
    if let singleTap {
      Button(action: singleTap) { self.contentShape(Rectangle()) }.buttonStyle(.plain)
    } else {
      self
    }
    #endif
  }
}

#if DEBUG
private struct DebugTitleGesture: ViewModifier {
  let singleTap: (() -> Void)?, tripleTap: (() -> Void)?, onOpen: (() -> Void)?
  @EnvironmentObject private var preferences: AppPreferences
  @State private var controls = false
  func body(content: Content) -> some View {
    let triple = TapGesture(count: 3).onEnded {
      onOpen?()
      preferences.debug.enabled = true
      if let tripleTap { tripleTap() } else { controls = true }
    }
    Group {
      if let singleTap {
        content.contentShape(Rectangle())
          .gesture(triple.exclusively(before: TapGesture().onEnded { singleTap() }))
          .accessibilityAddTraits(.isButton).accessibilityAction { singleTap() }
      } else {
        content.contentShape(Rectangle()).gesture(triple)
      }
    }
    .accessibilityAction(named: "Debug controls") { onOpen?(); preferences.debug.enabled = true; controls = true }
    .sheet(isPresented: $controls) { ModelDebugSheet() }
  }
}
#endif
