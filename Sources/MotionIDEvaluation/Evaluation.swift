import Foundation
import MotionIDCore

public struct EvaluationError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(message: String) { self.message = message }
}

func fail(_ message: String) -> EvaluationError { EvaluationError(message: message) }

public struct SavedFailure: Codable {
    public let participantID: String?
    public let claimedID: String?
    public let sessionID: String?
    public let phase: String?
    public let condition: String?
    public let reason: String
}

public struct InvalidTrial: Codable {
    public let trialID: UUID
    public let participantID: String
    public let claimedID: String?
    public let sessionID: String
    public let condition: String
    public let reason: String
}

public struct ScoreRow: Codable {
    public let trialID: UUID
    public let participantID: String
    public let claimedID: String
    public let sessionID: String
    public let condition: String
    public let method: String
    public let genuine: Bool
    public let score: Double
    public let threshold: Double
    public let accepted: Bool
    public let computationMs: Double
}

public struct Rates: Codable {
    public let genuineComparisons: Int
    public let falseRejects: Int
    public let impostorComparisons: Int
    public let falseAccepts: Int
    public let falseRejectRate: Double?
    public let falseAcceptRate: Double?

    init(_ rows: [ScoreRow]) {
        genuineComparisons = rows.filter(\.genuine).count
        falseRejects = rows.filter { $0.genuine && !$0.accepted }.count
        impostorComparisons = rows.count - genuineComparisons
        falseAccepts = rows.filter { !$0.genuine && $0.accepted }.count
        falseRejectRate = genuineComparisons == 0 ? nil : Double(falseRejects) / Double(genuineComparisons)
        falseAcceptRate = impostorComparisons == 0 ? nil : Double(falseAccepts) / Double(impostorComparisons)
    }
}

public struct Latency: Codable {
    public let meanMs: Double?
    public let medianMs: Double?
    public let maximumMs: Double?

    init(_ rows: [ScoreRow]) {
        let values = rows.map(\.computationMs)
        meanMs = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        maximumMs = values.max()
        medianMs = medianValue(values)
    }
}

public struct MethodReport: Codable {
    public let method: String
    public let threshold: Double
    public let overall: Rates
    public let byCondition: [String: Rates]
    public let bySession: [String: Rates]
    public let byParticipant: [String: Rates]
    public let computationLatency: Latency

    init(method: DistanceMethod, threshold: Double, rows: [ScoreRow]) {
        self.method = method.rawValue
        self.threshold = threshold
        overall = Rates(rows)
        byCondition = Dictionary(grouping: rows, by: \.condition).mapValues(Rates.init)
        bySession = Dictionary(grouping: rows, by: \.sessionID).mapValues(Rates.init)
        byParticipant = Dictionary(grouping: rows, by: \.participantID).mapValues(Rates.init)
        computationLatency = Latency(rows)
    }
}

public struct Report: Codable {
    public let generatedAt: Date
    public let algorithmVersion: String
    public let calibrationID: UUID
    public let calibrationGenuineComparisons: Int
    public let calibrationImpostorComparisons: Int
    public let calibrationBalancedError: Double
    public let enrollmentParticipants: [String]
    public let evaluationParticipants: [String]
    public let enrollmentTrials: Int
    public let calibrationTrials: Int
    public let evaluationTrials: Int
    public let validEvaluationTrials: Int
    public let invalidTrials: [InvalidTrial]
    public let savedFailedAttempts: [SavedFailure]
    public let savedFailuresByPhase: [String: Int]
    public let methods: [MethodReport]
    public let onlineDecisions: MethodReport?
    public let warnings: [String]
    public let interpretation: [String]
}

