# Budgets

What "fast enough" is measured against. Only numbers that are already measured or checked somewhere are given; a target with none is **to be decided**.

## The library and the device
- **Library** (what [`tool/profile_app.dart`](../tool/profile_app.dart) builds): 5000 notes, 200 folders, 2000 tasks; a heavy note of 30 pages with 200 strokes of 60 points each; a page with 5000 strokes; written documents of 5, 40 and 140 KB (140 KB is the reference of 100 pages).
- **Reference device:** a tablet of about 2016 (Cortex-A53, 1.6 GHz), taken to be about 12 times slower than the Ryzen 7 that the harness was made on, going by published single-core scores. `PROFILE_TABLET=1` estimates it; it is not a measurement on such a tablet.

## Targets

| What | Target | What is measured today | How |
| --- | --- | --- | --- |
| Start: `main()` to the first frame | to be decided for the reference device | CI warns above 4000 ms on a hosted Linux runner with an empty library; it never fails | job `startup-time` in `.github/workflows/ci.yml` |
| Pen latency | to be decided | no recorded figure | |
| A key in a long document | to be decided | the harness prints it, and an estimate for the reference tablet; no figure is recorded | `PROFILE_ONLY=frames,sweep,doconly` |
| Saving | to be decided | the harness prints it; no figure is recorded | `PROFILE_ONLY=save` |
| Memory of the app | to be decided | the harness prints it at start-up; no figure is recorded | `PROFILE_ONLY=startup` |

## Models on the device
Measured on a desktop, not budgets; details and limits in [benchmarks.md](benchmarks.md).

| What | Measured |
| --- | --- |
| Handwriting reader, one line, 4 threads | 2.25 s (Standard), 1.5 s (Quick), 1.0 s (Light) |
| Handwriting reader, peak memory, including Python | about 2.5 GB |
| Formula reader through the app's own code, one formula | median 561 ms, p90 864 ms, first read 2.0 s |

Speed and memory of the handwriting reader on a tablet are not measured.
