import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: alpha and blending.
extension SelfTest {
    /// A ProRes 4444 clip twice the frame's size, in thirds: opaque red, clear, and white at half opacity, over a blue
    /// solid. The composition shows red, blue, and white and blue mixed half and half: the clip's alpha is kept, the
    /// track below isn't culled, and shrinking the clip doesn't change its colour. A clip without alpha isn't taken
    /// for one.
    static func alphaCheck() async -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editroom-alpha-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let W = 128, H = 72, CW = W * 2, CH = H * 2
        let url = dir.appendingPathComponent("alpha.mov"), plainURL = dir.appendingPathComponent("plain.mov")
        func write() async -> Bool {
            guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return false }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: CW, AVVideoHeightKey: CH])
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: CW, kCVPixelBufferHeightKey as String: CH])
            writer.add(input)
            guard writer.startWriting() else { return false }
            writer.startSession(atSourceTime: .zero)
            for f in 0..<15 {
                while !input.isReadyForMoreMediaData { try? await Task.sleep(nanoseconds: 2_000_000) }
                var pb: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool else { return false }
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb)
                guard let b = pb else { return false }
                CVPixelBufferLockBaseAddress(b, [])
                let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
                for y in 0..<CH { for x in 0..<CW {
                    let px = base + y * row + x * 4
                    let bgra: (UInt8, UInt8, UInt8, UInt8) = x < CW / 3 ? (0, 0, 255, 255) : x < CW * 2 / 3 ? (0, 0, 0, 0) : (255, 255, 255, 128)
                    px[0] = bgra.0; px[1] = bgra.1; px[2] = bgra.2; px[3] = bgra.3
                } }
                CVPixelBufferUnlockBaseAddress(b, [])
                CVBufferSetAttachment(b, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
                adaptor.append(b, withPresentationTime: CMTime(value: CMTimeValue(f), timescale: 30))
            }
            input.markAsFinished()
            await writer.finishWriting()
            return writer.status == .completed
        }
        let media = MediaStore()
        guard await write(), await makeTestClip(plainURL, hlg: false, value: { _ in 0.5 }),
              let clear = await media.importFile(url), let plain = await media.importFile(plainURL) else {
            log("ALPHA FAIL could not make or import the test clips")
            return false
        }
        let detected = media.runtimes[clear.id]?.hasAlpha == true && media.runtimes[plain.id]?.hasAlpha == false
        var p = Project()
        p.width = W; p.height = H; p.fps = 30
        p.assets = [clear]
        var solid = Clip(trackID: p.videoTracks[0].id, kind: .solid, start: 0, duration: 0.5)
        solid.color = RGBA(r: 0, g: 0, b: 1, a: 1)
        p.clips = [solid, Clip(trackID: p.videoTracks[1].id, kind: .video, assetID: clear.id, start: 0, duration: 0.5)]
        var left: [UInt8] = [], middle: [UInt8] = [], right: [UInt8] = []
        if let built = CompositionBuilder.build(project: p, media: media, renderSize: CGSize(width: W, height: H), includeAudio: false),
           let reader = try? AVAssetReader(asset: built.composition) {
            let output = AVAssetReaderVideoCompositionOutput(videoTracks: built.composition.tracks(withMediaType: .video),
                                                             videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            output.videoComposition = built.videoComposition
            reader.add(output)
            reader.timeRange = CMTimeRange(start: CMTime(value: 5, timescale: 30), duration: CMTime(value: 1, timescale: 30))
            reader.startReading()
            if let sample = output.copyNextSampleBuffer(), let b = CMSampleBufferGetImageBuffer(sample) {
                CVPixelBufferLockBaseAddress(b, .readOnly)
                let base = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self), row = CVPixelBufferGetBytesPerRow(b)
                func bgr(_ x: Int, _ y: Int) -> [UInt8] { (0..<3).map { base[y * row + x * 4 + $0] } }
                left = bgr(W / 6, H / 2); middle = bgr(W / 2, H / 2); right = bgr(W * 5 / 6, H / 2)
                CVPixelBufferUnlockBaseAddress(b, .readOnly)
            }
        }
        let composited = left.count == 3 && middle.count == 3 && right.count == 3
            && left[2] > 230 && left[0] < 25 && middle[0] > 230 && middle[2] < 25
            && right[0] > 230 && (110...145).contains(right[2]) && (110...145).contains(right[1])
        let good = detected && composited
        log("ALPHA \(good ? "OK" : "FAIL") detected=\(detected) composited=\(composited) (BGR red \(left), clear \(middle), half white \(right))")
        return good
    }
}
