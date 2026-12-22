# Pricing proxy

**Status:** the Cloudflare Worker in `worker/` is the launch backend (owner decision, 2026-12-22). It is built and
tested locally in Cloudflare's runtime with stub Google keys and a stub JustTCG. **Not deployed**: it has not met
real App Attest tokens, JustTCG or Cloudflare's network.
Design authority: [launch slice](../docs/plans/shared_pricing_cache_plan.md#launch-slice--2026-11-24-current-build-plan).

## Cloudflare Worker

The app calls the Worker instead of JustTCG. The Worker checks the App Check token and forwards the request to one
Durable Object, which holds the cache and the global quota and is the only caller of JustTCG. The request logic is
the shared code in `src/`.

| File | Role |
| --- | --- |
| `worker/index.ts` | Entry: App Check, install ID, size limit |
| `worker/appCheck.ts` | Verifies Firebase App Check tokens without the Firebase SDK |
| `worker/coordinator.ts` | The Durable Object: wiring and daily cleanup |
| `worker/sqliteStore.ts` | Cache, quota and circuit state in SQLite, with Free-plan write limits |
| `wrangler.jsonc` | Deployment configuration |

```bash
npm run test:worker
```

```bash
npm run typecheck:worker
```

```bash
npm run check:worker
```

`check:worker` bundles without deploying. For a local server, put `ALLOW_UNATTESTED_LOCAL=true`,
`JUSTTCG_SUBSCRIPTION_ACTIVE=true` and `JUSTTCG_API_KEY` in the ignored `.dev.vars` file and run `npx wrangler dev`.
The bypass works only on localhost.

### Free-plan budget

Limits checked 2026-12-22 against Cloudflare's Workers and Durable Objects pages. Going over fails requests until
00:00 UTC; the Free plan does not bill.

| Limit | Free plan | Use |
| --- | --- | --- |
| Requests | 100,000 a day | One Worker and one Durable Object request per app request |
| Worker CPU | 10 ms a request | About 0.1 ms measured on a Mac |
| Object duration | 13,000 GB-s a day | At most 10,800 for one object active all day |
| Rows written | 100,000 a day | Cache 50,000 and cleanup 30,000 at most; a cache hit writes nothing |
| Storage | 1 GB an object | Cache stops growing at 600 MB |

Install IDs are kept in memory only. Cloudflare keeps 30 days of database recovery history, so a stored ID could not
be deleted after 7 days. A restart therefore resets per-install counts; the global quota is durable.

### Launch-day deployment

App Check still uses the Firebase project. It is available on the no-cost Spark plan, and nothing here needs Blaze.

1. Enroll in the Apple Developer Program. App Attest needs it.
2. Register the iOS app for App Check with the App Attest provider. Set `APP_CHECK_APP_ID` in `wrangler.jsonc` to the
   Firebase iOS app ID.
3. Buy the JustTCG paid plan. Set `JUSTTCG_TIER` if it isn't `starter`, and set `JUSTTCG_SUBSCRIPTION_ACTIVE` to
   `"true"`. Set it back to `"false"` and redeploy the day the subscription ends.
4. Add the custom domain to `wrangler.jsonc`, for example
   `"routes": [{ "pattern": "pricing.scan-stash.com", "custom_domain": true }]`.
5. Deploy with `npx wrangler deploy`, then store the key with `npx wrangler secret put JUSTTCG_API_KEY`.
6. In `Config/PokemonCatalogProduction.xcconfig`, set `JUSTTCG_PROXY_BASE_URL` (ending in `/v1/justtcg`),
   `PRICING_APP_CHECK_APP_ID` and `PRICING_APP_CHECK_API_KEY`. Restrict that API key to the App Check API and the
   app's bundle ID.
7. Run J06 on a physical device with a fresh install and no key.

## Firebase version (superseded)

Kept as a fallback until the Worker is proven live, because `scripts/verify_hosting_cache.py` requires its
`firebase.json` entries. Remove both together. Never deployed; the Firestore store and its App Check path have not run.

A Cloud Functions 2nd-gen HTTPS function, `justtcgProxy`, that the app calls instead of JustTCG. It holds the
JustTCG key server-side, caches responses across users, de-duplicates concurrent misses, enforces global and
per-install quotas, and serves dated stale data only while the paid subscription is active.

### Layout

| File | Role |
| --- | --- |
| `src/proxy.ts` | Request handling: cache, leases, quota, stale fallback, batch splitting |
| `src/routes.ts` | Allow-list of the app's four JustTCG request shapes; cache keys |
| `src/config.ts` | Tier limits, TTLs, headroom, lane shares, per-install caps |
| `src/store.ts` | Coordination interface and shared quota arithmetic |
| `src/firestoreStore.ts` | Production store (transactions, TTL purge fields) |
| `src/memoryStore.ts` | Test store |
| `src/upstream.ts` | The only code that calls JustTCG |
| `src/index.ts` | Cloud Functions entry: App Check, install ID, wiring |

### Develop

Dependencies install on the external SSD; `node_modules` is a symlink to it.

```bash
npm install --cache "/Volumes/Keller Family Photos/TradingCardScannerDerivedData/pricing-proxy/npm-cache"
```

```bash
npm test
```

```bash
npm run typecheck
```

The Firestore emulator needs a Java runtime, which this Mac does not have yet. Until one is installed,
`FirestoreStore` is type-checked but has not run.

## App contract

The app calls `<base>/v1/justtcg/<path>`, where `<path>` is the JustTCG path, and sends these headers:

- `X-Firebase-AppCheck`: an App Attest token.
- `X-ScanStash-Install`: a random install ID of 16–64 characters.
- `X-ScanStash-Lane`: `interactive` or `background`.

Response bodies are JustTCG's own JSON with `_metadata` removed. Each response also carries:

| Header | Meaning |
| --- | --- |
| `X-ScanStash-Cache` | `hit`, `miss` or `stale`. Never record `stale` as a successful price check. |
| `X-ScanStash-Data-As-Of` | The oldest provider fetch time in the body. Delta-refresh cutoffs must not advance past it. |
| `X-ScanStash-Unavailable` | Why nothing was served: `quota`, `provider-rate-limit`, `circuit`, `provider`, `provider-auth`, `busy`, `subscription` or `install-limit`. |
| `Retry-After` | Sent on 429, and on 503 `busy`. |

### Firebase deployment

Not planned. These steps cost money:

1. Upgrade the Firebase project to Blaze and set a budget alert.
2. Create Firestore in `us-central1`. This can't be changed later.
3. Add TTL policies on these fields: `pricingCache.purgeAt`, `pricingLeases.expiresAtTS`,
   `pricingInstalls.purgeAt` and `pricingQuota.purgeAt`.
4. Buy the JustTCG paid plan, then set the secrets:
   `firebase functions:secrets:set JUSTTCG_API_KEY` and `PRICING_INSTALL_SALT` (a random 32-byte value).
5. Set `JUSTTCG_TIER` if the plan isn't `starter`.
6. Register the iOS app for App Check with the App Attest provider, then enforce it. In the app's
   `Config/PokemonCatalogProduction.xcconfig`, set `PRICING_APP_CHECK_APP_ID` (the Firebase iOS app ID) and
   `PRICING_APP_CHECK_API_KEY` alongside `JUSTTCG_PROXY_BASE_URL`. The `Release` configuration uses
   [`TradingCardScanner-Release.entitlements`](../TradingCardScanner/TradingCardScanner-Release.entitlements)
   to select the production App Attest environment. Restrict the API key to the App Check API and the
   app's bundle ID.
7. Create the `pricingControl/main` document with `subscriptionActive: true`. If it's missing, the proxy serves
   nothing. Set it to `false` the day the subscription ends.
8. Deploy only this codebase: `firebase deploy --only functions:pricing,firestore:rules`. Catalog workflows
   deploy `--only hosting:production` and are unaffected.
9. Run J06 on a physical device with a fresh install and no key.
