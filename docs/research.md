# Research scope and decisions

Working question: **How well does a small on-phone AirPods gesture profile transfer across reinsertion and a later session, and what enrollment effort does that require?**

The contribution must come from the measured result. Head-gesture authentication already exists. Neither a SwiftUI interface nor the use of DTW establishes novelty.

## Implementation choices

| Choice | Reason and cost |
| --- | --- |
| Native iPhone app | Directly implements the lab's phone-based enrollment/authentication request. Core Motion supplies headphone motion; a browser would still need a native acquisition bridge. |
| Local files, no service | Keeps the full loop small and usable without network setup. This is a research interface, not a remote door-unlock security protocol. |
| Gyroscope templates | Fits a small pilot without training a neural model. Acceleration and attitude are retained for inspection, but do not silently enter the primary matcher. |
| Constrained DTW | Permits modest timing differences between repetitions. It can also align different people's gestures too well; the held-out evaluation decides whether this tradeoff helps. |
| Preserve amplitude | No per-recording z-score or unit-amplitude normalization. Such normalization could remove identity information. Orientation/fit differences remain a source of error. |
| Resample to 64 points | Bounds computation. Normalized time removes absolute duration from the matching representation; the original timestamps remain available, but duration is not currently a score feature. |
| One frozen global threshold | Uses separate genuine and other-person calibration scores. Minimizes balanced calibration error; it is not a security operating-point guarantee. Report both error types. |
| Euclidean baseline | Tests whether warping adds value using identical input recordings and an independently calibrated baseline threshold. No threshold is selected from held-out results. |
| One reported ear per trial | Apple's public API delivers a single headphone source at a time. Unknown/switched sources and interrupted recordings are retries, not new identities or bilateral measurements. |

Quality gates and signal constants are engineering defaults, not validated biological thresholds. Inspect them with engineering recordings before the study. Once held-out collection begins, keep the algorithm fixed. If it changes, use a new study rather than quietly replacing the reported method.

The fixed preprocessing checks at least 80 samples spanning 3.5–4.5 seconds, strictly increasing timestamps and no interval above 120 ms. The first 0.4 seconds must have angular-speed RMS at most 0.2 rad/s; its three-axis mean is subtracted. Activity is angular speed above 0.15 rad/s, with at least 0.35 seconds between the first and last active samples and a peak of at least 0.3 rad/s after the baseline window. These rules are versioned as `gyro-template-v2`. The active span receives 0.1 seconds of padding on either side and is linearly resampled. DTW uses a seven-index band, Euclidean local vector cost and accumulated cost divided by 128. A claim's score is the average of its three nearest enrollment distances. These checks validate usable motion; they do not verify that exactly two nods occurred or establish liveness.

No ultrasound, robot control, pedestrian tracking, ear-canal audio capture or heartbeat model is needed for this milestone. Prithiv's acoustic references provide useful context; they are not implementations of this public-API motion pipeline. AccLock does demonstrate a separate heartbeat-based AirPods adaptation, so heartbeat should not be described as categorically impossible.

## Smallest useful procedure

First finish the two-person engineering demonstration. Check persistence after relaunch, a genuine claim, a different-person claim, a disconnected recording and exported replay. Successful software behavior is the deliverable at this stage, regardless of whether the two identities separate well.

For an exploratory poster study, propose **12 participants across two sessions** to Prithiv. This is a practical starting scope, not a power calculation or an acceptance threshold. The lab decides recruitment, approval, consent and earbud hygiene. Use the same physical device/pair and side for everyone so hardware does not identify the person.

| Stage | Per participant | Purpose |
| --- | --- | --- |
| Session 1, initial fit | 5 enrollment + 5 independent calibration recordings | Build profiles and later select a threshold. |
| Same fit | 10 held-out recordings, without removing the earbud | Within-fit reference. Save blinded if cohort calibration is incomplete. |
| Reinsertion | Remove and reinsert the same side; 10 held-out recordings | Immediate fit transfer. Keep session ID; change condition. |
| Cohort calibration | Freeze after all enrollment/calibration records exist | Exclude every held-out record from selection. Release scores only afterward. |
| Later session | 10 held-out recordings at least 24 hours after the person's last first-session recording | Session transfer. Use a new session ID and the later-session condition; the app and evaluator enforce both. |

Each person performs the same two comfortable nods at a natural pace. No person-specific secret gesture, pace coaching or practice until a rejection becomes an acceptance. Record failed acquisitions and retries. A fresh recording is a trial; samples within it are not repetitions.

