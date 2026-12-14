import Foundation
import CoreGraphics

/// Finds strokes from the hitting wrist's speed and measures each one.
/// All numbers come from a 2D picture, so they are approximate.
enum Analyzer {

    /// sensitivity 0…1: higher finds more (weaker) swings.
    static func strokes(_ f: [PoseFrame], leftHanded: Bool, sensitivity: Double = 0.5) -> [Stroke] {
        guard f.count > 10 else { return [] }
        let w: J = leftHanded ? .lWrist : .rWrist
        let torso = medianTorso(f)

        // Wrist speed relative to the hips (so running doesn't count), torso lengths / s.
        var speed = [Double](repeating: 0, count: f.count)
        for i in 1..<f.count {
            let dt = f[i].t - f[i - 1].t
            guard dt > 0, dt < 0.2,
                  let a = f[i - 1][w], let b = f[i][w] else { continue }
            var dx = Double(b.x - a.x), dy = Double(b.y - a.y)
            if let h0 = hip(f[i - 1]), let h1 = hip(f[i]) {
                dx -= Double(h1.x - h0.x); dy -= Double(h1.y - h0.y)
            }
            speed[i] = hypot(dx, dy) / dt / torso
        }
        let smooth = speed.indices.map { i -> Double in
            let r = max(0, i - 1)...min(speed.count - 1, i + 1)
            return r.map { speed[$0] }.reduce(0, +) / Double(r.count)
        }

        let threshold = 10 - 6 * sensitivity
        var peaks: [Int] = []
        for i in 1..<(smooth.count - 1) where smooth[i] >= threshold
            && smooth[i] >= smooth[i - 1] && smooth[i] >= smooth[i + 1] {
            if let last = peaks.last, f[i].t - f[last].t < 0.6 {
                if smooth[i] > smooth[last] { peaks[peaks.count - 1] = i }
            } else {
                peaks.append(i)
            }
        }

        let tEnd = f.last!.t
        return peaks.map { i in
            let c = f[i].t
            var s = Stroke(type: classify(f, peak: i, leftHanded: leftHanded),
                           start: max(0, c - 0.8), contact: c, end: min(tEnd, c + 0.6),
                           speed: smooth[i])
            measure(&s, f, leftHanded: leftHanded, torso: torso)
            return s
        }
    }

    /// Recompute metrics and tips (e.g. after the user changes the stroke type).
    static func measure(_ s: inout Stroke, _ f: [PoseFrame], leftHanded: Bool, torso: Double? = nil) {
        let torso = torso ?? medianTorso(f)
        let sh: J = leftHanded ? .lShoulder : .rShoulder
        let osh: J = leftHanded ? .rShoulder : .lShoulder
        let el: J = leftHanded ? .lElbow : .rElbow
        let w: J = leftHanded ? .lWrist : .rWrist
        let win = f.filter { $0.t >= s.start && $0.t <= s.end }
        guard let cf = win.min(by: { abs($0.t - s.contact) < abs($1.t - s.contact) }) else { return }

        s.elbow = angle(cf[sh], cf[el], cf[w])
        if let a = cf[sh], let b = cf[w] { s.reach = dist(a, b) / torso }

        let before = win.filter { $0.t <= s.contact }
        s.knee = before.compactMap { fr -> Double? in
            let k = [angle(fr[.lHip], fr[.lKnee], fr[.lAnkle]), angle(fr[.rHip], fr[.rKnee], fr[.rAnkle])].compactMap { $0 }
            return k.min()
        }.min()

        // Shoulder opening: visible shoulder width over the swing.
        let widths = win.filter { $0.t <= s.contact + 0.25 }.compactMap { fr -> (Double, Double)? in
            guard let a = fr[sh], let b = fr[osh] else { return nil }
            return (fr.t, abs(Double(a.x - b.x)) / torso)
        }
        if let mx = widths.max(by: { $0.1 < $1.1 }), let mn = widths.min(by: { $0.1 < $1.1 }),
           mx.1 - mn.1 > 0.15 {
            s.earlyOpen = mx.0 < s.contact - 0.08
        } else {
            s.earlyOpen = nil
        }

        let around = win.filter { abs($0.t - s.contact) <= 0.15 }.compactMap { $0[.nose] }
        if let first = around.first {
            s.headMove = around.map { dist($0, first) }.max().map { $0 / torso }
        }

        s.tips = tips(s)
    }

