# PLAN

Open work is ordered below. Completed history is in [docs/PLAN_LOG.md](docs/PLAN_LOG.md); stable purpose is in [INTENT.md](INTENT.md).

## Active

- [ ] Migrate the [interactive README](docs/plan_context/elm.md) to Elm with the shared Ghostty editor and renderer (impact: 5, exposure: 10, upfront: 8, carrying: 4, id: 01a294d8f17b7d3394cd9e983463e330, blocker: Awaiting tested immutable editor and renderer pins from xattr_stream)
- [x] Keep the README terminal in view when dragging to copy a selection (impact: 5, exposure: 5, upfront: 1, carrying: 1, id: 01a294beea5b7721839f59ae89fa2ea5, done: 2026-12-20T14:12:47.931340309-05:00, commit: 330b40e)
- [x] Show only the Ghostty block in the interactive README and blink it only while focused (impact: 1, exposure: 10, upfront: 2, carrying: 1, id: 01a294844d5e7941abdf8f2957a38d37, done: 2026-12-20T13:30:26.587529236-05:00, commit: 25f4ddc)
- [x] Recover visible Codex turns in recall and expansion with identity-based deduplication (id: 01a24d0ae24b7164ac1d797ccd0a3ac8, done: 2026-12-06T15:39:04.267946931-05:00)
- [x] Persist indexed source identity so recall verifies conversations under custom roots (id: 01a24d0ae28777cfbecfd8be786fa235, done: 2026-12-06T15:39:04.343098428-05:00)
- [x] Can existing interfaces support bounded human-attention counts? Answer: Search and expansion sample visible turns; complete enumeration and human attribution require a read-only export. (id: 01a24d0ae2c7714bb8d72fab7576450b, done: 2026-12-06T15:37:27.366571416-05:00)
- [x] Build and test the Nix package in place without copying the executable out of the store (id: 01a24d1866cc733e85c9998b5b614bec, done: 2026-12-06T15:44:34.164387672-05:00)
- [x] Review existing data contracts and document compatibility and privacy boundaries (impact: 5, exposure: 5, upfront: 2, carrying: 1, id: 01a293cc742071a79ecb91588286f800, done: 2026-12-20T09:14:48.235161954-05:00, commit: 6a18734)
- [x] Publish a searchable synthetic transcript and verify the interactive README on Pages (impact: 5, exposure: 10, upfront: 5, carrying: 2, id: 01a293cc9f4876f1a317fb1e2e08a333, commit: 6a18734, done: 2026-12-20T09:42:33.475637918-05:00)

## Deferred

- [ ] Decide whether to retain or Trash local experimental embedding-index backups after the active model choice is settled. (id: 01a293d7a5487a24a89fc5111d5e25e6)
- [ ] Evaluate observer-session records as possible curated memory source material; keep observer noise excluded from normal search. (id: 01a293d7a55a7e76ae4c065a3b4fa890)
- [ ] Evaluate replay scoping before candidate limits and a raw-turn cutoff for equal timestamps (id: 01a24d14e2c179f19f51b477ebbc4659)
- [ ] Evaluate a lexical-only index mode that skips embedding service probes (id: 01a24d14e2f77764b112a4e5bd937070)

## Recent completions

- [x] Added native Grok Build indexing with authoritative metadata, visible ACP reconstruction, incremental replacement, and source-scoped expiry. (done: 2026-10-14T19:20:00-04:00, commit: 1732c6e, id: 01a13cb72d007000800b436c2e90b479)
- [x] Added byte-bounded raw-verified `recall` and `expand`, with exact scope, stable references, and duplicate-free continuation. (done: 2026-09-16T18:52:00-04:00, commit: 0d27d73, id: 01a0ac6b7a807000801215ef5afe3090)
