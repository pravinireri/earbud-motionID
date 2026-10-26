from pathlib import Path
import pandas as pd
import numpy as np

OUT = Path("output")
OUT.mkdir(exist_ok=True)

summaries = []
converted = []
checks = []

for trial in ["T01", "T02", "T03", "T04", "T05"]:
    path = Path("data") / f"{trial}.csv"
    df = pd.read_csv(path)

    # audit timestamps and source data
    t = pd.to_numeric(df["seconds_elapsed"], errors="coerce")
    dt = t.diff()
    source = df["devicelocation"].astype("string").str.strip().str.lower()

    # look at columns
    cols = [
        c for c in df.select_dtypes(include="number").columns
        if c not in ["time", "seconds_elapsed"]
    ]

    summaries.append({
        "trial": trial,
        "rows": len(df),
        "sources": source.value_counts(dropna=False).to_dict(),
        "source_changes": int(source.ne(source.shift()).sum() - 1),
        "duration_s": t.max() - t.min(),
        "median_interval_s": dt[dt > 0].median(),
        "largest_interval_s": dt.max(),
        "duplicate_timestamps": int(df["time"].duplicated().sum()),
        "decreasing_timestamps": int((dt < 0).sum()),
        "missing_timestamps": int(t.isna().sum()),
        "missing_sensor_values": int(df[cols].isna().sum().sum()),
        "nonfinite_sensor_values": int(
            (~np.isfinite(df[cols].to_numpy(dtype=float))).sum()
        ),
    })

    # keep original timestamp
    out = pd.DataFrame({
        "trial": trial,
        "source_file": path.name,
        "source_row": np.arange(2, len(df) + 2),
        "time": df["time"],
        "seconds_elapsed": df["seconds_elapsed"],
        "reported_source": df["devicelocation"],
    })

    valid_source = source.isin(["left", "right"])
    for ear in ["left", "right"]:
        mask = source.eq(ear)
        for col in cols:
            out[f"{ear}_{col}"] = df[col].where(mask)

    out["source_status"] = source.where(valid_source, "unknown_or_missing")
    converted.append(out)

    # verify data
    errors = []
    if len(out) != len(df):
        errors.append("row count mismatch")
    if not out["time"].equals(df["time"]):
        errors.append("timestamp changed")

    for ear in ["left", "right"]:
        mask = source.eq(ear)
        for col in cols:
            expected = df[col].where(mask)
            if not out[f"{ear}_{col}"].equals(expected):
                errors.append(f"value mismatch: {ear}_{col}")

    checks.append({
        "trial": trial,
        "status": "PASS" if not errors else "FAIL",
        "errors": "; ".join(errors),
    })

pd.DataFrame(summaries).to_csv(OUT / "trial_summary.csv", index=False)
pd.concat(converted, ignore_index=True).to_csv(
    OUT / "converted_samples.csv", index=False
)
pd.DataFrame(checks).to_csv(OUT / "verification_report.csv", index=False)

print(pd.DataFrame(checks).to_string(index=False))
print(f"\nSaved outputs in: {OUT.resolve()}")