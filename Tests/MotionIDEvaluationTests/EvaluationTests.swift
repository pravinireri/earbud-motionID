import XCTest
import MotionIDCore
@testable import MotionIDEvaluation

/// End-to-end checks of the evaluator on files shaped like the app's export.
/// Synthetic waveforms check the software; they are not biometric evidence.
final class EvaluationTests: XCTestCase {
    // Mirrors the fields of ios/MotionID/StudyStore.swift's StudyDocument that the evaluator reads.
    // Keep in sync if the app's export changes.
    struct FailedAttemptFixture: Codable {
        var participantID: String
        var sessionID: String
        var phase: TrialPhase
        var condition: TrialCondition
        var reason: String
        var samples: [MotionSample]
    }

    struct ExportFixture: Codable {
        var archive: Archive
        var failedAttempts: [FailedAttemptFixture]
    }

    let day: TimeInterval = 86_400
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func waveform(_ person: String, _ phase: TrialPhase, _ condition: TrialCondition = .sameFit,
                  session: String = "S1", claim: String? = nil, seed: Int, at offset: TimeInterval = 0) -> Trial {
        let samples = (0..<100).map { i -> MotionSample in
            let t = Double(i) * 0.04
            var nod = 0.0
            for beginning in [0.6, 2.0] {
                let u = t - beginning
                if (0...1.0).contains(u) { nod += 1.1 * sin(2 * .pi * u) * pow(sin(.pi * u), 2) }
            }
            let noise = 0.006 * sin(Double(i * 7 + seed * 13))
            let rate = person == "A" ? Vector3(x: nod + noise, y: noise, z: noise)
                                     : Vector3(x: noise, y: nod + noise, z: noise)
            let zero = Vector3(x: 0, y: 0, z: 0)
            return MotionSample(timestamp: Double(seed * 10) + t, rotationRate: rate,
                                acceleration: zero, attitude: zero, source: .left)
        }
        return Trial(participantID: person, claimedID: claim, sessionID: session, phase: phase,
                     condition: condition, startedAt: start.addingTimeInterval(offset + Double(seed)),
                     samples: samples)
    }

    /// Session 1 (enrollment, calibration, blinded held-out), freeze, then a later session with live decisions.
    func appStudy(laterOffset: TimeInterval? = nil) throws -> ExportFixture {
        var archive = Archive()
        var seed = 0
        func next() -> Int { seed += 1; return seed }
        for person in ["A", "B"] {
            for _ in 0..<5 { archive.trials.append(waveform(person, .enrollment, seed: next())) }
            for _ in 0..<5 { archive.trials.append(waveform(person, .calibration, seed: next())) }
            for _ in 0..<2 { archive.trials.append(waveform(person, .evaluation, claim: person, seed: next())) }
            for _ in 0..<2 { archive.trials.append(waveform(person, .evaluation, .reinserted, claim: person, seed: next())) }
        }
        archive.calibration = try MotionIDEngine.calibrate(archive)
        let later = laterOffset ?? 2 * day
        for (wearer, claim) in [("A", "A"), ("B", "B"), ("B", "A")] {
            var trial = waveform(wearer, .evaluation, .laterSession, session: "S2", claim: claim, seed: next(), at: later)
            trial.decision = try MotionIDEngine.authenticate(trial, in: archive)
            archive.trials.append(trial)
        }
        var broken = waveform("A", .enrollment, seed: next())
        broken.samples[10].rotationRate.x = .nan
        return ExportFixture(archive: archive, failedAttempts: [
            FailedAttemptFixture(participantID: "A", sessionID: "S1", phase: .enrollment, condition: .sameFit,
                                 reason: "The recording contains nonfinite measurements.", samples: broken.samples)
        ])
    }

    /// Encodes the way StudyStore writes: default dates, sorted keys, non-finite values as strings.
    func appEncoded(_ export: ExportFixture) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(
            positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return try encoder.encode(export)
    }

