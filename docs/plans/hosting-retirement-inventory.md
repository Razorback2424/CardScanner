# Firebase Hosting retirement and historical-release inventory (D5, D6)

**Preparation only · 2026-12-08.** Firebase Hosting stays live until at least
2027-01-05 and then needs owner approval (O5). Firebase Functions, Firestore
and App Check are out of scope and stay. Nothing listed here is removed by this
document. It records what still depends on Hosting and which historical
releases must survive the D5 and D6 removals. The
[completion plan](offline-catalog-delivery-completion.md) defines D4–D6.

## What the app trusts

Every production configuration points the app at `catalog.scan-stash.com`
(R2 behind Cloudflare): `Config/{Pokemon,Magic,Lorcana,OnePiece,YuGiOh}CatalogProduction.xcconfig`
and `TCGCSV_PRICE_BASE_URL`. The app does not fetch from Firebase Hosting
in production.

Three source files still accept `scanstash-catalog-prod.web.app` as a valid
origin. Builds that shipped before the R2 move may still be configured
for it.

| File | Purpose | D6 action |
| --- | --- | --- |
| `TradingCardScanner/Games/YuGiOh/YuGiOhCatalogBootstrap.swift` | Canonical-origin check for the pinned v1 anchor | Remove the host after the retirement date; keep `catalog.scan-stash.com` |
| `TradingCardScanner/Services/OnePieceCatalogBootstrap.swift` | One Piece base-URL allowlist | Same |
| `TradingCardScanner/Services/TCGCSVProductPriceSource.swift` | Price base-URL allowlist | Same, together with the `firebase-rollback-v2` gate option |

Before approving D6, confirm that no build still in use (TestFlight or local
installs) is configured for the `web.app` origin. Such a build would lose
catalog and price refreshes; its bundled seed keeps working offline.

## Hosting dependencies in the repository

Swept with `web.app`, `firebase deploy`, `hosting:`, `FIREBASE_HOSTING*` and
`*hosting_site*`; `docs/` and `progress.md` are excluded.

