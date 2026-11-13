from pathlib import Path
import pandas as pd
import numpy as np
import matplotlib.pyplot as plt

# load csv into dataframe
path = Path("data") / "direction_test.csv"
df = pd.read_csv(path)

# print column names
print(df.columns.tolist())

# print first 5 rows
print(df.head())

# FIGURE 1: orientation over time
fig1, axes1 = plt.subplots(3, 1, figsize=(12, 8), sharex=True)

# plot pitch
axes1[0].plot(df["seconds_elapsed"], df["pitch"])
axes1[0].set_ylabel("Pitch")
axes1[0].set_title("Pitch Over Time")
axes1[0].grid(True)

# plot roll
axes1[1].plot(df["seconds_elapsed"], df["roll"])
axes1[1].set_ylabel("Roll")
axes1[1].set_title("Roll Over Time")
axes1[1].grid(True)

# plot yaw
axes1[2].plot(df["seconds_elapsed"], df["yaw"])
axes1[2].set_ylabel("Yaw")
axes1[2].set_xlabel("Time (seconds)")
axes1[2].set_title("Yaw Over Time")
axes1[2].grid(True)


# FIGURE 2: angular velocity over time
fig2, axes2 = plt.subplots(3, 1, figsize=(12, 8), sharex=True)

# plot rotation x
axes2[0].plot(df["seconds_elapsed"], df["rotationRateX"])
axes2[0].set_ylabel("Rotation Rate X")
axes2[0].set_title("Rotation Rate X Over Time")
axes2[0].grid(True)

# plot rotation y
axes2[1].plot(df["seconds_elapsed"], df["rotationRateY"])
axes2[1].set_ylabel("Rotation Rate Y")
axes2[1].set_title("Rotation Rate Y Over Time")
axes2[1].grid(True)

# plot rotation z
axes2[2].plot(df["seconds_elapsed"], df["rotationRateZ"])
axes2[2].set_ylabel("Rotation Rate Z")
axes2[2].set_xlabel("Time (seconds)")
axes2[2].set_title("Rotation Rate Z Over Time")
axes2[2].grid(True)


# FIGURE 3: relative orientation
fig3, axes3 = plt.subplots(3, 1, figsize=(12, 8), sharex=True)

# calculate changes from neutral baseline
neutral_data = df[df["seconds_elapsed"] <= 2]

neutral_pitch = neutral_data["pitch"].mean()
neutral_roll = neutral_data["roll"].mean()
neutral_yaw = neutral_data["yaw"].mean()

df["pitch_change"] = df["pitch"] - neutral_pitch
df["yaw_change"] = df["yaw"] - neutral_yaw
df["roll_change"] = df["roll"] - neutral_roll


# plot pitch change
axes3[0].plot(df["seconds_elapsed"], df["pitch_change"])
axes3[0].set_ylabel("Pitch Change")
axes3[0].set_title("Relative Pitch Over Time")
axes3[0].grid(True)

# plot yaw change
axes3[2].plot(df["seconds_elapsed"], df["yaw_change"])
axes3[2].set_ylabel("Yaw Change")
axes3[2].set_xlabel("Time (seconds)")
axes3[2].set_title("Relative Yaw Over Time")
axes3[2].grid(True)

# plot roll change
axes3[1].plot(df["seconds_elapsed"], df["roll_change"])
axes3[1].set_ylabel("Roll Change")
axes3[1].set_title("Relative Roll Over Time")
axes3[1].grid(True)



# FIGURE 4: not done yet



# neutral classification
neutral_threshold = 0.1047

df["returned_to_neutral"] = (
    (df["pitch_change"].abs() < neutral_threshold) &
    (df["yaw_change"].abs() < neutral_threshold) &
    (df["roll_change"].abs() < neutral_threshold)
)

# direction classification
direction_threshold = 0.2094

pitch = df["pitch_change"]
yaw = df["yaw_change"]

pitch_active = pitch.abs() > direction_threshold
yaw_active = yaw.abs() > direction_threshold

df["direction"] = "uncertain"

# returned to neutral
df.loc[df["returned_to_neutral"], "direction"] = "neutral"

# pitch movement only
df.loc[pitch_active & ~yaw_active & (pitch > 0), "direction"] = "up"
df.loc[pitch_active & ~yaw_active & (pitch < 0), "direction"] = "down"

# yaw movement only
df.loc[yaw_active & ~pitch_active & (yaw > 0), "direction"] = "right"
df.loc[yaw_active & ~pitch_active & (yaw < 0), "direction"] = "left"

# both axes active
df.loc[pitch_active & yaw_active, "direction"] = "mixed"


# gyroscope magnitude
df["gyro_magnitude"] = np.sqrt(
    df["rotationRateX"] ** 2 +
    df["rotationRateY"] ** 2 +
    df["rotationRateZ"] ** 2
)

# detect when movements stops
stop_threshold = 0.15
df["stopped"] = (
    df["gyro_magnitude"]
    .rolling(window = 10, min_periods = 10)
    .max() < stop_threshold
)


# display results
changed = (
    df["direction"].ne(df["direction"].shift()) |
    df["stopped"].ne(df["stopped"].shift()) |
    df["returned_to_neutral"].ne(df["returned_to_neutral"].shift())
)

print(
    df.loc[
        changed,
        [
            "seconds_elapsed",
            "direction",
            "stopped",
            "returned_to_neutral"
        ]
    ].to_string(index=False)
)



# display figures
plt.show()