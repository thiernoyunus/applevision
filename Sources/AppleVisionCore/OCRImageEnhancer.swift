import CoreGraphics
import CoreImage
import Foundation

/// Builds the image used for the second OCR pass on a low-confidence line: a padded crop of
/// the line, upscaled so the text is tall enough for Vision, converted to grayscale with a
/// little extra contrast and sharpening. Faded scans, thin fonts and small harakat read
/// noticeably better this way than in the full-page pass, where the line is a few pixels tall.
struct OCRImageEnhancer {
    struct Crop {
        let image: CGImage
        /// Where the crop sits in the source image, in Vision's normalized coordinates.
        let region: OCRBoundingBox
    }

    /// Height in pixels the line is scaled toward.
    static let targetLineHeight: Double = 64
    static let maximumScale: Double = 4
    static let maximumOutputDimension: Double = 4096

    private let context = CIContext(options: [.cacheIntermediates: false])

    func enhancedCrop(of image: CGImage, line box: OCRBoundingBox) -> Crop? {
        let imageWidth = Double(image.width)
        let imageHeight = Double(image.height)
        let lineHeight = box.height * imageHeight
        guard imageWidth > 0, imageHeight > 0, lineHeight >= 1, box.width > 0 else {
            return nil
        }

        // Generous horizontal padding (line starts/ends are often clipped), little vertical
        // padding so neighboring lines stay out of the crop.
        let horizontalPadding = lineHeight * 0.8
        let verticalPadding = lineHeight * 0.25

        // CGImage cropping uses a top-left origin; Vision boxes use bottom-left.
        let left = max(0, box.minX * imageWidth - horizontalPadding)
        let right = min(imageWidth, (box.minX + box.width) * imageWidth + horizontalPadding)
        let top = max(0, (1 - box.minY - box.height) * imageHeight - verticalPadding)
        let bottom = min(imageHeight, (1 - box.minY) * imageHeight + verticalPadding)
        let pixelRect = CGRect(x: left, y: top, width: right - left, height: bottom - top).integral
        guard pixelRect.width >= 4, pixelRect.height >= 4, let cropped = image.cropping(to: pixelRect) else {
            return nil
        }

        let region = OCRBoundingBox(
            minX: Double(pixelRect.minX) / imageWidth,
            minY: 1 - Double(pixelRect.maxY) / imageHeight,
            width: Double(pixelRect.width) / imageWidth,
            height: Double(pixelRect.height) / imageHeight
        )

        var scale = min(Self.maximumScale, max(1, Self.targetLineHeight / lineHeight))
        let largestSide = Double(max(pixelRect.width, pixelRect.height))
        scale = min(scale, max(1, Self.maximumOutputDimension / largestSide))

        var output = CIImage(cgImage: cropped)
        if scale > 1.01 {
            output = output.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: 1.0,
            ])
        }
        output = output
            .applyingFilter("CIColorControls", parameters: [
                kCIInputSaturationKey: 0.0,
                kCIInputContrastKey: 1.2,
                kCIInputBrightnessKey: 0.0,
            ])
            .applyingFilter("CIUnsharpMask", parameters: [
                kCIInputRadiusKey: 1.0 * scale,
                kCIInputIntensityKey: 0.4,
            ])

        let extent = CGRect(
            x: 0,
            y: 0,
            width: (Double(cropped.width) * scale).rounded(.down),
            height: (Double(cropped.height) * scale).rounded(.down)
        )
        guard let enhanced = context.createCGImage(output, from: extent) else {
            return nil
        }

        return Crop(image: enhanced, region: region)
    }
}

extension OCRBoundingBox {
    /// Maps a box that is normalized to `region` back into the coordinates `region` lives in.
    func mapped(into region: OCRBoundingBox) -> OCRBoundingBox {
        OCRBoundingBox(
            minX: region.minX + minX * region.width,
            minY: region.minY + minY * region.height,
            width: width * region.width,
            height: height * region.height
        )
    }
}
