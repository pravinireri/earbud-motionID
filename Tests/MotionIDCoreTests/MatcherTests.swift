import XCTest
@testable import MotionIDCore

/// These generated waveforms check the implementation; they are not biometric evidence.
final class MatcherTests: XCTestCase {
    func waveform(person: String, phase: TrialPhase, seed: Int = 0, claimedID: String? = nil) -> Trial {
        let samples = (0..<200).map { i -> MotionSample in
            let t = Double(i) * 0.02
            var nod = 0.0
            for beginning in [0.6, 2.0] {
                let u = t - beginning
                if (0...1.0).contains(u) { nod += 1.1 * sin(2 * .pi * u) * pow(sin(.pi * u), 2) }
            }
            let noise = 0.006 * sin(Double(i * 7 + seed * 13))
            let vector = person == "A"
                ? Vector3(x: nod + noise, y: noise, z: noise)
                : Vector3(x: noise, y: nod + noise, z: noise)
            return MotionSample(timestamp: Double(seed * 10) + t, rotationRate: vector,
                                acceleration: .zero, attitude: .zero, source: .left)
        }
        return Trial(participantID: person, claimedID: claimedID, sessionID: "S1", phase: phase,
                     condition: .sameFit, samples: samples)
    }

    func study() -> Archive {
        var trials: [Trial] = []
        for person in ["A", "B"] {
            for i in 0..<5 {
                trials.append(waveform(person: person, phase: .enrollment, seed: i))
                trials.append(waveform(person: person, phase: .calibration, seed: i + 10))
            }
        }
        return Archive(trials: trials)
    }

    func testFreshSyntheticProbeAndDifferentClaim() throws {
        var archive = study()
        archive.calibration = try MotionIDEngine.calibrate(archive)
        let own = waveform(person: "A", phase: .evaluation, seed: 99, claimedID: "A")
        let other = waveform(person: "B", phase: .evaluation, seed: 100, claimedID: "A")
        XCTAssertTrue(try MotionIDEngine.authenticate(own, in: archive).accepted)
        XCTAssertFalse(try MotionIDEngine.authenticate(other, in: archive).accepted)
        XCTAssertEqual(archive.calibration?.genuineCount, 10)
        XCTAssertEqual(archive.calibration?.impostorCount, 10)
        XCTAssertEqual(archive.calibration?.balancedError, 0)
        let enrollment = archive.trials.filter { $0.phase == .enrollment }
        let ownBaseline = try MotionIDEngine.score(own, claimedID: "A", enrollment: enrollment, method: .euclidean)
        let otherBaseline = try MotionIDEngine.score(other, claimedID: "A", enrollment: enrollment, method: .euclidean)
        XCTAssertLessThan(ownBaseline, otherBaseline)
    }

    func testMalformedMotionRetries() throws {
        let valid = waveform(person: "A", phase: .enrollment)
        try MotionIDEngine.validate(valid)
        var broken = valid
        broken.samples.removeLast(180)
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        broken.samples[80].timestamp = broken.samples[79].timestamp
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        for i in 80..<broken.samples.count { broken.samples[i].timestamp += 0.2 }
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        broken.samples[80].source = .right
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        broken.samples[80].source = .unknown
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        broken.samples[80].acceleration.x = .nan
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        for i in broken.samples.indices { broken.samples[i].rotationRate = .zero }
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
        broken = valid
        broken.samples[0].rotationRate.x = 2
        XCTAssertThrowsError(try MotionIDEngine.validate(broken))
    }

    func testNoEnrollmentOrCalibrationReuse() throws {
        var archive = study()
        var copied = archive.trials[0]
        copied.id = UUID()
        copied.phase = .calibration
        archive.trials.append(copied)
        XCTAssertThrowsError(try MotionIDEngine.calibrate(archive))
        archive = study()
        archive.calibration = try MotionIDEngine.calibrate(archive)
        copied = archive.trials[0]
        copied.id = UUID()
        copied.phase = .evaluation
        copied.claimedID = "A"
        XCTAssertThrowsError(try MotionIDEngine.authenticate(copied, in: archive))
        copied = archive.trials.first { $0.phase == .calibration }!
        copied.phase = .evaluation
        copied.claimedID = "A"
        XCTAssertThrowsError(try MotionIDEngine.authenticate(copied, in: archive))
    }

    func testBlindedHeldOutTrialsDoNotAffectCalibration() throws {
        let clean = study()
        let reference = try MotionIDEngine.calibrate(clean)
        var withHeldOut = clean
        // Deliberately invalid extremes must never enter threshold fitting.
        var unseen = waveform(person: "C", phase: .evaluation, seed: 40, claimedID: "A")
        unseen.samples[70].rotationRate.x = 100_000
        withHeldOut.trials.append(unseen)
        let result = try MotionIDEngine.calibrate(withHeldOut)
        XCTAssertEqual(reference.threshold, result.threshold)
        XCTAssertEqual(reference.enrollmentTrialIDs, result.enrollmentTrialIDs)
        XCTAssertEqual(reference.calibrationTrialIDs, result.calibrationTrialIDs)
        withHeldOut.trials[withHeldOut.trials.count - 1].decision = Decision(
            claimedID: "A", score: 0, accepted: true, threshold: 0, calibrationID: UUID())
        XCTAssertThrowsError(try MotionIDEngine.calibrate(withHeldOut))
    }

