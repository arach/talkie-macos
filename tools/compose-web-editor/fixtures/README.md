# Prior shipped behavior fixture

`shipped-talkie.js` is the unmodified Talkie-owned suffix of the artifact at
commit `a9217dc578ec9ec3b3c3f360d554303b8b2b9405`, starting at the `talkieEditor`
source boundary recorded in `../vendor/provenance.json`. It is a test fixture,
not the maintained source or a build input.

`../shipped-fixture.ts` combines it with the tracked frozen dependency prefix and
verifies the exact original artifact SHA-256. Tests therefore need neither a Git
checkout/history nor an untracked Studio. Do not update this fixture when changing
production behavior: it is the baseline for public API/bridge equivalence and
reference-aware recovered-extension mapping checks.
