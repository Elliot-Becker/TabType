# Editing, learned hints and native previews

These are targeted checks against TabType 2.3.1 (`a22fa7e`). The candidate is `db750a4`. The fictional history, correction cases and phrase distributions were committed at `1d59fbf` before changing the prediction code. The geometry replay compares the same set of rectangles through both implementations. The results below measure specific behaviors. Use the separate paired model comparison to assess predictions across broader writing samples.

## What changed when a user edits

The same Swift replays run on 2.3.1 and the candidate. Suggestions are held fixed for the editing replay. Each scenario is a scripted check with a right answer. The percentages from these small sets describe the checks themselves.

| Behavior | 2.3.1 | Candidate |
| --- | ---: | ---: |
| Repeats blocked after a dismissal or recent deletion | 0/8 | 8/8 |
| Valid suggestions left available in the control cases | 7/8 | 8/8 |
| Correct first chunk when a learned hint was expected | 10/16 | 15/16 |
| Entire learned hint matched the reference | 8/16 | 13/16 |
| Correct silence when history was ambiguous or unavailable | 6/10 | 10/10 |
| Incorrect first chunks from history across all 26 cases | 5 | 1 |
| Off-screen caret previews suppressed | 0/32 | 32/32 |
| Visible previews clear of the line and inside the screen | 72/72 | 72/72 |
| Text mirrors on the side with least overlap | 12/24 | 24/24 |

A dismissal or a deletion within eight seconds of insertion can suppress a repeat for up to 15 seconds from the dismissal or insertion. The comparison looks at surrounding text in the same field. Another continuation, changing fields and explicitly requesting a fresh prediction can all allow a new suggestion. This feedback is transient and separate from the opt-in writing history.

The 26 cases in `scoped-history-v2` were added before implementation to cover the behavior under development. They are targeted tests. The remaining miss is a temporary change of habit followed by a return to the old wording. The new rule favored the two newer examples. In both versions, only three cases qualified for a direct fallback without model confirmation. Fully matching fallbacks rose from two to three.

For the pre-existing 144-case fictional writing set, the history index offered nine hints in each run after excluding the source document. Eight matched on the first chunk in both versions. Matches covering the entire hint went from two to five. For the separate eight-case app and conversation fixture, the index supplied six correct hints, zero incorrect hints and two silent results in each version. These counts isolate retrieval from the model.

## Phrase ranking at the length limit

A scripted two-word decoder test varies the odds of two competing final words and the number of ways each can be followed by a third word. The candidate sums the probability of valid endings at the length limit. This avoids favoring a less probable visible word just because its unseen continuation is predictable.

The higher-probability final word won **86/128** cases before and **128/128** after. The same 128 inputs yielded the same counts at beam widths 2, 3 and 9. The comparison used Swift with a scalar substitute for Accelerate on Linux. The candidate test also runs with Accelerate in the Mac suite. This is a controlled distribution check, separate from the Qwen measurements.

## Window and preview verification

- The published 2.3.1 disk image has SHA-256 `0cb65204271866b19da92664801e9f378a164b64cfa207cfbf1b5883d0e82edb`. Its main executable reported both the minimum OS and the SDK as 14.0. The candidate package reported a minimum of 14.0 and the actual build SDK of 26.5.
- A [native window comparison](https://github.com/Elliot-Becker/TabType/actions/runs/50245922958) used a disposable executable to reproduce the older metadata. The center distance from Close to Zoom changed from 40 to 46 points. The repaired and normally linked builds had identical control renders. TabType matched the system window in both configurations. The 1× runner had Reduce Transparency enabled. [Repeating the check with transparency on](https://github.com/Elliot-Becker/TabType/actions/runs/50246112889) confirmed the same spacing and identical hover renders for the repaired and normally linked controls.
- A [packaged window review](https://github.com/Elliot-Becker/TabType/actions/runs/50245594861) opened the real Settings hierarchy with a fictional profile and no typing monitor. The active window showed AppKit hover glyphs when the pointer entered Close. A [fresh build of the old source](https://github.com/Elliot-Becker/TabType/actions/runs/50244915880) also used the newer SDK on this Mac. Comparing those two builds alone would have missed the release packaging problem.
- In a composited dark panel, contrast of the suggested text in the mirror rose from **1.08 to 6.23**. In the light panel it went from **4.54 to 4.74**. These are sampled ratios for the same fictional phrase. The measurement used the eleventh-highest pixel contrast against the modal background in the suggestion-only region, x = 85…249 and y = 3…29, using sRGB relative luminance. It excludes the caret, key hint and typed text.
- The previous preview cut off the end of the long test phrase. The new one wrapped onto two lines, kept the full insertion visible and showed the configured shortcut. The geometry tests use synthetic screen rectangles. The captures verify actual AppKit windows on one virtual display.

## Reproduction

Run [the paired comparisons](../README.md#workflow) from the candidate checkout. Use `eval/tools/compare-editing.sh` for history, feedback and placement. For the scripted probability test use `swift test --filter CappedPhraseTests` on the candidate and copy its test file into a clean 2.3.1 checkout to reproduce the old counts. The older implementation is expected to fail those assertions.
