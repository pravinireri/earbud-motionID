import Foundation

public enum SensorSource: String, Codable, CaseIterable { case left, right, unknown }
public enum TrialPhase: String, Codable, CaseIterable { case enrollment, calibration, evaluation }
public enum TrialCondition: String, Codable, CaseIterable { case sameFit, reinserted, laterSession }
public enum DistanceMethod: String, Codable, CaseIterable { case dtw, euclidean }

public struct Vector3: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var z: Double

    public init(x: Double, y: Double, z: Double) { self.x = x; self.y = y; self.z = z }
    var finite: Bool { x.isFinite && y.isFinite && z.isFinite }
    var length: Double { sqrt(x * x + y * y + z * z) }
    static let zero = Vector3(x: 0, y: 0, z: 0)
    static func + (a: Self, b: Self) -> Self { Self(x: a.x + b.x, y: a.y + b.y, z: a.z + b.z) }
    static func - (a: Self, b: Self) -> Self { Self(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    static func * (a: Self, b: Double) -> Self { Self(x: a.x * b, y: a.y * b, z: a.z * b) }
}

public struct MotionSample: Codable, Equatable {
    public var timestamp: Double
    public var rotationRate: Vector3
    public var acceleration: Vector3
    /// x = yaw, y = pitch, z = roll; radians.
    public var attitude: Vector3
    public var source: SensorSource

    public init(timestamp: Double, rotationRate: Vector3, acceleration: Vector3,
                attitude: Vector3, source: SensorSource) {
        self.timestamp = timestamp; self.rotationRate = rotationRate
        self.acceleration = acceleration; self.attitude = attitude; self.source = source
    }
}

public struct Trial: Codable, Identifiable {
    public var id: UUID
    public var participantID: String
    public var claimedID: String?
    public var sessionID: String
    public var phase: TrialPhase
    public var condition: TrialCondition
    public var startedAt: Date
    public var samples: [MotionSample]
    public var decision: Decision?

    public init(id: UUID = UUID(), participantID: String, claimedID: String? = nil,
                sessionID: String, phase: TrialPhase, condition: TrialCondition,
                startedAt: Date = Date(), samples: [MotionSample], decision: Decision? = nil) {
        self.id = id; self.participantID = participantID; self.claimedID = claimedID
        self.sessionID = sessionID; self.phase = phase; self.condition = condition
        self.startedAt = startedAt; self.samples = samples; self.decision = decision
    }
}

public struct Decision: Codable {
    public var claimedID: String
    public var score: Double
    public var accepted: Bool
    public var threshold: Double
    public var calibrationID: UUID

    public init(claimedID: String, score: Double, accepted: Bool, threshold: Double, calibrationID: UUID) {
        self.claimedID = claimedID; self.score = score; self.accepted = accepted
        self.threshold = threshold; self.calibrationID = calibrationID
    }
}

public struct Calibration: Codable, Identifiable {
    public var id: UUID
    public var date: Date
    public var algorithmVersion: String
    public var method: DistanceMethod
    public var threshold: Double
    public var enrollmentTrialIDs: [UUID]
    public var calibrationTrialIDs: [UUID]
    public var genuineCount: Int
    public var impostorCount: Int
    public var balancedError: Double

    public init(id: UUID = UUID(), date: Date = Date(), algorithmVersion: String,
                method: DistanceMethod, threshold: Double, enrollmentTrialIDs: [UUID],
                calibrationTrialIDs: [UUID], genuineCount: Int, impostorCount: Int,
                balancedError: Double) {
        self.id = id; self.date = date; self.algorithmVersion = algorithmVersion
        self.method = method; self.threshold = threshold
        self.enrollmentTrialIDs = enrollmentTrialIDs; self.calibrationTrialIDs = calibrationTrialIDs
        self.genuineCount = genuineCount; self.impostorCount = impostorCount
        self.balancedError = balancedError
    }
}

public struct Archive: Codable {
    public var schemaVersion: Int
    public var trials: [Trial]
    public var calibration: Calibration?

    public init(schemaVersion: Int = 1, trials: [Trial] = [], calibration: Calibration? = nil) {
        self.schemaVersion = schemaVersion; self.trials = trials; self.calibration = calibration
    }
}

public struct MotionIDError: LocalizedError {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}