    func testFrozenCalibrationAndSourceAreEnforced() throws {
        var archive = study()
        archive.calibration = try MotionIDEngine.calibrate(archive)
        XCTAssertThrowsError(try MotionIDEngine.calibrate(archive))
        var probe = waveform(person: "A", phase: .evaluation, seed: 30, claimedID: "A")
        for i in probe.samples.indices { probe.samples[i].source = .right }
        XCTAssertThrowsError(try MotionIDEngine.authenticate(probe, in: archive))
        probe = waveform(person: "A", phase: .evaluation, seed: 30, claimedID: "A")
        archive.trials.removeFirst()
        XCTAssertThrowsError(try MotionIDEngine.authenticate(probe, in: archive))
    }

    func testFullArchiveRoundTrip() throws {
        var archive = study()
        archive.calibration = try MotionIDEngine.calibrate(archive)
        var probe = waveform(person: "A", phase: .evaluation, seed: 40, claimedID: "A")
        probe.decision = try MotionIDEngine.authenticate(probe, in: archive)
        archive.trials.append(probe)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Archive.self, from: encoder.encode(archive))
        XCTAssertEqual(decoded.calibration?.id, archive.calibration?.id)
        XCTAssertEqual(decoded.trials.last?.decision?.accepted, true)
        XCTAssertEqual(decoded.trials.last?.samples, probe.samples)
    }

    func testPeakMustComeAfterBaseline() throws {
        // A twitch inside the still baseline plus slow drift afterwards is not a gesture.
        var trial = waveform(person: "A", phase: .enrollment)
        for i in trial.samples.indices {
            let t = trial.samples[i].timestamp - trial.samples[0].timestamp
            let drift = (0.6...1.6).contains(t) ? 0.2 : 0
            trial.samples[i].rotationRate = Vector3(x: drift, y: 0, z: 0)
        }
        trial.samples[5].rotationRate.x = 0.5
        XCTAssertThrowsError(try MotionIDEngine.validate(trial)) {
            XCTAssertTrue($0.localizedDescription.hasPrefix("Not enough motion"), $0.localizedDescription)
        }
        trial.samples[40].rotationRate.x = 0.5
        XCTAssertNoThrow(try MotionIDEngine.validate(trial))
    }

    func testLaterSessionNeedsNewSessionAndOneDayGap() throws {
        let enrolled = study().trials
        let firstSession = enrolled.map(\.startedAt).max()!
        var later = waveform(person: "A", phase: .evaluation, seed: 50, claimedID: "A")
        later.condition = .laterSession
        later.sessionID = "S1"
        later.startedAt = firstSession.addingTimeInterval(2 * 86_400)
        XCTAssertThrowsError(try MotionIDEngine.checkLaterSession(later, against: enrolled))
        later.sessionID = "S2"
        later.startedAt = firstSession.addingTimeInterval(3_600)
        XCTAssertThrowsError(try MotionIDEngine.checkLaterSession(later, against: enrolled))
        later.startedAt = firstSession.addingTimeInterval(MotionIDEngine.laterSessionMinimumGap)
        XCTAssertNoThrow(try MotionIDEngine.checkLaterSession(later, against: enrolled))
        // A same-fit trial is not subject to the rule; an unenrolled wearer has nothing to compare.
        var sameFit = later
        sameFit.condition = .sameFit
        sameFit.startedAt = firstSession
        XCTAssertNoThrow(try MotionIDEngine.checkLaterSession(sameFit, against: enrolled))
        var outsider = later
        outsider.participantID = "C"
        outsider.startedAt = firstSession
        XCTAssertNoThrow(try MotionIDEngine.checkLaterSession(outsider, against: enrolled))
    }

    func testIndistinguishableScoresChooseStrictAllRejectBoundary() throws {
        var trials: [Trial] = []
        for person in ["A", "B"] {
            for phase in [TrialPhase.enrollment, .calibration] {
                for _ in 0..<5 {
                    // Identical gyro paths, independently identifiable records. Acceleration is logged,
                    // but is deliberately not an input to this gyro-only matcher.
                    var trial = waveform(person: "A", phase: phase)
                    trial.participantID = person
                    for i in trial.samples.indices {
                        trial.samples[i].acceleration.x = Double(trials.count) * 0.001
                    }
                    trials.append(trial)
                }
            }
        }
        let frozen = try MotionIDEngine.calibrate(Archive(trials: trials))
        XCTAssertEqual(frozen.threshold, -Double.leastNonzeroMagnitude)
        XCTAssertEqual(frozen.balancedError, 0.5)
    }
}
