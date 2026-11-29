@testable import AppleVisionCore
import XCTest

final class OCRTextNormalizerTests: XCTestCase {
    func testPresentationFormsBecomeRegularLetters() {
        // "سلام" stored as presentation forms, plus the lam-alef ligature.
        XCTAssertEqual(OCRTextNormalizer.normalize("\u{FEB3}\u{FEE0}\u{FE8E}\u{FEE1}"), "سلام")
        XCTAssertEqual(OCRTextNormalizer.normalize("\u{FEFB}"), "لا")
    }

    func testWordLigaturesAreKept() {
        XCTAssertEqual(OCRTextNormalizer.normalize("محمد ﷺ"), "محمد ﷺ")
    }

    func testTatweelAndInvisibleMarksAreRemoved() {
        XCTAssertEqual(OCRTextNormalizer.normalize("الـــعربية\u{200F}"), "العربية")
        XCTAssertEqual(OCRTextNormalizer.normalize("\u{FEFF}abc\u{200B}def"), "abcdef")
    }

    func testZeroWidthNonJoinerIsKept() {
        XCTAssertEqual(OCRTextNormalizer.normalize("می\u{200C}خواهم"), "می\u{200C}خواهم")
    }

    func testHarakatAreCanonicallyOrdered() {
        // shadda + fatha and fatha + shadda must normalize to the same string.
        let a = OCRTextNormalizer.normalize("رَبّ\u{0651}\u{064E}")
        let b = OCRTextNormalizer.normalize("رَبّ\u{064E}\u{0651}")
        XCTAssertEqual(a, b)
    }

    func testSpacingIsCollapsedAndPunctuationHugsWords() {
        XCTAssertEqual(OCRTextNormalizer.normalize("Hello   world ."), "Hello world.")
        XCTAssertEqual(OCRTextNormalizer.normalize("قال :"), "قال:")
        XCTAssertEqual(OCRTextNormalizer.normalize("3 . 5"), "3 . 5")
    }

    func testLatinPunctuationBetweenArabicWordsBecomesArabic() {
        XCTAssertEqual(OCRTextNormalizer.normalize("نعم, لا"), "نعم، لا")
        XCTAssertEqual(OCRTextNormalizer.normalize("كيف حالك?"), "كيف حالك؟")
        XCTAssertEqual(OCRTextNormalizer.normalize("أولا; ثانيا"), "أولا؛ ثانيا")
    }

    func testLatinPunctuationInEnglishIsUntouched() {
        XCTAssertEqual(OCRTextNormalizer.normalize("Yes, no? Maybe; ok"), "Yes, no? Maybe; ok")
        XCTAssertEqual(OCRTextNormalizer.normalize("عربي, English"), "عربي, English")
    }

    func testRemovingHarakatWorksAfterNormalizingPresentationForms() {
        // ﹶ (fatha isolated form) on its own would survive removeHarakat before normalization.
        let normalized = OCRTextNormalizer.normalize("\u{FEB3}\u{FE77}")
        XCTAssertEqual(ArabicTextTransformer.removeHarakat(from: normalized), "س")
    }
}

final class EmbeddedPDFTextQualityTests: XCTestCase {
    func testNormalTextIsUsable() {
        XCTAssertTrue(EmbeddedPDFTextQuality.isUsable("بسم الله الرحمن الرحيم\nThe quick brown fox."))
    }

    func testEmptyTextIsNotUsable() {
        XCTAssertFalse(EmbeddedPDFTextQuality.isUsable("   \n "))
    }

    func testReplacementAndPrivateUseCharactersAreNotUsable() {
        XCTAssertFalse(EmbeddedPDFTextQuality.isUsable("\u{FFFD}\u{FFFD}\u{E001}\u{E002} abc"))
    }

    func testLatin1MojibakeIsNotUsable() {
        XCTAssertFalse(EmbeddedPDFTextQuality.isUsable("ÇáÚÑÈíÉ ÇáÝÕÍì ÈÓã Çááå ÇáÑÍãä ÇáÑÍíã"))
    }

