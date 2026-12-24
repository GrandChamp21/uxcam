import AVFoundation
import CoreImage
import SwiftUI

/// Runs the camera, reads the game a few times a second, and keeps the current hand and its analysis.
@MainActor
final class CameraModel: NSObject, ObservableObject {
    let session = AVCaptureSession()

    @Published var cards: [Int?] = Array(repeating: nil, count: 5)
    @Published var holds: [Engine.Hold] = []
    @Published var analyzing = false
    @Published var frozen = false
    @Published var detectedTotal: Int?
    @Published var status = "Point the camera at the game"
    @Published var cameraDenied = false

    private nonisolated let videoQueue = DispatchQueue(label: "uxcam.video")
    private nonisolated let workQueue = DispatchQueue(label: "uxcam.work", qos: .userInitiated)
    private nonisolated let gate = FrameGate()
    private nonisolated let ciContext = CIContext()
    private nonisolated let recognizer = Recognizer()

    private var lastSeen: [Int] = []
    private var stableCount = 0
    private var cache: [String: [Engine.Hold]] = [:]

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: configure()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                Task { @MainActor in if ok { self.configure() } else { self.cameraDenied = true } }
            }
        default: cameraDenied = true
        }
    }

    private func configure() {
        guard session.inputs.isEmpty else { return }
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration(); status = "No camera available"; return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) { session.addOutput(output) }
        if let conn = output.connection(with: .video), conn.isVideoOrientationSupported { conn.videoOrientation = .portrait }
        session.commitConfiguration()
        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
            device.unlockForConfiguration()
        }
        workQueue.async { [session] in session.startRunning() }
    }

    // MARK: results from the reader
    fileprivate func handle(_ rec: Recognition) {
        if !rec.multipliers.isEmpty {
            detectedTotal = rec.multipliers.reduce(0, +) + max(0, 3 - rec.multipliers.count)
        }
        guard !frozen else { return }
        guard rec.cards.count == 5 else {
            if cards.allSatisfy({ $0 == nil }) { status = "Looking for 5 cards… fill the screen with the game" }
            stableCount = 0
            return
        }
        if rec.cards == lastSeen { stableCount += 1 } else { lastSeen = rec.cards; stableCount = 1 }
        // need the same 5 cards on two reads in a row, so a half-drawn deal is ignored
        if stableCount >= 2, rec.cards != cards.compactMap({ $0 }) { setHand(rec.cards) }
    }

    // MARK: manual edits
    func setCard(_ index: Int, to code: Int?) {
        frozen = true
        var c = cards
        if let code, let other = c.firstIndex(of: code), other != index { c[other] = nil }
        c[index] = code
        cards = c
        if c.allSatisfy({ $0 != nil }) { analyze(c.compactMap { $0 }) } else { holds = [] }
    }

    func newHand() {
        cards = Array(repeating: nil, count: 5); holds = []; lastSeen = []; stableCount = 0; frozen = false
        status = "Point the camera at the game"
    }

    private func setHand(_ h: [Int]) {
        cards = h.map { Optional($0) }
        analyze(h)
    }

    private func analyze(_ h: [Int]) {
        let key = h.map(String.init).joined(separator: ",")
        if let c = cache[key] { holds = c; return }
        analyzing = true; holds = []
        workQueue.async {
            let res = Engine.analyze(h)
            Task { @MainActor in
                self.cache[key] = res
                if self.cards.compactMap({ $0 }) == h { self.holds = res }
                self.analyzing = false
            }
        }
    }
}

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        let now = Date()
        guard !gate.busy, now.timeIntervalSince(gate.last) > 0.3, let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        gate.busy = true; gate.last = now
        let ci = CIImage(cvPixelBuffer: pb)
        guard let cg = ciContext.createCGImage(ci, from: ci.extent) else { gate.busy = false; return }
        let rec = recognizer.recognize(cg)
        gate.busy = false
        Task { @MainActor in self.handle(rec) }
    }
}

/// Frame throttle, touched only on the camera's video queue.
final class FrameGate {
    var busy = false
    var last = Date.distantPast
}
