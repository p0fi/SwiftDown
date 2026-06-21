//
//  Theme.swift
//
//
//  Created by Quentin Eude on 10/03/2021.
//

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

public struct Theme: @unchecked Sendable {
  // MARK: - BuildIn
  public enum BuiltIn: String {
    case defaultDark = "default-dark"
    case defaultLight = "default-light"

    public func theme() -> Theme {
      return Theme(self.rawValue)
    }
  }

  var backgroundColor: UniversalColor = UniversalColor.clear
  var tintColor: UniversalColor = UniversalColor.blue
  var cursorColor: UniversalColor = UniversalColor.blue
  var styles: [MarkdownNode.MarkdownType: Style] = [:]

  public init(_ name: String) {
    self.init()
    let bundle = Bundle.swiftDown

    guard let path = bundle.path(forResource: name, ofType: "json", inDirectory: "Themes") ?? bundle.path(forResource: "Themes/\(name)", ofType: "json") else {
      print("[SwiftDown] Unable to load your theme file.")
      assertionFailure()
      return
    }

    self.init(themePath: path)
  }

  public init(themePath: String) {
    self.init()
    if let data = convertFile(themePath) {
      configure(data)
    }
  }

  public init() {
    MarkdownNode.MarkdownType.allCases.forEach { type in
      styles[type] = Style()
    }
  }

  /// A theme built from system-adaptive colors and fonts — works in both light and dark mode
  /// without loading a JSON theme file.
  public static func systemAdaptive() -> Theme {
    var t = Theme()
    t.backgroundColor = .clear

    #if os(iOS)
    let base: CGFloat = UIFont.labelFontSize
    let label: UIColor = .label
    let secondary: UIColor = .secondaryLabel
    let body   = UIFont.systemFont(ofSize: base)
    let bold   = UIFont.boldSystemFont(ofSize: base)
    let italic = UIFont.italicSystemFont(ofSize: base)
    let mono   = UIFont.monospacedSystemFont(ofSize: base, weight: .regular)
    t.tintColor    = .label
    t.cursorColor  = .systemBlue
    let codeBackground: UIColor = .systemGray6
    #else
    let base: CGFloat = NSFont.systemFontSize
    let label: NSColor = .labelColor
    let secondary: NSColor = .secondaryLabelColor
    let body  = NSFont.systemFont(ofSize: base)
    let bold  = NSFont.boldSystemFont(ofSize: base)
    let iDesc = NSFont.systemFont(ofSize: base).fontDescriptor.withSymbolicTraits(.italic)
    let italic = NSFont(descriptor: iDesc, size: base) ?? NSFont.systemFont(ofSize: base)
    let mono  = NSFont.monospacedSystemFont(ofSize: base, weight: .regular)
    t.tintColor   = .labelColor
    t.cursorColor = .controlAccentColor
    let codeBackground = NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        ? NSColor(white: 1.0, alpha: 0.10)
        : NSColor(white: 0.0, alpha: 0.07)
    }
    #endif

    t.styles[.body]      = Style(attributes: [.foregroundColor: label, .font: body])
    t.styles[.bold]      = Style(attributes: [.font: bold])
    t.styles[.italic]    = Style(attributes: [.font: italic])
    t.styles[.code]      = Style(attributes: [.font: mono, .foregroundColor: label, .codeBackground: codeBackground])
    t.styles[.codeBlock] = Style(attributes: [.font: mono, .foregroundColor: secondary, .codeBlockBackground: codeBackground])
    t.styles[.quote]     = Style(attributes: [.foregroundColor: secondary])
    t.styles[.list]      = Style(attributes: [.foregroundColor: label])
    #if os(iOS)
    let linkColor: UIColor = .link
    #else
    let linkColor: NSColor = .controlAccentColor
    #endif
    t.styles[.link]      = Style(attributes: [.foregroundColor: linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue])

    let h: [(MarkdownNode.MarkdownType, CGFloat)] = [
      (.header1, base * 1.7), (.header2, base * 1.4), (.header3, base * 1.2),
      (.header4, base * 1.1), (.header5, base), (.header6, base),
    ]
    for (type, size) in h {
      #if os(iOS)
      t.styles[type] = Style(attributes: [.font: UIFont.boldSystemFont(ofSize: size), .foregroundColor: label])
      #else
      t.styles[type] = Style(attributes: [.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: label])
      #endif
    }

