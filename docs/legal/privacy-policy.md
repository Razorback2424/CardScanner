# ScanStash Privacy Policy

<!-- Maintainers: same text as bluehost-pages/privacy.html, the page to upload. Change both together. Not published yet; see README.md. -->

Effective date: December 22, 2026

This policy covers ScanStash 1.0, the trading-card scanning and collection app, and the website at scan-stash.com. For app privacy questions or requests, email [Info@scan-stash.com](mailto:Info@scan-stash.com). Website form and waitlist requests can be sent to [hello@scan-stash.com](mailto:hello@scan-stash.com). See also [ScanStash Support](support.md).

## Website forms and hosting

Joining the website waitlist provides your email address. Contact forms provide your name, email and message; direct email supplies whatever you include. We use these details for launch communications, answering questions and operating the site, without selling them or using them for third-party advertising.

FormSubmit handles website forms and forwards them to hello@scan-stash.com. Its published submission archive retains entries for 30 days; its own privacy practices also apply. Bluehost and hosting infrastructure may receive connection and security logs, including IP address, browser, requested page and time. The website has no advertising trackers, session replay or behavioral-advertising cookies. A later analytics integration would require an updated policy.

The website accepts no card-photo or collection uploads. FormSubmit's 30-day submission-archive period does not automatically delete copies forwarded to our email inbox. We retain waitlist and contact messages while needed to send requested launch updates, answer questions, and operate the site, subject to legal obligations. To leave the waitlist, stop receiving launch emails, or request deletion of a submission, email [hello@scan-stash.com](mailto:hello@scan-stash.com). The app's separate practices follow below.

## Information stored on your devices

ScanStash stores your collection, card identity decisions, activity history, inventory events, price records, and app settings on your device. Value History, price observations, reference quotes, check days, and custom artwork are device-local in version 1.0.

Camera images are processed on your device for card recognition, centering checks, and listing-photo preparation. ScanStash does not upload camera frames or selected card photos to its catalog or pricing providers for recognition. You can select photos through Apple's photo picker for centering, custom artwork, or listing-photo preparation. Saving prepared listing photos to your photo library requires permission. Photos you save or share remain in the location or service you choose; recipients then handle them under their own policies. Preparing listing photos does not automatically publish an eBay listing.

You can withdraw camera and photo-library permissions in iOS Settings under the app's permissions. This disables the affected feature. You can stop choosing photos or sharing exports at any time.

## Collection storage and device protection

ScanStash 1.0 stores collection records, card identity decisions, activity history, inventory events, price records, Value History, price observations, reference quotes, check days, settings, and custom artwork on your device. iCloud collection sync is not available in this release.

To support scheduled price refresh after the device has been unlocked once, the small local storage manifest and opaque store-identity sidecar are available to the app while the device is locked after first unlock. The manifest can contain a local store identifier, attachment and migration state, an opaque account fingerprint, and restoration-checkpoint metadata. The sidecar contains an opaque store-file identity token. This metadata can reveal to ScanStash that a local collection exists and its prior storage state while the device is locked; it does not contain card records or images. Collection database files continue to use their existing iOS Data Protection behavior.

## Catalog and pricing requests

To identify cards and retrieve catalog, artwork, or pricing information, ScanStash sends card, set, printing, product, and search identifiers to the providers used by the feature, including our own catalog service at `catalog.scan-stash.com` (hosted on Cloudflare), TCGdex, Scryfall, the TCGCSV market feed, and card-image hosts run by TCGplayer, Bandai, Ravensburger and other catalog sources. Automatic price refresh can make requests for cards in your collection. Providers and their hosting infrastructure receive the network information needed to serve requests, such as your IP address, request time, and requested resource; their retention practices govern any server logs. These requests support catalog and pricing features and are not used by ScanStash for advertising or cross-app tracking.

ScanStash uses our own pricing service, hosted on Cloudflare, for JustTCG lookups. The app sends card or product identifiers, a randomly generated installation ID, and a Firebase App Check token. App Check, a Google service, uses Apple App Attest to confirm that requests come from the app. The pricing service holds the installation ID in memory to limit how many requests one installation can make, and does not write it to storage. It sends the card or product lookup to JustTCG using our account and stores JustTCG's price responses for reuse; those responses contain no information about you. Cloudflare and Google receive connection information, such as your IP address, and handle it under their own terms.

You can limit background updates in iOS Background App Refresh settings. Manual lookups and catalog downloads can still occur while you use the app.

Third-party catalog, artwork and pricing services process requests under their own privacy and retention terms. ScanStash uses these services to provide card information and prices, not for advertising or cross-app tracking. We do not send your collection CSV or camera images with those catalog and pricing requests.

Lorcana discovery and reviewed ordinary-printing metadata are bundled from public source snapshots, including LorcanaJSON. Ordinary Lorcana pricing requests use TCGCSV's public product/finish feeds. Card artwork is retrieved from the public Ravensburger and TCGplayer image URLs referenced by the catalog; those hosts receive the connection information and public resource path needed to serve the image. The app does not send its allocated Lorcana printing UUIDs, collection exports or camera frames to these sources.

To keep card catalogs current, ScanStash downloads signed catalog files from `catalog.scan-stash.com`. They contain card and set information, not collection records, camera frames, account identifiers, or a user profile. Catalog diagnostics are local OS logging and performance measurements; ScanStash does not upload them as an analytics feed.

ScanStash 1.0 has no advertising tracking or analytics SDK. The app does not sell personal information.

## Purchases and marketplace links

Collector Tools is an optional in-app purchase. Apple processes the payment; we do not receive your payment details.

Links to TCGplayer open its website, which handles your visit under its own privacy policy. A link may identify ScanStash as the referrer, through TCGplayer's affiliate partner, so that we can earn a commission if you buy. The app shows a notice next to links that can earn a commission. The link does not include your name, email address or collection.

## Support information

If you email us, we receive your email address, message, and any attachments you choose to send. We use that information to respond to your request and investigate the issue. Email delivery and storage also involve the email service providers handling the conversation. Support is voluntary and does not require sending a collection export, API key, or photo. Ask us at [Info@scan-stash.com](mailto:Info@scan-stash.com) to access, correct, or delete support information you have supplied.

## Retention, deletion, and portability

On-device collection data remains until you delete it or remove the app's data. In Settings → Collection, Export CSV gives you a portable copy of collection records. CSV is not a full backup of custom artwork, settings, or all historical data.

Delete Collection removes card records and current ownership. Removal activity, inventory events, price records, and Value History remain on the device; this action does not erase all app data. To remove the app's local files, use iOS Delete App rather than Offload App. Copies you saved to Files, Photos, another service, or a device backup must be deleted separately using that service's controls. Device backup and restoration are separate from the app's unavailable iCloud collection sync.

We cannot remotely read or erase your device-local collection. Contact us for help with local deletion or to request deletion of support correspondence. Provider request logs are managed by those providers; deleting your collection does not delete their records. Stop using network features to stop new requests, and contact the relevant provider about previously retained data.

We retain support emails and attachments while needed to respond to a request or investigate an issue, and for applicable legal obligations. You may request access, correction, or deletion by contacting [Info@scan-stash.com](mailto:Info@scan-stash.com). If some correspondence must be retained for a legal obligation or unresolved dispute, we will explain that exception.

## Support

Email [Info@scan-stash.com](mailto:Info@scan-stash.com) for help with scanning, catalog, pricing, local storage, or privacy. See [ScanStash Support](support.md) for troubleshooting and what to include.

## Changes and contact

We may update this policy when the app's data practices change. The current policy will carry an updated effective date. Any future collection or use requiring permission will require that permission before it begins.
