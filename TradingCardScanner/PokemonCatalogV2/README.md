# Pokémon v2 seed input

Not bundled. The "Generate Pokemon v2 Seed" build phase writes
`PokemonCatalogV2Seed` into the app from the bundled v1 inputs
(`PokemonCatalogRelease/`, `PokemonChecklistSnapshot/`) with
`scripts/pokemon_catalog_v2.py bundle-seed`.

After the owner approves and publishes revision 1, commit its signed manifest
here as `hosted-manifest.json`. The build then rebuilds that exact signed
revision as the seed, or fails if the inputs no longer reproduce it.
