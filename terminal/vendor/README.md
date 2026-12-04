# libghostty-vt (vendored)

Static C library for terminal emulation: VT parsing, terminal state,
render-state snapshots (rows/cells/cursor/styles), dirty tracking, and key/mouse
encoding. No PTY, no drawing, no input — those are provided by the terminal
widget (`terminal/TerminalItem.h/.cpp`).

Source: https://github.com/ghostty-org/ghostty (v1.4.0), built with
`zig build -p ... -Doptimize=ReleaseFast -Demit-lib-vt=true -Di18n=false`
using Zig 0.17.0. MIT licensed; attribution in `../THIRD_PARTY_LICENSES.md`.

To upgrade:

```sh
zig build -p /tmp/ghostty-out -Doptimize=ReleaseFast \
  -Demit-lib-vt=true -Di18n=false
cp /tmp/ghostty-out/lib/libghostty-vt.a terminal/vendor/
cp -r /tmp/ghostty-out/include/ghostty terminal/vendor/include/
sha256sum terminal/vendor/libghostty-vt.a > terminal/vendor/SHA256SUMS
```

Verify with `sha256sum -c terminal/vendor/SHA256SUMS` from this directory.
