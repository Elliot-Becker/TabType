# Suggestion quality harness

Every change to the suggestion pipeline is measured here before it merges.

```
eval/corpus/   source writing (JSONL: category, app, context, text)
eval/cases/    generated cases (prefix + what the author really typed next)
eval/results/  run outputs (per-case suggestions + summary)
```

See [the 2.3.1 comparison for editing and native previews](reports/adaptive-suggestions.md) for the measured results and limitations.

## Workflow

Run `eval/tools/compare-editing.sh` from a checkout with the 2.3.1 commit available and Swift installed. It builds the old and current Swift implementations against the same fictional histories, correction events and display geometries. The script holds model output fixed, so the scores measure history retrieval and display decisions separately from inference.

For a paired model comparison, build the release evaluator in both checkouts. Run the command below on the candidate with the catalog Qwen3 4B Base i1 Q4_K_M file. Omit `--sets` for the five public sets without writing history. Use a separate output directory for each run.

```bash
python3 -I eval/tools/compare_predictions.py --before /path/to/2.3.1/.build/release/tabtype-eval \
    --model /path/to/model.gguf --out /tmp/tabtype-writing --sets scoped-writing-v1 personal-synthetic
```

The two writing sets use the conversation-aware index. The evaluator holds out the source document for each generated case. The named cases use a separate training corpus. The comparison checks both revisions against the same model, case and corpus hashes, flags, IDs and reference text.

```bash
./Scripts/build.sh eval                                   # builds .build/release/tabtype-eval
.build/release/tabtype-eval make-cases eval/corpus/seed.jsonl --out eval/cases/seed-v1.jsonl

# v2 (llama.cpp) backend
.build/release/tabtype-eval run --model <file.gguf> --cases eval/cases/seed-v1.jsonl \
    --baseline eval/results/phase0-v1-mlx-qwen3-4b.json

# (The v1 MLX baseline in eval/results/ was recorded with the app's old --eval mode,
#  removed in the Phase 8 cutover; it stays as a frozen reference.)

.build/release/tabtype-eval report <run.json> --baseline <other.json>
```

Keep `seed-v1.jsonl` frozen so numbers stay comparable; add new case sets under a new
name instead of regenerating it. Add your own writing as extra corpus files (keep
private text out of git).

## App, conversation, and screen context

`scoped-writing-v1.jsonl` gives several conversations and apps the same typed
prefix with different continuations. Its separate training corpus contains
similar past writing. Two cases have no relevant scoped history, so a hint
from another chat counts as a wrong suggestion.

```bash
for scope in global app conversation; do
    .build/release/tabtype-eval run --backend history \
        --cases eval/cases/scoped-writing-v1.jsonl \
        --history eval/corpus/scoped-writing-v1.jsonl --history-scope "$scope" \
        --out "/tmp/tabtype-history-$scope.json"
done
```

The history backend scores retrieved hints without loading a GGUF model. To
measure user-facing suggestions, run the decoder with the same `--history` and
`--history-scope` flags and compare with a run without `--history`. The current
app behavior uses `conversation`, which retains app-level fallback. The CLI
defaults to `global` for existing evaluation commands. Use numeric case IDs
from `make-cases` with their original corpus for leave-one-out evaluation, and
named IDs like these fixtures use with a separate training corpus.

On these eight synthetic cases, global, app, and conversation lookup produced
two, five, and six correct hints respectively. Conversation lookup also skipped
both cases without relevant history.

With Qwen3-0.6B Q4_K_M Instruct, a fixed `--threshold 0.45`, and a four-word cap,
the decoder without history got one first chunk right. Scoped history with the
repeated-phrase fallback got six right. Both runs showed zero incorrect first
chunks. Accepted characters per case rose from 0.25 to 9.38, with two suggestions
containing an incorrect trailing word in the scoped run. The case set contains
deliberately repeated phrasing and measures behavior on that pattern.

