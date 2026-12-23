# Privacy and support publication checks

**Status:** app copy reviewed against current source and Apple guidance on 2026-10-03; publication and owner/provider verification remain open.

**2026-12-22: pages ready to upload.** `bluehost-pages/privacy/index.html` and `bluehost-pages/support/index.html`
now match the app: Cloudflare pricing service, no Pokémon TCG API, the ScanStash name, purchases, and TCGplayer links.
[`privacy-policy.md`](privacy-policy.md) and [`support.md`](support.md) carry the same text. What is left is the
owner's: approve the text, upload it with the [walkthrough](bluehost-publication.md), set the effective date to the
upload date, then set both URLs in the production xcconfig. The release gate accepts the two canonical URLs.

When the pricing service goes live, revisit the App Privacy answers and the empty collected-data list in
`PrivacyInfo.xcprivacy`: the app will send a random installation ID, which the service holds in memory only.

**2026-11-25 release preparation.** The local privacy and support drafts now describe
the operator-funded pricing service, App Check, and installation rate limits.
The live privacy route still serves the website policy, and the support route
returns HTTP 404. The Release URL settings are still blank.

**Owner deferral — 2026-10-14:** privacy/support page publication, live-page
verification and app/App Store Connect URL configuration are deferred until
the owner resumes this step. Drafts, the upload package and walkthrough are
retained. This records scheduling, not completed publication or submission readiness.

**2026-10-13 Lorcana check:** `/privacy` returns HTTP 200, but its current text is
a website/waitlist policy that explicitly defers mobile-app practices. `/support`
returns HTTP 404. Neither result closes the app publication gate or justifies
setting the currently empty app URLs. The app-policy draft now describes bundled
Lorcana metadata, public TCGCSV feed requests and referenced artwork hosts. The
source/privacy review is recorded in the [Lorcana production checkpoint](../release/lorcana-production-acceptance.md).

**2026-10-14 follow-up:** the owner identified Bluehost. The
[publication walkthrough](bluehost-publication.md) records the prepared,
locally browser-checked HTML package and safe File Manager steps. The canonical
privacy draft now covers both the existing website/waitlist and the app; support
adds Lorcana scope and source credits. Both live-page limitations were rechecked
and remain open until owner upload and verification. No app URL was configured
prematurely, and no hosting login or email was sent.

The existing [privacy policy](privacy-policy.md) and [support page](support.md) are the canonical app-page drafts. The owner confirmed the public app name **Scanstash** and live contact **Info@scan-stash.com**. The app itself displays **ScanStash**, so the pages use that spelling. No website implementation was found in this iOS repository. The future website specification remains separate.

## Before publication and App Store submission

- Confirm the operator's public legal name and any contact details required in launch jurisdictions. Finalize the support email provider, its safeguards, and a routine retention period; replace the corresponding maintainer wording in the policy with the actual practice.
- Verify documented protections and request/log retention for TCGdex, Scryfall, TCGCSV, JustTCG, Cloudflare, Firebase App Check, catalog/artwork hosting, and support email infrastructure. Apple's guideline 5.1.1(i) requires equal or greater protection by recipients. The policy's commitment is not evidence that provider diligence is complete. Change integrations or disclosure if evidence does not support the commitment.
- Verify live hosting logs, cookies, analytics, contact forms, and any waitlist. The drafts cover app behavior and voluntary email support; add the actual website practices before deploying them on a site with additional collection.
- Use the name ScanStash in App Store metadata, matching the app and these pages.
- Publish the completed pages at public HTTPS `/privacy` and `/support` routes without login. Remove maintainer status notes and convert repository-relative links to website routes. Verify both pages and the email link on mobile, including an actual mailbox delivery check.
- Set `CARD_SCANNER_PRIVACY_URL` and `CARD_SCANNER_SUPPORT_URL` in [the production xcconfig](../../Config/PokemonCatalogProduction.xcconfig). The 2026-11-04 refinement removed empty target overrides from all five configurations so this file can supply the values. Both settings remain empty until publication is verified; `CardScannerExternalLinks` requires exactly `/privacy` and `/support`. Verify Settings → Privacy & Support opens both live pages in the built release candidate.
- Enter the same privacy and support URLs in App Store Connect. Reconcile App Privacy answers and the privacy manifest with provider retention, the submitted build, and any website practices; local-only storage alone does not establish that all network data is uncollected.

## Apple requirements checked

[App Review Guidelines 5.1.1(i)–(ii)](https://developer.apple.com/app-store/review/guidelines/#privacy) require an accessible in-app and metadata policy covering collection/use, third parties, retention/deletion, and withdrawal of consent. The revised copy addresses local data, permissions, photos, provider requests and authentication, voluntary support, exports, and the actual partial deletion behavior.

[App Store Connect's Support URL requirements](https://developer.apple.com/help/app-store-connect/reference/app-information/platform-version-information/) require a page with actual contact information for app issues, feedback, and enhancement requests. The revised support draft supplies the owner-confirmed email and practical help.

These source and documentation checks do not establish live-page availability, provider compliance, legal compliance in every launch jurisdiction, or App Review approval.
