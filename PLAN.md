# PLAN

Open work is ordered below. Completed history is in [docs/PLAN_LOG.md](docs/PLAN_LOG.md); stable purpose is in [INTENT.md](INTENT.md).

## Active

- [x] Recover visible Codex turns in recall and expansion with identity-based deduplication (id: 01a24d0ae24b7164ac1d797ccd0a3ac8, done: 2026-12-06T15:39:04.267946931-05:00)
- [x] Persist indexed source identity so recall verifies conversations under custom roots (id: 01a24d0ae28777cfbecfd8be786fa235, done: 2026-12-06T15:39:04.343098428-05:00)
- [x] Can existing interfaces support bounded human-attention counts? Answer: Search and expansion sample visible turns; complete enumeration and human attribution require a read-only export. (id: 01a24d0ae2c7714bb8d72fab7576450b, done: 2026-12-06T15:37:27.366571416-05:00)
- [x] Build and test the Nix package in place without copying the executable out of the store (id: 01a24d1866cc733e85c9998b5b614bec, done: 2026-12-06T15:44:34.164387672-05:00)

## Deferred

- [ ] Decide whether to retain or Trash local experimental embedding-index backups after the active model choice is settled.
- [ ] Evaluate observer-session records as possible curated memory source material; keep observer noise excluded from normal search.
- [ ] Evaluate replay scoping before candidate limits and a raw-turn cutoff for equal timestamps (id: 01a24d14e2c179f19f51b477ebbc4659)
- [ ] Evaluate a lexical-only index mode that skips embedding service probes (id: 01a24d14e2f77764b112a4e5bd937070)

## Recent completions

- [x] Added native Grok Build indexing with authoritative metadata, visible ACP reconstruction, incremental replacement, and source-scoped expiry. (done 2026-10-14 19:20 EDT; commit `1732c6e`)
- [x] Added byte-bounded raw-verified `recall` and `expand`, with exact scope, stable references, and duplicate-free continuation. (done 2026-09-16 18:52 EDT; commit `0d27d73`)
