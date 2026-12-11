# Documentation map

**Status:** current navigation map — source-aligned 2026-11-20 at `main@146161c`; launch status added 2026-12-11

## Launch status — 2026-12-11

The [launch contract](release/launch-contract.md) is the single release authority; no gate (G01–G09) has passed yet.
- **Scope:** the [support manifest](release/launch-contract.md#support-manifest-mandatory-release-artifact) is declared from source for all five games, but not yet verified on a candidate.
- **Catalogs:** all five games run on signed v2 remote authority. Final device acceptance is in the [Stage 3 runbook](release/stage-3-acceptance.md); legacy cleanup waits for the 2027-01-05 rollback review ([completion plan](plans/offline-catalog-delivery-completion.md)).
- **Pricing:** L1 is closed for v1.0 with residual risk accepted ([decision](release/launch-contract.md#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10)). The paid JustTCG proxy is built and waits on launch-preparation owner actions ([plan](plans/shared_pricing_cache_plan.md#owner-actions-blocking-deployment-not-coding)).
- **Experience:** [fallback log](release/fallback-log.md) entries F-001 and F-002 need phone acceptance, and the 14-day quiet window has not started.
- **Open defects (G02):** S12.05 (centering), and S15.05 and S17.03 (privacy and support URLs).

## November 20 source reconciliation

The app now has **Portfolio, Browse, Scan, and Pro** tabs; Collection opens
from Portfolio, not as its own tab. The Portfolio hero no longer shows the
period's "cards added" shortcut; the same breakdown is under
**Settings → Collection → Cards Added** and remains available from
**Settings → Pricing → Pricing & Data** when period accounting permits.
Historical sold-card tiles can open the unified catalog detail using an exact
retained printing identity; unknown identities are not guessed. These
changes were merged in [PR #54](https://github.com/Razorback2424/CardScanner/pull/54)
and [PR #55](https://github.com/Razorback2424/CardScanner/pull/55).
This is source/CI evidence, **not** fresh device navigation acceptance.

The [scan-correction plan](plans/scan-correction-plan.md) now records
implementation of steps 0–4 (simulator/source evidence); its real-phone polish
and tap-through acceptance remain open. One Piece's later
[signed revision-7 coverage](catalog-reconciliation-playbook.md) and Lorcana's
[November 18 catalog census](audits/lorcana-coverage-2026-11-11.md)
supersede older coverage counts. The Pokémon publication workflow runs on a
**daily** schedule, not the original proposed four-hour cadence
([operator plan](plans/automatic_pokemon_catalog_updates_plan.md)).
Keep the November 15 checkpoint below as dated evidence, not the newest
description of the repository.

## November 15 authority update

The [current implementation checkpoint](current-implementation-2026-11-15.md)
reviews the latest five main-history commits, exact JustTCG quote fallback,
EB-05 mapping safeguards and the two distinct catalog-health exports.
The Release configuration now enables signed One Piece `remote-authority`
and **on-device** writes; an unsigned candidate is not automatically activated.
See [One Piece seed guidance](../TradingCardScanner/OnePieceCatalogSeed/README.md).
Dated plans and audit records below remain useful evidence, but source and
newer verified evidence take precedence over their old status assertions.

The [Pokémon Master / Grand Master criteria review](research/pokemon-master-set-definitions-2026-10-29.md)
records collector conventions, corrected pack-parallel membership, representative
set counts, and the remaining limits of cataloged promo coverage.

The [systematic set pricing audit](research/set-pricing-audit.md) records the
2026-10-24 full directory census, 61 additional lookup repairs, installed
mapping checks, Magic product/etched samples and whole reviewed Pokémon subset
product identities. Its
prioritized review queue keeps name resolution, physical scope, quote
availability and live graded coverage separate.

The [23 October five-game launch follow-up](release/five-game-launch-readiness-2026-10-23.md)
validates the supplied readiness audit, tracks the bounded One Piece identity
safeguard and keeps catalog, physical-device and owner release gates explicit.
The [One Piece production setup](release/one-piece-production-setup-2026-10-23.md)
records a historical unsigned-candidate and protected signing/deployment proposal,
not the current Release configuration.

The [20 October card-detail cleanup](release/card-detail-cleanup-2026-10-20.md)
records bounded chart, artwork, explicit refresh and provenance work separately
from the unconfirmed hang incident.

The [20 October bounded bug repairs](release/verified-bug-repairs-2026-10-20.md)
record F1–F13 changes and native regression evidence separately from UI and release gates.

The [individual-card market history authority](plans/price_history_chart_plan.md)
records JustTCG history independently of local collection checks. The newer
exact-current-quote fallback is separate; a history chart is not a current quote.

The [four-game specialty coverage review](research/catalog-variant-coverage-2026-10-15/README.md)
records exact Pokémon eligibility repairs, six Magic promo-footer mappings and
132 enabled Lorcana Enchanted printings. Three new One Piece review printings
await approval for signed local activation. Its discrepancy ledgers separate
discovery, physical ownership, pricing and unresolved specialty scope.

The [November Lorcana coverage audit](audits/lorcana-coverage-2026-11-11.md)
records the current English catalog, reviewed printings, exact market mappings,
and the remaining production feed refresh.

The [October Lorcana edge-case checkpoint](release/lorcana-production-acceptance.md)
records corrected offline batch handling, no-price accounting and invalid-cache
recovery, with 162/162 shared/live cases and all 3,232 enabled pricing lanes
passing. The earlier transport retry/cancellation fixes remain covered. Earlier full-target
and development archive results below predate these fixes. App Store exports
and web page/URL work remain owner-deferred.

The [October Lorcana normal pricing rollout](research/lorcana-normal-pricing-rollout.md)
historically recorded 1,616 ordinary mapped printings across eight sets in normal app
registration, using shared ownership and pricing workflows. The
[coverage checkpoint](research/lorcana-catalog-coverage.md) retains discovery and
sealed inventory authority. Older disabled-write/pricing claims are historical
for this mapped scope. The [production checkpoint](release/lorcana-production-acceptance.md)
records rebuilt iOS development archive/export, corrected centering timing and
a finalized full simulator run (2,188 passed, zero failed, 12 skipped);
physical-device, rights, live app pages and distribution gates remain open.
Live sync is deferred for current on-device 1.0.
The later independent continuation verifies all 3,232 enabled pricing lanes with
fresh feeds and passes 19 pricing cases. Local App Store export records a missing
distribution profile; deferred privacy/support work remains paused.
The [Bluehost publication guide](legal/bluehost-publication.md) and
[reviewer path without physical cards](release/lorcana-app-review-notes.md) are
prepared handoff materials, not published/submitted evidence.

This map defines which repository documents are current authorities. Source code,
tests, build settings, and the latest recorded evidence outrank older plans and
chronological notes.

## Current sources of truth

| Concern | Current authority |
| --- | --- |
| Launch finish line and release decision | [`release/launch-contract.md`](release/launch-contract.md) — adopted 2026-11-09: six promises, declared scope and mandatory support matrix, 17 systems, 13 journeys, recognition thresholds and nine gates. The 2026-11-24 owner-choice amendment adds the "never fall back to another app" product bar, the [fallback log](release/fallback-log.md) that G06 must close, finding intake and bounded review rules, and Trade Analyzer scope (S05.06–S05.08, J13). No gate is relaxed. App-funded paid JustTCG selected 2026-11-10; no-customer-key integration and production acceptance remain open. All gates open. Replaces the archived [go/no-go framework](legacy/card-scanner-1.0-go-no-go-framework.md). |
| Release-stability code audit | [Audit ledger](audits/release-stability-ledger.md) — candidate identity, workflow and file inventory, findings and verification evidence. |
| Offline catalog and price delivery, R2 hosting migration | [`plans/offline-catalog-delivery-plan.md`](plans/offline-catalog-delivery-plan.md) — five-stage offline catalog/price delivery and Cloudflare R2 migration plan. Stage 1 accepted provisionally; Stage 2 seven-day validation in progress; Stage 3 pilot in progress (PR 3.1 merged). |
| Migration remediation backlog | [`plans/migration-remediation-ledger.md`](plans/migration-remediation-ledger.md) — every finding of the 2026-12-08 consolidated migration audit, with evidence, status, tests and deferrals. |
| Pokémon price authority under v2 | [`plans/pokemon-price-authority-v2-proposal.md`](plans/pokemon-price-authority-v2-proposal.md) — proposal awaiting the owner's decision; no signed publication until approved. |
| Proactive offline caching | [`plans/proactive-offline-caching.md`](plans/proactive-offline-caching.md) — measurements, the owner's 2026-12-09 engineering decisions, price states, priority-aware eviction, diagnostics, the price-feed prefetch infrastructure, the Magic offline price table and the Pokémon mapping-expansion candidate, plus the workstream tracker (all prefetch switches off). Commercial data-use gates L1–L5 (L1 closed for v1.0 with residual risk accepted, 2026-12-10) are in [`plans/release_followups.md`](plans/release_followups.md#commercial-data-use-release-gates). |
| Offline card details and artwork | [`plans/offline-card-details-artwork.md`](plans/offline-card-details-artwork.md) — source-review findings, sampled image sizes, bounded cache-first design and provider-specific L5 requirements; no implementation or activation. |
| Archived branches and uncommitted work | [`plans/consolidation-archive-inventory.md`](plans/consolidation-archive-inventory.md) — what the 2026-12-08 consolidation archived instead of integrating, with restore commands. |
| Firebase Hosting retirement (D5, D6) | [`plans/hosting-retirement-inventory.md`](plans/hosting-retirement-inventory.md) — Hosting dependency sweep and the historical releases to keep. Preparation only; Hosting stays until at least 2027-01-05. |
| Stage 3 final acceptance (C4) | [`release/stage-3-acceptance.md`](release/stage-3-acceptance.md) — prerequisites, simulator record and device record for the final Stage 3 sign-off. Prepared, not run. |
| Catalog delivery format, publication, keys and per-game state | [`catalog-delivery.md`](catalog-delivery.md) — the shared signed v2 channel, `publish_catalog.py` and `catalog-publication.yml` (completion plan D1/D7, 2026-12-07). |
| Repeatable hang inspection | [`plans/hang-inspection-plan.md`](plans/hang-inspection-plan.md) — prioritized scenarios, Instruments capture and source attribution, finding template and before/after verification. Protocol prepared; new runtime captures and fixes pending. Existing issue/release authorities remain in force. |
| Cross-game feature completeness and missing capabilities | [`audits/feature-completeness-review-2026-10-29.md`](audits/feature-completeness-review-2026-10-29.md) — capability matrix; normal-app Lorcana raw-history mapping defect, direct TCGCSV device-access mismatch, offline/setup expectations and graded-action gaps. Reconfirms earlier Lorcana/One Piece/release deferrals separately. Live provider coverage remains unverified. |
| Consolidated production refinement findings | [`audits/production-refinement-master-review-2026-10-26.md`](audits/production-refinement-master-review-2026-10-26.md) — reconciles both reviews against `028b135`; M01–M06's reviewed scope is locally repaired with scoped evidence (M01's unrelated pre-existing failure remains recorded). M04 UI ownership verification: 615 passed, zero failed, one opt-in benchmark skipped. M05 opening/storage/launch: 68 passed, zero failed, one physical-device test skipped. M06 derives Game choices from all owned identities without enabling capabilities: three focused and all 124 expanded collection tests pass. Broader service boundaries, device/interaction/accessibility limits and later open findings remain explicit. No release acceptance claimed. |
| Launch commercial rationale and remaining batch-photo gaps | [`plans/CARDSCANNER_LAUNCH_MONETIZATION.md`](plans/CARDSCANNER_LAUNCH_MONETIZATION.md) — owner-approved free core/free single output and $9.99 one-time Collector Tools unlock for batch photos and guided centering; local StoreKit implementation exists, production product/release gates remain open. The original November 2, 2026 first-purchase target is now past and remains historical, not a current deadline. |
| Bulk intake differentiation study | [`plans/bulk-intake-differentiation-plan.md`](plans/bulk-intake-differentiation-plan.md) — owner-approved stages; metrics first, then a required device baseline before behavior changes. Formal study protocol remains pending. |
| Trade Analyzer | [Scanner mode and acceptance plan](plans/trade-analyzer-plan.md) — two-sided scanning, market estimates, cash and stack review. |
| Product behavior and supported scope | [`README.md`](../README.md), `TradingCardScanner/`, and `TradingCardScannerTests/` |
| Browse filters, sorting and tile prices | [Five-game Browse plan](plans/browse-filter-sort-plan.md) — shared controls, exact-finish pricing, and full-scope ordering with explicit partial coverage. |
| Portfolio, Collection and Cards Added navigation | [`PortfolioView.swift`](../TradingCardScanner/Views/PortfolioView.swift) and [`ScannerSettingsView.swift`](../TradingCardScanner/Views/ScannerSettingsView.swift) — Portfolio hero stays focused on value and chart; Cards Added is accessible under Settings → Collection. The history grid uses exact retained identity when a card has since been sold (PRs #54/#55). |
| Card coverage gaps and research priorities | [`audits/catalog-coverage-audit-2026-11-01.md`](audits/catalog-coverage-audit-2026-11-01.md) — five-game identity/finish review, evidence-backed PR fixes, repeatable retained-data census and unresolved physical-printing risks. [`Earlier research`](audits/card-coverage-gaps-and-research.md) remains historical; game-specific plans retain implementation authority. |
| Catalog reconciliation method | [`catalog-reconciliation-playbook.md`](catalog-reconciliation-playbook.md) — the root-cause method behind One Piece revision 7 (capture once, reason-coded ledger, gated reconcilers, honest known gaps, batch certification, release size preflight), for every game's backlog. |
| Useful card coverage data | [`research/card-coverage-gap-data/README.md`](research/card-coverage-gap-data/README.md) — three retained missing-data/regression tables, with duplicate and unsupported inputs excluded; no runtime adoption or completeness certification. |
| Magic token scanning (double-sided pairing) | [`plans/magic-token-scanning.md`](plans/magic-token-scanning.md) — token scope from repo data, set-qualified face identity, coverage-gated pairing, flip-to-resolve session. Engine and tests authored but not built; scanner/persistence/pricing/UI integration not started. |
| Historical Magic recognition | [`plans/magic_historical_recognition_plan.md`](plans/magic_historical_recognition_plan.md) and [general scanner evidence](research/magic-historical-corpus/general-scanning.md) — normal raw/slab scanning uses general historical OCR and current complete printing families, with explicit English/printing choice. All 27 reference images reach choices; no per-card activation list. Optional automatic index selection stays disabled. Held-out/device acceptance remains open. |
| Repository-wide status and stale-document decisions | [`plans/documentation_audit.md`](plans/documentation_audit.md) |
| Known production defects and their evidence | [`audits/defect_review_pass_2.md`](audits/defect_review_pass_2.md) |
| October boundary-failure remediation | [`audits/october-review-remediation.md`](audits/october-review-remediation.md) — per-slice implementation and simulator evidence; physical-device performance measurements remain pending. |
| October refinement follow-up | [`plans/october-refinement-implementation-plan.md`](plans/october-refinement-implementation-plan.md) — source-validated findings with implementation slices A–I and C1 committed on `fix/october-review-boundaries`; final verification and device/release acceptance remain open. |
| Additional production refinement review | [`plans/october-production-refinement-review-plan.md`](plans/october-production-refinement-review-plan.md) — A–J implemented against `dd2a1e3`; final regression has 1,707 passed, seven existing skips, zero failures; publisher package 74/74. Centering latency remains open. Further profiling/screenshots/device/native acceptance and live legal/support pages are owner-deferred. |
| Scanner module defects and measurement review | [`audits/scanner_module_review.md`](audits/scanner_module_review.md) |
| Low light scanning | [`plans/scanner-low-light-plan.md`](plans/scanner-low-light-plan.md) — proposed scan light, toolbar layout, Macro compatibility and verification. |
| Raw / graded slab scanning mode | [`plans/explicit-raw-slab-scanning-mode.md`](plans/explicit-raw-slab-scanning-mode.md) — implemented in the 2026-09-23 working tree; initial focused simulator tests pass 166/166 and the review follow-up passes 11/11 targeted non-centering tests. The earlier full simulator run excluded centering-specific classes at the user's request; device/provider acceptance remains open. |
| Scanner recognition and Needs attention recovery | [`plans/scanner-recognition-remediation.md`](plans/scanner-recognition-remediation.md) — denominator-owned Pokémon inference, conservative fuzzy title agreement, and local-only persistent failure recovery; see the [2026-10-06 cross-game edge-case review](audits/scanner-cross-game-edge-cases-2026-10-06.md) and dated evidence in [`progress.md`](../progress.md). Physical-device and Instruments acceptance remain open. |
| Fixing a wrong scan / Needs attention picker | [`plans/scan-correction-plan.md`](plans/scan-correction-plan.md) — steps 0–4 implemented by November 20 with source/simulator evidence; tap-through, real-device timing and accessibility acceptance (step 5) remain open. |
| Release validation and measurement backlog | [`plans/release_followups.md`](plans/release_followups.md) |
| Browse/Catalog contract | [`plans/browse_screen_spec.md`](plans/browse_screen_spec.md), [`references/browse_success_checklist.md`](../references/browse_success_checklist.md), and the current Browse source/tests |
| Automatic Pokémon set updates | [`plans/automatic_pokemon_catalog_updates_plan.md`](plans/automatic_pokemon_catalog_updates_plan.md) — historical 2026-09 rollout steps are preserved, but the current publisher workflow has a **daily** production schedule. Signed revision 22 was restored in the 2026-11-10 readback; a retained revision-25 candidate is not proof of publication. Live-revision, device/offline and release gates still require independent checks. |
| Unverified Pokémon variants (beta) | [`plans/unverified_pokemon_reports.md`](plans/unverified_pokemon_reports.md) — synced unverified report rows, dated-correction linking and undo, evaluator and reconciler. Review, CSV restore and replay verification are implemented. Report creation is limited to DEBUG and the local ReleaseLocal build; the CloudKit/two-device/mixed-build gates remain open. iPhone acceptance: [`release/iphone-releaselocal-acceptance.md`](release/iphone-releaselocal-acceptance.md). |
| Magic catalog signing and publication | [`plans/magic_catalog_key_handling_runbook.md`](plans/magic_catalog_key_handling_runbook.md) — current authority for Magic-specific key custody, signed catalog releases, protected/automatic publication routing, Scryfall boundaries, and rollout safeguards; owner key-pin input remains open and rollout remains `legacy-live` |
| One Piece expansion | [`plans/one_piece_catalog_integration_plan.md`](plans/one_piece_catalog_integration_plan.md) — catalog design, source roles and acceptance; [`plans/one_piece_code_implementation.md`](plans/one_piece_code_implementation.md) records the full ordinary corpus, exact pricing and integrated local acceptance slice. [`plans/one_piece_release_acceptance.md`](plans/one_piece_release_acceptance.md) separates simulator evidence from device/provider/sync/publication gates. The later [revision-7 reconciliation](catalog-reconciliation-playbook.md) supersedes revision-2/4 production coverage snapshots. The [November Browse artwork audit](audits/one-piece-browse-artwork-2026-11-14.md) records discovery preview coverage and its review boundaries. Its older disabled-production status is superseded by the present Release configuration; publishing, activating and release-testing remain separate. |
| Lorcana integration | [`plans/lorcana_code_implementation.md`](plans/lorcana_code_implementation.md) — current execution and verification authority (its October eight-set pricing milestone is historical; see the November 18 census) for ingestion, schema-2 physical resolution, signing contracts, normal ordinary ownership/Browse/CSV and shared pricing. [`research/lorcana-source-corpus.md`](research/lorcana-source-corpus.md) records provider observations; [`research/lorcana-physical-contract.md`](research/lorcana-physical-contract.md) records UUID/choice/finish contracts; [`research/lorcana-signed-activation.md`](research/lorcana-signed-activation.md) records protected remote updates. [`research/lorcana-real-card-corpus/README.md`](research/lorcana-real-card-corpus/README.md) retains unapproved physical scenarios. Public-source review and simulator/live-price evidence do not close physical-device/camera, publication/asset rights or distribution gates. Live sync is deferred for on-device 1.0. [`audits/lorcana-data-variant-scanner-architecture-audit.md`](audits/lorcana-data-variant-scanner-architecture-audit.md) remains background research. |
| Lorcana catalog coverage | [November English coverage audit](audits/lorcana-coverage-2026-11-11.md) records the current bundle, exact finishes, held rows, and publisher census replay. |
| Lorcana UI review launch | [`research/lorcana-ui-review.md`](research/lorcana-ui-review.md) — opt-in isolated debug workspace with synthetic scan/choice/finish/Browse/CSV flows; bounded phone/tablet rendering passed. Physical-device/camera and spoken VoiceOver acceptance remain open. |
| Lorcana normal pricing rollout | [`research/lorcana-normal-pricing-rollout.md`](research/lorcana-normal-pricing-rollout.md) — original eight-set mapping and live acceptance record. The November coverage audit records subsequent bundle changes. |
| Yu-Gi-Oh! integration | [`plans/yugioh_code_implementation.md`](plans/yugioh_code_implementation.md) — release-driven coverage reports and exact edition-aware catalog/pricing workflows. The November 12 review recorded **47,956** printings; that is a dated checkpoint, not a guaranteed count for the latest bundle. Physical camera, live history, hosted activation, rights and release gates remain open. |
| Lorcana production acceptance | [`release/lorcana-production-acceptance.md`](release/lorcana-production-acceptance.md) — rebuilt iOS development archive/export, catalog packaging, corrected centering timing and green full simulator regression; hardware, app legal-page publication, source rights and distribution remain open. CloudKit is deferred for on-device 1.0. |
| Lorcana earlier local pricing review | [`research/lorcana-pricing-review.md`](research/lorcana-pricing-review.md) — historical isolated Hades review/replay; its physical UUIDs and reviewed joins are retained in the expanded normal catalog. |
| Browse set directory defects (artwork kind, set counts, price sort) | [`plans/browse_set_directory_remediation_plan.md`](plans/browse_set_directory_remediation_plan.md) |
| Artwork fallback contract | [`plans/artwork-fallback-plan.md`](plans/artwork-fallback-plan.md) and `TradingCardScanner/Services/ArtworkFallbacks.swift` |
| Pokémon USD price gaps and legacy-feed successor | [`plans/pokemon_usd_price_gap_plan.md`](plans/pokemon_usd_price_gap_plan.md) — **historical** September 26 source-data/proposal baseline; the scoped `30th`/`30th-c` TCGCSV fallback was subsequently implemented. Broader provider migration and live device coverage remain unverified. |
| Card sharing (share image from collection detail and Price Check) | [`plans/card_sharing_handoff.md`](plans/card_sharing_handoff.md) — PR #6 merged with manual gates open. Post-merge recovery shares facts without artwork and offers Retry; 33 focused tests and the final Release simulator build pass. Initial full-suite evidence is historical. Native offline/missing-image actions, real-card interactions, VoiceOver and phone acceptance remain open on main. |
| Per-card price history chart | [`plans/price_history_chart_plan.md`](plans/price_history_chart_plan.md) and `PriceHistoryChartModel` in `TradingCardScanner/Views/CollectionCardDetailView.swift` |
| Price-refresh scale backlog | [`plans/price_refresh_scale_plan.md`](plans/price_refresh_scale_plan.md) |
| Pricing correctness and coverage sequence | [`plans/pricing_correctness_and_coverage.md`](plans/pricing_correctness_and_coverage.md) — USD enforcement, mapping/quote/failure distinctions and negative-cache recovery before reviewed mapping expansion and a complete census. |
| Pokémon USD pricing coverage | [`plans/browse_pricing_coverage_plan.md`](plans/browse_pricing_coverage_plan.md) — device-local TCGCSV fallback for both 30th sets; 322 focused simulator tests and a live 188-card feed check passed 2026-09-30. General bulk-provider migration remains unresolved. |
| Finish-effect rendering performance | [`superpowers/plans/2026-09-12-foil-effect-performance.md`](superpowers/plans/2026-09-12-foil-effect-performance.md) |
| Commercial pricing implementation proposal | [`plans/shared_pricing_cache_plan.md`](plans/shared_pricing_cache_plan.md) — gated JustTCG/Firebase design. Its 2026-11-24 **launch slice** (proposed) narrows launch work to an App Check–protected caching proxy with global quotas and no customer key, and lists five owner actions that gate deployment. The launch contract requires commercial API access without customer keys; paid JustTCG has been selected, but production integration and acceptance remain open. |
| App Review remediation | [`app_review_fix_plan.md`](../app_review_fix_plan.md) and [`app_review_preflight.md`](../app_review_preflight.md) |
| Phase 0/1 release evidence | [`release/phase-1-integrity-evidence.md`](release/phase-1-integrity-evidence.md), [`release/cloudkit-compatibility-audit.md`](release/cloudkit-compatibility-audit.md), and [`release/cloudkit-release-matrix.md`](release/cloudkit-release-matrix.md) |
| Pro tab and eBay listing photos | [`plans/pro_tab_ebay_listing_photos_plan.md`](plans/pro_tab_ebay_listing_photos_plan.md) |
| Active card-centering work | [`release/centering-v1-release-gate.md`](release/centering-v1-release-gate.md) — current v1 centering release gates, opt-in research boundaries, and open iPhone acceptance; [`audits/centering-guided-repair.md`](audits/centering-guided-repair.md) and [`../review/opus-card-centering-implementation-plan.md`](../review/opus-card-centering-implementation-plan.md) retain historical repair logs and post-1.0 automatic/held-out research, with dated [`../review/centering-evidence/`](../review/centering-evidence/). |
| Chronological implementation record | [`../progress.md`](../progress.md) |
| Legal/support copy | [`legal/privacy-policy.md`](legal/privacy-policy.md), [`legal/support.md`](legal/support.md), and [publication checks](legal/README.md) — Scanstash drafts with owner-confirmed contact; live publication and provider/retention verification remain open. |

The [One Piece merge-branch change report](audits/one-piece-integration-review-handoff.md)
records the integration fixes, subsequent cleanup, and remaining work.

The [One Piece v1 release-acceptance ledger](plans/one_piece_release_acceptance.md)
preserves earlier implementation evidence and remaining device/release gates.
Its old production-disabled statements are historical.

## Legacy boundary

Documents that describe a completed, superseded, or stale snapshot live in the
[`legacy/`](legacy/) archive. They remain available for provenance and historical
comparison, but their branches, commit hashes, test counts, checkbox state, and
“current” wording must not be used as release evidence.

The active centering evidence directory intentionally contains dated baseline
artifacts as part of the current experiment ledger; its README and individual
artifacts identify which measurements are historical versus current.

When a current plan is replaced, preserve the old file in `legacy/`, add a
current pointer at the old authority path when callers depend on that path, and
update [`plans/documentation_audit.md`](plans/documentation_audit.md).
