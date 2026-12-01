"""Plot held-out comparison scores from motionid-evaluate; no test-data fitting."""

import argparse
import csv
import json
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import numpy as np


def plot(directory):
    report = json.loads((directory / "report.json").read_text())
    thresholds = {item["method"]: float(item["threshold"]) for item in report["methods"]}
    conditions = ("sameFit", "reinserted", "laterSession")
    methods = ("dtw", "euclidean")
    with (directory / "scores.csv").open(newline="") as stream:
        reader = csv.DictReader(stream)
        required = {"method", "condition", "genuine", "score", "threshold"}
        if not required.issubset(reader.fieldnames or []):
            raise ValueError("scores.csv is missing required evaluator columns.")
        rows = list(reader)
    if not rows:
        raise ValueError("No valid evaluation comparisons. Collect test trials and rerun the evaluator.")
    for method in methods:
        if method not in thresholds or not np.isfinite(thresholds[method]):
            raise ValueError(f"Missing or invalid {method} threshold in report.json.")
    for row in rows:
        if row["method"] not in methods or row["condition"] not in conditions:
            raise ValueError("Unknown method or condition in scores.csv.")
        if row["genuine"] not in ("true", "false"):
            raise ValueError("Expected genuine=true or false in scores.csv.")
        row["score"] = float(row["score"])
        threshold = float(row["threshold"])
        if not np.isfinite(row["score"]) or not np.isfinite(threshold):
            raise ValueError("Non-finite score or threshold in scores.csv.")
        if not np.isclose(threshold, thresholds[row["method"]], rtol=1e-12, atol=1e-12):
            raise ValueError("CSV thresholds differ from report.json; regenerate the report.")

    labels = ("Same fit", "After reinsertion", "Later session")
    fig, axes = plt.subplots(2, 3, figsize=(10, 6), sharey=True, layout="constrained")
    for method, panels in zip(methods, axes):
        for condition, title, ax in zip(conditions, labels, panels):
            subset = [r for r in rows if r["method"] == method and r["condition"] == condition]
            extent = [r["score"] for r in subset] + [thresholds[method]]
            padding = max((max(extent) - min(extent)) * .05, 1e-6)
            left, right = min(0, min(extent) - padding), max(extent) + padding
            for genuine, label, color in (("true", "Genuine", "#0072B2"),
                                          ("false", "Other wearer", "#D55E00")):
                values = np.sort([r["score"] for r in subset if r["genuine"] == genuine])
                if values.size:
                    ax.step(np.r_[left, values, right], np.r_[0, np.arange(1, values.size + 1) / values.size, 1],
                            where="post", label=f"{label} (n={values.size})", color=color)
            if subset:
                ax.set_xlim(left, right)
                ax.axvline(thresholds[method], color="#333333", linestyle="--", linewidth=1,
                           label="Frozen threshold")
                ax.legend(fontsize=7, loc="lower right")
            else:
                ax.text(.5, .5, "No comparisons", ha="center", va="center", transform=ax.transAxes)
            ax.set(title=f"{method.upper()} · {title}", xlabel="Distance score (lower = closer)", ylim=(0, 1.02))
            ax.grid(alpha=.2)
        panels[0].set_ylabel("Cumulative proportion")
    fig.suptitle("Held-out scores: n counts comparisons, not participants", fontsize=12)
    for extension in ("svg", "png"):
        fig.savefig(directory / f"score_distributions.{extension}", dpi=300)
    plt.close(fig)
    print(f"Saved score_distributions.svg and score_distributions.png in {directory}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report_directory", type=Path)
    args = parser.parse_args()
    try:
        plot(args.report_directory)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Error: {error}\n")
