//
//  SwiftDown.swift
//
//
//  Created by Quentin Eude on 16/03/2021.
//

import Foundation

/// Returns the NSRange of a GFM task-list checkbox marker (`[ ]` or `[x]`/`[X]`) that contains `charIndex`.
private func gfmCheckboxNSRange(containing charIndex: Int, in string: String) -> NSRange? {
  let pattern = #"(?m)^[ \t]*[-*+] (\[[xX ]\])"#
  guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
  let ns = string as NSString
  let fullRange = NSRange(location: 0, length: ns.length)
  for match in regex.matches(in: string, range: fullRange) {
    let markerRange = match.range(at: 1)
    guard markerRange.location != NSNotFound else { continue }
    if NSLocationInRange(charIndex, markerRange) { return markerRange }
  }
  return nil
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
      let layoutManager = NSLayoutManager()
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
      let layoutManager = NSLayoutManager()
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
      if let markerRange = gfmCheckboxNSRange(containing: charIndex, in: text) {
        let current = (text as NSString).substring(with: markerRange)
        let replacement = current.lowercased().contains("x") ? "[ ]" : "[x]"
        if shouldChangeText(in: markerRange, replacementString: replacement) {
          replaceCharacters(in: markerRange, with: replacement)
        }
        return
      }
      super.touchesBegan(touches, with: event)
    }

    public override func draw(_ rect: CGRect) {
      super.draw(rect)
      guard let storage = textStorage as? Storage else { return }
      let bodyAttrs = storage.applyBody()
      let fontSize = (bodyAttrs[.font] as? UIFont)?.pointSize ?? UIFont.labelFontSize
      let symbolSize = fontSize * 1.3
      let inset = textContainerInset
      for (range, isChecked) in storage.checkboxRanges {
        guard range.location + range.length <= storage.length else { continue }
        let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        boundingRect = boundingRect.offsetBy(dx: inset.left, dy: inset.top)
        guard boundingRect.intersects(rect) else { continue }
        let symbolName = isChecked ? "checkmark.square.fill" : "square"
        let config = UIImage.SymbolConfiguration(pointSize: symbolSize, weight: .regular)
        guard let raw = UIImage(systemName: symbolName, withConfiguration: config) else { continue }
        let tint: UIColor = isChecked ? .systemBlue : .secondaryLabel
        let image = raw.withTintColor(tint, renderingMode: .alwaysOriginal)
        let sz = image.size
        let drawRect = CGRect(
          x: boundingRect.minX + (boundingRect.width  - sz.width)  / 2,
          y: boundingRect.minY + (boundingRect.height - sz.height) / 2,
          width: sz.width, height: sz.height)
        image.draw(in: drawRect)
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
      let layoutManager = NSLayoutManager()
      let containerSize = CGSize(width: frame.size.width, height: CGFloat.greatestFiniteMagnitude)
      let container = NSTextContainer(size: containerSize)
      container.widthTracksTextView = true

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
      if charIndex < string.utf16.count,
         let markerRange = gfmCheckboxNSRange(containing: charIndex, in: string) {
        let current = (string as NSString).substring(with: markerRange)
        let replacement = current.lowercased().contains("x") ? "[ ]" : "[x]"
        if shouldChangeText(in: markerRange, replacementString: replacement) {
          replaceCharacters(in: markerRange, with: replacement)
          didChangeText()
        }
        return
      }
      super.mouseDown(with: event)
    }

    var cursorRectsEnabled: Bool = true
    private var savedCursorTrackingAreas: [NSTrackingArea] = []

    override func resetCursorRects() {
      guard cursorRectsEnabled else { return }
      super.resetCursorRects()
      guard let lm = layoutManager,
            let tc = textContainer,
            let storage = textStorage as? Storage else { return }
      let inset = textContainerInset
      for (range, _) in storage.checkboxRanges {
        guard range.location + range.length <= storage.length else { continue }
        let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        let bounds = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        guard !bounds.isEmpty else { continue }
        addCursorRect(bounds.offsetBy(dx: inset.width, dy: inset.height), cursor: .pointingHand)
      }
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

    // MARK: - Checkbox overlay drawing

    override func draw(_ dirtyRect: NSRect) {
      super.draw(dirtyRect)
      guard let lm = layoutManager,
            let tc = textContainer,
            let storage = textStorage as? Storage else { return }
      let bodyAttrs = storage.applyBody()
      let fontSize = (bodyAttrs[.font] as? NSFont)?.pointSize ?? NSFont.systemFontSize
      let symbolSize = fontSize * 1.3
      let inset = textContainerInset
      for (range, isChecked) in storage.checkboxRanges {
        guard range.location + range.length <= storage.length else { continue }
        let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphRange.length > 0 else { continue }
        let boundingRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        guard !boundingRect.isEmpty else { continue }
        let targetRect = boundingRect.offsetBy(dx: inset.width, dy: inset.height)
        guard targetRect.intersects(dirtyRect) else { continue }
        let symbolName = isChecked ? "checkmark.square.fill" : "square"
        let tint: NSColor = isChecked ? .controlAccentColor : .secondaryLabelColor
        let config = NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .regular)
          .applying(NSImage.SymbolConfiguration(hierarchicalColor: tint))
        guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
          .withSymbolConfiguration(config) else { continue }
        let sz = image.size
        let drawRect = NSRect(
          x: targetRect.minX + (targetRect.width  - sz.width)  / 2,
          y: targetRect.minY + (targetRect.height - sz.height) / 2,
          width: sz.width, height: sz.height)
        // NSTextView is flipped (y downward). Un-flip the CTM so the SF symbol
        // renders right-side up regardless of the view's flip state.
        if let ctx = NSGraphicsContext.current?.cgContext {
          ctx.saveGState()
          ctx.translateBy(x: drawRect.minX, y: drawRect.maxY)
          ctx.scaleBy(x: 1, y: -1)
          let localRect = CGRect(x: 0, y: 0, width: drawRect.width, height: drawRect.height)
          image.draw(in: localRect, from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: false, hints: nil)
          ctx.restoreGState()
        }
      }
    }
  }

  // MARK: - SwiftDown macOS
  class TransparentBackgroundScroller: NSScroller {
    override func draw(_ dirtyRect: NSRect) {
      self.drawKnob()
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

    // MARK: - ScrollView (scroll mode only)
    private lazy var scrollView: NSScrollView = {
      let sv = NSScrollView()
      sv.drawsBackground = true
      sv.borderType = .noBorder
      sv.hasVerticalScroller = true
      sv.hasHorizontalRuler = false
      sv.autoresizingMask = [.width, .height]
      sv.translatesAutoresizingMaskIntoConstraints = false
      sv.autohidesScrollers = true
      sv.verticalScroller = TransparentBackgroundScroller()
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

    public override func viewWillDraw() {
      super.viewWillDraw()
      guard !didSetupSubviews else { return }
      didSetupSubviews = true
      setupSubviews()
      setupTextView()
    }

    private func setupSubviews() {
      if scrollEnabled {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        NSLayoutConstraint.activate([
          scrollView.topAnchor.constraint(equalTo: topAnchor),
          scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
          scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
          scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
      } else {
        textView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        NSLayoutConstraint.activate([
          textView.topAnchor.constraint(equalTo: topAnchor),
          textView.trailingAnchor.constraint(equalTo: trailingAnchor),
          textView.bottomAnchor.constraint(equalTo: bottomAnchor),
          textView.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
        NotificationCenter.default.addObserver(
          self, selector: #selector(onTextChange),
          name: NSText.didChangeNotification, object: textView)
      }
    }

    @objc private func onTextChange() {
      invalidateIntrinsicContentSize()
    }

    @MainActor
    func setupTextView() {
      if scrollEnabled {
        scrollView.documentView = textView
      }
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
