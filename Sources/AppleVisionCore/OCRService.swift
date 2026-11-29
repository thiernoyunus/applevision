import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Vision

public struct OCRService {
    private let options: OCRRequestOptions

    public init(options: OCRRequestOptions) {
        self.options = options
    }

    public func process(url: URL) throws -> [OCRResult] {
        if url.pathExtension.lowercased() == "pdf" {
            return try processPDF(at: url)
        }

        return [try processImage(at: url)]
    }

    public func process(urls: [URL]) throws -> [OCRResult] {
        try process(urls: urls, progress: nil)
    }

    public func process(urls: [URL], progress: (@Sendable (OCRProgressUpdate) -> Void)?) throws -> [OCRResult] {
        try process(urls: urls, progress: progress, onFailure: nil)
    }

    /// Processes every URL in order.
    ///
    /// When `onFailure` is provided, a file that cannot be read is reported through it and
    /// skipped so the rest of the batch still completes. Without it, the first failure stops
    /// the whole batch (the original behavior the CLI relies on).
    ///
    /// The work checks for task cancellation between pages and throws `CancellationError`
    /// when the surrounding task is cancelled.
    public func process(
        urls: [URL],
        progress: (@Sendable (OCRProgressUpdate) -> Void)?,
        onFailure: ((URL, Error) -> Void)?
    ) throws -> [OCRResult] {
        var results: [OCRResult] = []
        let pageCounts = try pageCounts(for: urls, tolerateFailures: onFailure != nil)
        let totalUnitCount = max(pageCounts.reduce(0, +), 1)
        var completedUnitCount = 0

        results.reserveCapacity(max(totalUnitCount, urls.count))

        for (index, url) in urls.enumerated() {
            try Task.checkCancellation()
            let completedBeforeFile = completedUnitCount

            do {
                try autoreleasepool {
                    if url.pathExtension.lowercased() == "pdf" {
                        results.append(contentsOf: try processPDF(
                            at: url,
                            totalUnitCount: totalUnitCount,
                            completedUnitCount: &completedUnitCount,
                            progress: progress
                        ))
                    } else {
                        let result = try processImage(at: url)
                        results.append(result)
                        completedUnitCount += 1
                        progress?(OCRProgressUpdate(
                            completedUnitCount: completedUnitCount,
                            totalUnitCount: totalUnitCount,
                            sourcePath: url.path,
                            pageNumber: nil
                        ))
                    }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard let onFailure else {
                    throw error
                }
                onFailure(url, error)
                // Keep the progress bar honest: count the skipped file's pages as done.
                completedUnitCount = completedBeforeFile + pageCounts[index]
                progress?(OCRProgressUpdate(
                    completedUnitCount: completedUnitCount,
                    totalUnitCount: totalUnitCount,
                    sourcePath: url.path,
                    pageNumber: nil
                ))
            }
        }

        return results
    }

    private func processImage(at url: URL) throws -> OCRResult {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw AppleVisionError.unableToLoadImage(url.path)
        }

        let orientation = Self.orientation(for: source)
        let lines = try recognizeText(in: cgImage, orientation: orientation)
        return OCRResult(sourcePath: url.path, pageNumber: nil, lines: lines)
    }

    private func processPDF(at url: URL) throws -> [OCRResult] {
        var completedUnitCount = 0
        return try processPDF(
            at: url,
            totalUnitCount: 0,
            completedUnitCount: &completedUnitCount,
            progress: nil
        )
    }

    private func processPDF(
        at url: URL,
        totalUnitCount: Int,
        completedUnitCount: inout Int,
        progress: (@Sendable (OCRProgressUpdate) -> Void)?
    ) throws -> [OCRResult] {
        guard let document = PDFDocument(url: url) else {
            throw AppleVisionError.unableToLoadPDF(url.path)
        }

        var pageResults: [OCRResult] = []

        for pageIndex in 0 ..< document.pageCount {
            try Task.checkCancellation()
            guard let page = document.page(at: pageIndex) else {
                throw AppleVisionError.unableToRenderPDFPage(url.path, pageIndex + 1)
            }

            let result: OCRResult

            switch options.pdfTextMode {
            case .preferEmbeddedText:
                let extractedPDFText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                if !extractedPDFText.isEmpty {
                    result = OCRResult(
                        sourcePath: url.path,
                        pageNumber: pageIndex + 1,
                        lines: Self.makeTextLines(from: extractedPDFText)
                    )
                } else if let renderedPage = Self.renderPDFPage(page) {
                    result = OCRResult(
                        sourcePath: url.path,
                        pageNumber: pageIndex + 1,
                        lines: try recognizeText(in: renderedPage, orientation: .up)
                    )
                } else {
                    throw AppleVisionError.unableToRenderPDFPage(url.path, pageIndex + 1)
                }
            case .ocrOnly:
                guard let renderedPage = Self.renderPDFPage(page) else {
                    throw AppleVisionError.unableToRenderPDFPage(url.path, pageIndex + 1)
                }
                result = OCRResult(
                    sourcePath: url.path,
                    pageNumber: pageIndex + 1,
                    lines: try recognizeText(in: renderedPage, orientation: .up)
                )
            }

            pageResults.append(result)
            completedUnitCount += 1

            if let progress {
                progress(OCRProgressUpdate(
                    completedUnitCount: completedUnitCount,
                    totalUnitCount: totalUnitCount,
                    sourcePath: url.path,
                    pageNumber: pageIndex + 1
                ))
            }
        }

        return pageResults
    }

