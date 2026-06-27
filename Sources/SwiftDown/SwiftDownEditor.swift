//
//  SwiftDownEditor.swift
//
//
//  Created by Quentin Eude on 16/03/2021.
//

import SwiftUI
import Combine

#if os(iOS)
  // MARK: - SwiftDownEditor iOS
public struct SwiftDownEditor: UIViewRepresentable {
  private var debounceTime = 0.3
  @Binding var text: String {
    didSet {
      onTextChange(text)
    }
  }

    private(set) var isEditable: Bool = true
    private(set) var theme: Theme = Theme.BuiltIn.defaultDark.theme()
    private(set) var insetsSize: CGFloat = 0
    private(set) var autocapitalizationType: UITextAutocapitalizationType = .sentences
    private(set) var autocorrectionType: UITextAutocorrectionType = .default
    private(set) var keyboardType: UIKeyboardType = .default
    private(set) var hasKeyboardToolbar: Bool = true
    private(set) var textAlignment: TextAlignment = .leading
    private(set) var scrollEnabled: Bool = true

    public var onTextChange: (String) -> Void = { _ in }
    public var onSelectionChange: (NSRange) -> Void = { _ in }
    let engine = MarkdownEngine()

    public init(
      text: Binding<String>,
      onTextChange: @escaping (String) -> Void = { _ in },
      onSelectionChange: @escaping (NSRange) -> Void = { _ in }
    ) {
      _text = text
      self.onTextChange = onTextChange
      self.onSelectionChange = onSelectionChange
    }

    public func makeUIView(context: Context) -> SwiftDown {
      let swiftDown = SwiftDown(frame: .zero, theme: theme)
      swiftDown.storage.markdowner = { self.engine.render($0, offset: $1) }
      swiftDown.storage.applyMarkdown = { m in Theme.applyMarkdown(markdown: m, with: self.theme) }
      swiftDown.storage.applyBody = { Theme.applyBody(with: self.theme) }
      swiftDown.delegate = context.coordinator
      swiftDown.isEditable = isEditable
      swiftDown.isScrollEnabled = scrollEnabled
      swiftDown.keyboardType = keyboardType
      swiftDown.hasKeyboardToolbar = hasKeyboardToolbar
      swiftDown.autocapitalizationType = autocapitalizationType
      swiftDown.autocorrectionType = autocorrectionType
      swiftDown.textContainerInset = UIEdgeInsets(
        top: insetsSize, left: insetsSize, bottom: insetsSize, right: insetsSize)
      swiftDown.backgroundColor = theme.backgroundColor
      swiftDown.tintColor = theme.tintColor
      swiftDown.textColor = theme.tintColor
      let fontSize = (theme.styles[.body]?.attributes[.font] as? UIFont)?.pointSize ?? UIFont.labelFontSize
      swiftDown.attributedText = markdownToDisplay(text, fontSize: fontSize)

      return swiftDown
    }

  public func updateUIView(_ uiView: SwiftDown, context: Context) {
    context.coordinator.cancellable?.cancel()
    context.coordinator.cancellable = Timer
      .publish(every: debounceTime, on: .current, in: .default)
      .autoconnect()
      .first()
      .sink { _ in
        let fontSize = (self.theme.styles[.body]?.attributes[.font] as? UIFont)?.pointSize ?? UIFont.labelFontSize
        let displayAttrStr = markdownToDisplay(self.text, fontSize: fontSize)
        guard uiView.text != displayAttrStr.string else { return }
        let selectedRange = uiView.selectedRange
        uiView.attributedText = displayAttrStr
        let newLen = displayAttrStr.string.utf16.count
        let loc = min(selectedRange.location, newLen)
        uiView.selectedRange = NSRange(location: loc, length: min(selectedRange.length, newLen - loc))
      }
  }

