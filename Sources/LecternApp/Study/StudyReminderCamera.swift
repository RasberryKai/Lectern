import AVFoundation
import Foundation
import LecternCore
import Synchronization
import Vision

nonisolated enum StudyFacingSample: Sendable {
    case pose(yaw: Double, pitch: Double)
    case unknown
    case staleFrame
    case noBuiltInCamera
    case stopped
}

@MainActor
protocol StudyFacingInput: AnyObject {
    func start(deliver: @escaping @MainActor @Sendable (StudyFacingSample) -> Void)
    func stop()
}

nonisolated enum StudyCameraPermission: Equatable, Sendable {
    case notDetermined, authorized, unavailable

    @MainActor static var current: Self {
        guard !QAFixture.isQA, Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil else {
            return .unavailable
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        default: return .unavailable
        }
    }

    @MainActor static func request() async -> Self {
        let permission = current
        guard permission == .notDetermined else { return permission }
        _ = await AVCaptureDevice.requestAccess(for: .video)
        return current
    }
}

@MainActor
final class StudyReminderCamera: StudyFacingInput {
    private var capture: StudyCameraCapture?

    func start(deliver: @escaping @MainActor @Sendable (StudyFacingSample) -> Void) {
        stop()
        guard !QAFixture.isQA, StudyCameraPermission.current == .authorized else {
            deliver(.stopped)
            return
        }
        let capture = StudyCameraCapture(deliver: deliver)
        self.capture = capture
        capture.start()
    }

    func stop() {
        capture?.stop()
        capture = nil
    }

    isolated deinit {
        capture?.stop()
    }
}

private nonisolated final class StudyCameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    // Keep capture setup, teardown, and callbacks on one queue, even across Study windows.
    private static let queue = DispatchQueue(label: "com.lectern.study.camera", qos: .userInitiated)
    private static let sampleInterval = Duration.milliseconds(200)
    private static let maximumSampleAge = 0.5

    private let cancelled = Mutex(false)
    private let deliver: @MainActor @Sendable (StudyFacingSample) -> Void
    private var session: AVCaptureSession?
    private var output: AVCaptureVideoDataOutput?
    private var observers: [any NSObjectProtocol] = []
    private var lastAnalysis: ContinuousClock.Instant?

    init(deliver: @escaping @MainActor @Sendable (StudyFacingSample) -> Void) {
        self.deliver = deliver
    }

    private var isCancelled: Bool { cancelled.withLock { $0 } }

    func start() {
        Self.queue.async { self.startCapture() }
    }

    func stop() {
        // Discard pending work immediately while the queue finishes any in-flight call.
        cancelled.withLock { $0 = true }
        Self.queue.async { self.teardown() }
    }

    private func startCapture() {
        guard !isCancelled, !QAFixture.isQA else { return }
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            send(.stopped)
            return
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .unspecified) else {
            send(.noBuiltInCamera)
            return
        }
        guard let input = try? AVCaptureDeviceInput(device: device) else {
            send(.stopped)
            return
        }

        let session = AVCaptureSession()
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddInput(input) else {
            send(.stopped)
            return
        }
        session.addInput(input)
        if session.canSetSessionPreset(.vga640x480) {
            session.sessionPreset = .vga640x480
        } else if session.canSetSessionPreset(.medium) {
            session.sessionPreset = .medium
        }
        guard session.canAddOutput(output) else {
            send(.stopped)
            return
        }
        session.addOutput(output)

        guard !isCancelled, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
            send(.stopped)
            return
        }
        self.session = session
        self.output = output
        output.setSampleBufferDelegate(self, queue: Self.queue)
        let failures: [(Notification.Name, NSObject)] = [
            (AVCaptureSession.runtimeErrorNotification, session),
            (AVCaptureSession.wasInterruptedNotification, session),
            (AVCaptureSession.didStopRunningNotification, session),
            (AVCaptureDevice.wasDisconnectedNotification, device)
        ]
        observers = failures.map { name, source in
            NotificationCenter.default.addObserver(forName: name, object: source, queue: nil) { [weak self] _ in
                Self.queue.async { [weak self] in self?.captureFailed() }
            }
        }
        guard !isCancelled else {
            teardown()
            return
        }
        session.startRunning()
        if isCancelled {
            teardown()
        } else if !session.isRunning {
            captureFailed()
        }
    }

    private func captureFailed() {
        guard session != nil else { return }
        send(.stopped)
        teardown()
    }

    private func teardown() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        session?.stopRunning()
        session = nil
        lastAnalysis = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !isCancelled, let session, session.isRunning else { return }
        let now = ContinuousClock.now
        if let lastAnalysis, now - lastAnalysis < Self.sampleInterval { return }
        lastAnalysis = now

        // Capture timestamps use the session clock. Count time spent waiting for both queues.
        guard let sourceClock = session.synchronizationClock else {
            send(.staleFrame)
            return
        }
        let age = CMTimeSubtract(CMClockGetTime(sourceClock), CMSampleBufferGetPresentationTimeStamp(sampleBuffer)).seconds
        guard age.isFinite, age >= -0.02, age < Self.maximumSampleAge else {
            send(.staleFrame)
            return
        }
        let capturedAt = now - .seconds(max(age, 0))
        let sample = autoreleasepool { Self.analyze(sampleBuffer) }
        send(sample, capturedAt: capturedAt)
    }

    private static func analyze(_ sampleBuffer: CMSampleBuffer) -> StudyFacingSample {
        let request = VNDetectFaceRectanglesRequest()
        request.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cmSampleBuffer: sampleBuffer, orientation: .up)
        guard (try? handler.perform([request])) != nil,
              let faces = request.results, faces.count == 1, let face = faces.first,
              face.confidence >= 0.85,
              face.boundingBox.width >= 0.12, face.boundingBox.height >= 0.15,
              CGRect(x: 0.01, y: 0.01, width: 0.98, height: 0.98).contains(face.boundingBox),
              let yaw = face.yaw?.doubleValue, let pitch = face.pitch?.doubleValue,
              yaw.isFinite, pitch.isFinite else {
            return .unknown
        }
        return .pose(yaw: yaw * 180 / .pi, pitch: pitch * 180 / .pi)
    }

    private func send(_ sample: StudyFacingSample, capturedAt: ContinuousClock.Instant? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isCancelled else { return }
            if let capturedAt, ContinuousClock.now - capturedAt >= .seconds(Self.maximumSampleAge) {
                self.deliver(.staleFrame)
            } else {
                self.deliver(sample)
            }
        }
    }
}
