import AppKit
import SwiftUI
import XCTest
@testable import Sozvon
@testable import SozvonCore

final class TranscriptSpeakerTests: XCTestCase {
    func testColorsAreStableAcrossSpellingAndRecognitionChanges() {
        // Fixed vectors also catch accidental use of Swift's randomized hashValue.
        XCTAssertEqual(TranscriptSpeaker(name: "  аНя ", kind: .confirmed).color, SZ.speakerPalette[10])
        XCTAssertEqual(TranscriptSpeaker(name: "Аня", kind: .automatic, hasSample: true).color, SZ.speakerPalette[10])
        XCTAssertEqual(TranscriptSpeaker(name: "Илья", kind: .confirmed).color, SZ.speakerPalette[5])
        XCTAssertEqual(TranscriptSpeaker(name: "АЛЕ\u{308}НА   Иванова", kind: .confirmed).color,
                       TranscriptSpeaker(name: "Алёна Иванова", kind: .automatic).color)
        XCTAssertEqual(TranscriptSpeaker(name: "Me", kind: .me).color, SZ.speakerMe)
        XCTAssertEqual(TranscriptSpeaker(name: "Собеседник 3", kind: .numbered(3)).color, SZ.speakerPalette[2])
        XCTAssertEqual(TranscriptSpeaker(name: "Speaker 15", kind: .numbered(15)).color, SZ.speakerPalette[2])
    }

    @MainActor
    func testNameContrastOnPlainPlayingAndStarredRows() throws {
        for theme in [NSAppearance.Name.aqua, .darkAqua] {
            let appearance = try XCTUnwrap(NSAppearance(named: theme))
            func resolve(_ color: Color) throws -> NSColor {
                var resolved: NSColor?
                appearance.performAsCurrentDrawingAppearance { resolved = SZ.ns(color).usingColorSpace(.sRGB) }
                return try XCTUnwrap(resolved)
            }
            let background = try resolve(SZ.windowBg)
            func luminance(_ color: NSColor) -> CGFloat {
                func channel(_ ink: CGFloat, _ paper: CGFloat) -> CGFloat {
                    let value = paper + (ink - paper) * color.alphaComponent
                    return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                }
                return 0.2126 * channel(color.redComponent, background.redComponent)
                     + 0.7152 * channel(color.greenComponent, background.greenComponent)
                     + 0.0722 * channel(color.blueComponent, background.blueComponent)
            }
            for row in [background, try resolve(SZ.accentRow), try resolve(SZ.starRow)] {
                let paper = luminance(row)
                for ink in [SZ.speakerMe] + SZ.speakerPalette {
                    let text = luminance(try resolve(ink))
                    let contrast = (max(text, paper) + 0.05) / (min(text, paper) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(theme): \(ink) on \(row)")
                }
            }
        }
    }
}
