import SwiftUI

/// Source line numbers keep interactive checkboxes attached to the original Markdown.
struct NoteMarkdown {
  enum Kind: Equatable {
    case paragraph
    case heading(Int)
    case quote, code, bullet
    case number(Int)
    case task(Bool)
    case rule
    case table(PipeTable)
  }
  struct Block: Identifiable, Equatable {
    let id: Int, kind: Kind, text: String
  }
  let blocks: [Block]

  private static func lines(_ source: String) -> [String] {
    source.utf8.split(separator: 10, omittingEmptySubsequences: false).map {
      String(decoding: $0, as: UTF8.self)
    }
  }
  static func unindent(_ line: String) -> Substring? {
    if line.hasPrefix("    ") { return line.dropFirst(4) }
    if line.hasPrefix("\t") { return line.dropFirst() }
    return nil
  }

  struct Fence {
    let marker: Character, count: Int
    init?(_ line: String) {
      guard NoteMarkdown.unindent(line) == nil else { return nil }
      let trimmed = line.drop(while: { $0 == " " })
      guard let first = trimmed.first, first == "\u{60}" || first == "~" else { return nil }
      let count = trimmed.prefix(while: { $0 == first }).count
      guard count >= 3 else { return nil }
      self.marker = first
      self.count = count
    }
    func closes(_ line: String) -> Bool {
      let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
      return s.count >= count && s.allSatisfy { $0 == marker }
    }
  }

  struct PipeTable: Equatable {
    enum Column: Equatable { case left, center, right }
    let headers: [String]
    let columns: [Column]
    var rows = [[String]]()

    init?(header: String, divider: String) {
      guard divider.contains("-"), NoteMarkdown.unindent(header) == nil,
        NoteMarkdown.unindent(divider) == nil, let headers = Self.cells(in: header),
        let markers = Self.cells(in: divider), headers.count == markers.count
      else { return nil }
      var columns = [Column]()
      for marker in markers {
        guard marker.wholeMatch(of: /:?-+:?/) != nil else { return nil }
        if marker.hasSuffix(":") {
          columns.append(marker.hasPrefix(":") ? .center : .right)
        } else {
          columns.append(.left)
        }
      }
      self.headers = headers
      self.columns = columns
    }

    static func cells(in line: String) -> [String]? {
      guard line.contains("|") else { return nil }
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      var chars = trimmed.makeIterator()
      var fields = [String]()
      var cell = ""
      while let char = chars.next() {
        if char == "|" {
          fields.append(cell.trimmingCharacters(in: .whitespaces))
          cell = ""
        } else if char == "\\", let escaped = chars.next() {
          if escaped != "|" { cell.append(char) }
          cell.append(escaped)
        } else {
          cell.append(char)
        }
      }
      guard !fields.isEmpty else { return nil }
      if trimmed.hasPrefix("|") { fields.removeFirst() }
      if !cell.isEmpty { fields.append(cell.trimmingCharacters(in: .whitespaces)) }
      return fields.isEmpty ? nil : fields
    }
  }

