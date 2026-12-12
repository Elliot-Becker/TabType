# Long conversation corrections

Eight fictional, AI-authored chat examples created on 2026-12-11. There is no user writing, clipboard or screen data. The cases share a volunteer planning conversation. Six messages explicitly correct a previous fact. Two confirm it.

This is a targeted regression test for what happens at the 1,500-character screen budget in the base evaluator with `--screen-select relevant`. A matching older line falls just outside the budget while a correction sits just inside it. A retrieval strategy that only considers omitted lines can reinsert the older fact and displace its correction. The app uses a separate per-app budget.

The cases are correlated and deliberately probe one failure. Report them separately from the existing prediction sets. Preserve the fixture and compare both binaries with identical flags and model weights.
