# Fableglass 2.3, build 9: release candidate

31 December 2026. Build 8 with one change: the app no longer says anything about the Home Screen icon. Not yet run on an iPhone.

| | |
|---|---|
| IPA made from | commit `e0af84ecfdbdd6b4fc4a80176db81e0553b31202` |
| IPA | [Fableglass-2.3-build9-unsigned-ipa](https://github.com/s0ndvyr/Fableglass/actions/runs/52907300946/artifacts/18305993902), 19,482,475 bytes |
| SHA-256 | `86fbf9204e8b7e85229defcea881df668ccba4bb78dc1921c227d288c34d47f8` |

Why: on the owner's iPhone, iOS accepted every request but went on reporting the main icon, so the app could never confirm a change that had worked.

| Focused check, iOS 18.6 simulator | Result |
|---|---|
| Settings in all 22 worlds, with iOS accepting and then refusing each icon | No message, and nothing moved. Two checks failed at first because of a mistake in the test, and passed once it was corrected |
| Icon requests | 25 passed |
| All 22 icons on the Home Screen, recognised from pixels | Passed |
| Settings text readable in all 22 worlds | Passed |
| Settings screens with real touches, and worlds remembered after a restart | Passed |
| The finished IPA, on Linux | All 23 checks passed |
| The full suite, and other iOS versions | Not repeated for this change |

---

# Fableglass 2.3, build 8: release candidate

30 December 2026. Not yet run on an iPhone.

| | |
|---|---|
| Started from | `fableglass-2.2-development`, commit `0a88129` (2.2 build 7) |
| Branch | `fableglass-2.3-hotfix` |
| IPA made from | commit `7e11fd9c7e328e652c47d7597a091f136dbaf884`, which is written inside it |
| IPA | [Fableglass-2.3-build8-unsigned-ipa](https://github.com/s0ndvyr/Fableglass/actions/runs/52876865162/artifacts/18294322293), 19,489,731 bytes |
| SHA-256 | `bb0e03d71c3563a4b5769cdbe50f9513edc90afc66459b94102e784a733f74ea` |

Later commits on the branch change three tests, this file and the workflows. The app's own code is the same as in the IPA.

The faults, their causes and their tests are in `docs/AUDIT-2.3.md`, inside `Fableglass.zip`.

## Tests

| What | Where | Result |
|---|---|---|
| Engine | Mac | 78 passed, 3 skipped. Two need real camera files, one only makes pictures |
| App | iPhone simulator | 75 of 78 passed at first. The three failures were faults in tests, described below. Corrected, their suites passed: 22 of 22 |
| Every sheet, previews and icons | iOS 26.2 simulator | 34 passed |
| Real taps and swipes | iOS 26.2 simulator | 7 passed |
| Icons on the Home Screen, all 22 | iOS 18.6 simulator | Passed. Recognised from pixels |
| Y2K Cyber, Dark, Neo-Brutalism, Y2K Cyber | iOS 26.2 simulator | Passed. The simulator accepted the first and then refused, with error 35, and the app said so each time |
| The finished IPA | Linux | All 20 checks passed |
| The screen tests on iOS 18.6 and 26.5 | | **Not run for this build** |
| Anything on an iPhone | | **Not run** |

The three failures: one test still expected version 2.2, one left entries in a list that another test counted, and one moved a folder to imitate a card being taken out, which iOS's bookmark simply followed.

## Measurements

Build 7 and build 8, in simulators. Cloud Macs vary by a fifth or more from one run to the next, so only large differences mean anything.

| | Build 7 | Build 8 |
|---|---|---|
| Forgetting 500 deleted files | 1.15 s | 0.003 s |
| Memory for one thumbnail of a RAW file other than CR3 | 91.6 MB | 0.6 MB |
| Reads of a damaged video scrolled past 4 times | 4 | 1 |
| Icon asked for after its world appears | 0.11 s | 0.11 s |
| 1000 photos listed | 0.43 s | 0.58 s |
| Peak memory while browsing them | 296 MB | 304 MB |
| Importing 150 files while changing worlds, same Mac, two runs each | 67.8 and 60.8 s | 67.9 and 62.4 s |

The rows after the third show no real change. An earlier comparison of importing seemed to show build 8 at half the speed. It had been disturbed by data left over between runs, and disappeared with a clean simulator each time.
