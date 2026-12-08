import AppKit
import OttoModels
import SwiftUI
import os

/// Renders agent prose as structured markdown: headings, fenced code (including ASCII/Mermaid
/// diagrams), lists, tables, quotes, and inline emphasis. Built for the conversation surface —
/// calm typography over the Otto palette rather than a general-purpose markdown engine.
/// Equatable so streaming snapshot updates skip re-parsing unchanged messages.
struct MarkdownMessageView: View, Equatable {
  let text: String
  let scale: Double
  let palette: OttoPalette
  let assetDirectory: URL?
  let presentedBlocks: [MarkdownBlock]?
  let resultScope: String

  init(
    text: String,
    scale: Double,
    palette: OttoPalette,
    assetDirectory: URL? = nil,
    presentedBlocks: [MarkdownBlock]? = nil,
    resultScope: String = ""
  ) {
    self.text = text
    self.scale = scale
    self.palette = palette
    self.assetDirectory = assetDirectory
    self.presentedBlocks = presentedBlocks
    self.resultScope = resultScope
  }

  nonisolated static func == (lhs: MarkdownMessageView, rhs: MarkdownMessageView) -> Bool {
    lhs.text == rhs.text && lhs.scale == rhs.scale && lhs.palette == rhs.palette
      && lhs.assetDirectory == rhs.assetDirectory && lhs.presentedBlocks == rhs.presentedBlocks
      && lhs.resultScope == rhs.resultScope
  }

  var body: some View {
    let blocks = presentedBlocks ?? MarkdownBlockParser.parse(text)
    VStack(alignment: .leading, spacing: 9 * scale) {
      ForEach(blocks) { block in
        MarkdownBlockRowView(
          content: block.content,
          scale: scale,
          palette: palette,
          assetDirectory: assetDirectory,
          resultScope: resultScope
        )
        .equatable()
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Renders one parsed markdown block behind an `Equatable` boundary so streaming updates to the
/// trailing active block skip rebuilding every already-settled block above it.
private struct MarkdownBlockRowView: View, Equatable {
  let content: MarkdownBlockContent
  let scale: Double
  let palette: OttoPalette
  let assetDirectory: URL?
  let resultScope: String

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.content == rhs.content && lhs.scale == rhs.scale && lhs.palette == rhs.palette
      && lhs.assetDirectory == rhs.assetDirectory && lhs.resultScope == rhs.resultScope
  }

  private var baseSize: Double { max(9, 11.5 * scale) }

  var body: some View {
    blockView(content)
  }

  @ViewBuilder
  private func blockView(_ block: MarkdownBlockContent) -> some View {
    switch block {
    case .paragraph(let source):
      if let chip = MarkdownLinkChip.standalone(from: source) {
        LinkChipView(chip: chip, scale: scale)
      } else {
        Text(inline(source))
          .font(.ottoDisplay(baseSize))
          .foregroundStyle(palette.paper)
          .lineSpacing(4 * scale)
          .fixedSize(horizontal: false, vertical: true)
          .modifier(MarkdownInlineLinkInteraction(source: source))
      }

    case .heading(let level, let source):
      Text(inline(source))
        .font(.ottoDisplay(baseSize * headingMultiplier(level)).weight(.bold))
        .foregroundStyle(palette.paper)
        .padding(.top, level <= 2 ? 5 * scale : 3 * scale)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(MarkdownInlineLinkInteraction(source: source))

    case .code(let language, let code):
      if language?.lowercased() == "mermaid" {
        MermaidDiagramView(source: code, scale: scale)
      } else {
        CodeBlockView(language: language, code: code, scale: scale)
      }

    case .list(let items):
      VStack(alignment: .leading, spacing: 4 * scale) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
          HStack(alignment: .firstTextBaseline, spacing: 7 * scale) {
            Text(item.marker)
              .font(.ottoMono(baseSize * 0.72, weight: .bold))
              .foregroundStyle(palette.signal.opacity(0.85))
              .frame(minWidth: 13 * scale, alignment: .trailing)
            Text(inline(item.text))
              .font(.ottoDisplay(baseSize))
              .foregroundStyle(palette.paper)
              .lineSpacing(3.5 * scale)
              .fixedSize(horizontal: false, vertical: true)
              .modifier(MarkdownInlineLinkInteraction(source: item.text))
          }
          .padding(.leading, Double(item.indent) * 14 * scale)
        }
      }

    case .quote(let source):
      HStack(alignment: .top, spacing: 9 * scale) {
        RoundedRectangle(cornerRadius: 2)
          .fill(palette.signal.opacity(0.55))
          .frame(width: 3)
        Text(inline(source))
          .font(.ottoDisplay(baseSize))
          .foregroundStyle(palette.muted)
          .lineSpacing(3.5 * scale)
          .fixedSize(horizontal: false, vertical: true)
          .modifier(MarkdownInlineLinkInteraction(source: source))
      }

    case .table(let header, let rows):
      ScrollView(.horizontal, showsIndicators: true) {
        Grid(alignment: .leading, horizontalSpacing: 24 * scale, verticalSpacing: 10 * scale) {
          GridRow {
            ForEach(Array(header.enumerated()), id: \.offset) { _, cell in
              Text(inline(cell))
                .font(.ottoDisplay(max(11, baseSize)).weight(.semibold))
                .tracking(0.5 * scale)
                .foregroundStyle(palette.muted)
                .modifier(MarkdownInlineLinkInteraction(source: cell))
            }
          }
          Divider().overlay(palette.paper.opacity(0.14)).gridCellUnsizedAxes(.horizontal)
          ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            GridRow {
              ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                Text(inline(cell))
                  .font(.ottoDisplay(max(12, baseSize)))
                  .foregroundStyle(palette.paper)
                  .modifier(MarkdownInlineLinkInteraction(source: cell))
              }
            }
          }
        }
        .padding(16 * scale)
      }
      .background(palette.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: 9 * scale))
      .overlay(
        RoundedRectangle(cornerRadius: 9 * scale)
          .stroke(palette.paper.opacity(0.07), lineWidth: 1)
      )

