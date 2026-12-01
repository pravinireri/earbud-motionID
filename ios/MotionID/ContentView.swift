import SwiftUI
import MotionIDCore

@MainActor
struct ContentView: View {
    @ObservedObject var store: StudyStore
    @ObservedObject var recorder: MotionRecorder
    @State private var participant = "P01"
    @State private var session = "S1"
    @State private var claimedID = ""
    @State private var phase: TrialPhase = .enrollment
    @State private var condition: TrialCondition = .sameFit
    @State private var metadata = StudyMetadata()
    @State private var result = ""
    @State private var confirmErase = false

    private var frozen: Bool { store.document.archive.calibration != nil }
    private var participantID: String { participant.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var sessionID: String { session.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var captureTitle: String {
        switch phase {
        case .enrollment: return "Record enrollment"
        case .calibration: return "Record calibration"
        case .evaluation: return frozen ? "Authenticate" : "Record held-out trial"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Motion") {
                    Text(recorder.status)
                    Button("Enable motion") { recorder.connect() }
                        .disabled(recorder.busy)
                    Text("Wear the same earbud throughout the study. The reported source must stay unchanged within each recording.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Recording") {
                    TextField("Participant ID", text: $participant)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().disabled(recorder.busy)
                    TextField("Session ID", text: $session)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled().disabled(recorder.busy)
                    Picker("Phase", selection: $phase) {
                        Text("Enroll").tag(TrialPhase.enrollment)
                        Text("Calibrate").tag(TrialPhase.calibration)
                        Text("Test").tag(TrialPhase.evaluation)
                    }.pickerStyle(.segmented).disabled(recorder.busy)
                    if phase == .evaluation {
                        Picker("Claimed identity", selection: $claimedID) {
                            Text("Choose identity").tag("")
                            ForEach(store.identities, id: \.self) { Text($0).tag($0) }
                        }.disabled(recorder.busy)
                        Picker("Fit / session", selection: $condition) {
                            Text("Same fit").tag(TrialCondition.sameFit)
                            Text("Reinserted").tag(TrialCondition.reinserted)
                            Text("Later session").tag(TrialCondition.laterSession)
                        }.disabled(recorder.busy)
                        if !frozen {
                            Text("Held-out recordings are saved without scores until calibration is frozen.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    Text("After the countdown, hold still for half a second. Then nod twice naturally and hold still until recording ends.")
                        .font(.footnote)
                    Button(captureTitle, action: capture)
                        .disabled(!canCapture)
                    if recorder.busy {
                        Button("Cancel recording", role: .destructive) {
                            recorder.stop(reason: "Recording cancelled.")
                        }
                    }
                    if !result.isEmpty { Text(result).textSelection(.enabled) }
                }
                Section("Enrollment") {
                    if store.identities.isEmpty {
                        Text("Save five enrollment and five calibration recordings per person. Use at least two people.")
                    }
                    ForEach(store.identities, id: \.self) { identity in
                        Text("\(identity): \(store.count(identity, phase: .enrollment))/5 enrollment · \(store.count(identity, phase: .calibration))/5 calibration")
                    }
                    if let calibration = store.document.archive.calibration {
                        Text("Calibration frozen · threshold \(calibration.threshold.formatted(.number.precision(.fractionLength(4))))")
                            .font(.footnote)
                        if calibration.balancedError >= 0.5 {
                            Text("Calibration did not separate these recordings. Treat decisions as exploratory.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    } else {
                        Button("Freeze calibration") {
                            do {
                                try store.freeze()
                                phase = .evaluation
                                result = "Calibration saved. Enrollment and calibration are now frozen."
                            } catch { result = error.localizedDescription }
                        }
                        .disabled(!canFreeze || recorder.busy)
                    }
                }
                Section {
                    DisclosureGroup("Device and wearing notes") {
                        Text("\(metadata.deviceModel) · iOS \(metadata.osVersion)").font(.footnote)
                        TextField("AirPods model", text: $metadata.airPodsModel)
                        TextField("AirPods firmware", text: $metadata.airPodsFirmware)
                        TextField("Wearing configuration", text: $metadata.wearingConfiguration, axis: .vertical)
                        Button("Save notes") {
                            do {
                                try store.saveMetadata(metadata)
                                result = "Current notes saved. Earlier recordings keep their original notes."
                            } catch { result = error.localizedDescription }
                        }.disabled(!store.available)
                    }.disabled(recorder.busy)
                    if store.available {
                        ShareLink("Export study JSON", item: store.fileURL)
                            .disabled(recorder.busy)
                    }
                    Text("\(store.document.archive.trials.count) saved recordings · \(store.document.failedAttempts.count) unsuccessful attempts")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let error = store.error { Text(error).foregroundStyle(.red) }
                    Button("Delete study and start again", role: .destructive) { confirmErase = true }
                        .disabled(recorder.busy)
                }
            }
            .navigationTitle("MotionID")
            .onAppear { metadata = store.document.metadata }
            .confirmationDialog("Delete all saved recordings and calibration? Export first if you need them.", isPresented: $confirmErase, titleVisibility: .visible) {
                Button("Delete study", role: .destructive) {
                    do {
                        try store.erase()
                        phase = .enrollment
                        claimedID = ""
                        metadata = store.document.metadata
                        result = "New study started."
                    } catch { result = error.localizedDescription }
                }
            }
        }
    }

    private var canCapture: Bool {
        guard store.available, recorder.streaming, !recorder.busy,
              !participantID.isEmpty, !sessionID.isEmpty else { return false }
        if phase == .evaluation { return !claimedID.isEmpty }
        guard !frozen, store.count(participantID, phase: phase) < 5 else { return false }
        return phase != .calibration || store.count(participantID, phase: .enrollment) == 5
    }

    private var canFreeze: Bool {
        store.available && store.identities.count >= 2 && store.identities.allSatisfy {
            store.count($0, phase: .enrollment) == 5 && store.count($0, phase: .calibration) == 5
        }
    }

    private func capture() {
        let startedAt = Date()
        let start = ProcessInfo.processInfo.systemUptime
        let capturedParticipant = participantID
        let capturedSession = sessionID
        let capturedPhase = phase
        let capturedCondition: TrialCondition = phase == .evaluation ? condition : .sameFit
        let capturedClaim = phase == .evaluation ? claimedID : nil
        let capturedMetadata = metadata
        result = ""
        recorder.capture { samples, failure in
            let completedAt = Date()
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let trial = Trial(participantID: capturedParticipant, claimedID: capturedClaim, sessionID: capturedSession,
                              phase: capturedPhase, condition: capturedCondition, startedAt: startedAt, samples: samples)
            do {
                if let failure { throw StoreError.message(failure) }
                let decision = try store.add(trial, metadata: capturedMetadata,
                    timing: TrialTiming(startedAt: startedAt, completedAt: completedAt, elapsedSeconds: elapsed))
                if let decision {
                    result = "\(decision.accepted ? "Accepted" : "Rejected") · score \(decision.score.formatted(.number.precision(.fractionLength(4))))"
                } else {
                    result = capturedPhase == .evaluation ? "Held-out recording saved. No decision computed." : "Recording saved."
                }
            } catch {
                let reason = error.localizedDescription
                do {
                    try store.fail(trial, reason: reason, metadata: capturedMetadata, elapsedSeconds: elapsed)
                    result = "Retry: \(reason)"
                } catch {
                    result = "Recording was not saved: \(reason) Save error: \(error.localizedDescription)"
                }
            }
        }
    }
}