  init(_ source: String) {
    let lines = Self.lines(source).map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    var result = [Block]()
    var i = 0
    var paragraph = [String]()
    func flush() {
      if !paragraph.isEmpty {
        result.append(
          Block(id: i - paragraph.count, kind: .paragraph, text: paragraph.joined(separator: " ")))
        paragraph.removeAll(keepingCapacity: true)
      }
    }
    while i < lines.count {
      let raw = lines[i]
      let s = raw.trimmingCharacters(in: .whitespaces)
      if let fence = Fence(raw) {
        flush()
        let opening = i
        i += 1
        let start = i
        while i < lines.count && !fence.closes(lines[i]) { i += 1 }
        result.append(
          Block(id: opening, kind: .code, text: lines[start..<i].joined(separator: "\n")))
        if i < lines.count { i += 1 }
        continue
      }
      if !s.isEmpty, paragraph.isEmpty, Self.unindent(raw) != nil {
        let start = i
        var code = [String]()
        while i < lines.count {
          if let content = Self.unindent(lines[i]) {
            code.append(String(content))
          } else if lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
            code.append("")
          } else {
            break
          }
          i += 1
        }
        while code.last == "" { code.removeLast() }
        result.append(Block(id: start, kind: .code, text: code.joined(separator: "\n")))
        continue
      }
      let kind: Kind
      let text: String
      if s.isEmpty {
        flush()
        i += 1
        continue
      } else if let match = s.firstMatch(of: /^(#{1,6})[ \t]+(.+)$/) {
        (kind, text) = (.heading(match.1.count), String(match.2))
      } else if s.wholeMatch(of: /-{3,}|\*{3,}|_{3,}/) != nil {
        (kind, text) = (.rule, "")
      } else if s.hasPrefix(">") {
        flush()
        let start = i
        var quote = [String]()
        while i < lines.count {
          let line = lines[i].trimmingCharacters(in: .whitespaces)
          guard line.hasPrefix(">") else { break }
          quote.append(line.dropFirst().trimmingCharacters(in: .whitespaces))
          i += 1
        }
        result.append(Block(id: start, kind: .quote, text: quote.joined(separator: "\n")))
        continue
      } else if let match = s.firstMatch(of: /^[-*+]\s+\[([ xX])\]\s*(.*)$/) {
        (kind, text) = (.task(match.1 != " "), String(match.2))
      } else if let match = s.firstMatch(of: /^[-*+]\s+(.*)$/) {
        (kind, text) = (.bullet, String(match.1))
      } else if let match = s.firstMatch(of: /^(\d+)[.)]\s+(.*)$/) {
        let number: Int
        if let prior = result.last, prior.id == i - 1, case .number(let n) = prior.kind {
          number = n + 1
        } else {
          number = 1
        }
        (kind, text) = (.number(number), String(match.2))
      } else if i + 1 < lines.count, var table = PipeTable(header: raw, divider: lines[i + 1]) {
        flush()
        let start = i
        i += 2
        while i < lines.count {
          let next = lines[i]
          guard Self.unindent(next) == nil, Fence(next) == nil,
            next.firstMatch(of: /^\s*(?:#{1,6}\s|>|[-*+]\s|\d+[.)]\s)/) == nil,
            let cells = PipeTable.cells(in: next)
          else { break }
          table.rows.append(Array(cells.prefix(table.columns.count)))
          i += 1
        }
        result.append(Block(id: start, kind: .table(table), text: ""))
        continue
      } else {
        paragraph.append(s)
        i += 1
        continue
      }
      flush()
      result.append(Block(id: i, kind: kind, text: text))
      i += 1
    }
    flush()
    blocks = result
  }

  static func togglingTask(_ source: String, at index: Int) -> String? {
    var lines = lines(source)
    guard lines.indices.contains(index),
      let match = lines[index].firstMatch(of: /^\s*[-*+]\s+\[([ xX])\]/)
    else { return nil }
    lines[index].replaceSubrange(
      match.1.startIndex..<match.1.endIndex, with: match.1 == " " ? "x" : " ")
    return lines.joined(separator: "\n")
  }

  static func preview(_ source: String) -> String {
    for line in lines(source) {
      let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !s.isEmpty, !s.hasPrefix("#"), Fence(s) == nil else { continue }
      let value = s.replacing(/^([-*+]\s+(\[[ xX]\]\s*)?|\d+[.)]\s+)/, with: "")
        .filter { !"*\u{60}>_".contains($0) }.trimmingCharacters(in: .whitespaces)
      if !value.isEmpty { return value }
    }
    return "Empty note"
  }
}

extension Color {
  static let noteInk = Color(hex: 0x2a1340)
}

