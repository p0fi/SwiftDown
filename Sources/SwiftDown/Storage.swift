//
//  Editor.swift
//
//
//  Created by Quentin Eude on 10/03/2021.
//
import Combine

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

struct EditedText: Equatable {
  let string: String
  let editedRange: NSRange
}

public class Storage: NSTextStorage {
  public var theme: Theme? {
    didSet {
      self.beginEditing()
      self.applyStyles()
      self.endEditing()
    }
  }
  public var markdowner: (String, Int) -> [MarkdownNode] = { _,_  in [] }
  public var applyMarkdown: (MarkdownNode) -> [NSAttributedString.Key: Any] = { _ in [:] }
  public var applyBody: () -> [NSAttributedString.Key: Any] = { [:] }
  var cancellables = Set<AnyCancellable>()
  let subj = PassthroughSubject<EditedText, Never>()

  /// Current positions of all GFM task-list checkbox markers in the document.
  /// Rebuilt on every style pass so click/draw handlers always have accurate ranges.
  public private(set) var checkboxRanges: [(range: NSRange, isChecked: Bool)] = []

  /// Current ranges of all markdown links that have a valid URL destination.
  /// Rebuilt on every style pass so click/hover handlers always have accurate ranges.
  public private(set) var linkRanges: [NSRange] = []

  /// Current (range, URL) pairs for all clickable links in the document.
  /// Rebuilt on every style pass — use this for direct click detection.
  public private(set) var linkDestinations: [(range: NSRange, url: URL)] = []

  /// Font size from the body style — used when recreating CheckboxAttachment instances.
  var bodyFontSize: CGFloat {
    #if os(iOS)
    return (applyBody()[.font] as? UIFont)?.pointSize ?? UIFont.labelFontSize
    #else
    return (applyBody()[.font] as? NSFont)?.pointSize ?? NSFont.systemFontSize
    #endif
  }

  /// Pending checkbox toggle states keyed by display position.
  /// Set before triggering a character-level replace so applyStyles picks up the new state.
  private var pendingToggles: [Int: Bool] = [:]

  /// Toggles the checkbox at `position` by marking the desired state, then replacing
  /// the `\u{FFFC}` with itself to drive processEditing → applyStyles.
  func toggleCheckbox(at position: Int, newAttachment: CheckboxAttachment) {
    pendingToggles[position] = newAttachment.isChecked
    beginEditing()
    replaceCharacters(in: NSRange(location: position, length: 1), with: "\u{FFFC}")
    endEditing()
  }

  var backingStore = NSTextStorage()

  override public var string: String {
    return backingStore.string
  }

  override public init() {
    super.init()
  }

  override public init(attributedString attrStr: NSAttributedString) {
    super.init(attributedString: attrStr)
    backingStore.setAttributedString(attrStr)
  }

