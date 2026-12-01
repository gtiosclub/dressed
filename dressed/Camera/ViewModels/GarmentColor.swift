import CoreGraphics
import Foundation
import ImageIO

/// A garment's dominant colour in CIELAB, so matching can prefer products of the same colour.
/// Mirrors `lab_color` in backend/catalog/cutouts/pack.py, which stores each catalog product's colour.
nonisolated enum GarmentColor {
    typealias Lab = SIMD3<Float>

    /// Median colour of the opaque pixels of a cutout. For an opaque crop (no transparency) only the
    /// central 40% is used, which keeps background and neighbouring garments out of it.
    static func lab(from imageData: Data) -> Lab? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 64,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let hasTransparency = stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] < 128 }
        var samples: [Lab] = []
        for y in 0..<height {
            for x in 0..<width {
                if !hasTransparency {
                    let fx = Double(x) / Double(width), fy = Double(y) / Double(height)
                    guard (0.3...0.7).contains(fx), (0.3...0.7).contains(fy) else { continue }
                }
                let i = (y * width + x) * 4
                let alpha = Float(pixels[i + 3]) / 255
                guard alpha > 0.5 else { continue }
                samples.append(lab(r: Float(pixels[i]) / 255 / alpha, g: Float(pixels[i + 1]) / 255 / alpha,
                                   b: Float(pixels[i + 2]) / 255 / alpha))
            }
        }
        guard !samples.isEmpty else { return nil }
        func median(_ values: [Float]) -> Float { values.sorted()[values.count / 2] }
        return Lab(median(samples.map(\.x)), median(samples.map(\.y)), median(samples.map(\.z)))
    }

    /// 1 for the same colour, falling to 0 at a CIELAB distance of 40 or more.
    static func similarity(_ a: Lab, _ b: Lab) -> Float {
        let d = a - b
        return max(0, 1 - (d * d).sum().squareRoot() / 40)
    }

    static func lab(r: Float, g: Float, b: Float) -> Lab {
        func linear(_ c: Float) -> Float { c > 0.04045 ? pow((min(c, 1) + 0.055) / 1.055, 2.4) : c / 12.92 }
        let (lr, lg, lb) = (linear(r), linear(g), linear(b))
        let x = (0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.95047
        let y = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
        let z = (0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.08883
        func f(_ t: Float) -> Float { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        return Lab(116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z)))
    }
}
