# Consolidation archive inventory

**Status:** current — 2026-12-08. This lists every branch, worktree, stash and
uncommitted change that was archived rather than integrated during the
migration consolidation. Each one is preserved as a remote tag under
`archive/2026-12-08/` before its branch or worktree was removed. Nothing here
was force-deleted without a recoverable copy.

Restore any entry with:

```bash
git fetch origin "refs/tags/archive/2026-12-08/<name>:refs/tags/archive/2026-12-08/<name>"
```

```bash
git switch -c <new-branch> "archive/2026-12-08/<name>"
```

## Integrated during consolidation (not archived)

| Work | Where it landed |
| --- | --- |
| Group 1: D1, N1, D2, D4 | [#175](https://github.com/Razorback2424/CardScanner/pull/175) |
| Future-dated release preflight | [#145](https://github.com/Razorback2424/CardScanner/pull/145) |
| Scanner band states (`5f2bea41` from the Pokémon integration branch) | [#177](https://github.com/Razorback2424/CardScanner/pull/177) |
| Centering v1 improvements (identical to the primary checkout's uncommitted centering files) | [#172](https://github.com/Razorback2424/CardScanner/pull/172) |
| Share images without captions; collection price near the card name | [#123](https://github.com/Razorback2424/CardScanner/pull/123) |
| D6 confirmed price misses, D12 installer catalog report | [#179](https://github.com/Razorback2424/CardScanner/pull/179), [#180](https://github.com/Razorback2424/CardScanner/pull/180) |
| Primary checkout: installer `--no-launch`, two test-guide lines, twelve 2026-12-06 progress entries | this PR |

## Preserved, not integrated

| Archive tag | What it holds | Why it was not integrated | Recommendation |
| --- | --- | --- | --- |
| `integration/pokemon-price-authority-and-scanner-band` | Pokémon price authority (`cb6e0070`, `4ad4a946`, `a02ce635`, `2d9777a4`, `3c247de8`) plus Magic Stage 4 commits that reached main in reworked form | Built on the v1 catalog format, carries no mapping data, conflicts with main. Owner asked for a v2 proposal first | Decide on [the v2 proposal](pokemon-price-authority-v2-proposal.md) |
| `claude/tcgplayer-affiliate-links` (open draft [#176](https://github.com/Razorback2424/CardScanner/pull/176); branch kept) | Affiliate redirect and disclosure behind an unset approval flag | Needs program approval, a check that no real destination is refused, a copy review and tests | Keep as a draft PR until approval |
| `integration/foil-graphics`, `feature/card-foil-rendering-slice-1`…`-6`, `fix/foil-ci-deterministic-browse-quote-fixture` | Foil rendering slices 2–6 (#104, #111, #113, #115, #116) merged into the integration branch, never into main. Slice 1 (#101) is on main. #118's fixture fix is superseded on main by `seedReferenceQuote` | Unfinished, opt-in graphics experiments | Revive from `integration/foil-graphics` when graphics work resumes |
| `graphics/artwork-atmosphere-real-card-evidence` (#108), `graphics/artwork-atmosphere-premium-refinement` (#114), `graphics/artwork-bloom-card-detail` (#119), `graphics/artwork-atmosphere-slice-1` | Artwork atmosphere comparison evidence, Metal refinements and a development-only Bloom background. Slice 1 (#102) is on main | Draft graphics stack; #119 conflicts with main | Revive from `graphics/artwork-bloom-card-detail`, which stacks the others, when graphics work resumes |
| `codex/experiment-artwork-atmosphere`, `codex/experiment-foil` | Lab-only shader hot-reload and foil harness restorations (no PR) | Experiments | Reference only |
| `stage3/yugioh-compact-browse-index` (#96), `stage3/yugioh-shared-printing-storage` (#97), `stage3/onepiece-envelope-identity` (#98), `stage3/onepiece-verified-fingerprint-identity` (#99), `stage3/yugioh-single-image-source` (#103), `stage3/onepiece-active-generation` (#106), `stage3/activation-failure-evidence-tests` (#107), `stage3/onepiece-source-url-interning` (#109), `stage3/consolidated-device-validation` (#110), `stage3/benchmark-baseline-d` | Stage 3.6 memory candidates and benchmarks | Superseded by the v2 catalog architecture; PRs closed | Group 3 (A2) may consult them for measured memory work. #107's `6565c01e` (activation save-fault test) targets v1 stores |
| `docs/offline-catalog-delivery-plan` (#65) | First draft of the delivery plan | Superseded by `docs/plans/offline-catalog-delivery-plan.md` on main | None |
| `codex/track-c-prep` (#140, closed) | Track C carry-over inventory draft | Superseded by the completion plan | None |
| `codex/magic-v2-publication`, `codex/yugioh-v2-publication` | Residual commits of merged PRs #125 and #124 | Merged in another form | None |
| `fix/bandai-card-count-parser` | Residual commits of merged PR #100 | Merged | None |
| `local/primary-checkout-uncommitted` | Every modified and untracked file in the primary checkout at 1bcfe714 | Centering → #172; affiliate links → #176; installer, test guide and progress → this PR. The rest was already on main or superseded: the xcconfig include, the r2 dry-run predecessor check and its test, the Dec 6 stage-4 and delivery-plan status (main records the same facts), the retired `yugioh-v2-publication` workflow and script, and a stale Dec 6 audit paragraph | None |
| `local/stash-stage3-6-original-checkout` | Stash `7a7b5ec0`, "Preserve original Stage 3.6 checkout before consolidating the Xcode project" (2026-12-01) | Stage 3.6 superseded | Reference only |
| `local/pr122-browse-flake-uncommitted` | Uncommitted `BrowseFeatureTests` edit in the PR #122 flake worktree on the external SSD | Conflicts with main, which fixed the same flake with `seedReferenceQuote` | None |
| `local/stage3-candidate-pokemon-v2-activation` | Detached `2119ec27`, an earlier copy of the Pokémon v2 activation | Its app and config changes are identical to #169's `3e69cef3` | None |

Additional local-only refs were archived under `archive/2026-12-09/`.
The remote hashes were verified before consolidation.

| Ref suffix | Contents |
| --- | --- |
| `claude/centering-share-trial` | Trial merge at `cffbd511`. Centering and share changes reached main through #172 and #123. |
| `claude/d7-wip-hold` | WIP clock rollback at `4b7d35c7`. The reviewed fix reached main in #190. |
| `claude/r3-outage-classification` | WIP outage classification at `cf18c020`. The reviewed fix reached main in #189. |

On December 9 all 31 primary-checkout edits matched the existing
`archive/2026-12-08/local/primary-checkout-uncommitted` remote tag byte for
byte. The primary checkout returned to `main`, and redundant stash state was
removed after the switch. Local configuration and ignored evidence stayed in
place.

The uncommitted Lorcana edits in the Codex worktree `codex/lorcana-production-pin`
(the production key pin and tests) are already on main, so they needed no archive.

### 2026-12-09 closeout

None of these needed an archive tag: each branch's content is on `main`.

| Branch | Disposition |
| --- | --- |
| `codex/pokemon-v2-price-authority` (including the recovered coordinator commit `23e4d332`) | Merged in [#201](https://github.com/Razorback2424/CardScanner/pull/201) |
| `codex/signed-one-piece-test-fixture` (`489027d4`) | `scripts/tests/test_one_piece_catalog_v2.py` is byte-identical on `main` through #201's `ea2e63c3` |
| `codex/catalog-binding-generation`, `codex/one-piece-live-scope-integrity`, `codex/seed-build-inputs` | Merged in #198, #199 and #200; local and remote branches deleted |
| `claude/one-piece-v2-activation`, `claude/pokemon-v2-activation`, `claude/r2-hosting-rules` | Stale tracking refs of merged branches already absent from the remote |

The `migration-remediation` and `yugioh-price-scope` worktrees were removed
clean; only a regenerable `__pycache__` was discarded.
`claude/tcgplayer-affiliate-links` (#176) stays open pending the owner's
affiliate decisions.
