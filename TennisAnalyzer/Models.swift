import Foundation
import CoreGraphics

/// Body joints we track (subset of Apple Vision's body pose joints).
enum J: String, Codable, CaseIterable {
    case nose, neck
    case lShoulder, rShoulder, lElbow, rElbow, lWrist, rWrist
    case lHip, rHip, root, lKnee, rKnee, lAnkle, rAnkle
}

/// One analysed video frame: time in seconds and joint positions,
/// normalised 0…1 with the origin at the top-left of the upright picture.
struct PoseFrame: Codable {
    var t: Double
    var p: [String: CGPoint]
    subscript(_ j: J) -> CGPoint? { p[j.rawValue] }
}

enum StrokeType: String, Codable, CaseIterable {
    case forehand, backhand, serve
    var title: String {
        switch self {
        case .forehand: return "فورهند"
        case .backhand: return "بک‌هند"
        case .serve: return "سرویس"
        }
    }
}

struct Stroke: Codable, Identifiable {
    var id = UUID()
    var type: StrokeType
    var start: Double
    var contact: Double
    var end: Double
    var elbow: Double?        // hitting-arm elbow angle at contact (degrees)
    var knee: Double?         // deepest knee bend before contact (degrees)
    var reach: Double?        // wrist-to-shoulder distance at contact, in torso lengths
    var earlyOpen: Bool?      // shoulders reached their widest before contact
    var headMove: Double?     // head movement around contact, in torso lengths
    var speed: Double         // peak wrist speed, torso lengths per second
    var tips: [String] = []
}

struct Session: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var videoFile: String
    var videoSize: CGSize
    var leftHanded: Bool
    var frames: [PoseFrame]
    var strokes: [Stroke]

    var videoURL: URL { Store.dir.appendingPathComponent(videoFile) }

    /// Pose frame closest to time t.
    func frame(at t: Double) -> PoseFrame? {
        guard !frames.isEmpty else { return nil }
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid].t < t { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(frames[lo - 1].t - t) < abs(frames[lo].t - t) { lo -= 1 }
        return abs(frames[lo].t - t) < 0.12 ? frames[lo] : nil
    }
}

/// Keeps sessions on the phone (Documents folder).
final class Store: ObservableObject {
    @Published var sessions: [Session] = []

    static let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private let file = Store.dir.appendingPathComponent("sessions.json")

    init() {
        if let d = try? Data(contentsOf: file),
           let s = try? JSONDecoder().decode([Session].self, from: d) {
            sessions = s.filter { FileManager.default.fileExists(atPath: $0.videoURL.path) }
        }
    }

    func add(_ s: Session) { sessions.insert(s, at: 0); save() }

    func update(_ s: Session) {
        if let i = sessions.firstIndex(where: { $0.id == s.id }) { sessions[i] = s; save() }
    }

    func delete(at offsets: IndexSet) {
        for i in offsets { try? FileManager.default.removeItem(at: sessions[i].videoURL) }
        sessions.remove(atOffsets: offsets)
        save()
    }

    func save() {
        let s = sessions
        let f = file
        DispatchQueue.global(qos: .utility).async {
            if let d = try? JSONEncoder().encode(s) { try? d.write(to: f, options: .atomic) }
        }
    }
}

// MARK: - Geometry helpers

func dist(_ a: CGPoint, _ b: CGPoint) -> Double {
    Double(hypot(a.x - b.x, a.y - b.y))
}

func mid(_ a: CGPoint?, _ b: CGPoint?) -> CGPoint? {
    guard let a, let b else { return a ?? b }
    return CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
}

/// Angle at b formed by a-b-c, in degrees.
func angle(_ a: CGPoint?, _ b: CGPoint?, _ c: CGPoint?) -> Double? {
    guard let a, let b, let c else { return nil }
    let v1 = CGVector(dx: a.x - b.x, dy: a.y - b.y)
    let v2 = CGVector(dx: c.x - b.x, dy: c.y - b.y)
    let l = hypot(v1.dx, v1.dy) * hypot(v2.dx, v2.dy)
    guard l > 0 else { return nil }
    let cosv = max(-1, min(1, (v1.dx * v2.dx + v1.dy * v2.dy) / l))
    return Double(acos(cosv)) * 180 / .pi
}

/// Skeleton lines to draw.
let bones: [(J, J)] = [
    (.lShoulder, .rShoulder), (.lShoulder, .lElbow), (.lElbow, .lWrist),
    (.rShoulder, .rElbow), (.rElbow, .rWrist),
    (.lShoulder, .lHip), (.rShoulder, .rHip), (.lHip, .rHip),
    (.lHip, .lKnee), (.lKnee, .lAnkle), (.rHip, .rKnee), (.rKnee, .rAnkle),
    (.neck, .nose)
]
