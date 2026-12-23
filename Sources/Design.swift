import SwiftUI

extension Color {
  init(hex: Int) {
    self.init(
      red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  static let edge = Color(hex: 0x1a0b2e), cream = Color(hex: 0xf5ead0), lime = Color(hex: 0xc8f031)
  static let pink = Color(hex: 0xff2d87), teal = Color(hex: 0x2fe0d5), gold = Color(hex: 0xffc93c),
    plum = Color(hex: 0x563979)
  static let dim = Color(hex: 0xcdbfe6), muted = Color(hex: 0x9583b5)
}
struct Palette {
  let love: Bool
  var name: String { love ? "love" : "thunder" }
  var bg: Color { Color(hex: love ? 0x1e0a22 : 0x170b26) }
  var card: Color { Color(hex: love ? 0x36163d : 0x2a1747) }
  var accent: Color { love ? .pink : Color.lime }
  var hot: Color { love ? Color.gold : .pink }
  var hotInk: Color { love ? Color.edge : .white }
  var accentInk: Color { love ? .white : .edge }
  static let shells = [0xff5fa2, 0x3fe4cf, 0xffc93c, 0xa77bff, 0xc8f031, 0xff8a3d].map(
    Color.init(hex:))
}
struct Art: View {
  let name: String
  var caps: EdgeInsets?
  var template: Bool
  init(_ name: String, caps: EdgeInsets? = nil, template: Bool = false) {
    self.name = name
    self.caps = caps
    self.template = template
  }
  private static let cache = NSCache<NSString, UIImage>()
  private var bitmap: UIImage? {
    if let img = Self.cache.object(forKey: name as NSString) { return img }
    guard let path = Bundle.main.path(forResource: name, ofType: "png", inDirectory: "Art"),
      let img = UIImage(contentsOfFile: path)
    else { return nil }
    Self.cache.setObject(img, forKey: name as NSString)
    return img
  }
  var body: some View {
    if let bitmap {
      if let caps, let cg = bitmap.cgImage {
        Image(uiImage: UIImage(cgImage: cg, scale: 2, orientation: .up))
          .resizable(capInsets: caps, resizingMode: .stretch).accessibilityHidden(true)
      } else {
        Image(uiImage: bitmap).renderingMode(template ? .template : .original).resizable().accessibilityHidden(true)
      }
    }
  }

  /// Carry the paint at the edge of a deck into a side inset without copying any keys or grilles.
  @ViewBuilder func edgeStrip(trailing: Bool, width: CGFloat) -> some View {
    if width > 0, let image = bitmap?.cgImage,
       let strip = image.cropping(to: CGRect(x: trailing ? image.width - 1 : 0, y: 0,
                                             width: 1, height: image.height)) {
      Image(decorative: strip, scale: 1).resizable().frame(width: width)
    }
  }
}

/// Only the decorative layer reaches beyond the horizontal safe area.
struct HeaderBand: View {
  let name: String
  let top: CGFloat, height: CGFloat
  var body: some View {
    GeometryReader { g in
      Art(name).frame(width: g.size.width, height: height).offset(y: -top)
    }
    .ignoresSafeArea(.container, edges: .horizontal)
    .allowsHitTesting(false)
  }
}
struct Backdrop: View {
  let p: Palette
  var body: some View {
    ZStack {
      p.bg
      RadialGradient(
        colors: [Color.pink.opacity(0.14), .clear], center: .topTrailing, startRadius: 0,
        endRadius: 260)
      RadialGradient(
        colors: [Color.teal.opacity(0.08), .clear], center: .bottomLeading, startRadius: 0,
        endRadius: 240)
      Canvas { ctx, size in
        var dots = Path()
        for x in stride(from: 0, to: size.width, by: 7) {
          for y in stride(from: 0, to: size.height, by: 7) {
            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.8, height: 1.8))
          }
        }
        ctx.fill(dots, with: .color(.white.opacity(0.05)))
      }
    }.ignoresSafeArea().allowsHitTesting(false)
  }
}
struct Raised: ButtonStyle {
  var fill: Color = Color.plum, ink: Color = Color.cream, radius: CGFloat = 12, lift: CGFloat = 4
  var latched = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.foregroundStyle(ink).padding(.vertical, 2)
      .modifier(KeySurface(fill: fill, radius: radius, lift: lift, pressed: latched || configuration.isPressed))
  }
}

struct KeySurface: ViewModifier {
  let fill: Color, radius: CGFloat, lift: CGFloat, pressed: Bool

