import Foundation
@testable import GreenRoomCore
import Testing

struct ShotMeasurementTests {
    /// The camera's side of the conversion, to check ours undoes it.
    static func encoded(_ color: PictureColor, _ matrix: YCbCrMatrix) -> [Double] {
        let luma = matrix.redWeight * color.red + (1 - matrix.redWeight - matrix.blueWeight) * color.green
            + matrix.blueWeight * color.blue
        return [
            luma, (color.blue - luma) / (2 * (1 - matrix.blueWeight)) + 0.5,
            (color.red - luma) / (2 * (1 - matrix.redWeight)) + 0.5
        ]
    }

    static func close(_ one: PictureColor, _ other: PictureColor, within tolerance: Double = 0.001) -> Bool {
        abs(one.red - other.red) < tolerance && abs(one.green - other.green) < tolerance
            && abs(one.blue - other.blue) < tolerance
    }

    @Test func grayHasEqualPartsAndPrimariesComeBackFromBothMatrices() {
        let gray = PictureColor(luma: 0.4, chromaBlue: 0.5, chromaRed: 0.5, matrix: .rec709)
        #expect(Self.close(gray, PictureColor(red: 0.4, green: 0.4, blue: 0.4)))
        // Rec. 709 red: luma 0.2126, Cb 0.3854, Cr 1.
        let red = PictureColor(luma: 0.2126, chromaBlue: 0.3854, chromaRed: 1, matrix: .rec709)
        #expect(Self.close(red, PictureColor(red: 1, green: 0, blue: 0)))
        let skin = PictureColor(red: 0.76, green: 0.59, blue: 0.51)
        for matrix in [YCbCrMatrix.rec601, .rec709] {
            let parts = Self.encoded(skin, matrix)
            let back = PictureColor(luma: parts[0], chromaBlue: parts[1], chromaRed: parts[2], matrix: matrix)
            #expect(Self.close(back, skin))
        }
    }

    @Test func theWrongMatrixGivesADifferentColor() {
        let skin = PictureColor(red: 0.76, green: 0.59, blue: 0.51)
        let parts = Self.encoded(skin, .rec601)
        let wrong = PictureColor(luma: parts[0], chromaBlue: parts[1], chromaRed: parts[2], matrix: .rec709)
        #expect(!Self.close(wrong, skin, within: 0.01))
    }

    @Test func colorsOutsideTheRangeAreHeldInside() {
        let color = PictureColor(luma: 0.95, chromaBlue: 0.1, chromaRed: 0.95, matrix: .rec709)
        #expect(color.red == 1 && color.blue >= 0 && color.blue < 0.3)
    }

    @Test func aGrayWallIsNeutralAndLeansAreNamed() {
        func kind(_ red: Double, _ green: Double, _ blue: Double) -> ColorCast.Kind {
            ColorCast.estimate(PictureColor(red: red, green: green, blue: blue), isSkin: false).kind
        }
        #expect(kind(0.5, 0.5, 0.5) == .neutral)
        #expect(kind(0.52, 0.5, 0.47) == .neutral)
        #expect(kind(0.6, 0.5, 0.4) == .warm)
        #expect(kind(0.4, 0.5, 0.6) == .cool)
        #expect(kind(0.45, 0.55, 0.45) == .green)
        #expect(kind(0.55, 0.45, 0.55) == .magenta)
    }

    @Test func warmthAndTintHaveSignsAndSizesInStops() {
        // Twice as much red as blue is one stop warm; half as much is one stop cool.
        let warm = ColorCast.estimate(PictureColor(red: 0.6, green: 0.42, blue: 0.3), isSkin: false)
        #expect(abs(warm.warmth - 1) < 0.01)
        let cool = ColorCast.estimate(PictureColor(red: 0.3, green: 0.42, blue: 0.6), isSkin: false)
        #expect(abs(cool.warmth + 1) < 0.01)
        let green = ColorCast.estimate(PictureColor(red: 0.3, green: 0.6, blue: 0.3), isSkin: false)
        #expect(abs(green.tint - 1) < 0.01 && green.warmth == 0)
    }

