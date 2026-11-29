// Mac-only Vision helper for the studio cutout pipeline (see README.md in this folder).
// Reads one JSON request per stdin line and writes one JSON reply per line.
//   {"op":"analyze","path":"a.jpg"}            -> faces, humans, hands, largest human area
//   {"op":"mask","path":"a.jpg","out":"m.png"} -> full-resolution 8-bit foreground mask (all instances)
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

@main
struct VisionTool {
    static func main() {
        while let line = readLine() {
            var reply: [String: Any] = [:]
            do {
                guard let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: String],
                      let op = request["op"], let path = request["path"] else { throw ToolError.badRequest }
                reply["path"] = path
                try autoreleasepool {
                    let url = URL(fileURLWithPath: path)
                    switch op {
                    case "analyze": try analyze(url, into: &reply)
                    case "embed": try embed(url, into: &reply)
                    case "mask":
                        guard let out = request["out"] else { throw ToolError.badRequest }
                        try mask(url, out: URL(fileURLWithPath: out), into: &reply)
                    default: throw ToolError.badRequest
                    }
                }
            } catch {
                reply["error"] = "\(error)"
            }
            var data = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
            data.append(0x0A)
            FileHandle.standardOutput.write(data)
        }
    }

    enum ToolError: Error { case badRequest, unreadable, noMask, writeFailed }

    static func cgImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw ToolError.unreadable }
        return image
    }

    static func analyze(_ url: URL, into reply: inout [String: Any]) throws {
        let image = try cgImage(url)
        let faces = VNDetectFaceRectanglesRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let hands = VNDetectHumanHandPoseRequest()
        hands.maximumHandCount = 4
        try VNImageRequestHandler(cgImage: image).perform([faces, humans, hands])
        let faceList = (faces.results ?? []).filter { $0.confidence > 0.5 }
        let humanList = (humans.results ?? []).filter { $0.confidence > 0.5 }
        let handList = (hands.results ?? []).filter { $0.confidence > 0.5 }
        reply["faces"] = faceList.count
        reply["humans"] = humanList.count
        reply["hands"] = handList.count
        reply["humanArea"] = humanList.map { Double($0.boundingBox.width * $0.boundingBox.height) }.max() ?? 0
        reply["width"] = image.width
        reply["height"] = image.height
    }

    /// Matching vector for a finished cutout. Mirrors CatalogEmbedding in the app exactly
    /// (cutout centred at 92% on a white 360 px square, Vision feature print revision 2, unit length),
    /// so pack vectors and on-device query vectors are comparable.
    static func embed(_ url: URL, into reply: inout [String: Any]) throws {
        let cutout = try cgImage(url)
        let side = 360
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ToolError.unreadable }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.interpolationQuality = .high
        let room = Double(side) * 0.92
        let scale = min(room / Double(cutout.width), room / Double(cutout.height))
        let width = Double(cutout.width) * scale, height = Double(cutout.height) * scale
        context.draw(cutout, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2,
                                        width: width, height: height))
        guard let canonical = context.makeImage() else { throw ToolError.unreadable }
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        try VNImageRequestHandler(cgImage: canonical).perform([request])
        guard let observation = request.results?.first, observation.elementType == .float else { throw ToolError.noMask }
        let values = observation.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let norm = sqrt(values.reduce(0) { $0 + $1 * $1 })
        guard norm > 0 else { throw ToolError.noMask }
        reply["vector"] = values.map { Double($0 / norm) }
        reply["model"] = "apple-featureprint-2"
    }

    static func mask(_ url: URL, out: URL, into reply: inout [String: Any]) throws {
        let image = try cgImage(url)
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else { throw ToolError.noMask }
        let buffer = try observation.generateScaledMaskForImage(forInstances: observation.allInstances, from: handler)
        let ciMask = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let gray = context.createCGImage(ciMask, from: ciMask.extent, format: .L8,
                                               colorSpace: CGColorSpaceCreateDeviceGray()),
              let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw ToolError.writeFailed }
        CGImageDestinationAddImage(destination, gray, nil)
        guard CGImageDestinationFinalize(destination) else { throw ToolError.writeFailed }
        reply["instances"] = observation.allInstances.count
        reply["out"] = out.path
    }
}