    static func tips(_ s: Stroke) -> [String] {
        var t: [String] = []
        if s.type == .serve {
            if let e = s.elbow, e < 150 { t.append("در لحظهٔ برخورد دستت کامل باز نیست؛ توپ را در بالاترین نقطه بزن.") }
            if let k = s.knee, k > 150 { t.append("زانوها کم خم می‌شوند؛ قبل از پرتاب بیشتر بنشین تا پاور از پا بیاید.") }
        } else {
            if let e = s.elbow, let r = s.reach, e > 165, r > 1.3 {
                t.append("دست در برخورد کاملاً صاف و دور از بدن است؛ توپ را خیلی جلو یا دور می‌زنی و پاور فقط از دست می‌آید. قدم‌های آخر را کوتاه‌تر کن و نزدیک‌تر بایست.")
            } else if let e = s.elbow, e < 100 {
                t.append("توپ خیلی نزدیک بدن خورده و دست جمع شده؛ کمی بیشتر فاصله بگیر.")
            }
            if s.earlyOpen == true {
                t.append("شانه‌ها قبل از برخورد کامل باز شده‌اند؛ بدن زود می‌چرخد و دست جا می‌ماند. شانه را کمی بیشتر بسته نگه دار.")
            }
            if let k = s.knee, k > 160 {
                t.append("زانوها تقریباً صاف‌اند؛ قبل از ضربه بیشتر روی پای عقب بنشین و با پا فشار بده.")
            }
        }
        if let h = s.headMove, h > 0.3 {
            t.append("سر در لحظهٔ برخورد زیاد تکان می‌خورد؛ نگاه را روی نقطهٔ برخورد نگه دار.")
        }
        if t.isEmpty { t.append("مشکل واضحی دیده نشد. 👌") }
        return t
    }

    // MARK: - Helpers

    static func hip(_ fr: PoseFrame) -> CGPoint? { fr[.root] ?? mid(fr[.lHip], fr[.rHip]) }

    static func medianTorso(_ f: [PoseFrame]) -> Double {
        let v = f.compactMap { fr -> Double? in
            guard let s = mid(fr[.lShoulder], fr[.rShoulder]), let h = hip(fr) else { return nil }
            return dist(s, h)
        }.sorted()
        return v.isEmpty ? 0.25 : max(0.05, v[v.count / 2])
    }

    static func classify(_ f: [PoseFrame], peak: Int, leftHanded: Bool) -> StrokeType {
        let sh: J = leftHanded ? .lShoulder : .rShoulder
        let osh: J = leftHanded ? .rShoulder : .lShoulder
        let w: J = leftHanded ? .lWrist : .rWrist
        let p = f[peak]
        if let wr = p[w], let head = p[.nose] ?? p[.neck], wr.y < head.y - 0.02 { return .serve }

        // Backswing: is the hitting wrist on its own side of the body or across it?
        let c = p.t
        var votes = 0
        for fr in f where fr.t >= c - 0.6 && fr.t <= c - 0.1 {
            guard let wr = fr[w], let a = fr[sh], let b = fr[osh], abs(a.x - b.x) > 0.01,
                  let m = mid(a, b) else { continue }
            let own = (a.x - b.x) > 0 ? 1.0 : -1.0
            votes += (Double(wr.x - m.x) * own) > 0 ? 1 : -1
        }
        return votes >= 0 ? .forehand : .backhand
    }
}
