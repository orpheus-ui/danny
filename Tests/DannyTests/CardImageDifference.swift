import CoreGraphics
import Testing

/// Compare decoded sRGB pixels, independent of PNG compression and the source bitmap format.
struct CardImageDifference {
    let mean: Double
    let peak: Double

    /// Allow rounding across the card, but don't let the background hide a missing control.
    var matches: Bool { mean <= 1 && peak <= 14 }

    init(_ actual: CGImage, _ expected: CGImage) throws {
        let width = actual.width
        let height = actual.height
        try #require(expected.width == width && expected.height == height)
        let lhs = try Self.pixels(actual)
        let rhs = try Self.pixels(expected)
        let tile = 16
        var total = 0
        var worst = 0.0
        for top in stride(from: 0, to: height, by: tile) {
            let bottom = min(top + tile, height)
            for left in stride(from: 0, to: width, by: tile) {
                let right = min(left + tile, width)
                var sum = 0
                for y in top ..< bottom {
                    for x in left ..< right {
                        let offset = (y * width + x) * 4
                        var delta = 0
                        for index in offset ..< offset + 4 {
                            delta = max(delta, abs(Int(lhs[index]) - Int(rhs[index])))
                        }
                        sum += delta
                    }
                }
                total += sum
                worst = max(worst, Double(sum) / Double((bottom - top) * (right - left)))
            }
        }
        mean = Double(total) / Double(width * height)
        peak = worst
    }

    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