    @Test func skinIsJudgedAgainstSkinNotGray() {
        // The ColorChecker's light and dark skin patches, as sRGB.
        let light = PictureColor(red: 194.0 / 255, green: 150.0 / 255, blue: 130.0 / 255)
        let dark = PictureColor(red: 115.0 / 255, green: 82.0 / 255, blue: 68.0 / 255)
        for skin in [light, dark] {
            #expect(ColorCast.estimate(skin, isSkin: true).kind == .neutral)
            #expect(ColorCast.estimate(skin, isSkin: false).kind == .warm)
        }
        // A gray face means the light is cooler than the camera expects.
        #expect(ColorCast.estimate(PictureColor(red: 0.5, green: 0.5, blue: 0.5), isSkin: true).kind == .cool)
        // The same skin under a warm lamp.
        let lamp = PictureColor(red: 0.85, green: 0.55, blue: 0.35)
        #expect(ColorCast.estimate(lamp, isSkin: true).kind == .warm)
    }

    @Test func tooDarkToJudgeIsCalledNeutral() {
        let dark = ColorCast.estimate(PictureColor(red: 0.04, green: 0.01, blue: 0.0), isSkin: false)
        #expect(dark == ColorCast(kind: .neutral, warmth: 0, tint: 0))
    }

    @Test func measurementUsesSkinOnlyWhenThereIsAFace() {
        let skin = PictureColor(red: 0.76, green: 0.59, blue: 0.51)
        let face = ShotMeasurement(brightness: 0.4, faceBrightness: 0.6, faceCount: 1, color: skin, advice: nil)
        #expect(face.cast.kind == .neutral)
        let room = ShotMeasurement(brightness: 0.4, faceBrightness: nil, faceCount: 0, color: skin, advice: nil)
        #expect(room.cast.kind == .warm)
    }

    @Test func measurementRoundsAndEncodesWithPlainNames() throws {
        let measurement = ShotMeasurement(
            brightness: 0.123456, faceBrightness: 0.98765, faceCount: 2,
            color: PictureColor(red: 0.33333, green: 0.5, blue: 0.66666), advice: "You're backlit"
        )
        #expect(measurement.brightness == 0.123 && measurement.faceBrightness == 0.988)
        #expect(measurement.color == PictureColor(red: 0.333, green: 0.5, blue: 0.667))
        let json = try #require(String(bytes: JSONEncoder().encode(measurement), encoding: .utf8))
        for part in [#""brightness":0.123"#, #""faceCount":2"#, #""kind":"cool""#, #""advice":"You're backlit""#] {
            #expect(json.contains(part))
        }
        #expect(try JSONDecoder().decode(ShotMeasurement.self, from: Data(json.utf8)) == measurement)
    }

    @Test func printsALineForEachThingMeasured() {
        let skin = PictureColor(red: 0.76, green: 0.59, blue: 0.51)
        let face = ShotMeasurement(brightness: 0.384, faceBrightness: 0.516, faceCount: 1, color: skin, advice: nil)
        #expect(face.lines == ["Picture: 38% bright", "Face: 52% bright", "Color: neutral"])
        let crowd = ShotMeasurement(brightness: 0.4, faceBrightness: 0.2, faceCount: 3, color: skin, advice: "Dark.")
        #expect(crowd.lines[1] == "Face: 20% bright (the largest of 3)" && crowd.lines.last == "Dark.")
        let empty = ShotMeasurement(brightness: 0.4, faceBrightness: nil, faceCount: 0, color: skin, advice: nil)
        #expect(empty.lines == ["Picture: 40% bright", "Face: none found", "Color: warm"])
    }

    /// A 32x16 luma plane with a bright box in the top left quarter, and its half-size chroma.
    static let luma: [UInt8] = (0..<16).flatMap { row in (0..<32).map { $0 < 16 && row < 8 ? 200 : 40 } }
    static let chroma: [UInt8] = (0..<8).flatMap { row in
        (0..<16).flatMap { column -> [UInt8] in column < 8 && row < 4 ? [110, 150] : [128, 128] }
    }