  func body(content: Content) -> some View {
    let cap = RoundedRectangle(cornerRadius: radius, style: .circular)
    // The demo's 2.5-point rim sits entirely outside the colored cap.
    let rim = cap.inset(by: -2.5)
    let depth = pressed ? 1 : lift
    let side = fill == Color.plum ? Color(hex: 0x2b1843) : fill.mix(with: .black, by: 0.5)
    let colors = fill == Color.plum
      ? [Color(hex: 0x5f4186), Color(hex: 0x472b6b)]
      : [fill.mix(with: .white, by: 0.36), fill, fill]
    let face = LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
    return content.background {
      ZStack {
        rim.fill(Color.edge).offset(y: depth)
        cap.fill(side).offset(y: depth)
        rim.fill(Color.edge)
        cap.fill(face.shadow(.inner(color: pressed ? .black.opacity(0.18) : .white.opacity(0.16),
                                    radius: 0, y: 2)))
      }.allowsHitTesting(false)
    }
    .contentShape(Rectangle().inset(by: -2.5))
    .offset(y: pressed ? lift - 1 : 0)
  }
}
struct DemoGlyph: View {
  let name: String, size: CGFloat
  init(_ name: String, size: CGFloat) { self.name = name; self.size = size }
  var body: some View { Art("glyph-" + name, template: true).frame(width: size, height: size) }
}
struct Key: View {
  var icon: String, label: String, fill: Color = Color.plum, ink: Color = Color.cream
  var latched = false
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      DemoGlyph(icon, size: 19).frame(width: 38, height: 34)
    }.buttonStyle(Raised(fill: fill, ink: ink, radius: 22, latched: latched))
      .accessibilityLabel(label).accessibilityAddTraits(latched ? .isSelected : [])
  }
}
struct Tape: View {
  let title: String
  var color: Color = .teal
  init(_ title: String, _ color: Color = .teal) {
    self.title = title
    self.color = color
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 3)
    Text(title.uppercased()).font(.custom("Bungee-Regular", size: 10)).tracking(1.3)
      .foregroundStyle(Color.edge).padding(.horizontal, 9).padding(.vertical, 4)
      .background {
        ZStack {
          shape.inset(by: -2).fill(Color.edge).offset(y: 3)
          shape.inset(by: -2).fill(Color.edge)
          shape.fill(color.shadow(.inner(color: .white.opacity(0.4), radius: 0, y: 1.5)))
        }
      }
      .rotationEffect(.degrees(-1.5))
  }
}
struct LabelTapeShape: Shape {
  func path(in r: CGRect) -> Path {
    let outline = [(0.0, 0.08), (0.03, 0), (0.97, 0.04), (1, 0), (0.98, 0.5),
                   (1, 0.96), (0.96, 1), (0.04, 0.94), (0, 1), (0.02, 0.5)]
    return Path { p in
      for (i, point) in outline.enumerated() {
        let pt = CGPoint(x: r.minX + point.0 * r.width, y: r.minY + point.1 * r.height)
        if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
      }
      p.closeSubpath()
    }
  }
}
struct SheetHandle: View {
  var body: some View {
    Capsule().fill(.white.opacity(0.3)).frame(width: 44, height: 6)
      .background(Capsule().stroke(Color.edge, lineWidth: 3))
      .frame(maxWidth: .infinity).accessibilityHidden(true)
  }
}
struct SheetTitle: View {
  let text: String
  var body: some View {
    Text(text).font(.custom("PermanentMarker-Regular", size: 19)).foregroundStyle(Color.noteInk)
      .padding(.horizontal, 18).padding(.vertical, 5).background(Color.cream, in: LabelTapeShape())
      .rotationEffect(.degrees(-2)).frame(maxWidth: .infinity).debugTitle()
  }
}
struct MarkTitle: View {
  let text: String
  var size: CGFloat = 36
  var body: some View {
    let title = Text(text).font(.custom("Bungee-Regular", size: size)).lineLimit(1).minimumScaleFactor(0.55)
    title.foregroundStyle(Color(hex: 0xfff8e6))
      .background {
        ZStack {
          title.offset(x: -1)
          title.offset(x: 1)
          title.offset(y: -1)
          title.offset(y: 1)
        }.foregroundStyle(Color.edge).accessibilityHidden(true)
      }
      .compositingGroup().shadow(color: Color.edge, radius: 0, x: 1.5, y: 2)
      .transformEffect(CGAffineTransform(a: 1, b: 0, c: -0.105, d: 1, tx: size * 0.05, ty: 0))
      .rotationEffect(.degrees(-3))
      .accessibilityElement(children: .ignore).accessibilityLabel(text)
  }
}
enum Page: String, CaseIterable { case chat, talk, notes }
struct DeckLayout {
  let width: CGFloat, barWidth: CGFloat
  var fullWidth: CGFloat { width + barWidth }
  // Keep the original height and perspective of each part. Share the
  // extra width between the four gaps from grille to grille.
  var gap: CGFloat { barWidth / 4 }
  // Each of the three tap columns gains one gap. The remaining gap
  // splits evenly between the margins, keeping the middle key centered.
  var keyInset: CGFloat { width * 0.15 + gap / 2 }
}

