import Foundation
import MotionIDCore
#if os(Linux)
import Glibc
#else
import Darwin
#endif

struct EvaluationError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct SavedFailure: Codable {
    let participantID: String?
    let claimedID: String?
    let sessionID: String?
    let phase: String?
    let condition: String?
    let reason: String
}

struct InvalidTrial: Codable {
    let trialID: UUID
    let participantID: String
    let claimedID: String?
    let sessionID: String
    let condition: String
    let reason: String
}

struct ScoreRow: Codable {
    let trialID: UUID
    let participantID: String
    let claimedID: String
    let sessionID: String
    let condition: String
    let method: String
    let genuine: Bool
    let score: Double
    let threshold: Double
    let accepted: Bool
    let computationMs: Double
}

struct Rates: Codable {
    let genuineComparisons: Int
    let falseRejects: Int
    let impostorComparisons: Int
    let falseAccepts: Int
    let falseRejectRate: Double?
    let falseAcceptRate: Double?

    init(_ rows: [ScoreRow]) {
        genuineComparisons = rows.filter(\.genuine).count
        falseRejects = rows.filter { $0.genuine && !$0.accepted }.count
        impostorComparisons = rows.count - genuineComparisons
        falseAccepts = rows.filter { !$0.genuine && $0.accepted }.count
        falseRejectRate = genuineComparisons == 0 ? nil : Double(falseRejects) / Double(genuineComparisons)
        falseAcceptRate = impostorComparisons == 0 ? nil : Double(falseAccepts) / Double(impostorComparisons)
    }
}

struct Latency: Codable {
    let meanMs: Double?
    let medianMs: Double?
    let maximumMs: Double?

    init(_ rows: [ScoreRow]) {
        let values = rows.map(\.computationMs).sorted()
        meanMs = values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        maximumMs = values.last
        if values.isEmpty {
            medianMs = nil
        } else {
            let middle = values.count / 2
            medianMs = values.count.isMultiple(of: 2)
                ? (values[middle - 1] + values[middle]) / 2 : values[middle]
        }
    }
}

struct MethodReport: Codable {
    let method: String
    let threshold: Double
    let overall: Rates
    let byCondition: [String: Rates]
    let bySession: [String: Rates]
    let byParticipant: [String: Rates]
    let computationLatency: Latency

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

struct Report: Codable {
    let generatedAt: Date
    let algorithmVersion: String
    let calibrationID: UUID
    let calibrationGenuineComparisons: Int
    let calibrationImpostorComparisons: Int
    let calibrationBalancedError: Double
    let enrollmentParticipants: [String]
    let evaluationParticipants: [String]
    let enrollmentTrials: Int
    let calibrationTrials: Int
    let evaluationTrials: Int
    let validEvaluationTrials: Int
    let invalidTrials: [InvalidTrial]
    let savedFailedAttempts: [SavedFailure]
    let savedFailuresByPhase: [String: Int]
    let methods: [MethodReport]
    let onlineDecisions: MethodReport?
    let warnings: [String]
    let interpretation: [String]
}

func fail(_ message: String) -> EvaluationError { EvaluationError(message: message) }

func loadArchive(_ data: Data) throws -> (Archive, [SavedFailure]) {
    let object = try JSONSerialization.jsonObject(with: data)
    guard let root = object as? [String: Any] else { throw fail("Expected a JSON object.") }
    let archiveData = try root["archive"].map { try JSONSerialization.data(withJSONObject: $0) } ?? data
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let archive: Archive
    do {
        archive = try decoder.decode(Archive.self, from: archiveData)
    } catch {
        // Also accept Foundation's default date encoding from direct Core exports.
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

func evaluate(_ archive: Archive, failures: [SavedFailure]) throws -> (Report, [ScoreRow]) {
    guard let calibration = archive.calibration else { throw fail("Freeze calibration in the app before evaluation.") }
    let frozen = try snapshot(archive, calibration: calibration)
    let enrollment = frozen.filter { $0.phase == .enrollment }
    let claims = Set(enrollment.map(\.participantID)).sorted()
    let baseline = try MotionIDEngine.calibrate(Archive(trials: frozen), method: .euclidean)
    let evaluation = archive.trials.filter { $0.phase == .evaluation }
    let enrollmentSessions = Dictionary(grouping: enrollment, by: \.participantID)
        .mapValues { Set($0.map(\.sessionID)) }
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
        if trial.condition == .laterSession && enrollmentSessions[trial.participantID]?.contains(trial.sessionID) == true {
            throw fail("Later-session trial \(trial.id) reuses an enrollment session ID.")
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

func csv(_ rows: [ScoreRow]) -> String {
    func quote(_ value: String) -> String { "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    let header = "trial_id,participant_id,claimed_id,session_id,condition,method,genuine,score,threshold,accepted,computation_ms"
    return ([header] + rows.map { row in
        [row.trialID.uuidString, row.participantID, row.claimedID, row.sessionID, row.condition,
         row.method, String(row.genuine), String(row.score), String(row.threshold),
         String(row.accepted), String(row.computationMs)].map(quote).joined(separator: ",")
    }).joined(separator: "\n") + "\n"
}

do {
    let arguments = CommandLine.arguments
    guard arguments.count == 3 else { throw fail("Usage: motionid-evaluate export.json report_directory") }
    let input = URL(fileURLWithPath: arguments[1])
    let output = URL(fileURLWithPath: arguments[2], isDirectory: true)
    let (archive, failures) = try loadArchive(Data(contentsOf: input))
    let (report, rows) = try evaluate(archive, failures: failures)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: output.appendingPathComponent("report.json"), options: .atomic)
    try Data(csv(rows).utf8).write(to: output.appendingPathComponent("scores.csv"), options: .atomic)
    for warning in report.warnings { FileHandle.standardError.write(Data("Warning: \(warning)\n".utf8)) }
    print("Evaluated \(report.validEvaluationTrials)/\(report.evaluationTrials) acquired test trials; \(rows.count) comparisons.")
    print("Saved report.json and scores.csv in \(output.path)")
} catch {
    FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