```bash
.build/release/tabtype-eval run --model <file.gguf> --template chatml-nothink \
    --threshold 0.45 --max-words 4 --cases eval/cases/scoped-writing-v1.jsonl \
    --history eval/corpus/scoped-writing-v1.jsonl --history-scope conversation \
    --out /tmp/tabtype-scoped.json
```

Run the same command without `--history` and `--history-scope` for the baseline.

`focused-screen-v1.jsonl` pairs identical prefixes with different replies and
includes both relevant text and synthetic whole-window captures. Vary only
the screen input to see how the model responds to competing context. Live OCR
and Accessibility extraction are exercised separately on macOS.

```bash
for screen in none unfiltered focused; do
    .build/release/tabtype-eval run --model <file.gguf> --template chatml-nothink \
        --threshold 0 --max-words 4 \
        --cases eval/cases/focused-screen-v1.jsonl --screen-context "$screen" \
        --out "/tmp/tabtype-screen-$screen.json"
done
```

An ungated CPU run of the eight screen cases with Qwen3-0.6B Q4_K_M Instruct,
`--template chatml-nothink`, and a four-word cap produced zero, five, and seven
correct first chunks for `none`, `unfiltered`, and `focused`. Accepted characters
per case rose from 0.00 to 7.62 to 10.00. [Model weights](https://huggingface.co/unsloth/Qwen3-0.6B-GGUF/blob/main/Qwen3-0.6B-Q4_K_M.gguf)

## Metrics

Each suggestion is scored by simulating Tab presses word by word against what the
author actually typed, stopping at the first chunk that differs.

| Metric | Meaning |
|---|---|
| accepted chars / case | Characters saved per suggestion opportunity — the headline number |
| next-word recall | Cases where the first accepted chunk was right |
| precision | Of suggestions shown, how many had a right first chunk |
| wrong-show rate | Cases where a wrong suggestion was shown (noise the user sees) |
| fully right (when shown) | Of suggestions shown, how many were right in every word |
| wrong words shown / case | Words shown past the last right one — what a long suggestion costs |
| latency p50/p95 | Wall time per suggestion |

`--noise` adds what a live capture adds to the context: window chrome and a
window's worth of unrelated text around OCR'd context, and an unrelated clipboard.

Tune the show threshold from one ungated decoder run:

```bash
.build/release/tabtype-eval run --model <file.gguf> --cases eval/cases/seed-v1.jsonl --out ungated.json
.build/release/tabtype-eval sweep ungated.json
```

## Your own writing (private)

`python3 -I eval/tools/build_personal_cases.py` turns what you typed (as recorded
in your local `~/Library/Logs/TabType/tabtype.log`, with the screen context you
saw) into cases at `eval/private/personal-v1.jsonl` — gitignored, never shared.
Run the eval on it like any case set. `--history <corpus>` adds your other
messages as personal history (leave-one-out), `--plain-chat` drops the
conversation framing.

What the maintainer's own writing (867 cases, mostly chat) showed, Qwen3-4B base:
- Real chat is much harder than seed-v1: next-word recall tops out at ~32%.
  Finishing a half-typed word is right 53–65% of the time when shown; guessing
  the next word at a boundary only 21–32% → show bars of 0.08 mid-word and 0.15
  at a boundary (fewer wrong ghosts on both sets, same characters saved).
- Screen context helps (recall 27.5 → 31.0%); learning from your writing helps
  (+5% characters with only 177 messages); "Name: …" conversation framing only
  helps when the context really is a labelled transcript (OCR text: 31.8 → 33.4%
  chat recall without it).
- Gemma 4 E4B is no better than Qwen3-4B here (30.2 vs 31.0% recall) and slower
  (217 vs 148 ms).

## Suggestion length and capture noise (seed-v1, Qwen3-4B base, header, threshold 0.2)

The first-word numbers (recall 58.3%, precision 73.2%) don't depend on length;
what changes is how much wrong text follows a right first word.

| max words · extension bar | chars / case | fully right | wrong words / case |
|---|---|---|---|
| 1 | 2.30 | 73.2% | 0.21 |
| 2 · 0.3 | 3.16 | 60.8% | 0.39 |
| 8 · 0.3 (previous default) | 3.43 | 54.9% | 0.69 |
| 2 · 0.5 | 2.82 | 68.6% | 0.28 |
| 4 · 0.5 | 2.92 | 66.7% | 0.33 |
| 4 · 0.7 | 2.68 | 70.6% | 0.26 |
| 4 · none (Cotypist-style: run to the cap) | 3.81 | 19.6% | 1.67 |
| 4 · 0.2 (previous default) | 3.62 | 39.2% | 0.95 |

0.5 looked best on paper but in real typing made almost every suggestion one
word (the next word rarely clears 0.5), so a Tab chain needed a new prediction
per word. 0.2 keeps ~95% of the uncapped characters with ~40% fewer wrong words.

On the author's own writing (867 cases, with history), 0.2 still left 78% of
suggestions a single word. The default is now **0.05**:

| extension bar | words shown | multi-word | chars / case | fully right | wrong words / case |
|---|---|---|---|---|---|
| 0.2 | 1.37 | 22% | 1.37 | 27.9% | 0.98 |
| 0.1 | 1.79 | 41% | 1.42 | 20.5% | 1.39 |
| **0.05 (default)** | **2.20** | **57%** | **1.46** | **15.2%** | **1.79** |
| 0 | 2.47 | 69% | 1.47 | 11.5% | 2.06 |

The first word is the same at every bar; Tab accepts one word at a time, so a
wrong trailing word only costs a glance.

### Phrase search (4 words, bar 0.2)

| | chars / case | recall | fully right | wrong words / case | p50 |
|---|---|---|---|---|---|
| greedy extension of the best first word | 3.62 | 58.3% | 39.2% | 0.95 | 90 ms |
| beam of 9 over all first words | 3.24 | 54.7% | 51.4% | 0.64 | 232 ms |
| **beam of 9 from the best first word (default)** | **3.42** | **58.3%** | **48.4%** | **0.72** | **147 ms** |

The beam (Cotypist's search: 9 phrases, 3 next tokens each, ranked by total
probability) finds phrases that are right in full far more often. Letting it
also swap the first word cost first-word recall, so it starts from the best
first word. Dropping phrases that already score below the best finished one is
exact and cut latency from 253 to 147 ms.

Capture noise (`--noise`, 4 words · 0.5): light chrome changes nothing; a window's
worth of unrelated text costs ~3 points of precision (73.2 → 70.3%, wrong-show
21.4 → 24.0%). Labelling the context sections and closing them with a separator
before the typed text did not help reliably (docs +8 pts recall, email −7 pts), so
the plain layout stays.

## Phase 3 — model and prompt selection (seed-v1, 192 cases)

Each model runs the v2 decoder with its catalog prompt template. The show threshold
is tuned per model: the highest accepted chars/case with wrong-shows ≤ 25% of cases.

| Model | Size | Prompt | Threshold | Recall | Precision | Wrong-show | Chars/case | p50 |
|---|---|---|---|---|---|---|---|---|
| **Qwen3-4B base** | 2.5 GB | base | 0.20 | **56.2%** | 70.6% | 23.4% | **3.49** | 104 ms |
| **Qwen3-1.7B base** | 1.1 GB | base | 0.20 | 52.1% | 69.4% | 22.9% | 3.07 | 44 ms |
| Gemma 4 E2B base | 3.4 GB | base | 0.20 | 50.0% | 67.1% | 24.5% | 2.93 | 76 ms |
| Gemma 4 E4B base | 5.3 GB | base | 0.25 | 47.4% | 74.0% | 16.7% | 2.86 | 117 ms |
| Qwen3-4B Instruct 2507 | 2.5 GB | chat (prefill) | 0.60 | 44.8% | 64.2% | 25.0% | 3.22 | 124 ms |
| Gemma 4 E2B Instruct | 3.4 GB | chat (prefill) | 0.75 | 43.8% | 64.1% | 24.5% | 3.02 | 82 ms |
| Qwen3-0.6B base | 0.4 GB | base | 0.25 | 38.0% | 62.4% | 22.9% | 1.95 | 23 ms |
| *v1 (MLX, Qwen3-4B Instruct)* | 2.3 GB | v1 | — | 37.0% | 37.8% | 60.9% | 2.19 | 296 ms |

Findings:
- **Base models win.** Instruct models are overconfident (peaky probabilities), so at
  equal noise they must be gated much harder and lose ~10 points of recall. They stay
  in the catalog for people who want instruction-following, with their own thresholds.
- The author-labelled base prompt (`Name: reply` under the conversation) beat the
  Phase 2 generic prompt by 1–2 points on every model (within noise on this set).
- Bigger is not automatically better: Gemma 4 E4B trails Qwen3-4B here. The set is
  English-only, so multilingual strengths are untested.
- Recommendations: 8 GB → Qwen3-1.7B base; 16 GB+ → Qwen3-4B base.

## Results (seed-v1, 192 cases)

| | v1 MLX · Qwen3-4B-Instruct | v2 decoder · Gemma 4 E2B base | v2 decoder · Qwen3-0.6B base |
|---|---|---|---|
| accepted chars / case | 2.19 | **2.79** | 2.04 |
| next-word recall | 37.0% | **48.4%** | 39.6% |
| boundary recall | 32.8% | 39.1% | 23.4% |
| mid-word recall | 45.3% | 67.2% | **71.9%** |
| precision | 37.8% | **66.0%** | 58.0% |
| wrong-show rate | 60.9% | **25.0%** | 28.6% |
| latency p50 | 296 ms | 73 ms | **21 ms** |

v2 numbers use the default decoder (4 candidates, extension 0.3, ≤4 words) and
show threshold 0.2. Ungated, Gemma 4 E2B reaches 53.6% recall / 3.13 chars per case.

## Paired comparisons with TabType 2.3.0

On Apple silicon, build the release evaluator for commit `3047e699ab9f3bdacb3fa10ee35981c58a8264e6` in a separate checkout and the candidate in the current checkout. Run the following at the candidate root.

```sh
python3 -I eval/tools/compare_predictions.py \
  --before ../TabType-2.3.0/.build/release/tabtype-eval \
  --model /path/to/Qwen3-4B-Base.i1-Q4_K_M.gguf \
  --out /tmp/tabtype-comparison
```

The script checks model and fixture hashes, matching evaluation settings and case order. Both builds run on the same Mac. Use `comparison.json` for counts. Look at correct and incorrect first chunks together. Hiding every uncertain suggestion can improve precision while saving less typing. An exact match also misses plausible alternatives.

Keep the 192 seed and 144 holdout examples separate from the targeted checks. The 44 context cases include fields where silence is correct. The eight focused-screen cases provide prepared text. The eight long conversation cases exercise relevance selection with six corrections and two confirmations. None of the model comparisons reads a user's screen. The native Vision test processes an in-memory image separately.

Run inference on a Mac with working Metal support. In verification, the hosted Mac stalled during its first model evaluation. The hosted workflow runs the Swift suite, renders test windows and checks the installer. It does not download model weights. For the native inference tests, place or link the GGUF in the checkout's ignored `models/` folder and run `swift test --filter LlamaIntegrationTests`. The adapter test additionally requires a compatible adapter.

## Phase 0 baseline (seed-v1, 192 cases)

| | v1 MLX · Qwen3-4B-Instruct 4-bit | llama.cpp greedy spike · Gemma 4 E2B base Q4_K_M |
|---|---|---|
| accepted chars / case | 2.19 | 1.72 |
| next-word recall | 37.0% | 28.1% |
| boundary recall | 32.8% | **39.1%** |
| mid-word recall | 45.3% | 6.2% (no token healing yet) |
| precision | 37.8% | 29.7% |
| wrong-show rate | 60.9% | 66.7% (no confidence gate yet) |
| latency p50 / p95 | 296 / 478 ms | **83 / 129 ms** |