    func testFrenchAccentsAreStillUsable() {
        XCTAssertTrue(EmbeddedPDFTextQuality.isUsable("Le café était très éloigné de la gare, hélas."))
    }

    func testNumberHeavyTextIsUsable() {
        XCTAssertTrue(EmbeddedPDFTextQuality.isUsable("1234567890 1234567890 1234567890"))
        XCTAssertTrue(EmbeddedPDFTextQuality.isUsable("رقم ١٢٣٤٥٦٧٨٩٠ ١٢٣٤٥٦٧٨٩٠ ١٢٣٤٥٦٧٨٩٠"))
    }

    func testVisualOrderPresentationFormsAreNotUsable() {
        let text = String(repeating: "\u{FEE1}\u{FE8E}\u{FEE0}\u{FEB3} ", count: 4)
        XCTAssertFalse(EmbeddedPDFTextQuality.isUsable(text))
    }
}

final class OCRLineOrderingTests: XCTestCase {
    private func line(_ text: String, x: Double, y: Double, width: Double = 0.3, height: Double = 0.03) -> OCRLine {
        OCRLine(text: text, boundingBox: OCRBoundingBox(minX: x, minY: y, width: width, height: height))
    }

    func testRowsGoTopToBottom() {
        let ordered = OCRLineOrdering.readingOrder([
            line("second", x: 0.1, y: 0.5),
            line("first", x: 0.1, y: 0.8),
        ])
        XCTAssertEqual(ordered.map(\.text), ["first", "second"])
    }

    func testArabicRowReadsRightToLeft() {
        let ordered = OCRLineOrdering.readingOrder([
            line("يسار", x: 0.05, y: 0.8),
            line("يمين", x: 0.6, y: 0.8),
        ])
        XCTAssertEqual(ordered.map(\.text), ["يمين", "يسار"])
    }

    func testEnglishRowReadsLeftToRight() {
        let ordered = OCRLineOrdering.readingOrder([
            line("right", x: 0.6, y: 0.8),
            line("left", x: 0.05, y: 0.8),
        ])
        XCTAssertEqual(ordered.map(\.text), ["left", "right"])
    }

    func testNumbersOnlyRowFollowsPageDirection() {
        let ordered = OCRLineOrdering.readingOrder([
            line("١", x: 0.05, y: 0.9),
            line("٢", x: 0.6, y: 0.9),
            line("نص عربي طويل", x: 0.1, y: 0.5, width: 0.8),
        ])
        XCTAssertEqual(ordered.map(\.text), ["٢", "١", "نص عربي طويل"])
    }

    func testLinesOfDifferentHeightsOnOneRowStayTogether() {
        let ordered = OCRLineOrdering.readingOrder([
            line("small", x: 0.6, y: 0.805, height: 0.015),
            line("Big", x: 0.05, y: 0.8, height: 0.04),
            line("next", x: 0.05, y: 0.7),
        ])
        XCTAssertEqual(ordered.map(\.text), ["Big", "small", "next"])
    }

    func testLinesWithoutBoxesKeepTheirPlaceAtTheEnd() {
        let ordered = OCRLineOrdering.readingOrder([
            OCRLine(text: "no box"),
            line("b", x: 0.1, y: 0.5),
            line("a", x: 0.1, y: 0.8),
        ])
        XCTAssertEqual(ordered.map(\.text), ["a", "b", "no box"])
    }
}

final class BoundingBoxMappingTests: XCTestCase {
    func testMappingIntoRegion() {
        let region = OCRBoundingBox(minX: 0.2, minY: 0.4, width: 0.5, height: 0.1)
        let mapped = OCRBoundingBox(minX: 0.5, minY: 0.5, width: 0.2, height: 0.5).mapped(into: region)
        XCTAssertEqual(mapped.minX, 0.45, accuracy: 1e-9)
        XCTAssertEqual(mapped.minY, 0.45, accuracy: 1e-9)
        XCTAssertEqual(mapped.width, 0.1, accuracy: 1e-9)
        XCTAssertEqual(mapped.height, 0.05, accuracy: 1e-9)
    }
}
