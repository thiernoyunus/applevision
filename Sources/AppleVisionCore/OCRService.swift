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
        var results: [OCRResult] = []
        let totalUnitCount = try totalUnitCount(for: urls)
        var completedUnitCount = 0

        results.reserveCapacity(max(totalUnitCount, urls.count))

        for url in urls {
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
            guard let page = document.page(at: pageIndex) else {
                throw AppleVisionError.unableToRenderPDFPage(url.path, pageIndex + 1)
            }

            let result: OCRResult

            switch options.pdfTextMode {
            case .preferEmbeddedText:
                let extractedPDFText = page.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                // Garbled text layers (broken Arabic font maps are common) are OCRed instead.
                if EmbeddedPDFTextQuality.isUsable(extractedPDFText) {
                    result = OCRResult(
                        sourcePath: url.path,
                        pageNumber: pageIndex + 1,
                        lines: makeTextLines(from: extractedPDFText)
                    )
                } else if let renderedPage = Self.renderPDFPage(page, scale: ocrRenderScale) {
                    result = OCRResult(
                        sourcePath: url.path,
                        pageNumber: pageIndex + 1,
                        lines: try recognizeText(in: renderedPage, orientation: .up)
                    )
                } else {
                    throw AppleVisionError.unableToRenderPDFPage(url.path, pageIndex + 1)
                }
            case .ocrOnly:
                guard let renderedPage = Self.renderPDFPage(page, scale: ocrRenderScale) else {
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
        let request = makeRecognitionRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])

        var lines = (request.results ?? []).compactMap(makeLine(from:))

        // Crops are taken from the unrotated bitmap, so only refine when the boxes match it.
        if options.refinesLowConfidenceLines, orientation == .up {
            lines = refineLowConfidenceLines(lines, in: image)
        }

        return OCRLineOrdering.readingOrder(lines)
    }

    private func makeRecognitionRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest(completionHandler: nil)
        request.recognitionLevel = options.recognitionLevel
        request.usesLanguageCorrection = options.usesLanguageCorrection

        if options.minimumTextHeight > 0 {
            request.minimumTextHeight = options.minimumTextHeight
        }

        let languages = Self.resolveLanguages(options.recognitionLanguages, for: request)
        if languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = languages
        }

        return request
    }

    /// Maps requested codes onto what this OS's recognizer supports ("ar" → "ar-SA") and drops
    /// the ones it can't read, so an unsupported code doesn't make Vision fail or silently fall
    /// back to English-only recognition.
    static func resolveLanguages(_ requested: [String], for request: VNRecognizeTextRequest) -> [String] {
        guard !requested.isEmpty,
              let supported = try? request.supportedRecognitionLanguages(),
              !supported.isEmpty
        else {
            return requested
        }

        var resolved: [String] = []
        for code in requested {
            let lowered = code.lowercased()
            let match = supported.first { $0.lowercased() == lowered }
                ?? supported.first { $0.lowercased().hasPrefix(lowered + "-") }
                ?? supported.first { lowered.hasPrefix($0.lowercased() + "-") }
            if let match, !resolved.contains(match) {
                resolved.append(match)
            }
        }
        return resolved
    }

    private func makeLine(from observation: VNRecognizedTextObservation) -> OCRLine? {
        var candidates: [(candidate: VNRecognizedText, text: String)] = []

        for candidate in observation.topCandidates(3) {
            let text = clean(candidate.string)
            guard !text.isEmpty, !candidates.contains(where: { $0.text == text }) else {
                continue
            }
            candidates.append((candidate, text))
        }

        guard let primary = candidates.first else {
            return nil
        }

        return OCRLine(
            text: primary.text,
            confidence: primary.candidate.confidence,
            boundingBox: OCRBoundingBox(rect: observation.boundingBox),
            candidates: candidates.map { OCRCandidate(text: $0.text, confidence: $0.candidate.confidence) },
            words: extractWords(from: primary.candidate)
        )
    }

    // MARK: - Low-confidence refinement

    /// Caps the extra Vision passes per page so a badly degraded scan can't take minutes.
    private static let maximumRefinementsPerImage = 40

    private func refineLowConfidenceLines(_ lines: [OCRLine], in image: CGImage) -> [OCRLine] {
        let enhancer = OCRImageEnhancer()
        var remaining = Self.maximumRefinementsPerImage

        return lines.map { line in
            guard remaining > 0,
                  let confidence = line.confidence,
                  confidence < options.lowConfidenceThreshold,
                  let box = line.boundingBox
            else {
                return line
            }
            remaining -= 1
            return autoreleasepool {
                (try? refine(line, box: box, confidence: confidence, in: image, enhancer: enhancer)) ?? line
            }
        }
    }

    private func refine(
        _ line: OCRLine,
        box: OCRBoundingBox,
        confidence: Float,
        in image: CGImage,
        enhancer: OCRImageEnhancer
    ) throws -> OCRLine? {
        guard let crop = enhancer.enhancedCrop(of: image, line: box) else {
            return nil
        }

        let request = makeRecognitionRequest()
        try VNImageRequestHandler(cgImage: crop.image, orientation: .up, options: [:]).perform([request])

        // Keep only observations centered on the line itself, not slivers of its neighbors.
        let pieces = OCRLineOrdering.readingOrder(
            (request.results ?? [])
                .filter { (0.2 ... 0.8).contains($0.boundingBox.midY) }
                .compactMap(makeLine(from:))
        )
        guard !pieces.isEmpty else {
            return nil
        }

        let text = pieces.map(\.text).joined(separator: " ")
        let characterCount = pieces.reduce(0) { $0 + $1.text.count }
        let refinedConfidence = pieces.reduce(Float(0)) {
            $0 + ($1.confidence ?? 0) * Float($1.text.count)
        } / Float(max(characterCount, 1))

        // Only take the second reading when it is clearly more confident and didn't lose or
        // invent large parts of the line.
        let lengthRatio = Double(text.count) / Double(max(line.text.count, 1))
        guard refinedConfidence >= confidence + 0.05, (0.6 ... 1.6).contains(lengthRatio) else {
            return nil
        }

        var candidates = pieces.count == 1
            ? pieces[0].candidates
            : [OCRCandidate(text: text, confidence: refinedConfidence)]
        for original in line.candidates where !candidates.contains(where: { $0.text == original.text }) {
            candidates.append(original)
        }

        let words = pieces.flatMap(\.words).map { word in
            OCRWord(text: word.text, confidence: word.confidence, boundingBox: word.boundingBox.mapped(into: crop.region))
        }

        return OCRLine(
            text: text,
            confidence: refinedConfidence,
            boundingBox: line.boundingBox,
            candidates: Array(candidates.prefix(5)),
            words: words
        )
    }

    // MARK: - Text helpers

    private func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return options.normalizesText ? OCRTextNormalizer.normalize(trimmed) : trimmed
    }

    private var ocrRenderScale: CGFloat {
        CGFloat(max(1, options.pdfRenderScale))
    }

    private func makeTextLines(from text: String) -> [OCRLine] {
        text
            .split(whereSeparator: \.isNewline)
            .map { clean(String($0)) }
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

            let trimmed = clean(substring)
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

    /// Largest bitmap side OCR rasterizes to; keeps poster-sized pages from exhausting memory.
    static let maximumRenderedDimension: CGFloat = 8000

    public static func renderPDFPage(_ page: PDFPage, scale requestedScale: CGFloat = 2.0) -> CGImage? {
        let bounds = normalizedPDFPageBounds(for: page)
        guard bounds.width > 0, bounds.height > 0 else {
            return nil
        }

        let scale = max(0.1, min(requestedScale, maximumRenderedDimension / max(bounds.width, bounds.height)))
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

    private func totalUnitCount(for urls: [URL]) throws -> Int {
        var total = 0

        for url in urls {
            if url.pathExtension.lowercased() == "pdf" {
                guard let document = PDFDocument(url: url) else {
                    throw AppleVisionError.unableToLoadPDF(url.path)
                }
                total += max(document.pageCount, 1)
            } else {
                total += 1
            }
        }

        return max(total, 1)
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