    case .email(let draft):
      ChatEmailCard(draft: draft, scale: scale, palette: palette, storageScope: resultScope)

    case .inbox(let inbox):
      ChatInboxCard(storageScope: resultScope, inbox: inbox, scale: scale, palette: palette)

    case .answerCard(let card):
      AnswerCardView(card: card, scale: scale)

    case .rule:
      Rectangle()
        .fill(palette.paper.opacity(0.12))
        .frame(height: 1)
        .padding(.vertical, 3 * scale)

    case .image(let alt, let target):
      MarkdownImageView(
        alt: alt,
        target: target,
        assetDirectory: assetDirectory,
        scale: scale
      )
    }
  }

  private func headingMultiplier(_ level: Int) -> Double {
    switch level {
    case 1: 1.45
    case 2: 1.25
    case 3: 1.12
    default: 1.0
    }
  }

  private func inline(_ source: String) -> AttributedString {
    var attributed = InlineMarkdownCache.parse(source)
    var linkInsertions: [(Range<AttributedString.Index>, URL)] = []
    for run in attributed.runs {
      if let intent = run.inlinePresentationIntent, intent.contains(.code) {
        attributed[run.range].font = .ottoMono(baseSize * 0.88)
        attributed[run.range].foregroundColor = palette.cyan
        attributed[run.range].backgroundColor = palette.paper.opacity(0.07)
      }
      if let url = run.link {
        attributed[run.range].foregroundColor = palette.cyan
        attributed[run.range].underlineStyle = .single
        linkInsertions.append((run.range, url))
      }
    }
    // Prefix each link with a small open affordance that shares the link target, inserted back
    // to front so earlier ranges stay valid while mutating.
    for (range, url) in linkInsertions.reversed() {
      var marker = AttributedString("↗\u{00A0}")
      marker.link = url
      marker.foregroundColor = palette.cyan
      attributed.insert(marker, at: range.lowerBound)
    }
    return attributed
  }
}

