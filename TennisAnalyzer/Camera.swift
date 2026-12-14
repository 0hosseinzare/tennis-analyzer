import AVFoundation
import UIKit

/// Camera with live skeleton and recording (AVAssetWriter), all on the phone.
final class Camera: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    @Published var pose: PoseFrame?
    @Published var recording = false
    @Published var strokeCount = 0
    @Published var fps: Double = 30
    @Published var denied = false
    @Published var videoSize = CGSize(width: 1080, height: 1920)

    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "camera")
    private let visionQueue = DispatchQueue(label: "vision")
    private let detector = PoseDetector()
    private var busy = false
    private var configured = false

    // Recording state (touched on `queue` only).
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var startTime: CMTime?
    private var frames: [PoseFrame] = []
    private var fileName = ""
    private var leftHanded = false
    private var lastCount = 0.0
    private var isRec = false
    private var lastSize = CGSize(width: 1080, height: 1920)

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                if ok { self.configureAndRun() } else { DispatchQueue.main.async { self.denied = true } }
            }
        default: denied = true
        }
    }

    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    private func configureAndRun() {
        queue.async {
            if !self.configured { self.configure() }
            if !self.session.isRunning { self.session.startRunning() }
        }
    }

    private func configure() {
        configured = true
        session.beginConfiguration()
        session.sessionPreset = .inputPriority
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let inp = try? AVCaptureDeviceInput(device: device), session.canAddInput(inp) else {
            session.commitConfiguration(); return
        }
        session.addInput(inp)

        // Prefer 1080p at the highest frame rate up to 60.
        var best: (AVCaptureDevice.Format, Double)?
        for f in device.formats {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            guard d.width == 1920, d.height == 1080 else { continue }
            let r = min(60, f.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
            if best == nil || r > best!.1 { best = (f, r) }
        }
        if let b = best, (try? device.lockForConfiguration()) != nil {
            let f = b.0, r = b.1
            device.activeFormat = f
            let dur = CMTime(value: 1, timescale: CMTimeScale(r))
            device.activeVideoMinFrameDuration = dur
            device.activeVideoMaxFrameDuration = dur
            device.unlockForConfiguration()
            DispatchQueue.main.async { self.fps = r }
        }

        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        if let c = output.connection(with: .video) {
            if c.isVideoRotationAngleSupported(90) { c.videoRotationAngle = 90 }
            if c.isVideoStabilizationSupported { c.preferredVideoStabilizationMode = .standard }
        }
        session.commitConfiguration()
    }

    // MARK: Recording

    func startRecording(leftHanded: Bool) {
        queue.async {
            self.frames = []
            self.startTime = nil
            self.lastCount = 0
            self.leftHanded = leftHanded
            self.fileName = "tennis-\(Int(Date().timeIntervalSince1970)).mov"
            self.writer = nil
            self.input = nil
            self.isRec = true
            DispatchQueue.main.async { self.recording = true; self.strokeCount = 0 }
        }
    }

    func stopRecording(done: @escaping (Session?) -> Void) {
        queue.async {
            self.isRec = false
            let name = self.fileName
            let size = self.lastSize
            let left = self.leftHanded
            guard let writer = self.writer, let input = self.input else {
                DispatchQueue.main.async { self.recording = false; done(nil) }
                return
            }
            self.writer = nil
            self.input = nil
            self.startTime = nil
            input.markAsFinished()
            writer.finishWriting {
                // Wait for Vision to finish frames already in flight, then collect them.
                self.visionQueue.async {
                    self.queue.async {
                        let all = self.frames.sorted { $0.t < $1.t }
                        let s = Session(videoFile: name, videoSize: size, leftHanded: left,
                                        frames: all, strokes: Analyzer.strokes(all, leftHanded: left))
                        DispatchQueue.main.async {
                            self.recording = false
                            done(writer.status == .completed ? s : nil)
                        }
                    }
                }
            }
        }
    }

    // MARK: Frames

    func captureOutput(_ output: AVCaptureOutput, didOutput sb: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let px = CMSampleBufferGetImageBuffer(sb) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        let size = CGSize(width: CVPixelBufferGetWidth(px), height: CVPixelBufferGetHeight(px))
        if size != lastSize {
            lastSize = size
            DispatchQueue.main.async { self.videoSize = size }
        }

        var t = -1.0
        if isRec {
            if writer == nil { makeWriter(size: size, at: pts) }
            if let input, input.isReadyForMoreMediaData { input.append(sb) }
            if let st = startTime { t = (pts - st).seconds }
        }

        guard !busy else { return }
        busy = true
        let rec = t >= 0
        visionQueue.async {
            let p = self.detector.detect(px, orientation: .up, time: max(0, t))
            self.queue.async {
                self.busy = false
                if rec, let p { self.frames.append(p) }
                if rec, self.isRec, t - self.lastCount > 1 {
                    self.lastCount = t
                    let n = Analyzer.strokes(self.frames, leftHanded: self.leftHanded).count
                    DispatchQueue.main.async { self.strokeCount = n }
                }
            }
            DispatchQueue.main.async { self.pose = p }
        }
    }

    private func makeWriter(size: CGSize, at pts: CMTime) {
        let url = Store.dir.appendingPathComponent(fileName)
        guard let w = try? AVAssetWriter(outputURL: url, fileType: .mov) else { return }
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height)
        ])
        i.expectsMediaDataInRealTime = true
        guard w.canAdd(i) else { return }
        w.add(i)
        w.startWriting()
        w.startSession(atSourceTime: pts)
        writer = w
        input = i
        startTime = pts
    }
}
