# Power Flow collector binaries

These are unmodified binaries from
[omarchy-power-flow](https://github.com/bjornramberg/omarchy-power-flow)
v1.1.1 (upstream commit `b250bf6`), vendored so the `powerFlow` desktop widget
does not depend on that plugin being installed.

- `omarchy-power-flow` — architecture-aware POSIX launcher used by the widget.
- `omarchy-power-flow-linux-amd64`, `omarchy-power-flow-linux-arm64` — static
  Go collectors. Verify with `sha256sum -c SHA256SUMS` from this directory.

Upstream source and reproducibility details live in that repository's
`backend/`, `scripts/`, `PROVENANCE.md`, and `SHA256SUMS`. To upgrade, rebuild
from the upstream source rather than editing these files in place, then update
this note and the hashes. Licensing and attribution are recorded in
`../THIRD_PARTY_LICENSES.md`.
