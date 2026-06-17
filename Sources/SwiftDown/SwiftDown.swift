//
//  SwiftDown.swift
//
//
//  Created by Quentin Eude on 16/03/2021.
//

import Foundation

/// Returns the NSRange of a GFM task-list checkbox marker (`[ ]` or `[x]`) that contains `charIndex`.
private func gfmCheckboxNSRange(containing charIndex: Int, in string: String) -> NSRange? {
  let pattern = #"(?m)^[ \t]*[-*+] (\[[x ]\])"#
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

    weak var delegate: NSTextViewDelegate? {
      didSet {
        textView.delegate = delegate
      }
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
        if cursorRectsEnabled {
          textView.restoreCursorTrackingAreas()
        } else {
          textView.stripCursorTrackingAreas()
        }
      }
    }

    var selectedRanges: [NSValue] {
      get {
        textView.selectedRanges
      }
      set(value) {
        textView.selectedRanges = value
      }
    }

    // MARK: - ScrollView setup
    private lazy var scrollView: NSScrollView = {
      let scrollView = NSScrollView()
      scrollView.drawsBackground = true
      scrollView.borderType = .noBorder
      scrollView.hasVerticalScroller = true
      scrollView.hasHorizontalRuler = false
      scrollView.autoresizingMask = [.width, .height]
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      scrollView.autohidesScrollers = true
      scrollView.borderType = .noBorder
      scrollView.verticalScroller = TransparentBackgroundScroller()
      return scrollView
    }()

    // MARK: - TextView setup
    private lazy var textView: CustomTextView = {
      let contentSize = scrollView.contentSize
      let textView = CustomTextView(frame: scrollView.frame, theme: theme)
      textView.delegate = self.delegate
      textView.string = text
      textView.storage.markdowner = { self.engine.render($0, offset: $1) }
      textView.storage.applyMarkdown = { m in Theme.applyMarkdown(markdown: m, with: self.theme) }
      textView.storage.applyBody = { Theme.applyBody(with: self.theme) }
      textView.storage.theme = theme
      textView.autoresizingMask = .width
      textView.drawsBackground = true
      textView.isEditable = self.isEditable
      textView.isHorizontallyResizable = false
      textView.isVerticallyResizable = true
      textView.maxSize = NSSize(
        width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
      textView.minSize = NSSize(width: 0, height: contentSize.height)
      textView.textContainerInset = NSSize(width: self.insetsSize, height: self.insetsSize)
      textView.allowsUndo = true
      textView.allowsDocumentBackgroundColorChange = true
      textView.backgroundColor = theme.backgroundColor
      textView.insertionPointColor = theme.cursorColor
      textView.textColor = theme.tintColor
      if let bodyAttrs = theme.styles[.body]?.attributes {
        textView.typingAttributes = bodyAttrs
      }
      return textView
    }()

    init(
      theme: Theme, isEditable: Bool, insetsSize: CGFloat = 0
    ) {
      self.isEditable = isEditable
      self.text = ""
      self.theme = theme
      self.insetsSize = insetsSize

      super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    public override func viewWillDraw() {
      super.viewWillDraw()

      setupScrollViewConstraints()
      setupTextView()
    }

    func setupScrollViewConstraints() {
      scrollView.translatesAutoresizingMaskIntoConstraints = false

      addSubview(scrollView)

      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: topAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor)
      ])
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
  }
#endif