/// Reads an app export (`{"archive": …, "failedAttempts": […]}`) or a bare archive.
public func loadExport(_ data: Data) throws -> (Archive, [SavedFailure]) {
    let object = try JSONSerialization.jsonObject(with: data)
    guard let root = object as? [String: Any] else { throw fail("Expected a JSON object.") }
    let archiveData = try root["archive"].map { try JSONSerialization.data(withJSONObject: $0) } ?? data
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let archive: Archive
    do {
        archive = try decoder.decode(Archive.self, from: archiveData)
    } catch {
        // Also accept Foundation's default date encoding, which the app uses.
        decoder.dateDecodingStrategy = .deferredToDate
        archive = try decoder.decode(Archive.self, from: archiveData)
    }
    let failures = (root["failedAttempts"] as? [[String: Any]] ?? []).map { item in
        SavedFailure(participantID: item["participantID"] as? String,
                     claimedID: item["claimedID"] as? String,
                     sessionID: item["sessionID"] as? String,
                     phase: item["phase"] as? String,
                     condition: item["condition"] as? String,
                     reason: item["reason"] as? String ?? item["message"] as? String ?? "Unspecified failure")
    }
    return (archive, failures)
}

func snapshot(_ archive: Archive, calibration: Calibration) throws -> [Trial] {
    guard archive.schemaVersion == 1 else { throw fail("Unsupported archive schema: \(archive.schemaVersion).") }
    guard calibration.algorithmVersion == MotionIDEngine.algorithmVersion else {
        throw fail("Calibration algorithm differs from this executable. Use the matching source revision.")
    }
    guard calibration.method == .dtw, calibration.threshold.isFinite else {
        throw fail("Expected a finite frozen DTW threshold.")
    }
    guard Set(archive.trials.map(\.id)).count == archive.trials.count else {
        throw fail("Duplicate trial IDs; evaluation stopped.")
    }
    let enrollmentIDs = Set(calibration.enrollmentTrialIDs)
    let calibrationIDs = Set(calibration.calibrationTrialIDs)
    guard enrollmentIDs.count == calibration.enrollmentTrialIDs.count,
          calibrationIDs.count == calibration.calibrationTrialIDs.count,
          enrollmentIDs.isDisjoint(with: calibrationIDs) else {
        throw fail("Enrollment and calibration snapshots contain duplicate or overlapping IDs.")
    }
    let indexed = Dictionary(uniqueKeysWithValues: archive.trials.map { ($0.id, $0) })
    for id in enrollmentIDs {
        guard indexed[id]?.phase == .enrollment else { throw fail("Missing or mislabeled enrollment snapshot trial: \(id).") }
    }
    for id in calibrationIDs {
        guard indexed[id]?.phase == .calibration else { throw fail("Missing or mislabeled calibration snapshot trial: \(id).") }
    }
    return archive.trials.filter { enrollmentIDs.contains($0.id) || calibrationIDs.contains($0.id) }
}