struct NotebookPaper: View {
  var body: some View {
    LinearGradient(
      stops: [
        .init(color: Color(hex: 0xf8f0dc), location: 0),
        .init(color: Color(hex: 0xf4ead0), location: 0.4),
        .init(color: Color(hex: 0xefe3c4), location: 1),
      ], startPoint: .top, endPoint: .bottom
    )
    .overlay {
      Canvas { ctx, size in
        ctx.fill(
          Path(CGRect(x: 40, y: 0, width: 2, height: size.height)),
          with: .color(.pink.opacity(0.38)))
        for y in stride(from: 18.0, through: size.height + 6, by: 28) {
          let center = CGPoint(x: 15, y: y)
          ctx.fill(
            Path(ellipseIn: CGRect(x: 8.7, y: y - 6.3, width: 12.6, height: 12.6)),
            with: .radialGradient(
              Gradient(stops: [
                .init(color: Color(hex: 0x170b26), location: 4.6 / 6.3),
                .init(color: .noteInk.opacity(0.35), location: 5 / 6.3),
                .init(color: .noteInk.opacity(0.35), location: 5.8 / 6.3),
                .init(color: .clear, location: 1),
              ]), center: center, startRadius: 0, endRadius: 6.3))
        }
      }
    }
    .allowsHitTesting(false).accessibilityHidden(true)
  }
}

private struct CodeRun: TextAttribute {}

private struct InlineCodeBackground: TextRenderer {
  let color: Color
  func draw(layout: Text.Layout, in context: inout GraphicsContext) {
    for line in layout {
      for run in line {
        if run[CodeRun.self] != nil {
          let rect = run.typographicBounds.rect.insetBy(dx: 0, dy: -1)
          context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(color))
        }
        context.draw(run)
      }
    }
  }
}

struct MarkdownPage: View {
  let document: NoteMarkdown, p: Palette
  var chat = false
  var onTask: ((Int) -> Void)?
  private var ink: Color { chat ? .white : .noteInk }
  private var bodySize: CGFloat { chat ? 15.5 : 16 }
  private var lineHeight: CGFloat { chat ? 21.4 : 24.8 }

