import Foundation

/// Light, meaning-preserving cleanup applied to OCR output and to text extracted from PDFs.
///
/// Every rule here only changes how text is encoded or spaced, never which letters it holds,
/// so it is safe to run on every line:
/// - Arabic presentation forms (what many PDFs store) become regular letters, so the text
///   is searchable and harakat removal works. Word ligatures such as ﷺ are kept as-is.
/// - Tatweel/kashida (ـ), zero-width spaces, BOMs and invisible bidi controls are removed.
/// - Harakat are put in canonical order (NFC), so identical words compare equal.
/// - Runs of spaces collapse, and spaces Vision inserts before punctuation are dropped.
/// - Latin `,` `;` `?` between Arabic words become `،` `؛` `؟`.
public enum OCRTextNormalizer {
    public static func normalize(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for original in text.unicodeScalars {
            // Some presentation forms decompose to tatweel + mark, so filter after expanding.
            let expanded = isDecomposablePresentationForm(original)
                ? Array(String(original).precomposedStringWithCompatibilityMapping.unicodeScalars)
                : [original]

            for scalar in expanded where !isRemovable(scalar) {
                if scalar == "\t" || scalar == "\u{00A0}" {
                    scalars.append(" ")
                } else {
                    scalars.append(scalar)
                }
            }
        }

        let canonical = String(scalars).precomposedStringWithCanonicalMapping
        return fixSpacingAndPunctuation(Array(canonical))
    }

    // MARK: - Scalar rules

    private static func isRemovable(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0640, // tatweel
             0x200B, // zero-width space
             0x200E, 0x200F, // LRM, RLM
             0x202A ... 0x202E, // embeddings / overrides
             0x2066 ... 0x2069, // isolates
             0xFEFF: // BOM / ZWNBSP
            return true
        default:
            return false
        }
    }

    /// Arabic Presentation Forms-A (minus the word ligatures at U+FDF0…) and Forms-B.
    private static func isDecomposablePresentationForm(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xFB50 ... 0xFDCF, 0xFE70 ... 0xFEFC:
            return true
        default:
            return false
        }
    }

    // MARK: - Spacing and punctuation

    private static let punctuationThatHugsPreviousWord: Set<Character> = [
        ".", ",", "،", "؛", "؟", "!", "?", ":", ";",
    ]

    private static func fixSpacingAndPunctuation(_ characters: [Character]) -> String {
        // Collapse whitespace runs (newlines are line boundaries and are kept).
        var collapsed: [Character] = []
        collapsed.reserveCapacity(characters.count)
        for character in characters {
            if character == " ", collapsed.last == " " {
                continue
            }
            collapsed.append(character)
        }

        var output: [Character] = []
        output.reserveCapacity(collapsed.count)

        for index in collapsed.indices {
            var character = collapsed[index]
            let previous = previousNonSpace(in: collapsed, before: index)
            let next = nextNonSpace(in: collapsed, after: index)

            // Drop a single space Vision puts between a word and its punctuation ("كلمة ،").
            if character == " ",
               let following = collapsed[safe: index + 1],
               punctuationThatHugsPreviousWord.contains(following),
               let preceding = collapsed[safe: index - 1],
               preceding.isLetter || isArabicMark(preceding) {
                continue
            }

            if previous.map(isArabicLetter) == true {
                switch character {
                case ",":
                    if next.map(isArabicLetter) ?? true { character = "،" }
                case ";":
                    if next.map(isArabicLetter) ?? true { character = "؛" }
                case "?":
                    character = "؟"
                default:
                    break
                }
            }

            output.append(character)
        }

        return String(output)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
    }

    private static func previousNonSpace(in characters: [Character], before index: Int) -> Character? {
        var cursor = index - 1
        while cursor >= 0 {
            if characters[cursor] != " " { return characters[cursor] }
            cursor -= 1
        }
        return nil
    }

    private static func nextNonSpace(in characters: [Character], after index: Int) -> Character? {
        var cursor = index + 1
        while cursor < characters.count {
            if characters[cursor] != " " { return characters[cursor] }
            cursor += 1
        }
        return nil
    }

    static func isArabicLetter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return isArabicLetterScalar(scalar)
    }

    static func isArabicLetterScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0620 ... 0x063F, 0x0641 ... 0x064A, 0x066E ... 0x066F, 0x0671 ... 0x06D3,
             0x06D5, 0x06FA ... 0x06FC, 0x0750 ... 0x077F, 0x08A0 ... 0x08C9:
            return true
        default:
            return false
        }
    }

    private static func isArabicMark(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        return (0x064B ... 0x065F).contains(scalar.value) || scalar.value == 0x0670
    }
}

/// Decides whether text that a PDF page already carries can be trusted, or whether the
/// page should be OCRed instead.
public enum EmbeddedPDFTextQuality {
    /// Returns `false` for text that is empty or that looks like a broken font mapping:
    /// replacement or private-use characters, Latin-1 mojibake of Arabic (e.g. "ÇáÚÑÈíÉ"),
    /// mostly symbols, or Arabic stored as presentation forms in visual order (which comes
    /// out of `PDFPage.string` reversed and unjoined).
    public static func isUsable(_ text: String) -> Bool {
        let scalars = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        guard !scalars.isEmpty else {
            return false
        }

        var broken = 0
        var letters = 0
        var latin1Letters = 0
        var arabicLetters = 0
        var presentationForms = 0

        for scalar in scalars {
            let value = scalar.value
            if value == 0xFFFD || (0xE000 ... 0xF8FF).contains(value) || value < 0x20 {
                broken += 1
            }
            if CharacterSet.decimalDigits.contains(scalar) {
                letters += 1 // digits are real content too (tables, statements, page numbers)
            } else if CharacterSet.letters.contains(scalar) {
                letters += 1
                if (0x00C0 ... 0x00FF).contains(value) {
                    latin1Letters += 1
                }
            }
            if OCRTextNormalizer.isArabicLetterScalar(scalar) {
                arabicLetters += 1
            } else if (0xFB50 ... 0xFDFF).contains(value) || (0xFE70 ... 0xFEFC).contains(value) {
                presentationForms += 1
            }
        }

        let total = Double(scalars.count)

        if Double(broken) / total > 0.05 {
            return false
        }

        if scalars.count >= 20, Double(letters) / total < 0.3 { // mostly symbols
            return false
        }

        if letters >= 20, Double(latin1Letters) / Double(letters) > 0.3 {
            return false
        }

        let arabicTotal = arabicLetters + presentationForms
        if arabicTotal >= 10, Double(presentationForms) / Double(arabicTotal) > 0.3 {
            return false
        }

        return true
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
