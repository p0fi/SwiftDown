//
//  SwiftDown.swift
//
//
//  Created by Quentin Eude on 16/03/2021.
//

import Foundation

// MARK: - Symbol rasterization helper (macOS)

#if os(macOS)
/// Rasterizes `src` into an NSImage backed by a bitmap representation.
/// Drawing an NSImage with `withSymbolConfiguration` triggers the SF symbol
/// rendering pipeline on macOS 26 which uses CGImageDestination internally;
/// if that pipeline can't produce pixels in the calling context (e.g. an
/// offscreen attachment-cell draw) it finalises an empty destination and logs
/// "CGImageDestinationFinalize was called, but there were no images added".
/// By rasterising once into a plain bitmap the hot-path redraws just blit
/// pixels and never touch ImageIO again.
private func rasterizeSymbol(
  _ src: NSImage,
  into canvasSize: NSSize,
  drawing drawBlock: (NSRect) -> Void
) -> NSImage {
  let scale = NSScreen.main?.backingScaleFactor ?? 2.0
  let pw = max(1, Int(ceil(canvasSize.width  * scale)))
  let ph = max(1, Int(ceil(canvasSize.height * scale)))
  let result = NSImage(size: canvasSize)
  guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0),
        let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
    return result
  }
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = ctx
  ctx.cgContext.scaleBy(x: scale, y: scale)
  drawBlock(NSRect(origin: .zero, size: canvasSize))
  NSGraphicsContext.restoreGraphicsState()
  rep.size = canvasSize
  result.addRepresentation(rep)
  return result
}
#endif

// MARK: - CheckboxAttachment

/// Replaces raw `- [ ]` / `- [x]` GFM syntax in the display layer.
/// `markdownToDisplay` creates these; `displayToMarkdown` converts them back.
final class CheckboxAttachment: NSTextAttachment {
  let isChecked: Bool

  init(isChecked: Bool, fontSize: CGFloat) {
    self.isChecked = isChecked
    super.init(data: nil, ofType: nil)
    let sz     = ceil(fontSize * 1.3)
    let gap    = ceil(sz * 0.45)      // transparent right margin — no extra selectable characters
    let totalW = sz + gap
    #if os(iOS)
    let name = isChecked ? "checkmark.square.fill" : "square"
    let cfg  = UIImage.SymbolConfiguration(pointSize: sz, weight: .regular)
    if let raw = UIImage(systemName: name, withConfiguration: cfg) {
      let tinted = raw.withTintColor(isChecked ? .systemBlue : .secondaryLabel,
                                     renderingMode: .alwaysOriginal)
      // Draw the symbol into a wider canvas so the attachment occupies more horizontal
      // space without adding any selectable characters.
      let renderer = UIGraphicsImageRenderer(size: CGSize(width: totalW, height: sz))
      image = renderer.image { _ in tinted.draw(in: CGRect(x: 0, y: 0, width: sz, height: sz)) }
    }
    #else
    let name = isChecked ? "checkmark.app.fill" : "app"
    let cfg  = NSImage.SymbolConfiguration(pointSize: sz, weight: .regular)
      .applying(.init(hierarchicalColor: isChecked ? .controlAccentColor : .secondaryLabelColor))
    if let base = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
      image = rasterizeSymbol(base, into: NSSize(width: totalW, height: sz)) { _ in
        base.draw(in: NSRect(x: 0, y: 0, width: sz, height: sz))
      }
    }
    #endif
    bounds = CGRect(x: 0, y: -(sz * 0.15), width: totalW, height: sz)
  }

  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - BulletAttachment

/// Replaces raw `- ` / `* ` / `+ ` GFM bullet syntax in the display layer.
/// The trailing gap (built into bounds.width) provides horizontal spacing between
/// the symbol and the following text — no extra space character is needed.
final class BulletAttachment: NSTextAttachment {
  init(fontSize: CGFloat) {
    super.init(data: nil, ofType: nil)
    let sz      = ceil(fontSize * 0.45)   // circle diameter
    let gap     = ceil(fontSize * 0.55)   // horizontal gap between symbol and text
    let totalW  = sz + gap
    // The canvas is taller than the circle (transparent padding above).
    // This forces the line to be slightly taller without any paragraph-style change,
    // which avoids baseline-shift artifacts when text is typed after the bullet.
    let canvasH = ceil(fontSize * 1.05)
    #if os(iOS)
    let cfg = UIImage.SymbolConfiguration(pointSize: sz, weight: .bold)
    if let raw = UIImage(systemName: "circle.fill", withConfiguration: cfg) {
      let tinted = raw.withTintColor(.systemBlue, renderingMode: .alwaysOriginal)
      // UIKit coords: y=0 at top. Draw circle in the bottom portion so it sits near baseline.
      let renderer = UIGraphicsImageRenderer(size: CGSize(width: totalW, height: canvasH))
      image = renderer.image { _ in
        tinted.draw(in: CGRect(x: 0, y: canvasH - sz, width: sz, height: sz))
      }
    }
    #else
    let cfg = NSImage.SymbolConfiguration(pointSize: sz, weight: .bold)
      .applying(.init(hierarchicalColor: .controlAccentColor))
    if let base = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg) {
      // Pre-rasterize: y=0 at bottom in NSBitmapImageRep (AppKit default),
      // so the circle sits near the text baseline inside the taller canvas.
      image = rasterizeSymbol(base, into: NSSize(width: totalW, height: canvasH)) { _ in
        base.draw(in: NSRect(x: 0, y: 0, width: sz, height: sz))
      }
    }
    #endif
    // y = 0: bottom of attachment at the text baseline; top extends above the ascender,
    // forcing the line to be canvasH tall without touching any paragraph style.
    bounds = CGRect(x: 0, y: 0, width: totalW, height: canvasH)
  }
  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - Markdown ↔ Display conversion