  required public init?(coder aDecoder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  required public init(itemProviderData data: Data, typeIdentifier: String) throws {
    fatalError("init(itemProviderData:typeIdentifier:) has not been implemented")
  }

  #if os(macOS)
    required public init?(pasteboardPropertyList propertyList: Any, ofType type: String) {
      fatalError("init(pasteboardPropertyList:ofType:) has not been implemented")
    }

    required public init?(
      pasteboardPropertyList propertyList: Any, ofType type: NSPasteboard.PasteboardType
    ) {
      fatalError("init(pasteboardPropertyList:ofType:) has not been implemented")
    }
  #endif

  override public func attributes(
    at location: Int, longestEffectiveRange range: NSRangePointer?, in rangeLimit: NSRange
  ) -> [NSAttributedString.Key: Any] {
    return backingStore.attributes(at: location, longestEffectiveRange: range, in: rangeLimit)
  }

  override public func replaceCharacters(in range: NSRange, with str: String) {
    self.beginEditing()
    backingStore.replaceCharacters(in: range, with: str)
    let len = (str as NSString).length
    let change = len - range.length
    self.edited([.editedCharacters], range: range, changeInLength: change)
    self.endEditing()
  }

  public override func setAttributes(_ attrs: [NSAttributedString.Key: Any]?, range: NSRange) {
    self.beginEditing()
    backingStore.setAttributes(attrs, range: range)
    self.edited(.editedAttributes, range: range, changeInLength: 0)
    self.endEditing()
  }

  public override func attributes(at location: Int, effectiveRange range: NSRangePointer?)
    -> [NSAttributedString.Key: Any] {
    return backingStore.attributes(at: location, effectiveRange: range)
  }

  override public func processEditing() {
    super.processEditing()
    if editedMask.contains(.editedCharacters) {
      applyStyles(editedRange: editedRange)
    }
  }

  func applyStyles(editedRange: NSRange? = nil) {
    let paragraphNSRange = self.string.paragraph(for: editedRange)
    let paragraphRange = Range(paragraphNSRange, in: self.string)
    let paragraph: String
    if let paragraphRange = paragraphRange {
      paragraph = String(self.string[paragraphRange])
    } else {
      paragraph = self.string
    }

    // Save existing CheckboxAttachment and BulletAttachment states before applyBody() wipes them.
    var savedCheckboxStates: [Int: Bool] = [:]
    var savedBulletPositions: [Int] = []
    backingStore.enumerateAttribute(.attachment, in: paragraphNSRange, options: []) { val, range, _ in
      if let a = val as? CheckboxAttachment { savedCheckboxStates[range.location] = a.isChecked }
      else if val is BulletAttachment { savedBulletPositions.append(range.location) }
    }
    // Apply any pending toggle overrides for positions within this paragraph.
    for (pos, newState) in pendingToggles
    where pos >= paragraphNSRange.location && pos < paragraphNSRange.location + paragraphNSRange.length {
      savedCheckboxStates[pos] = newState
    }

    let md = markdowner(paragraph, paragraphNSRange.lowerBound)
    setAttributes(applyBody(), range: paragraphNSRange)

    // Apply block-level styles first, then inline, so inline traits merge into block fonts.
    let blockTypes: Set<MarkdownNode.MarkdownType> = [
      .header1, .header2, .header3, .header4, .header5, .header6, .quote, .codeBlock, .list,
      .checkboxCheckedLine, .checkboxLine,
    ]
    let inlineTypes: Set<MarkdownNode.MarkdownType> = [.bold, .italic]

    let blockNodes    = md.filter { blockTypes.contains($0.type) }
    let inlineNodes   = md.filter { inlineTypes.contains($0.type) }
    let otherNodes    = md.filter { !blockTypes.contains($0.type) && !inlineTypes.contains($0.type) && $0.type != .syntaxMarker }
    let syntaxMarkers = md.filter { $0.type == .syntaxMarker }

    for node in blockNodes    { addAttributes(applyMarkdown(node), range: node.range) }
    for node in otherNodes {
      addAttributes(applyMarkdown(node), range: node.range)
      if node.type == .link,
         let dest = node.destination,
         let url = URL(string: dest),
         url.scheme != nil {
        addAttributes([.swiftDownLinkURL: url], range: node.range)
      }
    }
    for node in inlineNodes   { mergeInlineStyle(applyMarkdown(node), range: node.range) }
    for node in syntaxMarkers { addAttributes(applyMarkdown(node), range: node.range) }

    // Restore CheckboxAttachment instances and apply checkbox line styling.
    let ns = self.string as NSString
    let fontSize = bodyFontSize
    for (pos, isChecked) in savedCheckboxStates {
      guard pos < self.length, ns.character(at: pos) == 0xFFFC else { continue }
      let attachment = CheckboxAttachment(isChecked: isChecked, fontSize: fontSize)
      addAttributes([.attachment: attachment], range: NSRange(location: pos, length: 1))
      let lineRange = ns.lineRange(for: NSRange(location: pos, length: 0))
      addAttributes(applyMarkdown(MarkdownNode(range: lineRange, type: .checkboxLine)), range: lineRange)
      if isChecked {
        addAttributes(applyMarkdown(MarkdownNode(range: lineRange, type: .checkboxCheckedLine)), range: lineRange)
      }
    }
    // Restore BulletAttachment instances and apply bulletLine styling.
    for pos in savedBulletPositions {
      guard pos < self.length, ns.character(at: pos) == 0xFFFC else { continue }
      let attachment = BulletAttachment(fontSize: fontSize)
      addAttributes([.attachment: attachment], range: NSRange(location: pos, length: 1))
      let bLineRange = ns.lineRange(for: NSRange(location: pos, length: 0))
      addAttributes(applyMarkdown(MarkdownNode(range: bLineRange, type: .bulletLine)), range: bLineRange)
    }

    // Consume pending toggles that were applied in this pass.
    for pos in savedCheckboxStates.keys { pendingToggles.removeValue(forKey: pos) }

    self.edited(.editedAttributes, range: paragraphNSRange, changeInLength: 0)

    // Rebuild checkboxRanges by scanning attachment positions across the full document.
    var newCheckboxRanges: [(range: NSRange, isChecked: Bool)] = []
    backingStore.enumerateAttribute(
      .attachment, in: NSRange(location: 0, length: self.length), options: []
    ) { val, range, _ in
      if let a = val as? CheckboxAttachment { newCheckboxRanges.append((range, a.isChecked)) }
    }
    checkboxRanges = newCheckboxRanges

    // Rebuild linkRanges / linkDestinations by scanning .swiftDownLinkURL across the full document.
    var newLinkRanges: [NSRange] = []
    var newLinkDestinations: [(range: NSRange, url: URL)] = []
    backingStore.enumerateAttribute(
      .swiftDownLinkURL, in: NSRange(location: 0, length: self.length), options: []
    ) { val, range, _ in
      if let u = val as? URL {
        newLinkRanges.append(range)
        newLinkDestinations.append((range, u))
      }
    }
    linkRanges = newLinkRanges
    linkDestinations = newLinkDestinations
  }

  private func mergeInlineStyle(_ attrs: [NSAttributedString.Key: Any], range: NSRange) {
    guard range.location + range.length <= self.length else { return }
    guard let newFont = attrs[.font] as? UniversalFont else {
      addAttributes(attrs, range: range)
      return
    }

    // Apply non-font attributes directly
    var nonFontAttrs = attrs
    nonFontAttrs.removeValue(forKey: .font)
    if !nonFontAttrs.isEmpty {
      addAttributes(nonFontAttrs, range: range)
    }

    // For the font, merge traits into whatever font is already there
    enumerateAttribute(.font, in: range, options: []) { existingValue, subRange, _ in
      let existingFont = existingValue as? UniversalFont ?? newFont
      let existingSize = existingFont.pointSize
      let mergedFont = mergeFontTraits(base: existingFont, from: newFont, size: existingSize)
      addAttributes([.font: mergedFont], range: subRange)
    }
  }

  private func mergeFontTraits(base: UniversalFont, from source: UniversalFont, size: CGFloat) -> UniversalFont {
    #if os(iOS)
    let existingTraits = base.fontDescriptor.symbolicTraits
    let newTraits = source.fontDescriptor.symbolicTraits
    let merged = UIFontDescriptor.SymbolicTraits(rawValue: existingTraits.rawValue | newTraits.rawValue)
    if let descriptor = base.fontDescriptor.withSymbolicTraits(merged) {
      return UIFont(descriptor: descriptor, size: size)
    }
    return base.withSize(size)
    #elseif os(macOS)
    let existingTraits = base.fontDescriptor.symbolicTraits
    let newTraits = source.fontDescriptor.symbolicTraits
    let merged = NSFontDescriptor.SymbolicTraits(rawValue: existingTraits.rawValue | newTraits.rawValue)
    let descriptor = base.fontDescriptor.withSymbolicTraits(merged)
    return NSFont(descriptor: descriptor, size: size) ?? base.withSize(size)
    #endif
  }
}
