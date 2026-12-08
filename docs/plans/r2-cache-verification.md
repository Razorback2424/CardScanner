# Stage 2 — Cloudflare Cache Rules, Targeted Invalidation & Live Verification Runbook

**Cutover update, December 3, 2026.** The owner closed the observation window early. The [One Piece primary R2 publish](https://github.com/Razorback2424/CardScanner/actions/runs/46919314577) passed live cache verification on December 2 and the [strict rollback-readiness job](https://github.com/Razorback2424/CardScanner/actions/runs/47170567594) passed on December 3. Production client and DNS activation remain subject to the [cutover runbook](r2-price-v2-client.md#reconciled-dns-status--owner-only-checklist).

**Status, November 28, 2026.** Implementation and offline static/unit verification landed in PR #76, PR #82 (`c9343034`), PR #83, and PR #84 (`b713cbde`). The four corrected Cloudflare staging Cache Rules (`catalog-staging.scan-stash.com`) have been applied, inspected via [`r2-cache-verification.yml` run `46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293) (artifact `r2-staging-cache-verification-46155407293-1`), and verified end-to-end across immutable edge caching, extensionless v2/v1 pricing files, mutable pointer/scope/marker bypass with 304 conditional revalidation, legacy v1 bypass, and negative-cache prevention/cleanup. `CLOUDFLARE_CACHE_ENFORCE` is now `true` in GitHub Environment `r2-catalog-production`, and the first qualifying live R2-first price publication under enforcement passed ([`yugioh-catalog.yml` run `46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489) + strict [`r2-rollback-readiness.yml` run `46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877)). **Remaining open gates:** verifying the next approved catalog publication under `CLOUDFLARE_CACHE_ENFORCE=true` (`pokemon-catalog.yml` [`46160541844`](https://github.com/Razorback2424/CardScanner/actions/runs/46160541844) `authority` and `magic-catalog.yml` [`46161873784`](https://github.com/Razorback2424/CardScanner/actions/runs/46161873784) `newSet` currently await manual approval), completing the [seven-day dual-host parallel validation window](stage2-parallel-validation-ledger.md) (`2026-11-28T15:38:07Z` → `2026-12-05T15:38:07Z`, monitored daily by [`.github/workflows/r2-rollback-readiness.yml`](../../.github/workflows/r2-rollback-readiness.yml)), physical device rehearsal, production v2 client activation, and `catalog.scan-stash.com` CNAME cutover (Bluehost→Cloudflare NS migration already complete).

Core principle: **cache immutable data aggressively; never edge-cache information that tells the app which data is current.**

## 1. Authoritative Cache Policy

The machine-readable ruleset specification lives in [`Config/Cloudflare/catalog-cache-rules.json`](../../Config/Cloudflare/catalog-cache-rules.json), and origin headers are defined in [`firebase.json`](../../firebase.json).

| Path class | Managed paths | Origin `Cache-Control` | Cloudflare edge behavior | Error responses (400–599) |
| --- | --- | --- | --- | --- |
| Immutable catalog releases | `/v1/releases/**`, `/magic/v1/releases/**`, `/one-piece/v1/releases/**`, `/yugioh/v1/releases/**` | `public,max-age=31536000,immutable` | Cache eligible, respect origin TTL & browser TTL, disable stale-while-updating | `status_code_ttl` `value: -1` (`no-store`) |
| Immutable v2 price builds & receipts | `/market-prices/v2/builds/**` (including extensionless `products`/`prices`, `index.json`, `scopes/*.json`, `last-updated.txt`), `/market-prices/v2/verified-builds/*.json` | `public,max-age=31536000,immutable` | Cache eligible (do not rely on default file-extension rules), respect origin TTL & browser TTL | `status_code_ttl` `value: -1` (`no-store`) |
| Legacy v1 price files | `/market-prices/v1/index.json`, `/market-prices/v1/tcgplayer/**` (extensionless) | `public,max-age=300` | Explicit edge bypass (`cache: false`) so legacy v1 clients never mix a new `last-updated.txt` with 300s edge-cached group files | Not cached |
| Immutable v2 catalog content | `/{yugioh,magic,lorcana,one-piece,pokemon}/v2/manifests/**`, `…/v2/shards/**` (content-addressed) | `public,max-age=31536000,immutable` | Cache eligible, same settings as immutable catalog releases (rule 1) | `status_code_ttl` `value: -1` (`no-store`) |
| Mutable v2 catalog pointers and scopes | `/{yugioh,magic,lorcana,one-piece,pokemon}/v2/current.json`, `/one-piece/v2/market-price-scope.json` | `no-cache` | Explicit edge bypass (`cache: false`, rule 3) | Not cached |
| Mutable catalog pointers & scopes | `/v1/current.json`, `/magic/v1/current.json`, `/one-piece/v1/current.json`, `/yugioh/v1/current.json`, `/one-piece/v1/market-price-scope.json`, `/yugioh/v1/market-price-scope.json` | `no-cache` | Explicit edge bypass (`cache: false`), preserve conditional revalidation (`If-None-Match`) | Not cached |
| Mutable pricing metadata | `/market-prices/v2/latest.json`, `/market-prices/v2/history.json` (if exposed), `/market-prices/v1/last-updated.txt` | `no-cache` | Explicit edge bypass (`cache: false`) | Not cached |
| Publisher verification requests | Any managed catalog or pricing path with `?r2v=`, `?v2r=`, or `?publication_check=` | Origin header preserved | Explicit edge bypass (`cache: false`) overriding cacheable rules | Not cached |

**Legacy v1 note:** Legacy `/market-prices/v1/**` paths bypass Cloudflare edge caching (`cache: false`) while preserving origin `public,max-age=300` headers for browser/Firebase compatibility. Because R2 egress is free, bypassing edge caching for mutable v1 group files prevents mixed-build responses after a price publish without purging 1,300+ group URLs per run. Immutable v2 builds (`market-prices/v2/builds/<build>/**` + `latest.json`) provide atomic publication and full one-year edge caching.

## 2. Cloudflare Cache Rules & Precedence

Cloudflare Cache Rules (`http_request_cache_settings` phase) evaluate top-to-bottom as non-terminating `set_cache_settings` actions where **the last matching rule wins**.

Configure the four rules from [`Config/Cloudflare/catalog-cache-rules.json`](../../Config/Cloudflare/catalog-cache-rules.json) (`staging.rules`) in this exact order, scoped strictly to `http.host eq "catalog-staging.scan-stash.com"`:

1. **`immutable-catalog-and-price-builds`**: Eligible for cache, Edge TTL = Respect origin, Browser TTL = Respect origin, Status Code TTL `400–599` = Do not cache (`no-store`, API `value: -1`, **not** `0`), Serve stale = Disable stale-while-updating.
2. **`legacy-v1-market-prices`**: Bypass cache (`cache: false`) for `/market-prices/v1/index.json` and `/market-prices/v1/tcgplayer/**`.
3. **`mutable-pointers-scopes-and-markers`**: Bypass cache (`cache: false`).
4. **`publisher-verification-nonce-bypass`** *(must be last)*: Bypass cache (`cache: false`) for managed catalog/pricing paths whose query contains `r2v=`, `v2r=`, or `publication_check=`.

### Applying in the Cloudflare Dashboard

1. Open zone `scan-stash.com` → **Caching → Cache Rules**.
2. Inspect any existing zone rules for overlapping hostnames or catch-all expressions before adding rules.
3. Create the four rules above in exact order 1 → 4 using the expressions in `Config/Cloudflare/catalog-cache-rules.json` under `staging.rules`.
4. Confirm no rule matches `scan-stash.com`, `www.scan-stash.com`, legal pages, or mail hostnames.

### Equivalent Cloudflare Ruleset API Inspection (Read-Only)

Inspect the current zone entrypoint ruleset before making changes (never paste tokens into git or logs):

```bash
curl --fail --silent --show-error \
  -H "Authorization: Bearer ${CLOUDFLARE_RULES_READ_TOKEN}" \
  "https://api.cloudflare.com/client/v4/zones/${CLOUDFLARE_ZONE_ID}/rulesets/phases/http_request_cache_settings/entrypoint" | jq .
```

To apply `staging.rules` via the Cloudflare API, merge the 4 rule objects into the zone's `http_request_cache_settings` ruleset while preserving any unrelated zone rules outside `catalog-staging.scan-stash.com`.

### Production hostname

`Config/Cloudflare/catalog-cache-rules.json` keeps the production rules under `production` (`hostname: "catalog.scan-stash.com"`, `activated: true`). They have been live since the [2026-12-06 cutover](r2-price-v2-client.md). The static check requires the staging and production rules to differ only by hostname.

### December 2026 update: every v2 catalog namespace

Until this update the rules covered only `yugioh/v2` and `magic/v2`. On 2026-12-08 the Lorcana, One Piece and Pokémon v2 manifests and shards returned `cf-cache-status: DYNAMIC` on both hosts, so every request went to R2. The objects and their `immutable` headers were correct; only the edge hit rate suffered. The update changes three rules on each host and nothing else:

| Rule | Change |
| --- | --- |
| 1 `immutable-catalog-and-price-builds` | Adds `/lorcana/v2/`, `/one-piece/v2/` and `/pokemon/v2/` `manifests/` and `shards/`. Settings unchanged, including `400–599` = Do not cache. |
| 2 `legacy-v1-market-prices` | Unchanged. |
| 3 `mutable-pointers-scopes-and-markers` | Adds `/lorcana/v2/current.json`, `/one-piece/v2/current.json`, `/pokemon/v2/current.json` and `/one-piece/v2/market-price-scope.json`. |
| 4 `publisher-verification-nonce-bypass` | Adds the `/lorcana/v2/`, `/one-piece/v2/` and `/pokemon/v2/` prefixes, so all five v2 namespaces are covered. Stays last. |

Rule order, actions and every other path stay as they were, so pricing behavior does not change.

**Apply (owner, Cloudflare Dashboard).** Change staging first, verify it, then production. Avoid the minutes around a running catalog or price publication; a rule edit does not touch R2 objects, so a publication already finished is unaffected.

1. From a checkout of the merged commit, print the exact expressions to paste (the JSON escapes quotes; this prints them ready to paste):

   ```bash
   python3 -c 'import json; d = json.load(open("Config/Cloudflare/catalog-cache-rules.json")); [print("---", s, "/", r["id"], "\n" + r["expression"] + "\n") for s in ("staging", "production") for r in d[s]["rules"]]'
   ```

2. In the Cloudflare Dashboard, open the `scan-stash.com` zone → **Caching** → **Cache Rules**. The list should show eight rules: four whose expressions start with `(http.host eq "catalog-staging.scan-stash.com")` and four for `catalog.scan-stash.com`. Note their order before editing.
3. Edit the staging `immutable-catalog-and-price-builds` rule: under **When incoming requests match…** choose **Edit expression**, replace the whole expression with the printed `staging / immutable-catalog-and-price-builds` text, and **Save**. Leave the cache eligibility, Edge TTL, Browser TTL, status-code TTL and serve-stale settings as they are.
4. Do the same for the staging `mutable-pointers-scopes-and-markers` and `publisher-verification-nonce-bypass` rules. Do not edit `legacy-v1-market-prices`. Do not reorder; the nonce bypass must remain the last staging rule.
5. Verify staging (read-only GETs, no credentials):

   ```bash
   python3 scripts/verify_hosting_cache.py v2-edge --host https://catalog-staging.scan-stash.com
   ```

6. Repeat steps 3–4 for the four production rules with the `production / …` expressions, then verify both hosts:

   ```bash
   python3 scripts/verify_hosting_cache.py v2-edge --report /Volumes/T7/CodexBuild/catalog-publication-evidence/v2-edge-after.json
   ```

7. Optional: with the read-only rules token used by `r2-cache-verification.yml`, add `--inspect-cloudflare-rules` to compare all eight deployed rules with the repository, in order.

**What `v2-edge` checks.** For every v2 namespace on each host:
- `current.json` and any price scope are never cached (`DYNAMIC` or `BYPASS`, `no-cache`, conditional revalidation still works).
- The live manifest and one of its shards return the published bytes and become `HIT` on repeated GETs.
- Nonce readbacks (`?r2v=`, `?v2r=`, `?publication_check=`) bypass the edge on the manifest, the shard and the pointer.
- A missing manifest and a missing shard return `404` twice and are never cached.

Before the update it fails at the first uncached namespace (`lorcana/v2`); with only `yugioh/v2` and `magic/v2` it passed on both hosts on 2026-12-08.

**Rollback.** Paste the previous expressions back, printed the same way from the commit before this change. Nothing else needs undoing.

## 3. Credentials & Least-Privilege Permissions

Configure the following in GitHub Environment `r2-catalog-production`:

| Name | Kind | Purpose & required permission |
| --- | --- | --- |
| `CLOUDFLARE_ZONE_ID` | Environment variable | 32-hex zone ID for `scan-stash.com` |
| `CLOUDFLARE_CACHE_PURGE_TOKEN` | Environment secret | Least-privilege API token scoped **only** to `scan-stash.com` → **Zone → Cache Purge → Purge** |
| `CLOUDFLARE_CACHE_ENFORCE` | Environment variable | Optional staged-rollout switch: omit/`false` while configuring credentials (logs visible warning when skipped); set `true` to require purge + canonical verification on every publish |
| `CLOUDFLARE_RULES_READ_TOKEN` | Environment secret *(optional)* | Separate read-only token scoped to `scan-stash.com` → **Zone → Cache Rules → Read** for automated ruleset inspection |

Never reuse R2 S3 storage credentials for Cloudflare API calls, and never grant DNS edit, Cache Rules edit, or account-admin permissions to the recurring publisher token.

## 4. Origin Verification vs. Canonical Client-Visible Verification

Every primary R2 publish (`scripts/r2_catalog_publish.py` for Pokémon, One Piece, Magic, Yu-Gi-Oh!, primary pricing, and `scripts/publish_one_piece_local.py`) now executes two distinct verification stages:

1. **Origin verification (nonce-based):** Uploads immutable objects first, verifies every immutable object through `?r2v=<nonce>` (bypassing edge cache via Rule 4), then activates mutable scopes/pointers/markers and verifies them through `?r2v=<nonce>`. Any immutable failure aborts fail-closed before any pointer flips.
2. **Targeted purge & canonical client-visible verification (`scripts/cloudflare_cache.py`):**
   - Derives exact canonical URLs strictly from the verified publication plan (never arbitrary user URLs, never `purge_everything`, never immutable releases):
     - Catalog publish: `<namespace>/current.json` and (for One Piece / Yu-Gi-Oh!) `<namespace>/market-price-scope.json`.
     - Price publish: `market-prices/v2/latest.json`, `market-prices/v1/last-updated.txt`, `market-prices/v1/index.json`.
   - Calls `POST /client/v4/zones/{zone_id}/purge_cache` with `{"files": [...]}` using bounded retries (`Retry-After` clamped to 30s).
   - Fetches each canonical URL **without** a query nonce and **without** `Cache-Control: no-cache` request headers (matching an ordinary app request), checking HTTP 200, SHA-256, `Content-Type`, `Cache-Control`, and `CF-Cache-Status` (`BYPASS` or `DYNAMIC` required for all pointers, scopes, and markers; `HIT`/`STALE`/`EXPIRED`/`REVALIDATED`/`UPDATING` rejected).

## 5. Failure Handling & Idempotent Recovery

- **Pre-activation failure (exit code 1):** An immutable upload or origin readback failed. No pointer is flipped, no purge runs, and Firebase backup does not run.
- **Post-activation cache failure (exit code 2):** R2 origin activation and nonce-based verification **succeeded** (and legacy v1 completed for pricing), but Cloudflare purge or canonical client-visible verification failed.
  - R2 immutable objects and the active pointer remain untouched (never deleted or rolled back).
  - The workflow exports `origin_verified=true` and `cache_verified=false`, writes a JSON cache report with the exact publication and affected URLs, allows the independent Firebase backup job to proceed from the verified R2 origin, and fails the R2 job's final cache-verification step so the run **cannot** count toward Stage 2 cutover readiness.
  - **Safe idempotent recovery:** Rerun the failed workflow job (uploads are no-ops; origin readback, targeted purge, and canonical verification rerun safely), or run locally with the staged artifact:

```bash
python3 scripts/r2_catalog_publish.py \
  --primary-catalog <namespace> \
  --catalog-metadata <path/to/catalog-publish-metadata.json> \
  --site <path/to/site> \
  --public-base https://catalog-staging.scan-stash.com \
  --recover-cache-only \
  --require-cache-verification \
  --cache-report /tmp/cache-recovery.json
```

Dry runs (`--dry-run`) and `--write-catalog-metadata` never call Cloudflare or mutate edge state.

## 6. Verification Commands

### Static verification (offline CI, no network or credentials)

```bash
bash scripts/verify_pokemon_catalog_hosting_config.sh
```

### Live staging verification (authorized operator or `.github/workflows/r2-cache-verification.yml`)

```bash
# Read-only staging verification (discovers active immutable releases & builds dynamically)
python3 scripts/verify_hosting_cache.py live \
  --origin https://catalog-staging.scan-stash.com \
  --report /tmp/r2-cache-live-report.json

# Include authorized missing-object negative-cache probe (staging only, cleans up probe key)
python3 scripts/verify_hosting_cache.py live \
  --origin https://catalog-staging.scan-stash.com \
  --probe-missing-object \
  --report /tmp/r2-cache-live-report.json

# Include read-only Cloudflare Cache Rules inspection (separate CLOUDFLARE_RULES_READ_TOKEN)
python3 scripts/verify_hosting_cache.py live \
  --origin https://catalog-staging.scan-stash.com \
  --inspect-cloudflare-rules \
  --report /tmp/r2-cache-live-report.json
```

One successful CDN PoP (`CF-Ray` colo) proves behavior at that edge location, not globally; combine live probe results with deployed ruleset inspection (`--inspect-cloudflare-rules`).

## 7. Live Acceptance Evidence Ledger

Offline repository CI passing is **not** live acceptance. Recorded below is dated live staging verification evidence from [`r2-cache-verification.yml` run `46155407293`](https://github.com/Razorback2424/CardScanner/actions/runs/46155407293) on `main` (`c9343034`, checked `2026-11-28T14:35:26+00:00`, artifact `r2-staging-cache-verification-46155407293-1` → `r2-cache-live-report.json`; never include tokens or `Authorization` headers):

| Gate | Status | Evidence (URLs, path classes, expected/observed SHA-256, HTTP status, `Cache-Control`, `CF-Cache-Status`, `CF-Ray`) |
| --- | --- | --- |
| Staging Cloudflare Cache Rules applied & inspected | Passed (2026-11-28) | Run `46155407293`: `inspect_deployed_cloudflare_rules` confirmed `hostname="catalog-staging.scan-stash.com"`, `matchedRuleCount=4`, `totalEnabledZoneRules=4`, exact rule order and expressions matching [`Config/Cloudflare/catalog-cache-rules.json`](../../Config/Cloudflare/catalog-cache-rules.json). |
| Immutable catalog & v2 price builds edge caching (including extensionless & verified-build receipts) | Passed (2026-11-28) | All 6 paths HTTP 200 with exact SHA-256 match and `Cache-Control: public,max-age=31536000,immutable`: `v1/releases/26/catalog-release.json` (`MISS`→`HIT`, `application/json`, `62b4bc15...d9fcec`, `a61a196f9f5e4a5a-IAD`); `one-piece/v1/releases/7/catalog-release.json` (`MISS`→`HIT`, `age=2`, `application/json`, `64a18e49...1a1a8`, `a61a1996cc9d05a6-IAD`); `market-prices/v2/builds/85cae384...59bb/index.json` (`MISS`→`HIT`, `application/json; charset=utf-8`, `f8f7f596...d33b`, `a61a19a8be29f749-IAD`); `.../last-updated.txt` (`MISS`→`HIT`, `text/plain; charset=utf-8`, `060e86d0...483c`, `a61a19ad5e0a3b23-IAD`); extensionless `.../tcgplayer/2/1110/prices` (`MISS`→`HIT`, `application/json; charset=utf-8`, `1fce2275...a5ca`, `a61a19b1dd656a07-IAD`); `market-prices/v2/verified-builds/85cae384...59bb.json` (`HIT`, `application/json; charset=utf-8`, `6ecc4ed8...d1fac`, `a61a19b34b9838c9-IAD`). |
| Mutable pointers, scopes & markers edge bypass + conditional revalidation | Passed (2026-11-28) | All 6 mutable paths HTTP 200, exact SHA-256 match, `Cache-Control: no-cache`, `CF-Cache-Status: [DYNAMIC, DYNAMIC]`, plus `If-None-Match` conditional revalidation returning `304` (`DYNAMIC`): `v1/current.json` (`a61a196888fbf455-IAD`), `one-piece/v1/current.json` (`a61a197cf89b6a07-IAD`), `one-piece/v1/market-price-scope.json` (`a61a199bdce99c4e-IAD`), `yugioh/v1/market-price-scope.json` (`a61a199efb625773-IAD`), `market-prices/v2/latest.json` (`application/json; charset=utf-8`, `a61a19a2292605ae-IAD`), `market-prices/v1/last-updated.txt` (`text/plain; charset=utf-8`, `a61a19b4abbb824b-IAD`). |
| Legacy v1 edge bypass with origin `public,max-age=300` headers | Passed (2026-11-28) | Both paths HTTP 200, exact SHA-256 match, `Cache-Control: public,max-age=300`, `CF-Cache-Status: [DYNAMIC, DYNAMIC]`: `market-prices/v1/index.json` (`application/json`, `f8f7f596...d33b`, `a61a19b96ea387c7-IAD`) and extensionless `market-prices/v1/tcgplayer/2/1110/prices` (`application/json; charset=utf-8`, `1fce2275...a5ca`, `a61a19bcfc4796d5-IAD`). |
| Missing-object negative-cache diagnostic probe (`v1/releases/_cache-probe/...`) | Passed (2026-11-28) | Probe key `v1/releases/_cache-probe/probe-20261128T143541Z-672dc0a7cc764d28.json`: 2 pre-upload checks HTTP 404 with `CF-Cache-Status: BYPASS` (`a61a19bddd0ce60f-IAD`, `a61a19beeba26ff2-IAD`); immediate post-upload readback HTTP 200 (`CF-Cache-Status: MISS`, `Cache-Control: public,max-age=31536000,immutable`, SHA-256 `5388ff5f...0509`, `a61a19d809bc5773-IAD`); `cleanedUp: true`. |
| Qualifying live catalog & price publish targeted purge + canonical readback | Partial (Price Passed 2026-11-28; Catalog Open) | **Price passed ([`46158438489`](https://github.com/Razorback2424/CardScanner/actions/runs/46158438489)) under `CLOUDFLARE_CACHE_ENFORCE=true`:** `origin_verified=true` (2,771 R2 objects verified), `cache_verified=passed` (targeted purge + canonical `DYNAMIC` readback of `v2/latest.json`, `v1/last-updated.txt`, `v1/index.json`), 68,252 priced lanes across 4 games (`yugioh` 58,575; `pokemon` 301; `one-piece` 2,945; `lorcana` 6,431; `53,664` products / `691` groups), Firebase backup succeeded (`versions/35a8139a2e875f22`), byte-identical across R2 & Firebase (`v2/latest.json` 179,191 B `6ecc4ed8...d1fac`; `v1/index.json` 178,746 B `f8f7f596...d33b`; `v1/last-updated.txt` 25 B `060e86d0...483c`), 3 historical v2 builds preserved in `history.json` (`2e5d7138...588`, `5d9438bf...005`, `85cae384...9bb`), and strict [`r2-rollback-readiness.yml` run `46160858877`](https://github.com/Razorback2424/CardScanner/actions/runs/46160858877) reported `READY`. **Catalog publish under enforcement:** open pending owner approval (latest `pokemon-catalog.yml` [`46160541844`](https://github.com/Razorback2424/CardScanner/actions/runs/46160541844) classified `authority`; `magic-catalog.yml` [`46161873784`](https://github.com/Razorback2424/CardScanner/actions/runs/46161873784) classified `newSet`). Tracked continuously in [`stage2-parallel-validation-ledger.md`](stage2-parallel-validation-ledger.md). |