/// Scores held-out trials with the frozen app calibration and an independently calibrated baseline.
public func evaluate(_ archive: Archive, failures: [SavedFailure]) throws -> (Report, [ScoreRow]) {
    guard let calibration = archive.calibration else {
        throw fail("Freeze calibration in the app before evaluation, or use --pilot for uncalibrated engineering recordings.")
    }
    let frozen = try snapshot(archive, calibration: calibration)
    let enrollment = frozen.filter { $0.phase == .enrollment }
    let claims = Set(enrollment.map(\.participantID)).sorted()
    let baseline = try MotionIDEngine.calibrate(Archive(trials: frozen), method: .euclidean)
    let evaluation = archive.trials.filter { $0.phase == .evaluation }
    var warnings: [String] = []
    if evaluation.isEmpty { warnings.append("No evaluation trials; this report contains no test performance.") }
    if !evaluation.contains(where: { $0.condition == .laterSession }) {
        warnings.append("No later-session trials; across-session reliability remains untested.")
    }
    let frozenIDs = Set(frozen.map(\.id))
    let unused = archive.trials.filter { $0.phase != .evaluation && !frozenIDs.contains($0.id) }
    if !unused.isEmpty { warnings.append("Ignored \(unused.count) enrollment/calibration trials outside the frozen snapshot.") }
    var invalid: [InvalidTrial] = []
    var rows: [ScoreRow] = []
    var onlineRows: [ScoreRow] = []
    var validCount = 0
    var previousTrials = frozen
    for trial in evaluation {
        guard !frozenIDs.contains(trial.id) else { throw fail("Test trial overlaps the frozen snapshot.") }
        guard !previousTrials.contains(where: { $0.samples == trial.samples }) else {
            throw fail("Evaluation trial \(trial.id) copies another recording's samples.")
        }
        previousTrials.append(trial)
        if let decision = trial.decision, decision.calibrationID != calibration.id {
            throw fail("An evaluation decision refers to a different calibration snapshot.")
        }
        do {
            try MotionIDEngine.checkLaterSession(trial, against: archive.trials)
        } catch {
            throw fail("Later-session trial \(trial.id) breaks the session rule: \(error.localizedDescription)")
        }
        do {
            try MotionIDEngine.validate(trial)
            // Verify source compatibility before counting the trial as acquired.
            _ = try MotionIDEngine.score(trial, claimedID: claims[0], enrollment: enrollment)
        } catch {
            if trial.decision != nil {
                throw fail("Previously scored trial \(trial.id) now fails acquisition validation: \(error.localizedDescription)")
            }
            invalid.append(InvalidTrial(trialID: trial.id, participantID: trial.participantID,
                                        claimedID: trial.claimedID, sessionID: trial.sessionID,
                                        condition: trial.condition.rawValue, reason: error.localizedDescription))
            continue
        }
        validCount += 1
        for (method, threshold) in [(DistanceMethod.dtw, calibration.threshold), (.euclidean, baseline.threshold)] {
            for claim in claims {
                let start = ProcessInfo.processInfo.systemUptime
                let score = try MotionIDEngine.score(trial, claimedID: claim, enrollment: enrollment, method: method)
                let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1_000
                rows.append(ScoreRow(trialID: trial.id, participantID: trial.participantID, claimedID: claim,
                                     sessionID: trial.sessionID, condition: trial.condition.rawValue,
                                     method: method.rawValue, genuine: trial.participantID == claim,
                                     score: score, threshold: threshold, accepted: score <= threshold,
                                     computationMs: elapsed))
            }
        }
        if let saved = trial.decision {
            guard saved.claimedID == trial.claimedID,
                  saved.threshold == calibration.threshold,
                  let row = rows.last(where: { $0.trialID == trial.id && $0.method == "dtw" && $0.claimedID == saved.claimedID }),
                  saved.score.isFinite,
                  abs(saved.score - row.score) <= max(1e-9, abs(row.score) * 1e-6),
                  saved.accepted == row.accepted else {
                throw fail("Saved online decision for trial \(trial.id) differs from the frozen scorer.")
            }
            onlineRows.append(row)
        }
    }
    let methods = [(DistanceMethod.dtw, calibration.threshold), (.euclidean, baseline.threshold)].map { method, threshold in
        MethodReport(method: method, threshold: threshold, rows: rows.filter { $0.method == method.rawValue })
    }
    let report = Report(generatedAt: Date(), algorithmVersion: calibration.algorithmVersion,
                        calibrationID: calibration.id,
                        calibrationGenuineComparisons: calibration.genuineCount,
                        calibrationImpostorComparisons: calibration.impostorCount,
                        calibrationBalancedError: calibration.balancedError,
                        enrollmentParticipants: claims,
                        evaluationParticipants: Set(evaluation.map(\.participantID)).sorted(),
                        enrollmentTrials: enrollment.count, calibrationTrials: frozen.count - enrollment.count,
                        evaluationTrials: evaluation.count, validEvaluationTrials: validCount,
                        invalidTrials: invalid, savedFailedAttempts: failures,
                        savedFailuresByPhase: Dictionary(grouping: failures, by: { $0.phase ?? "unknown" }).mapValues(\.count),
                        methods: methods,
                        onlineDecisions: onlineRows.isEmpty ? nil : MethodReport(method: .dtw, threshold: calibration.threshold, rows: onlineRows),
                        warnings: warnings,
                        interpretation: [
                            "All-claim offline comparisons: each valid trial is scored against every enrolled identity.",
                            "onlineDecisions includes only saved app decisions for the actually selected claimed identity, verified against the frozen scorer.",
                            "FAR and FRR are conditional on acquisition; invalid trials and saved retries are reported separately.",
                            "Ordinary impostor comparisons are not a controlled imitation-attack study.",
                            "Trials, sessions and comparisons from the same person are correlated; comparison counts are not participant counts.",
                            "Thresholds use enrollment/calibration only. No threshold or equal-error rate is fitted on test data.",
                            "Latency measures one score computation on this computer, excluding recording, UI, storage and user time."
                        ])
    return (report, rows)
}

