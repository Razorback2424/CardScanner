# Card Scanner launch contract

**Status:** current release finish line — adopted 2026-11-09 at owner request.
**Pricing amendment:** 2026-11-09 — owner requires an appropriate commercial
pricing API for launch. **Provider selected 2026-11-10:** paid JustTCG; exact
tier, active subscription and operator-managed integration remain unverified.
**Launch-first pricing decision — 2026-11-21:** retain the current production
pricing-provider hierarchy while launch is prepared. Do not make a TCGCSV
replacement, broad JustTCG coverage migration, or a second pricing-vendor
subscription beyond the selected paid JustTCG plan a prelaunch prerequisite. App-funded paid JustTCG with a protected shared backend
cache and global quota controls remains mandatory. The unresolved third-party
pricing-rights risk is documented below; this decision is not proof of licensing
compliance or App Store approval.
**TCGCSV pricing posture — 2026-12-10:** L1 closed for v1.0, residual risk
accepted; affirmative TCGplayer permission is not a release prerequisite. See
[the decision](#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10).
**Owner-choice amendment — 2026-11-24:** adds the product bar below the
finish line, the [fallback log](fallback-log.md), finding intake and bounded
review rules (§6), a fallback-log condition on G06, and the Trade Analyzer
scope shipped after adoption (S05.06–S05.08, J13). All nine gates and their
existing pass conditions stay in force; nothing is relaxed.
**Source:** owner-supplied *Card Scanner Launch Contract — Scanstash 1.0 system
definitions and release acceptance* (prepared 2026-11-09, repository baseline
`df6d4c0`). This Markdown is the repository authority; the .docx is not
committed. **Release decision:** not ready — no gate has passed.

This contract defines the finish line and the work needed to demonstrate it. It
does not certify the current app. It replaces the archived
[go/no-go framework](../legacy/card-scanner-1.0-go-no-go-framework.md). Approved
product decisions stay in force, including the paid Collector Tools offer and
on-device storage. Validation against the repository is recorded in
[§9](#9-repository-validation--2026-11-09).

> Card Scanner is ready to launch when every supported customer journey works
> correctly in the distribution build, no known user-visible defect remains in
> that scope, and the required correctness, usability, recovery and device checks
> have evidence of passing. Unexpected inputs and unavailable dependencies must
> produce an understandable, safe outcome. They must never silently change what
> the user owns or imply a result that did not happen.

**The product bar.** Correctness is the floor, not the goal. Within the
declared scope, a collector should never leave Card Scanner for Collectr or
another app because ours was missing something, broken, slow or confusing for
the task at hand. The owner's everyday use and the external collector
sessions (§5) test this directly. Every time someone falls back to another app,
it is recorded in the [fallback log](fallback-log.md). §6 turns entries into
release work, and G06 (§8) requires the log to be closed and quiet. The bar is
high and finite: it covers the jobs the declared scope promises, not every
idea for a better app.

## 1. What bug free means

A bug is a departure from a defined customer promise: wrong information, lost or
duplicate work, a failing control, an unfinished workflow, misleading feedback,
unacceptable responsiveness, or layout/accessibility problems that prevent
ordinary use. A crash is only one kind.

Testing cannot establish freedom from every undiscovered bug. The enforceable
standard is **zero known defects in a frozen supported scope after deliberate
verification**, with safe behavior for unsupported or unavailable cases.

| Example | Required outcome |
| --- | --- |
| A card cannot be read reliably | Offer a correction or review path; never save a guessed identity. Ordinary supported cards still meet completion and friction targets. |
| A provider has no exact price | Keep the card owned, mark its value unavailable and explain the gap. A supported lookup broken by app code is still a defect. |
| An owned card appears at two prices | For the same exact holding and selected evidence, all owned-value surfaces agree. A different source, date, grade or market context is labeled. |
| Centering Done ignores the last edit | Release-blocking even without a crash and even if the math tests pass. |
| A button is clipped at large text | Release-blocking when it impedes the promised task; a spacing preference without a functional defect is a design improvement. |
| An unfinished research mode fails | Outside acceptance only if unreachable in the shipped binary, unadvertised and not affecting shared production code. |

Severity sets repair order; it never silently waives a known defect. Order: data
corruption, wrong identities, wrong ownership, false prices, payment errors and
privacy breaches; then broken tasks and recurring friction; then polish, which
still must close. Credible user reports and failed applicable acceptance tests
are investigation items even without a formal issue. An older-build report closes
only by verification on the candidate. Any deliberate exception is recorded as
**approved by Sean**, never relabeled as bug free.

## 2. Launch boundary

Five games: Pokémon, Magic, Yu-Gi-Oh!, One Piece and Lorcana. Do not silently drop
a promised game or paid tool to turn the status green. Support is declared per
capability and card family.

| Area | Boundary for this release |
| --- | --- |
| Free | Scanning, collection access and corrections, basic inventory import/export, single-card listing-photo output and Trade Analyzer (an in-memory two-sided trade comparison that never writes ownership) — all usable without Collector Tools. |
| Paid | Approved $9.99 US base-price non-consumable Collector Tools: batch listing photos and guided centering. Show the localized StoreKit price. No subscription or scan credits. |
| Pricing service | App-funded paid JustTCG supplies supported history, graded/sealed data and existing exact-price fallbacks with no customer key, through a globally quota-controlled shared cache. Keep current TCGdex/Scryfall/TCGCSV raw-price paths rather than making JustTCG the new primary price source before launch. Active tier, cache, coverage and distribution acceptance remain open. |
| Storage | On-device continuity required. Live iCloud sync deferred. Do not promise collection restoration after app deletion because a purchase can be restored. |
| Platforms | iOS/iPadOS 18.0+, iPhone and iPad. Phone portrait and all four iPad orientations tested as applicable; the archive must confirm the declarations. |
| Card support | Freeze game, language, era/set/product families, raw/graded/sealed capabilities, physical variants and acquisition routes. Record price and artwork coverage separately from identity/ownership coverage. |
| Offline | Saved holdings, cached identities, existing evidence and local editing stay usable. An unseen card or remote quote may need connectivity; the app says so and keeps recoverable work. |
| Excluded | New games, binder-page recognition, social features, automatic marketplace listing, professional grading, a new sync system or a major redesign. |

### Pricing service for launch (mandatory product and licensing prerequisite)

Card Scanner will utilize paid JustTCG at launch, selected by the owner on
2026-11-10. Selection does not certify an active subscription, coverage or
integration. The app operator funds and manages provider access. Customers must
not need a separate provider account, subscription or pasted API key to use the
pricing capabilities promised in the support manifest. This does not change the
approved Collector Tools entitlement or price.

**Current implementation gap:** JustTCG access is bring-your-own-key (BYOK).
`PriceVendorCredentials` stores the customer's key in Keychain,
`JustTCGTransport` rejects unauthenticated requests, and Settings says the key is
required for market history, graded listings and provider-backed sealed prices.
Saved prices and cached history remain available. This implementation does not
meet the launch access requirement. It is an open product, licensing and
integration prerequisite, not a newly observed runtime bug or an accepted launch
limitation.

Before G07 can pass:

- Implement a server-held JustTCG key **and** an authenticated shared price/history
  cache so identical permitted lookups are reused across users. Deduplicate
  concurrent requests, use plan-supported batches (up to 100 items on Starter
  or Professional), enforce **global** daily/monthly/per-minute budgets, reserve
  capacity for foreground actions, and limit per-client abuse. A shared key
  without these controls does not satisfy the launch requirement.
- During quotas, 429 responses, outages or temporary authentication errors,
  preserve last-known cached quotes/history with their real source dates **only
  while the paid JustTCG license remains active**. If the subscription has ended,
  do not continue serving stored JustTCG data; show an honest unavailable state
  instead. Never mark stale data as newly checked, turn unknown into zero,
  block ownership operations, or retry uncontrollably. Test simultaneous users, cache hits, cold misses, near-limit
  usage and quota exhaustion before distribution.
- Record the selected provider and active app-owned paid plan, recurring cost
  owner and expected launch traffic/quota budget. Confirm actual endpoint and
  exact game, printing/finish, raw/graded/sealed and history coverage in the
  support manifest; naming a provider does not establish coverage.
- Retain dated commercial-use terms and any required written authorization for
  end-user display, caching, history retention and permitted exports. JustTCG's
  [terms](https://justtcg.com/terms) and
  [commercial-use guidance](https://justtcg.com/docs/commercial-use), checked
  2026-11-21 (terms updated 2026-11-17), permit end-user display and server-side
  caching on an active paid subscription; standalone data redistribution is
  prohibited, and stored-data use rights end with the subscription. Review
  exports against those limits. A free-tier or customer-key workaround cannot
  close this gate.
- Integrate operator-managed access without exposing shared provider secrets in
  the shipped app. Validate a fresh distribution install with no customer key:
  supported charts, graded prices, sealed prices and refreshes work, while
  missing coverage, quota exhaustion, outages and expired credentials produce
  honest, recoverable outcomes. Settings, support and privacy copy match.

The [shared-pricing-cache plan](../plans/shared_pricing_cache_plan.md) is a gated
implementation proposal. Its Firebase architecture remains undecided; a shared
cache, global quota enforcement, commercially paid JustTCG, and no-customer-key
access are mandatory for launch regardless of the selected hosting stack.

### TCGCSV pricing posture for v1.0 — owner decision (2026-12-10)

**This is the authoritative current decision on TCGCSV-derived pricing.** It
reinstates the [2026-11-21 launch-first posture](#launch-first-existing-source-decision-and-acknowledged-risk-2026-11-21)
with the refinements below, and supersedes the 2026-12-09 disposition that
made gate L1 a public-release blocker. Gate table:
[commercial data-use gates](../plans/release_followups.md#commercial-data-use-release-gates).

**Decision.** ScanStash v1.0 keeps TCGCSV as an existing source of numeric
market prices and the product mappings tied to them. **L1 — Closed for v1.0 —
residual risk accepted.** Affirmative written permission from TCGplayer is not a
prerequisite for initial public release; stronger commercial licensing is a
post-launch scaling milestone. Do not replace working pricing infrastructure
solely because affirmative upstream authorization has not been obtained.

**What this is not.** A documented business-risk acceptance, not a legal
opinion. Do not describe TCGplayer-derived data as affirmatively licensed,
legally cleared or approved by TCGplayer. Do not record enforcement
probabilities, definitive conclusions about copyright protection, or claims
that the arrangement is immune from challenge.

**Rationale.** ScanStash consumes publicly available information through
TCGCSV, whose maintainer permits use of the service. TCGplayer's API agreement
governs its own licensees; ScanStash's downstream use does not by itself make
ScanStash a party to it. Numeric market prices and factual statistics have a
credible argument for limited copyright protection, although proprietary
estimates, creative compilations and particular collection or distribution
methods can raise other considerations. Absence of affirmative permission is
not an established prohibition of this use. App Review, upstream continuity and
rights-holder objections remain real residual risks. Requiring affirmative
permission first could delay launch indefinitely without a proportionate
benefit.

**TCGCSV usage evidence (for App Review questions).** TCGCSV's
[FAQ](https://tcgcsv.com/faq) permits fetching its cached JSON and asks for an
identifiable User-Agent ([review](../research/lorcana-pricing-review.md#provider-access-and-observation-scope)).
Its [usage guidelines](https://tcgcsv.com/docs) ask that user-facing apps not
request it directly but ingest into a separately stored source
([review](../audits/feature-completeness-review-2026-10-29.md)). The app now
reads prices only from ScanStash's own hosted feed
(`TCGCSVProductPriceSource.baseURL` accepts only ScanStash catalog hosts and
`isPermitted` rejects `tcgcsv.com`). Re-capture the dated pages when assembling
submission notes.

**Launch guardrails.**

| Guardrail | Requirement | Current state (2026-12-10 review) |
| --- | --- | --- |
| A. Pricing separate from artwork | TCGCSV is used for numeric prices and product identity. Prefer game catalog artwork and local captures over TCGplayer's image CDN where a straightforward substitute exists. Artwork rights stay under L5. | Direct TCGplayer CDN artwork remains for Yu-Gi-Oh! (no other image source in the catalog), finish-specific Pokémon printings (TCGdex images are per card, not per finish, so substituting would show the wrong treatment), 45 Lorcana printings and JustTCG/artwork fallbacks. No substitution is available without losing image quality or completeness; no migration is undertaken. Recorded in the [artwork design](../plans/offline-card-details-artwork.md#licensing-l5). |
| B. Provider independence | Keep the normalized price schema, provider abstractions, signed catalog mappings, hosted delivery, dated cached prices and graceful unavailable-provider handling. | Satisfied. Prices reach the app only through ScanStash's hosted feed, so withdrawing the feed from our host stops TCGCSV-derived pricing **without an app update**; holdings, identities and dated cached prices remain and missing prices show as unpriced ([R3](../plans/migration-remediation-ledger.md)). An empty `TCGCSV_PRICE_BASE_URL` disables it in a build. Replacing the upstream behind the hosted feed needs publisher work; whether the app also needs an update depends on whether the replacement fits the existing feed format, so no update-free migration is promised. |
| C. Branding and attribution | Independent app; no implied affiliation or endorsement; accurate source attribution; prices described as informational estimates; no misleading trademark use; internal provenance kept. | Prices are labeled by source and date (for example "TCGplayer via TCGCSV"). A one-line non-affiliation and informational-estimate notice was added to the Settings → About footer on 2026-12-10. App Store metadata drafts must follow the same rule (S17.05, G09). |
| D. Good-faith commercial posture | Ordinary market prices stay free; paid tiers charge for ScanStash's own features; no public bulk price export, pricing API or redistribution service; users' own collection exports keep working within data-use limits; marketplace referral links kept; affiliate tracking stays under its own activation gate; directly accepted terms (paid JustTCG, affiliate programs) are honored. | Consistent with the [monetization boundary](../plans/proactive-offline-caching.md#monetization-boundary-decision-2). These are risk-management measures, not a substitute for licensing permission. |

**Comparable-based and derived valuations.** Research and development of
ScanStash's own automated valuations from TCGCSV numeric market data may proceed
within this accepted-risk posture (comparable cards, finish and printing
premiums, raw-to-graded relationships, grader and grade adjustments, historical
observations, statistically supported estimates for thin markets). There is no
blanket prohibition merely because TCGplayer's API agreement restricts
derivative works for its licensees. Keep directly observed prices distinct from
calculated estimates, with source provenance, genuine observation timestamps and
rights to any additional inputs. **No valuation engine is authorized yet**;
methodology, validation and presentation will be decided separately. Not
permitted under this decision: foreign-currency conversion, manual
user-entered valuations, fabricated prices, unsupported grading premiums,
unverified comparable substitutions or new paid pricing providers.

**Reopen only on an objective trigger.** The question is closed for v1.0.
Reassess proportionately — without automatically replacing TCGCSV — only when:

1. **Commercial scale:** about 1,000 monthly active users, or sustained paid
   revenue that reasonably supports a commercial replacement provider. This is a
   review milestone, not a legal safe harbor.
2. **Platform objection:** App Review raises a specific objection under
   Guideline 5.2.1 or 5.2.2 about pricing data or third-party permissions.
3. **Operational continuity:** sustained TCGCSV outages, materially reduced
   coverage, persistent rate limiting or loss of upstream access.
4. **Rights-holder objection:** a takedown request, cease-and-desist or
   affiliate compliance notice from TCGplayer or another rights holder.
5. **Material change:** provider terms, directly accepted agreements or
   applicable law change in a way that affects this use.

Do not reopen the decision because another session encounters the same API
terms or the already documented absence of affirmative written permission.

### Launch-first existing-source decision and acknowledged risk (2026-11-21)

*Restored as current by the [2026-12-10 decision](#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10),
which refines it. Its trigger list below is replaced by that decision's
reopening triggers.*

**No speculative migration before release.** Preserve working TCGdex Pokémon
catalog/price paths, Scryfall Magic price paths, and TCGCSV-derived marketplace
price feeds and mappings for the supported games. Do not change authoritative
printing IDs, rebuild provider precedence, remove the hosted feed, or purchase
Scrydex merely to reduce hypothetical risk. Paid JustTCG grants rights only to
its own licensed data; it does **not** license upstream TCGCSV or TCGdex
marketplace-pricing fields.

**Unresolved rights are not cleared rights.** TCGCSV describes its feed as
TCGplayer-API-derived. [TCGplayer API Terms](https://help.tcgplayer.com/hc/en-us/articles/360061115874-TCGplayer-API-Terms-Conditions)
restrict obtaining API-derived content through third parties and combining
TCGplayer prices with other price data. Whether/how those provisions could be
enforced against ScanStash as a downstream user is unresolved. The owner has
chosen a **launch-first posture with that expressly acknowledged risk**, rather
than a blanket claim that the feed is licensed. [Apple Guideline 5.2.2](https://developer.apple.com/app-store/review/guidelines/)
also requires permission under third-party service terms; App Review rejection,
a complaint or a request to remove a source remains possible. Do not attach
unsupported probabilities, state that affiliate approval grants data rights, or
represent this risk decision as a legal clearance. Source attribution/links
lower confusion, not upstream-license uncertainty.

**Small prelaunch safeguards, no pricing redesign.** Label prices by actual
provider and observation date. Where comparing TCGplayer-derived market prices
and eBay results, show separately rather than blend them into one unsupported
figure. Preserve access to Scryfall-sourced card and price data without a
Collector Tools purchase. An independent paid photo/centering workflow is
different from charging to reveal Scryfall data. Check third-party artwork
rights separately from factual prices, and review exports for licensed-vendor
raw-data restrictions. Any fixes should be narrow and tested.

**A source stop does not erase holdings.** Prepare an operational ability to
disable TCGCSV-derived pricing without changing card identities, ownership,
history or catalogs. For One Piece, Lorcana and Yu-Gi-Oh, disabling the feed may
leave many prices unavailable. Existing verified product links need not
vanish solely because the price feed is disabled. Display honest stale/unpriced
states and preserve user data. A kill switch
alone is not a full replacement-price contingency. Run a bounded read-only
JustTCG spot check of about **50 representative difficult exact printings per
game** for those three games (special finishes/promos, high-value cards and
recent releases) before or shortly after launch. Record exact variant match,
live quote and omissions; this is **not a release gate** or authority to
replace current feeds. Expand to a migration audit only if a source is challenged,
fails or coverage becomes a material customer problem. Do not commit to a
second paid provider without measured need.

### Affiliate marketplace links: approvals and safe launch behavior (2026-11-21)

**Separate approvals from product functionality.** The owner reports an
accepted eBay Partner Network (EPN) account, while **TCGplayer's specific
affiliate program acceptance through Impact is pending**. An Impact network
account is not TCGplayer merchant acceptance. A further distinct gate applies
to eBay: EPN [requires prior written approval for promotion in mobile apps](https://partnernetwork.ebay.com/page/mobile-apps),
even for an already-approved EPN publisher. The form asks for an app-store
listing, integrated/testable app and disclosure approach; confirm whether
TestFlight is acceptable instead of assuming it is. Neither affiliate
acceptance nor mobile-app approval confers permission to ingest or redistribute
marketplace pricing data.

**Tracked links are conditional; ordinary links may still work.** Keep existing
exact-product TCGplayer links functioning **without affiliate tracking** until
the TCGplayer program actually accepts the app/channel and supplies an
approved Impact tracking/deep-link format. Never invent a tracking URL or
append unverified tracking parameters. Preserve the exact product/printing
and physical-variant guard in `TCGplayerLinkBuilder` when applying tracking.
Do not confuse affiliate approval with API usage rights.

**Build eBay discovery separately and conservatively.** EPN allows tracked
destination URLs to eBay search pages as well as verified listings. Add a
shared, thoroughly tested eBay search-link builder from reviewed public card
identity (game, name, set, number, finish/edition where useful). Label it
**"Search eBay"**, not "View this exact printing" or a claimed live
eBay price; search results can contain other printings/conditions, and no
new eBay pricing feed or API is implied. Keep it separate from existing
exact TCGplayer product links. Allow ordinary, untracked eBay searches
before mobile-app approval; enable EPN affiliate tracking only after separate
**written mobile-app promotional approval**, with official campaign/link
parameters and device-level click attribution verification. Avoid silent
redirects, auto-opening promotions, or republishing affiliate links inside
eBay listings/messages.

**Disclosure and activation.** Clearly disclose a potential commission
adjacent to marketplace links, visibly in the first viewport of applicable
mobile screens, not only on a legal page. See
[EPN's disclosure FAQ](https://partnernetwork.ebay.com/resources/affiliate-disclosure-faq)
and [TCGplayer Partner Guidelines](https://help.tcgplayer.com/hc/en-us/articles/31411199594391-TCGplayer-Partner-Guidelines).
Use config/feature-gated activation to choose untracked vs approved
affiliate destinations without releasing an incorrect tracking link. Never
include sensitive collection/user identifiers in EPN `customid` or Impact
tracking fields. Verify destinations and accessibility on devices and keep
affiliate ranking/commercial incentives separate from card valuation.

**Launch gate interpretation:** Affiliate acceptance is mandatory **before
claiming or enabling monetized tracked links**, not an automatic blocker
for shipping ScanStash with properly labeled **untracked** marketplace
destinations. If the owner specifically requires affiliate commissions on
day one, the respective acceptance and (for EPN) mobile-app written
permission become explicit launch dependencies; record that as a separate
business decision rather than silently broadening G07.

**Fixed Pokémon TCG API sunset work.** The legacy
[pokemontcg.io API ends March 1, 2027](https://docs.pokemontcg.io/).
Review and replace its remaining **secondary Pokémon catalog discovery and
artwork enrichment** use in the publisher, with completion and validation
targeted for **February 15, 2027**. The app stopped calling this API on
2026-12-22, so only the publisher work remains. Current Pokémon
`PokemonPriceAdapter` refresh already uses TCGdex and marketplace fallback,
so do not claim every Browse price automatically disappears on that date.
Preserve mappings and verified artwork coverage; this is scheduled work, not
a new launch blocker when launching before the shutdown.

The owner may revisit legal counsel or marketplace outreach if a credible
complaint arrives, material business traction changes the exposure or a
distribution reviewer requests documentation. Neither outreach nor a paid
legal consultation is an unconditional prelaunch gate. Respond promptly to
actual rights concerns; do not misrepresent permission to Apple.

### Support manifest (mandatory release artifact)

One row per game and capability, matching the installed app and App Store claims.
An empty or ambiguous mandatory cell is an unresolved scope gate.

**Declared from source, 2026-12-11 (`main` `30ce4500`).** Each cell states what
the Release configuration and source enable today. Sources: `Config/*Production.xcconfig`,
each game's runtime capabilities (`PokemonGameRuntime`, `MagicGameRuntime`,
`YuGiOhGameRuntime.capabilities(for:)`, `OnePieceCatalogBootstrap`,
`LorcanaDiscoveryCatalog.runtime`), the [catalog delivery reference](../catalog-delivery.md)
and the [artwork design](../plans/offline-card-details-artwork.md). Declared is
not verified: no cell has been checked on a frozen candidate (G01, G04).

| Capability | Pokémon | Magic | Yu-Gi-Oh! | One Piece | Lorcana |
| --- | --- | --- | --- | --- | --- |
| Card families and languages | English only. 38,264 browsable printings in the signed v2 catalog (revision 2). Promo coverage limits: [coverage audit](../audits/catalog-coverage-audit-2026-11-01.md) | English only. 108,463 printings in the signed v2 catalog (daily revisions) | English only. 46,962 printings in the signed v2 catalog (revision 4) | English only. About 900 printings in the signed v2 catalog (revision 1) | English only. 3,602 printings in the signed v2 catalog (revision 1); held printings are viewable but cannot be added ([rollout](../research/lorcana-normal-pricing-rollout.md)) |
| Scan / Browse / manual entry | Yes / Yes / Yes | Yes / Yes / Yes | Yes / Yes / Yes. Scan and add need a printing that can be told apart from its siblings | Yes / Yes / Yes | Yes / Yes / Yes |
| Save permitted | Yes | Yes | Yes | Yes (`ONE_PIECE_COLLECTION_WRITES = YES`, remote authority since #168) | Yes, for printings in the reviewed physical catalog |
| Raw / graded / sealed | Raw, graded, sealed | Raw, graded, sealed | Raw only | Raw and sealed | Raw and sealed |
| Price and history coverage | USD. TCGdex per card; the hosted TCGplayer-via-TCGCSV feed for the 301 reviewed revision 2 lanes ([L4](../plans/release_followups.md#commercial-data-use-release-gates) caps wider distribution); JustTCG for some special finishes, graded and sealed. On-device Value History; JustTCG history charts | USD from Scryfall (non-foil, foil, etched). JustTCG for graded, sealed and history charts. On-device Value History | USD from the hosted TCGplayer-via-TCGCSV feed (compact scope, revision 4). On-device Value History | USD from the hosted TCGplayer-via-TCGCSV feed (`one-piece/v2` scope). On-device Value History | USD from the hosted TCGplayer-via-TCGCSV feed for 1,616 reviewed printings (Normal and Cold Foil). On-device Value History |
| Artwork source | TCGdex; TCGplayer images for finish-specific printings; some pokemontcg.io / Scrydex (retire by 2027-02-15) | Scryfall | TCGplayer | Bandai | Ravensburger; TCGplayer for 45 printings; CardTrader for 1 |
| Offline behavior | Catalog on device (bundled signed seed plus installed revisions). Last saved prices show with their date. No proactive price or artwork download (all `OFFLINE_PREFETCH_*` off); artwork viewed before is shown from cache | Same; the offline Magic price table is off (L3) | Same | Same | Same |
| Visible limitations | Special finishes outside the reviewed lanes may be unpriced (for example Tinsel, some Ball patterns). A card with only a Cardmarket (EUR) quote is excluded from USD totals; USD-only valuation is an open requirement. Graded copies JustTCG does not track stay unpriced. No foreign-language cards | Graded, sealed and history need JustTCG. No foreign-language cards | No graded or sealed. No foreign-language cards | No graded. No foreign-language cards | No graded. Held printings cannot be added or priced. No foreign-language cards |

**Every game: JustTCG features depend on G07.** Graded and sealed prices and
JustTCG history charts work today only with a customer key in Settings. At
launch they run through the shared proxy (`JUSTTCG_PROXY_BASE_URL`, empty until
launch preparation); see [pricing service](#pricing-service-for-launch-mandatory-product-and-licensing-prerequisite).
Until that is live, the cells naming JustTCG describe the launch build, not the
current one.

The five-game finish line included activating the approved One Piece
production route; that was done in #168 (reduced device acceptance 2026-12-08), and
full device acceptance stays with the final candidate. The production price-feed URL **is** configured
(`TCGCSV_PRICE_BASE_URL` in `Config/PokemonCatalogProduction.xcconfig`); live
publication and provider responses remain separate evidence.

## 3. Systems and acceptance requirements

Responsibility boundaries within the existing code — no new architecture or file
moves. Each requirement has a stable ID so a defect, fix and verification point
to the same promise. All requirements start **NOT VERIFIED** for the next
candidate; the Status column records only failures already known.

| Repository area | Role |
| --- | --- |
| `TradingCardScanner/App` | Startup, dependencies, lifecycle integration, storage setup. |
| `TradingCardScanner/Views` | Navigation, screens, interaction state, presentation of authoritative domain results. |
| `TradingCardScanner/Models` | Holdings, physical identity, prices, activity, history, centering data. |
| `TradingCardScanner/Services` | Recognition, resolution, writes, pricing, replay, export, purchases, catalog delivery. |
| `TradingCardScanner/Games` | Shared adapter contracts and five game implementations. |
| Catalog seeds and snapshots | Versioned runtime data and reviewed mappings; stale data can break the product with unchanged Swift. |
| CatalogCore packages and publishers | `PokemonCatalogCore`, `MagicCatalogCore`, `OnePieceCatalogCore`, publisher tooling and scripts. |
| `Config` and Xcode project | Feature activation, endpoints, signing, entitlements, permissions, platforms, release variants. |
| Tests and `TestFixtures` | Automated checks and samples; selection, expected failures and excluded research must be explicit. |
| `docs`, `references`, `review` | Requirements and dated evidence; current code and verified runtime behavior resolve stale narrative. |

### S01 App startup and navigation

Get a new or returning user into usable screens with the correct services and
collection. Owns navigation and permission handoffs, not domain truth.
*Code:* `App/TradingCardScannerApp.swift`, `Views/ContentView.swift`,
`AppOpeningView.swift`, `CollectionStorageBootstrapView.swift`,
`ScannerSettingsView.swift`.

| ID | Requirement | Status |
| --- | --- | --- |
| S01.01 | Fresh install, empty collection and populated relaunch reach a usable app without an indefinite opening screen. | Not verified |
| S01.02 | Camera permission allowed, denied, restricted and later changed in Settings each give a clear next action. | Not verified |
| S01.03 | Tabs, Back, Done, keyboard and sheet dismissal preserve or discard work as visibly expected. | Not verified |
| S01.04 | Interruption and resume do not duplicate navigation, leave a dead overlay or publish a previous screen's result. | Not verified |

*Verification:* `AppOpeningTests`, `LaunchModelActorTests`; native install, navigation and interruption journeys.

### S02 Camera and OCR

Turn the live image into current printed evidence; keep guide, capture
coordinates and recognition region aligned.
*Code:* `Services/CardScanner.swift`, `ScanParser.swift`, `CameraCapabilities.swift`,
`CameraRotationTracker.swift`, `Views/CameraPreview.swift`, game recognition adapters.

| ID | Requirement | Status |
| --- | --- | --- |
| S02.01 | Preview becomes usable; focus/framing feedback is understandable; supported orientations stay correct. | Not verified |
| S02.02 | Glare, sleeves, blur, partial cards, multiple identifiers and OCR misses never authorize an unsupported identity. | Not verified |
| S02.03 | Leaving Scan, backgrounding, interrupted capture and media-service reset stop/restart appropriately without a restart loop. | Not verified |
| S02.04 | A sustained physical session meets the frozen responsiveness budget without progressive hangs, memory failure or unusable thermals. | Not verified — device hang investigation open ([plan](../plans/hang-inspection-plan.md)) |

*Verification:* `ScanParserTests`, `CameraRotationTests`, `CardLatchTests`; physical camera and sustained-use recordings.

### S03 Exact card and variant identity

Resolve the physical object the evidence supports: game, printing, finish,
treatment, language, edition and graded details.
*Code:* `Services/CardCatalog.swift`, `VariantResolver.swift`, `GradedLabelParser.swift`,
`ScannedGradedResolver.swift`, `Models/CardVariant.swift`, `ProductIdentity.swift`,
`Games/Core` and adapters.

| ID | Requirement | Status |
| --- | --- | --- |
| S03.01 | Only validated evidence or an explicit user choice establishes identity; appearance or an incomplete singleton catalog cannot manufacture certainty. | Not verified |
| S03.02 | Conflicting games, printings or editions stay unresolved; a rejected modern identifier cannot become an unrelated historical match. | Not verified |
| S03.03 | Finish Lock applies only to physically possible variants and is visible while active; an incompatible lock asks for the missing decision. | Not verified |
| S03.04 | Chosen printing, finish, treatment, language and slab details survive select-to-save without substitution. | Not verified |
| S03.05 | How identity and variant were resolved is preserved, distinguishing catalog decisions from user confirmation. | Not verified |

*Verification:* `VariantResolverTests`, `GradedLabelParserTests`, `ScannedGradedResolverTests`; game integration and physical-choice tests.

### S04 Game catalogs and content delivery

Supply compatible reviewed data and capabilities to all surfaces; activate new
catalog generations safely.
*Code:* `Games/Core/CardGameRuntime.swift`, game registries/coordinators,
`SignedCatalogReleaseStore.swift`, `SignedCatalogUpdateClient.swift`, catalog
packages, seeds, publishers, `Config`.

| ID | Requirement | Status |
| --- | --- | --- |
| S04.01 | The distribution build enables the exact games and acquisition capabilities in the support manifest. | Configured 2026-11-12: Release bundles signed One Piece production revision 2 with rollout `remote-authority` and writes `YES`; installed-device acceptance pending |
| S04.02 | Missing, corrupt, incompatible, stale or badly signed updates keep the last approved catalog or show an honest unavailable state. | Not verified |
| S04.03 | Activation makes recognition, Browse, printing choices and ownership admission agree; stale responses cannot authorize writes under an obsolete generation. | Not verified |
| S04.04 | Catalog changes never silently rewrite owned identities; any needed review is explicit. | Not verified |
| S04.05 | Coverage is checked independently of price availability; held/unreviewed objects cannot pose as ordinary supported printings. | Not verified |

*Verification:* game activation/integration tests, `SignedCatalogReleaseStoreTests`, catalog package tests; installed Release configuration and live-update/offline checks.

### S05 Scan session and recovery

Turn continuous recognition into intentional acquisitions with minimal
confirmation and persistent resolution of interrupted work.
*Code:* `Views/ScannerViewModel.swift`, `ScannerView.swift`, `ScanReviewSheet.swift`,
`ScanSessionOverlays.swift`, `Services/CardLatch.swift`, `ScanFeedback.swift`,
`UnresolvedScanStore.swift`.

| ID | Requirement | Status |
| --- | --- | --- |
| S05.01 | One continuously visible card adds once; two physical copies can be added deliberately; a glare gap is not a new copy. | Not verified |
| S05.02 | An unambiguous supported card takes the zero-tap path; a genuinely missing fact asks for the smallest useful choice. | Not verified |
| S05.03 | Added means the ownership write committed; a later pricing failure cannot become a retry that adds twice. | Not verified |
| S05.04 | Cancel, replacement card, new session, backgrounding and late responses cannot overwrite a newer choice or receipt. | Not verified |
| S05.05 | Needs Attention keeps intended work through interruptions and relaunch; successful retry retires the right item exactly once. | Not verified |
| S05.06 | Trade Analyzer: a trade draft never writes ownership, activity, history or portfolio. Each confirmed card lands once on the side selected at confirmation. Undo, removal, side moves and quantity changes affect exactly the intended line. | Not verified |
| S05.07 | Trade side totals use the exact eligible-quote rules of S09.01 and S09.05 plus each side's cash. A missing or still-checking price withholds the difference and the cash-to-balance action. Last-known quotes show their age. | Not verified |
| S05.08 | The trade draft survives tab switches, settings changes and brief backgrounding while the scanner model lives. Late quotes for removed or superseded lines never apply. Clear trade confirms before discarding a populated draft. | Not verified |

*Verification:* `ScannerViewModelTests`, `CardLatchTests`, `UnresolvedScanStoreTests`; mixed-stack and forced-interruption journeys; J13 for Trade Analyzer ([plan](../plans/trade-analyzer-plan.md)).

### S06 Browse, artwork and discovery

Find, inspect and add the intended card while identity, images and prices load
independently.
*Code:* `Services/BrowseCatalog.swift`, `ArtworkFallbacks.swift`,
`CatalogSetCompletion.swift`, `Models/BrowseCatalogModels.swift`,
`Views/BrowseView.swift`, `CatalogCardDetailView.swift`, `SealedBrowseViews.swift`.

| ID | Requirement | Status |
| --- | --- | --- |
| S06.01 | Search, filters, sort, pagination, counts and selected set/game compose consistently and never show another request's result. | Not verified |
| S06.02 | The selected printing and variant reach the add operation unchanged. | Not verified |
| S06.03 | Cached identity and permitted actions stay usable during slow/failed pricing; a price spinner cannot hold the card hostage. | Not verified |
| S06.04 | Artwork matches the card and recovers after temporary failure; persistently missing expected artwork stays open. | Not verified |
| S06.05 | Set completion uses an honest denominator and distinguishes unknown/partial coverage from complete. | Not verified |

*Verification:* `BrowseFeatureTests`, `BrowsePresentationTests`, `PokemonClassicCollectionArtworkTests`; cached/live/offline visual checks.

### S07 Collection ownership and activity

Additions, quantities, corrections, removals and Undo, with the activity and
inventory ledger explaining them.
*Code:* `Models/CollectedCard.swift`, `CollectionActivity.swift`, `InventoryEvent.swift`,
`Services/CollectionStore.swift`, `CollectionWriteSerializer.swift`,
`InventoryLedger.swift`, collection views.

| ID | Requirement | Status |
| --- | --- | --- |
| S07.01 | One intended operation changes exactly the intended holding and quantity; repeated taps and retries cannot create phantom copies. | Not verified |
| S07.02 | Distinct variants stay separate; a correction preserves total ownership and sibling holdings. | Not verified |
| S07.03 | Ownership, activity and ledger commit together or stay unchanged on failure. | Not verified |
| S07.04 | Undo reverses its specific operation; consecutive adds then Undo keep earlier copies; repeated Undo is harmless. | Not verified |
| S07.05 | A read, delayed refresh or completed request for a deleted item cannot mutate ownership or resurrect a holding. | Not verified |

*Verification:* `OwnershipLedgerCompletenessTests`, `OwnershipConcurrencyStressTests`, `CollectionActivityHistoryTests`, `RefreshStructuralWriteTests`; reopen reconciliation.

### S08 Storage continuity and migration

Find, open and preserve the right on-device collection through launch, upgrade,
migration and recovery.
*Code:* `Services/CollectionStorageBootstrap.swift`, `CollectionStoragePolicy.swift`,
`CollectionStoreManifestStore.swift`, `CollectionStoreDigest.swift`,
`BackgroundModelActor.swift`, migration services.

| ID | Requirement | Status |
| --- | --- | --- |
| S08.01 | Successful writes survive termination and relaunch; upgrades keep identities, quantities, activity and supported valuation evidence. | Not verified |
| S08.02 | A failed read or migration shows recovery, never a successful-looking empty replacement. | Not verified |
| S08.03 | Old background work cannot write to a new storage session or publish stale state after a generation change. | Not verified |
| S08.04 | No network or iCloud account is needed for the local collection; Settings accurately describes local storage and deletion. | Not verified |
| S08.05 | Failures are tested on a copied fixture store, never the owner's only collection; CSV is not called a full backup without proof. | Not verified |

*Verification:* `CollectionStoreContinuityTests`, `CollectionStorageBootstrapTests`, `CollectionStoragePolicyTests`, migration tests; physical upgrade and reopen checks.

### S09 Exact pricing and refresh

Choose eligible evidence for the exact physical object, preserve chronology and
currency, and report refresh results honestly.
*Code:* `Services/PriceQuoteService.swift`, `PriceStore.swift`, `OwnedCatalogPrice.swift`,
`PriceRefreshController.swift`, `PriceRefreshTargets.swift`, `QuoteCache.swift`,
`PriceProvider.swift`, vendor services and game price adapters.

| ID | Requirement | Status |
| --- | --- | --- |
| S09.01 | A quote cannot cross finish, edition, treatment, grade, item-kind or currency boundaries without a labeled non-authoritative context. | Not verified |
| S09.02 | Owned-value surfaces use the same selected holding evidence; legitimate market comparisons state context and date. | Not verified — physical Mega Gengar report not reproduced on a candidate |
| S09.03 | Fetching now does not make old source data current; unknown age stays unknown; failed checks do not renew the market date. | Not verified |
| S09.04 | Late, invalidated or cancelled responses cannot replace newer evidence or restore a deleted holding. | Not verified |
| S09.05 | No quote, mapping gap, stale quote, transport failure and identity review have distinct outcomes; unknown price is not zero. | Not verified |
| S09.06 | Manual refresh, cancellation, edits during refresh and independent provider failures end in accurate progress and recoverable state. | Not verified |
| S09.07 | An active, app-funded commercial pricing service supplies the promised history, graded and sealed capabilities without a customer provider account or API key; coverage, rights, quotas and safe failures meet §2. | Not verified — paid JustTCG selected 2026-11-10; current access is BYOK, active-tier and production integration evidence open |

*Verification:* `PricingTests`, `PriceRefreshLifecycleTests`, `QuoteCacheTests`, `RefreshStructuralWriteTests`, per-game pricing tests; commercial entitlement evidence, exact live-provider readback and a fresh distribution install without a customer key.

### S10 Portfolio and history

Explain the value of actual holdings, excluded coverage and change over time
from the ownership and price ledgers.
*Code:* `Services/PortfolioEngine.swift`, `PortfolioReplay.swift`,
`PortfolioHistoryEngine.swift`, `PortfolioClose.swift`, `PortfolioCalendar.swift`,
`Models/Money.swift`, portfolio and history views.

| ID | Requirement | Status |
| --- | --- | --- |
| S10.01 | Current value reconciles to eligible unit prices × actual quantities, with clear priced and unpriced coverage. | Not verified |
| S10.02 | Acquisitions and removals are not gains or losses; market changes reconcile to the displayed range. | Not verified |
| S10.03 | Foreign-currency evidence is supported or explicitly excluded; no implicit dollar conversion. | Not verified |
| S10.04 | Missing or inconsistent history suppresses unsupported results instead of a plausible zero or fabricated change. | Not verified |
| S10.05 | Reopen, day rollover, timezone changes and rapid range changes cannot alter economic facts or show a prior selection's result. | Not verified |

*Verification:* `PortfolioLedgerTests`, `PortfolioReconciliationTests`, `PortfolioReplayEngineTests`, `PortfolioHistoryEngineTests`; hand-calculated fixture reconciliation.

### S11 Import, export and portability

Move supported data between files and the app without identity loss, duplicate
replay or false completion.
*Code:* `Services/CollectionCSV.swift`, game import adapters, file-picker/export
actions and diagnostics export.

| ID | Requirement | Status |
| --- | --- | --- |
| S11.01 | Mixed-game export and reimport preserve every field claimed round-trippable, including raw/graded/sealed identity and quantities. | Not verified |
| S11.02 | Interrupted import resumes only uncommitted rows; importing again as extra copies is an explicit different action. | Not verified |
| S11.03 | Malformed rows, contradictory keys, unsupported currency text and identity conflicts have specific outcomes and correct totals. | Not verified |
| S11.04 | Cancellation stops at a durable boundary and reports completed vs remaining work; no false all-or-nothing promise. | Not verified |
| S11.05 | The destination receives a real readable file; picker cancellation or failure does not alter collection data. | Not verified — native picker save/cancel open ([hang plan](../plans/hang-inspection-plan.md)) |

*Verification:* `CSVImportResumeTests`, `ImportedItemKindTests`, `CollectionKeyTests`; native Files export/import and supported-field comparisons.

### S12 Guided centering

An understandable geometric estimate from reviewed boundaries, reliable editing,
deliberate confirmation and matching annotated output.
*Code:* `Models/CardCenteringMeasurement.swift`, `CardCenteringBoundaryEvidence.swift`,
`CardCenteringSpatialMeasurement.swift`, `Services/CardCenteringAnalyzer.swift`,
`CardCenteringExport.swift`, `CardCenteringView`/`Canvas`/`ReviewSheet`.

| ID | Requirement | Status |
| --- | --- | --- |
| S12.01 | A new photo, rotation or replacement invalidates obsolete analysis and confirmation; late analysis cannot overwrite current work. | Not verified |
| S12.02 | Physical edges and printed boundaries stay distinct; initial guides are useful; uncertainty visible; invalid geometry cannot look credible. | Not verified — four historical initial-guide misses reproduce |
| S12.03 | Drag, numeric edit, zoom, pan and Undo affect the intended geometry; Done commits the latest complete localized input exactly once. | Not verified |
| S12.04 | Guides, ratios and export refer to the same current photo and geometry; confirmation explicit; automatic reporting stays disabled. | Not verified |
| S12.05 | Meet the frozen production accuracy and interaction requirements; DEBUG reference research stays separate with a reasoned applicability decision; tolerances never loosened. | **Fail (automated)** — six acceptance methods fail ([ledger](../audits/centering-guided-repair.md#six-remaining-failures-focused-investigation--2026-11-09)). Five (supplied-layout probe, both foil Gengar gates, Prismatic right edge, assisted-reference latency) test the DEBUG-only print-reference route and are dispositioned outside Release scope ([reachability ruling](../audits/centering-guided-repair.md#release-reachability-disposition--2026-11-10); guards rechecked 2026-11-24). The sixth, untouched initial guides on four photos, is shipped behavior and stays open: it needs an algorithm fix or a visible owner exception |
| S12.06 | Real users complete capture/import, correction, confirmation and actual share/save; result described as an estimate, not grading. | Not verified |

*Verification:* `CenteringReviewTests`, `CenteringExportTests`, `CenteringSpatialMeasurementTests`, applicable corpus/invariant tests; physical workflow evidence.

### S13 Listing photo preparation

Correct full-resolution listing images and usable exports from front/back photos,
including paid batches.
*Code:* `Views/EbayListingPhotosView.swift`, `ListingPhotoInspectorView.swift`,
`Services/EbayQuadrantCropper.swift`, `EbayListingPhotoExport.swift`,
`ListingPhotoLibrarySaver.swift`.

| ID | Requirement | Status |
| --- | --- | --- |
| S13.01 | Pairing, orientation, corners, crop order and names match the selection and inspected preview. | Not verified |
| S13.02 | One front/back pair produces ten images; two cards produce twenty decodable images in the correct folders. | Not verified |
| S13.03 | Large photos, source replacement, reordering, cancellation and retry cannot mix cards or publish obsolete output. | Not verified |
| S13.04 | Purchase dismissal, pending approval and recoverable failure keep in-session work. Draft restoration after process death is **not** promised. | Not verified |
| S13.05 | Files/ZIP/Photos delivery is tested by opening the result; permission denial leaves an alternative; prior exports stay valid. | Not verified |

*Verification:* `EbayQuadrantCropperTests`, `CollectorToolsTests` archive extraction; full-resolution pixel/file inspection and native destination checks.

### S14 Purchases and paid access

Sell and restore the approved non-consumable while keeping free capabilities and
customer work available.
*Code:* `Services/CollectorToolsStore.swift`, `Views/CollectorToolsOfferView.swift`,
`ProView.swift`, guarded centering and photo workflows, `CollectorTools.storekit`.

| ID | Requirement | Status |
| --- | --- | --- |
| S14.01 | Localized price visible before purchase; lookup failure is recoverable and never revokes an existing entitlement. | Not verified |
| S14.02 | Verified purchase unlocks both tools; cancelled, pending, failed, unrelated, unverified or revoked transactions do not. | Not verified — isolated state-logic tests only |
| S14.03 | Restore and transaction updates work across relaunch/account conditions; duplicate or late deliveries trigger no preparation or sharing. | Not verified |
| S14.04 | Refund/revocation removes future paid access without deleting collections, source photos or prior exports. | Not verified |
| S14.05 | Single-card output stays free, including one-card Batch; paid flows validated in sandbox/TestFlight with `LOCAL_COLLECTOR_TOOLS` absent. | Not verified — `SKTestSession` test not run; no sandbox/TestFlight run |

*Verification:* `CollectorToolsTests`, local StoreKit tests; real configured-product sandbox and TestFlight purchase/restore/interruption checks.

### S15 Presentation, accessibility and polish

Every reachable screen and control is understandable, consistent and usable at
supported sizes and accessibility settings.
*Code:* views throughout, `AppGlass.swift`, `ContentWidth.swift`, feedback/Undo
overlays, artwork and finish presentation, `PrivacyAndSupportSettingsView.swift`.

| ID | Requirement | Status |
| --- | --- | --- |
| S15.01 | Each screen has correct content, loading, empty, partial, error/offline and recovery behavior where applicable. | Not verified |
| S15.02 | No clipped primary controls, unreadable prices, wrong thumbnails, overlapping feedback, unexplained disabled actions or placeholder copy. | Not verified |
| S15.03 | Largest accessibility text, light/dark, iPad layouts and orientation changes preserve task completion. | Not verified |
| S15.04 | VoiceOver identifies cards, prices, uncertainty, controls, selected values and destructive actions in useful order; state not conveyed only by color. | Not verified |
| S15.05 | Feedback is prompt and reports success only after it happens. Version/build and support are discoverable in normal settings. | **Fail (support link only)** — version and build are in Settings › About (since 2026-11-10; the 2026-11-24 validation note below was wrong). The support link still shows "not available in this build" until S17.03 URLs are set |

*Verification:* presentation/accessibility tests where available; screen-state screenshots; spoken VoiceOver checks; uncoached real-user completion.

### S16 Asynchronous work and dependency failure

Cross-cutting: stale requests, retries, cancellations and external failures must
not corrupt the current task.
*Code:* session/generation tokens, `CollectionWriteSerializer.swift`,
`StoreRevisionMonitor.swift`, bounded caches and circuit breakers, background
actors, network transports, view cancellation paths.

| ID | Requirement | Status |
| --- | --- | --- |
| S16.01 | Each long operation records owner, cancellation rule and success/failure state; every result is validated against current intent before applying. | Not verified |
| S16.02 | Slow network, timeout, offline, reconnect, rate limiting and malformed responses stay bounded and recoverable. | Not verified |
| S16.03 | Retry and repeated taps are safe; writes and side effects never repeat because a caller missed a completion. | Not verified |
| S16.04 | Backgrounding, foregrounding, changing card or leaving a screen cannot strand controls, lose committed work or replace newer state. | Not verified |
| S16.05 | Safe errors are insufficient if ordinary tasks routinely fail; measure completion separately from safe rejection. | Not verified |

*Verification:* concurrency, refresh, lifecycle and cancellation suites; fault injection; native interruption cases across critical journeys.

### S17 Distribution, support and release operations

The installed app is the verified app, with working content, purchases, support
and accurate claims.
*Code:* `TradingCardScanner.xcodeproj`, `Config`, `Info.plist`, entitlements,
`PrivacyInfo.xcprivacy`, catalog/feed publication, diagnostics/support surfaces,
release documentation.

| ID | Requirement | Status |
| --- | --- | --- |
| S17.01 | Record commit, local patch/hash, version/build, archive identity, configuration, catalog/feed revisions and test selection for the candidate. | Not verified — no candidate frozen |
| S17.02 | Install the actual TestFlight/distribution candidate, confirm features and endpoints, and verify no owner bypass or debug route certifies a production promise. | Not verified |
| S17.03 | Privacy/support URLs published, configured in the built app and opened from the installed UI; metadata and privacy declarations match behavior. | **Fail** — `CARD_SCANNER_PRIVACY_URL` and `CARD_SCANNER_SUPPORT_URL` empty (deliberately deferred launch prerequisite, not a code defect) |
| S17.04 | Non-consumable, agreements and submission details ready; production availability validated at release without treating sandbox as production. | Not verified |
| S17.05 | Document each provider/content dependency's rights status, source attribution, actual runtime behavior and outage plan. Any retained unresolved third-party pricing rights must remain disclosed as an owner-accepted release risk, **not** marked licensed or cleared; Apple 5.2.2 remains independently applicable. Diagnostics avoid unnecessary private material. | Not verified — TCGCSV-derived pricing recorded as owner-accepted residual risk ([2026-12-10](#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10)); source-rights compliance not certified |

*Verification:* archive/TestFlight install evidence; built-config inspection; live link/provider checks; purchase configuration; App Review completeness.

## 4. Critical customer journeys

Each passes from the first action through its durable or delivered result, in
the real distribution configuration. A component test does not close a journey.
Record exact results, counts and output. All start **NOT VERIFIED**.

| ID | Journey and required result | Status |
| --- | --- | --- |
| J01 | Fresh install → permissions → usable app; repeat with denial and return from Settings; free capabilities still reachable. | Not verified |
| J02 | Mixed stack → correct identities/choices → exact copy counts → Collection → terminate → reopen; compare to an independently prepared inventory. | Not verified |
| J03 | Ambiguous/unavailable scan → Needs Attention → interruption/relaunch → retry/choice → one correct addition. | Not verified |
| J04 | Browse/search → exact printing/finish → add two copies → Undo latest → reopen; one earlier copy remains. | Not verified |
| J05 | Correct identity/finish/quantity → all surfaces and activity update → portfolio reconciles → relaunch keeps it. | Not verified |
| J06 | Fresh install with no customer provider key → supported price-history charts, graded and sealed prices → owned card across Browse/detail/Collection/Portfolio → refresh with newer, older and failed evidence; amounts, dates, exclusions and total reconcile. | Not verified |
| J07 | Export mixed inventory → open the file → import into an isolated fixture → compare fields; interrupt/resume and replay without duplicates. | Not verified |
| J08 | Centering photo → correct guides → localized numeric edit → Done → confirm → actual output; final edit and delivered geometry agree. | Not verified |
| J09 | One free pair → ten images; two paid pairs → twenty files in a readable ZIP; check order, orientation, names and pixels. | Not verified |
| J10 | Paid offer → cancel/pending/failure → retry/success → relaunch/restore → refund/revocation; free access and in-session work stay correct. | Not verified |
| J11 | Network loss, slow responses and background/resume; each task finishes or recovers without forced restart or data cleanup. | Not verified |
| J12 | Upgrade a copy of an existing collection → verify holdings/history → sustained use → next-day reopen; support links, version/build and diagnostics available. | Not verified |
| J13 | Trade Analyzer at card-show pace: scan the received card → scan a give stack → remove returned cards, move one side, add cash → Review. Totals and verdict match hand-calculated exact comps, the collection is unchanged, and the draft survives a tab switch. | Not verified |

## 5. Environments and measurable outcomes

Risk-based coverage: every critical journey, each game adapter and each important
failure transition, using deliberate combinations rather than every permutation.

| Dimension | Required coverage |
| --- | --- |
| Devices and OS | Slow/older supported iPhone, current/common iPhone and iPad; minimum declared OS plus current shipping OS. Record gaps. |
| Data size | Empty, small and representative collections, including the ~1,500-card workload ([follow-ups](../plans/release_followups.md)); add the largest intended collection, CSV and photo batch to the manifest before execution. |
| Card differences | Every game; ordinary cards; difficult printings, promos, parallel finishes, language/edition ambiguity, slab labels, enabled sealed routes. |
| Network and content | Fresh/cached, offline, slow, timeout, rate limit, malformed data, missing image, unavailable exact price, catalog generation change. |
| Lifecycle and concurrency | Cold/repeat launch, upgrade, background/resume, force quit around writes, rapid repeats, cancellation, switching card/screen mid-work. |
| Accessibility and input | Normal and maximum text, VoiceOver, Reduce Motion, light/dark, iPad orientations, English and decimal-comma entry. |
| Purchases | None, owned, unavailable product, cancel, pending, interrupted, verified/unverified, restore, revoked, duplicate and late updates. |
| Commercial pricing access | Fresh install without a customer provider key; active operator plan, missing/expired operator credentials, exhausted quota and outage; supported history, graded and sealed coverage. |

### Recognition acceptance

Proposed verification workloads — **not measurements already achieved**.

- Freeze a labeled 500-card normal-use corpus before measuring the candidate, with
  at least 75 distinct physical identities per included game; repeated frames do
  not inflate it. Independently label expected printing, acceptable choices and
  physical finish; keep genuine ambiguities. Add a separate 100-case
  difficult/regression set including previously reported failures.
- Zero observed silent wrong identities, wrong variants, phantom additions or
  false save confirmations in either corpus.
- ≥ 95% correct autonomous completion, overall **and per game**, on the subset
  determinable without human input. Eligibility is frozen independently of
  algorithm success. Success means the correct identity is durably saved within
  the frozen time budget; a clear but unresolved eligible card counts against
  the rate.
- ≥ 99% correct end-to-end completion on the ordinary supported corpus with the
  intended minimal confirmation. Report first-pass completion, retries,
  no-results and review rates separately.
- Every non-completion has an understood, safe outcome; no known deterministic
  failure hides inside the allowance. A newly found supported family is added to
  coverage; hard cases are never removed after failure.

### Responsiveness and experience

Existing frozen tolerances (especially centering) stay unless an evidence-based
scope decision changes them. Proposed targets elsewhere, measured at the 95th
percentile on the slow supported device with the setup frozen first: tap
response ≤ 100 ms; cached search/navigation ≤ 500 ms at the representative
workload; repeat launch to usable content and warm camera entry ≤ 2 s. Network
work is measured separately: immediate progress, independent controls stay
usable, a recovery action by 10 s for an unresolved ordinary lookup. Large
imports and batches need accurate progress and cancel.

At least two 30-minute physical sessions covering scanning, browsing, edits and
paid tools (memory, thermals, latency). Five collectors complete the relevant
journeys without coaching, with a second session including reopen or next-day
return, on users and devices outside the developer's setup. Each collector also
notes any time they reach for another app during the trial, and those notes go
into the [fallback log](fallback-log.md). This defines an exercise; it does not
authorize contacting testers automatically.

## 6. Evidence and defect rules

| Status | Meaning |
| --- | --- |
| PASS | The specified check ran with retained evidence for the candidate (or a documented, valid unchanged component). Critical journeys still run on the final candidate. |
| FAIL | Observed behavior violates a requirement. Record expected/actual, reproduction, impact and source/build identity. |
| NOT VERIFIED | Not run, blocked, missing receipt, stale build, ambiguous attribution or incomplete device/provider evidence. Mandatory items here prevent launch. |
| OUTSIDE SCOPE | Deliberately unshipped and unpromised, with isolation and shared-code impact documented. Not a substitute for fixing an included capability. |

**Defect record:** requirement and journey IDs; affected game/card/device/build;
reproduction and expected result; user impact; screenshot/log/data comparison;
smallest safe repair; focused regression check; customer-path verification;
final disposition. Severity sets sequence; confidence says whether a finding is
confirmed. A source hypothesis or absent test is not a confirmed runtime bug.

**A fix is complete** only when the original failure no longer occurs, its data
effects are reconciled, the workflow passes and adjacent behavior stays correct.
A merged commit, isolated unit pass, screenshot of a screen opening or dismissed
error is not enough. Source fixes for import/identity defects do not repair
historical bad records; affected user data needs its own disposition.

**Evidence record:** build and source hash, command/selection, pass/fail/skip
counts, exclusions with reasons, environment, timestamps, catalog/feed revision
and location. Keep automated, inspected-UI, physical-device and
live-provider/purchase results distinct.

### Finding intake (amendment 2026-11-24)

Every finding is classified once, when it is recorded, whatever its source:
everyday use, a tester, a journey run or a review. There are three classes.

| Class | Test | Release effect |
| --- | --- | --- |
| **Defect** | Violates a requirement ID (S01–S17) or journey (J01–J13), confirmed by reproduction, a failing applicable test or a deterministic trace through current source. | Blocks G02 until fixed per the rules above. |
| **Fallback gap** | Someone used another app for a task inside the declared scope because ours was missing something, broken, slow or confusing. Recorded in the [fallback log](fallback-log.md) even when it is also a defect. | Blocks G06 until resolved. Resolution is a fix verified on a build, or a declared limitation **approved by Sean** that changes the claim and stays visible in the support manifest. |
| **Improvement** | Neither of the above: polish ideas, preferences, out-of-scope capabilities, or unconfirmed review hypotheses. | Goes to the next-release section of the fallback log. Does not block. Reclassify it if it is later confirmed as a defect or causes a fallback. |

Classification never lowers severity. A data, identity, ownership, price,
payment or privacy harm is a defect even if nobody has hit it yet in use. An
improvement isn't promoted just because a review found it again.

### Bounded review (amendment 2026-11-24)

From now on, reviews are scoped, not open-ended sweeps of the whole app. Each
review names the requirement IDs or the journey it covers. It traces that
workflow end to end and records either a pass with evidence or classified
findings. A requirement that has passed on the current candidate line is
reviewed again only when a file listed under its *Code* line, or the shared
service behind it, changes. The last full pass is the §8 final-candidate run,
not another review cycle. This keeps the defect bar unchanged and makes the
finding loop converge.

## 7. Starting point (2026-11-09)

Reconciled from source and retained records — not a fresh test run or a complete
bug census.

| Area | Position |
| --- | --- |
| Broad regression | 3,174 passed, 2 failed, 21 skipped across 3,197 cases; two long research classes not rerun wholesale; six centering gates unmet. Complete target uncertified ([progress](../../progress.md)). |
| Centering | Some failures concern default guide usefulness/accuracy, some DEBUG research. Disposition each against shipped behavior; neither six proven customer bugs nor all research. |
| Production vs local | One Piece production rollout is `remote-authority` with writes `YES` from 2026-11-12. The `ReleaseLocal` configuration defines `LOCAL_COLLECTOR_TOOLS` (with `LOCAL_ONLY_SIGNING`), which marks the user owned; `Release` does not. Both need real release-configuration acceptance. |
| Owned prices | Code and simulator evidence address owned-price selection and stale evidence but do not certify the physical Mega Gengar case or live coverage. Reproduce on the candidate. |
| Commercial pricing | JustTCG history, graded listings and provider-backed sealed prices currently require a customer's Settings key. Paid JustTCG was selected 2026-11-10; active plan, rights/exports review, quota/cost budget and no-key production integration remain open launch prerequisites (S09.07/G07). |
| Runtime and providers | Physical camera, omitted-artwork intake/enrichment, delayed-price Browse, sealed-add Undo, device performance and native export/purchase checks remain evidence work. |
| Privacy and support | URLs empty by deliberate deferral to final launch preparation; must be real, configured and usable before submission. |
| Documentation | The old framework's free/no-StoreKit body is archived; this contract is the single authority. |

## 8. Final release decision

Freeze the supported product, requirements, workloads, tolerances, corpus and
claims before final execution. All gates must pass — no readiness percentage and
no averaging a broken paid tool against unrelated passes.

| Gate | Pass condition | Status |
| --- | --- | --- |
| G01 Scope matches reality | Manifest, code, installed Release build and marketing agree; no undeclared production/local difference. | **Fail** — [support manifest](#support-manifest-mandatory-release-artifact) declared from source 2026-12-11 but not verified on a candidate; App Store metadata not yet written to match it; full One Piece and Pokémon device acceptance deferred to pre-release ([Stage 3 runbook](stage-3-acceptance.md)) |
| G02 No known customer defects | All confirmed user-visible violations closed; any owner exception is visible and changes the claim. | **Fail** — S12.05 (untouched initial guides), S15.05 (support link, waits on S17.03), S17.03 |
| G03 Integrity checks pass | Ownership, identity, durability, import replay, currency, chronology, arithmetic and output invariants pass with no unexplained failures. | Not verified |
| G04 Every critical journey passes | J01–J13 complete and reconcile on the actual candidate, including recovery and delivered output. | Not verified |
| G05 Recognition is useful and safe | Frozen corpora meet error, completion and friction criteria; no deterministic failure hidden in aggregates. | Not verified — corpus not assembled |
| G06 The experience is polished | Screen states, accessibility, layouts, responsiveness and sustained use pass; external users finish uncoached. The [fallback log](fallback-log.md) is closed: every in-scope entry is resolved, and 14 consecutive days of the owner's everyday use, together with the external collector sessions, produce no new in-scope entry. | Not verified — fallback log opened 2026-11-24; quiet window not started |
| G07 Paid and external services work | Configured product, restoration, paid JustTCG with protected shared cache/global quotas, catalog/feed activation and public links have candidate evidence. Pricing passes §2 and S09.07 without a customer provider account/key. Record the separate owner-accepted TCGCSV licensing uncertainty under S17.05 without labeling it licensed. | Not verified — shared-cache, quota and no-key integration evidence open. Owner TCGCSV risk acceptance recorded [2026-12-10](#tcgcsv-pricing-posture-for-v10--owner-decision-2026-12-10) (L1 closed for v1.0, residual risk accepted) |
| G08 The candidate is traceable | Automated checks, exclusions and device receipts reconcile to the tested source and distributed build; skips never pass as passes. | Not verified |
| G09 The submission is complete | Archive/signing, privacy metadata, screenshots, descriptions, links, review notes and in-app purchase submission complete and truthful. | Not verified |

**Work order:** reconcile scope and evidence; fix ownership/identity/valuation
trust defects; finish broken workflows; close interaction and polish defects;
then final device, purchase, provider and distribution acceptance. Smallest safe
fixes; add a regression test only where it guards a real failure mechanism.

For a failing test, decide whether it reflects production behavior, a wrong
expectation, the environment or isolated research, and repair or justify it with
evidence. Never delete, skip or weaken an applicable requirement to manufacture a
clean result. During repairs rerun affected invariants and journeys plus a
bounded whole-app smoke pass; on the final candidate run the complete mandatory
selection and all critical journeys.

After the freeze, a new finding blocks release when it violates an existing
requirement, exposes material data/payment/privacy harm or invalidates the
declared scope. New features and stylistic preferences go to the next release.
Once G01–G09 pass, submit.

**Scope growth and the freeze (amendment 2026-11-24).** Before the freeze, a
new capability enters this release only to close a logged fallback gap within
the declared jobs, and it arrives with its requirement and journey rows. After
the freeze, a fallback gap that needs a new capability is an owner decision.
Either build it, which reopens the affected requirements, journeys and the G06
quiet window, or record it as a declared limitation **approved by Sean**. It is
never silently deferred. A new blocking entry restarts the 14-day quiet window.
Landing a fix does not: the final-candidate run above re-verifies everything.

## 9. Repository validation — 2026-11-09

Every concrete reference in the contract was checked against the working tree.

| Check | Result |
| --- | --- |
| Requirement count | 86 requirements across S01–S17 (4+4+5×6+7+5+5+6+5×5), including the owner-directed commercial pricing amendment S09.07. The 2026-11-24 amendment adds S05.06–S05.08 (89 requirements) and J13. |
| Adoption source files (76) | All exist; additional commercial-pricing references are checked below. |
| Named test suites (36) | All exist in `TradingCardScannerTests`. |
| Platforms | `IPHONEOS_DEPLOYMENT_TARGET = 18.0`, `TARGETED_DEVICE_FAMILY = 1,2`; phone portrait only; four iPad orientations in `Info.plist`. |
| Broad rerun 3,174 / 2 / 21 and six centering gates | Match `progress.md` and the centering ledger. |
| One Piece enabled | `Config/OnePieceCatalogProduction.xcconfig`: rollout `remote-authority`, writes `YES` (2026-11-12). |
| Local purchase bypass | `LOCAL_COLLECTOR_TOOLS` is defined only in `ReleaseLocal`, alongside `LOCAL_ONLY_SIGNING`; `Release` does not define it. |
| Privacy/support URLs empty | Confirmed in `Config/PokemonCatalogProduction.xcconfig`. |
| Price-feed URL configured | Confirmed (`TCGCSV_PRICE_BASE_URL`). Three documents still describe it as empty and are stale on that point: [feature-completeness review](../audits/feature-completeness-review-2026-10-29.md), [catalog pricing cases](../audits/catalog-pricing-cases-2026-11-01.md) and a dated [documentation audit](../plans/documentation_audit.md) entry. |
| Current JustTCG access | `PriceVendorCredentials.swift`, `JustTCGTransport.swift` and `ScannerSettingsView.swift` confirm customer-key storage, missing-credential rejection and the history/graded/sealed requirement. This source check does not close S09.07 or G07. |
| Photo drafts not restored after process death | Matches [monetization plan](../plans/CARDSCANNER_LAUNCH_MONETIZATION.md). |
| ~1,500-card workload | Matches [release follow-ups](../plans/release_followups.md). |
| Old framework contradicts paid tools | Confirmed (body said "No StoreKit implementation exists"); archived. |
| S15.05 version/build discoverability | **Corrected 2026-11-24:** this validation missed the Settings › About section (`ScannerSettingsView.swift`, added 2026-11-10), which shows both values. Privacy & Support shows neither, but they are discoverable in normal settings. |

### Source references

| Ref | Repository location |
| --- | --- |
| S1 Product principles and scanner contract | [`README.md`](../../README.md) |
| S2 Runtime registration and capabilities | `TradingCardScanner/Games/Core/CardGameRuntime.swift` |
| S3 One Piece production configuration | `Config/OnePieceCatalogProduction.xcconfig` |
| S4 Production endpoints and public links | `Config/PokemonCatalogProduction.xcconfig`, `TradingCardScanner/Info.plist` |
| S5 Release follow-ups and Nov 9 regression | [`release_followups.md`](../plans/release_followups.md), [`progress.md`](../../progress.md) |
| S6 / S15 Centering evidence and acceptance | [`centering-guided-repair.md`](../audits/centering-guided-repair.md) |
| S7 Purchase and entitlement | `TradingCardScanner/Services/CollectorToolsStore.swift` |
| S8 Owned-price correctness | [`pricing_correctness_and_coverage.md`](../plans/pricing_correctness_and_coverage.md) |
| S9 Earlier release framework | [archived framework](../legacy/card-scanner-1.0-go-no-go-framework.md) |
| S10 Commercial offer and scope | [`CARDSCANNER_LAUNCH_MONETIZATION.md`](../plans/CARDSCANNER_LAUNCH_MONETIZATION.md) |
| S11 Local storage boundary | `TradingCardScanner/Services/CollectionStorageBootstrap.swift` |
| S12 Ownership transactions | `TradingCardScanner/Services/CollectionStore.swift`, `CollectionWriteSerializer.swift` |
| S13 CSV import/export | `TradingCardScanner/Services/CollectionCSV.swift` |
| S14 Portfolio replay and accounting | `TradingCardScanner/Services/PortfolioReplay.swift`, `PortfolioEngine.swift` |
| S16 Platform, build and compilation | `TradingCardScanner.xcodeproj/project.pbxproj` |
| S17 Orientation, permissions, runtime keys | `TradingCardScanner/Info.plist` |
| S18 Commercial pricing access and proposal | `TradingCardScanner/Services/PriceVendorCredentials.swift`, `JustTCGTransport.swift`, `TradingCardScanner/Views/ScannerSettingsView.swift`; [shared-pricing-cache plan](../plans/shared_pricing_cache_plan.md) |
| A1–A3 | Apple App Review Guidelines; StoreKit testing environments; configuring in-app purchases for review. |