/// Caches the inline markdown parse, the costly part of styling a line. Palette and size are
/// applied afterwards, so one entry serves every theme and scale.
enum InlineMarkdownCache {
  private final class Parsed: @unchecked Sendable {
    let value: AttributedString
    let hasLink: Bool
    init(_ value: AttributedString) {
      self.value = value
      self.hasLink = value.runs.contains { $0.link != nil }
    }
  }

  nonisolated(unsafe) private static let cache: NSCache<NSString, Parsed> = {
    let cache = NSCache<NSString, Parsed>()
    cache.countLimit = 8_000
    return cache
  }()

  private static func entry(for source: String) -> Parsed {
    let key = source as NSString
    if let cached = cache.object(forKey: key) { return cached }
    let parsed =
      (try? AttributedString(
        markdown: source,
        options: AttributedString.MarkdownParsingOptions(
          interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
      )) ?? AttributedString(source)
    let box = Parsed(parsed)
    cache.setObject(box, forKey: key)
    return box
  }

  static func parse(_ source: String) -> AttributedString {
    entry(for: source).value
  }

  static func containsLink(_ source: String) -> Bool {
    entry(for: source).hasLink
  }
}

/// SwiftUI's selectable-text overlay consumes clicks before attributed-string links receive
/// them. Completed transcript rows deliberately enable selection at an ancestor, so link-bearing
/// inline blocks opt out locally. Plain prose still inherits selection, while links keep the
/// native `openURL` route installed by the conversation surface.
struct MarkdownInlineLinkInteraction: ViewModifier {
  let source: String

  @ViewBuilder
  func body(content: Content) -> some View {
    if MarkdownInlineLinkPolicy.containsLink(source) {
      content.textSelection(.disabled)
    } else {
      content
    }
  }
}

enum MarkdownInlineLinkPolicy {
  static func containsLink(_ source: String) -> Bool {
    InlineMarkdownCache.containsLink(source)
  }
}

private struct MarkdownImageView: View {
  @Environment(\.ottoPalette) private var palette
  let alt: String
  let target: String
  let assetDirectory: URL?
  let scale: Double

  private var remoteURL: URL? {
    guard let url = URL(string: target), ["http", "https"].contains(url.scheme?.lowercased())
    else { return nil }
    return url
  }

  private var localImage: NSImage? {
    guard let url = ChatImageReference.localURL(target, directory: assetDirectory) else {
      return nil
    }
    return NSImage(contentsOf: url)
  }

  @State private var enlarged = false

  var body: some View {
    Group {
      if let remoteURL {
        AsyncImage(url: remoteURL) { phase in
          if let image = phase.image {
            image.resizable().scaledToFit()
          } else if phase.error != nil {
            placeholder
          } else {
            ProgressView()
          }
        }
      } else if let localImage {
        Image(nsImage: localImage).resizable().scaledToFit()
      } else {
        placeholder
      }
    }
    .frame(maxWidth: .infinity, maxHeight: 420 * scale, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .contentShape(Rectangle())
    .onTapGesture { enlarged = true }
    .accessibilityLabel(alt.isEmpty ? "Image" : alt)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { enlarged = true }
    .help("Click to enlarge")
    .sheet(isPresented: $enlarged) {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(alt.isEmpty ? "Image" : alt).font(.headline)
          Spacer()
          Button("Done") { enlarged = false }.keyboardShortcut(.cancelAction)
        }
        if let localImage {
          Image(nsImage: localImage).resizable().scaledToFit()
        } else if let remoteURL {
          AsyncImage(url: remoteURL) { image in
            image.resizable().scaledToFit()
          } placeholder: {
            ProgressView()
          }
        } else {
          placeholder
        }
      }
      .padding(20)
      .frame(minWidth: 600, idealWidth: 900, minHeight: 450, idealHeight: 700)
    }
    .clipShape(RoundedRectangle(cornerRadius: 10 * scale))
    .overlay(
      RoundedRectangle(cornerRadius: 10 * scale)
        .stroke(palette.paper.opacity(0.08), lineWidth: 1)
    )
  }

