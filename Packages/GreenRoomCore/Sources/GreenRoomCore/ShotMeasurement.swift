import Foundation

/// How one camera frame looks, in numbers: how bright, how bright the face is, and which way
/// the color leans. Measured on the Mac from a frame that's read and dropped.
public struct ShotMeasurement: Codable, Sendable, Equatable {
    /// Average brightness of the whole frame, 0 to 1.
    public var brightness: Double
    /// Average brightness inside the largest face, if there is one.
    public var faceBrightness: Double?
    public var faceCount: Int
    /// Average color of the largest face, or of the whole frame when there's no face.
    public var color: PictureColor
    public var cast: ColorCast
    /// The line Green Room shows under the preview, like "You're backlit". Nil when all is well.
    public var advice: String?

    /// Values are rounded to three places, which is finer than a camera's noise.
    public init(brightness: Double, faceBrightness: Double?, faceCount: Int, color: PictureColor, advice: String?) {
        self.brightness = Self.rounded(brightness)
        self.faceBrightness = faceBrightness.map(Self.rounded)
        self.faceCount = faceCount
        self.color = PictureColor(
            red: Self.rounded(color.red), green: Self.rounded(color.green), blue: Self.rounded(color.blue)
        )
        // Skin is never gray, so a face is judged against skin and an empty frame against gray.
        cast = ColorCast.estimate(color, isSkin: faceCount > 0 && faceBrightness != nil)
        self.advice = advice
    }

    static func rounded(_ value: Double) -> Double {
        (value * 1000).rounded() / 1000
    }

    /// What `greenroom shot` prints, a line for each thing measured.
    public var lines: [String] {
        var lines = ["Picture: \(Self.percent(brightness)) bright"]
        if let faceBrightness, faceCount > 0 {
            let others = faceCount > 1 ? " (the largest of \(faceCount))" : ""
            lines.append("Face: \(Self.percent(faceBrightness)) bright\(others)")
        } else {
            lines.append("Face: none found")
        }
        lines.append("Color: \(cast.kind.rawValue)")
        if let advice { lines.append(advice) }
        return lines
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

/// How a camera turns color into brightness and two color differences. HD cameras use Rec. 709;
/// older and smaller formats use Rec. 601.
public enum YCbCrMatrix: Sendable, Equatable {
    case rec601, rec709

    var redWeight: Double { self == .rec601 ? 0.299 : 0.2126 }
    var blueWeight: Double { self == .rec601 ? 0.114 : 0.0722 }
}

/// Red, green, and blue from 0 to 1, as the camera encodes them (not linear light).
public struct PictureColor: Codable, Sendable, Equatable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// From average luma and chroma, each 0 to 1 with chroma centered on 0.5. The conversion is
    /// a matrix, so converting the averages gives the average color without converting every pixel.
    public init(luma: Double, chromaBlue: Double, chromaRed: Double, matrix: YCbCrMatrix) {
        let greenWeight = 1 - matrix.redWeight - matrix.blueWeight
        let red = luma + 2 * (1 - matrix.redWeight) * (chromaRed - 0.5)
        let blue = luma + 2 * (1 - matrix.blueWeight) * (chromaBlue - 0.5)
        let green = (luma - matrix.redWeight * red - matrix.blueWeight * blue) / greenWeight
        self.init(red: Self.unit(red), green: Self.unit(green), blue: Self.unit(blue))
    }

    /// Rec. 709 brightness of this color.
    public var luma: Double {
        0.2126 * red + 0.7152 * green + 0.0722 * blue
    }

    static func unit(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}

/// Which way the color leans. A light that's too warm or too cool for the camera's white
/// balance shows as warm or cool; green and magenta come from the camera or from cheap bulbs.
public struct ColorCast: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case neutral, warm, cool, green, magenta
    }

    public var kind: Kind
    /// Red against blue, in stops, compared with what's expected. Above zero is warmer.
    public var warmth: Double
    /// Green against red and blue, in stops. Above zero is greener, below is more magenta.
    public var tint: Double

    public init(kind: Kind, warmth: Double, tint: Double) {
        self.kind = kind
        self.warmth = warmth
        self.tint = tint
    }

    /// Well-balanced skin of any tone has about 1.6 times as much red as blue, and a little
    /// less green than the two would average (measured from the ColorChecker's two skin
    /// patches, which sit at 1.5 and 1.7). Gray has equal parts.
    static let skinWarmth = 0.68
    static let skinTint = -0.09
    /// Inside these it's called neutral. Skin tones and wall colors differ by about this much.
    static let warmthBand = 0.25
    static let tintBand = 0.15

