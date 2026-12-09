# Offline catalog production handoff

**Historical publication inputs** · December 7, 2026 (Yu-Gi-Oh! revision 4
added December 9). Yu-Gi-Oh! revision 3,
One Piece v1 revision 9 and Lorcana revision 1 are live. The One Piece Firebase
backup and [strict readiness run](https://github.com/Razorback2424/CardScanner/actions/runs/47938217819)
are complete. Lorcana publication used asset `847051842` and pointer SHA-256
`2a415dfc71bd3b6135986c4ece1a06f8643db900936b939eadad708036cf5572`.
Both Lorcana hosts passed readback and the GitHub write freeze was lifted.
The separate Lorcana activation merged in
[#151](https://github.com/Razorback2424/CardScanner/pull/151).
See the [completion plan](offline-catalog-delivery-completion.md) for the
remaining rollout work.

The following commands and identifiers record the reviewed inputs and original
procedure for these releases.

## Batched signing

[`scripts/sign-and-pack.sh`](../../scripts/sign-and-pack.sh) runs the
Yu-Gi-Oh! revision 3 and Lorcana revision 1 commands below in one pass:

- It works from a detached worktree of `origin/main`, so it never uses the
  caller's own checkout or its uncommitted changes.
- It adds one check the commands below lack: Yu-Gi-Oh! parity between
  `catalog.json` and the unsigned tree.
- It stops at the first failed check, before anything is signed.
- It prints each pointer SHA-256 and ZIP SHA-256 and uploads nothing.

## Yu-Gi-Oh! revision 3

The unsigned fix-forward tree restores the 149 provider quotes lost when
revision 2 changed their evidence kind to listing-only. It preserves the
original amounts, capture timestamps, source hashes and source types. The
sole missing revision 1 quote is the approved exception for Unlimited Inaba
White Rabbit (`LOD-EN065`). Every quote in revision 3 appeared in revision 1.
Revision 3 preserves all revision 2 printing identities.

Set `YGO_PRODUCTION_KEY_RAW` locally to the path of the existing 32-byte Ed25519
private key for `yugioh-production-2026-12-06-01`. The raw key stays on the
owner's Mac outside the checkout and the candidate directory. The signer
derives the public key and requires it to match the checked-in pin.

```bash
set -euo pipefail
umask 077
: "${YGO_PRODUCTION_KEY_RAW:?Set this to the existing raw private-key path}"
review=/Volumes/T7/CodexBuild/ScanStash-offline-handover-20261207/yugioh-revision-3-draft
parent=/Volumes/T7/CodexBuild/YuGiOh-v2-rev2-rehearsal
work=$(mktemp -d "$review/production.XXXXXXXX")
pointer=b7ea2632c4e24ca752fba64a96e9a6fae9f0bf8fbe8e741310ef03bf8b343a17
parent_manifest=1397e0dcc2d9a3200c4950f69bbb147b09e23fd5fed264d15982ff08e82874a8
printf '%s  %s\n' \
  ea31407618783a4a3edd0486baf6c72652740ace38a4c45f06c2e4fabb233f37 "$review/unsigned/manifest.json" \
  cc42abecc9b2e14bb0714c4181dbcafc48d43bb90428a37b1d71ac8d99c48ab7 "$review/catalog.json" \
  5e57fcc0df7d9011c6c1934b7fbb2ef53313f4fcdd2324906cef9d43353dc5c4 "$parent/trusted-v1-seed.json" \
  "$pointer" "$parent/site/yugioh/v2/current.json" \
  "$parent_manifest" "$parent/site/yugioh/v2/manifests/$parent_manifest.json" | shasum -a 256 -c
for host in catalog.scan-stash.com catalog-staging.scan-stash.com; do
  curl -fsS "https://$host/yugioh/v2/current.json" -o "$work/$host-current.json"
  cmp "$work/$host-current.json" "$parent/site/yugioh/v2/current.json"
done
cp -R "$parent/site" "$work/site"
cp -R "$review/unsigned/yugioh/v2/shards/." "$work/site/yugioh/v2/shards/"
bash scripts/build_yugioh_publisher.sh "$work/catalog-publisher"
python3 scripts/publish_catalog.py yugioh keys "$work/public-keys.json"
"$work/catalog-publisher" sign-v2 --expected-game yugioh --require-production-key true \
  --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
  --bundle "$parent/trusted-v1-seed.json" --bundled-anchor "$parent_manifest" \
  --key-id yugioh-production-2026-12-06-01 --private-key-file "$YGO_PRODUCTION_KEY_RAW" \
  --site-root "$work/site"
cmp "$work/site/yugioh/v2/previous.json" "$parent/site/yugioh/v2/current.json"
python3 scripts/publish_catalog.py yugioh verify --site "$work/site" --expected-revision 3 \
  --publisher "$work/catalog-publisher"
python3 scripts/r2_catalog_publish.py --site "$work/site" \
  --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace yugioh/v2 \
  --revision 3 --previous-revision 2 --previous-pointer "$work/site/yugioh/v2/previous.json"
python3 scripts/publish_catalog.py yugioh pack "$work/site" "$work/catalog-publish-metadata.json" \
  "$work/yugioh-v2-candidate.zip"
shasum -a 256 "$work/site/yugioh/v2/current.json" "$work/yugioh-v2-candidate.zip"
```

Upload the ZIP as an asset on a GitHub draft release and use
[Catalog v2 publication](../../.github/workflows/catalog-publication.yml)
with `game=yugioh`, `operation=dry-run` and the asset ID. The separate
publish dispatch requires the successful `approved_run_id` and matching
`approved_pointer_sha256`. After both hosts serve the verified revision 3,
refresh #142 with `$review/catalog.json` and the exact signed hosted
manifest, then run its seed, transition and Release checks.

## Yu-Gi-Oh! revision 4

Revision 4 carries the compact price scope (N3, #195) in the metadata shard.
[`sign-and-pack.sh yugioh-revision-4`](../../scripts/sign-and-pack.sh)
(#206) rebuilds it from the bundled revision 3 input and requires the reviewed
unsigned manifest `641e1bd46944efb8c88c12f0370c7f140d251b701d3516437d9d98c5bf500b23`.

**Keyless preflight, 2026-12-09** (`main` `6d58121a`): input hashes,
parity (689 → 689 sets, 48,059 → 48,059 printings),
`catalog_release_preflight.py --game yugioh-v2` (total 55.9% of cap) and the
revision 3 predecessor on both hosts all passed.

**Signed by the owner, 2026-12-09.** Signed tree in
`yugioh-revision-4-price-scope/production.gJ2YiY4Y`. Independent checks: the
signature verifies against both anchors, every held printing resolves, and
`previous.json` is the revision 3 pointer. Against revision 3 the tree adds
only the manifest and one shard.

| Output | Value |
| --- | --- |
| Signed pointer `yugioh/v2/current.json` | `48532b6ff886f9e3d49105df91e8f42e1839d9f87d109426b912b7e02572d0b1` |
| Signed manifest | `4377fdd0e3161a2756e65c579852339973ab5fd565ccdef46a5a3ae6d47a7855` |
| New metadata shard (1,401,557 bytes) | `8d53befd263058e129c28a4bc86fe29b4a9961ed9ac3b0467ae9d57b764d441a` |
| `catalog-publish-metadata.json` | `029af1c728e5741b4688d2181192afb11bfd630b2cfd4fd75d2fff52b509a420` |
| `yugioh-v2-candidate.zip` (5,109,186 bytes, asset 857255936) | `7cb980670098227170a7fe80f76b1e6808ad31b53a3311dcf164acc3064cd6e2` |

**Published, 2026-12-09.** [Dry run 48405332040](https://github.com/Razorback2424/CardScanner/actions/runs/48405332040)
proposed 2 immutable objects and the pointer (643 unchanged). After owner
approval, [production run 48406342612](https://github.com/Razorback2424/CardScanner/actions/runs/48406342612)
uploaded those 3 objects, verified 646 and passed cache verification. Both
hosts read back the pointer, manifest and new shard byte-identical. The signed
manifest is now the bundled `TradingCardScanner/YuGiOhCatalogSeed/hosted-manifest.json`.

## One Piece revision 9 publication approval

[Signing run 47878028147](https://github.com/Razorback2424/CardScanner/actions/runs/47878028147)
succeeded. Local verification matched the production pin, both revision 8
predecessor readbacks, the reviewed payload and the recomputed verification
manifest. The workflow's staging, price-scope and hosting checks passed locally.

Use [One Piece catalog](../../.github/workflows/one-piece-catalog.yml) on
`main` with the following inputs when production publication is approved.

| Input | Value |
| --- | --- |
| `publish` | `true` |
| `sign`, `audit`, `bootstrap` | `false` |
| `signed_run_id` | `47878028147` |
| `reviewed_sha256` | `40232b12dfb242735e2cbcae25d1787b767d8d8531e0d068da1965f3ff19465e` |
| `reviewed_envelope_sha256` | `5fe6bcd0a2e48110191849e81becf301a2cf1a4abd758e9cb18658d3a64a5809` |
| `reviewed_manifest_sha256` | `3d9772b29243a7d96663f43bb52a8df324dc18c1d339bc9881b2e815705cec7c` |

The expected revision 8 predecessor envelope SHA-256 is
`80c169fc4e3ecb42f24781f69b721a06516016a1eaad3edbc7da26072343a846`.
The C2 preview already round-trips the signed revision 9 envelope through
67 shards. The v2 rollout still depends on the final signed v1 release
being published and verified.

## Lorcana revision 1

Generate the dedicated key on the owner's Mac. Use a new owner-only
directory outside the checkout and retain an offline backup of the raw
private key. This command prints only the public pin.

```bash
set -euo pipefail
umask 077
owner_keys=$(mktemp -d "$HOME/lorcana-production-key.XXXXXXXX")
swift - "$owner_keys/lorcana-ed25519.raw" <<'SWIFT'
import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.write(
    to: URL(fileURLWithPath: CommandLine.arguments[1]),
    options: .withoutOverwriting
)
let pin = key.publicKey.rawRepresentation.base64EncodedString()
    .replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
print(pin)
SWIFT
```

Add the printed value under `lorcana-production-2026-12-07-01` in
`LorcanaCatalogV2Keys.productionPins` in
`TradingCardScanner/Games/Lorcana/LorcanaCatalogV2.swift`. Merge the public-pin
change through normal review with production activation disabled. Once it is
on `main`, set `LORCANA_PRODUCTION_KEY_RAW` locally to the raw key path.

```bash
set -euo pipefail
umask 077
: "${LORCANA_PRODUCTION_KEY_RAW:?Set this to the owner-held raw key path}"
review=/Volumes/T7/CodexBuild/ScanStash-offline-handover-20261207/lorcana-revision-1-preflight
work=$(mktemp -d "$review/production.XXXXXXXX")
seed=TradingCardScanner/LorcanaCatalogSeed
anchor=$(python3 scripts/lorcana_catalog_v2.py anchor --seed-dir "$seed")
test "$anchor" = d9244804bcbd37c1a55576c50e48e35e83c80bfc7268e3677cdb8bba09095a41
printf '%s  %s\n' \
  0aaaf19a5257d9d0967f96f7642e82c759930415469cea3187f0a676dd987941 \
  "$review/unsigned/manifest.json" | shasum -a 256 -c
python3 scripts/catalog_parity.py lorcana --before "$seed" --after "$review/unsigned"
cp -R "$review/unsigned" "$work/site"
bash scripts/build_yugioh_publisher.sh "$work/catalog-publisher"
python3 scripts/publish_catalog.py lorcana keys "$work/public-keys.json"
"$work/catalog-publisher" sign-v2 --expected-game lorcana --require-production-key true \
  --keys "$work/public-keys.json" --manifest "$review/unsigned/manifest.json" \
  --bundled-anchor "$anchor" --key-id lorcana-production-2026-12-07-01 \
  --private-key-file "$LORCANA_PRODUCTION_KEY_RAW" --site-root "$work/site"
python3 scripts/publish_catalog.py lorcana verify --site "$work/site" --expected-revision 1 \
  --publisher "$work/catalog-publisher"
python3 scripts/r2_catalog_publish.py --site "$work/site" \
  --write-catalog-metadata "$work/catalog-publish-metadata.json" --namespace lorcana/v2 --revision 1
python3 scripts/publish_catalog.py lorcana pack "$work/site" "$work/catalog-publish-metadata.json" \
  "$work/lorcana-v2-candidate.zip"
shasum -a 256 "$work/site/lorcana/v2/current.json" "$work/lorcana-v2-candidate.zip"
```

Upload the ZIP to a GitHub draft release and use
[Catalog v2 publication](../../.github/workflows/catalog-publication.yml)
with `game=lorcana` and `operation=dry-run`. Lorcana revision 1 is anchored
to the bundled seed. Leave the genesis override unused. Publication requires
its own approved dry run and dispatch. App activation is a separate change
with its own owner approval and device evidence or waiver.

## One Piece v2 revision 1

**Not yet signed.** The candidate is the final signed v1 release, revision 9
(envelope SHA-256
`5fe6bcd0a2e48110191849e81becf301a2cf1a4abd758e9cb18658d3a64a5809`), which
the app now bundles. `scripts/one_piece_catalog_v2.py candidate` wrote the
unsigned tree to
`/Volumes/T7/CodexBuild/ScanStash-offline-handover-20261207/one-piece-v2-revision-1-preflight/unsigned`:

| Check | Value |
| --- | --- |
| Unsigned manifest SHA-256 | `43f7bba3adcdf3f76296409951480662f29fd91d6c02cf388fde1806e43f8f80` |
| Bundled-seed anchor (`checkpointBaseSHA256`) | `b2c8f414879c16822dab7cef4e93d00d1a18c9d3c8b2936ad3f49019cc1e0ed1` |
| `legacyV1AnchorSHA256` | the revision 9 envelope above |
| Shards | 67 (62 sets), 38,969,407 bytes; 2,969 cards, 7,031 printings |
| Parity against the signed v1 release | 185 → 185 products, 7,031 → 7,031 printings, no change |

**Key (O4) done, 2026-12-08.** The owner generated the dedicated key and
pinned `one-piece-production-v2-2026-12-08-01` in
`Config/OnePieceCatalogV2Production.xcconfig`, with v2 activation still off.
The steps through the public-key export pass with that pin: hash checks,
anchor, parity and `publish_catalog.py one-piece keys`.

One Piece v2 needs its own key (O4). The app and `publish_catalog.py
one-piece keys` refuse an empty pin, any key ID outside
`one-piece-production-v2-…`, and the v1 production key
`one-piece-production-2026-10-23-01`. Never reuse the v1 key.

Generate the key on the owner's Mac in a new owner-only directory outside the
checkout, and keep an offline backup of the raw private key. The command
prints only the public pin.

```bash
set -euo pipefail
umask 077
owner_keys=$(mktemp -d "$HOME/one-piece-v2-production-key.XXXXXXXX")
swift - "$owner_keys/one-piece-v2-ed25519.raw" <<'SWIFT'
import CryptoKit
import Foundation

let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.write(
    to: URL(fileURLWithPath: CommandLine.arguments[1]),
    options: .withoutOverwriting
)
let pin = key.publicKey.rawRepresentation.base64EncodedString()
    .replacingOccurrences(of: "+", with: "-")
    .replacingOccurrences(of: "/", with: "_")
    .replacingOccurrences(of: "=", with: "")
print(pin)
SWIFT
```

Send only the printed pin. It goes in `Config/OnePieceCatalogV2Production.xcconfig`
as `ONE_PIECE_CATALOG_V2_PINNED_KEYS = one-piece-production-v2-2026-12-08-01:<pin>`
(Base64URL, so `//` never starts an xcconfig comment). The pin merges through
normal review with `ONE_PIECE_CATALOG_V2_ROLLOUT_MODE` still unset, so v1 stays
authority. Once it is on `main`:

```bash
ONE_PIECE_V2_PRODUCTION_KEY_RAW=<raw key path> bash scripts/sign-and-pack.sh one-piece
```

The script checks the bundled release, the unsigned manifest and the anchor
by hash, reruns parity, signs, verifies with the shared publisher, writes the
pointer-bound `one-piece/v2` price scope and packs the ZIP. It uploads
nothing.

**Signed and packed, 2026-12-08.** The owner's signing run from `main`
`aa3c85d7` signed and verified, then stopped at the metadata step: the
script never wrote the price scope that `one-piece/v2` requires. The signed
tree was recovered unchanged into
`one-piece-v2-revision-1-preflight/recovered.20261208` (a copy of
`production.7BaoBZdb`; both originals are kept). It was verified again with
the pin from `main`, then given its scope (52 price groups, the same as the live
v1 scope), metadata and ZIP. Nobody signed it a second time. `sign-and-pack.sh` now writes the
scope, and `scripts/tests/test_sign_and_pack.py` checks every game's
sequence against the scoped-namespace table the metadata step enforces.

| Output | SHA-256 |
| --- | --- |
| Signed pointer `one-piece/v2/current.json` | `a77abd006b37d7215b204926f16d153733ea65c68b51c7efbbe6e82d1cf99b6b` |
| `market-price-scope.json` (revision 1, pointer-bound) | `6129c50e7f14fa37718718971fb88a08e5244f15da4380f5544b15a4271dd9fd` |
| `catalog-publish-metadata.json` | `e5f53077ce47073e72baea6a0a871c129b19a0ef4ada46f0853b56b22ab949b3` |
| `one-piece-v2-candidate.zip` (3,914,859 bytes) | `6d8282ffc45a6171b7dbe2e84e2df43c5372d83b6217e05e0be5f54c70f6ee29` | Upload the ZIP to a GitHub draft release and run
[Catalog v2 publication](../../.github/workflows/catalog-publication.yml) with
`game=one-piece` and `operation=dry-run`, or the
[local fallback](../catalog-delivery.md#publication). Publication needs its
own approved dry run. The v1 envelope stays served through its rollback
window.

**Published, 2026-12-08.** Revision 1 is live on both hosts: 68 immutable
objects and pointer `a77abd00…`, all read back byte-identical. The price scope
write was refused by a publisher bug, which #167 fixes. After #167 merged, a
retry from `a264b8d3` wrote only that object. Both hosts serve the scope byte-identical,
and the v1 pointer and scope are unchanged.

After publication, the signed revision 1 manifest is committed as
`TradingCardScanner/OnePieceCatalogSeed/hosted-manifest.json` (`54fce004…`). The build then
bundles that signed seed, which remote authority requires. Activation sets
`ONE_PIECE_CATALOG_V2_ROLLOUT_MODE = remoteAuthority` in a separate PR that
needs owner approval and the One Piece device gate or an explicit waiver.
Price preparation then binds One Piece to the `one-piece/v2` scope with
`market_price_feeds.py capture-r2-scopes --one-piece-v2`.

## Pokémon v2 revision 1

**Not yet signed.** The candidate is the bundled signed v1 release,
revision 26 (envelope SHA-256
`62b4bc15ae724aab928e4a543d7f662bccb447ed20a388b1b542da6e42d9fcec`), which
is also the hosted v1 revision. Its checklist inputs, checklist directory,
finish evidence and the five finish certifications travel in the same shards. `scripts/pokemon_catalog_v2.py candidate` wrote the unsigned tree to
`/Volumes/T7/CodexBuild/ScanStash-offline-handover-20261207/pokemon-v2-revision-1-preflight/unsigned`
with review ID `pokemon-v2-genesis-2026-12-08`:

| Check | Value |
| --- | --- |
| Unsigned manifest SHA-256 | `85a91ac575b49da21e787852d81b35bd3eea1be1536aeab78fed4973700af715` |
| Bundled-seed anchor (`checkpointBaseSHA256`) | `b2009131397ae771508f7ebff5112c8c121a3441011fa806a4d734fc501f162b` |
| `legacyV1AnchorSHA256` | the revision 26 envelope above |
| Shards | 203, 22,112,985 bytes |
| Parity against the checkout | 157 → 157 sets, 32,428 → 32,428 printings, no change |

Sign only this regenerated candidate. The #160 preflight (unsigned manifest
`e797ba33…`, anchor `98f55323…`, 18,752,662 shard bytes) predates the exact
checklist bytes and certifications and is superseded. It was overwritten in
place on 2026-12-08, and the on-disk `manifest.json` hashes to `85a91ac5…`.
`sign-and-pack.sh pokemon` checks both hashes above and refuses any other
tree.

**Key (O4) done, 2026-12-08.** The owner generated the dedicated key and
pinned `pokemon-production-v2-2026-12-08-01` in
`Config/PokemonCatalogV2Production.xcconfig`, with v2 activation still off.
The steps through the public-key export pass with that pin: the unsigned
manifest hash `85a91ac5…`, the anchor `b2009131…`, parity at 32,428 → 32,428
printings, and `publish_catalog.py pokemon keys`.

Pokémon v2 needs its own key (O4). The app and `publish_catalog.py pokemon
keys` refuse an empty pin, any key ID outside `pokemon-production-v2-…`, and
the v1 production key `pokemon-catalog-production-2026-09-18-01`. Never reuse
the v1 key. Generate it as in [One Piece v2 revision 1](#one-piece-v2-revision-1),
with `pokemon-v2-production-key` as the directory prefix and
`pokemon-v2-ed25519.raw` as the file name. The pin goes in
`Config/PokemonCatalogV2Production.xcconfig` as
`POKEMON_CATALOG_V2_PINNED_KEYS = pokemon-production-v2-<date>-01:<pin>`, and
merges with `POKEMON_CATALOG_V2_ROLLOUT_MODE` unset. Once it is on `main`:

```bash
POKEMON_V2_PRODUCTION_KEY_RAW=<raw key path> bash scripts/sign-and-pack.sh pokemon
```

The script checks the unsigned manifest and the anchor by hash, reruns parity,
signs, verifies with the shared publisher, writes the metadata and packs the
ZIP. `pokemon/v2` needs no price scope, because Pokémon prices come from TCGdex. It uploads
nothing. Publication then follows One Piece: a draft release, a
[Catalog v2 publication](../../.github/workflows/catalog-publication.yml) dry
run with `game=pokemon`, and its own approval.

**Published, 2026-12-08.** Revision 1 (asset 851216712, archive `05b7f915…`)
was published locally from `a264b8d3` under a verified write freeze. Its 204
immutable objects and pointer `8e3f7cf7…` read back byte-identical on both
hosts. The v1 objects are unchanged.

After publication, the signed revision 1 manifest is committed as
`TradingCardScanner/PokemonCatalogV2/hosted-manifest.json` (`0845f4b1…`), so the build
bundles the signed seed that remote authority requires. The app reads every
checklist, finish evidence and certification file from the seed or the
installed revision, never from bundled v1 copies. A revision that changes them
installs for the next launch. Activation sets
`POKEMON_CATALOG_V2_ROLLOUT_MODE = remoteAuthority` in a separate PR. It waits
for One Piece activation, the signed seed, publication and the Pokémon device
gate.
