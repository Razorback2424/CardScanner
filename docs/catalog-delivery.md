# Catalog delivery

**Status:** current reference, 2026-12-07 (completion plan D1/D7). Stages,
gates and owner decisions live in the [completion plan](plans/offline-catalog-delivery-completion.md).
This page describes how delivery works; each later D PR updates it.

## Format

Every channel game publishes the same signed, sharded v2 layout:

| Object | Path | Cache-Control |
| --- | --- | --- |
| Pointer, signed | `<game>/v2/current.json` | `no-cache` |
| Manifest, signed and content-addressed | `<game>/v2/manifests/<sha256>.json` | `public,max-age=31536000,immutable` |
| Shard, content-addressed | `<game>/v2/shards/<sha256>.json` | `public,max-age=31536000,immutable` |

- Signed objects are Ed25519 envelopes: `keyID`, Base64URL `payload` and `signature`.
- The pointer names the revision, generation, policy version and the manifest's digest and size.
- The manifest names the parent revision, the parent manifest digest, the ancestry and every shard's digest and size.
- Paths, cache rules and validation are defined in `scripts/r2_catalog_publish.py` (`HostingRules.headers`) and `TradingCardScanner/Services/CatalogChannelWire.swift`.

**Hosts.** `catalog.scan-stash.com` and `catalog-staging.scan-stash.com` both serve the same R2 bucket, `scanstash-catalog-prod`. Publishing to "staging" is therefore a production change.

## Client rules

`CatalogReleaseChannel` checks the pointer, then installs a revision only when all of these hold:
- **Signed by the game's pinned production key.**
- **Never older:** the revision is not lower than the accepted one.
- **Traceable ancestry:** it descends from the active revision. A fresh install instead needs it to descend from an anchor the app bundles: the bundled seed's signed manifest, or the Yu-Gi-Oh! v1 seed digest.

If the hosted revision is the bundled seed itself, the app downloads nothing. A failed check leaves the accepted catalog in place.

Prices are separate from catalog delivery. A quote is **current** for 24 hours, except quotes from the daily TCGCSV market feed, which stay current for 36 hours because the feed publishes once a day (about 20:10 UTC). After that it is **stale**, labelled "Updated N days ago". After 30 days every quote is a **historical estimate**. Age is always measured from the provider capture, never from a later check. A failed refresh never overwrites a price (`PriceDisplay.freshness(asOf:source:)`).

A check that confirms an unchanged, current TCGCSV publication still holding the stored quote counts as a successful check today (a `PriceCheckDay` row). It writes no price observation and leaves the capture time alone. The price publication workflow runs at 20:40 UTC, just after TCGCSV updates, with catch-up runs at 23:40, 03:40 and 11:40 UTC.

## Publication

One tool and one workflow cover every channel game:

- `scripts/publish_catalog.py <game> keys | pack | unpack | verify | publish`
  - Game differences are data in its `GAMES` table: namespace, production pin, trusted anchors, and whether the held-printing compatibility check applies.
  - `verify` runs the Swift verifier and, for Yu-Gi-Oh!, `catalog_compatibility.py`. A held printing that would stop resolving fails it.
  - Yu-Gi-Oh! is verified twice: once against the anchors the current app seed provides, and once against only the pinned revision-1 anchor in `publisher/yugioh/v2-publication-anchor.json`. `publish` does the same through `r2_catalog_publish.py`. Builds that still bundle revision 1's catalog can therefore always install a new revision, even after a seed refresh.
  - `publish` also rebuilds what the Swift verifier does not parse: Magic and Lorcana shard contents (`validate_sharded_catalog_content`). Lorcana revisions that drop or re-identify a printing are refused earlier, by `lorcana_catalog_v2.py build`, and again by the app.
  - `publish` wraps `r2_catalog_publish.py`. It writes immutable objects first, moves the pointer last, then reads everything back. Without `--dry-run` it writes to production.
  - The commands work the same on a workstation and in Actions. Credentials come from the environment.
- `.github/workflows/catalog-publication.yml` is for owner-signed releases:
  1. The owner uploads `<game>-v2-candidate.zip` to a draft release.
  2. A `dry-run` dispatch verifies it read-only and keeps a receipt.
  3. A `publish` dispatch must name that dry run's ID and its exact pointer digest.
- Magic's daily CI-signed release (`magic-catalog.yml`) publishes through the same tool.
- **Local publication** is the supported fallback when Actions cannot run. `scripts/publish_catalog_locally.sh` runs the same steps as `catalog-publication.yml` (v2 games) and as `one-piece-catalog.yml`'s publish and Firebase backup jobs (One Piece v1), on the owner's Mac, with the same tools. It adds no publishing logic. The procedure:
  1. `freeze` records the production-writing workflows' states and disables them. It also records five environments, then leaves each with one branch rule that no Git ref can match (it contains `..`) and no administrator bypass: `r2-catalog-production`, `pokemon-catalog-production`, `one-piece-catalog-production`, `magic-catalog-production` and `magic-catalog-production-auto`. These are the only environments holding R2, cache-purge or Firebase deploy credentials, and every such secret is environment-scoped. A GitHub job that starts while frozen fails before it can read them, so a run GitHub refuses to cancel or delete cannot block local publication.
  2. `<game> dry-run` verifies the signed input read-only and writes a receipt. v2 games take `--asset-id`; One Piece takes the signing run ID and its reviewed digests.
  3. After owner approval, `<game> publish` repeats the dry run with `--approved-receipt` and `--approved-pointer`. It refuses unless all of the following hold:
     - the freeze verifies, and no started job of any workflow that can use a frozen environment remains;
     - the checkout is clean and matches `origin/main` apart from the script;
     - the receipt comes from a successful dry run on the same commit and matches byte for byte.
  4. `thaw` restores each environment's recorded settings and branch rules and each workflow's recorded state. It checks the result against the record.
