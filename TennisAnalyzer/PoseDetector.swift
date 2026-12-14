import Vision
import CoreVideo
import CoreGraphics
import ImageIO

/// Runs Apple Vision body-pose detection (on the Neural Engine when available).
final class PoseDetector {
    private let request = VNDetectHumanBodyPoseRequest()

    private let map: [VNHumanBodyPoseObservation.JointName: J] = [
        .nose: .nose, .neck: .neck,
        .leftShoulder: .lShoulder, .rightShoulder: .rShoulder,
        .leftElbow: .lElbow, .rightElbow: .rElbow,
        .leftWrist: .lWrist, .rightWrist: .rWrist,
        .leftHip: .lHip, .rightHip: .rHip, .root: .root,
        .leftKnee: .lKnee, .rightKnee: .rKnee,
        .leftAnkle: .lAnkle, .rightAnkle: .rAnkle
    ]

    /// Returns the largest person in the picture, or nil.
    func detect(_ buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation, time: Double) -> PoseFrame? {
        let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let obs = request.results?.max(by: { area($0) < area($1) }),
              let pts = try? obs.recognizedPoints(.all) else { return nil }
        var out: [String: CGPoint] = [:]
        for (vn, j) in map {
            if let p = pts[vn], p.confidence > 0.25 {
                out[j.rawValue] = CGPoint(x: p.location.x, y: 1 - p.location.y)
            }
        }
        return out.count >= 6 ? PoseFrame(t: time, p: out) : nil
    }

    private func area(_ o: VNHumanBodyPoseObservation) -> CGFloat {
        guard let pts = try? o.recognizedPoints(.all) else { return 0 }
        let v = pts.values.filter { $0.confidence > 0.25 }.map { $0.location }
        guard let minX = v.map(\.x).min(), let maxX = v.map(\.x).max(),
              let minY = v.map(\.y).min(), let maxY = v.map(\.y).max() else { return 0 }
        return (maxX - minX) * (maxY - minY)
    }
}

/// Picture orientation from a video track's preferred transform.
func orientation(for t: CGAffineTransform) -> CGImagePropertyOrientation {
    if t.a == 0 && t.b == 1 && t.c == -1 && t.d == 0 { return .right }
    if t.a == 0 && t.b == -1 && t.c == 1 && t.d == 0 { return .left }
    if t.a == -1 && t.d == -1 { return .down }
    return .up
}
