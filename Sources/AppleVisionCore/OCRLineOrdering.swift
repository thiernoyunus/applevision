import Foundation

/// Puts recognized lines in reading order.
///
/// Lines are grouped into rows by vertical overlap, rows go top to bottom, and the pieces of a
/// row go right to left when the row is mostly Arabic/Hebrew (left to right otherwise). The old
/// comparator always went left to right, which reversed table cells and side-by-side fragments
/// on Arabic pages, and it compared midpoints with a fixed threshold, which is not a consistent
/// ordering and could shuffle lines of different heights.
///
/// Bounding boxes are Vision's normalized coordinates (origin bottom-left).
public enum OCRLineOrdering {
    public static func readingOrder(_ lines: [OCRLine]) -> [OCRLine] {
        let boxed = lines.filter { $0.boundingBox != nil }
        let unboxed = lines.filter { $0.boundingBox == nil }
        guard boxed.count > 1 else {
            return lines
        }

        let pageIsRightToLeft = direction(of: boxed.map(\.text)) ?? false

        let byTop = boxed.sorted { lhs, rhs in
            top(of: lhs) > top(of: rhs)
        }

        var rows: [[OCRLine]] = []
        for line in byTop {
            if let anchor = rows.last?.first, sharesRow(line, anchor) {
                rows[rows.count - 1].append(line)
            } else {
                rows.append([line])
            }
        }

        let ordered = rows.flatMap { row -> [OCRLine] in
            guard row.count > 1 else { return row }
            let isRightToLeft = direction(of: row.map(\.text)) ?? pageIsRightToLeft
            return row.sorted { lhs, rhs in
                let left = lhs.boundingBox!, right = rhs.boundingBox!
                return isRightToLeft
                    ? left.minX + left.width > right.minX + right.width
                    : left.minX < right.minX
            }
        }

        return ordered + unboxed
    }

    /// Two lines share a row when they overlap vertically by at least half the shorter one.
    static func sharesRow(_ line: OCRLine, _ anchor: OCRLine) -> Bool {
        guard let a = line.boundingBox, let b = anchor.boundingBox else { return false }
        let overlap = min(a.minY + a.height, b.minY + b.height) - max(a.minY, b.minY)
        let shorter = min(a.height, b.height)
        guard shorter > 0 else { return false }
        return overlap >= shorter * 0.5
    }

    private static func top(of line: OCRLine) -> Double {
        guard let box = line.boundingBox else { return 0 }
        return box.minY + box.height
    }

    /// `true` for right-to-left, `false` for left-to-right, `nil` when there are no letters.
    static func direction(of texts: [String]) -> Bool? {
        var rightToLeft = 0
        var leftToRight = 0
        for text in texts {
            for scalar in text.unicodeScalars where CharacterSet.letters.contains(scalar) {
                switch scalar.value {
                case 0x0590 ... 0x08FF, 0xFB1D ... 0xFDFF, 0xFE70 ... 0xFEFF:
                    rightToLeft += 1
                default:
                    leftToRight += 1
                }
            }
        }
        if rightToLeft == 0, leftToRight == 0 {
            return nil
        }
        return rightToLeft > leftToRight
    }
}
