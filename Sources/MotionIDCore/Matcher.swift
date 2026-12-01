import Foundation

/// A fixed, small-sample baseline. Lower scores indicate more similar motion.
public enum MotionIDEngine {
    public static let algorithmVersion = "gyro-template-v2"
    public static let enrollmentCount = 5
    public static let calibrationCount = 5
    /// Protocol rule, not a matcher setting: a later-session trial starts at least this long
    /// after the participant's last first-session recording.
    public static let laterSessionMinimumGap: TimeInterval = 24 * 60 * 60
    private static let points = 64
    private static let band = 7

    private struct Gesture {
        let source: SensorSource
        let values: [Vector3]
    }

    public static func validate(_ trial: Trial) throws { _ = try prepare(trial) }

    /// A later-session trial needs a new session ID and a start time at least
    /// `laterSessionMinimumGap` after the same person's other recordings. Unenrolled
    /// wearers have no first session to compare against.
    public static func checkLaterSession(_ trial: Trial, against trials: [Trial]) throws {
        guard trial.condition == .laterSession else { return }
        let firstSession = trials.filter {
            $0.participantID == trial.participantID && $0.condition != .laterSession && $0.id != trial.id
        }
        guard let last = firstSession.map(\.startedAt).max() else { return }
        guard !firstSession.contains(where: { $0.sessionID == trial.sessionID }) else {
            throw MotionIDError("Use a new session ID for a later-session recording.")
        }
        let hours = Int(laterSessionMinimumGap / 3600)
        guard trial.startedAt.timeIntervalSince(last) >= laterSessionMinimumGap else {
            throw MotionIDError("A later session must start at least \(hours) hours after this participant's first session.")
        }
    }

    public static func score(_ trial: Trial, claimedID: String, enrollment: [Trial],
                             method: DistanceMethod = .dtw) throws -> Double {
        let templates = enrollment.filter { $0.participantID == claimedID && $0.phase == .enrollment }
        guard templates.count >= enrollmentCount else {
            throw MotionIDError("Record at least five enrollment trials for the claimed participant.")
        }
        guard !templates.contains(where: { $0.id == trial.id || $0.samples == trial.samples }) else {
            throw MotionIDError("An enrollment recording cannot also be a probe.")
        }
        let probe = try prepare(trial)
        let distances = try templates.map { template -> Double in
            let reference = try prepare(template)
            guard reference.source == probe.source else {
                throw MotionIDError("Use the same reported earbud side as enrollment.")
            }
            return distance(probe.values, reference.values, method: method)
        }.sorted()
        guard distances.allSatisfy(\.isFinite) else {
            throw MotionIDError("The motion score was not finite. Retry the recording.")
        }
        return distances.prefix(3).reduce(0, +) / 3
    }

    /// Fits once from enrollment and calibration only. Blinded held-out trials may already be captured.
    public static func calibrate(_ archive: Archive, method: DistanceMethod = .dtw) throws -> Calibration {
        guard archive.schemaVersion == 1 else { throw MotionIDError("Unsupported archive schema.") }
        guard archive.calibration == nil else { throw MotionIDError("Calibration is already frozen. Start a new study to refit.") }
        guard !archive.trials.contains(where: { $0.phase == .evaluation && $0.decision != nil }) else {
            throw MotionIDError("Calibration must finish before any held-out decisions are revealed.")
        }
        guard Set(archive.trials.map(\.id)).count == archive.trials.count else {
            throw MotionIDError("Trial identifiers must be unique.")
        }
        let enrollment = archive.trials.filter { $0.phase == .enrollment }
        let probes = archive.trials.filter { $0.phase == .calibration }
        let people = Set(enrollment.map(\.participantID)).sorted()
        guard people.count >= 2, Set(probes.map(\.participantID)) == Set(people) else {
            throw MotionIDError("Enroll and calibrate at least two participants.")
        }
        for person in people {
            guard enrollment.filter({ $0.participantID == person }).count >= enrollmentCount,
                  probes.filter({ $0.participantID == person }).count >= calibrationCount else {
                throw MotionIDError("Each participant needs five enrollment and five fresh calibration trials.")
            }
        }
        let gestures = try (enrollment + probes).map(prepare)
        guard Set(gestures.map(\.source)).count == 1 else {
            throw MotionIDError("Use one reported earbud side throughout this study.")
        }
        let fittingTrials = enrollment + probes
        for i in fittingTrials.indices {
            for j in fittingTrials.indices where j < i {
                guard fittingTrials[i].samples != fittingTrials[j].samples else {
                    throw MotionIDError("A recording was copied into more than one trial.")
                }
            }
        }
        var genuine: [Double] = []
        var impostor: [Double] = []
        for trial in probes {
            for claim in people {
                let value = try score(trial, claimedID: claim, enrollment: enrollment, method: method)
                if claim == trial.participantID { genuine.append(value) }
                else { impostor.append(value) }
            }
        }
        let observed = Array(Set(genuine + impostor)).sorted()
        // Include the all-reject boundary. Equal error chooses the stricter threshold.
        let candidates = [observed[0].nextDown] + observed
        var best = candidates[0]
        var error = Double.infinity
        for threshold in candidates {
            let far = Double(impostor.filter { $0 <= threshold }.count) / Double(impostor.count)
            let frr = Double(genuine.filter { $0 > threshold }.count) / Double(genuine.count)
            let balanced = (far + frr) / 2
            if balanced < error {
                best = threshold
                error = balanced
            }
        }
        return Calibration(algorithmVersion: algorithmVersion, method: method, threshold: best,
                           enrollmentTrialIDs: enrollment.map(\.id), calibrationTrialIDs: probes.map(\.id),
                           genuineCount: genuine.count, impostorCount: impostor.count, balancedError: error)
    }