    private func recognizeText(in image: CGImage, orientation: CGImagePropertyOrientation) throws -> [OCRLine] {
        let request = VNRecognizeTextRequest(completionHandler: nil)
        request.recognitionLevel = options.recognitionLevel
        request.usesLanguageCorrection = options.usesLanguageCorrection

        if !options.recognitionLanguages.isEmpty {
            request.recognitionLanguages = options.recognitionLanguages
        }

        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []

        var lines: [RecognizedLine] = []
        lines.reserveCapacity(observations.count)

        for observation in observations {
            var recognizedCandidates: [VNRecognizedText] = []

            for candidate in observation.topCandidates(3) {
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    continue
                }

                guard !recognizedCandidates.contains(where: {
                    $0.string.trimmingCharacters(in: .whitespacesAndNewlines) == text
                }) else {
                    continue
                }

                recognizedCandidates.append(candidate)
            }

            guard let primaryCandidate = recognizedCandidates.first else {
                continue
            }

            let candidates = recognizedCandidates.map { candidate in
                OCRCandidate(
                    text: candidate.string.trimmingCharacters(in: .whitespacesAndNewlines),
                    confidence: candidate.confidence
                )
            }

            lines.append(RecognizedLine(
                line: OCRLine(
                    text: primaryCandidate.string.trimmingCharacters(in: .whitespacesAndNewlines),
                    confidence: primaryCandidate.confidence,
                    boundingBox: OCRBoundingBox(rect: observation.boundingBox),
                    candidates: candidates,
                    words: extractWords(from: primaryCandidate)
                ),
                boundingBox: observation.boundingBox
            ))
        }

        return lines.sorted(by: RecognizedLine.isBefore).map { $0.line }
    }

    private static func makeTextLines(from text: String) -> [OCRLine] {
        text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { OCRLine(text: $0) }
    }

    private func extractWords(from candidate: VNRecognizedText) -> [OCRWord] {
        let text = candidate.string
        let fullRange = text.startIndex ..< text.endIndex
        var words: [OCRWord] = []

        text.enumerateSubstrings(in: fullRange, options: [.byWords, .localized]) { substring, substringRange, _, _ in
            guard let substring else {
                return
            }

            let trimmed = substring.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return
            }

            guard let boundingBox = try? candidate.boundingBox(for: substringRange) else {
                return
            }

            words.append(OCRWord(
                text: trimmed,
                confidence: candidate.confidence,
                boundingBox: OCRBoundingBox(rect: boundingBox.boundingBox)
            ))
        }

        return words
    }

    private static func orientation(for source: CGImageSource) -> CGImagePropertyOrientation {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawOrientation = properties[kCGImagePropertyOrientation]
        else {
            return .up
        }

        if let orientationNumber = rawOrientation as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: orientationNumber) {
            return orientation
        }

        if let orientationNumber = rawOrientation as? NSNumber,
           let orientation = CGImagePropertyOrientation(rawValue: orientationNumber.uint32Value) {
            return orientation
        }

        return .up
    }

    public static func renderPDFPage(_ page: PDFPage) -> CGImage? {
        let bounds = normalizedPDFPageBounds(for: page)
        guard bounds.width > 0, bounds.height > 0 else {
            return nil
        }

        let scale: CGFloat = 2.0
        let width = Int(bounds.width * scale)
        let height = Int(bounds.height * scale)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        context.interpolationQuality = .high
        context.setFillColor(gray: 1.0, alpha: 1.0)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1.0, y: -1.0)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        page.draw(with: preferredPDFDisplayBox(for: page), to: context)

        return context.makeImage()
    }
    public static func preferredPDFDisplayBox(for page: PDFPage) -> PDFDisplayBox {
        let cropBounds = page.bounds(for: .cropBox)
        if cropBounds.width > 0, cropBounds.height > 0 {
            return .cropBox
        }
        return .mediaBox
    }

    public static func normalizedPDFPageBounds(for page: PDFPage) -> CGRect {
        page.bounds(for: preferredPDFDisplayBox(for: page)).standardized.integral
    }

    private func pageCounts(for urls: [URL], tolerateFailures: Bool) throws -> [Int] {
        try urls.map { url in
            guard url.pathExtension.lowercased() == "pdf" else {
                return 1
            }
            guard let document = PDFDocument(url: url) else {
                if tolerateFailures {
                    return 1
                }
                throw AppleVisionError.unableToLoadPDF(url.path)
            }
            return max(document.pageCount, 1)
        }
    }
}

struct RecognizedLine {
    let line: OCRLine
    let boundingBox: CGRect

    static func isBefore(_ lhs: RecognizedLine, _ rhs: RecognizedLine) -> Bool {
        let verticalDelta = abs(lhs.boundingBox.midY - rhs.boundingBox.midY)

        if verticalDelta > 0.02 {
            return lhs.boundingBox.midY > rhs.boundingBox.midY
        }

        return lhs.boundingBox.minX < rhs.boundingBox.minX
    }
}

private extension OCRBoundingBox {
    init(rect: CGRect) {
        self.init(
            minX: rect.minX,
            minY: rect.minY,
            width: rect.width,
            height: rect.height
        )
    }
}
