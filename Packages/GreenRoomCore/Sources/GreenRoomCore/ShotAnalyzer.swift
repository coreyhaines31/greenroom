import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Vision

/// Measures one picture: finds faces with Vision, then reads brightness and color from the
/// pixels. The frame is read and dropped; nothing is kept.
public enum ShotAnalyzer {
    /// The first second or so after a camera starts is dark while its exposure settles, so
    /// frames from then aren't measured.
    public static let warmUp: TimeInterval = 1.5

    /// A camera frame. `orientation` is how the picture is shown, so faces are found upright
    /// and left and right in the advice match what the person sees.
    public static func measure(_ pixels: CVPixelBuffer, orientation: PictureOrientation) -> ShotMeasurement {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cvPixelBuffer: pixels, orientation: vision(orientation)).perform([request])
        let faces = request.results?.map(\.boundingBox) ?? []
        return withFrame(pixels) { measurement($0, faces: faces, orientation: orientation) }
    }

    /// A still, like a frame from a recorded take. It's taken as upright and not mirrored.
    public static func measure(_ image: CGImage) -> ShotMeasurement {
        let request = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
        let faces = request.results?.map(\.boundingBox) ?? []
        let orientation = PictureOrientation(quarterTurns: 0, mirrored: false)
        // A copy 640 wide is plenty for averages, in a layout this code chooses: red first.
        let width = min(image.width, 640)
        let height = max(image.height * width / max(image.width, 1), 1)
        guard width > 0, let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return measurement(nil, faces: faces, orientation: orientation) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // The context owns the pixels, so it has to outlive the reading of them.
        return withExtendedLifetime(context) {
            guard let data = context.data else { return measurement(nil, faces: faces, orientation: orientation) }
            let plane = PixelPlane(
                bytes: UnsafePointer(data.assumingMemoryBound(to: UInt8.self)), width: width, height: height,
                rowBytes: context.bytesPerRow, pixelBytes: 4
            )
            return measurement(.packed(plane, redFirst: true), faces: faces, orientation: orientation)
        }
    }

    /// The turn that makes the camera's frame upright. `.right` means turn it a quarter clockwise.
    public static func vision(_ orientation: PictureOrientation) -> CGImagePropertyOrientation {
        switch orientation.quarterTurns {
        case 1: .right
        case 2: .down
        case 3: .left
        default: .up
        }
    }

    /// Average brightness of a frame, 0 to 1. `rect` is normalized with its origin at the
    /// bottom left, as Vision reports faces. Half when the frame can't be read.
    public static func brightness(_ pixels: CVPixelBuffer, in rect: CGRect?) -> Double {
        withFrame(pixels) { $0?.brightness(in: rect) ?? 0.5 }
    }

    /// `faces` are in the upright picture. A frame that can't be read measures as middling,
    /// so it's never mistaken for a dark room.
    static func measurement(
        _ frame: FramePixels?, faces: [CGRect], orientation: PictureOrientation
    ) -> ShotMeasurement {
        let largest = faces.max { $0.width * $0.height < $1.width * $1.height }
        let faceRect = largest.map(orientation.cameraRect(fromUpright:))
        let brightness = frame?.brightness(in: nil) ?? 0.5
        let faceBrightness = faceRect.map { frame?.brightness(in: $0) ?? 0.5 }
        let middling = PictureColor(red: 0.5, green: 0.5, blue: 0.5)
        let color = faceRect.flatMap { frame?.color(in: $0) } ?? frame?.color(in: nil) ?? middling
        return ShotMeasurement(
            brightness: brightness, faceBrightness: faceBrightness, faceCount: faces.count, color: color,
            // From the exact values, before the measurement rounds them.
            advice: Framing.advice(
                faces: faces, brightness: brightness, faceBrightness: faceBrightness, mirrored: orientation.mirrored
            )
        )
    }

    /// Locks the buffer and hands over its planes. Nil for a format this doesn't read.
    private static func withFrame<Value>(_ pixels: CVPixelBuffer, _ body: (FramePixels?) -> Value) -> Value {
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let format = CVPixelBufferGetPixelFormatType(pixels)
        switch format {
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            guard let luma = plane(pixels, 0, pixelBytes: 1), let chroma = plane(pixels, 1, pixelBytes: 2) else {
                return body(nil)
            }
            return body(.biPlanar(
                luma: luma, chroma: chroma, fullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                matrix: matrix(pixels)
            ))
        case kCVPixelFormatType_32BGRA:
            guard let base = CVPixelBufferGetBaseAddress(pixels) else { return body(nil) }
            return body(.packed(PixelPlane(
                bytes: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)), width: CVPixelBufferGetWidth(pixels),
                height: CVPixelBufferGetHeight(pixels), rowBytes: CVPixelBufferGetBytesPerRow(pixels), pixelBytes: 4
            ), redFirst: false))
        default:
            return body(nil)
        }
    }

    private static func plane(_ pixels: CVPixelBuffer, _ index: Int, pixelBytes: Int) -> PixelPlane? {
        guard CVPixelBufferGetPlaneCount(pixels) > index,
              let base = CVPixelBufferGetBaseAddressOfPlane(pixels, index) else { return nil }
        return PixelPlane(
            bytes: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
            width: CVPixelBufferGetWidthOfPlane(pixels, index), height: CVPixelBufferGetHeightOfPlane(pixels, index),
            rowBytes: CVPixelBufferGetBytesPerRowOfPlane(pixels, index), pixelBytes: pixelBytes
        )
    }

    /// The frame says which matrix its camera used. Without that, HD's is the better guess.
    private static func matrix(_ pixels: CVPixelBuffer) -> YCbCrMatrix {
        let named = CVBufferCopyAttachment(pixels, kCVImageBufferYCbCrMatrixKey, nil) as? String
        return named == (kCVImageBufferYCbCrMatrix_ITU_R_601_4 as String) ? .rec601 : .rec709
    }
}