  private var placeholder: some View {
    Label(alt.isEmpty ? "Image unavailable" : alt, systemImage: "photo")
      .font(.ottoDisplay(max(9, 11 * scale)))
      .foregroundStyle(palette.muted)
      .frame(maxWidth: .infinity, minHeight: 80 * scale)
      .background(palette.raised.opacity(0.5))
  }
}

// MARK: - Link chips

/// A paragraph that is nothing but one markdown link renders as a chip with the site's icon —
/// the "logo + name" reference treatment for sources and documentation links.
struct MarkdownLinkChip: Equatable {
  let title: String
  let url: URL

  var host: String { url.host ?? url.absoluteString }

  var faviconURL: URL? {
    guard let host = url.host, var components = URLComponents(string: "https://\(host)") else {
      return nil
    }
    components.path = "/favicon.ico"
    return components.url
  }

  static func standalone(from source: String) -> MarkdownLinkChip? {
    let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix("["), trimmed.hasSuffix(")"),
      let titleEnd = trimmed.range(of: "]("),
      !trimmed[trimmed.index(after: trimmed.startIndex)..<titleEnd.lowerBound].contains("]")
    else { return nil }
    let title = String(trimmed[trimmed.index(after: trimmed.startIndex)..<titleEnd.lowerBound])
    let target = String(trimmed[titleEnd.upperBound..<trimmed.index(before: trimmed.endIndex)])
    guard !target.contains(")"), !target.contains(" "),
      let url = URL(string: target), url.scheme?.hasPrefix("http") == true, !title.isEmpty
    else { return nil }
    return MarkdownLinkChip(title: title, url: url)
  }
}

private struct LinkChipView: View {
  @Environment(\.ottoPalette) private var palette
  @Environment(\.openURL) private var openURL
  let chip: MarkdownLinkChip
  let scale: Double

  var body: some View {
    Button {
      openURL(chip.url)
    } label: {
      HStack(spacing: 7 * scale) {
        AsyncImage(url: chip.faviconURL) { phase in
          if let image = phase.image {
            image.resizable().scaledToFit()
          } else {
            Image(systemName: "link")
              .font(.system(size: max(7, 8 * scale), weight: .semibold))
              .foregroundStyle(palette.cyan)
          }
        }
        .frame(width: 13 * scale, height: 13 * scale)
        .clipShape(RoundedRectangle(cornerRadius: 3 * scale))
        Text(chip.title)
          .font(.ottoDisplay(max(9, 11 * scale)))
          .foregroundStyle(palette.paper)
          .lineLimit(1)
        Text(chip.host)
          .font(.ottoMono(max(6, 7 * scale)))
          .foregroundStyle(palette.muted)
          .lineLimit(1)
        Image(systemName: "arrow.up.right")
          .font(.system(size: max(6, 7 * scale), weight: .bold))
          .foregroundStyle(palette.muted)
      }
      .padding(.horizontal, 10 * scale)
      .padding(.vertical, 6 * scale)
      .background(palette.raised.opacity(0.7), in: Capsule())
      .overlay(Capsule().stroke(palette.paper.opacity(0.1), lineWidth: 1))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    // A link chip remains a single click target even when its surrounding message is selectable.
    .textSelection(.disabled)
    .help(chip.url.absoluteString)
    .accessibilityLabel("Open \(chip.title)")
  }
}

private struct CodeBlockView: View {
  @Environment(\.ottoPalette) private var palette
  let language: String?
  let code: String
  let scale: Double
  @State private var copied = false

  private static let diagramLanguages: Set<String> = [
    "mermaid", "plantuml", "dot", "graphviz", "d2", "ascii", "diagram",
  ]

