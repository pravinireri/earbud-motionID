# MotionID

A small iPhone research app for enrolling a head gesture and checking a later recording against a claimed identity. All acquisition, matching and storage happen on the phone. There is no server.

This is a feasibility prototype. A working accept/reject screen does not establish biometric security.

## Run on iPhone

1. On the Mac, open `ios/MotionID.xcodeproj` in Xcode.
2. Select the MotionID target, set a unique bundle identifier and your signing team, and select the connected iPhone. Enable Developer Mode on the phone if requested.
3. Pair and wear the AirPods, run the app and allow Motion & Fitness access.
4. Enter device notes, a pseudonymous participant ID and a session ID. Keep the same physical AirPods pair and reported side throughout a study.
5. Record five enrollment and five separate calibration trials per person, for at least two people. Each recording starts with a quiet baseline, followed by two comfortable nods. Everyone receives the same instruction.
6. Freeze calibration. Authenticate a fresh recording against the selected claim. The actual participant field records who performed the gesture; the claimed identity selects whose profile to test.

For a shared pair, the app can also save held-out recordings before calibration is frozen. Those recordings receive no score or decision until calibration is complete. This lets each person finish the same-fit condition before passing the AirPods to someone else. Export before deleting a study.

The checked-in project needs no package manager or project generator. A personal Apple account can sign an initial own-device build. A physical iPhone and supported headphones are required for sensor acquisition; the simulator cannot validate that path.

## Evaluate an export

With Swift 5.9 or newer installed:

```sh
swift test
swift run -c release motionid-evaluate study.motionid.json reports/pilot
python plot_results.py reports/pilot
```

The evaluator writes `report.json` and `scores.csv`. It uses the same Swift matcher as the app, the frozen enrollment recordings and calibration-only thresholds. It compares constrained dynamic time warping with a resampled Euclidean baseline. It reports false accepts and false rejects with their denominators, condition/session/participant breakdowns, and acquisition failures separately. Actual saved live decisions are reported separately from offline comparisons against all enrolled claims. The plotting step uses NumPy and Matplotlib and saves SVG/PNG score distributions; missing conditions stay visibly empty.

One recording scored against several claims produces correlated comparisons. Those rows are not extra participants. Match computation time is not the time to complete enrollment or authentication.

## Pilot with Sensor Logger recordings (no Mac needed)

Record one Sensor Logger headphone recording per trial: start recording, hold still for about 1.5 seconds, nod twice, hold still until about 5.5 seconds, stop. List the files in a manifest (see the header of `tools/sensorlogger_to_archive.py`), then:

```sh
python3 tools/sensorlogger_to_archive.py --standardise off recordings/manifest.csv pilot.json
swift run -c release motionid-evaluate --pilot pilot.json reports/engineering
```

Set `--standardise` to Sensor Logger's "Standardise Units & Frames" setting; it changes the acceleration unit, which the converter converts to g. A blank or non-numeric reading, a missing column or a missing capture time fails that recording's import instead of being filled in. Failed imports are kept and count as attempts in the pilot report. Capture time comes from the exported `time` column, or from `captured_at` in the manifest when that column is absent; file modification times are never used.

Pilot mode needs no calibration and works with one person. It writes `pilot.json` (which recordings pass the acquisition checks and why others fail, sample intervals, and distances to the wearer's own enrollment grouped by condition) and `pilot_scores.csv`. It fits no threshold and makes no accept/reject decision. These recordings test the matcher and protocol with real AirPods motion; they do not test MotionID's own acquisition code. Keep them out of the study data.

## Code

- `Sources/MotionIDCore`: trial models, quality checks, preprocessing, matching and calibration.
- `ios`: sensor reader, local persistence and SwiftUI flow.
- `Sources/MotionIDEvaluation`: reproducible offline scoring and the engineering pilot report; `Sources/MotionIDEvaluate` is its command-line wrapper.
- `tools/sensorlogger_to_archive.py`: converts Sensor Logger recordings for the pilot report.
- `Tests`: synthetic correctness tests, including evaluator runs on app-format exports. Their outcomes are not research results.
- `docs/research.md`: implementation decisions, study procedure and inspected references.

The existing Python scripts remain acquisition-analysis tools. The new app does not depend on them or on the separate UDP/spatial-audio prototype.

## What remains

Thirteen synthetic tests (9 core, 4 evaluator integration) pass on Linux with Swift 5.10; CI runs them with Swift 6.2. The iPhone source parses and the project references resolve; the iPhone target must also build with the Apple SDK, then pass an actual AirPods enrollment/export/restart/authentication run. No physical-device run or participant accuracy is claimed by this repository.

After that, the remaining research work is data collection under the lab's applicable approval, analysis of fresh sessions, and a result-supported manuscript. Do not use a two-person engineering demonstration as evidence of general authentication reliability.
