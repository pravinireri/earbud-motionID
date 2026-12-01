import Foundation
import MotionIDEvaluation
#if os(Linux)
import Glibc
#else
import Darwin
#endif

let usage = """
Usage: motionid-evaluate export.json report_directory
       motionid-evaluate --pilot archive.json report_directory   (uncalibrated engineering recordings)
"""

do {
    var arguments = Array(CommandLine.arguments.dropFirst())
    let pilotMode = arguments.first == "--pilot"
    if pilotMode { arguments.removeFirst() }
    guard arguments.count == 2 else { throw EvaluationError(message: usage) }
    let input = URL(fileURLWithPath: arguments[0])
    let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
    let (archive, failures) = try loadExport(Data(contentsOf: input))
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    if pilotMode {
        let (report, rows) = pilot(archive, importFailures: failures)
        try encoder.encode(report).write(to: output.appendingPathComponent("pilot.json"), options: .atomic)
        try Data(pilotCSV(rows).utf8).write(to: output.appendingPathComponent("pilot_scores.csv"), options: .atomic)
        let valid = report.acquisition.filter(\.valid).count
        print("Pilot: \(valid)/\(report.attempts) attempts pass acquisition checks (\(failures.count) failed import); \(rows.count) distances.")
        print("Saved pilot.json and pilot_scores.csv in \(output.path)")
    } else {
        let (report, rows) = try evaluate(archive, failures: failures)
        try encoder.encode(report).write(to: output.appendingPathComponent("report.json"), options: .atomic)
        try Data(scoresCSV(rows).utf8).write(to: output.appendingPathComponent("scores.csv"), options: .atomic)
        for warning in report.warnings { FileHandle.standardError.write(Data("Warning: \(warning)\n".utf8)) }
        print("Evaluated \(report.validEvaluationTrials)/\(report.evaluationTrials) acquired test trials; \(rows.count) comparisons.")
        print("Saved report.json and scores.csv in \(output.path)")
    }
} catch {
    FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