    return t
  }

  mutating func configure(_ data: [String: AnyObject]) {
    data.forEach { key, value in
      switch ConfigProperty.from(rawValue: key) {
      case .editor:
        if let editorStyles = value as? [String: String] {
          configureEditor(editorStyles)
        }
      case .styles:
        if let styles = value as? [String: AnyObject] {
          configureStyles(styles)
        }
      case .unknown:
        break
      }
    }
  }

  mutating private func configureStyles(_ attributes: [String: AnyObject]) {
    attributes.forEach { key, value in
      if let value = value as? [String: AnyObject],
        let style = configureStyle(value as [String: AnyObject]),
        let mdType = MarkdownNode.MarkdownType.from(string: key) {
        styles[mdType] = Style(attributes: style)
      }
    }
  }

  mutating private func configureStyle(_ attributes: [String: AnyObject]) -> [NSAttributedString
    .Key: Any]? {
    var stringAttributes: [NSAttributedString.Key: Any] = [:]
    var fontSize: CGFloat = 15
    var font: UniversalFont? = UniversalFont.systemFont(ofSize: fontSize)
    var fontTraits = ""
    attributes.forEach { key, value in
      switch StyleConfigProperty.from(rawValue: key) {
      case .color:
        if let color = value as? String {
          stringAttributes[NSAttributedString.Key.foregroundColor] = UniversalColor(
            hexString: color)
        }
      case .font:
        if let fontName = value as? String, fontName != "System" {
          font = UniversalFont(name: fontName, size: fontSize) ?? font
        }
      case .size:
        if let size = value as? CGFloat {
          fontSize = size
        }
      case .traits:
        if let traits = value as? String {
          fontTraits = traits
        }
      case .unknown:
        break
      }
    }
    font = font?.with(traits: fontTraits, size: fontSize)
    stringAttributes[NSAttributedString.Key.font] = font
    return stringAttributes
  }

  mutating private func configureEditor(_ attributes: [String: String]) {
    attributes.forEach { key, value in
      switch EditorConfigProperty.from(rawValue: key) {
      case .backgroundColor:
        backgroundColor = UniversalColor(hexString: value)
      case .tintColor:
        tintColor = UniversalColor(hexString: value)
      case .cursorColor:
        cursorColor = UniversalColor(hexString: value)
      case .unknown:
        break
      }
    }
  }

  private func convertFile(_ path: String) -> [String: AnyObject]? {
    do {
      let json = try String(contentsOf: URL(fileURLWithPath: path), encoding: .utf8)
      if let data = json.data(using: .utf8) {
        do {
          return try JSONSerialization.jsonObject(with: data, options: []) as? [String: AnyObject]
        } catch let error as NSError {
          print(error)
        }
      }
    } catch let error as NSError {
      print(error)
    }

    return nil
  }

  // MARK: - Static methods
  static func applyMarkdown(markdown: MarkdownNode, with theme: Theme) -> [NSAttributedString.Key:
    Any] {
    switch markdown.type {
    case .linkSyntax:
      // expansion = log(scale factor); -10 → ~0.000045× normal glyph advance (sub-pixel gap)
      return [.foregroundColor: UniversalColor.clear, .expansion: -10.0, .underlineStyle: 0]
    case .syntaxMarker:
      return [.foregroundColor: UniversalColor.veryDimLabel]
    case .checkboxCheckedLine:
      return [
        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        .foregroundColor: UniversalColor.veryDimLabel
      ]
    case .checkboxLine:
      // Enlarge line height so the bigger SF symbol has room to render without clipping.
      // minimumLineHeight adds extra space at the BOTTOM of the line (in NSTextView's flipped
      // coordinate system) so the glyphs sit near the top of the enlarged box.
      // To centre them, compute the offset that places the cap-height midpoint at the line midpoint:
      //   offset = -(h/2 − ascender + capHeight/2)
      // Both UIFont and NSFont expose ascender and capHeight directly.
      let ps = NSMutableParagraphStyle()
      #if os(iOS)
      let bodyFont = theme.styles[.body]?.attributes[.font] as? UIFont
      let fontSize = bodyFont?.pointSize ?? UIFont.labelFontSize
      #else
      let bodyFont = theme.styles[.body]?.attributes[.font] as? NSFont
      let fontSize = bodyFont?.pointSize ?? NSFont.systemFontSize
      #endif
      let ascender  = bodyFont?.ascender  ?? fontSize * 0.80
      let capHeight = bodyFont?.capHeight ?? fontSize * 0.72
      let h = fontSize * 1.9
      ps.minimumLineHeight = h
      ps.maximumLineHeight = h
      let offset = 6
      return [.paragraphStyle: ps, .baselineOffset: offset]
    case .bulletLine:
      // Line height is driven by BulletAttachment.bounds.height — no paragraph style needed.
      return [:]
    default:
      guard let attributes = theme.styles[markdown.type]?.attributes else { return [:] }
      return attributes
    }
  }

  static func applyBody(with theme: Theme) -> [NSAttributedString.Key: Any] {
    guard let attributes = theme.styles[MarkdownNode.MarkdownType.body]?.attributes else {
      return [:]
    }
    return attributes
  }
}