private let checkboxDisplayRegex: NSRegularExpression = {
  try! NSRegularExpression(pattern: #"(?m)^[^\S\n]*([-*+] \[[xX ]\])"#)
}()

private let bulletDisplayRegex: NSRegularExpression = {
  // Matches plain bullet markers (- , * , + ) at line start; applied after the checkbox pass.
  try! NSRegularExpression(pattern: #"(?m)^([^\S\n]*)([-*+] )"#)
}()

/// Converts raw markdown to an NSAttributedString where `- [ ]` / `- [x]` markers
/// are replaced by `￼` + CheckboxAttachment, and plain `- ` / `* ` / `+ ` bullet
/// markers are replaced by `￼` + BulletAttachment.  Leading indentation is preserved.
func markdownToDisplay(_ text: String, fontSize: CGFloat) -> NSAttributedString {
  let result = NSMutableAttributedString(string: text)
  let ns = text as NSString
  // First pass: replace checkbox markers.
  let checkboxMatches = checkboxDisplayRegex
    .matches(in: text, range: NSRange(location: 0, length: ns.length))
    .reversed()
  for match in checkboxMatches {
    let r = match.range(at: 1)
    guard r.location != NSNotFound else { continue }
    let isChecked = ns.substring(with: r).contains("x") || ns.substring(with: r).contains("X")
    let a = CheckboxAttachment(isChecked: isChecked, fontSize: fontSize)
    result.replaceCharacters(in: r, with: NSAttributedString(attachment: a))
  }
  // Second pass: replace remaining plain bullet markers on the updated string.
  let updated = result.string
  let updatedNS = updated as NSString
  let bulletMatches = bulletDisplayRegex
    .matches(in: updated, range: NSRange(location: 0, length: updatedNS.length))
    .reversed()
  for match in bulletMatches {
    let r = match.range(at: 2)  // group 2 = the "- " token
    guard r.location != NSNotFound else { continue }
    let a = BulletAttachment(fontSize: fontSize)
    result.replaceCharacters(in: r, with: NSAttributedString(attachment: a))
  }
  return result
}

/// Converts a display-format NSAttributedString back to raw markdown by replacing
/// `￼` + CheckboxAttachment instances with `- [ ]` / `- [x]`, and
/// `￼` + BulletAttachment instances with `- `.
func displayToMarkdown(_ attrStr: NSAttributedString) -> String {
  var out = ""
  var pos = 0
  let ns = attrStr.string as NSString
  while pos < attrStr.length {
    var effectiveRange = NSRange(location: pos, length: 0)
    let attrs = attrStr.attributes(at: pos, effectiveRange: &effectiveRange)
    guard effectiveRange.length > 0 else { break }
    if let a = attrs[.attachment] as? CheckboxAttachment {
      out += a.isChecked ? "- [x]" : "- [ ]"
    } else if attrs[.attachment] is BulletAttachment {
      out += "- "
    } else {
      out += ns.substring(with: effectiveRange)
    }
    pos = effectiveRange.location + effectiveRange.length
  }
  return out
}

/// If `line` is a checkbox display line (`\u{FFFC}` after optional whitespace), returns
/// `(indent, content)` — the leading whitespace and everything that follows the attachment + space.
func parseCheckboxDisplayLine(_ line: String) -> (indent: String, content: String)? {
  var idx = line.startIndex
  var indent = ""
  while idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
    indent.append(line[idx]); idx = line.index(after: idx)
  }
  guard idx < line.endIndex, line[idx] == "\u{FFFC}" else { return nil }
  idx = line.index(after: idx)
  if idx < line.endIndex, line[idx] == " " { idx = line.index(after: idx) }
  return (indent, String(line[idx...]))
}

/// Returns true if `line` is a list item for indentation purposes: a plain bullet/numbered
/// item (parseListLine match) or a checkbox display line (\u{FFFC} after optional whitespace).
func isListLike(_ line: String) -> Bool {
  let trimmed = line.hasSuffix("\n") ? String(line.dropLast()) : line
  if parseListLine(trimmed) != nil { return true }
  return trimmed.drop(while: { $0 == " " || $0 == "\t" }).hasPrefix("\u{FFFC}")
}

/// Parses a single line as a GFM list item.
/// Returns (indentation, continuation marker, content after the marker) or nil if not a list line.
/// Marker is ready-to-use for a new continuation item (e.g. "- ", "- [ ] ", "3. ").
func parseListLine(_ line: String) -> (indent: String, marker: String, content: String)? {
  let patterns: [(String, (NSTextCheckingResult) -> String, Int)] = [
    // Checkbox (must come before plain bullet so it takes priority)
    (#"^(\s*)([-*+]) \[[xX ]\] ?(.*)"#,
     { m in
       let b = Range(m.range(at: 2), in: line).map { String(line[$0]) } ?? "-"
       return "\(b) [ ] "
     }, 3),
    // Plain bullet
    (#"^(\s*)([-*+]) (.*)"#,
     { m in
       let b = Range(m.range(at: 2), in: line).map { String(line[$0]) } ?? "-"
       return "\(b) "
     }, 3),
    // Numbered list
    (#"^(\s*)(\d+)\. (.*)"#,
     { m in
       let n = Range(m.range(at: 2), in: line).flatMap { Int(String(line[$0])) } ?? 1
       return "\(n + 1). "
     }, 3),
  ]
  for (pattern, markerBuilder, contentGroup) in patterns {
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let m = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
    let indent  = Range(m.range(at: 1), in: line).map { String(line[$0]) } ?? ""
    let content = Range(m.range(at: contentGroup), in: line).map { String(line[$0]) } ?? ""
    return (indent, markerBuilder(m), content)
  }
  return nil
}

// MARK: - Custom attribute key for inline code backgrounds

extension NSAttributedString.Key {
    static let codeBackground = NSAttributedString.Key("SwiftDown.codeBackground")
    static let codeBlockBackground = NSAttributedString.Key("SwiftDown.codeBlockBackground")
    static let swiftDownLinkURL = NSAttributedString.Key("SwiftDown.linkURL")
}

// MARK: - MarkdownLayoutManager

/// Draws rounded-rect fills for ranges tagged with `.codeBackground` (inline code)
/// or `.codeBlockBackground` (fenced code blocks) before the standard glyph drawing.
class MarkdownLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        if let ts = textStorage {
            let charRange = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)

            // Inline code: tight per-span rounded rect around each token
            ts.enumerateAttribute(.codeBackground, in: charRange, options: []) { value, range, _ in
                guard let color = value as? UniversalColor else { return }
                let gr = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                self.enumerateLineFragments(forGlyphRange: gr) { _, _, tc, lineGR, _ in
                    let start = max(lineGR.location, gr.location)
                    let end   = min(NSMaxRange(lineGR), NSMaxRange(gr))
                    guard start < end else { return }
                    var rect = self.boundingRect(
                        forGlyphRange: NSRange(location: start, length: end - start), in: tc)
                    rect = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -3, dy: -1.5)
                    color.setFill()
                    #if os(iOS)
                    UIBezierPath(roundedRect: rect, cornerRadius: 4).fill()
                    #else
                    NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
                    #endif
                }
            }

            // Code block: single unified full-width rounded rect for the entire block
            ts.enumerateAttribute(.codeBlockBackground, in: charRange, options: []) { value, range, _ in
                guard let color = value as? UniversalColor else { return }
                let gr = self.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var minY: CGFloat = .greatestFiniteMagnitude
                var maxY: CGFloat = -.greatestFiniteMagnitude
                var containerWidth: CGFloat = 0
                self.enumerateLineFragments(forGlyphRange: gr) { lineRect, _, tc, _, _ in
                    minY = min(minY, lineRect.minY)
                    maxY = max(maxY, lineRect.maxY)
                    containerWidth = tc.size.width
                }
                guard minY < maxY, containerWidth > 0 else { return }
                let blockRect = CGRect(
                    x: origin.x + 2,
                    y: origin.y + minY - 1,
                    width: containerWidth - 4,
                    height: maxY - minY + 2
                )
                color.setFill()
                #if os(iOS)
                UIBezierPath(roundedRect: blockRect, cornerRadius: 6).fill()
                #else
                NSBezierPath(roundedRect: blockRect, xRadius: 6, yRadius: 6).fill()
                #endif
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

#if os(iOS)
  import UIKit

  // MARK: - SwiftDown iOS
  public class SwiftDown: UITextView, UITextViewDelegate {
    var storage: Storage = Storage()
    var highlighter: SwiftDownHighlighter?
    var hasKeyboardToolbar: Bool = true

    convenience init(frame: CGRect, theme: Theme) {
      self.init(frame: frame, textContainer: nil)
      self.storage.theme = theme
      self.backgroundColor = theme.backgroundColor
      self.tintColor = theme.tintColor
      self.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      if hasKeyboardToolbar {
        self.addKeyboardToolbar()
      }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
      let layoutManager = MarkdownLayoutManager()
      let containerSize = CGSize(width: frame.size.width, height: frame.size.height)
      let container = NSTextContainer(size: containerSize)
      container.widthTracksTextView = true

      layoutManager.addTextContainer(container)
      storage.addLayoutManager(layoutManager)
      super.init(frame: frame, textContainer: container)
      self.delegate = self
    }

    required init?(coder aDecoder: NSCoder) {
      super.init(coder: aDecoder)
      let layoutManager = MarkdownLayoutManager()
      let containerSize = CGSize(width: frame.size.width, height: CGFloat.greatestFiniteMagnitude)
      let container = NSTextContainer(size: containerSize)
      container.widthTracksTextView = true
      layoutManager.addTextContainer(container)
      storage.addLayoutManager(layoutManager)
      self.delegate = self
    }

    public override func willMove(toSuperview newSuperview: UIView?) {
      Task { @MainActor in
        self.highlighter = SwiftDownHighlighter(textView: self)
      }
    }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let touch = touches.first else {
        super.touchesBegan(touches, with: event)
        return
      }
      let point = touch.location(in: self)
      let charIndex = layoutManager.characterIndex(
        for: point, in: textContainer,
        fractionOfDistanceBetweenInsertionPoints: nil)
      guard charIndex < textStorage.length else {
        super.touchesBegan(touches, with: event)
        return
      }
      if (text as NSString).character(at: charIndex) == 0xFFFC,
         let attachment = textStorage.attribute(.attachment, at: charIndex, effectiveRange: nil) as? CheckboxAttachment,
         let storage = textStorage as? Storage {
        let newAttachment = CheckboxAttachment(isChecked: !attachment.isChecked, fontSize: storage.bodyFontSize)
        storage.toggleCheckbox(at: charIndex, newAttachment: newAttachment)
        delegate?.textViewDidChange?(self)
        return
      }
      if let storage = textStorage as? Storage {
        for (range, url) in storage.linkDestinations
        where range.location <= charIndex && charIndex < range.location + range.length {
          UIApplication.shared.open(url)
          return
        }
      }
      super.touchesBegan(touches, with: event)
    }

    public override func copy(_ sender: Any?) {
      let sel = selectedRange
      guard sel.length > 0, let attrText = attributedText else { super.copy(sender); return }
      UIPasteboard.general.string = displayToMarkdown(attrText.attributedSubstring(from: sel))
    }

    // MARK: - Tab / Shift-Tab indentation (hardware keyboard)

    public override var keyCommands: [UIKeyCommand]? {
      var commands = super.keyCommands ?? []
      commands.append(UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(handleTabIndent)))
      commands.append(UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTabIndent)))
      return commands
    }

    @objc private func handleTabIndent() {
      let ns = text as NSString
      let sel = selectedRange
      if sel.length == 0 {
        let lineRange = ns.lineRange(for: sel)
        let line = ns.substring(with: lineRange)
        if !isListLike(line) { insertText("\t"); return }
      }
      performIndent(addIndent: true)
    }

    @objc private func handleShiftTabIndent() {
      let ns = text as NSString
      let sel = selectedRange
      if sel.length == 0 {
        let lineRange = ns.lineRange(for: sel)
        let line = ns.substring(with: lineRange)
        if !isListLike(line) { return }
      }
      performIndent(addIndent: false)
    }

    private func performIndent(addIndent: Bool) {
      let indentStr = "   "
      let ns = text as NSString
      let sel = selectedRange

      func clean(_ s: String) -> String { s.hasSuffix("\n") ? String(s.dropLast()) : s }
      func lvl(_ s: String) -> Int {
        var n = 0; var r = clean(s)
        while r.hasPrefix(indentStr) { n += 1; r = String(r.dropFirst(indentStr.count)) }
        return n
      }

      // Build full-document line table so we can look at neighbours.
      var lineTable = [(raw: String, range: NSRange)]()
      var scanPos = 0
      while scanPos < ns.length {
        let lr = ns.lineRange(for: NSRange(location: scanPos, length: 0))
        lineTable.append((ns.substring(with: lr), lr))
        scanPos = lr.location + lr.length
        if lr.length == 0 { break }
      }

      var newTexts = lineTable.map { $0.raw }
      var changed = [Int]()
      var firstLineDelta = 0

      if sel.length == 0 {
        // ── Single cursor: smart level constraints + child cascade ──────────────
        let selStart = ns.lineRange(for: sel).location
        guard let idx = lineTable.firstIndex(where: { $0.range.location == selStart }) else { return }
        let raw = lineTable[idx].raw
        guard isListLike(raw) else { return }
        let curLvl = lvl(raw)

        if addIndent {
          // Only allow if there is a preceding list item whose level + 1 > current level
          var prevLvl = -1
          for j in stride(from: idx - 1, through: 0, by: -1) {
            if isListLike(lineTable[j].raw) {
              prevLvl = lvl(lineTable[j].raw); break
            }
          }
          let maxLevel = prevLvl >= 0 ? prevLvl + 1 : 1
          guard curLvl < maxLevel else { return }
          newTexts[idx] = indentStr + raw
          changed = [idx]
          firstLineDelta = indentStr.count

        } else {
          guard curLvl > 0 else { return }
          newTexts[idx] = String(raw.dropFirst(indentStr.count))
          changed = [idx]
          firstLineDelta = -indentStr.count
          let newLvl = curLvl - 1
          // Cascade: pull every immediately-following item that would be too deep
          for j in (idx + 1)..<lineTable.count {
            let c = lineTable[j].raw
            if clean(c).isEmpty { break }
            guard isListLike(c) else { break }
            if lvl(c) <= newLvl { break }
            newTexts[j] = String(c.dropFirst(indentStr.count))
            changed.append(j)
          }
        }

      } else {
        // ── Multi-line selection: simple per-line indent/unindent ───────────────
        let selLineRange = ns.lineRange(for: sel)
        for (i, entry) in lineTable.enumerated() {
          let lo = entry.range.location, hi = lo + entry.range.length
          guard lo < selLineRange.location + selLineRange.length, hi > selLineRange.location else { continue }
          guard isListLike(entry.raw) else { continue }
          if addIndent {
            // Same max-level constraint as single-cursor: can only go one level deeper
            // than the nearest preceding list item.
            var prevLvl = -1
            for j in stride(from: i - 1, through: 0, by: -1) {
              if isListLike(lineTable[j].raw) { prevLvl = lvl(lineTable[j].raw); break }
            }
            let maxLevel = prevLvl >= 0 ? prevLvl + 1 : 1
            guard lvl(entry.raw) < maxLevel else { continue }
            newTexts[i] = indentStr + entry.raw
            changed.append(i)
            if changed.count == 1 { firstLineDelta = indentStr.count }
          } else if lvl(entry.raw) > 0 {
            newTexts[i] = String(entry.raw.dropFirst(indentStr.count))
            changed.append(i)
            if changed.count == 1 { firstLineDelta = -indentStr.count }
          }
        }
      }

      guard !changed.isEmpty else { return }

      // Insert/delete only the indentation prefix per line in reverse document order.
      // This preserves NSTextAttachment attributes on \u{FFFC} checkbox characters.
      for i in changed.reversed() {
        let lineStart = lineTable[i].range.location
        if addIndent {
          guard let p = position(from: beginningOfDocument, offset: lineStart),
                let r = textRange(from: p, to: p) else { continue }
          replace(r, withText: indentStr)
        } else {
          guard let p = position(from: beginningOfDocument, offset: lineStart),
                let q = position(from: beginningOfDocument, offset: lineStart + indentStr.count),
                let r = textRange(from: p, to: q) else { continue }
          replace(r, withText: "")
        }
      }

      let firstIdx = changed.first!, lastIdx = changed.last!
      let newSelLoc = sel.length == 0
        ? max(lineTable[firstIdx].range.location, sel.location + firstLineDelta)
        : lineTable[firstIdx].range.location
      let newSelLen = sel.length == 0 ? 0
        : max(0, lineTable[lastIdx].range.location + lineTable[lastIdx].range.length
              - lineTable[firstIdx].range.location
              + changed.count * (addIndent ? indentStr.count : -indentStr.count))
      if let s = position(from: beginningOfDocument, offset: newSelLoc),
         let e = position(from: beginningOfDocument, offset: newSelLoc + newSelLen),
         let r = textRange(from: s, to: e) {
        selectedTextRange = r
      }
    }

  }
