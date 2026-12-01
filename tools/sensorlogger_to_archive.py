"""Convert Sensor Logger headphone recordings into a MotionID archive for `motionid-evaluate --pilot`.

One Sensor Logger recording per trial. A manifest CSV describes each recording:

    file,participant_id,session_id,phase,condition,claimed_id,start_s,captured_at
    T01.csv,P00,S1,enrollment,sameFit,,,
    T11.csv,P00,S1,evaluation,reinserted,P00,1.2,

Columns after `phase` are optional. `condition` defaults to sameFit, `claimed_id` to the
participant for evaluation trials, and `start_s` to 1.0. The converter keeps the 4.0-second
window [start_s, start_s + 4.0] of `seconds_elapsed`, matching the app's recording window:
after starting Sensor Logger, hold still for about 1.5 s, nod twice, then hold still.

Capture time comes from the exported `time` column (nanoseconds since the Unix epoch). Only when
that column is absent is `captured_at` used: an ISO 8601 time with a UTC offset, written down at
recording. File modification times are never used, because copying a file changes them.

Every motion channel the app stores must be present and numeric in the window; a blank or
non-numeric reading fails the import instead of becoming zero. Failed imports are saved in the
output's `failedAttempts`, which the pilot report counts.

`--standardise` must state Sensor Logger's "Standardise Units & Frames" setting. With it on,
acceleration arrives in m/s² and is converted to g, the unit the app stores; rotation rate and
attitude are unaffected. The setting is recorded in the output.

This tests the matcher and protocol with real AirPods motion. It does not test MotionID's own
acquisition code, which only an iPhone build can do.

Standard library only:
    python3 tools/sensorlogger_to_archive.py --standardise off manifest.csv pilot.json
"""

import argparse
import csv
import json
import math
import statistics
import sys
import uuid
from datetime import datetime, timezone
from pathlib import Path

WINDOW_S = 4.0
STANDARD_GRAVITY = 9.80665
PHASES = {"enrollment", "calibration", "evaluation"}
CONDITIONS = {"sameFit", "reinserted", "laterSession"}
CHANNELS = {
    "rotationRate": ("rotationRateX", "rotationRateY", "rotationRateZ"),
    "acceleration": ("accelerationX", "accelerationY", "accelerationZ"),
    "attitude": ("yaw", "pitch", "roll"),  # stored as x = yaw, y = pitch, z = roll, like the app
}
REQUIRED = ["seconds_elapsed", "devicelocation"] + [c for columns in CHANNELS.values() for c in columns]
# Plausible capture times (2020-01-01 to 2100-01-01) guard against a misread time unit.
EARLIEST, LATEST = 1_577_836_800, 4_102_444_800


class ImportFailure(Exception):
    """The recording cannot become a trial; it is logged, not dropped."""


def reading(row, column, line):
    value = (row.get(column) or "").strip()
    try:
        number = float(value)
    except ValueError:
        raise ImportFailure(f"row {line}: {column} is {'blank' if not value else repr(value)}")
    if not math.isfinite(number):
        raise ImportFailure(f"row {line}: {column} is not finite")
    return number


