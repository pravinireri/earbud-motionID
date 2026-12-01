import CoreMotion
import Combine
import Foundation
import MotionIDCore

@MainActor
final class MotionRecorder: NSObject, ObservableObject, CMHeadphoneMotionManagerDelegate {
    @Published private(set) var status = "Connect your AirPods, then enable motion."
    @Published private(set) var busy = false
    @Published private(set) var streaming = false
    @Published private(set) var source: SensorSource = .unknown

    private let manager = CMHeadphoneMotionManager()
    private var samples: [MotionSample] = []
    private var recording = false
    private var task: Task<Void, Never>?
    private var lastArrival: TimeInterval = 0
    private var streamGeneration = 0
    private var completion: (([MotionSample], String?) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
    }

    func connect() {
        guard !busy else { return }
        switch CMHeadphoneMotionManager.authorizationStatus() {
        case .denied, .restricted:
            status = "Allow Motion & Fitness access in Settings, then retry."
            return
        default: break
        }
        guard manager.isDeviceMotionAvailable else {
            status = "Headphone motion is unavailable. Wear a connected, supported earbud and retry."
            return
        }
        manager.stopDeviceMotionUpdates()
        streamGeneration += 1
        let generation = streamGeneration
        manager.startConnectionStatusUpdates()
        lastArrival = 0
        status = "Waiting for AirPods motion…"
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            Task { @MainActor in
                guard let self, self.streamGeneration == generation else { return }
                if let error {
                    self.stop(reason: "Motion error: \(error.localizedDescription)")
                    return
                }
                guard let motion else { return }
                self.receive(motion)
            }
        }
    }

    func capture(completion: @escaping ([MotionSample], String?) -> Void) {
        guard !busy else { return }
        guard streaming, ProcessInfo.processInfo.systemUptime - lastArrival < 0.3 else {
            status = "No recent motion samples. Enable motion and retry."
            completion([], status)
            return
        }
        busy = true
        samples = []
        self.completion = completion
        task = Task { [weak self] in
            guard let self else { return }
            for second in (1...2).reversed() {
                self.status = "Get ready: \(second)"
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
            }
            guard self.recent else {
                self.finish(reason: "Motion stopped before recording.")
                return
            }
            self.recording = true
            self.status = "Hold still."
            for tick in 0..<40 {
                do { try await Task.sleep(nanoseconds: 100_000_000) }
                catch { return }
                guard self.recent else {
                    self.finish(reason: "Motion stream stalled.")
                    return
                }
                if tick == 4 { self.status = "Nod twice naturally, then hold still." }
            }
            self.finish(reason: nil)
        }
    }

    func stop(reason: String) {
        task?.cancel()
        task = nil
        streamGeneration += 1
        lastArrival = 0
        manager.stopDeviceMotionUpdates()
        manager.stopConnectionStatusUpdates()
        streaming = false
        source = .unknown
        if busy { finish(reason: reason) }
        status = reason
    }

    nonisolated func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor [weak self] in
            if self?.busy == false { self?.status = "AirPods connected. Enable motion to begin." }
        }
    }

    nonisolated func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        Task { @MainActor [weak self] in self?.stop(reason: "AirPods disconnected. Retry the recording.") }
    }

    private var recent: Bool {
        ProcessInfo.processInfo.systemUptime - lastArrival < 0.5
    }

    private func receive(_ motion: CMDeviceMotion) {
        lastArrival = ProcessInfo.processInfo.systemUptime
        streaming = true
        let side: SensorSource
        switch motion.sensorLocation {
        case .headphoneLeft: side = .left
        case .headphoneRight: side = .right
        default: side = .unknown
        }
        source = side
        if !busy { status = "Motion ready · source: \(side.rawValue)" }
        guard recording else { return }
        samples.append(MotionSample(
            timestamp: motion.timestamp,
            rotationRate: Vector3(x: motion.rotationRate.x, y: motion.rotationRate.y, z: motion.rotationRate.z),
            acceleration: Vector3(x: motion.userAcceleration.x, y: motion.userAcceleration.y, z: motion.userAcceleration.z),
            attitude: Vector3(x: motion.attitude.yaw, y: motion.attitude.pitch, z: motion.attitude.roll),
            source: side
        ))
    }

    private func finish(reason: String?) {
        recording = false
        busy = false
        task = nil
        status = reason ?? "Recording complete."
        let callback = completion
        completion = nil
        callback?(samples, reason)
        samples = []
    }
}