    public func makeCoordinator() -> Coordinator {
      Coordinator(self)
    }
  }

  // MARK: - SwiftDownEditor iOS Coordinator
  extension SwiftDownEditor {
    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: SwiftDown, context: Context) -> CGSize? {
      guard !scrollEnabled else { return nil }
      let width = proposal.width ?? uiView.frame.width
      return uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
    }
  }

  extension SwiftDownEditor {
    public class Coordinator: NSObject, UITextViewDelegate {
      var cancellable: Cancellable?
      var parent: SwiftDownEditor

      init(_ parent: SwiftDownEditor) {
        self.parent = parent
      }

      public func textViewDidChange(_ textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        DispatchQueue.main.async {
          self.parent.text = displayToMarkdown(textView.attributedText)
        }
      }

      public func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView.markedTextRange == nil else { return }
        self.parent.onSelectionChange(textView.selectedRange)
      }

      public func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // Intercept space after a lone bullet marker (- * +) at line start → inline attachment
        if text == " ", range.length == 0 {
          let ns = textView.text as NSString
          let lineStart = ns.lineRange(for: NSRange(location: range.location, length: 0)).location
          if range.location > lineStart {
            let beforeCursor = ns.substring(with: NSRange(location: lineStart,
                                                          length: range.location - lineStart))
            let trimmed = beforeCursor.drop(while: { $0 == " " || $0 == "\t" })
            if trimmed == "-" || trimmed == "*" || trimmed == "+" {
              let markerPos = lineStart + (beforeCursor as NSString).length - 1
              let fontSize = (textView.textStorage as? Storage)?.bodyFontSize ?? UIFont.labelFontSize
              let attachAttrStr = NSAttributedString(attachment: BulletAttachment(fontSize: fontSize))
              DispatchQueue.main.async {
                let storage = textView.textStorage
                storage.beginEditing()
                (storage as NSMutableAttributedString).replaceCharacters(
                  in: NSRange(location: markerPos, length: 1), with: attachAttrStr)
                storage.endEditing()
                textView.selectedRange = NSRange(location: markerPos + 1, length: 0)
              }
              return false
            }
          }
        }
        guard text == "\n" else { return true }
        let ns = textView.text as NSString
        let lineRange = ns.lineRange(for: NSRange(location: range.location, length: 0))
        let line = ns.substring(with: lineRange)
        let lineText = line.hasSuffix("\n") ? String(line.dropLast()) : line

        // Attachment display line (checkbox or bullet): \u{FFFC} after optional indent
        if let (indent, content) = parseCheckboxDisplayLine(lineText) {
          let indentLen = (indent as NSString).length
          guard range.location - lineRange.location >= indentLen + 1 else { return true }
          let attachPos = lineRange.location + indentLen
          let isBullet = attachPos < textView.textStorage.length &&
            textView.textStorage.attribute(.attachment, at: attachPos, effectiveRange: nil) is BulletAttachment
          if content.trimmingCharacters(in: .whitespaces).isEmpty {
            let exitRange = NSRange(location: lineRange.location + indentLen,
                                    length: lineRange.length - indentLen)
            DispatchQueue.main.async {
              textView.selectedRange = exitRange
              textView.insertText("\n")
            }
          } else {
            let fontSize = (textView.textStorage as? Storage)?.bodyFontSize ?? UIFont.labelFontSize
            let newAttachment: NSTextAttachment = isBullet
              ? BulletAttachment(fontSize: fontSize)
              : CheckboxAttachment(isChecked: false, fontSize: fontSize)
            let attrStr = NSMutableAttributedString(string: "\n\(indent)")
            attrStr.append(NSAttributedString(attachment: newAttachment))
            if !isBullet { attrStr.append(NSAttributedString(string: " ")) }
            DispatchQueue.main.async {
              let storage = textView.textStorage
              storage.beginEditing()
              (storage as NSMutableAttributedString).replaceCharacters(
                in: NSRange(location: range.location, length: range.length), with: attrStr)
              storage.endEditing()
              textView.selectedRange = NSRange(location: range.location + attrStr.length, length: 0)
            }
          }
          return false
        }

        guard let (indent, marker, content) = parseListLine(lineText) else { return true }

        let markerPrefixLen = (indent as NSString).length
        guard range.location - lineRange.location >= markerPrefixLen else { return true }

        if content.trimmingCharacters(in: .whitespaces).isEmpty {
          let exitRange = NSRange(location: lineRange.location + markerPrefixLen,
                                  length: lineRange.length - markerPrefixLen)
          DispatchQueue.main.async {
            textView.selectedRange = exitRange
            textView.insertText("\n")
          }
        } else {
          let continuation = "\n\(indent)\(marker)"
          DispatchQueue.main.async { textView.insertText(continuation) }
        }
        return false
      }
    }
  }

  // MARK: - iOS Specifics modifiers
  extension SwiftDownEditor {
    public func autocapitalizationType(_ type: UITextAutocapitalizationType) -> Self {
      var new = self
      new.autocapitalizationType = type
      return new
    }

    public func autocorrectionType(_ type: UITextAutocorrectionType) -> Self {
      var new = self
      new.autocorrectionType = type
      return new
    }

    public func keyboardType(_ type: UIKeyboardType) -> Self {
      var new = self
      new.keyboardType = type
      return new
    }

    public func textAlignment(_ type: TextAlignment) -> Self {
      var new = self
      new.textAlignment = type
      return new
    }

    public func hasKeyboardToolbar(_ hasKeyboardToolbar: Bool) -> Self {
      var editor = self
      editor.hasKeyboardToolbar = hasKeyboardToolbar
      return editor
    }

    public func scrollEnabled(_ enabled: Bool) -> Self {
      var editor = self
      editor.scrollEnabled = enabled
      return editor
    }
  }