    public static func estimate(_ color: PictureColor, isSkin: Bool) -> ColorCast {
        // Too dark to tell: a few levels of noise would decide the answer.
        guard max(color.red, color.green, color.blue) >= 0.06 else {
            return ColorCast(kind: .neutral, warmth: 0, tint: 0)
        }
        let red = max(color.red, 0.02), green = max(color.green, 0.02), blue = max(color.blue, 0.02)
        let warmth = log2(red / blue) - (isSkin ? skinWarmth : 0)
        let tint = log2(green / (red * blue).squareRoot()) - (isSkin ? skinTint : 0)
        let kind: Kind
        if abs(warmth) <= warmthBand, abs(tint) <= tintBand {
            kind = .neutral
        } else if abs(warmth) / warmthBand >= abs(tint) / tintBand {
            kind = warmth > 0 ? .warm : .cool
        } else {
            kind = tint > 0 ? .green : .magenta
        }
        return ColorCast(kind: kind, warmth: ShotMeasurement.rounded(warmth), tint: ShotMeasurement.rounded(tint))
    }
}

/// One plane of a frame in memory: luma, interleaved chroma, or packed color.
public struct PixelPlane {
    let bytes: UnsafePointer<UInt8>
    let width: Int
    let height: Int
    let rowBytes: Int
    /// Bytes for each pixel: 1 for luma, 2 for Cb and Cr side by side, 4 for BGRA or RGBA.
    let pixelBytes: Int

    public init(bytes: UnsafePointer<UInt8>, width: Int, height: Int, rowBytes: Int, pixelBytes: Int = 1) {
        self.bytes = bytes
        self.width = width
        self.height = height
        self.rowBytes = rowBytes
        self.pixelBytes = pixelBytes
    }

    /// Average of each byte of the pixel, 0 to 255, sampled on a grid. `rect` is normalized
    /// with its origin at the bottom left, as Vision reports faces. Nil when nothing was sampled.
    public func averages(in rect: CGRect?, step: Int) -> [Double]? {
        let area = rect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let minX = Int(area.minX * Double(width)), maxX = Int(area.maxX * Double(width))
        let minY = Int((1 - area.maxY) * Double(height)), maxY = Int((1 - area.minY) * Double(height))
        var totals = [Int](repeating: 0, count: pixelBytes)
        var samples = 0
        for row in stride(from: max(minY, 0), to: min(maxY, height), by: max(step, 1)) {
            for column in stride(from: max(minX, 0), to: min(maxX, width), by: max(step, 1)) {
                let pixel = row * rowBytes + column * pixelBytes
                for channel in 0..<pixelBytes { totals[channel] += Int(bytes[pixel + channel]) }
                samples += 1
            }
        }
        return samples > 0 ? totals.map { Double($0) / Double(samples) } : nil
    }
}

/// A frame the measurement can read: the camera's two-plane YCbCr, or packed color.
public enum FramePixels {
    /// `fullRange` is false for video range, where black is 16 and white is 235.
    case biPlanar(luma: PixelPlane, chroma: PixelPlane, fullRange: Bool, matrix: YCbCrMatrix)
    /// Four bytes a pixel. `redFirst` is true for RGBA and false for BGRA.
    case packed(PixelPlane, redFirst: Bool)

    /// Every eighth pixel each way is plenty for an average. Chroma is half size already.
    static let lumaStep = 8

    /// Average brightness, 0 to 1. Half when the area is empty, so nothing reads as dark.
    public func brightness(in rect: CGRect?) -> Double {
        switch self {
        case .biPlanar(let luma, _, let fullRange, _):
            guard let average = luma.averages(in: rect, step: Self.lumaStep)?.first else { return 0.5 }
            return fullRange ? average / 255 : PictureColor.unit((average - 16) / 219)
        case .packed:
            return color(in: rect)?.luma ?? 0.5
        }
    }

    /// Average color. Nil when the area is empty.
    public func color(in rect: CGRect?) -> PictureColor? {
        switch self {
        case .biPlanar(let luma, let chroma, let fullRange, let matrix):
            guard let level = luma.averages(in: rect, step: Self.lumaStep)?.first,
                  let color = chroma.averages(in: rect, step: Self.lumaStep / 2), color.count == 2 else { return nil }
            // No color is 128 in both ranges, not the 127.5 that sits halfway.
            if fullRange {
                return PictureColor(
                    luma: level / 255, chromaBlue: (color[0] - 128) / 255 + 0.5,
                    chromaRed: (color[1] - 128) / 255 + 0.5, matrix: matrix
                )
            }
            return PictureColor(
                luma: (level - 16) / 219, chromaBlue: (color[0] - 128) / 224 + 0.5,
                chromaRed: (color[1] - 128) / 224 + 0.5, matrix: matrix
            )
        case .packed(let plane, let redFirst):
            guard let color = plane.averages(in: rect, step: Self.lumaStep), color.count >= 3 else { return nil }
            return PictureColor(
                red: color[redFirst ? 0 : 2] / 255, green: color[1] / 255, blue: color[redFirst ? 2 : 0] / 255
            )
        }
    }
}