public func scoresCSV(_ rows: [ScoreRow]) -> String {
    let header = "trial_id,participant_id,claimed_id,session_id,condition,method,genuine,score,threshold,accepted,computation_ms"
    return ([header] + rows.map { row in
        [row.trialID.uuidString, row.participantID, row.claimedID, row.sessionID, row.condition,
         row.method, String(row.genuine), String(row.score), String(row.threshold),
         String(row.accepted), String(row.computationMs)].map(quote).joined(separator: ",")
    }).joined(separator: "\n") + "\n"
}

// MARK: - Engineering pilot (no calibration, no thresholds)

public struct AcquisitionRow: Codable {
    public let trialID: UUID
    public let participantID: String
    public let sessionID: String
    public let phase: String
    public let condition: String
    public let sampleCount: Int
    public let durationSeconds: Double?
    public let medianIntervalMs: Double?
    public let maximumIntervalMs: Double?
    public let valid: Bool
    public let reason: String?
}

public struct PilotScoreRow: Codable {
    public let trialID: UUID
    public let participantID: String
    public let claimedID: String
    public let condition: String
    public let method: String
    public let genuine: Bool
    public let score: Double
}

public struct ScoreSummary: Codable {
    public let count: Int
    public let minimum: Double
    public let median: Double
    public let maximum: Double

    init?(_ values: [Double]) {
        guard let low = values.min(), let high = values.max(), let middle = medianValue(values) else { return nil }
        count = values.count; minimum = low; self.median = middle; maximum = high
    }
}

public struct PilotReport: Codable {
    public let generatedAt: Date
    public let algorithmVersion: String
    /// Imported trials plus failed imports; the denominator for acquisition success.
    public let attempts: Int
    public let trials: Int
    public let failedImports: [SavedFailure]
    public let failedImportsByPhase: [String: Int]
    public let validByPhase: [String: Int]
    public let invalidByPhase: [String: Int]
    public let invalidReasons: [String: Int]
    public let medianIntervalMs: Double?
    public let maximumIntervalMs: Double?
    public let scoredParticipants: [String]
    public let notScored: [String]
    /// method → condition → summary of distances to the wearer's own enrollment.
    public let genuineScores: [String: [String: ScoreSummary]]
    /// method → condition → summary of distances to other enrolled participants.
    public let otherPersonScores: [String: [String: ScoreSummary]]
    public let acquisition: [AcquisitionRow]
    public let interpretation: [String]
}

