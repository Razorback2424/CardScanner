# Stage 3 final acceptance (C4) — runbook

**Status · updated 2026-12-08, not run.** All five games now have a signed,
published v2 revision. One Piece and Pokémon revision 1 went live on
2026-12-08, and their activation PRs ([#168](https://github.com/Razorback2424/CardScanner/pull/168),
[#169](https://github.com/Razorback2424/CardScanner/pull/169)) are drafts waiting on
the device run below. This sheet gathers what the final Stage 3 sign-off needs,
so the run can start the day its prerequisites are met.
The pass conditions are those in the
[November 30 device protocol](../plans/offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30)
and the [completion plan](../plans/offline-catalog-delivery-completion.md) (C4, O1, O2).
This sheet does not restate or relax them. Simulator results never satisfy a
device criterion.

## Prerequisites

| Item | State on 2026-12-08 |
| --- | --- |
| Yu-Gi-Oh! on v2 remote authority | Done (#128); device gate waived for the initial activation |
| Magic on v2 remote authority | Done (#129); device gate waived for the initial activation |
| Lorcana on v2 remote authority | Done (#151); device gate waived |
| One Piece on v2 | Signed and published 2026-12-08: revision 1, pointer `a77abd00…`, manifest `54fce004…`, plus the `one-piece/v2` price scope. Activation #168 is a draft: device gate (O2, not waived) and owner approval |
| Pokémon on v2 | Signed and published 2026-12-08: revision 1, pointer `8e3f7cf7…`, manifest `0845f4b1…`. Activation #169 is a draft: merges after #168 (O1), device gate (O2, not waived) and owner approval |
| Price publication workflow | `market-price-publication.yml` (#163). Two runs need verifying; see [Pricing acceptance](#pricing-acceptance) |
| Edge caching | Cache rules for every v2 namespace: owner applies them in Cloudflare, then `verify_hosting_cache.py v2-edge` passes on both hosts. See [the update](../plans/r2-cache-verification.md#december-2026-update-every-v2-catalog-namespace) |

Final acceptance waits until every row above is done. The three earlier
waivers covered their initial activations only; final Stage 3 acceptance
needs the protocol below or a separate explicit owner waiver.

## Unchanged constraints

- Activation order: One Piece before Pokémon (O1). Each PR merges only with its own device evidence and owner approval.
- v1 rollback: the v1 catalogs, the v1 price scopes and the Firebase backup stay published and current through their rollback windows. Reverting an activation PR returns that game to v1.
- Firebase Hosting is not retired before 2027-01-05 (D6 needs O5). Firebase Functions, Firestore and App Check stay.
- No standalone App Store release in a transitional configuration. The activations and the eligible v1-seed removals ship as one release group.

## Pricing acceptance

Two different runs of `market-price-publication.yml` each need their own check.

1. **First scheduled standalone run (2026-12-08, 19:23 UTC).** It runs from `main`, before any activation, so it captures the v1 scopes. Check:
   - prices reach R2 and `market-prices/v2/latest.json` names the new build;
   - the build's immutable files are edge-cached, while `latest.json` is not;
   - the Firebase backup deploy and its readback pass;
   - the One Piece and Yu-Gi-Oh! v1 scopes are unchanged.
2. **First production run with the One Piece v2 scope.** This is the first scheduled run after #168 merges, which switches capture to `--one-piece-v2`. Check:
   - capture reads `one-piece/v2/market-price-scope.json` from R2;
   - the scope check compares that scope against R2 rather than the Firebase v1 backup;
   - the R2 upload contains only `market-prices/` keys;
   - the build's `scopes/one-piece.json` lists the v2 scope's groups;
   - the Firebase backup still carries both v1 scopes, and `one-piece/v1/market-price-scope.json` is unchanged, so v1 rollback clients keep their prices.

   Then confirm on the device candidate that a One Piece card shows a current price after a refresh.

Record each run's ID, conclusion and checks in `progress.md`. A failed run is a pricing defect, not a CI flake; fix it before the next activation step.

## Candidate

Build one combined candidate from `main` after the Pokémon activation, using
ReleaseLocal. Record the SHA, the configuration and each game's active v2
revision and manifest SHA-256.

## One device session for O2 One Piece, O2 Pokémon and C4

The two activation gates and final Stage 3 acceptance use the same protocol on
the same device. They can share one baseline build, one candidate build and
one device session. Running them separately would mean three candidate builds
and three sessions that measure mostly the same thing.

**Builds (two in total).**
- *Baseline:* `main` before #168, ReleaseLocal. Every game on its pre-activation configuration.
- *Candidate:* #169 rebased onto #168, built locally from that tree as ReleaseLocal. It is the configuration that will ship: all five games on v2. Record the tree hash (`git rev-parse HEAD^{tree}`).

**Session order.**
1. Install the baseline and populate the disposable collection fixture with One Piece, Pokémon and the other games (protocol step 1). Record baseline launches, scan, Browse and footprints (steps 2–3).
2. Install the candidate over it without deleting the app. This is the cutover drill for both games at once: both collections must survive, with no orphaned or duplicated rows. Then run an offline relaunch.
3. Run the repeated-use loops, the footprints, the responsiveness comparison and the Jetsam and crash review once (steps 2–4). The workload already covers every game, so the numbers serve both gates and C4.
4. Offline and live update (step 5):
   - *Fresh offline seed launch:* delete the app, enable airplane mode, then install and launch the candidate. One Piece and Pokémon must load their signed revision 1 seeds; their bundled seed is the live revision.
   - *Real pending update:* Magic bundles revision 1, and production serves revision 2 (as of 2026-12-08). Reconnect with the app open and record the generation accepted, the consumers switching, an offline relaunch keeping it, and the update-peak storage. This exercises the same `CatalogReleaseChannel` path that One Piece and Pokémon use, with a real signed revision and no production change.
   - *One Piece and Pokémon updates:* no newer signed revision exists, and none will be created for this run. Record their live-update step as **not tested on device**, with simulator drill evidence (`OnePieceCatalogV2Tests`, `PokemonCatalogV2Tests`). Accepting that is an owner decision; the alternative is waiting for the next natural revision of either game.
5. Simulator record: one matched run of the same two builds (the table below).

**How results map to merges.**
- *#168:* merges on the One Piece rows and owner approval.
- *#169:* rebased on `main` after #168 merges. It may use the same evidence only if its tree hash equals the candidate's tree hash. Otherwise, rebuild and rerun the affected checks.
- *C4:* uses the same evidence if `main` after both merges has the same tree hash, apart from documentation. Any code change in between means a new candidate.
- *If Pokémon fails:* #168 can still merge on its One Piece evidence, but nothing ships until the release group is complete (see above). After the Pokémon fix, rerun the session on the new candidate.

**Owner involvement.** Two things only: running the session on the device, and signing off. That includes accepting the coverage gap if the oldest supported iPhone is unavailable, and deciding the One Piece and Pokémon live-update item above. Everything else is prepared beforehand: builds, fixture list, commands and evidence folders.

## Simulator record (one matched run, for the record only)

Compare the candidate with the last pre-Stage-3 build on the same simulator.
Use two rounds in opposite order so run-order drift cancels, as in the C3
measurement.

| Measure | How | Gate |
| --- | --- | --- |
| Bundle | `du -sk` of both `.app` bundles | Growth at most 5% per stage |
| Replaceable storage | Application Support size after first launch, then with one staged newer revision per game | Below 300 MB including the update peak |
| Cold launch | First startup log line to `Launch.contentViewInit`, one fresh launch plus six cold launches per build per round | No regression |
| First-launch work | The per-game asset and seed preparation logs, such as `Pokémon catalog assets ready in` | Recorded separately from later launches |
| Parity | `catalog_parity.py` for each game against the active revision | No change |

Per-stage simulator evidence already recorded:

| Game | Bundle effect | Source |
| --- | --- | --- |
| Yu-Gi-Oh! | +0.80% seed; +0.046% revision 3 refresh | Completion plan 3.6, #142 |
| Magic | +3.42% seed | Completion plan 4.x |
| Lorcana | +0.25%, then +0.735% | Completion plan C1 |
| One Piece | Recorded in #141 | Completion plan C2 |
| Pokémon | −6.6% (289,792 → 270,628 KB) | Completion plan C3 Release acceptance |

## Device record (fill in during the run)

Follow the protocol's fixed hardware checklist, steps 1–5. Record:

| Field | Value |
| --- | --- |
| Device model, RAM, iOS version | |
| Candidate SHA and configuration | |
| Baseline SHA on the same device, or the disclosed gap | |
| Collection fixture: counts per game, price mappings | |
| Cold-launch peak and settled Portfolio footprint | |
| F1 … F10 settled footprints; F10 − F1; range of F8–F10 | |
| Five cold launches to usable Portfolio (baseline, candidate) | |
| Median scan-to-result and Browse search-to-result (baseline, candidate) | |
| Memory warnings, gauge excursions, PID changes | |
| JetsamEvent and crash report findings (no raw identifying logs) | |
| Offline drill: fresh offline seed launch; populated offline cold launch with a pending newer revision | |
| Reconnect: generation accepted, consumers switched, offline relaunch kept it, update-peak storage | |

Mark any step that cannot be exercised as "not tested", never "passed". A
pending update must be a real newer signed revision on staging or test data.
Do not change production to run the drill.

## Sign-off

Each criterion is recorded as pass, fail or not tested, with its evidence
location. The owner signs off or records a waiver for each game still
missing device evidence. The completion plan's 3.9 row is then updated with
the result.
