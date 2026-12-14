import SwiftUI
import AVFoundation

/// Draws the skeleton (and an optional wrist trail) over a picture of `videoSize`
/// shown aspect-fit in the available space.
struct SkeletonOverlay: View {
    var pose: PoseFrame?
    var videoSize: CGSize
    var hitting: J
    var trail: [CGPoint] = []

    var body: some View {
        Canvas { ctx, size in
            let r = AVMakeRect(aspectRatio: videoSize, insideRect: CGRect(origin: .zero, size: size))
            func pt(_ p: CGPoint) -> CGPoint { CGPoint(x: r.minX + p.x * r.width, y: r.minY + p.y * r.height) }

            if trail.count > 1 {
                var path = Path()
                path.addLines(trail.map(pt))
                ctx.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            guard let pose else { return }
            for (a, b) in bones {
                guard let p = pose[a], let q = pose[b] else { continue }
                var path = Path()
                path.move(to: pt(p)); path.addLine(to: pt(q))
                ctx.stroke(path, with: .color(.green.opacity(0.9)), lineWidth: 3)
            }
            for j in J.allCases {
                guard let p = pose[j] else { continue }
                let c = pt(p)
                let rad: CGFloat = j == hitting ? 7 : 4
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)),
                         with: .color(j == hitting ? .yellow : .white))
            }
        }
        .allowsHitTesting(false)
        .environment(\.layoutDirection, .leftToRight)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    class V: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
    func makeUIView(context: Context) -> V {
        let v = V()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspect
        if let c = v.preview.connection, c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
        return v
    }
    func updateUIView(_ v: V, context: Context) {
        if let c = v.preview.connection, c.isVideoRotationAngleSupported(90), c.videoRotationAngle != 90 {
            c.videoRotationAngle = 90
        }
    }
}

struct RecordView: View {
    let leftHanded: Bool
    let done: (Session?) -> Void
    @StateObject private var cam = Camera()
    @State private var saving = false
    @State private var elapsed = 0
    let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            CameraPreview(session: cam.session).ignoresSafeArea()
            SkeletonOverlay(pose: cam.pose, videoSize: cam.videoSize,
                            hitting: leftHanded ? .lWrist : .rWrist)
                .ignoresSafeArea()

            VStack {
                HStack {
                    Button {
                        if cam.recording { toggle() } else { cam.stop(); done(nil) }
                    } label: {
                        Image(systemName: "xmark").font(.title2).padding(12)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(Int(cam.fps)) fps").font(.caption)
                        if cam.recording {
                            Text(String(format: "%d:%02d", elapsed / 60, elapsed % 60)).monospacedDigit()
                            Text("ضربه‌ها: \(cam.strokeCount)").bold()
                        }
                    }
                    .padding(10)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
                .padding()
                Spacer()
                if cam.pose == nil && !cam.denied {
                    Text("کل بدن باید در کادر باشد").padding(8)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if cam.denied {
                    Text("دسترسی به دوربین داده نشده. از Settings اجازه بده.").padding(8)
                        .background(.red.opacity(0.7), in: Capsule())
                }
                Button(action: toggle) {
                    ZStack {
                        Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                        RoundedRectangle(cornerRadius: cam.recording ? 8 : 32)
                            .fill(.red).frame(width: cam.recording ? 34 : 64, height: cam.recording ? 34 : 64)
                    }
                }
                .disabled(saving || cam.denied)
                .padding(.bottom, 30)
            }
            .environment(\.layoutDirection, .leftToRight)

            if saving {
                ProgressView("در حال ذخیره و تحلیل…").padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .onReceive(timer) { _ in if cam.recording { elapsed += 1 } }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            cam.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            cam.stop()
        }
    }

    func toggle() {
        if cam.recording {
            saving = true
            cam.stopRecording { s in
                saving = false
                cam.stop()
                done(s)
            }
        } else {
            elapsed = 0
            cam.startRecording(leftHanded: leftHanded)
        }
    }
}