/// Checks acquisition quality and how distances shift by condition. It fits no threshold and
/// produces no accept/reject decision, so it can run on one person's engineering recordings.
public func pilot(_ archive: Archive, importFailures: [SavedFailure] = []) -> (PilotReport, [PilotScoreRow]) {
    var acquisition: [AcquisitionRow] = []
    var validTrials: [Trial] = []
    for trial in archive.trials {
        let times = trial.samples.map(\.timestamp)
        let intervals = zip(times.dropFirst(), times).map { ($0 - $1) * 1_000 }
        var reason: String?
        do { try MotionIDEngine.validate(trial) } catch { reason = error.localizedDescription }
        if reason == nil { validTrials.append(trial) }
        acquisition.append(AcquisitionRow(
            trialID: trial.id, participantID: trial.participantID, sessionID: trial.sessionID,
            phase: trial.phase.rawValue, condition: trial.condition.rawValue, sampleCount: trial.samples.count,
            durationSeconds: times.count > 1 ? times.last! - times.first! : nil,
            medianIntervalMs: medianValue(intervals), maximumIntervalMs: intervals.max(),
            valid: reason == nil, reason: reason))
    }
    let enrollment = validTrials.filter { $0.phase == .enrollment }
    let people = Set(archive.trials.map(\.participantID)).sorted()
    let scorable = people.filter { person in
        enrollment.filter { $0.participantID == person }.count >= MotionIDEngine.enrollmentCount
    }
    var notScored = people.filter { !scorable.contains($0) }
        .map { "\($0): fewer than \(MotionIDEngine.enrollmentCount) valid enrollment recordings" }
    var rows: [PilotScoreRow] = []
    for trial in validTrials where trial.phase == .evaluation {
        for claim in scorable {
            for method in DistanceMethod.allCases {
                do {
                    let score = try MotionIDEngine.score(trial, claimedID: claim, enrollment: enrollment, method: method)
                    rows.append(PilotScoreRow(trialID: trial.id, participantID: trial.participantID, claimedID: claim,
                                              condition: trial.condition.rawValue, method: method.rawValue,
                                              genuine: trial.participantID == claim, score: score))
                } catch {
                    notScored.append("\(trial.id) against \(claim): \(error.localizedDescription)")
                }
            }
        }
    }
    func summaries(genuine: Bool) -> [String: [String: ScoreSummary]] {
        Dictionary(grouping: rows.filter { $0.genuine == genuine }, by: \.method).mapValues { methodRows in
            Dictionary(grouping: methodRows, by: \.condition).compactMapValues { ScoreSummary($0.map(\.score)) }
        }
    }
    let allIntervals = archive.trials.flatMap { trial -> [Double] in
        let times = trial.samples.map(\.timestamp)
        return zip(times.dropFirst(), times).map { ($0 - $1) * 1_000 }
    }
    let invalid = acquisition.filter { !$0.valid }
    let report = PilotReport(
        generatedAt: Date(), algorithmVersion: MotionIDEngine.algorithmVersion,
        attempts: archive.trials.count + importFailures.count,
        trials: archive.trials.count,
        failedImports: importFailures,
        failedImportsByPhase: Dictionary(grouping: importFailures, by: { $0.phase ?? "unknown" }).mapValues(\.count),
        validByPhase: Dictionary(grouping: acquisition.filter(\.valid), by: \.phase).mapValues(\.count),
        invalidByPhase: Dictionary(grouping: invalid, by: \.phase).mapValues(\.count),
        invalidReasons: Dictionary(grouping: invalid, by: { $0.reason ?? "unknown" }).mapValues(\.count),
        medianIntervalMs: medianValue(allIntervals), maximumIntervalMs: allIntervals.max(),
        scoredParticipants: scorable, notScored: notScored,
        genuineScores: summaries(genuine: true), otherPersonScores: summaries(genuine: false),
        acquisition: acquisition,
        interpretation: [
            "Engineering pilot only: no threshold, no accept/reject decision and no FAR/FRR.",
            "Acquisition success is valid recordings over attempts; failed imports count as attempts.",
            "Lower distance means closer to the enrollment templates. Compare conditions, not absolute values.",
            "Recordings imported from another app test the matcher and protocol, not MotionID's own acquisition path.",
            "One person's recordings cannot show whether identities separate."
        ])
    return (report, rows)
}

public func pilotCSV(_ rows: [PilotScoreRow]) -> String {
    let header = "trial_id,participant_id,claimed_id,condition,method,genuine,score"
    return ([header] + rows.map { row in
        [row.trialID.uuidString, row.participantID, row.claimedID, row.condition, row.method,
         String(row.genuine), String(row.score)].map(quote).joined(separator: ",")
    }).joined(separator: "\n") + "\n"
}

private func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

private func medianValue(_ values: [Double]) -> Double? {
    guard !values.isEmpty else { return nil }
    let sorted = values.sorted()
    let middle = sorted.count / 2
    return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
}