  private func inline(_ text: String) -> Text {
    var value =
      (try? AttributedString(
        markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(text)
    for run in value.runs {
      let part = run.range
      if run.inlinePresentationIntent?.contains(.code) == true {
        value[part].font = .system(size: chat ? 13 : 13.5, design: .monospaced)
      }
      if !chat && run.inlinePresentationIntent?.contains(.emphasized) == true {
        value[part].foregroundColor = ink.opacity(0.8)
      }
      if run.link != nil {
        value[part].underlineStyle = .single
        value[part].foregroundColor = ink
      }
    }
    var output = Text(verbatim: "")
    for run in value.runs {
      let piece = Text(AttributedString(value[run.range]))
      if run.inlinePresentationIntent?.contains(.code) == true {
        let padding = Text(verbatim: "\u{2009}")
        output = output + (padding + piece + padding).customAttribute(CodeRun())
      } else {
        output = output + piece
      }
    }
    return output
  }

  private func margins(_ kind: NoteMarkdown.Kind) -> (top: CGFloat, bottom: CGFloat) {
    switch kind {
    case .heading(1): return (2, 16)
    case .heading(2): return (24, 8)
    case .heading: return (18, 4)
    case .paragraph: return chat ? (0, 0) : (6, 6)
    case .quote, .code, .table: return (12, 12)
    case .rule: return (16, 16)
    default: return (4, 3)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(document.blocks.enumerated()), id: \.element.id) { index, block in
        let prior = index > 0 ? margins(document.blocks[index - 1].kind).bottom : 0
        let gap = max(margins(block.kind).top, prior)
        row(block)
          .padding(.top, chat ? (index == 0 ? 0 : min(max(gap, 4), 8)) : gap)
      }
    }
    .font(.system(size: bodySize, weight: chat ? .medium : .regular))
    .foregroundStyle(ink).tint(ink)
    .textRenderer(
      InlineCodeBackground(color: (chat ? Color.edge : .noteInk).opacity(chat ? 0.4 : 0.09)))
  }

  private func prose(_ text: Text) -> some View {
    let leading = lineHeight - UIFont.systemFont(ofSize: bodySize).lineHeight
    return text.lineSpacing(leading).padding(.vertical, leading / 2)
      .fixedSize(horizontal: false, vertical: true)
  }

  @ViewBuilder private func row(_ block: NoteMarkdown.Block) -> some View {
    switch block.kind {
    case .heading(1) where !chat:
      inline(block.text).font(.custom("Bungee-Regular", size: 28)).padding(.vertical, -2.5)
        .shadow(color: p.hot.opacity(0.55), radius: 0, x: 1, y: 1)
        .rotationEffect(.degrees(-2), anchor: .leading).padding(.leading, -6)
        .accessibilityAddTraits(.isHeader)
    case .heading(2) where !chat:
      inline(block.text).font(.custom("PermanentMarker-Regular", size: 21)).padding(.vertical, -2)
        .padding(.horizontal, 6)
        .background {
          Canvas { ctx, size in
            // CSS linear-gradient(176deg), with hard colour stops at 52% and 88%.
            let slope = tan(4 * CGFloat.pi / 180)
            let span = size.height + size.width * slope
            let top = span * 0.52
            let bottom = span * 0.88
            let tilt = size.width * slope
            let path = Path { p in
              p.move(to: .init(x: 0, y: top))
              p.addLine(to: .init(x: size.width, y: top - tilt))
              p.addLine(to: .init(x: size.width, y: bottom - tilt))
              p.addLine(to: .init(x: 0, y: bottom))
              p.closeSubpath()
            }
            ctx.fill(path, with: .color(p.accent.opacity(0.8)))
          }
        }
        .padding(.leading, -4).accessibilityAddTraits(.isHeader)
    case .heading(let level):
      if chat {
        inline(block.text).font(.system(size: level == 1 ? 21 : 17, weight: .bold))
          .accessibilityAddTraits(.isHeader)
      } else {
        inline(block.text.uppercased()).font(.custom("Bungee-Regular", size: 12)).tracking(1.44)
          .foregroundStyle(ink.opacity(0.7)).accessibilityAddTraits(.isHeader)
      }
    case .paragraph:
      prose(inline(block.text))
    case .table(let table):
      tableView(table).accessibilityIdentifier("markdown-table-\(block.id)")
    case .quote:
      prose(inline(block.text).italic()).foregroundStyle(ink.opacity(chat ? 1 : 0.8))
        .padding(.leading, 18).padding(.vertical, 4)
        .overlay(alignment: .leading) { Rectangle().fill(p.hot).frame(width: 4) }
    case .code:
      ScrollView(.horizontal) {
        Text(verbatim: block.text).font(.system(size: 13.5, design: .monospaced))
          .fixedSize().textSelection(.enabled).padding(11)
      }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(
          (chat ? Color.edge : ink).opacity(chat ? 0.4 : 0.09),
          in: RoundedRectangle(cornerRadius: 6))
    case .rule:
      Canvas { ctx, size in
        let path = Path { line in
          line.move(to: .init(x: 0, y: 1))
          line.addLine(to: .init(x: size.width, y: 1))
        }
        ctx.stroke(path, with: .color(ink.opacity(0.25)), style: .init(lineWidth: 2, dash: [6, 4]))
      }.frame(height: 2).accessibilityHidden(true)
    case .bullet, .number:
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Group {
          if case .number(let n) = block.kind { Text(verbatim: String(n) + ".") } else { Text("•") }
        }.foregroundStyle(Color.pink).frame(minWidth: 17, alignment: .trailing)
        prose(inline(block.text))
      }.padding(.vertical, 1)
    case .task(let done):
      let label = HStack(alignment: .top, spacing: chat ? 8 : 10) {
        box(done).padding(.top, 2)
        prose(inline(block.text).strikethrough(done && !chat, color: .pink))
          .opacity(done && !chat ? 0.55 : 1)
      }.padding(.vertical, 1)
      if let onTask {
        Button {
          onTask(block.id)
        } label: {
          label.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).multilineTextAlignment(.leading)
          .accessibilityLabel(block.text).accessibilityValue(done ? "Checked" : "Unchecked")
      } else {
        label.accessibilityElement(children: .combine).accessibilityValue(
          done ? "Checked" : "Unchecked")
      }
    }
  }

