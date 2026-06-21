//
//  MarkdownEngine.swift
//
//
//  Created by Quentin Eude on 16/03/2021.
//

import Foundation
import Markdown

public class MarkdownEngine {
  var text = ""
  var lineOffsets: [Int] = []

  public init() {}

  public func render(_ markdownString: String, offset: Int) -> [MarkdownNode] {
    text = markdownString
    lineOffsets = computeLineOffsets(markdownString)

    let document = Document(parsing: markdownString)
    return collectNodes(from: document, offset: offset)
  }

  private func computeLineOffsets(_ string: String) -> [Int] {
    var offsets: [Int] = [0]
    for (i, char) in string.utf8.enumerated() {
      if char == UInt8(ascii: "\n") {
        offsets.append(i + 1)
      }
    }
    return offsets
  }

  private func collectNodes(from markup: Markup, offset: Int) -> [MarkdownNode] {
    var nodes: [MarkdownNode] = []

    // Special handling for checkbox list items
    if let listItem = markup as? ListItem, let checkbox = listItem.checkbox {
      let isChecked = (checkbox == .checked)

      if let range = nsRange(for: markup, offset: offset) {
        nodes.append(MarkdownNode(range: range, type: .list))
        // Clip both checkboxLine and checkboxCheckedLine to the item's own first line so
        // paragraph metrics (minimumLineHeight, baselineOffset, strikethrough) don't bleed
        // into nested children, which causes baseline shifts at deeper indent levels.
        let posInText = range.location - offset
        let firstLineLen = posInText >= 0
          ? (text as NSString).lineRange(for: NSRange(location: posInText, length: 0)).length
          : range.length
        let firstLineRange = NSRange(location: range.location,
                                     length: min(firstLineLen, range.length))
        if isChecked {
          nodes.append(MarkdownNode(range: firstLineRange, type: .checkboxCheckedLine))
        }
        nodes.append(MarkdownNode(range: firstLineRange, type: .checkboxLine))
      }
      if let markerRange = checkboxMarkerRange(for: listItem, offset: offset),
         let listRange  = nsRange(for: markup, offset: offset) {
        // Hide the `- ` bullet prefix (everything before the `[` character)
        let prefixLen = markerRange.location - listRange.location
        if prefixLen > 0 {
          nodes.append(MarkdownNode(
            range: NSRange(location: listRange.location, length: prefixLen),
            type: .checkboxItemPrefix))
        }
        nodes.append(MarkdownNode(range: markerRange, type: isChecked ? .checkboxChecked : .checkboxUnchecked))
      }
      // Recurse for inline styles (bold/italic within the list item text)
      for child in markup.children {
        nodes.append(contentsOf: collectNodes(from: child, offset: offset))
      }
      return nodes
    }

    if let node = markdownNode(from: markup, offset: offset) {
      nodes.append(node)
      nodes.append(contentsOf: syntaxMarkerNodes(from: markup, mainRange: node.range, paragraphOffset: offset))
      // For links: add a linkSyntax node covering `(url)` so it renders transparent.
      if node.type == .link, let dest = node.destination {
        let urlPartLen = (dest as NSString).length + 2  // +2 for ( and )
        if node.range.length > urlPartLen {
          let urlStart = node.range.location + node.range.length - urlPartLen
          nodes.append(MarkdownNode(range: NSRange(location: urlStart, length: urlPartLen),
                                    type: .linkSyntax))
        }
      }
    }

    // Don't recurse into code blocks — their children shouldn't be styled separately
    if markup is CodeBlock { return nodes }

    for child in markup.children {
      nodes.append(contentsOf: collectNodes(from: child, offset: offset))
    }

    return nodes
  }

  private func checkboxMarkerRange(for listItem: ListItem, offset: Int) -> NSRange? {
    guard let sourceRange = listItem.range else { return nil }
    let startLine = sourceRange.lowerBound.line - 1
    guard startLine < lineOffsets.count else { return nil }

    let utf8 = text.utf8
    var pos = lineOffsets[startLine]
    // Scan forward on this line until we find the '[' of the checkbox marker
    while pos < utf8.count {
      let byte = utf8[utf8.index(utf8.startIndex, offsetBy: pos)]
      if byte == UInt8(ascii: "[") { break }
      if byte == UInt8(ascii: "\n") { return nil }
      pos += 1
    }
    guard pos + 3 <= utf8.count else { return nil }

    let startIdx = utf8.index(utf8.startIndex, offsetBy: pos)
    let endIdx   = utf8.index(utf8.startIndex, offsetBy: pos + 3)
    let ns = NSRange(startIdx..<endIdx, in: text)
    return NSRange(location: ns.location + offset, length: ns.length)
  }

  private func markdownNode(from markup: Markup, offset: Int) -> MarkdownNode? {
    let type: MarkdownNode.MarkdownType?
    var headingLevel = 0
    var linkDestination: String? = nil

    switch markup {
    case let heading as Heading:
      headingLevel = heading.level
      switch headingLevel {
      case 1: type = .header1
      case 2: type = .header2
      case 3: type = .header3
      case 4: type = .header4
      case 5: type = .header5
      case 6: type = .header6
      default: type = .header3
      }
    case is Strong:
      type = .bold
    case is Emphasis:
      type = .italic
    case is InlineCode:
      type = .code
    case is CodeBlock:
      type = .codeBlock
    case let link as Link:
      type = .link
      linkDestination = link.destination
    case is Image:
      type = .image
    case is BlockQuote:
      type = .quote
    case is ListItem:
      type = .list
    default:
      type = nil
    }

    guard let mdType = type, let range = nsRange(for: markup, offset: offset) else {
      return nil
    }

    return MarkdownNode(range: range, type: mdType, headingLevel: headingLevel, destination: linkDestination)
  }