  private var label: String {
    guard let language, !language.isEmpty else { return "CODE" }
    if Self.diagramLanguages.contains(language.lowercased()) {
      return "DIAGRAM · \(language.uppercased())"
    }
    return language.uppercased()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8 * scale) {
        Text(label)
          .font(.ottoMono(max(5.5, 6.5 * scale), weight: .black))
          .tracking(0.8 * scale)
          .foregroundStyle(palette.muted)
        Spacer()
        Button {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(code, forType: .string)
          copied = true
          Task {
            try? await Task.sleep(for: .seconds(1.4))
            copied = false
          }
        } label: {
          Image(systemName: copied ? "checkmark" : "doc.on.doc")
            .font(.system(size: max(7, 8 * scale), weight: .medium))
            .foregroundStyle(copied ? palette.signal : palette.muted)
        }
        .buttonStyle(.plain)
        .help("Copy code")
      }
      // Keep the language label and Copy action interactive; only the code body participates in
      // the transcript's native text selection.
      .textSelection(.disabled)
      .padding(.horizontal, 11 * scale)
      .padding(.vertical, 6 * scale)
      .background(palette.paper.opacity(0.045))
      Divider().overlay(palette.paper.opacity(0.08))
      ScrollView(.horizontal, showsIndicators: false) {
        Text(code)
          .font(.ottoMono(max(8, 9.5 * scale)))
          .foregroundStyle(palette.paper.opacity(0.92))
          .lineSpacing(2.5 * scale)
          .padding(16 * scale)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .background(palette.ink.opacity(0.6), in: RoundedRectangle(cornerRadius: 9 * scale))
    .overlay(
      RoundedRectangle(cornerRadius: 9 * scale)
        .stroke(palette.paper.opacity(0.08), lineWidth: 1)
    )
  }
}

// MARK: - Block model and parser

enum MarkdownBlockContent: Equatable, Sendable {
  case email(ChatEmailDraft)
  case inbox(ChatInbox)
  case answerCard(OttoAnswerCard)
  case paragraph(String)
  case heading(level: Int, text: String)
  case code(language: String?, code: String)
  case list(items: [MarkdownListItem])
  case quote(String)
  case table(header: [String], rows: [[String]])
  case rule
  case image(alt: String, target: String)
}

struct MarkdownListItem: Equatable, Sendable {
  let marker: String
  let indent: Int
  let text: String
}

struct MarkdownBlock: Identifiable, Equatable, Sendable {
  let id: Int
  let content: MarkdownBlockContent
}

enum MarkdownBlockParser {
  private final class Parsed: @unchecked Sendable {
    let blocks: [MarkdownBlock]
    init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
  }

  /// Cached settled prefix for an actively streaming message so appending tokens only re-parses
  /// the trailing active block instead of re-parsing the whole document on every token.
  private struct StreamCacheEntry: Sendable {
    var settledSource: String
    var settledUTF8Count: Int
    var settledBlocks: [MarkdownBlock]
  }

  private struct LineSlice {
    let text: Substring
    /// UTF-8 offset within the chunk immediately after this line's `\n` (or chunk end).
    let endUTF8Offset: Int
    let hasNewline: Bool
  }

  private struct ChunkParseResult {
    let settledBlocks: [MarkdownBlock]
    let settledUTF8Count: Int
    let trailingBlocks: [MarkdownBlock]
  }

  /// Switching chats rebuilds every visible row, so parsing the same completed messages again
  /// made each switch stall. NSCache is thread-safe and evicts under memory pressure.
  nonisolated(unsafe) private static let cache: NSCache<NSString, Parsed> = {
    let cache = NSCache<NSString, Parsed>()
    cache.countLimit = 2_000
    return cache
  }()

  private static let streamCache = OSAllocatedUnfairLock<[StreamCacheEntry]>(initialState: [])
  private static let maxStreamEntries = 8

  static func parse(_ source: String) -> [MarkdownBlock] {
    let key = source as NSString
    if let cached = cache.object(forKey: key) { return cached.blocks }

    let blocks: [MarkdownBlock]
    if mayBeLegacyEmail(source) {
      if let email = ChatEmailDraft.legacy(source) {
        blocks = [MarkdownBlock(id: 0, content: .email(email))]
      } else {
        let parsed = parseChunk(source[...], startID: 0)
        blocks = parsed.settledBlocks + parsed.trailingBlocks
      }
    } else {
      blocks = incrementalParse(source)
    }

    cache.setObject(Parsed(blocks), forKey: key)
    return blocks
  }

