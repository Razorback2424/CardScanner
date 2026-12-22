# Shared Pricing Cache — Implementation Plan

**Launch-first clarification — 2026-11-21:** The owner has frozen the
existing production TCGdex/Scryfall/TCGCSV pricing hierarchy for launch and
accepted the separately documented, **unresolved** TCGplayer-derived feed risk;
this is not a representation that those feeds are licensed. The launch-critical
scope of this plan is **paid, operator-funded JustTCG behind server-held
credentials with a cross-user cache, deduplication, batch requests, global
quota limits, abuse protection, and dated stale-cache fallback**. The fallback
may serve stored JustTCG data only while its paid subscription remains active;
ended subscriptions must not keep serving accumulated provider data. A central key
without shared quota controls is not launch-ready. Do not turn this backend
project into a JustTCG-as-primary raw-price migration or a TCGCSV removal.
See the [launch decision and contingencies](../release/launch-contract.md#launch-first-existing-source-decision-and-acknowledged-risk-2026-11-21).
The specific Firebase architecture below remains a proposal; this decision
does not authorize provisioning, spending or deployment.

**Launch reconciliation — updated 2026-11-10:** the
[launch contract](../release/launch-contract.md#pricing-service-for-launch-mandatory-product-and-licensing-prerequisite)
requires an app-funded commercial pricing API for launch. The owner selected paid
JustTCG on 2026-11-10; exact tier and active subscription are not yet evidenced.
Promised history, graded and sealed pricing must work without a customer
provider account or API key. Licensing/export review, cost/quota approval
and production integration remain open prerequisites; BYOK describes the current
implementation, not an accepted launch model. The approved
[Collector Tools offer](CARDSCANNER_LAUNCH_MONETIZATION.md) supersedes older
free-only/no-StoreKit wording. This JustTCG/Firebase cache design remains a
proposal with Gates A–C open; the launch requirement does not select Firebase or
authorize resource creation.

## Launch slice — 2026-11-24 (current build plan)

**Status:** proposed and awaiting the owner decisions listed under
[Owner actions](#owner-actions-blocking-deployment-not-coding). This section
is the build plan for launch. It meets every pricing requirement in the
[launch contract](../release/launch-contract.md#pricing-service-for-launch-mandatory-product-and-licensing-prerequisite)
and S09.07 with the smallest backend that can satisfy them. The September
design below stays as the post-launch roadmap. Its warming tiers, repository
seam, shadow comparison and sampled rollout are **not** launch prerequisites:
there are no production users to sample yet, and the contract does not
require any of them.

### Why a transparent proxy is enough

Every JustTCG request in the app already goes through one actor,
`JustTCGTransport`. It has a single `baseURL` and adds the customer key as
`x-api-key`. The app calls five request shapes:

| Request | Callers | Use |
| --- | --- | --- |
| `GET v1/sets?game=` | `JustTCGV1Client`, `JustTCGV2GradedClient` | Set directory for sealed and graded lookup |
| `GET v1/cards` (one lookup, 1-year history) | `JustTCGV1Client`, `CardMarketHistoryService` | Detail market history, single lookups |
| `POST v1/cards` (batch of up to `JustTCGQuota.batchSize`) | `JustTCGV1Client` | Exact-price fallback and refresh |
| `GET v2/cards` (graded, paginated by cursor) | `JustTCGV2GradedClient`, `CardMarketHistoryService` | Graded listings and graded history |

So the backend is a **caching, quota-governed proxy for exactly these
paths**. It returns JustTCG's response bodies unchanged and adds a few
`X-ScanStash-*` headers. The app keeps all of its existing parsing, exact
identity rules and ledger rules. Only the transport changes, along with the
Settings copy and the handling of stale responses. This deliberately skips
the new `PriceRequest`/`PriceResult` type system in §5, because the existing
clients already enforce exact-variant matching.

### Backend decision — 2026-12-22: Cloudflare

The owner chose Cloudflare Workers over Firebase to avoid a pay-as-you-go plan. The launch backend is the Worker and
single Durable Object in [`pricing-proxy/worker/`](../../pricing-proxy/README.md#cloudflare-worker), built and tested
locally and not deployed. It keeps the app contract below unchanged. It replaces the Functions, Firestore, Secret
Manager and region choices in this document, and owner actions 2 and 3 no longer apply. App Check stays, on
Firebase's no-cost plan. Install IDs are held in memory only, so owner action 5 no longer includes 7-day storage.

### Backend (Firebase, superseded 2026-12-22)

- **Runtime:** one Cloud Functions 2nd-gen HTTPS function, `justtcgProxy`,
  written in TypeScript under a new `pricing-proxy/` directory and registered
  in `firebase.json`. The JustTCG key lives in Secret Manager and never
  leaves the server.
- **Who can call it:** requests must carry a valid Firebase App Check token,
  using the App Attest provider on devices and the debug provider in the
  simulator. That keeps the proxy from becoming a public JustTCG mirror,
  which JustTCG's terms prohibit. The app also sends a random per-install ID
  (`X-ScanStash-Install`), generated locally and not tied to any account. It
  is used only for per-client throttling, stored as a hash, and deleted after
  7 days. There is no Firebase Auth.
- **Path allow-list:** only the four request shapes above, with allow-listed
  query keys. Anything else gets 404. The batch size is capped at the paid
  tier's limit.
- **Cache (Firestore, server-only, client rules deny everything):**
  - `POST v1/cards` is cached **per item**, keyed by the item's lookup
    (variant, TCGplayer or card ID, plus the flags). A batch is answered from
    cache, and only the misses go upstream, as one batch. This is where
    cross-user reuse actually happens.
  - Every other request is cached per normalized request: method, path and
    sorted query, hashed.
  - TTLs are configuration, not constants. They start at sets 24 h, quotes
    60 min, history 12 h and genuine no-price 15 min. Provider errors are
    never cached.
- **Duplicate suppression:** a Firestore lease per cache key, acquired in a
  transaction, with the upstream call made outside the transaction. A
  concurrent miss on the same key gets the stale entry if there is one,
  otherwise `503` with `Retry-After: 2`. Delivery is at-most-once in normal
  operation, not exactly-once.
- **Global quota governor:** Firestore transactional counters for the minute,
  day and month windows, at 80% of the purchased tier's published limits
  (the tier table is configuration). The app's existing `interactive` and
  `background` lanes travel as `X-ScanStash-Lane`. Background work may use at
  most 60% of each window, so it can never starve a tap. There is also a
  per-install ceiling per minute and per day.
- **Provider failures:** honor `Retry-After` on a 429 and open a circuit
  breaker on repeated 5xx responses or timeouts. If Firestore is unreachable,
  the proxy fails closed: no upstream call is made.
- **Stale fallback and licence switch:** a Firestore control document holds
  `subscriptionActive`. While it is true, quota exhaustion, a 429, an outage
  or an expired key serves the last cached body with
  `X-ScanStash-Cache: stale` and its real `X-ScanStash-Fetched-At`. When it is
  false, nothing stored is served: every request returns `503` with
  `X-ScanStash-Unavailable: subscription`. This is the contract's rule that
  stored data is only used while the subscription is active.
- **Headers on every response:** `X-ScanStash-Cache` (`hit`, `miss` or
  `stale`) and `X-ScanStash-Fetched-At`. When nothing usable exists, `429`
  with `Retry-After` maps onto the app's existing rate-limit handling.
- **Telemetry:** aggregate counters only (hits, misses, stale serves,
  upstream batches, 429s, 5xx, quota used). No per-card logs tied to an
  install.

### App changes

1. Read `JUSTTCG_PROXY_BASE_URL` from the xcconfig and Info.plist into
   `JustTCGTransport.Configuration`. Replace `x-api-key` with the App Check
   token and the install ID. The Firebase iOS SDK is added only for
   `FirebaseAppCheck`. It is the app's first Swift package, so measure launch
   time and binary size before and after.
2. Replace the client's free-tier ceilings (95 a day, batch 20, a 6.5 s
   interval) with server-governed behavior. The client ledger becomes a local
   courtesy cap that mirrors the per-install limit, and the batch size follows
   the tier (100).
3. Treat `X-ScanStash-Cache: stale` as `staleFallback`: show the value with
   its real age and write no `PriceCheckDay` and no `lastSuccessfulCheckAt`
   (see the ledger table in §6 and contract S09.03). Map
   `X-ScanStash-Unavailable` to an honest unavailable state.
4. Retire customer keys. Remove the Settings key field and
   `PriceVendorCredentials`, and delete any stored key from Keychain on
   upgrade. Rewrite the Settings, support and privacy copy that says a key
   is required.
5. Turn the JustTCG exact-price fallback on for everyone (`usesPriceFallback`
   is `false` today). The contract lists "existing exact-price fallbacks" as
   part of the JustTCG service. This raises upstream use, which the quota
   governor bounds.

### Build status — 2026-11-24

- **Proxy:** built in [`pricing-proxy/`](../../pricing-proxy/README.md). 35 Node tests pass against a stub
  upstream and an in-memory store, and the code type-checks. The Firestore store and App Check verification
  have not run: the Firestore emulator needs a Java runtime, and App Check needs launch-time registration.
  Batches of up to 100 items are split to the plan's batch size upstream.
- **App:** `JUSTTCG_PROXY_BASE_URL` (empty in every configuration until launch preparation) switches
  `JustTCGTransport` and `ProductPriceService` to the proxy. In that mode:
  - no customer key is read and the Settings key controls are hidden;
  - a saved key is deleted once at launch, and gap filling defaults on;
  - client limits mirror the proxy's per-install caps, with batches of 100;
  - a `stale` answer on the background lane is refused, so it never counts as a successful check;
  - delta cutoffs widen by `PricingProxy.maximumCachedQuoteAge`.

  With the setting empty, the legacy developer key path is unchanged.
- **App Check token (built 2026-11-24):** `PricingAppCheck` (`Services/PricingAppCheck.swift`) gets tokens
  from Apple's App Attest through the Firebase App Check REST API, without linking the Firebase SDK, so the app
  gains no package and no launch-time cost. First use attests a new key; renewals sign `SHA256(artifact ‖ challenge)`.
  Tokens are cached until 5 minutes before expiry, and concurrent callers share one exchange. A key the service
  rejects (400/403/404) is replaced. Outages keep the key and back off for 60 seconds. A proxy 401 clears the
  cached token. DEBUG builds can exchange a console-registered debug token from the scheme environment variable
  `PRICING_APP_CHECK_DEBUG_TOKEN`, which is never committed. The build settings `PRICING_APP_CHECK_APP_ID` and
  `PRICING_APP_CHECK_API_KEY` stay empty until launch preparation, and requests carry no token while they are
  empty. `PricingAppCheckTests` covers the flow against a fake service and attester; nothing has run against
  real Firebase or on a device. Still deferred: settings, support and privacy copy beyond the Settings footer.

### Verification (maps to S09.07, J06 and G07)

- **Proxy, Functions emulator:** tests for the path allow-list; rejection of
  a missing or bad App Check token; per-item batch reuse; a fresh hit never
  calling upstream; an expired entry refreshing; no-price negative caching;
  provider errors never overwriting a good entry; 50 simultaneous misses on
  one key producing one upstream call; each quota window exhausted; the
  background-lane cap; the per-install cap; a 429 followed by a stale serve;
  and `subscriptionActive = false` serving nothing.
- **App:** `URLProtocol`-stubbed transport tests for the headers, stale
  handling with no success evidence, unavailable mapping, and Keychain key
  removal on upgrade. Rerun `PricingTests`, `PriceRefreshLifecycleTests`,
  `QuoteCacheTests` and the per-game pricing suites.
- **Live (owner plan active):** a fresh install with no key on a physical
  device. History charts, graded and sealed prices, and refresh all work.
  Then force exhaustion with a temporarily lowered quota and confirm the app
  is honest about it. That is J06 and the G07 pricing evidence.

### Owner actions (blocking deployment, not coding)

| # | Decision or action | Recommendation |
| --- | --- | --- |
| 1 | Buy the JustTCG paid tier under the app's own account | Starter for launch: 10k a month, 1k a day, 50 a minute, batch 100. The tier is configuration, so upgrading to Professional is a config change once telemetry shows the need. |
| 2 | **Superseded 2026-12-22.** Upgrade the Firebase project to the Blaze (pay-as-you-go) plan and set a budget alert | Required for Functions and Secret Manager. It also lifts the Hosting bandwidth cap behind the 2026-11-23 HTTP 509 catalog/price-mirror outage. |
| 3 | **Superseded 2026-12-22.** Pick the Firestore region (irreversible) and the Functions region | `us-central1` for both, given a US-only audience and USD pricing. |
| 4 | Register the app for App Check (App Attest) in the Firebase console | Needs the Apple Team ID and bundle ID. Debug tokens for the simulator stay local and are never committed. |
| 5 | Approve the privacy-label change | A random install ID, used only for abuse throttling and kept 7 days. App Check attestation data. No account, no collection contents. |

**Timing (owner decision, 2026-11-24):** actions 1 and 2 are paid and happen
at launch preparation, not before. "Launch preparation" means before the final
candidate is tested, because G07 and J06 need live paid-plan evidence on that
build. Until then, the proxy and the app transport are built and verified at
no cost in the Firebase Emulator Suite, against a stubbed JustTCG upstream. A
developer's own free key may be used only for local prototyping, never for a
build that other people use. Actions 3–5 can be decided at any time. Spark
Hosting's bandwidth cap (the cause of the 2026-11-23 HTTP 509) is a separate
launch risk that the action-2 upgrade also resolves.

Coding the proxy and the app transport does not wait on these. They gate only
deployment and live verification.

**CardScanner · Pricing Infrastructure**
Status: Draft validated, three gates open, warming scope added · Date: 06 September 2026 · Repository reconciliation: 14 September 2026 · Verdict: Proceed after Gate A

This is a future, gated backend project—not a partially landed app slice. The
current implementation remains device-local and the three gates below must be
resolved before Firebase work starts. See [`documentation_audit.md`](documentation_audit.md)
for the repository-wide status map.

## Repository scope reconciliation — 2026-09-14

The “Phase 0” terminology used later in this document belongs to this future
shared-pricing-backend project: it means commercial, licensing, provider-data,
and cache-contract gates. It does not replace the active app Phase 0, which is
the frozen Collection Integrity retention experiment in
[`../experiments/collection-integrity-v1-retention-contract.md`](../experiments/collection-integrity-v1-retention-contract.md).
Collection storage remains on-device; the launch contract governs the commercial
pricing service and approved StoreKit offer. Do not create Firebase resources or
treat this plan as launch evidence until its own Gates A–C are resolved.

A server-side price and market-history cache so one CardScanner user's provider lookup can serve
the next, without moving card identity, the collection, or the portfolio ledger off the device.
Firebase Functions keep a defined coverage universe warm within the paid JustTCG plan's quota;
the phone reads prepopulated provider data instead of waiting for JustTCG on card-detail taps.

---

## 1. Verdict

The architecture is sound and I would build it. The boundary is: CardScanner owns card identity,
the backend owns provider access, bounded market-history caching, and quota-aware warming, and the
local ledger owns portfolio historical truth. That boundary is the right one and should be frozen
as written.

The backend's market history is provider evidence for the individual-card detail surface. It is
not portfolio history, does not become `PriceObservation` or `PriceCheckDay`, and must never alter
the locally derived portfolio ledger.

What does not survive validation is the draft's picture of the *current* system. Three of its
premises are contradicted by the code in this repository, and one of those is a commercial
blocker that has to be resolved before any Firebase resource is created. The engineering plan
below is largely the draft's; the sequencing changes because this backend
project's Phase 0 is a purchasing and licensing decision rather than the app's
contract-freezing Phase 0.

Everything the draft cites about JustTCG's published limits checks out. Everything it assumes
about CardScanner's pricing stack does not.

---

## 2. What validation changed

### Contradicted by the codebase

#### BLOCKER — There is no app-owned JustTCG credential to move, remove, or rotate

The draft's Phase 9 deletes a shipped API key and rotates it. That asset does not exist. Every
JustTCG request today is authenticated with a key **the user pasted into Settings themselves**,
held in their own Keychain.

> `Services/PriceVendorCredentials.swift` · `Views/ScannerSettingsView.swift`
> ```
> SecureField("API key", text: $vendorKeyEntry)  →  Keychain
> kSecAttrService = "com.tradingcardscanner.pricing"
> kSecAttrAccount = "justtcg.api-key"
> ```

This inverts the project's economics. The draft protects one precious app subscription shared by
all users. Today there is no app subscription at all — there are as many quotas as there are
users who bothered to get a key, and the app spends each user's own allowance on that user's own
cards.

#### BLOCKER — The current model is JustTCG's free tier, which forbids shipping to users

The app is built to free-tier numbers throughout, and its own Settings copy tells the user so.

> `Services/JustTCGTransport.swift`
> ```
> static let dailyHardLimit         = 95   // documented free tier is 100/day
> static let backgroundDailyCeiling = 75
> static let batchSize              = 20   // free tier batch size
> ```

JustTCG's commercial-use page is unambiguous about what the free tier is for: *"The free tier is
for personal, non-commercial use: prototyping, learning, side projects you aren't shipping to
users."* And: *"If you're putting a product in front of other people, you need a paid plan,
regardless of how few requests it makes."*

A shared server-side cache makes this decisive rather than arguable. The moment CardScanner
fetches a price under its own key and serves it to a second user, it is a product in front of
other people running on CardScanner's subscription. That is squarely permitted on a paid plan —
*"Cache responses server-side and store price points to power your app's features"* — and
squarely not permitted on free. **Buying a paid plan is a prerequisite, not a detail.**

#### SCOPE — JustTCG remains an opt-in quote fallback, but also supplies detail history

The draft never mentions TCGdex, TCGplayer, Cardmarket, or Scryfall. Those are where the great
majority of current prices actually come from. JustTCG remains the opt-in current-price fallback,
and that path is still off by default behind `usesPriceFallback = false`. Separately, the detail
screen may request JustTCG-backed market history for a catalog card when an exact provider mapping
exists, even if TCGdex or Scryfall supplied the current quote.

> `Models/PriceRecord.swift` · `PriceSource`
> ```
> case tcgplayer      // TCGdex → Pokémon, primary
> case scryfall       // Magic, primary
> case cardmarket     // euro fallback where TCGdex has no TCGplayer figure
> case justTCG        // "consulted only for cards the catalog cannot price"
> case importedCSV
> ```

So the shared cache serves the long tail — Japanese sets, promos, tokens, art cards — plus sealed
products and graded slabs, which also route through JustTCG, and the provider-history series used
by detail screens. That is a real and growing surface, and it is the expensive one per request.
The project's headline metric, "upstream amplification falls dramatically," must therefore be
reported separately for current quotes and history warming; do not let the cache's hit rate be
read as a statement about pricing overall.

#### DE-RISKS — Most of the backend already exists, working, on the client

This is the plan's best news and the draft understates it. The server is largely a port of
shipped, exercised code rather than a greenfield build.

| Draft concept | Already exists as | What transfers |
|---|---|---|
| Quota governor, 429 backoff, batching | `JustTCGTransport` | Tier ceilings, headroom reserve, serialized pacing, batch arithmetic |
| `provider_mappings` | `ProductIdentity` + `ProductIdentityStore` | Vendor card/variant IDs keyed per printing *and* finish; negative caching via `unmatchedAt`; `attemptVersion` is the draft's mappingVersion |
| Non-collection price cache | `QuoteCache` + `ReferenceQuote` | Cache semantics deliberately isolated from the ledger |
| `PriceResult` states | `PriceLookup` | The `price` / `unavailable(source)` split already refuses to collapse "no price" into nil |
| Provenance on a quote | `NormalizedPrice` | Carries `sourceVariantID`, `sourceUpdatedAt`, `fetchedAt` — two of the draft's three timestamps |

`ProductIdentity` also carries a hard-won lesson the server must inherit verbatim: its comments
record a bug where two subsystems shared one timestamp and 248 cards were locked out of identity
resolution permanently. **A field has exactly one writer.** Carry that rule into the Firestore
schema.

### Checked against the provider's own documentation

Every quantitative claim in the draft verified, with one exception.

| Draft claim | Result | Detail |
|---|---|---|
| Paid tiers may cache server-side and retain price points | Confirmed | Explicitly permitted, "to power your app's features" |
| Redistribution / substitute pricing API prohibited | Confirmed | Also prohibits sharing one key "across separate businesses or products" |
| Rate limits per tier | Confirmed | Starter 10k/mo · 1k/day · 50/min; Pro 50k · 5k · 100/min; Enterprise 500k · 50k · 500/min |
| Batch 100 on Starter/Pro, 200 on Enterprise | Confirmed | Free 20 · Starter/Pro 100 · Enterprise 200 |
| 429 → honor Retry-After, exponential backoff with jitter | Confirmed | "Start at ~1s and double up to a sensible cap (~30s)" |
| Batch lookup by variant ID | Confirmed | `variantId` is a valid per-item identifier |
| `variantId` is documented as *stable* | **Not found** | The cards reference does not describe stability at all |
| `/games.last_updated` undocumented → defer generation sync | Agreed | Keep deferred; TTL remains the correctness rule |

The unverified stability claim matters more than it looks. The draft treats mapping fingerprints
as defence in depth against a mapping someone corrects by hand. If provider variant UUIDs can
also churn on the provider's side, the fingerprint is the *primary* mechanism keeping a stale
cache entry from being served under a re-pointed identifier. Build it as load-bearing, and open a
question with JustTCG rather than assuming.

---

## 3. Gates before any code

Three decisions gate the project. None are engineering decisions, and all three are cheaper to
make now than after a Firestore database exists in the wrong region under the wrong licence.

### Gate A — Buy a JustTCG plan and decide the key model  *(blocking)*

Paid JustTCG is the selected launch provider as of 2026-11-10. The following tier
discussion is a planning estimate, not an owner-approved purchase or demonstrated
traffic budget. Operator-managed paid access without a customer key is required
by the launch contract. Published paid-tier terms were checked on 2026-11-10;
see the contract for storage/export limits and outstanding evidence.

Pick a tier and subscribe under CardScanner's own account. Starter's published 10,000/month, 1,000/day, 50/min and 100-card
batch limit may be sufficient for a small launch **only if** measured
cache-hit rates, history/graded/sealed demand, traffic bursts and safety
reserves support it. Professional's 50,000/month, 5,000/day, 100/min
may be necessary at higher demand; **no tier is pre-approved**. Select
and configure the purchased tier based on a representative multi-client
quota/load test rather than estimating capacity solely from user count.

Any temporary user-key compatibility is limited to migration/development. The
launch candidate must pass the supported pricing journeys without a user key;
retaining the Settings field or deferring Phase 9 cannot substitute for that
acceptance. Record the migration/removal behavior when implementing the selected
provider.

- **Cost owner:** a recurring monthly bill that scales with adoption, against today's zero.
- **Ceiling check:** at Professional, 5,000 upstream requests/day × 100 items = 500,000 variant
  refreshes/day, shared. Model this against projected installs before committing to a tier.
- **Do not proceed to Gate B until the subscription is active**; the whole cache design is
  unlicensed without it.

### Gate B — Firestore region, chosen once  *(irreversible)*

A Firestore database's location cannot be changed after creation. Choose deliberately against
expected user distribution, availability requirements and pricing, and place Cloud Functions in
the same region. For a primarily US audience a US multi-region or single region is likely right —
but write the reasoning down before clicking, because this is the one setup step with no undo.

### Gate C — Privacy surface and App Store disclosure  *(needs review)*

The draft's §51 correctly keeps collection contents off the server. It does not account for what
*is* newly collected. Anonymous Firebase Auth mints a durable installation identifier, and the
backend will hold that UID against a stream of card lookups — which is a behavioural profile of
what a person is scanning, even without a name attached.

- Update the App Store privacy nutrition label before the first build that calls the backend.
- Set a retention policy for request logs and per-UID counters — days, not forever — and write it
  into the plan rather than discovering it at review.
- Decide whether telemetry keyed by UID is needed at all, or whether aggregate counters suffice
  for the metrics in §9.

---

## 4. Architecture

Unchanged from the draft, with the provider layer drawn honestly: the backend fronts JustTCG
only, and the catalog providers keep their existing direct paths.

```
Camera → CardScanner identification            (unchanged)
        ↓
PhysicalCardIdentity + finish/printing         (unchanged)
        ↓
ValuationPolicy                                condition × market × currency
        ↓
PriceRepository                                ← the new seam
        ↓
   ┌────┴─────────────────────────────┐
   │                                  │
Catalog path                    RemotePriceRepository
TCGdex · Scryfall · Cardmarket   JustTCG quotes + detail history
direct for current quotes             │
                                       ↓
                         getMarketData() callable
                         Auth + App Check + validation + dedupe
                                       ↓
                         Mapping + cache read
                                       ↓
                  ┌──────────────┴────────────────┐
              Warm cache                    Missing / stale
          return immediately       enqueue warmer → quota governor
                                   → JustTCG → validate → write
                  ↓                            ↓
       PriceQuote / MarketHistorySeries   client receives cached/stale
       → local UI only                    data or bounded "warming" state
                                       ↓
                  Current quote may enter local PriceRecord/ledger
                  Provider history never enters portfolio evidence
```

### The migration rule, kept verbatim

The server may bypass its own cache. **The phone may never bypass the server.** A client-side
fallback to JustTCG would put the credential back in the app and forfeit the entire point of the
backend. Cache-bypass is the kill switch; client fallback is not.

### Scope note on the catalog path

Do not route TCGdex, Scryfall or TCGCSV-derived primary current-price
requests through this new JustTCG backend simply because the backend exists.
Those paths retain their current behavior at launch. This decision does
not settle their commercial rights or represent them as licensed. Routing
them through a new cache would introduce migration risk and would not
improve the provenance of an upstream TCGCSV feed. Routing them through Firebase would add latency and cost to the majority of lookups in
exchange for nothing, and would make the backend a hard dependency of the app's primary pricing
path.

Their identifiers may still be sent to the remote repository as mapping candidates for the
separate JustTCG detail-history path. That path is allowed to use a TCGdex/Scryfall catalog card
as input while leaving the catalog provider's current-price path unchanged.

---

## 5. Contracts

Freeze these provider-data contracts before writing the server. Each must be defined in terms of the identity types
CardScanner already has — a second identity system is the failure mode this section exists to
prevent.

### Reuse, do not reinvent

The canonical price key already exists and already has the right shape.
`PriceRecord.key(game:printingID:variantID:)` produces `game|printingID|variantID`, and its
comment states the rule the whole pricing layer is built on: a handle belongs to a printing *and*
a finish, because "one handle per card would reintroduce the finish-collapsing bug the pricing
layer exists to prevent."

The server's `normalizedPriceKey` is therefore that key, extended with valuation policy and a
schema version, then hashed:

```
normalizedPriceKey = SHA256(
    game | canonicalPrintingID | variantID | language
    | valuationCondition | market | currency
    | keySchemaVersion
)
```

Never key on names. Document, in the Phase 0 commit, exactly which existing CardScanner type
supplies `canonicalPrintingID` — and add a test that fails if a second source of printing
identity appears.

### The provider-data types

- **PhysicalCardIdentity** — game, canonical printing ID, finish, language. Condition is *not*
  part of it. The scanner does not determine that a card is Near Mint; the app assumes it.
- **ValuationPolicy** — condition, market, currency. v1 is Near Mint / US / USD, held explicitly
  so LP, graded, Japanese-market and multi-currency remain reachable later without touching
  identity.
- **PriceRequest** — request item ID, identity, policy, and optional history policy. Deliberately
  no `provider` field; provider selection is a backend concern.
- **PriceQuote** — amount, currency, and full provenance: `sourceUpdatedAt`, `providerFetchedAt`,
  `servedAt`, freshness, opaque observation ID. Keep all three timestamps separate; they answer
  three different questions and `NormalizedPrice` already keeps two of them apart correctly.
- **MarketHistoryRequest** — request item ID, exact physical identity, valuation policy, and the
  requested history horizon. It may carry a known provider variant ID, but the backend remains
  responsible for validating that mapping before serving data.
- **MarketHistorySeries** — provider-stamped `{timestamp, price}` points, source, currency,
  exact provider card/variant identifiers, coverage start/end, provider `lastUpdated`, cache
  `fetchedAt`, and freshness. A series is market evidence for detail UI, not a local ownership
  observation.
- **PriceResult** — `priced`, `noPrice`, `mappingUnavailable`, `temporarilyUnavailable`,
  `invalidRequest`; a priced result additionally carries `freshCache`, `freshlyRefreshed`, or
  `staleFallback`.
- **HistoryResult** — `available`, `warming`, `notCovered`, `mappingUnavailable`,
  `temporarilyUnavailable`; an available series additionally carries `freshCache`, `staleCache`,
  or `freshlyRefreshed`.

### The repository seam

Plural from day one — `marketData(for: [PriceRequest])`, never a singular variant. A scan passes
one request; a portfolio refresh passes hundreds; a detail screen may request one quote plus one
history series; chunking to the tier's batch limit happens inside `RemotePriceRepository` and is
invisible to everything above it.

The callable accepts an explicit history policy:

```
history: none | ifAvailable | required
historyDuration: 30d | 90d | 180d | 1y
```

The detail screen uses `ifAvailable`: a warm Firebase hit returns the series immediately, while a
miss enqueues warming and returns the current quote plus a bounded `warming` state. It must not
wait on a cold provider fetch merely to render the card detail surface. A background warmer may
request the canonical maximum horizon once and serve shorter ranges by local slicing.

Make the chunk size tier-configured rather than a constant. It is 20 on free, 100 on Starter and
Professional, 200 on Enterprise, and `JustTCGTransport.batchSize` is hardcoded to 20 today.

History requests are chunked separately from current-price refreshes when necessary. A batch is
bounded by both the provider's item limit and the serialized response-size limit; never put many
one-year series into a single Firestore document or callable response merely because the provider
allows the request.

---

## 6. Ledger safety rails

This is the section where a backend mistake becomes a portfolio mistake. The draft identified the
risk correctly; the codebase makes it precise, because the evidence model it must not corrupt
already exists and is already documented.

`PriceCheckDay` exists solely to record that the app *successfully* asked about one instrument on
one portfolio day. Its comment explains why it cannot be merged with a last-checked timestamp:

> `Models/PriceCheckDay.swift`
> "A field that records both success and failure cannot answer the question: a 3 PM failure would
> report as refreshed and simultaneously erase the proof of a good 9 AM check."

`PriceRecord` keeps the same split — `lastSuccessfulCheckAt` is separate from when the app last
asked. Coverage strings like "1,276 of 1,284 repriced today · 8 carried forward" are computed
from that evidence.

Provider history is a separate evidence class. A `MarketHistorySeries` may populate the card
detail chart and the Firebase cache, but it never creates a `PriceObservation`, `PriceCheckDay`,
`PortfolioDailyClose`, or portfolio movement. Historical points from before the user owned a card
must not retroactively change portfolio performance. A history-only cache hit therefore has no
row in the table below.

Therefore, mechanically:

| Result | Writes PriceCheckDay | Sets lastSuccessfulCheckAt | Updates displayed price |
|---|---|---|---|
| `priced · freshCache` | Yes | Yes | Yes |
| `priced · freshlyRefreshed` | Yes | Yes | Yes |
| `priced · staleFallback` | **No** | **No** | Keep existing value, show its real age |
| `noPrice` | Yes | Yes | Records a genuine absence |
| `temporarilyUnavailable` | No | No | Preserve previous value |
| `mappingUnavailable` | No | No | Preserve previous value |

A fresh cache hit is a successful check — the observation is current and the app verified it. A
stale fallback is not, and must never be allowed to look like one. That single row is the
difference between an honest coverage number and a portfolio that quietly claims to have been
repriced.

### The six rules, as acceptance criteria

- **R1** — A backend failure may make a price stale. It **may not** make CardScanner identify a
  different card.
- **R2** — A provider failure may preserve an old price. It **may not** replace a known price
  with zero or nil.
- **R3** — A stale fallback may preserve value. It **may not** masquerade as a successful fresh
  check.
- **R4** — A bad provider mapping may yield no new price. It **may not** silently cache a
  different card's price.
- **R5** — A quota failure may defer a refresh. It **may not** trigger uncontrolled provider
  fan-out.
- **R6** — A cache failure may force server-side bypass. It **may not** put the provider secret
  back in the app.
- **R7** — A provider history point may be served only for the exact validated provider card,
  variant, condition, market, currency, and mapping fingerprint requested.
- **R8** — A warming worker may spend only from the shared paid-plan budget. User demand, timer
  retries, and concurrent workers must not create independent upstream fan-out.

Each of these gets a named test in the matrix at §8. A rule with no test is a wish.

---

## 7. Server design

Adopted from the draft essentially unchanged — it is the strongest part of the document. Notes
below are corrections and tightenings only.

### Endpoint and limits

One callable, `getMarketData([PriceRequest])`, with `enforceAppCheck: true`. It authenticates,
verifies App Check, validates, deduplicates within the call, resolves mappings, reads current
quotes and optionally reads provider history, and returns warm results in the caller's original
request order. It may enqueue a missing or stale history series, but the detail surface does not
wait for a cold JustTCG fetch.

Scheduled warmer functions use the same repository and quota governor, but are not callable by the
phone. They select work from the warming queue, acquire refresh leases, batch exact provider
lookups, validate responses, and write the cache. A user tap can raise a card's priority without
creating a second provider request for the same key.

Cap unique requests per call at the tier's batch limit — 100 on Starter/Professional — so the
worst case of an all-miss quote call is one upstream batch. History responses have a stricter
configured item and serialized-size cap because one item may contain a long point series. Enforce
field lengths, enum validity, duplicate amplification, and response-size limits separately. All
limits live in configuration, not constants.

The client never reads Firestore. Security rules on the pricing collections deny client read and
write outright; the function reaches Firestore through the Admin SDK, which bypasses those rules
by design.

### Collections and versioning

Five collections plus a warming queue: `provider_mappings`, `price_cache`,
`market_history_cache`, `provider_control`, and `provider_budget`. `warming_queue` may be a
subcollection or task source if that gives stronger lease semantics; it is listed separately
because warming is now a first-class operation rather than an incidental cache miss. Resist
adding telemetry collections early; Firestore is not the analytics warehouse.

`price_cache` stores the current quote and its provenance. `market_history_cache` stores one
provider series per exact variant and market, with a canonical maximum duration and bounded point
payload. The callable slices that series for shorter UI ranges. Keep current quote freshness and
history freshness independent.

A cache entry is valid only if *both* version boundaries hold:

```
cache.mappingFingerprint      == current mapping fingerprint
cache.providerStrategyVersion == active strategy version
```

The first invalidates a corrected mapping immediately. The second makes a future provider
migration self-invalidating, so an old JustTCG observation can never masquerade as one produced
by a new pricing strategy. Given that provider variant ID stability is *not* documented, treat
the fingerprint as primary protection, not a backstop.

Carry over the one-writer discipline from `ProductIdentity`: every field in these documents has
exactly one writer, named in a comment. Two subsystems sharing one timestamp is how 248 cards
were once locked out of identity resolution permanently.

### TTL, history coverage, and negative caching

Positive TTL 60 minutes, negative TTL 15 minutes, both configurable. The asymmetry is right: a
new release can go from no price at 10:00 to a real price at 10:45, and a six-hour negative cache
would hide that all morning.

Provider history gets a separate positive TTL, initially 6–24 hours depending on the requested
horizon and provider update cadence. The history warmer should refresh the canonical series on a
schedule before that TTL expires, so a detail tap normally reads an already-populated series.
History coverage is explicit: `warm`, `partial`, `warming`, or `notCovered`. A cache miss is not
reported as an empty chart.

Cache one-year (or the provider's configured maximum) points per exact variant rather than one
document containing every variant of a card. If a future provider horizon exceeds the Firestore
document or callable response budget, split by time window; do not silently truncate the series.

Cache a genuine `noPrice`. Never negative-cache a provider error — that is
`temporarilyUnavailable`, which caches nothing and preserves whatever good value already exists.

JustTCG's own guidance puts price processing at roughly 6–7 hours per game, so 60 minutes is
conservative by design. Leave it conservative until telemetry justifies otherwise; the first hour
of caching captures nearly all of the benefit.

### Scheduled warming and coverage universe

The Firebase cache is warm by scheduled work, not only by demand. Cloud Scheduler invokes a
warmer coordinator at a bounded cadence. The coordinator selects exact card/variant keys from a
defined coverage universe, prioritizes them, and hands them to workers that share the global
quota governor and refresh leases.

The coverage universe is explicit and measurable:

- **Tier 1:** portfolio cards, recently viewed detail cards, and cards currently visible in a
  browse page. These must be warmed first because they are the strongest sub-second UX promise.
- **Tier 2:** popular sets, recently released cards, and cards with repeated detail demand.
- **Tier 3:** the remaining mapped provider catalog, only if the paid plan has enough headroom.

The scheduler must not claim that every random card is warm unless the capacity model proves that
the chosen paid tier can refresh every mapped variant at the selected cadence. A card that is not
covered returns `notCovered` or `warming`, never a fabricated empty history. A tap may promote a
key in the queue, but it does not synchronously bypass the server and call JustTCG.

Current-price refreshes and history refreshes are separate work classes. Current quotes can be
refreshed more frequently; daily provider history can be refreshed less often. Both reserve from
the same paid-plan budget, and history batches are size-limited by response payload as well as
provider item count.

The warmer's success criteria are coverage and age, not merely completed jobs:

```
warmCoverage = warm exact-variant keys / requested exact-variant keys
warmLag       = now - last successful history refresh
```

The callable remains a fast read path. On a warm cache hit it returns immediately. On a miss it
queues or reprioritizes warming and returns current/stale data plus a bounded history state; it
does not hold the card-detail screen open behind an upstream provider call.

### Refresh leases

Acquire the lease in a Firestore transaction; call the provider strictly outside it. Transaction
functions can re-run on contention, and a network call inside one can therefore fire more than
once.

Before a refreshed result may overwrite the cache, re-verify all four: lease owner is still this
refresh, mapping fingerprint is unchanged, the returned variant is the variant requested,
strategy version is unchanged. Any mismatch discards the result rather than writing it.

State the guarantee honestly in the code comment: **at most one active refresh owner under normal
operation, with best-effort suppression of duplicates.** Not exactly-once. A crash between a
successful provider call and the Firestore write will produce a second upstream request, and that
is acceptable.

Non-owners with a previous value get the stale-good quote or history series immediately. Non-owners
with no previous history get a short bounded queue acknowledgment and `warming`/`notCovered`, not
a second uncontrolled provider request. Never block scanner UX to shave seconds off freshness;
the scheduled warmer is what converts a future tap into a cache hit.

### Quota governor and circuit breaker

Budget state lives in Firestore, transactionally, because Cloud Functions 2nd gen runs many
requests per instance across many instances — an in-process counter is not a global quota.
Reserve before the call; roll minute, day and billing windows; reject when exhausted or when the
provider is blocked. Reserve separately visible portions of the budget for interactive mapping,
current-price refreshes, and history warming so a full-day warmer cannot consume the capacity
needed to serve a card-detail read or a user-requested price check.

Hold an internal ceiling below the provider's published limit — 80% is a sound default, so
Starter permits 40/min against a documented 50 — leaving headroom for retries, probes and timing
error. Port the tier table and headroom logic from `JustTCGTransport` rather than rewriting it.

Circuit states: `healthy`, `temporarilyBlocked`, `probing`. On 429, honor `Retry-After` and set
`blockedUntil`. On repeated 5xx or timeouts, open and serve stale-good. On expiry, permit a
single small probe. Capture `apiRequestsRemaining` from response metadata as advisory telemetry —
never as the quota system itself.

App Check is not rate limiting. Anonymous Auth supplies a per-installation actor for throttling;
the two are complementary. Start with configurable per-UID ceilings on calls per minute and on
requests that actually consume upstream quota, and tune from telemetry.

### Failing closed

If Firestore is unreachable inside a working function, do not start upstream work. Coordination
is what keeps quota bounded; without it, every instance would bypass every limit at once and
drain the subscription. Return `temporarilyUnavailable` for current-price requests and
`warming`/`notCovered` for history requests; let local values or the last cached series carry the
experience.

If the callable itself is down: scanning works, collection additions work, existing local prices
display with their real age, a previously cached detail series may still display locally, portfolio
refresh preserves values and generates no false success evidence, and a new history request shows
an honest unavailable/warming state. Card identification is never affected — that is R1.

---

## 8. Phases

Each phase advances only when its gate is met — not when a week has passed.

**Backend Phase 0 — Commercial gates and frozen backend contracts.**
Clear Gates A, B and C. Freeze the provider-data types. Document which existing type supplies the
canonical printing ID, define the history horizon, and define the warm coverage universe and
priority tiers.
*Gate:* Paid JustTCG subscription active. Region decided and written down. Privacy disclosure
drafted. The chosen plan can refresh the target coverage universe at the proposed cadence with
headroom. Existing scanner tests pass unchanged with the new types present.

**Phase 1 — Repository seam, no behaviour change.**
Wrap today's pricing path and the future detail-history request behind plural `PriceRepository`
methods. No Firebase. No warming or caching change. Nothing user-visible. The safest possible
first commit.
*Gate:* Price, scanner and portfolio behaviour byte-identical to today across the existing suite.

**Phase 2 — Firebase foundation.**
Project, Firestore in the chosen region, Functions 2nd gen, Cloud Scheduler/task source, Secret
Manager, anonymous Auth, App Check with App Attest, and a debug provider for simulator. No
production traffic and no scheduled production warming yet.
*Gate:* Emulator and deployed callable both work. Authenticated test client succeeds;
unauthenticated and bad-App-Check clients are rejected. iOS can read neither the secret nor the
pricing collections or warming controls.

**Phase 3 — Server proxy, no cache.**
Deliberately boring, and the most important phase in the plan. It answers two questions in
isolation: does moving the provider boundary to the server preserve current-price correctness,
and can it return an exact provider history series without contaminating the local ledger?
*Gate:* For a fixture set, old and new paths agree exactly on canonical printing, provider card
UUID, provider variant UUID, condition, printing, language, price, history points, currency, and
provider `lastUpdated`. The history-only path writes no portfolio evidence. Any disagreement
blocks Phase 4.

**Phase 4 — Read-through cache.**
60-minute current-quote TTL, 6–24-hour history TTL, 15-minute negative TTL, mapping fingerprint,
strategy version, exact-variant validation, and bounded `warming`/`notCovered` states.
*Gate:* A fresh hit never calls JustTCG. A stale entry does. A fingerprint mismatch never serves.
`noPrice` negative-caches correctly. A provider failure never overwrites a good price *(R2)*.
Warm history returns in one callable read, shorter ranges slice from the canonical series, and a
history cache hit never writes `PriceObservation` or `PriceCheckDay`.

**Phase 5 — Scheduled warming and coverage.**
Start with a bounded internal coverage universe, seed Tier 1 cards, and run the Cloud Scheduler
warmer against the paid-plan budget. Add browse-visible and recently viewed cards to the queue;
do not promise every catalog card until the capacity model proves it.
*Gate:* The target Tier 1 coverage is warm before its stated freshness deadline; scheduled work
cannot consume the interactive reserve; a card-detail tap on a warm key requires no JustTCG call;
an uncovered key returns an honest `warming`/`notCovered` state. The initial device-cold warm-read
target is p95 ≤ 1 second on representative networks and devices.

**Phase 6 — Duplicate suppression.**
Refresh leases, tested under 50 simultaneous misses on one key.
*Gate:* Normal case: one owner, one upstream batch, 49 suppressed. Rare duplicates after crash or
timeout are acceptable. An old refresh overwriting a newer mapping or result is never acceptable
*(R4/R8)*.

**Phase 7 — Abuse and quota controls.**
Per-UID throttling, global budgets, 429 backoff, circuit breaker, request-size enforcement,
provider headroom, and separate interactive/history-warming reserves. Simulate 429s, outages, and
exhausted daily and monthly budgets.
*Gate:* CardScanner cannot exceed the configured upstream ceiling merely because Cloud Functions
scaled horizontally *(R5/R8)*.

**Phase 8 — Internal shadow comparison.**
100% shadow on internal and TestFlight builds. Log discrepancies by identity, provider IDs,
price, history coverage, condition, printing, language and `lastUpdated`. The shadow result never
mutates the collection, provider-history cache, or portfolio.
*Gate:* Mapping mismatch rate essentially zero. Price disagreements and history-series
disagreements explained, not tolerated.

**Phase 9 — Sampled production rollout.**
5% → 20% → 50% → 100%, inspecting crash-free behaviour, cache hit rate, latency, price and
history coverage, warm lag, mapping mismatch rates, JustTCG consumption, stale fallback rate and
backend errors at each step.
*Gate:* Advance because the prior cohort is correct, never because time passed.

**Phase 10 — Retire the client credential.**
Adjusted from the draft, because the credential is the user's. Remove the Settings API-key field
and `PriceVendorCredentials`, remove direct client provider requests, and delete any stored user
keys from the Keychain on upgrade. There is no app key to rotate — but do confirm no build still
reads one.
*Gate:* All JustTCG traffic originates from the server. No shipped build contains a provider
request path. Users who had supplied their own key have it removed cleanly and are not left with
a dead settings toggle.

**Phase 11 — Optimize only from telemetry.**
If the target warm coverage and history age are achieved at acceptable cost, stop — build nothing
clever. Longer TTLs, better batching, broader catalog warming, Cloud Tasks, Redis, and
`updated_after` generation sync are each unlocked by a specific measurement, not by anticipation.
*Gate:* No speculative infrastructure ships without a metric that demanded it.

### Test matrix

Repeatable coverage required before production, grouped as the draft has it: identity and mapping
(including a mapping corrected mid-refresh), quote and history cache states (fresh, expired,
missing, negative, expired negative, stale-good, partial coverage, warming, not covered, schema
and strategy mismatch), concurrency (two and fifty simultaneous misses, lease expiry, owner crash,
late owner return), provider failure (timeout, 429, 500, malformed, wrong variant, missing
variant, partial batch), quota (each window exhausted, interactive reserve exhausted, warming
reserve exhausted, per-UID exhausted, circuit open, probe succeeds, probe fails), scheduler
coverage and age, and client behaviour (backend offline, timeout, local value present or absent,
scan, Price Check, portfolio refresh, detail history, relaunch).

Plus one named test per safety rail R1–R8. The ledger cases are the ones to write first, because
they are the ones whose failure is silent.

---

## 9. Measurement

The following numbers decide whether this was worth building and whether the warmer covers the
experience it promises.

- **Quote cache hit rate** and **history cache hit rate** — report them separately on the JustTCG
  path, so history coverage is not hidden by easy current-price hits.
- **Warm coverage** — warm exact-variant keys divided by requested exact-variant keys, reported by
  priority tier and catalog/game.
- **Warm lag** — age of the oldest and p95 history series in each priority tier.
- **Upstream amplification** — JustTCG requests over quote/history requests. This is the number
  the project exists to drive down.
- **Latency** — Firebase warm-read p50/p95, device-cold detail p50/p95, and upstream refresh
  separately. A single average hides the cold-miss problem.
- **Stale fallback rate** — a sustained rise means provider or backend health, not a
  cache-tuning problem.
- **Mapping mismatch rate** — should be indistinguishable from zero. Anything else is R4 failing.

Instrument from day one as structured counters, not verbose logs: quote/history requests, keys,
fresh/stale/missing/not-covered/warming hits, coverage tier, upstream batches and variants, 429s,
5xx, timeouts, mapping failures and mismatches, leases won and contended, scheduler queue age,
quota reserved and remaining, cache age, series point count, and result counts by status. Respect
the Gate C retention policy.

### Costs to track from the start

| Line | Today | After |
|---|---|---|
| JustTCG subscription | $0 — users' own free keys | Recurring, tier-dependent, scales with installs |
| Cloud Functions/Scheduler invocations | $0 | Callable reads plus scheduled warming and retries |
| Firestore reads/writes | $0 | Cache reads; history writes; queue, lease, and budget writes |
| History egress/storage | $0 | Scales with warmed variants, point count, and response size |
| Egress and Secret Manager | $0 | Small but non-zero |

Lease acquisition and budget reservation are transactional writes on hot documents. At
CardScanner's scale a Firestore coordinator is adequate — but watch write costs and contention on
`provider_budget` specifically, since every upstream request touches it. The history warmer adds
storage and egress even when it succeeds, so measure cost per warm variant rather than only cost
per user tap.

---

## 10. Not in this project

**Launch-first scope guard (2026-11-21):** no replacement of existing
TCGCSV/TCGdex/Scryfall production price paths, full JustTCG coverage audit,
speculative Scrydex subscription, automatic blending of TCGplayer and eBay
values, or work to remove the legacy pokemontcg.io publisher dependency in this
backend change. The Pokémon API shutdown is a separately scheduled
**February 15, 2027** replacement/validation target, ahead of the
**March 1, 2027** retirement. A bounded ~50-printing JustTCG contingency
spot-check for each of One Piece/Lorcana/Yu-Gi-Oh is optional before/soon
after launch and is not a JustTCG-primary migration gate.


Kept from the draft, and worth defending when the temptation arrives: Firebase-hosted user
collection/portfolio data, cloud accounts and signup UX, cross-device sync, a central portfolio ledger, a full
historical market warehouse beyond the configured provider horizon, artwork caching, Redis, Cloud
Tasks for interactive scans, generation logic and `updated_after` sync until measured necessary,
unbounded all-catalog warming, multi-provider blending, condition grading, graded-card pricing
beyond today's behaviour, and international market pricing.

Also explicitly out: routing TCGdex, Scryfall or Cardmarket through the backend. See §4.

The v1 system remains small — one callable, five bounded collections plus one queue source, one
provider adapter, one mapping resolver, one scheduled warmer, one cache coordinator, one quota governor,
one Swift repository. That smallness is what makes it a narrow infrastructure service rather than
a rebuild of CardScanner, and it is worth protecting.

---

## 11. Open questions

- **Is `variantId` stable across provider-side catalog revisions?** Ask JustTCG directly. The
  answer determines whether mapping fingerprints are primary protection or defence in depth.
- **Which tier?** Starter and Professional differ by 5× on daily quota and 2× on per-minute.
  Model against projected installs before committing, and confirm whether sealed and graded
  lookups share the same quota pool.
- **What is the warm universe?** Decide whether the sub-second promise covers only portfolio and
  recently browsed cards, prioritized popular cards, or every mapped variant in selected games.
- **What is the history cadence?** Confirm the canonical horizon and refresh age for each provider
  history series, and model the resulting request, Firestore, and egress cost before enabling
  broad warming.
- **What happens on a globally cold tap?** The default is `warming` plus local/stale fallback;
  decide whether a bounded server-side miss is allowed for selected priority tiers.
- **What happens to users on old builds** once the server path is live and their own key still
  works? Decide whether they are migrated, cut over, or left until they update.
- **Does the app still work for a user who never had a key?** Today the fallback is simply off
  for them. After the migration it is on for everyone at CardScanner's expense — which is a
  product improvement and a cost multiplier at the same time. Confirm that is intended.
- **Is `/games.last_updated` supported in production responses?** Only relevant at Phase 11, but
  worth asking in the same conversation as the first question.

---

*Validated against repository HEAD and JustTCG documentation, 06 September 2026.*