  private func syntaxMarkerNodes(from markup: Markup, mainRange: NSRange, paragraphOffset: Int) -> [MarkdownNode] {
    let start = mainRange.location - paragraphOffset  // UTF-16 position within `text`
    let len = mainRange.length
    let utf16 = text.utf16
    guard start >= 0, start + len <= utf16.count else { return [] }

    func u16(_ offset: Int) -> UInt16? {
      guard offset < utf16.count else { return nil }
      return utf16[utf16.index(utf16.startIndex, offsetBy: offset)]
    }

    func marker(at location: Int, length: Int) -> MarkdownNode {
      MarkdownNode(range: NSRange(location: location, length: length), type: .syntaxMarker)
    }

    // ASCII code units as UInt16 for UTF-16 comparison (UInt16 has no ascii: init)
    let u16Hash:  UInt16 = UInt16(UInt8(ascii: "#"))
    let u16BT:    UInt16 = UInt16(UInt8(ascii: "`"))
    let u16Tild:  UInt16 = UInt16(UInt8(ascii: "~"))
    let u16GT:    UInt16 = UInt16(UInt8(ascii: ">"))
    let u16Space: UInt16 = UInt16(UInt8(ascii: " "))
    let u16NL:    UInt16 = UInt16(UInt8(ascii: "\n"))

    switch markup {
    case let heading as Heading:
      // ATX headings only: `#{level} ` prefix
      guard u16(start) == u16Hash else { return [] }
      let prefixLen = heading.level + 1
      guard len > prefixLen else { return [] }
      return [marker(at: mainRange.location, length: prefixLen)]

    case is Strong:
      // `**text**` or `__text__` — 2-char delimiter on each side
      guard len > 4 else { return [] }
      return [
        marker(at: mainRange.location, length: 2),
        marker(at: mainRange.location + len - 2, length: 2),
      ]

    case is Emphasis:
      // `*text*` or `_text_` — 1-char delimiter on each side
      guard len > 2 else { return [] }
      return [
        marker(at: mainRange.location, length: 1),
        marker(at: mainRange.location + len - 1, length: 1),
      ]

    case is InlineCode:
      // Count opening backticks (usually 1, occasionally 2 for `` `code` ``)
      var backtickCount = 0
      var pos = start
      while u16(pos) == u16BT { backtickCount += 1; pos += 1 }
      guard backtickCount > 0, len > backtickCount * 2 else { return [] }
      return [
        marker(at: mainRange.location, length: backtickCount),
        marker(at: mainRange.location + len - backtickCount, length: backtickCount),
      ]

    case is BlockQuote:
      // `> ` prefix — mark it at the start of each line in the range
      var markers: [MarkdownNode] = []
      var pos = start
      let rangeEnd = start + len
      while pos < rangeEnd {
        if u16(pos) == u16GT {
          let hasSpace = u16(pos + 1) == u16Space
          markers.append(marker(at: paragraphOffset + pos, length: hasSpace ? 2 : 1))
        }
        // Advance to the next line
        while pos < rangeEnd {
          let ch = u16(pos)
          pos += 1
          if ch == u16NL { break }
        }
      }
      return markers

    case is CodeBlock:
      // Fenced code block: dim the opening fence line and closing fence line
      guard let openChar = u16(start),
            openChar == u16BT || openChar == u16Tild else { return [] }
      var fenceLen = 0
      var pos = start
      while u16(pos) == openChar { fenceLen += 1; pos += 1 }
      guard fenceLen >= 3 else { return [] }

      // Find end of opening fence line (inclusive of newline)
      var openLineLen = 0
      pos = start
      while pos < start + len {
        openLineLen += 1
        if u16(pos) == u16NL { break }
        pos += 1
      }

      // Find start of closing fence line
      let rangeEnd = start + len
      var lastLineStart = rangeEnd
      var lp = rangeEnd - 1
      while lp > start {
        if u16(lp - 1) == u16NL { lastLineStart = lp; break }
        lp -= 1
      }
      let closingFenceLen = rangeEnd - lastLineStart

      var markers: [MarkdownNode] = [marker(at: mainRange.location, length: openLineLen)]
      if lastLineStart > start + openLineLen {
        markers.append(marker(at: paragraphOffset + lastLineStart, length: closingFenceLen))
      }
      return markers

    default:
      return []
    }
  }

  private func nsRange(for markup: Markup, offset: Int) -> NSRange? {
    guard let sourceRange = markup.range else { return nil }

    let startLine = sourceRange.lowerBound.line - 1
    let startCol = sourceRange.lowerBound.column - 1
    let endLine = sourceRange.upperBound.line - 1
    let endCol = sourceRange.upperBound.column - 1

    guard startLine < lineOffsets.count, endLine < lineOffsets.count else { return nil }

    let startUTF8 = lineOffsets[startLine] + startCol
    let endUTF8 = lineOffsets[endLine] + endCol

    guard startUTF8 <= text.utf8.count, endUTF8 <= text.utf8.count, startUTF8 < endUTF8 else {
      return nil
    }

    let startIndex = text.utf8.index(text.utf8.startIndex, offsetBy: startUTF8)
    let endIndex = text.utf8.index(text.utf8.startIndex, offsetBy: endUTF8)

    let nsRange = NSRange(startIndex..<endIndex, in: text)
    return NSRange(location: nsRange.location + offset, length: nsRange.length)
  }
}
