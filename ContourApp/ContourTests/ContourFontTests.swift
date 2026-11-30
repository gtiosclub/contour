//
//  ContourFontTests.swift
//  ContourTests
//
//  The app's typeface: bundled, registered at launch, a real weight axis, and
//  the system font's sizes under Dynamic Type.
//

import CoreText
import SwiftUI
import Testing
import UIKit
@testable import ContourApp

@Suite("Contour font")
struct ContourFontTests {
    private func resolve(_ font: Font, at size: DynamicTypeSize = .large) -> Font.Resolved {
        var environment = EnvironmentValues()
        environment.dynamicTypeSize = size
        return font.resolve(in: environment.fontResolutionContext)
    }

    @Test func fontIsBundledWithItsLicence() {
        #expect(Bundle.main.url(forResource: "AtkinsonHyperlegibleNext-Variable", withExtension: "ttf") != nil)
        #expect(Bundle.main.url(forResource: "OFL", withExtension: "txt") != nil)
    }

    @Test func fontRegisters() {
        #expect(ContourFont.isAvailable)
        #expect(UIFont(name: ContourFont.name, size: 17)?.familyName == "Atkinson Hyperlegible Next")
    }

    @Test func regularAndBoldAreDifferentFonts() {
        let regular = resolve(.contour(.body)).ctFont
        let bold = resolve(.contour(.body, weight: .bold)).ctFont
        #expect(CTFontCopyFamilyName(regular) as String == "Atkinson Hyperlegible Next")
        #expect(CTFontCopyFamilyName(bold) as String == "Atkinson Hyperlegible Next")
        #expect(CTFontCopyPostScriptName(regular) != CTFontCopyPostScriptName(bold))
        let weightAxis = NSNumber(value: 0x7767_6874) // "wght"
        #expect((CTFontCopyVariation(bold) as? [NSNumber: NSNumber])?[weightAxis] == 700)
    }

    /// Custom fonts scale on UIFontMetrics' curve, which isn't the system font's
    /// own: body is 48 points at the largest size, where the system's is 53.
    @Test func sizesStartAtTheSystemFontsAndScaleWithDynamicType() {
        let styles: [Font.TextStyle] = [.largeTitle, .title, .title2, .title3, .headline, .body,
                                        .callout, .subheadline, .footnote, .caption, .caption2]
        for style in styles {
            let normal = resolve(.contour(style)).pointSize
            let system = resolve(.system(style)).pointSize
            #expect(abs(normal - system) < 0.5, "\(style): \(normal) against the system's \(system)")
            let largest = resolve(.contour(style), at: .accessibility5).pointSize
            #expect(largest > normal * 1.5, "\(style): \(largest) at the largest size, \(normal) normally")
        }
    }

    @Test func titlesUseIosevkaCharon() {
        #expect(ContourFont.titleName(bold: false) == "IosevkaCharon-Regular")
        #expect(ContourFont.titleName(bold: true) == "IosevkaCharon-Bold")
        #expect(CTFontCopyFamilyName(resolve(.contour(.title2, weight: .bold)).ctFont) as String == "Iosevka Charon")
        #expect(CTFontCopyFamilyName(resolve(.contour(.headline, weight: .semibold)).ctFont) as String == "Atkinson Hyperlegible Next")
    }
}
