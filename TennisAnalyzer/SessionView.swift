import SwiftUI
import AVFoundation

struct SessionView: View {
    @EnvironmentObject var store: Store
    @Binding var session: Session
    @State private var filter: StrokeType?
    @State private var sensitivity = 0.5

    var shown: [Stroke] { session.strokes.filter { filter == nil || $0.type == filter } }

    var body: some View {
        List {
            Section {
                Picker("نوع", selection: $filter) {
                    Text("همه (\(session.strokes.count))").tag(StrokeType?.none)
                    ForEach(StrokeType.allCases, id: \.self) { t in
                        Text("\(t.title) (\(session.strokes.filter { $0.type == t }.count))").tag(StrokeType?.some(t))
                    }
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading) {
                    Text("حساسیت تشخیص").font(.subheadline)
                    Slider(value: $sensitivity, in: 0...1) { editing in
                        if !editing { reanalyse() }
                    }
                    Text("اگر ضربه‌ای جا افتاده، بیشترش کن. اگر حرکت اضافه ضربه حساب شده، کمترش کن.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !session.strokes.isEmpty { Section("جمع‌بندی") { summary } }
            Section("ضربه‌ها") {
                if shown.isEmpty { Text("ضربه‌ای پیدا نشد. حساسیت را بیشتر کن.").foregroundStyle(.secondary) }
                ForEach(shown) { s in
                    NavigationLink {
                        StrokeView(session: $session, strokeID: s.id)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.type.title).bold()
                                Text(s.tips.first ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer()
                            Text(String(format: "%.1f ث", s.contact)).font(.caption).monospacedDigit()
                        }
                    }
                }
            }
        }
        .navigationTitle("جلسه")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: session.strokes.count) { _, _ in store.save() }
    }

    /// The most common problems across all strokes.
    @ViewBuilder var summary: some View {
        let counts = Dictionary(grouping: session.strokes.flatMap(\.tips), by: { $0 }).mapValues(\.count)
            .filter { !$0.key.contains("👌") }
            .sorted { $0.value > $1.value }
        if counts.isEmpty {
            Text("مشکل تکراری دیده نشد.")
        } else {
            ForEach(Array(counts.prefix(3)), id: \.key) { item in
                HStack(alignment: .top) {
                    Text("\(item.value)×").bold().monospacedDigit()
                    Text(item.key).font(.subheadline)
                }
            }
        }
    }

    func reanalyse() {
        session.strokes = Analyzer.strokes(session.frames, leftHanded: session.leftHanded, sensitivity: sensitivity)
        store.save()
    }
}

/// AVPlayer with a published clock, loop range and frame stepping.
final class PlayerModel: ObservableObject {
    let player: AVPlayer
    @Published var time: Double = 0
    var loop: ClosedRange<Double>?
    private var token: Any?

    init(url: URL) {
        player = AVPlayer(url: url)
        player.isMuted = true
        token = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in
            guard let self else { return }
            self.time = t.seconds
            if let l = self.loop, self.player.rate != 0, t.seconds >= l.upperBound {
                let r = self.player.rate
                self.seek(l.lowerBound)
                self.player.rate = r
            }
        }
    }
    deinit { if let token { player.removeTimeObserver(token) } }

    func seek(_ s: Double) {
        player.seek(to: CMTime(seconds: s, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = s
    }

    func step(_ n: Int) {
        player.pause()
        player.currentItem?.step(byCount: n)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.time = self.player.currentTime().seconds }
    }
}

struct VideoLayer: UIViewRepresentable {
    let player: AVPlayer
    class V: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var pl: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> V {
        let v = V()
        v.pl.player = player
        v.pl.videoGravity = .resizeAspect
        return v
    }
    func updateUIView(_ v: V, context: Context) {}
}

struct StrokeView: View {
    @EnvironmentObject var store: Store
    @Binding var session: Session
    let strokeID: UUID
    @StateObject private var pm: PlayerModel
    @State private var rate: Float = 0.25
    @State private var showSkeleton = true