def capture_time(window, entry):
    line, first = window[0]
    if "time" in first:  # the column exists, so a blank value fails rather than falling back
        seconds = reading(first, "time", line) / 1e9
    elif (entry.get("captured_at") or "").strip():
        try:
            stamp = datetime.fromisoformat(entry["captured_at"].strip().replace("Z", "+00:00"))
        except ValueError:
            raise ImportFailure(f"captured_at {entry['captured_at']!r} is not an ISO 8601 time")
        if stamp.tzinfo is None:
            raise ImportFailure("captured_at needs a UTC offset, for example 2026-12-02T15:04:00-05:00")
        seconds = stamp.timestamp()
    else:
        raise ImportFailure("no exported time column and no captured_at in the manifest")
    if not EARLIEST <= seconds <= LATEST:
        raise ImportFailure(f"capture time {seconds:.0f} s since epoch is implausible; check the time unit")
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def convert(entry, base, standardised):
    path = base / entry["file"]
    with path.open(newline="") as stream:
        reader = csv.DictReader(stream)
        missing = [c for c in REQUIRED if c not in (reader.fieldnames or [])]
        if missing:
            raise ImportFailure(f"missing columns {missing}")
        rows = list(enumerate(reader, start=2))
    start = float(entry.get("start_s") or 1.0)
    window = [(line, row) for line, row in rows
              if start <= reading(row, "seconds_elapsed", line) <= start + WINDOW_S]
    if not window:
        raise ImportFailure(f"no samples between {start} and {start + WINDOW_S} s")
    scale = 1 / STANDARD_GRAVITY if standardised else 1.0
    samples = []
    for line, row in window:
        sample = {"timestamp": reading(row, "seconds_elapsed", line)}
        for name, columns in CHANNELS.items():
            factor = scale if name == "acceleration" else 1.0
            sample[name] = {axis: reading(row, column, line) * factor for axis, column in zip("xyz", columns)}
        location = (row.get("devicelocation") or "").strip().lower()
        sample["source"] = location if location in ("left", "right") else "unknown"
        samples.append(sample)
    times = [s["timestamp"] for s in samples]
    gaps = [(b - a) * 1000 for a, b in zip(times, times[1:])]
    summary = {
        "file": path.name, "samples": len(samples),
        "median_interval_ms": round(statistics.median(gaps), 1) if gaps else None,
        "max_interval_ms": round(max(gaps), 1) if gaps else None,
        "peak_rad_s": round(max(math.hypot(*s["rotationRate"].values()) for s in samples), 2),
        "sources": sorted({s["source"] for s in samples}),
    }
    return samples, capture_time(window, entry), summary


def labels(entry):
    phase = (entry.get("phase") or "").strip()
    condition = (entry.get("condition") or "").strip() or "sameFit"
    if phase not in PHASES or condition not in CONDITIONS:
        raise SystemExit(f"Error: {entry.get('file')}: phase must be one of {sorted(PHASES)}, "
                         f"condition one of {sorted(CONDITIONS)}")
    participant = (entry.get("participant_id") or "").strip()
    session = (entry.get("session_id") or "").strip()
    if not participant or not session:
        raise SystemExit(f"Error: {entry.get('file')}: participant_id and session_id are required")
    claim = (entry.get("claimed_id") or "").strip() or (participant if phase == "evaluation" else None)
    return participant, session, phase, condition, claim


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--standardise", choices=("on", "off"), required=True,
                        help="Sensor Logger's 'Standardise Units & Frames' setting during recording")
    parser.add_argument("manifest", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    with args.manifest.open(newline="") as stream:
        entries = list(csv.DictReader(stream))
    trials, failures = [], []
    for entry in entries:
        participant, session, phase, condition, claim = labels(entry)  # labelling errors stop the run
        try:
            samples, started, summary = convert(entry, args.manifest.parent, args.standardise == "on")
        except (OSError, ImportFailure) as error:
            reason = f"{entry['file']}: {error}"
            failures.append({"participantID": participant, "claimedID": claim, "sessionID": session,
                             "phase": phase, "condition": condition, "reason": reason})
            print(f"fail  {reason}", file=sys.stderr)
            continue
        trials.append({
            "id": str(uuid.uuid4()).upper(), "participantID": participant, "claimedID": claim,
            "sessionID": session, "phase": phase, "condition": condition,
            "startedAt": started, "samples": samples,
        })
        print(f"ok    {summary}")
    export = {
        "archive": {"schemaVersion": 1, "trials": trials},
        "failedAttempts": failures,
        "importSource": {"tool": "sensorlogger_to_archive", "standardiseUnitsAndFrames": args.standardise,
                         "accelerationUnit": "g", "manifest": args.manifest.name},
    }
    args.output.write_text(json.dumps(export, allow_nan=False))
    print(f"Wrote {len(trials)} trials; {len(failures)} failed imports kept in failedAttempts -> {args.output}")


if __name__ == "__main__":
    main()