    static func frame<Result>(fullRange: Bool, _ body: (FramePixels) throws -> Result) rethrows -> Result {
        try luma.withUnsafeBufferPointer { lumaBytes in
            try chroma.withUnsafeBufferPointer { chromaBytes in
                guard let lumaBase = lumaBytes.baseAddress, let chromaBase = chromaBytes.baseAddress else {
                    fatalError("The test planes are never empty")
                }
                return try body(.biPlanar(
                    luma: PixelPlane(bytes: lumaBase, width: 32, height: 16, rowBytes: 32),
                    chroma: PixelPlane(bytes: chromaBase, width: 16, height: 8, rowBytes: 32, pixelBytes: 2),
                    fullRange: fullRange, matrix: .rec709
                ))
            }
        }
    }

    @Test func brightnessIsMeasuredInsideARectCountedFromTheBottomLeft() {
        // Vision's y runs up, so the top left quarter is the upper half of y.
        let topLeft = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        let bottomRight = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        Self.frame(fullRange: true) { pixels in
            #expect(abs(pixels.brightness(in: topLeft) - 200.0 / 255) < 0.001)
            #expect(abs(pixels.brightness(in: bottomRight) - 40.0 / 255) < 0.001)
            #expect(abs(pixels.brightness(in: nil) - 80.0 / 255) < 0.001)
            // Nothing to sample reads as middling, so it's never mistaken for dark.
            #expect(pixels.brightness(in: CGRect(x: 2, y: 2, width: 0.1, height: 0.1)) == 0.5)
            #expect(pixels.color(in: CGRect(x: 2, y: 2, width: 0.1, height: 0.1)) == nil)
        }
    }

    @Test func videoRangeIsStretchedSoBlackIsZero() {
        let bottomRight = CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)
        Self.frame(fullRange: false) { pixels in
            #expect(abs(pixels.brightness(in: bottomRight) - 24.0 / 219) < 0.001)
        }
    }

    @Test func colorComesFromTheSameAreaOfTheHalfSizeChromaPlane() throws {
        let topLeft = CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5)
        let color = try Self.frame(fullRange: true) { pixels in
            // Gray where the chroma sits at the middle.
            let gray = try #require(pixels.color(in: CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5)))
            #expect(Self.close(gray, PictureColor(red: 40.0 / 255, green: 40.0 / 255, blue: 40.0 / 255)))
            return try #require(pixels.color(in: topLeft))
        }
        // Cr above the middle and Cb below it is a warm color.
        let expected = PictureColor(
            luma: 200.0 / 255, chromaBlue: 0.5 - 18.0 / 255, chromaRed: 0.5 + 22.0 / 255, matrix: .rec709
        )
        #expect(Self.close(color, expected))
        #expect(color.red > color.green && color.green > color.blue)
    }

    @Test func packedColorReadsRedFromEitherEnd() throws {
        // One 8x8 block of a single color, stored blue first.
        let bytes: [UInt8] = (0..<64).flatMap { _ -> [UInt8] in [30, 120, 240, 255] }
        try bytes.withUnsafeBufferPointer { buffer in
            let base = try #require(buffer.baseAddress)
            let plane = PixelPlane(bytes: base, width: 8, height: 8, rowBytes: 32, pixelBytes: 4)
            let blueFirst = try #require(FramePixels.packed(plane, redFirst: false).color(in: nil))
            #expect(Self.close(blueFirst, PictureColor(red: 240.0 / 255, green: 120.0 / 255, blue: 30.0 / 255)))
            let redFirst = try #require(FramePixels.packed(plane, redFirst: true).color(in: nil))
            #expect(Self.close(redFirst, PictureColor(red: 30.0 / 255, green: 120.0 / 255, blue: 240.0 / 255)))
            #expect(abs(FramePixels.packed(plane, redFirst: false).brightness(in: nil) - blueFirst.luma) < 0.001)
        }
    }
}