struct Deck: View {
  /// Height always follows the usable width, even on the compact Duo.
  static let aspect: CGFloat = 408 / 128
  static let keysCenter: CGFloat = 0.6, keysHeight: CGFloat = 0.70
  static var keysTop: CGFloat { keysCenter - keysHeight / 2 }
  static func height(width: CGFloat) -> CGFloat { width / aspect }
  let page: Page, p: Palette
  let insets: EdgeInsets, layout: DeckLayout
  var select: (Page) -> Void

  private var artwork: some View {
    let name = "deck-" + p.name + "-"
    let art = Art(name + (layout.barWidth > 0 ? "surface" : page.rawValue))
    return ZStack(alignment: .leading) {
      // Ordinary safe area insets still get paint only.
      let trailing = insets.trailing - layout.barWidth
      HStack(spacing: 0) {
        art.edgeStrip(trailing: false, width: insets.leading)
        art.frame(width: layout.fullWidth)
        art.edgeStrip(trailing: true, width: trailing)
      }
      .padding(.leading, -insets.leading)
      .padding(.trailing, -trailing)
      if layout.barWidth > 0 {
        Art(name + "left").frame(width: layout.width)
        ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, tab in
          Art(name + tab.rawValue + (tab == page ? "-down" : "-up"))
            .frame(width: layout.width).offset(x: CGFloat(index + 1) * layout.gap)
        }
        Art(name + "right").frame(width: layout.width).offset(x: layout.barWidth)
      }
    }.allowsHitTesting(false)
  }

  var body: some View {
    GeometryReader { geo in
      artwork
      HStack(spacing: 0) {
        ForEach(Page.allCases, id: \.self) { tab in
          Button {
            select(tab)
          } label: {
            Color.clear.contentShape(Rectangle())
          }
          .accessibilityLabel(tab.rawValue.capitalized)
          .accessibilityAddTraits(tab == page ? .isSelected : [])
        }
      }.padding(.horizontal, layout.keyInset)
        .frame(height: geo.size.height * Deck.keysHeight).position(
          x: geo.size.width / 2, y: geo.size.height * Deck.keysCenter)
    }.frame(width: layout.fullWidth).padding(.trailing, -layout.barWidth)
  }
}
struct SearchField: View {
  /// The field's height, and the space above and below it under the header.
  static let height: CGFloat = 52, gap: CGFloat = 7
  let title: String, p: Palette
  @Binding var text: String
  var body: some View {
    HStack {
      Image(systemName: "magnifyingglass").foregroundStyle(p.accent)
      TextField(title, text: $text, prompt: Text(title).foregroundColor(Color.dim)).foregroundStyle(
        .white
      ).autocorrectionDisabled()
      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill").foregroundStyle(Color.dim)
        }
      }
    }.font(.system(size: 18, weight: .medium)).padding(.horizontal, 18).frame(height: SearchField.height)
      .background {
        let rim = Capsule().inset(by: -2.5)
        ZStack {
          rim.fill(Color.edge).offset(y: 5)
          Capsule().fill(p.card.mix(with: .black, by: 0.55)).offset(y: 5)
          rim.fill(Color.edge)
          Capsule().fill(p.card)
          Capsule().strokeBorder(p.accent.opacity(0.65), lineWidth: 2)
        }
      }.padding(.horizontal, 16)
  }
}
struct PresentationItem: Identifiable {
  let id = UUID()
  let url: URL
}
struct Activity: UIViewControllerRepresentable {
  let item: URL
  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [item], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, _ in
      try? FileManager.default.removeItem(at: item.deletingLastPathComponent())
    }
    return controller
  }
  func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
struct ExportFolder: UIViewControllerRepresentable {
  let folder: URL
  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    UIDocumentPickerViewController(forExporting: [folder], asCopy: true)
  }
  func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}
}

extension View {
  func markPanel(_ p: Palette) -> some View {
    let shape = RoundedRectangle(cornerRadius: 34)
    return background {
      ZStack(alignment: .top) {
        Color(hex: p.love ? 0x2e1233 : 0x241338)
        Rectangle().fill(p.accent).frame(height: 6)
      }.clipShape(shape)
    }
    .clipShape(shape)
    .overlay(shape.strokeBorder(Color(hex: 0x3d2760), lineWidth: 2))
    .background { shape.fill(.black.opacity(0.5)).blur(radius: 12).offset(y: -3) }
  }
}
struct MenuKey: ButtonStyle {
  var fill = Color.plum, ink = Color.cream
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.custom("Bungee-Regular", size: 13)).frame(maxWidth: .infinity)
      .frame(minHeight: 43).foregroundStyle(ink)
      .modifier(KeySurface(fill: fill, radius: 14, lift: 4, pressed: configuration.isPressed))
  }
}

/// Whether an on-screen keyboard is up. A Mac, or an iPhone with a keyboard attached, types without one, so nothing
/// needs to make room for it there.
final class SoftKeyboard: ObservableObject {
  @Published private(set) var shown = false
  private var observers: [NSObjectProtocol] = []
  init() {
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] note in
      let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect) ?? .zero
      self?.shown = frame.height > 0
    })
    observers.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] _ in
      self?.shown = false
    })
  }
  deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}
