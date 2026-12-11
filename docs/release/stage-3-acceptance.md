# Stage 3 final acceptance (C4) — runbook

**Status · updated 2026-12-11, not run.** All five games run on v2 remote
authority. The One Piece and Pokémon activations ([#168](https://github.com/Razorback2424/CardScanner/pull/168),
[#169](https://github.com/Razorback2424/CardScanner/pull/169)) merged on 2026-12-09
after reduced device acceptance on 2026-12-08 (iPhone 15 Pro Max, owner's
collection, functional check). The offline fresh-install drill, extended memory
testing and device benchmarking were deferred by the owner to pre-release
acceptance; this runbook is where they run. This sheet gathers what the final Stage 3 sign-off needs,
so the run can start the day its prerequisites are met.
The pass conditions are those in the
[November 30 device protocol](../plans/offline-catalog-delivery-plan.md#stage-3-physical-device-acceptance-owner-decision-november-30)
and the [completion plan](../plans/offline-catalog-delivery-completion.md) (C4, O1, O2).
This sheet does not restate or relax them. Simulator results never satisfy a
device criterion.

## Prerequisites

| Item | State on 2026-12-11 |
| --- | --- |
| Yu-Gi-Oh! on v2 remote authority | Done (#128); device gate waived for the initial activation |
| Magic on v2 remote authority | Done (#129); device gate waived for the initial activation |
| Lorcana on v2 remote authority | Done (#151); device gate waived |
| One Piece on v2 | Done (#168, merged 2026-12-09). Revision 1, pointer `a77abd00…`, manifest `54fce004…`, plus the `one-piece/v2` price scope. Reduced device acceptance passed 2026-12-08; the rest is below |
| Pokémon on v2 | Done (#169, merged 2026-12-09). Revision 2 (price authority) published and bundled 2026-12-09 (#208). Reduced device acceptance passed 2026-12-08; the rest is below |
| Price publication workflow | `market-price-publication.yml` (#163). Scheduled runs succeeded on 2026-12-09, 12-10 and 12-11 (Actions history); see [Pricing acceptance](#pricing-acceptance) |
| Edge caching | Done 2026-12-08: the owner applied the rules for every v2 namespace on staging, then production. `verify_hosting_cache.py v2-edge` passed on both hosts (41 checks each). The staging `live` check and production pricing and v1 spot checks were unchanged. See [the update](../plans/r2-cache-verification.md#december-2026-update-every-v2-catalog-namespace) |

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

## One device session for O2 One Piece, O2 Pokémon and the C4 device protocol

The two activation gates and the device part of final Stage 3 acceptance use
the same protocol on the same device. They share one baseline build, one
candidate build and one device session. Running them separately would mean
three sessions that measure mostly the same behaviour.

**What the baseline measures.** The baseline is `main` just before the
activations. The comparison therefore measures the **incremental impact of
activating One Piece and Pokémon**, not the whole Stage 3 migration. It must
never be reported as a whole-migration result. Whole-migration size, storage
and launch criteria are checked against the original pre-Stage-3 baseline in
[Final configuration](#final-configuration).

**Builds (two in total).**
- *Baseline:* `main` before #168, ReleaseLocal. Every game on its pre-activation configuration.
- *Candidate:* #169 rebased onto #168, built locally from that tree as ReleaseLocal: all five games on v2. Record the tree hash (`git rev-parse HEAD^{tree}`).
- *Data protection:* both builds install as the owner's real app (`com.seankeller.CardScanner`) through the backup-verified installer ([iPhone acceptance](iphone-releaselocal-acceptance.md)). A side-by-side test app is ruled out by the three-app limit on free developer profiles. The protections:
  - **Backup B0 first.** Before any install or deletion, B0 must pass every installer check: whole container, device listing match, SQLite integrity, checksums, read-only, restore set.
  - **Independent check.** B0 is re-verified on its own: checksums, integrity, and row counts for cards, history, inventory events, price records and settings.
  - **Restore rehearsal.** B0 is restored into a simulator container and opened by the baseline build, which must show the owner's recorded card count and value.
  - **No collection writes during the tests.** Scans are cancelled and Browse is read-only.
  - **Restore after the destructive step.** After the offline fresh install, the owner's data is restored from B0, and a final backup is compared with B0.
  - **Keychain.** Its items are outside any container backup, and iOS keeps them across a same-bundle reinstall.
  - **No exact-binary rollback.** The exact build installed before the session cannot be reinstalled, so its binary cannot be retrieved. Restoring means the original data under the baseline or candidate, both of which open it.

**Session order.**
1. Install the baseline and populate the disposable collection fixture with One Piece, Pokémon and the other games (protocol step 1). Record baseline launches, scan, Browse and footprints (steps 2–3).
2. Install the candidate over it without deleting the app. This is the cutover drill for both games at once: both collections must survive, with no orphaned or duplicated rows. Then run an offline relaunch.
3. Run the repeated-use loops, the footprints, the responsiveness comparison and the Jetsam and crash review once (steps 2–4). The workload already covers every game, so the numbers serve both gates and C4.
4. Offline and live update (step 5):
   - *Fresh offline seed launch:* with B0 verified, enable airplane mode, delete the app, then install and launch the candidate. One Piece and Pokémon must load their signed revision 1 seeds; their bundled seed is the live revision.
   - *Populated offline cold launch:* still offline, restore the owner's user data from B0, leaving out the replaceable downloaded catalog state, and cold-launch.
   - *Real pending update:* Magic bundles revision 1, and production serves revision 2 (as of 2026-12-08). Reconnect with the app open and record the generation accepted, the consumers switching, an offline relaunch keeping it, and the update-peak storage. This exercises the same `CatalogReleaseChannel` path that One Piece and Pokémon use, with a real signed revision and no production change.
   - *One Piece and Pokémon updates:* no newer signed revision exists, and none is created for this run, either artificially or by additional signing. Their later-revision update on device is recorded as **not tested on device — accepted by the owner on 2026-12-08**. That narrow gap is covered by the simulator drills (`OnePieceCatalogV2Tests`, `PokemonCatalogV2Tests`) and by the real signed Magic update above on the shared channel. Every other device requirement for both games still applies.
5. Simulator record: one matched run of the same two builds (the table below).

**How results map to merges.**
- *#168:* merges on the One Piece rows and owner approval.
- *#169:* rebased on `main` after #168 merges. It may use the same evidence only if its tree hash equals the candidate's tree hash. Otherwise, rebuild and rerun the affected checks.
- *C4:* reuses the session's behavioural device evidence for the code it covers: cutover, repeated use, memory growth, pressure, offline seed launches and the update drill. C4 is still not complete until the [final configuration](#final-configuration), with the legacy removals, passes its own checks.
- *If Pokémon fails:* #168 can still merge on its One Piece evidence, but nothing ships until the release group is complete (see above). After the Pokémon fix, rerun the session on the new candidate.

**Owner involvement.** Two things: running the session on the device, and signing off. The device-coverage gap is accepted: the session runs on an iPhone 15 Pro Max rather than the oldest supported model, which the owner accepted on 2026-12-08. Builds, the fixture list, commands and evidence folders are prepared beforehand. All Mac-side steps (installs, launch timing, memory recording, storage readings) are run for the owner.

## Final configuration

The shipping configuration also removes the eligible legacy v1 consumers and seeds (D4 and D5 for One Piece and Pokémon). That changes bundle size, storage, launch work and code paths, so it gets its own check before C4 sign-off:

| Requirement | Check on the final configuration | Compared with |
| --- | --- | --- |
| Bundle | `du -sk` of the ReleaseLocal `.app` | The original pre-Stage-3 build (at most 5% growth per stage), and the activation candidate |
| Storage | Application Support after first launch and at the update peak | Below 300 MB |
| Launch | Matched simulator cold launches, plus five device cold launches to usable Portfolio | No regression against the original baseline or the activation candidate |
| Regression | Full app test target, script suite, parity for each game, and one device loop with an offline relaunch | No failures; parity unchanged |

Results from the activation session that removals cannot affect are reused, with their source recorded. Anything a removal touches is measured again on the final build.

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
| Device model, RAM, iOS version | iPhone 15 Pro Max (iPhone16,2), 8 GB; hardware coverage limitation accepted by the owner |
| Candidate SHA and configuration | 2119ec27 (main 13aad8ac + #168 + #169), ReleaseLocal, real bundle ID, backup-verified installer |
| Baseline SHA on the same device, or the disclosed gap | 13aad8ac, installed over the owner's integration-branch build (1bcfe714 + centering), which is preserved read-only |
| Collection fixture: counts per game, price mappings | Owner collection: 1,247 cards (3,018 copies), 2,780 history entries, 2,829 inventory events, 1,530 price records. Identical before and after the baseline and the candidate installs (row-level identity, quantity and history check on the baseline; counts and integrity on the candidate); no settings lost |
| Cold-launch peak and settled Portfolio footprint | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| F1 … F10 settled footprints; F10 − F1; range of F8–F10 | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| Five cold launches to usable Portfolio (baseline, candidate) | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| Median scan-to-result and Browse search-to-result (baseline, candidate) | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| Memory warnings, gauge excursions, PID changes | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| JetsamEvent and crash report findings (no raw identifying logs) | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) |
| Offline drill: fresh offline seed launch; populated offline cold launch with a pending newer revision | **not tested** — deferred to pre-release acceptance by the owner (2026-12-08) (destructive fresh install cancelled; the restore was rehearsed in the simulator only) |
| Reconnect: generation accepted, consumers switched, offline relaunch kept it, update-peak storage | Partly: on the candidate's online first launch Pokémon v2 installed hosted manifest `0845f4b1`; One Piece v2 runs on its bundled signed revision 1 (hosted is the same revision, so nothing to download); Magic v2 present. Offline relaunch and update-peak storage **not tested** — deferred |

**Session 2026-12-08 results.** Backups B0 (`stage3-20261208/20261208-122157`), B1 and B2 were taken and verified; B0's full restore was rehearsed in the simulator. Functional check of the installed candidate: collection, history, inventory and price records intact; catalogs activated as above. Defects found: none new. Two pre-existing notes, neither a migration regression: (1) a cold first launch after an update or restore can briefly mark One Piece unavailable when activation waits more than 1.5 s for the collection write lock (`CollectionAuthorizedActivationSource.currentSnapshot`); a relaunch or "Reload catalog" recovers it; (2) the installer's catalog summary needed updating for the v2 Yu-Gi-Oh and Lorcana seeds (tooling only).

Mark any step that cannot be exercised as "not tested", never "passed". A
pending update must be a real newer signed revision on staging or test data.
Do not change production to run the drill.

## Sign-off

Each criterion is recorded as pass, fail or not tested, with its evidence
location. The owner signs off or records a waiver for each game still
missing device evidence. The completion plan's 3.9 row is then updated with
the result.