    init(session: Binding<Session>, strokeID: UUID) {
        _session = session
        self.strokeID = strokeID
        _pm = StateObject(wrappedValue: PlayerModel(url: session.wrappedValue.videoURL))
    }

    var idx: Int? { session.strokes.firstIndex { $0.id == strokeID } }
    var hitting: J { session.leftHanded ? .lWrist : .rWrist }

    var body: some View {
        if let i = idx {
            let s = session.strokes[i]
            ScrollView {
                VStack(spacing: 14) {
                    ZStack {
                        VideoLayer(player: pm.player)
                        if showSkeleton {
                            SkeletonOverlay(pose: session.frame(at: pm.time), videoSize: session.videoSize,
                                            hitting: hitting, trail: trail(s))
                        }
                    }
                    .frame(height: 440)
                    .background(.black)
                    .clipShape(RoundedRectangle(cornerRadius: 14))

                    controls(s)

                    Picker("نوع ضربه", selection: Binding(
                        get: { s.type },
                        set: { t in
                            session.strokes[i].type = t
                            Analyzer.measure(&session.strokes[i], session.frames, leftHanded: session.leftHanded)
                            store.save()
                        })) {
                        ForEach(StrokeType.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                        metric("زاویهٔ آرنج در برخورد", s.elbow.map { "\(Int($0))°" })
                        metric("فاصلهٔ دست از بدن", s.reach.map { $0 < 0.9 ? "نزدیک" : $0 <= 1.3 ? "مناسب" : "دور / خیلی جلو" })
                        metric("بیشترین خم زانو", s.knee.map { "\(Int($0))°" })
                        metric("باز شدن شانه", s.earlyOpen.map { $0 ? "زودهنگام" : "به‌موقع" })
                        metric("تکان سر", s.headMove.map { $0 < 0.15 ? "کم" : $0 < 0.3 ? "متوسط" : "زیاد" })
                        metric("سرعت مچ", String(format: "%.0f", s.speed))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("نکته‌ها").font(.headline)
                        ForEach(s.tips, id: \.self) { t in
                            Label(t, systemImage: "lightbulb").font(.subheadline)
                        }
                        Text("اندازه‌ها از تصویر دوبعدی گرفته می‌شوند و تقریبی‌اند. بهترین زاویه: از پهلو.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle(s.type.title)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                pm.loop = s.start...s.end
                pm.seek(s.start)
                pm.player.playImmediately(atRate: rate)
            }
            .onDisappear { pm.player.pause() }
            .onChange(of: rate) { _, r in if pm.player.rate != 0 { pm.player.rate = r } }
        } else {
            Text("ضربه پیدا نشد.")
        }
    }

    @ViewBuilder func controls(_ s: Stroke) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 22) {
                Button { pm.step(-1) } label: { Image(systemName: "backward.frame.fill") }
                Button { play(s) } label: {
                    Image(systemName: pm.player.rate == 0 ? "play.fill" : "pause.fill").font(.title)
                }
                Button { pm.step(1) } label: { Image(systemName: "forward.frame.fill") }
                Button { pm.player.pause(); pm.seek(s.contact) } label: {
                    Label("برخورد", systemImage: "scope")
                }
                Toggle(isOn: $showSkeleton) { Image(systemName: "figure.tennis") }
                    .toggleStyle(.button)
            }
            .font(.title2)
            Picker("سرعت", selection: $rate) {
                Text("¼×").tag(Float(0.25))
                Text("½×").tag(Float(0.5))
                Text("1×").tag(Float(1))
            }
            .pickerStyle(.segmented)
        }
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder func metric(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value ?? "—").bold()
        }
    }

    func trail(_ s: Stroke) -> [CGPoint] {
        session.frames.filter { $0.t >= s.start && $0.t <= min(pm.time, s.end) }.compactMap { $0[hitting] }
    }

    func play(_ s: Stroke) {
        if pm.player.rate == 0 {
            if pm.time >= s.end - 0.05 || pm.time < s.start { pm.seek(s.start) }
            pm.player.playImmediately(atRate: rate)
        } else {
            pm.player.pause()
        }
        pm.objectWillChange.send()
    }
}