#else
  // MARK: - SwiftDownEditor macOS
  public struct SwiftDownEditor: NSViewRepresentable {
    private var debounceTime = 0.3
    @Binding var text: String {
      didSet {
        onTextChange(text)
      }
    }

    private(set) var isEditable: Bool = true
    private(set) var theme: Theme = Theme.BuiltIn.defaultDark.theme()
    private(set) var insetsSize: CGFloat = 0
    private(set) var cursorRectsEnabled: Bool = true
    private(set) var scrollEnabled: Bool = true
    private(set) var minContentHeight: CGFloat = 0

    public var onTextChange: (String) -> Void = { _ in }
    public var onSelectionChange: (NSRange) -> Void = { _ in }

    public init(
      text: Binding<String>,
      onTextChange: @escaping (String) -> Void = { _ in },
      onSelectionChange: @escaping (NSRange) -> Void = { _ in }
    ) {
      _text = text
      self.onTextChange = onTextChange
      self.onSelectionChange = onSelectionChange
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, nsView: SwiftDown, context: Context) -> CGSize? {
      guard !scrollEnabled else { return nil }
      let height = max(nsView.contentHeight, minContentHeight)
      return CGSize(width: proposal.width ?? 200, height: height)
    }

    public func makeNSView(context: Context) -> SwiftDown {
      let swiftDown = SwiftDown(theme: theme, isEditable: isEditable, insetsSize: insetsSize, scrollEnabled: scrollEnabled)
      swiftDown.delegate = context.coordinator
      Task { @MainActor in
        swiftDown.setupTextView()
      }
      let fontSize = (theme.styles[.body]?.attributes[.font] as? NSFont)?.pointSize ?? NSFont.systemFontSize
      swiftDown.attributedText = markdownToDisplay(text, fontSize: fontSize)
      return swiftDown
    }

    public func updateNSView(_ nsView: SwiftDown, context: Context) {
      nsView.cursorRectsEnabled = cursorRectsEnabled
      let fontSize = (theme.styles[.body]?.attributes[.font] as? NSFont)?.pointSize ?? NSFont.systemFontSize
      let displayAttrStr = markdownToDisplay(text, fontSize: fontSize)
      guard nsView.attributedText.string != displayAttrStr.string else { return }
      let selectedRanges = nsView.selectedRanges
      nsView.attributedText = displayAttrStr
      let newLen = displayAttrStr.string.utf16.count
      nsView.selectedRanges = selectedRanges.map { v -> NSValue in
        let r = v.rangeValue
        let loc = min(r.location, newLen)
        return NSValue(range: NSRange(location: loc, length: min(r.length, newLen - loc)))
      }
    }

    public func makeCoordinator() -> Coordinator {
      Coordinator(self)
    }
  }

  // MARK: - SwiftDownEditor Coordinator macOS
  extension SwiftDownEditor {
    // MARK: - Coordinator
    public class Coordinator: NSObject, NSTextViewDelegate {
      var parent: SwiftDownEditor
      var cancellable: Cancellable?
      init(_ parent: SwiftDownEditor) {
        self.parent = parent
      }

      public func textDidChange(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else { return }
        self.parent.text = displayToMarkdown(textView.attributedString())
      }

      public func textViewDidChangeSelection(_ notification: Notification) {
        guard let textView = notification.object as? NSTextView else {
          return
        }
        self.parent.onSelectionChange(textView.selectedRange())
      }
    }
  }
#endif

// MARK: - Common Modifiers
extension SwiftDownEditor {
  public func insetsSize(_ size: CGFloat) -> Self {
    var editor = self
    editor.insetsSize = size
    return editor
  }

  public func theme(_ theme: Theme) -> Self {
    var editor = self
    editor.theme = theme
    return editor
  }

  public func isEditable(_ isEditable: Bool) -> Self {
    var editor = self
    editor.isEditable = isEditable
    return editor
  }

  #if os(macOS)
  public func cursorRectsEnabled(_ enabled: Bool) -> Self {
    var editor = self
    editor.cursorRectsEnabled = enabled
    return editor
  }

  public func scrollEnabled(_ enabled: Bool) -> Self {
    var editor = self
    editor.scrollEnabled = enabled
    return editor
  }

  public func minHeight(_ height: CGFloat) -> Self {
    var editor = self
    editor.minContentHeight = height
    return editor
  }
  #endif

  public func debounceTime(_ debounceTime: Double) -> Self {
     var editor = self
     editor.debounceTime = debounceTime
     return editor
   }
}