  /// O(1) prefix guard so non-email messages skip `ChatEmailDraft.legacy`'s full-document split.
  private static func mayBeLegacyEmail(_ source: String) -> Bool {
    let trimmedStart = source.drop(while: { $0.isWhitespace || $0.isNewline })
    let firstLine = trimmedStart.prefix(while: { $0 != "\n" })
    if firstLine.hasPrefix("Subject: ") { return true }
    if firstLine.hasPrefix("**") {
      return firstLine.replacingOccurrences(of: "**", with: "").hasPrefix("Subject: ")
    }
    return false
  }

  private static func hasUTF8Prefix(_ source: String, _ prefix: String) -> Bool {
    let prefixCount = prefix.utf8.count
    guard source.utf8.count >= prefixCount else { return false }
    if prefixCount == 0 { return true }
    return source.utf8.prefix(prefixCount).elementsEqual(prefix.utf8)
  }

  private static func incrementalParse(_ source: String) -> [MarkdownBlock] {
    let sourceUTF8Count = source.utf8.count
    let matchedEntry: StreamCacheEntry? = streamCache.withLock { entries in
      var bestIndex: Int?
      var bestLength = -1
      for (index, entry) in entries.enumerated() {
        if entry.settledUTF8Count <= sourceUTF8Count,
          entry.settledUTF8Count > bestLength,
          hasUTF8Prefix(source, entry.settledSource)
        {
          bestIndex = index
          bestLength = entry.settledUTF8Count
        }
      }
      guard let bestIndex else { return nil }
      let hit = entries.remove(at: bestIndex)
      entries.append(hit)
      return hit
    }

    if let entry = matchedEntry {
      let splitIndex = source.utf8.index(source.utf8.startIndex, offsetBy: entry.settledUTF8Count)
      let tail = source[splitIndex...]
      let chunk = parseChunk(tail, startID: entry.settledBlocks.count)
      if chunk.settledUTF8Count > 0 {
        let newSettledUTF8Count = entry.settledUTF8Count + chunk.settledUTF8Count
        let newSettledEnd = source.utf8.index(
          source.utf8.startIndex, offsetBy: newSettledUTF8Count)
        let newSettledSource = String(source[..<newSettledEnd])
        let combinedSettled = entry.settledBlocks + chunk.settledBlocks
        recordStreamEntry(
          StreamCacheEntry(
            settledSource: newSettledSource,
            settledUTF8Count: newSettledUTF8Count,
            settledBlocks: combinedSettled
          ),
          replacingPrefixUTF8Count: entry.settledUTF8Count
        )
        return combinedSettled + chunk.trailingBlocks
      }
      return entry.settledBlocks + chunk.trailingBlocks
    }

    let chunk = parseChunk(source[...], startID: 0)
    if chunk.settledUTF8Count > 0 {
      let settledEnd = source.utf8.index(
        source.utf8.startIndex, offsetBy: chunk.settledUTF8Count)
      recordStreamEntry(
        StreamCacheEntry(
          settledSource: String(source[..<settledEnd]),
          settledUTF8Count: chunk.settledUTF8Count,
          settledBlocks: chunk.settledBlocks
        ),
        replacingPrefixUTF8Count: nil
      )
    }
    return chunk.settledBlocks + chunk.trailingBlocks
  }

  private static func recordStreamEntry(
    _ entry: StreamCacheEntry, replacingPrefixUTF8Count oldCount: Int?
  ) {
    streamCache.withLock { entries in
      if let oldCount,
        let existingIndex = entries.lastIndex(where: {
          $0.settledUTF8Count == oldCount && hasUTF8Prefix(entry.settledSource, $0.settledSource)
        })
      {
        entries.remove(at: existingIndex)
      }
      entries.append(entry)
      if entries.count > maxStreamEntries {
        entries.removeFirst(entries.count - maxStreamEntries)
      }
    }
  }