    public static func authenticate(_ trial: Trial, in archive: Archive) throws -> Decision {
        guard archive.schemaVersion == 1, let frozen = archive.calibration,
              frozen.algorithmVersion == algorithmVersion, frozen.threshold.isFinite else {
            throw MotionIDError("A compatible frozen calibration is required.")
        }
        guard trial.phase == .evaluation, let claim = trial.claimedID, !claim.isEmpty else {
            throw MotionIDError("Choose a claimed identity for this evaluation trial.")
        }
        let enrollIDs = Set(frozen.enrollmentTrialIDs)
        let calibrationIDs = Set(frozen.calibrationTrialIDs)
        guard enrollIDs.count == frozen.enrollmentTrialIDs.count,
              calibrationIDs.count == frozen.calibrationTrialIDs.count,
              enrollIDs.isDisjoint(with: calibrationIDs),
              !enrollIDs.contains(trial.id), !calibrationIDs.contains(trial.id),
              Set(archive.trials.map(\.id)).count == archive.trials.count else {
            throw MotionIDError("Invalid or overlapping calibration snapshot.")
        }
        let enrollment = archive.trials.filter { enrollIDs.contains($0.id) }
        let calibration = archive.trials.filter { calibrationIDs.contains($0.id) }
        guard enrollment.count == enrollIDs.count, calibration.count == calibrationIDs.count,
              enrollment.allSatisfy({ $0.phase == .enrollment }),
              calibration.allSatisfy({ $0.phase == .calibration }),
              !calibration.contains(where: { $0.samples == trial.samples }) else {
            throw MotionIDError("The probe must be separate from the frozen enrollment and calibration trials.")
        }
        let value = try score(trial, claimedID: claim, enrollment: enrollment, method: frozen.method)
        return Decision(claimedID: claim, score: value, accepted: value <= frozen.threshold,
                        threshold: frozen.threshold, calibrationID: frozen.id)
    }

    private static func prepare(_ trial: Trial) throws -> Gesture {
        guard !trial.participantID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !trial.sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MotionIDError("Participant and session identifiers are required.")
        }
        let samples = trial.samples
        guard samples.count >= 80 else { throw MotionIDError("Too few motion samples. Reconnect the AirPods and retry.") }
        guard samples.allSatisfy({ $0.timestamp.isFinite && $0.rotationRate.finite && $0.rotationRate.length.isFinite && $0.acceleration.finite && $0.attitude.finite }) else {
            throw MotionIDError("The recording contains nonfinite measurements.")
        }
        let source = samples[0].source
        guard source != .unknown, samples.allSatisfy({ $0.source == source }) else {
            throw MotionIDError("The reported earbud side was unknown or changed. Retry with one earbud.")
        }
        for i in 1..<samples.count {
            let step = samples[i].timestamp - samples[i - 1].timestamp
            guard step > 0, step <= 0.12 else {
                throw MotionIDError("The motion stream has duplicate timestamps or a gap over 120 ms. Retry.")
            }
        }
        let start = samples[0].timestamp
        let times = samples.map { $0.timestamp - start }
        let duration = times.last!
        guard (3.5...4.5).contains(duration) else { throw MotionIDError("Record a complete four-second trial.") }
        let quiet = samples.enumerated().filter { times[$0.offset] < 0.4 }.map { $0.element.rotationRate }
        guard quiet.count >= 5,
              sqrt(quiet.reduce(0) { $0 + $1.length * $1.length } / Double(quiet.count)) <= 0.2 else {
            throw MotionIDError("Keep your head still for the first half-second, then nod twice.")
        }
        let bias = quiet.reduce(Vector3.zero, +) * (1 / Double(quiet.count))
        let rotation = samples.map { $0.rotationRate - bias }
        let afterBaseline = rotation.indices.filter { times[$0] >= 0.4 }
        let active = afterBaseline.filter { rotation[$0].length > 0.15 }
        // The peak must come from the gesture, not from a brief twitch inside the baseline.
        let peak = afterBaseline.map { rotation[$0].length }.max() ?? 0
        guard let first = active.first, let last = active.last,
              times[last] - times[first] >= 0.35,
              peak >= 0.3 else {
            throw MotionIDError("Not enough motion. Keep still briefly, then make two natural nods.")
        }
        let lower = max(0.4, times[first] - 0.1)
        let upper = min(duration, times[last] + 0.1)
        var values: [Vector3] = []
        var j = 0
        for k in 0..<points {
            let time = lower + (upper - lower) * Double(k) / Double(points - 1)
            while j + 1 < times.count - 1 && times[j + 1] < time { j += 1 }
            let fraction = (time - times[j]) / (times[j + 1] - times[j])
            values.append(rotation[j] * (1 - fraction) + rotation[j + 1] * fraction)
        }
        return Gesture(source: source, values: values)
    }

    private static func distance(_ a: [Vector3], _ b: [Vector3], method: DistanceMethod) -> Double {
        if method == .euclidean {
            return zip(a, b).reduce(0) { $0 + ($1.0 - $1.1).length } / Double(points)
        }
        var previous = Array(repeating: Double.infinity, count: points + 1)
        previous[0] = 0
        for i in 1...points {
            var current = Array(repeating: Double.infinity, count: points + 1)
            for j in max(1, i - band)...min(points, i + band) {
                current[j] = (a[i - 1] - b[j - 1]).length + min(previous[j - 1], previous[j], current[j - 1])
            }
            previous = current
        }
        return previous[points] / Double(2 * points)
    }
}
