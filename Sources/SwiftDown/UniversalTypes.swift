//
//  UniversalTypes.swift
//
//
//  Created by Quentin Eude on 10/03/2021.
//

import Foundation

#if os(iOS)
  import UIKit
  typealias UniversalColor = UIColor
  typealias UniversalFont = UIFont
  typealias UniversalFontDescriptor = UIFontDescriptor
  typealias UniversalTraits = UIFontDescriptor.SymbolicTraits

  extension UIColor {
    static var dimLabel: UIColor { .secondaryLabel }
    static var veryDimLabel: UIColor { .tertiaryLabel }
    static var ultraDimLabel: UIColor { .quaternaryLabel }
  }
#elseif os(macOS)
  import AppKit
  typealias UniversalColor = NSColor
  typealias UniversalFont = NSFont
  typealias UniversalFontDescriptor = NSFontDescriptor
  typealias UniversalTraits = NSFontDescriptor.SymbolicTraits

  extension NSColor {
    static var dimLabel: NSColor { .secondaryLabelColor }
    static var veryDimLabel: NSColor { .tertiaryLabelColor }
    static var ultraDimLabel: NSColor { .quaternaryLabelColor }
  }
#endif