  private static func splitLines(_ slice: Substring) -> [LineSlice] {
    var result: [LineSlice] = []
    let utf8 = slice.utf8
    var lineStart = utf8.startIndex
    var cursor = lineStart
    var offset = 0

    while cursor < utf8.endIndex {
      if utf8[cursor] == 0x0A {  // '\n'
        let next = utf8.index(after: cursor)
        offset += 1
        result.append(
          LineSlice(text: slice[lineStart..<cursor], endUTF8Offset: offset, hasNewline: true)
        )
        lineStart = next
        cursor = next
      } else {
        cursor = utf8.index(after: cursor)
        offset += 1
      }
    }
    result.append(
      LineSlice(text: slice[lineStart..<utf8.endIndex], endUTF8Offset: offset, hasNewline: false)
    )
    return result
  }

  private static func parseChunk(_ slice: Substring, startID: Int) -> ChunkParseResult {
    var blocks: [MarkdownBlockContent] = []
    var settledBlockCount = 0
    var settledUTF8Offset = 0
    var paragraph: [String] = []
    var lines = ArraySlice(splitLines(slice))

    func flushParagraph() {
      let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
      paragraph = []
      if !joined.isEmpty { blocks.append(.paragraph(joined)) }
    }

    while let lineSlice = lines.first {
      lines = lines.dropFirst()
      let line = String(lineSlice.text)
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        flushParagraph()
        let fence = String(trimmed.prefix(3))
        let language = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
        var code: [String] = []
        var closed = false
        var closingSlice: LineSlice?
        while let next = lines.first {
          lines = lines.dropFirst()
          if next.text.trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
            closed = true
            closingSlice = next
            break
          }
          code.append(String(next.text))
        }
        let content = code.joined(separator: "\n")
        blocks.append(
          (closed ? ChatResult.block(language: language, source: content) : nil)
            ?? .code(language: language.isEmpty ? nil : language, code: content))
        if closed, let closingSlice, closingSlice.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = closingSlice.endUTF8Offset
        }
        continue
      }