  /// Each column is as wide as its widest cell on one line, from 32 to 180 points. The width is fixed before the grid lays
  /// out, so a longer cell wraps at it and its row grows to hold every line: a grid left to size flexible cells itself
  /// keeps a row one line high, and the wrapped lines run over the rows below.
  private func columnWidths(_ table: NoteMarkdown.PipeTable) -> [CGFloat] {
    table.columns.indices.map { column in
      let cells = [table.headers[column]] + table.rows.map { column < $0.count ? $0[column] : "" }
      let widest = cells.enumerated().map { row, text -> CGFloat in
        let plain = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
          .map { String($0.characters) } ?? text
        let font = UIFont.monospacedDigitSystemFont(ofSize: bodySize, weight: row == 0 ? .bold : (chat ? .medium : .regular))
        return (plain as NSString).size(withAttributes: [.font: font]).width
      }.max() ?? 0
      return min(180, max(32, ceil(widest) + 2))
    }
  }

  private func tableView(_ table: NoteMarkdown.PipeTable) -> some View {
    let border = ink.opacity(chat ? 0.42 : 0.26)
    let shape = RoundedRectangle(cornerRadius: 6)
    let widths = columnWidths(table)
    return ScrollView(.horizontal) {
      Grid(horizontalSpacing: 0, verticalSpacing: 0) {
        tableRow(table.headers, in: table, widths: widths, isHeader: true)
          .background(chat ? Color.edge.opacity(0.42) : p.accent.opacity(0.26))
        ForEach(table.rows.indices, id: \.self) { index in
          Rectangle().fill(border).frame(height: 1).gridCellUnsizedAxes(.horizontal)
          tableRow(table.rows[index], in: table, widths: widths, isHeader: false)
        }
      }
      .background(chat ? Color.edge.opacity(0.2) : .white.opacity(0.18))
      .clipShape(shape).overlay(shape.strokeBorder(border, lineWidth: 1))
    }.scrollBounceBehavior(.basedOnSize, axes: .horizontal)
  }

  private func tableRow(_ cells: [String], in table: NoteMarkdown.PipeTable, widths: [CGFloat], isHeader: Bool) -> some View {
    GridRow(alignment: .firstTextBaseline) {
      ForEach(table.columns.indices, id: \.self) { index in
        let column = table.columns[index]
        let (direction, anchor): (TextAlignment, Alignment) = switch column {
        case .left: (.leading, .leading)
        case .center: (.center, .center)
        case .right: (.trailing, .trailing)
        }
        let cell = inline(index < cells.count ? cells[index] : "")
        let header = table.headers[index].isEmpty ? Text("Column \(index + 1)") : inline(table.headers[index])
        cell.fontWeight(isHeader ? .bold : nil).monospacedDigit()
          .multilineTextAlignment(direction)
          .fixedSize(horizontal: false, vertical: true)
          .frame(width: widths[index], alignment: anchor)
          .padding(.horizontal, 10).padding(.vertical, 7)
          .accessibilityAddTraits(isHeader ? .isHeader : [])
          .accessibilityLabel(header)
          .accessibilityValue(isHeader ? Text(verbatim: "") : cell)
      }
    }
  }

  private func box(_ done: Bool) -> some View {
    let shape = RoundedRectangle(cornerRadius: 5)
    return shape.fill(
      done
        ? (chat ? Color.lime : p.accent) : (chat ? Color.edge.opacity(0.35) : Color(hex: 0xfffaf0))
    )
    .overlay(shape.strokeBorder(chat ? Color.white : ink, lineWidth: 2.5))
    .overlay {
      if done {
        DemoGlyph("check", size: 13).foregroundStyle(Color.noteInk)
      }
    }
    .frame(width: chat ? 19 : 20, height: chat ? 19 : 20)
    .compositingGroup().shadow(color: chat ? .edge : ink, radius: 0, x: chat ? 0 : 2, y: 2)
    .rotationEffect(.degrees(done ? -8 : 0)).accessibilityHidden(true)
  }
}
