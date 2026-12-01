import Foundation
import Combine
import Darwin
import MotionIDCore

struct StudyMetadata: Codable {
    var deviceModel = Self.hardwareModel
    var osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    var appVersion = "1.0"
    var airPodsModel = "AirPods Pro 3"
    var airPodsFirmware = "unknown"
    var wearingConfiguration = "Left earbud only; right in case"

    private static var hardwareModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafePointer(to: &system.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
    }
}

struct FailedAttempt: Codable, Identifiable {
    var id = UUID()
    var date = Date()
    var participantID: String
    var claimedID: String?
    var sessionID: String
    var phase: TrialPhase
    var condition: TrialCondition
    var reason: String
    var sampleCount: Int
    var samples: [MotionSample]
    var metadata: StudyMetadata
    var elapsedSeconds: Double
}

struct TrialTiming: Codable {
    var startedAt: Date
    var completedAt: Date
    var elapsedSeconds: Double
}

struct StudyDocument: Codable {
    var archive = Archive()
    var metadata = StudyMetadata()
    var trialMetadata: [String: StudyMetadata] = [:]
    var trialTimings: [String: TrialTiming] = [:]
    var failedAttempts: [FailedAttempt] = []
}

@MainActor
final class StudyStore: ObservableObject {
    @Published private(set) var document = StudyDocument()
    @Published private(set) var error: String?
    @Published private(set) var available = false
    let fileURL: URL

    init() {
        fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MotionID", isDirectory: true)
            .appendingPathComponent("motionid-study.json")
        do {
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let decoder = JSONDecoder()
                decoder.nonConformingFloatDecodingStrategy = .convertFromString(
                    positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
                document = try decoder.decode(StudyDocument.self, from: Data(contentsOf: fileURL))
                guard document.archive.schemaVersion == 1 else {
                    throw StoreError.message("This study uses an unsupported file version.")
                }
            } else {
                try write(document)
            }
            available = true
        } catch {
            self.error = "Could not open the saved study: \(error.localizedDescription)"
        }
    }

    var identities: [String] {
        Array(Set(document.archive.trials.filter { $0.phase == .enrollment }.map(\.participantID))).sorted()
    }

    func count(_ participant: String, phase: TrialPhase) -> Int {
        document.archive.trials.filter { $0.participantID == participant && $0.phase == phase }.count
    }

    func saveMetadata(_ metadata: StudyMetadata) throws {
        var next = document
        next.metadata = metadata
        try commit(next)
    }

    func add(_ trial: Trial, metadata: StudyMetadata, timing: TrialTiming) throws -> Decision? {
        guard available else { throw StoreError.message("The saved study is unavailable.") }
        var trial = trial
        try MotionIDEngine.validate(trial)
        if let expected = document.archive.trials.first?.samples.first?.source,
           trial.samples.first?.source != expected {
            throw StoreError.message("Use the same reported earbud side as the earlier study recordings.")
        }
        if trial.condition == .laterSession,
           document.archive.trials.contains(where: {
               $0.phase == .enrollment && $0.participantID == trial.participantID && $0.sessionID == trial.sessionID
           }) {
            throw StoreError.message("Use a new session ID for a later-session recording.")
        }
        if trial.phase == .evaluation {
            if document.archive.calibration != nil {
                trial.decision = try MotionIDEngine.authenticate(trial, in: document.archive)
            }
        } else {
            guard document.archive.calibration == nil else {
                throw StoreError.message("Enrollment and calibration are frozen. Start a new study to change them.")
            }
            guard trial.condition == .sameFit else {
                throw StoreError.message("Use same fit for enrollment and calibration.")
            }
            guard count(trial.participantID, phase: trial.phase) < 5 else {
                throw StoreError.message("Five recordings for this phase are already saved.")
            }
            if trial.phase == .calibration, count(trial.participantID, phase: .enrollment) < 5 {
                throw StoreError.message("Save five enrollment recordings first.")
            }
        }
        var next = document
        next.archive.trials.append(trial)
        next.metadata = metadata
        next.trialMetadata[trial.id.uuidString] = metadata
        next.trialTimings[trial.id.uuidString] = timing
        try commit(next)
        return trial.decision
    }

    func fail(_ trial: Trial, reason: String, metadata: StudyMetadata, elapsedSeconds: Double) throws {
        var next = document
        next.failedAttempts.append(FailedAttempt(
            participantID: trial.participantID, claimedID: trial.claimedID,
            sessionID: trial.sessionID, phase: trial.phase, condition: trial.condition,
            reason: reason, sampleCount: trial.samples.count, samples: trial.samples,
            metadata: metadata, elapsedSeconds: elapsedSeconds
        ))
        try commit(next)
    }

    func freeze() throws {
        var next = document
        next.archive.calibration = try MotionIDEngine.calibrate(next.archive)
        try commit(next)
    }

    func erase() throws {
        try commit(StudyDocument())
        available = true
    }

    private func commit(_ next: StudyDocument) throws {
        do {
            try write(next)
            document = next
            error = nil
        } catch {
            self.error = "Save failed: \(error.localizedDescription)"
            throw error
        }
    }

    private func write(_ next: StudyDocument) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var protectedDirectory = directory
        try protectedDirectory.setResourceValues(values)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        try encoder.encode(next).write(to: fileURL, options: [.atomic, .completeFileProtection])
    }
}

enum StoreError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case let .message(message) = self { return message }
        return nil
    }
}
