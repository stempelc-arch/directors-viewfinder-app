# Lens Catalog Audit

Last audited: 2026-07-16

## Source of truth

The shipping app reads `DirectorsViewfinder/Resources/LensCatalog.json`. The two
`lens_catalog*.json` files at the workspace root are older generation artifacts
(118 families / 679 focal records) and should not be edited as if they ship in the app.

## Current inventory

- Resource file: 191 family records and 1,068 focal/configuration records.
- Presented library: 167 families and 953 focal/configuration records after
  suppressing obsolete, duplicated, or conflated legacy imports.
- 43 manufacturer labels remain in the resource. Some represent co-brands or
  rehousing companies rather than optical manufacturers; these need an explicit
  taxonomy before broad renaming.
- 33 corrected or newly added families have primary-source provenance,
  verification dates, and release-state metadata.

## Fixed in this pass

- Made every resource family ID unique. These IDs are persistence keys for saved
  catalog favorites, so collisions could open or modify the wrong set.
- Suppressed duplicate ARRI/Fujinon Alura, ARRI/ZEISS Master Prime, Schneider
  Xenon FF-Prime, and Tokina Vista One imports from the presented library.
- Suppressed an erroneous Tokina “Vista-One 18-90mm” zoom conflation.
- Preserved fractional focal lengths in IDs and display names (`10.5mm`, `5.7mm`)
  instead of truncating them to integers.
- Added integrity tests for unique family/focal identities, plausible core values,
  verified family completeness, and known fragmented imports.
- Replaced the documented Atlas, Tokina, Sigma, Canon, DZOFILM, Laowa, and SIRUI
  problem records with manufacturer-verified canonical families.
- Removed unsupported Atlas Aries and DZOFILM Octavia families from presentation.
- Corrected S35/full-frame classification errors for Atlas Orion, Canon compact
  zooms, Laowa Nanomorph, Laowa Proteus, and DZOFILM Pictor.
- Consolidated all four Pictor zooms and retained aliases for saved legacy IDs.
- Added major missing current families: Orion Silver, Tokina Vista-C/Vista-P and
  current zooms, Sigma Aizu, Canon RF Prime, Vespid Prime 2, Laowa Nanomorph LF
  and both Ranger zoom sets, SIRUI Night Walker and Saturn.
- Split the SIRUI Venus 135mm into its own family because its 1.8× squeeze cannot
  be represented accurately inside the 1.6× Venus family.

## Intentionally not guessed

- Sigma has announced Aizu 18, 21, 100, and 125mm follow-ons, but current product
  pages and physical specifications are not yet published. The catalog contains
  the eight released lenses and notes the announced roadmap.
- Laowa references a future Proteus 135mm, but it is not currently orderable.
- Optional physical measurements that could not be read unambiguously from a
  manufacturer table remain absent instead of inheriting fabricated defaults.

## Data-model follow-up

The schema currently mixes measured facts with subjective character tags and
forces a single family-level coverage/mount label. A future schema version should:

- keep `sourceURL` and `verifiedAt` (introduced in this pass) and add field-level
  confidence when a spec comes from a rental-house or historical source;
- distinguish optical manufacturer, brand, co-brand, and rehousing company;
- represent release state per focal/configuration (family-level `releaseStatus`
  is now implemented);
- allow coverage and mount to vary per focal or configuration;
- store zoom wide/tele endpoints as numbers instead of parsing display labels;
- leave unknown measurements absent rather than filling them with family defaults.

## Primary sources used in this pass

- ARRI Ensō Prime range and technical data:
  https://www.arri.com/en/cine-lenses/enso-prime-lenses
- ZEISS Nano Prime range and technical data:
  https://www.zeiss.com/photonics-and-optics/us/cinematography/lenses/nano-prime-lenses.html
- Tokina Vista One and current Vista range:
  https://www.tokinacinemausa.com/pages/vista-one-t1-5
  https://www.tokinacinemausa.com/collections/vista
- Schneider Xenon FF-Prime lineup:
  https://schneiderkreuznach.com/application/files/1915/7017/8604/Xenon_Full_Frame_Prime_Lenses_en_201808-1095072_brochure.pdf
- Atlas Mercury current lineup:
  https://atlaslensco.com/products/mercury-series-anamorphic-lenses
- Atlas Orion and Orion Silver:
  https://atlaslensco.com/products/orion-series-anamorphic-lenses
  https://atlaslensco.com/products/orion-silver-edition-anamorphic-lenses
- Sigma FF High Speed and Aizu:
  https://www.sigma-global.com/en/cine-lenses/?categories=ff-high-speed-prime
  https://www.sigma-global.com/en/cine-lenses/?categories=aizu-prime
- Canon Cinema Prime and RF Prime documentation:
  https://downloads.canon.com/nw/camera/downloads/brochures/cinema/cinema-lenses/cinema-prime-lenses-series-product-brochure.pdf
  https://global.canon/ja/c-museum/wp-content/uploads/2025/06/cesl533_en.pdf
- DZOFILM Pictor and Vespid:
  https://dzofilm.com/en/lens/zoom/pictor-zoom
  https://dzofilm.com/en/lens/prime/vespid/prime
- Laowa cinema families:
  https://laowacine.com/product/laowa-proteus-2x-anamorphic-series/
  https://laowacine.com/product/laowa-ranger-compact-cine-zoom-series/
- SIRUI lens specifications:
  https://store.sirui.com/pages/lens-spec-table
