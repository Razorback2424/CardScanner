# Pokémon v2 seed input

Not bundled. The "Generate Pokemon v2 Seed" build phase writes
`PokemonCatalogV2Seed` into the app with `scripts/pokemon_catalog_v2.py
bundle-seed`. It reads the v1 publisher inputs (`PokemonCatalogRelease/`,
`PokemonChecklistSnapshot/` and the five finish certifications in
`publisher/`), which the app no longer bundles. The seed also carries the
signed v1 release envelope as `legacy-v1-release.json`, the v1 baseline and
rollback anchor.

At run time `PokemonCatalogAssets` writes the seed's, or the installed
revision's, checklist files once to Application Support and every Pokémon
checklist and finish reader uses them.

After the owner approves and publishes revision 1, commit its signed manifest
here as `hosted-manifest.json`. The build then rebuilds that exact signed
revision as the seed, or fails if the inputs no longer reproduce it.
