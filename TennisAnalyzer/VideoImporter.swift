import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// A video picked from the photo library, copied into the app's folder.
struct Movie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { m in
            SentTransferredFile(m.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let dst = Store.dir.appendingPathComponent("import-\(Int(Date().timeIntervalSince1970)).\(ext)")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: received.file, to: dst)
            return Movie(url: dst)
        }
    }
}

/// Runs pose detection over every frame of a video file, on the phone.
enum VideoImporter {
    static func analyse(url: URL, leftHanded: Bool, progress: @escaping (Double) -> Void) async throws -> Session {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw NSError(domain: "tennis", code: 1)
        }
        let (transform, natural) = try await track.load(.preferredTransform, .naturalSize)
        let duration = try await asset.load(.duration).seconds
        let ori = orientation(for: transform)
        let upright = natural.applying(transform)
        let size = CGSize(width: abs(upright.width), height: abs(upright.height))

        let reader = try AVAssetReader(asset: asset)
        let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ])
        out.alwaysCopiesSampleData = false
        reader.add(out)
        reader.startReading()

        let detector = PoseDetector()
        var frames: [PoseFrame] = []
        var last = -1.0
        while let sb = out.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let t = CMSampleBufferGetPresentationTimeStamp(sb).seconds
            guard t - last >= 1.0 / 61, let px = CMSampleBufferGetImageBuffer(sb) else { continue }
            last = t
            if let p = detector.detect(px, orientation: ori, time: t) { frames.append(p) }
            if duration > 0 { progress(min(1, t / duration)) }
        }
        if reader.status == .failed { throw reader.error ?? NSError(domain: "tennis", code: 2) }

        return Session(videoFile: url.lastPathComponent, videoSize: size, leftHanded: leftHanded,
                       frames: frames, strokes: Analyzer.strokes(frames, leftHanded: leftHanded))
    }
}