#else
  import AppKit

  // MARK: - CustomTextView
  class CustomTextView: NSTextView {
    var storage: Storage = Storage()

    convenience init(frame: CGRect, theme: Theme) {
      self.init(frame: frame, textContainer: nil)
      self.storage.theme = theme
      self.backgroundColor = theme.backgroundColor
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
      let layoutManager = MarkdownLayoutManager()
      let containerSize = CGSize(width: frame.size.width, height: CGFloat.greatestFiniteMagnitude)
      let container = NSTextContainer(size: containerSize)
      container.widthTracksTextView = true
      container.lineFragmentPadding = 0

      layoutManager.addTextContainer(container)
      storage.addLayoutManager(layoutManager)
      super.init(frame: frame, textContainer: container)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    // Always paste as plain text to preserve markdown source characters.
    override func paste(_ sender: Any?) {
      pasteAsPlainText(sender)
    }

    override func mouseDown(with event: NSEvent) {
      let localPoint = convert(event.locationInWindow, from: nil)
      guard let lm = layoutManager, let tc = textContainer else {
        super.mouseDown(with: event)
        return
      }
      let charIndex = lm.characterIndex(
        for: localPoint, in: tc,
        fractionOfDistanceBetweenInsertionPoints: nil)
      if charIndex < string.utf16.count {
        let ns = string as NSString
        if charIndex < ns.length, ns.character(at: charIndex) == 0xFFFC,
           let attachment = textStorage?.attribute(.attachment, at: charIndex, effectiveRange: nil) as? CheckboxAttachment,
           let storage = textStorage as? Storage {
          let newAttachment = CheckboxAttachment(isChecked: !attachment.isChecked, fontSize: storage.bodyFontSize)
          storage.toggleCheckbox(at: charIndex, newAttachment: newAttachment)
          didChangeText()
          return
        }
        if let storage = textStorage as? Storage {
          for (range, url) in storage.linkDestinations
          where range.location <= charIndex && charIndex < range.location + range.length {
            NSWorkspace.shared.open(url)
            return
          }
        }
      }
      super.mouseDown(with: event)
    }

    override func copy(_ sender: Any?) {
      let sel = selectedRange()
      guard sel.length > 0 else { super.copy(sender); return }
      let markdown = displayToMarkdown(attributedString().attributedSubstring(from: sel))
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(markdown, forType: .string)
    }

    var cursorRectsEnabled: Bool = true
    private var savedCursorTrackingAreas: [NSTrackingArea] = []
    // View-local bounds cached by resetCursorRects for checkboxes and links.
    // mouseMoved reads these instead of touching the layout manager on every
    // movement (which on macOS 26 triggers internal attachment-cell image
    // operations and causes repeated CGImageDestinationFinalize errors).
    private var checkboxHitRects: [CGRect] = []
    private var linkHitRects: [CGRect] = []

    override func resetCursorRects() {
      guard cursorRectsEnabled else { return }
      super.resetCursorRects()
      guard let lm = layoutManager,
            let tc = textContainer,
            let storage = textStorage as? Storage else {
        checkboxHitRects = []
        linkHitRects = []
        return
      }
      let inset = textContainerInset
      var newCheckboxRects: [CGRect] = []
      for (range, _) in storage.checkboxRanges {
        guard range.location + range.length <= storage.length else { continue }
        let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        let bounds = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        guard !bounds.isEmpty else { continue }
        let adjusted = bounds.offsetBy(dx: inset.width, dy: inset.height)
        addCursorRect(adjusted, cursor: .pointingHand)
        newCheckboxRects.append(adjusted)
      }
      checkboxHitRects = newCheckboxRects
      var newLinkRects: [CGRect] = []
      for range in storage.linkRanges {
        guard range.location + range.length <= storage.length else { continue }
        let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        let bounds = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        guard !bounds.isEmpty else { continue }
        let adjusted = bounds.offsetBy(dx: inset.width, dy: inset.height)
        addCursorRect(adjusted, cursor: .pointingHand)
        newLinkRects.append(adjusted)
      }
      linkHitRects = newLinkRects
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // Cursor rects can't be invalidated until the view is in a window; this fires
      // once on insertion so the initial checkbox hand-cursors are registered correctly.
      window?.invalidateCursorRects(for: self)
    }

    override func didChangeText() {
      super.didChangeText()
      window?.invalidateCursorRects(for: self)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if !cursorRectsEnabled {
        stripCursorTrackingAreas()
      }
    }

    // NSTextView uses NSTrackingArea for cursor management; addCursorRect is unreliable
    // because NSTextView's own area fires cursorUpdate (I-beam) after ours. Instead we
    // override mouseMoved and hit-test against the precomputed rects — no layout manager
    // access on the hot mouse-movement path.
    override func mouseMoved(with event: NSEvent) {
      if cursorRectsEnabled {
        let point = convert(event.locationInWindow, from: nil)
        for rect in checkboxHitRects where rect.contains(point) {
          NSCursor.pointingHand.set()
          return
        }
        for rect in linkHitRects where rect.contains(point) {
          NSCursor.pointingHand.set()
          return
        }
      }
      super.mouseMoved(with: event)
    }

    func stripCursorTrackingAreas() {
      let areas = trackingAreas.filter { $0.options.contains(.cursorUpdate) }
      savedCursorTrackingAreas = areas
      for area in areas { removeTrackingArea(area) }
    }

    func restoreCursorTrackingAreas() {
      for area in savedCursorTrackingAreas { addTrackingArea(area) }
      savedCursorTrackingAreas = []
    }

    // MARK: - List continuation

    override func insertNewline(_ sender: Any?) {
      let sel = selectedRange()
      let ns = string as NSString
      let lineRange = ns.lineRange(for: NSRange(location: sel.location, length: 0))
      let line = ns.substring(with: lineRange)
      let lineText = line.hasSuffix("\n") ? String(line.dropLast()) : line

      // Attachment display line (checkbox or bullet): \u{FFFC} after optional indent
      if let (indent, content) = parseCheckboxDisplayLine(lineText) {
        let indentLen = (indent as NSString).length
        guard sel.location - lineRange.location >= indentLen + 1 else {
          super.insertNewline(sender); return
        }
        let attachPos = lineRange.location + indentLen
        let isBullet = attachPos < (textStorage?.length ?? 0) &&
          textStorage?.attribute(.attachment, at: attachPos, effectiveRange: nil) is BulletAttachment
        if content.trimmingCharacters(in: .whitespaces).isEmpty {
          let exitRange = NSRange(location: lineRange.location + indentLen,
                                  length: lineRange.length - indentLen)
          if shouldChangeText(in: exitRange, replacementString: "\n") {
            replaceCharacters(in: exitRange, with: "\n")
            didChangeText()
            setSelectedRange(NSRange(location: lineRange.location + indentLen, length: 0))
          }
        } else {
          let fontSize = (textStorage as? Storage)?.bodyFontSize ?? NSFont.systemFontSize
          let newAttachment: NSTextAttachment = isBullet
            ? BulletAttachment(fontSize: fontSize)
            : CheckboxAttachment(isChecked: false, fontSize: fontSize)
          let attrStr = NSMutableAttributedString(string: "\n\(indent)")
          attrStr.append(NSAttributedString(attachment: newAttachment))
          insertText(attrStr, replacementRange: NSRange(location: sel.location, length: sel.length))
        }
        return
      }

      guard let (indent, marker, content) = parseListLine(lineText) else {
        super.insertNewline(sender)
        return
      }

      // Only act when cursor is at or after the list marker prefix
      let markerPrefixLen = (indent as NSString).length
      guard sel.location - lineRange.location >= markerPrefixLen else {
        super.insertNewline(sender)
        return
      }

      if content.trimmingCharacters(in: .whitespaces).isEmpty {
        // Empty item: exit list — replace the marker text with a plain newline
        let exitRange = NSRange(location: lineRange.location + markerPrefixLen,
                                length: lineRange.length - markerPrefixLen)
        if shouldChangeText(in: exitRange, replacementString: "\n") {
          replaceCharacters(in: exitRange, with: "\n")
          didChangeText()
          setSelectedRange(NSRange(location: lineRange.location + markerPrefixLen, length: 0))
        }
      } else {
        // Non-empty item: insert continuation marker on the new line
        let continuation = "\n\(indent)\(marker)"
        let insertAt = NSRange(location: sel.location, length: 0)
        if shouldChangeText(in: insertAt, replacementString: continuation) {
          replaceCharacters(in: insertAt, with: continuation)
          didChangeText()
          setSelectedRange(NSRange(location: sel.location + (continuation as NSString).length, length: 0))
        }
      }
    }

    // MARK: - Bullet marker completion on space

    override func insertText(_ string: Any, replacementRange: NSRange) {
      // When the user types a space right after a lone bullet marker (- * +) at the
      // start of a line, immediately replace the marker with a BulletAttachment so
      // the conversion never goes through the updateNSView round-trip (which would
      // clamp and jump the cursor).
      if let str = string as? String, str == " " {
        let sel = selectedRange()
        let ns = self.string as NSString
        let lineStart = ns.lineRange(for: NSRange(location: sel.location, length: 0)).location
        if sel.location > lineStart {
          let beforeCursor = ns.substring(with: NSRange(location: lineStart,
                                                        length: sel.location - lineStart))
          let trimmed = beforeCursor.drop(while: { $0 == " " || $0 == "\t" })
          if trimmed == "-" || trimmed == "*" || trimmed == "+" {
            let markerPos = lineStart + (beforeCursor as NSString).length - 1
            let fontSize = (textStorage as? Storage)?.bodyFontSize ?? NSFont.systemFontSize
            super.insertText(NSAttributedString(attachment: BulletAttachment(fontSize: fontSize)),
                             replacementRange: NSRange(location: markerPos, length: 1))
            return
          }
        }
      }
      super.insertText(string, replacementRange: replacementRange)
    }

    // MARK: - Tab / Shift-Tab indentation

    override func insertTab(_ sender: Any?) {
      let ns = string as NSString
      let sel = selectedRange()
      if sel.length == 0 {
        let lineRange = ns.lineRange(for: sel)
        let line = ns.substring(with: lineRange)
        if !isListLike(line) { super.insertTab(sender); return }
      }
      performIndent(addIndent: true)
    }

    override func insertBacktab(_ sender: Any?) {
      let ns = string as NSString
      let sel = selectedRange()
      if sel.length == 0 {
        let lineRange = ns.lineRange(for: sel)
        let line = ns.substring(with: lineRange)
        if !isListLike(line) { return }
      }
      performIndent(addIndent: false)
    }

    private func performIndent(addIndent: Bool) {
      let indentStr = "   "
      let ns = string as NSString
      let sel = selectedRange()

      func clean(_ s: String) -> String { s.hasSuffix("\n") ? String(s.dropLast()) : s }
      func lvl(_ s: String) -> Int {
        var n = 0; var r = clean(s)
        while r.hasPrefix(indentStr) { n += 1; r = String(r.dropFirst(indentStr.count)) }
        return n
      }

      // Build full-document line table so we can look at neighbours.
      var lineTable = [(raw: String, range: NSRange)]()
      var scanPos = 0
      while scanPos < ns.length {
        let lr = ns.lineRange(for: NSRange(location: scanPos, length: 0))
        lineTable.append((ns.substring(with: lr), lr))
        scanPos = lr.location + lr.length
        if lr.length == 0 { break }
      }

      var newTexts = lineTable.map { $0.raw }
      var changed = [Int]()
      var firstLineDelta = 0

      if sel.length == 0 {
        // ── Single cursor: smart level constraints + child cascade ──────────────
        let selStart = ns.lineRange(for: sel).location
        guard let idx = lineTable.firstIndex(where: { $0.range.location == selStart }) else { return }
        let raw = lineTable[idx].raw
        guard isListLike(raw) else { return }
        let curLvl = lvl(raw)

        if addIndent {
          // Only allow if there is a preceding list item whose level + 1 > current level
          var prevLvl = -1
          for j in stride(from: idx - 1, through: 0, by: -1) {
            if isListLike(lineTable[j].raw) {
              prevLvl = lvl(lineTable[j].raw); break
            }
          }
          let maxLevel = prevLvl >= 0 ? prevLvl + 1 : 1
          guard curLvl < maxLevel else { return }
          newTexts[idx] = indentStr + raw
          changed = [idx]
          firstLineDelta = indentStr.count

        } else {
          guard curLvl > 0 else { return }
          newTexts[idx] = String(raw.dropFirst(indentStr.count))
          changed = [idx]
          firstLineDelta = -indentStr.count
          let newLvl = curLvl - 1
          // Cascade: pull every immediately-following item that would be too deep
          for j in (idx + 1)..<lineTable.count {
            let c = lineTable[j].raw
            if clean(c).isEmpty { break }
            guard isListLike(c) else { break }
            if lvl(c) <= newLvl { break }
            newTexts[j] = String(c.dropFirst(indentStr.count))
            changed.append(j)
          }
        }

      } else {
        // ── Multi-line selection: simple per-line indent/unindent ───────────────
        let selLineRange = ns.lineRange(for: sel)
        for (i, entry) in lineTable.enumerated() {
          let lo = entry.range.location, hi = lo + entry.range.length
          guard lo < selLineRange.location + selLineRange.length, hi > selLineRange.location else { continue }
          guard isListLike(entry.raw) else { continue }
          if addIndent {
            // Same max-level constraint as single-cursor: can only go one level deeper
            // than the nearest preceding list item.
            var prevLvl = -1
            for j in stride(from: i - 1, through: 0, by: -1) {
              if isListLike(lineTable[j].raw) { prevLvl = lvl(lineTable[j].raw); break }
            }
            let maxLevel = prevLvl >= 0 ? prevLvl + 1 : 1
            guard lvl(entry.raw) < maxLevel else { continue }
            newTexts[i] = indentStr + entry.raw
            changed.append(i)
            if changed.count == 1 { firstLineDelta = indentStr.count }
          } else if lvl(entry.raw) > 0 {
            newTexts[i] = String(entry.raw.dropFirst(indentStr.count))
            changed.append(i)
            if changed.count == 1 { firstLineDelta = -indentStr.count }
          }
        }
      }

      guard !changed.isEmpty else { return }

      // Insert/delete only the indentation prefix per line in reverse document order.
      // This preserves NSTextAttachment attributes on \u{FFFC} checkbox characters.
      for i in changed.reversed() {
        let lineStart = lineTable[i].range.location
        if addIndent {
          replaceCharacters(in: NSRange(location: lineStart, length: 0), with: indentStr)
        } else {
          replaceCharacters(in: NSRange(location: lineStart, length: indentStr.count), with: "")
        }
      }
      didChangeText()

      let firstIdx = changed.first!, lastIdx = changed.last!
      if sel.length == 0 {
        let newLoc = max(lineTable[firstIdx].range.location, sel.location + firstLineDelta)
        setSelectedRange(NSRange(location: newLoc, length: 0))
      } else {
        let repStart = lineTable[firstIdx].range.location
        let origSpan = lineTable[lastIdx].range.location + lineTable[lastIdx].range.length - repStart
        let newLen = origSpan + changed.count * (addIndent ? indentStr.count : -indentStr.count)
        setSelectedRange(NSRange(location: repStart, length: max(0, newLen)))
      }
    }

  }

  // MARK: - SwiftDown macOS
  class TransparentBackgroundScroller: NSScroller {
    override func draw(_ dirtyRect: NSRect) {
      self.drawKnob()
    }
  }

  // Used when scrollEnabled=false: forwards scroll events up the responder chain so the
  // outer SwiftUI ScrollView handles them rather than this inner view trying to scroll.
  private class NoScrollScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
      nextResponder?.scrollWheel(with: event)
    }
  }

  public class SwiftDown: NSView {
    var theme: Theme
    private var isEditable: Bool
    private var insetsSize: CGFloat
    private var scrollEnabled: Bool
    private var didSetupSubviews = false

    weak var delegate: NSTextViewDelegate? {
      didSet { textView.delegate = delegate }
    }

    let engine = MarkdownEngine()
    var highlighter: SwiftDownHighlighter!

    var text: String {
      didSet {
        textView.string = text
        textView.storage.beginEditing()
        textView.storage.applyStyles()
        textView.storage.endEditing()
      }
    }

    var attributedText: NSAttributedString {
      get { textView.attributedString() }
      set { textView.textStorage?.setAttributedString(newValue) }
    }

    public var cursorRectsEnabled: Bool = true {
      didSet {
        textView.cursorRectsEnabled = cursorRectsEnabled
        window?.invalidateCursorRects(for: textView)
        if cursorRectsEnabled { textView.restoreCursorTrackingAreas() }
        else { textView.stripCursorTrackingAreas() }
      }
    }

    var selectedRanges: [NSValue] {
      get { textView.selectedRanges }
      set(value) { textView.selectedRanges = value }
    }

    // MARK: - ScrollView
    // When scrollEnabled=true: standard NSScrollView with scrollers.
    // When scrollEnabled=false: NoScrollScrollView — transparent wrapper that routes clicks
    // to the documentView (NSTextView) and forwards scroll events to the outer SwiftUI ScrollView.
    private lazy var scrollView: NSScrollView = {
      let sv = scrollEnabled ? NSScrollView() : NoScrollScrollView()
      sv.drawsBackground = scrollEnabled
      sv.borderType = .noBorder
      sv.hasVerticalScroller = scrollEnabled
      sv.hasHorizontalRuler = false
      sv.autoresizingMask = [.width, .height]
      sv.translatesAutoresizingMaskIntoConstraints = false
      sv.autohidesScrollers = scrollEnabled
      if scrollEnabled { sv.verticalScroller = TransparentBackgroundScroller() }
      return sv
    }()

    // MARK: - TextView
    private lazy var textView: CustomTextView = {
      let initialFrame = scrollEnabled ? scrollView.frame : .zero
      let tv = CustomTextView(frame: initialFrame, theme: theme)
      tv.delegate = self.delegate
      tv.string = text
      tv.storage.markdowner = { self.engine.render($0, offset: $1) }
      tv.storage.applyMarkdown = { m in Theme.applyMarkdown(markdown: m, with: self.theme) }
      tv.storage.applyBody = { Theme.applyBody(with: self.theme) }
      tv.storage.theme = theme
      tv.autoresizingMask = .width
      tv.drawsBackground = true
      tv.isEditable = self.isEditable
      tv.isHorizontallyResizable = false
      tv.isVerticallyResizable = true
      tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      tv.minSize = NSSize(width: 0, height: scrollEnabled ? scrollView.contentSize.height : 0)
      tv.textContainerInset = NSSize(width: self.insetsSize, height: self.insetsSize)
      tv.allowsUndo = true
      tv.allowsDocumentBackgroundColorChange = true
      tv.backgroundColor = theme.backgroundColor
      tv.insertionPointColor = theme.cursorColor
      tv.textColor = theme.tintColor
      if let bodyAttrs = theme.styles[.body]?.attributes {
        tv.typingAttributes = bodyAttrs
      }
      return tv
    }()

    init(theme: Theme, isEditable: Bool, insetsSize: CGFloat = 0, scrollEnabled: Bool = true) {
      self.isEditable = isEditable
      self.text = ""
      self.theme = theme
      self.insetsSize = insetsSize
      self.scrollEnabled = scrollEnabled
      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil, !didSetupSubviews else { return }
      didSetupSubviews = true
      setupSubviews()
      Task { @MainActor in setupTextView() }
    }

    // Fallback: also set up from the draw cycle in case viewDidMoveToWindow fires
    // before SwiftUI has wired the NSView into a real window.
    public override func viewWillDraw() {
      super.viewWillDraw()
      guard !didSetupSubviews else { return }
      didSetupSubviews = true
      setupSubviews()
      setupTextView()
    }

    private func setupSubviews() {
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(scrollView)
      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: topAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      ])
      if !scrollEnabled {
        NotificationCenter.default.addObserver(
          self, selector: #selector(onTextChange),
          name: NSText.didChangeNotification, object: textView)
      }
    }

    public override func layout() {
      super.layout()
      if didSetupSubviews {
        // Ensure textView always fills at least the visible area of its enclosing scrollView.
        // In scroll mode: standard NSScrollView contentSize. In non-scroll mode:
        // NoScrollScrollView.contentSize equals its frame (= sizeThatFits result from SwiftUI),
        // so textView fills the full viewport when content is short.
        let minH = scrollView.contentSize.height
        if minH > 0 {
          textView.minSize = NSSize(width: 0, height: minH)
          if textView.frame.height < minH {
            var f = textView.frame
            f.size.height = minH
            textView.frame = f
          }
        }
      }
    }

    @objc private func onTextChange() {
      invalidateIntrinsicContentSize()
    }

    @MainActor
    func setupTextView() {
      scrollView.documentView = textView
      highlighter = SwiftDownHighlighter(textView: textView)
    }

    @MainActor
    func applyStyles() {
      assert(highlighter != nil)
      highlighter.applyStyles()
    }

    // Height of the laid-out text content — used when scroll is disabled.
    var contentHeight: CGFloat {
      guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 20 }
      lm.ensureLayout(for: tc)
      let used = lm.usedRect(for: tc)
      let insets = textView.textContainerInset
      return max(used.height + insets.height * 2, 20)
    }

    public override var intrinsicContentSize: NSSize {
      guard !scrollEnabled else { return super.intrinsicContentSize }
      return NSSize(width: NSView.noIntrinsicMetric, height: contentHeight)
    }
  }
#endif