| Area | References | Role | D6 action |
| --- | --- | --- | --- |
| `firebase.json` `hosting` block (the file also holds `functions` and `firestore`), `publisher/site` | Site config and headers | Deploy target | Remove the `hosting` block only; keep the Functions, Firestore and App Check config. Since 2026-12-08 (D11) the R2 publisher reads `publisher/r2-hosting-rules.json`; also drop the firebase.json parity check in `verify_hosting_cache.py static` |
| `.github/workflows/pokemon-catalog.yml`, `one-piece-catalog.yml`, `magic-catalog.yml` | `FIREBASE_CATALOG_BACKUP_ORIGIN`, `restore_catalog_hosting_site.sh`, `firebase deploy --only hosting:production`, rollback deploy state | Mirror each publication to Hosting as the rollback copy | Drop the Hosting deploy and restore steps; keep the R2 publication path |
| `.github/workflows/market-price-publication.yml` (#163) | `publish-firebase-backup`, `inventory-r2-price-builds`, `FIREBASE_HOSTING_SITE_ID`, `restore_catalog_hosting_site.sh` | The Firebase price backup after each verified R2 price publish | Remove those two jobs; keep `publish-prices-to-r2` |
| `scripts/publish_catalog_locally.sh` `WRITE_WORKFLOWS`, `scripts/publish_one_piece_local.py` `HISTORICAL_SHARED_SITE_WORKFLOWS` | `yugioh-catalog.yml` | Freeze and started-run checks for runs from before the move | Drop after 2027-01-08 |
| `.github/workflows/r2-rollback-readiness.yml`, `scripts/rollback_readiness.py`, `scripts/tests/test_rollback_readiness.py` | `--firebase-origin`, `FIREBASE_HOSTING_SITE_ID` | Proves Hosting can take traffic back | Retire with Hosting |
| `.github/workflows/ios-release-gate.yml` | `firebase-rollback-v2` input and its expected URL | Release-gate build against the Hosting price feed | Remove the option |
| `scripts/restore_catalog_hosting_site.sh`, `scripts/restore_pokemon_catalog_releases.sh`, `scripts/tests/test_catalog_hosting_restore.py`, `market-price-feed-tests.yml` path filters | Shared-site preservation contract | Restores every namespace before a Hosting deploy | Retire with Hosting (D5 lists them too) |
| `scripts/market_price_feeds.py` | `ORIGIN = https://scanstash-catalog-prod.web.app`; `restore()` and `check_publication_build()` read `market-prices/v1` from it | Keeps Hosting's own price copy through each full-site Hosting deploy. The primary publish reads R2. | Retire the Hosting origin and its callers with Hosting; the R2 path stays |
| `scripts/market_price_rollback.py`, `scripts/tests/test_market_price_rollback.py` | Hosting price rollback | Rollback | Retire with Hosting |
| `scripts/publish_catalog_locally.sh`, `scripts/publish_one_piece_local.py` | Local fallback deploys to Hosting and R2 | Owner's Mac fallback | Drop the Hosting step; keep R2 |
| `scripts/catalog_roll_forward.py` | `firebase_project`/`firebase_site` defaults | Roll-forward helper | Drop the Hosting target |
| `scripts/audit_pokemon_signed_scope.py` | Reads `web.app/v1/current.json` | Audit | Point at R2 |
| `scripts/verify_magic_publication_environment.sh` and tests in `test_r2_catalog_publish.py`, `test_magic_*`, `test_one_piece_workflow.py` | Environment and workflow assertions | Tests | Update with each change above |
| `TradingCardScannerTests/YuGiOhIntegrationTests.swift`, `OnePieceIntegrationTests.swift` | Origin allowlist tests | Tests | Update with the app change |
| `publisher/README.md`, `pricing-proxy/README.md`, `scripts/AGENTS.md` | Documentation | Docs | Update; `pricing-proxy` keeps `firebase deploy --only functions:pricing,firestore:rules` |

Repository secrets `FIREBASE_HOSTING_SITE_ID` and the Hosting deploy service
account become unused after D6. Remove them only after the last Hosting deploy
step is gone. The Functions deploy account stays.

## Live state on 2026-12-08

`GET` on both origins:

| Path | Firebase Hosting | R2 (`catalog.scan-stash.com`) |
| --- | --- | --- |
| `v1/current.json` (Pokémon) | 200 | 200, identical |
| `one-piece/v1/current.json` | 200 | 200, identical |
| `magic/v1/current.json`, `yugioh/v1/current.json` | 404 | 404 (retired by D3 and D2) |
| `yugioh/v2`, `magic/v2`, `lorcana/v2` pointers | 404 | 200 (v2 is R2-only) |
| `one-piece/v2`, `pokemon/v2` pointers | 404 | 404 (not yet published) |
| `market-prices/v1/last-updated.txt` | 2026-12-06T20:05Z | 2026-12-07T20:06Z |
| `market-prices/v2/latest.json` | older build | newer build |

The price copies on Hosting trail R2 by a day. Hosting is therefore a
rollback copy, not a live mirror.

## Historical releases to keep (D5)

Each row lists what a client, ancestry chain or audit still reads. Export it
to R2 or to the evidence archive before its Hosting copy goes.

| Game | Must stay reachable | Why |
| --- | --- | --- |
| Pokémon | v1 pointer and releases through revision 26, envelope `62b4bc15…` | Live v1 authority until Pokémon v2 activation. Revision 26 is the v2 `legacyV1AnchorSHA256` and travels in the v2 seed as `legacy-v1-release.json`. |
| One Piece | v1 pointer and releases through revision 9 | Live v1 authority until One Piece v2 activation; revision 9 is the v2 `legacyV1AnchorSHA256`. |
| Yu-Gi-Oh! | The original v1 publication anchor and the v1 envelope types; `yugioh/v1/market-price-scope.json` | Installs that hold a newer v1 revision than the seed are read through `legacyV1StoreRootURL`. The price workflow projects the scope file (see D2 status). |
| Magic | v1 envelope types and signature verifier | Kept by D3 for D5. The v2 seed is the trusted anchor. |
| Lorcana | Signed revision 1 `hosted-manifest.json` and its `checkpointBaseSHA256` and `ancestors` chain | Fresh-install anchor after a seed refresh |
| Prices | `market-prices/v1` active build; `market-prices/v2` `latest.json`, `history.json` and the verified builds inside the retention window | Clients read the active build. `market_price_rollback.py` keeps the verified builds so a rollback target exists. |

Every v2 tree reaches its v1 anchor through `legacyV1AnchorSHA256` or the
signed seed. D5 can therefore remove the v1 **update client and release
store** only once no game reads a v1 pointer. It must keep the envelope
**types and verifier** for as long as a seed carries a v1 anchor. Today
Pokémon and One Piece still read v1 pointers, so D5 waits for both
activations.

## D4 for Lorcana (done 2026-12-08)

Lorcana runs on v2 remote authority (#151). It never had a hosted v1 release,
and its v2 trust anchor is the generated v2 seed, so no v1 anchor needed to
survive. The v1 coordinator, update client, release store, envelope and
signature are removed. The Debug review routes and the collection-authority
tests now activate reviewed physical manifests through
`LorcanaReviewCatalogSource`, a Debug-only in-memory source. It keeps the
revision, collision and transition rules and fetches, signs and stores
nothing. Signature, durable-store and fetch tests went with the code they
covered; the v2 drills in `LorcanaCatalogV2Tests` cover delivery. One Piece and
Pokémon D4 wait for their activations.

## D4 for One Piece and Pokémon (prepared; waits for each activation)

Each removal lands only after that game's v2 activation and its device gate or
waiver, and after the v1 rollback window (the v1 pointer keeps being served
until D6). Until then these files remain the live authority.

| Game | Removable after activation | Keep |
| --- | --- | --- |
| One Piece | `OnePieceCatalogCoordinator.swift`, `OnePieceCatalogReleaseStore.swift`, `OnePieceCatalogUpdateClient.swift`, the v1 modes in `OnePieceCatalogRollout.swift`, the `web.app` entry in `OnePieceCatalogBootstrap.swift` (D6) | The bundled signed revision 9 envelope (the v2 `legacyV1AnchorSHA256`), `OnePieceCatalogCore` signature types the seed check uses, `OnePieceCatalogRegistry` |
| Pokémon | The v1 pointer path in `PokemonCatalogCoordinator.swift`, `PokemonCatalogReleaseStore.swift`, `PokemonCatalogUpdateClient.swift`, the v1 modes in `PokemonCatalogRollout.swift`, the repository `PokemonChecklistSnapshot/` publisher inputs once v2 publication owns them | `legacy-v1-release.json` in the seed and the v1 envelope types needed to read it (confirm against the seed check before removing `PokemonCatalogSignatureVerifier`), `PokemonCatalogAssets`, `PokemonCatalogCore` while the publisher uses it |

## D5 constraint found 2026-12-08

`CatalogReleaseChannel`, the shared v2 channel every game uses, is built on
`SignedCatalogReleaseStore`. Yu-Gi-Oh!'s `YuGiOhCandidateRelease` uses it as
well. D5 therefore removes only the v1 users of that store and of
`SignedCatalogUpdateClient`; the store itself stays.

## Order

1. Pricing consolidation (done, #163): price publication runs in
   `market-price-publication.yml`. The Hosting price backup is two jobs
   there that D6 can remove on their own. The move counts as operationally
   complete only after the first scheduled run verifies R2 delivery, cache
   verification and the backup.
2. One Piece and Pokémon v2 activations, then D4 for each.
3. D5 shared v1 infrastructure, keeping the rows above.
4. On or after 2027-01-05, with O5 approval: the D6 removals above, in one PR
   that leaves Functions, Firestore and App Check untouched.
