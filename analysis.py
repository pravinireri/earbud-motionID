from pathlib import Path
import pandas as pd
import numpy as np
import matplotlib.pyplot as plt

# figure
fig, axes = plt.subplots(5, 1, figsize=(10, 12))

labels = {
    "T01": "left earbud",
    "T02": "right earbud",
    "T03": "both earbuds",
    "T04": "left then right",
    "T05": "right then left",
}

for trial in ["T01", "T02", "T03", "T04", "T05"]:

    # load data
    path = Path("data") / f"{trial}.csv"
    df = pd.read_csv(path)


    # compute magnitude
    df["magnitude"] = np.sqrt(
        df["rotationRateX"] ** 2 +
        df["rotationRateY"] ** 2 +
        df["rotationRateZ"] ** 2
    )

    # plot magnitude against elapsed time
    elapsedTime = df["seconds_elapsed"] - df["seconds_elapsed"].iloc[0]

    ax = axes[int(trial[-1]) - 1]
    ax.plot(elapsedTime, df["magnitude"])
    ax.set_title(labels[trial])
    ax.set_xlabel("elapsed time (seconds)")
    ax.set_ylabel("angular speed")

# save figure
plt.tight_layout()
fig.savefig("output/motion_comparison.png", dpi = 300)
plt.show()