      if trimmed.isEmpty {
        flushParagraph()
        if lineSlice.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lineSlice.endUTF8Offset
        }
        continue
      }

      if let heading = headingBlock(trimmed) {
        flushParagraph()
        blocks.append(heading)
        if lineSlice.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lineSlice.endUTF8Offset
        }
        continue
      }

      if isRule(trimmed) {
        flushParagraph()
        blocks.append(.rule)
        if lineSlice.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lineSlice.endUTF8Offset
        }
        continue
      }

      if let image = imageBlock(trimmed) {
        flushParagraph()
        blocks.append(image)
        if lineSlice.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lineSlice.endUTF8Offset
        }
        continue
      }

      if trimmed.hasPrefix(">") {
        flushParagraph()
        var quoteLines = [String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)]
        var lastQuoteSlice = lineSlice
        while let next = lines.first,
          next.text.trimmingCharacters(in: .whitespaces).hasPrefix(">")
        {
          lines = lines.dropFirst()
          lastQuoteSlice = next
          let nextTrimmed = next.text.trimmingCharacters(in: .whitespaces)
          quoteLines.append(String(nextTrimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
        }
        blocks.append(.quote(quoteLines.joined(separator: "\n")))
        if let following = lines.first, following.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lastQuoteSlice.endUTF8Offset
        }
        continue
      }

      if trimmed.hasPrefix("|"),
        let separator = lines.first?.text.trimmingCharacters(in: .whitespaces),
        isTableSeparator(separator)
      {
        flushParagraph()
        var lastTableSlice = lines.removeFirst()
        let header = tableCells(trimmed)
        var rows: [[String]] = []
        while let next = lines.first,
          next.text.trimmingCharacters(in: .whitespaces).hasPrefix("|")
        {
          lines = lines.dropFirst()
          lastTableSlice = next
          rows.append(
            tableCells(
              next.text.trimmingCharacters(in: .whitespaces), columnCount: header.count))
        }
        blocks.append(.table(header: header, rows: rows))
        if let following = lines.first, following.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lastTableSlice.endUTF8Offset
        }
        continue
      }

      if let item = listItem(line) {
        flushParagraph()
        var items = [item]
        var lastListSlice = lineSlice
        while let next = lines.first, let nextItem = listItem(String(next.text)) {
          lines = lines.dropFirst()
          lastListSlice = next
          items.append(nextItem)
        }
        blocks.append(.list(items: items))
        if let following = lines.first, following.hasNewline {
          settledBlockCount = blocks.count
          settledUTF8Offset = lastListSlice.endUTF8Offset
        }
        continue
      }

      paragraph.append(line)
    }
    flushParagraph()

    let settled = blocks[..<settledBlockCount].enumerated().map {
      MarkdownBlock(id: startID + $0.offset, content: $0.element)
    }
    let trailing = blocks[settledBlockCount...].enumerated().map {
      MarkdownBlock(id: startID + settledBlockCount + $0.offset, content: $0.element)
    }
    return ChunkParseResult(
      settledBlocks: settled,
      settledUTF8Count: settledUTF8Offset,
      trailingBlocks: trailing
    )
  }

  private static func headingBlock(_ trimmed: String) -> MarkdownBlockContent? {
    guard trimmed.hasPrefix("#") else { return nil }
    let hashes = trimmed.prefix(while: { $0 == "#" })
    guard hashes.count <= 6 else { return nil }
    let remainder = trimmed.dropFirst(hashes.count)
    guard remainder.first == " " else { return nil }
    let text = remainder.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return nil }
    return .heading(level: hashes.count, text: text)
  }

  private static func imageBlock(_ trimmed: String) -> MarkdownBlockContent? {
    guard let reference = ChatImageReference.parse(trimmed) else { return nil }
    return .image(alt: reference.alt, target: reference.target)
  }

  private static func isRule(_ trimmed: String) -> Bool {
    guard trimmed.count >= 3 else { return false }
    for character in ["-", "*", "_"] where trimmed.allSatisfy({ String($0) == character }) {
      return true
    }
    return false
  }

  private static func isTableSeparator(_ trimmed: String) -> Bool {
    guard trimmed.hasPrefix("|") || trimmed.hasPrefix(":") || trimmed.hasPrefix("-") else {
      return false
    }
    let allowed = Set("|-: ")
    return trimmed.contains("-") && trimmed.allSatisfy { allowed.contains($0) }
  }

  private static func tableCells(_ row: String, columnCount: Int? = nil) -> [String] {
    var cells = row.split(separator: "|", omittingEmptySubsequences: false)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    if cells.first?.isEmpty == true { cells.removeFirst() }
    if cells.last?.isEmpty == true { cells.removeLast() }
    if let columnCount {
      while cells.count < columnCount { cells.append("") }
      cells = Array(cells.prefix(columnCount))
    }
    return cells
  }

  private static func listItem(_ line: String) -> MarkdownListItem? {
    let leadingWhitespace = line.prefix(while: { $0 == " " || $0 == "\t" })
    let indent = min(
      3,
      leadingWhitespace.reduce(0) { $0 + ($1 == "\t" ? 1 : 0) } + leadingWhitespace.filter {
        $0 == " "
      }.count / 2)
    let content = line.drop(while: { $0 == " " || $0 == "\t" })

    for bullet in ["- ", "* ", "+ "] where content.hasPrefix(bullet) {
      let text = content.dropFirst(bullet.count).trimmingCharacters(in: .whitespaces)
      guard !text.isEmpty else { return nil }
      // Render task-list checkboxes as their own markers.
      if text.hasPrefix("[ ] ") {
        return MarkdownListItem(marker: "◻", indent: indent, text: String(text.dropFirst(4)))
      }
      if text.lowercased().hasPrefix("[x] ") {
        return MarkdownListItem(marker: "✓", indent: indent, text: String(text.dropFirst(4)))
      }
      return MarkdownListItem(marker: "•", indent: indent, text: text)
    }

    let digits = content.prefix(while: \.isNumber)
    if !digits.isEmpty, digits.count <= 3 {
      let afterDigits = content.dropFirst(digits.count)
      if afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
        let text = afterDigits.dropFirst(2).trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        return MarkdownListItem(marker: "\(digits).", indent: indent, text: text)
      }
    }
    return nil
  }
}