Offline, score each held-out recording against its own profile and every other enrolled profile. The latter are zero-effort impostor comparisons, **not** observed imitation attacks. For the live demonstration, explicitly select another person's claim and retain that decision too. Do not claim spoof resistance, open-population security or protection against replay/injection from this procedure.

Report the cohort size, completed sessions, trial counts, failed acquisitions, per-person and per-condition FAR/FRR, and exact denominators. Show how same-fit results change after reinsertion and a later session. Report computation latency separately from the four-second recording and user interaction. No pooled accuracy headline or confidence interval that treats correlated claim comparisons as independent people.

Five enrollment recordings take at least 30 seconds of programmed countdown/capture time, before permissions, fitting, taps and retries. Five calibration recordings add another 30 seconds. A 40-recording session has a four-minute programmed lower bound; plan roughly 10–20 minutes per person including fitting, instructions, reinsertion and retries. This is a planning estimate to replace with measured time, not a study result.

If identities overlap badly, report that result and the fit/session sensitivity. Repeatedly tuning until the same test set looks good would weaken the paper. A clear limitation can be a useful result if it is well measured and relevant to the interaction.

## Paper route

CHI 2027 Posters closes **January 21, 2027, Anywhere on Earth**. The official call requires an anonymous single-column extended abstract of up to four pages excluding references, an A0 poster and key discussion points. Accepted work appears in the ACM Digital Library as CHI Extended Abstracts; the track is **non-archival**, distinct from a CHI full paper. The call accepts prototypes with or without evaluation, but a working prototype still needs a justified contribution.

A defensible paper structure is: problem and prior art; public-API system and constraints; frozen study procedure; actual same-fit/reinsertion/later-session findings; limitations and interaction implications. Write the abstract and conclusion after the findings exist. The present implementation supplies methods and reproducible analysis, not a completed empirical paper.

Before submission, the lab must settle authorship, the applicable ethics statement and its review of claims. Keep a truthful record of AI assistance to code and writing for the venue's authorship policy.

## Inspected sources

1. Apple. [What's new in Core Motion, WWDC23](https://developer.apple.com/videos/play/wwdc2023/10179/). Headphone motion availability, per-sample source and one-earbud-at-a-time behavior.
2. Apple. [CMHeadphoneMotionManager](https://developer.apple.com/documentation/coremotion/cmheadphonemotionmanager). Required motion permission and acquisition API. Values are Core Motion processed measurements, not a claim of raw hardware access or a guaranteed sampling rate.
3. Wang and Zhang. 2021. [Nod to Auth: Fluent AR/VR Authentication with User Head-Neck Modeling](https://yangzhang.dev/research/Nod-to-auth/Nod-to-auth.pdf). CHI Extended Abstracts. DOI: 10.1145/3411763.3451769. Direct prior head-gesture authentication work; different apparatus and model.
4. Xu et al. [HeadText: Exploring Hands-free Text Entry using Head Gestures by Motion Sensing on a Smart Earpiece](https://arxiv.org/abs/2205.09978). arXiv version, 2022. Gyroscope segmentation and KNN/DTW for gesture recognition, not proof of identity verification.
5. Zou et al. 2024. [EarPrint](https://yongpanzou.github.io/documents/EarPrintIOTJ.pdf). IEEE Internet of Things Journal. DOI: 10.1109/JIOT.2024.3417622. Behavioral/physiological microphone acoustics with a custom earphone prototype.
6. Hu et al. 2024. [LR-Auth](https://laserhu.github.io/profile/papers/IMWUT%2725.pdf). IMWUT 8(4), Article 155. DOI: 10.1145/3699793. Ear-canal audio correlations with a custom prototype. This appears to be the SMU reference, but the original chat URL was truncated, so the identity is not confirmed.
7. Wang et al. 2026. [AccLock: Unlocking Identity with Heartbeat Using In-Ear Accelerometers](https://arxiv.org/html/2605.11901v1). A separate passive heartbeat approach with denoising and learned embeddings, including an AirPods adaptation. It does not make the present gesture matcher an implementation of AccLock.
8. ACM CHI. [2027 Posters call](https://chi2027.acm.org/authors/posters/). Submission requirements and publication status, checked December 1, 2026.

Code and notes were developed with ChatGPT assistance. External papers informed decisions; no third-party implementation is represented as original code here.