- Credentials for local publication come from the login keychain: `scanstash-r2-access-key-id`, `scanstash-r2-secret-access-key`, `scanstash-cloudflare-cache-purge-token` and `scanstash-firebase-service-account` (One Piece only; its rollback-readiness check also needs `roles/monitoring.viewer`). Non-secret settings come from the `r2-catalog-production` environment variables. Evidence (logs, receipts, the freeze record) is kept under `/Volumes/T7/CodexBuild/catalog-publication-evidence` and is never committed.
- A per-game workflow is removed only after the shared workflow has published that game once.

## Keys

| Game | Pin | Signing |
| --- | --- | --- |
| Yu-Gi-Oh! | `YUGIOH_CATALOG_PINNED_KEYS` in `Config/YuGiOhCatalogProduction.xcconfig` | Owner signs locally with `sign-v2`. The key is never committed or handled by agents. |
| Magic | `MAGIC_CATALOG_PINNED_KEYS` in `Config/MagicCatalogProduction.xcconfig` | CI secret `MAGIC_CATALOG_SIGNING_KEY` ([runbook](plans/magic_catalog_key_handling_runbook.md)) |
| Lorcana | `lorcana-production-2026-12-07-01` in `LorcanaCatalogV2Keys.productionPins` | Owner signs locally with the dedicated production key and keeps the offline backup (decision O4). |
| One Piece v2 | `ONE_PIECE_CATALOG_V2_PINNED_KEYS` in `Config/OnePieceCatalogV2Production.xcconfig` (#141), pinned to `one-piece-production-v2-2026-12-08-01`. The app and `publish_catalog.py one-piece` refuse an empty pin, a key ID outside `one-piece-production-v2-…` and the v1 production key | A new dedicated key; the owner keeps the offline backup (decision O4). Procedure in the [production handoff](plans/offline-catalog-production-handoff.md). |
| Pokémon v2 | `POKEMON_CATALOG_V2_PINNED_KEYS` in `Config/PokemonCatalogV2Production.xcconfig`, pinned to `pokemon-production-v2-2026-12-08-01`. The app and `publish_catalog.py pokemon` refuse an empty pin, a key ID outside `pokemon-production-v2-…` and the v1 production key | A new dedicated key; the owner keeps the offline backup (decision O4). Procedure in the [production handoff](plans/offline-catalog-production-handoff.md). |

Production key IDs must start with `<game>-production-`.

## Budgets

These apply per stage under the [device protocol](plans/offline-catalog-delivery-plan.md):
- The app bundle grows by 5% or less.
- Replaceable catalog and price storage stays under 300 MB.
- Cold launch does not regress.

## Edge caching

[`Config/Cloudflare/catalog-cache-rules.json`](../Config/Cloudflare/catalog-cache-rules.json)
defines the Cloudflare cache rules. A live check on 2026-12-08 matched it:

| Paths | Live behaviour |
| --- | --- |
| v1 releases, `market-prices/v2/builds/`, every v2 catalog manifest and shard (Yu-Gi-Oh!, Magic, Lorcana, One Piece, Pokémon) | Edge-cached (`MISS`, then `HIT`) |
| v2 pointers and the `one-piece/v2` price scope | `no-cache`, revalidated at the edge |
| Publisher verification requests (`r2v`, `v2r`, `publication_check`) | Bypass the cache |

[#170](https://github.com/Razorback2424/CardScanner/pull/170) added every v2
namespace to the repository rules. The owner applied them on staging and
production on 2026-12-08, and `verify_hosting_cache.py v2-edge` passed 41
checks on each host; see
[the update](plans/r2-cache-verification.md#december-2026-update-every-v2-catalog-namespace).

## Rollback

The app never moves backwards, so a bad hosted revision is fixed forward. A client defect is handled by reverting the activation commit. The rules and the bundled-seed refresh are in [Yu-Gi-Oh! rollback beyond revision 1](plans/yugioh-v2-first-publication.md#rollback-beyond-revision-1).

## Games

| Game | Delivery today | Trusted fresh-install anchor | Next |
| --- | --- | --- | --- |
| Yu-Gi-Oh! | v2 channel (`yugioh/v2`), revision 4 | Signed revision 4 `hosted-manifest.json` and the original v1 publication anchor for older installs | D2 cleanup approval |
| Magic | v2 channel (`magic/v2`), daily | Signed `MagicCatalogV2Seed/manifest.json` | Stage 5 legacy removal (D3) |
| Lorcana | v2 remote authority at `lorcana/v2`, revision 1 | The generated `LorcanaCatalogV2Seed/manifest.json`; after a seed refresh, the signed `LorcanaCatalogSeed/hosted-manifest.json` (later revisions keep both reachable through `checkpointBaseSHA256` and `ancestors`) | Release cleanup done (#153); the remaining D4 removals |
| One Piece | v2 remote authority at `one-piece/v2`, revision 1 (#168); prices from the `one-piece/v2` scope. Signed v1 revision 9 stays served as the rollback path | The generated `OnePieceCatalogV2Seed/manifest.json` from the bundled revision 9 envelope, plus the signed revision 1 `OnePieceCatalogSeed/hosted-manifest.json` | D4 and D5 after the rollback window; review targeted for 2027-01-05 |
| Pokémon | v2 remote authority at `pokemon/v2`, revision 1 (#169). The signed v1 pointer stays served as the rollback path | The signed `PokemonCatalogV2Seed` revision 1 manifest, which names the v1 release as `legacyV1AnchorSHA256` | D4 and D5 after the rollback window; review targeted for 2027-01-05 |