    func testAppExportEvaluatesEndToEnd() throws {
        let (archive, failures) = try loadExport(appEncoded(appStudy()))
        let (report, rows) = try evaluate(archive, failures: failures)
        XCTAssertEqual(report.evaluationTrials, 11)
        XCTAssertEqual(report.validEvaluationTrials, 11)
        XCTAssertEqual(rows.count, 11 * 2 * 2) // trials × methods × enrolled claims
        XCTAssertEqual(report.savedFailuresByPhase, ["enrollment": 1])
        XCTAssertTrue(report.warnings.isEmpty, "\(report.warnings)")
        let online = try XCTUnwrap(report.onlineDecisions)
        XCTAssertEqual(online.overall.genuineComparisons, 2)
        XCTAssertEqual(online.overall.impostorComparisons, 1)
        let dtw = try XCTUnwrap(report.methods.first { $0.method == "dtw" })
        XCTAssertEqual(Set(dtw.byCondition.keys), ["sameFit", "reinserted", "laterSession"])
        let csv = scoresCSV(rows).split(separator: "\n")
        XCTAssertEqual(csv.count, rows.count + 1)
        XCTAssertTrue(csv[0].hasPrefix("trial_id,participant_id,claimed_id"))
    }

    func testAlteredSavedDecisionIsRejected() throws {
        var export = try appStudy()
        let index = try XCTUnwrap(export.archive.trials.lastIndex { $0.decision != nil })
        export.archive.trials[index].decision?.accepted.toggle()
        let (archive, failures) = try loadExport(appEncoded(export))
        XCTAssertThrowsError(try evaluate(archive, failures: failures)) {
            XCTAssertTrue($0.localizedDescription.contains("differs from the frozen scorer"), $0.localizedDescription)
        }
    }

    func testLaterSessionWithinOneDayIsRejected() throws {
        // Built without the app's guard, as an edited or older export could be.
        var export = try appStudy()
        let index = try XCTUnwrap(export.archive.trials.lastIndex { $0.condition == .laterSession })
        export.archive.trials[index].startedAt = start.addingTimeInterval(3_600)
        export.archive.trials[index].decision = nil
        let (archive, failures) = try loadExport(appEncoded(export))
        XCTAssertThrowsError(try evaluate(archive, failures: failures)) {
            XCTAssertTrue($0.localizedDescription.contains("session rule"), $0.localizedDescription)
        }
    }

    func testPilotScoresOnePersonWithoutCalibration() throws {
        var archive = Archive()
        for seed in 1...5 { archive.trials.append(waveform("A", .enrollment, seed: seed)) }
        for seed in 6...8 { archive.trials.append(waveform("A", .evaluation, claim: "A", seed: seed)) }
        for seed in 9...11 { archive.trials.append(waveform("A", .evaluation, .reinserted, claim: "A", seed: seed)) }
        var short = waveform("A", .evaluation, .reinserted, claim: "A", seed: 12)
        short.samples.removeLast(60)
        archive.trials.append(short)
        let failed = SavedFailure(participantID: "A", claimedID: "A", sessionID: "S1", phase: "evaluation",
                                  condition: "sameFit", reason: "T13.csv: row 40: rotationRateX is blank")
        let (report, rows) = pilot(archive, importFailures: [failed])
        XCTAssertEqual(report.trials, 12)
        XCTAssertEqual(report.attempts, 13)
        XCTAssertEqual(report.failedImportsByPhase, ["evaluation": 1])
        XCTAssertEqual(report.invalidByPhase, ["evaluation": 1])
        XCTAssertEqual(report.scoredParticipants, ["A"])
        XCTAssertEqual(rows.count, 6 * 2) // valid held-out trials × methods
        XCTAssertEqual(report.genuineScores["dtw"]?["reinserted"]?.count, 3)
        XCTAssertTrue(report.otherPersonScores.isEmpty)
        XCTAssertEqual(try XCTUnwrap(report.medianIntervalMs), 40, accuracy: 0.001)
        XCTAssertThrowsError(try evaluate(archive, failures: []))
    }
}
