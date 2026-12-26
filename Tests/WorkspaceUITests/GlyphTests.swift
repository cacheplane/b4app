import AppKit
import SwiftUI
import Testing

@testable import WorkspaceUI

@Suite struct GlyphTests {
  @Test func everyGlyphIsARealSymbol() {
    for glyph in Glyph.allCases {
      #expect(
        NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil) != nil,
        "\(glyph): \(glyph.symbol)")
    }
  }

  @Test func theRolesAreTheSpecs() {
    #expect(GlyphRole.control.spec(phone: false) == .init(size: 14, weight: .regular, textStyle: .body))
    #expect(GlyphRole.control.spec(phone: true) == .init(size: 18, weight: .regular, textStyle: .body))
    #expect(
      GlyphRole.indicator.spec(phone: false) == .init(size: 10, weight: .semibold, textStyle: .caption2))
    #expect(GlyphRole.indicator.spec(phone: true) == .init(size: 13, weight: .semibold, textStyle: .footnote))
    #expect(
      GlyphRole.controlOnFill(15).spec(phone: false) == .init(size: 15, weight: .semibold, textStyle: .body))
    #expect(GlyphRole.keyCap.spec(phone: false) == .init(size: 10.5, weight: .medium, textStyle: .caption2))
    #expect(GlyphRole.accessory.spec(phone: false).size == ThreadAccessoryMetrics.mac.glyph)
    #expect(GlyphRole.accessory.spec(phone: true).size == ThreadAccessoryMetrics.phone.glyph)
    #expect(GlyphRole.inline.spec(phone: false) == .init(size: nil, weight: nil, textStyle: .body))
    #expect(GlyphRole.fitted(9.6).spec(phone: true) == .init(size: 9.6, weight: .regular, textStyle: .body))
    #expect(GlyphRole.leadColumn == 18)
  }

  /// A size its container gives has the text's growth in it already; growing it again would double it.
  @Test func onlyTheRolesOwnSizesGrow() {
    #expect(GlyphRole.control.growsWithText && GlyphRole.indicator.growsWithText)
    #expect(GlyphRole.accessory.growsWithText && GlyphRole.inline.growsWithText)
    #expect(!GlyphRole.controlOnFill(15).growsWithText && !GlyphRole.fitted(9.6).growsWithText)
    #expect(!GlyphRole.keyCap.growsWithText)
  }

  /// The column is the inline role's alone: every other glyph is as wide as its drawing.
  @Test func anInlineGlyphIsCentredInTheLeadColumn() {
    let inline = NSHostingView(rootView: GlyphImage(.rename, role: .inline).font(.system(size: 13)))
    #expect(inline.fittingSize.width == GlyphRole.leadColumn)
    let indicator = NSHostingView(rootView: GlyphImage(.disclosureClosed, role: .indicator))
    #expect(indicator.fittingSize.width > 0 && indicator.fittingSize.width < GlyphRole.leadColumn)
  }
}
