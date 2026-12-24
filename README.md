# PrimoWidgets

Desktop widgets for [Omarchy](https://omarchy.org/) that render **behind all open windows** on the bottom layer — a clean, wallpaper-like desktop layer above the wallpaper.

![Preview](preview.png)

## Widgets

| Widget | Description | Default |
|--------|-------------|---------|
| **Clock** | Large time display with 12h/24h, seconds, theme-aware color | enabled |
| **Date** | Full date line (`Monday, August 27`) | disabled |
| **Cava** | Round (radial) audio visualizer powered by `cava` — system audio, hides when idle | disabled |
| **Power Flow** | Animated live component power-flow dashboard (source hub, watts, component tiles, energy cords) | enabled |
| **Terminal** | Interactive terminal emulator (PTY + shell, libghostty-vt rendering) | enabled |
| **Steam** | Capsule-art grid of recently played Steam games — local files only, click to launch | disabled |
| **Sticky notes** | Markdown notes pinned to the desktop — edit, drag, resize, checklists | enabled |

All text widgets share one bottom-layer surface per output.

## Features

- `WlrLayer.Bottom` + `ExclusionMode.Ignore` — behind every app window; visible on empty desktop.
- Wallpaper-like stays click-through by default; interactive widgets capture input via a per-tile `Region` mask.
- Theme-aware color for text widgets (`Color.bar.text`). Bundled **Inter** + **Plus Jakarta Sans** OFL fonts.
- Per-output filtering via `outputs` array.
- Hot-reloaded (~2s); supports legacy `~/.config/omaclock/config.json`.

## Requirements


## Install

```bash
omarchy plugin add https://github.com/PrimoGameStudio/primo.widgets
omarchy restart shell
```

## Configure

Primary config: `~/.config/omarchy/plugins/primo.widgets/config.json` (symlinked from plugin `config.json`). Falls back to `~/.config/omaclock/config.json` and flat legacy keys. Edit → reloads in ~2s.

### Top-level

| Key | Default | Description |
|-----|---------|-------------|
| `namespace` | `primo.widgets` | Layer-shell namespace |
| `outputs` | `["DP-2"]` | Outputs to show on. `[]` or `[""]` = all screens. Legacy `clockOutput` also accepted. |

### Per-widget (`widgets.clock` / `widgets.date`)

Accepted by every widget (`clock`, `date`, `cava`, `powerFlow`, `steam`, `terminal`), so it is listed once here rather than repeated in each table.

| Key | Default | Description |
|-----|---------|-------------|
| `workspace` | `"all"` | Show only on this Hyprland workspace. `"all"` (or omit the key) shows it everywhere; otherwise a single workspace, matched against the workspace **name** — so `2`, `"web"` and `"special:cliamp"` all work, case-insensitively |

Scoping is **per output**: a widget pinned to workspace `2` appears on whichever
monitor currently has workspace 2 active, and is hidden on the others. Special
workspaces only match if you name them explicitly, so a widget pinned to `1`
stays hidden on `special:cliamp`.

The workspace does **not** need to exist yet. A widget pinned to `8` stays
hidden on every workspace you currently have, and appears by itself as soon as
workspace 8 is created and focused — no config edit needed.

Layer-shell surfaces are not compositor-managed windows, so Hyprland cannot
scope them with a `windowrulev2`; visibility is tracked from the active
workspace instead. If the workspace state is not readable yet (at startup) the
widget is shown rather than hidden, so nothing silently disappears.

| Key | Clock | Date | Description |
|-----|-------|------|-------------|
| `enabled` | `true` | `false` | Show/hide |
| `format` | `h:mm` | `dddd, MMMM d` | Qt date/time format |
| `showSeconds` | `false` | — | Tick per second |
| `fontFamily` | `""` | `""` | `""`=Inter, `"system"`=platform, or family |
| `fontWeight` | `200` | `300` | 100–900 |
| `fontScale` | `0.15` | `0.06` | Fraction of screen height |
| `letterSpacing` | `-3` | `0` | Glyph spacing |
| `color` | `""` | `""` | `""`=bar text, or CSS |
| `opacity` | `0.92` | `0.85` | 0–1 |
| `position` | `top` | `top` | `top`/`center`/`bottom` when `yRatio` is `null` |
| `xRatio` | `0.5` | `0.5` | Horizontal 0–1 |
| `yRatio` | `0.20` | `0.33` | Vertical 0–1 |

### Cava (`widgets.cava`)

Round audio visualizer. Requires the `cava` binary (reads system audio via
PipeWire monitor of the default sink — no configuration needed). Uses an inline
`cava -p /dev/stdin` config, so your `~/.config/cava/config` is never touched.
Display-only and click-through. One `cava` process runs per visible screen.

| Key | Default | Description |
|-----|---------|-------------|
| `enabled` | `false` | Show/hide |
| `xRatio` | `0.5` | Horizontal center 0–1 |
| `yRatio` | `0.5` | Vertical center 0–1 |
| `size` | `280` | Ring diameter px (≥120) |
| `bars` | `48` | Bars around the ring (8–256) |
| `framerate` | `60` | Frames per second (15–120) |
| `innerRadiusRatio` | `0.35` | Inner ring radius as fraction of half size |
| `barSpacing` | `2` | Gap between bars px |
| `barThickness` | `0` | Explicit bar width px (`0` = auto from spacing/circumference, 1–256px explicit; silent dots capped at 12px, base ring at 8px) |
| `color` | `""` | `""`=bar text, `"system"`=theme palette gradient (muted → foreground → accent from ~45% height → urgent on peaks, follows theme switches), or CSS |
| `opacity` | `0.9` | 0–1 |
| `hideWhenIdle` | `true` | Hide ring after silence (process keeps running) |
| `idleTimeout` | `3.0` | Seconds of silence before hiding |
| `sensitivity` | `100` | Cava sensitivity % |
| `ringPulse` | `1.0` | Base-ring throb with music 0–1 (`0` = static ring): radius breathes +10%, brightens, warms toward accent in `system` mode |

Enable centered below the clock:

```json
{
  "widgets": {
    "cava": { "enabled": true, "xRatio": 0.5, "yRatio": 0.5, "size": 280, "bars": 48 }
  }
}
```

### Power Flow (`widgets.powerFlow`)

An always-visible desktop version of the Omarchy Power Flow dashboard. A
source hub feeds CPU, GPU, RAM, and disk tiles through animated cords whose
speed and thickness track each component's share of power. The `~` prefix
marks estimated watts; exact hardware readings are unprefixed. Theme-aware
colors follow the active Omarchy palette.

The collector is a bundled static Go binary (amd64 + arm64) in `bin/`, vendored
from [Omarchy Power Flow](https://github.com/bjornramberg/omarchy-power-flow)
v1.1.1 — no separate plugin install, no network, no elevated privileges. It
runs only while the widget is visible (enabled and on a matching workspace),
and reappears with a LIVE/STALE/RETRYING/ERROR status rather than silently
showing stale numbers. Verification hashes are in `bin/SHA256SUMS`.

| Key | Default | Description |
|-----|---------|-------------|
| `enabled` | `true` | Show/hide the dashboard |
| `workspace` | `"all"` | Same matching rules as the other widgets |
| `xRatio` | `0.5` | Horizontal center 0–1 |
| `yRatio` | `0.2` | Vertical center 0–1 |
| `width` | `560` | Widget width px (≥320) |
| `height` | `360` | Widget height px (≥240); fonts and tiles scale with it |
| `opacity` | `0.9` | 0–1 |
| `fontFamily` | `""` | `""`=Inter, `"system"`=platform, or family |
| `color` | `""` | `""`=bar text, or CSS color for foreground |
| `reduceMotion` | `false` | Stop cord packets and tile pulses |
| `showDetails` | `false` | Show draw source, model, uncertainty, and top-process lines on tiles |
| `collectorPath` | `""` | `""`=bundled `bin/omarchy-power-flow`; override with a custom launcher |

Top-center, compact, no animation:

```json
{
  "widgets": {
    "powerFlow": { "enabled": true, "yRatio": 0.18, "width": 460, "height": 300, "reduceMotion": true }
  }
}
```

### Terminal (`widgets.terminal`)

An interactive terminal emulator widget rendered on the desktop layer. A PTY
runs your shell (`$SHELL` by default, or a custom `shell` command line such as
`"bash -l"`), and the terminal state is rendered with libghostty-vt for
accurate VT emulation, colors, and styles.

The widget uses click-to-focus input: clicking a pane gives it keyboard focus,
and keystrokes are only delivered while focused. A workspace-hidden pane keeps
its shell session alive and keeps draining output, but stops rendering and
accepting input. Switching tabs or changing the split direction reuses the
same live panes, so sessions survive.

It renders the terminal cursor (bar/block/underline/hollow block), wide
characters and grapheme clusters, and SGR styling (bold, italic, faint,
inverse, single/double/curly/dotted/dashed underline, strikethrough, overline,
256-color). The cursor blinks
only while the pane owns focus. Received `BEL` characters flash the pane
briefly. Cells carrying an OSC 8 hyperlink are underlined and can be opened
with `Ctrl+click` (`xdg-open`).

**Selection and clipboard.** Drag to select (double-click for a word,
triple-click for a line). `Ctrl+Shift+C` copies to both the clipboard and the
primary selection; `Ctrl+Shift+V` pastes; middle-click pastes the primary
selection. A brief "Copied" toast confirms each copy. Paste uses bracketed
paste only when the running app enabled mode 2004. With mouse tracking enabled
by a running program (e.g. `less --mouse`, vim), right-click and the wheel go
to the program instead of being handled locally.

**Scrollback.** `Shift+PageUp`/`Shift+PageDown` and `Shift+wheel` scroll the
viewport back into history; any keypress returns to the bottom. Plain wheel
also scrolls scrollback unless the running app enabled mouse tracking. The
scrollbar on the right edge shows the scrollback position (drag the thumb or
click the track to jump); when scrolled up and new output arrives, a "New
output" indicator appears in the bottom-right — click it to jump back down.

**Find-in-terminal.** `Ctrl+F` opens the find bar (`Esc` closes it and returns
focus to the pane). Search covers the visible screen and scrollback and
highlights all matches, with the current match outlined. Use the ▼/▲ buttons
to jump to the next/previous match; the viewport scrolls to bring each match
into view.

**Tabs and panes.** `Ctrl+Shift+N` opens a new tab, `Ctrl+Shift+D` /
`Ctrl+Shift+E` split the active tab horizontally / vertically, and
`Ctrl+Shift+W` closes the focused pane. Tabs have a `+` button and a `×` on
each tab; split panes have a `×` in the top-right corner. `Ctrl+L` clears the
emulator screen locally (it is not injected into the running program).

**Shell exit.** A one-click Restart appears showing the exit code or signal,
alongside a Reset button (RIS / `ESC c`). `reset` is also invokable from the
C++ plugin. Typing `exit` at the prompt clears the screen like `Ctrl+L`
instead of ending the shell; the shell stays alive. This does not apply in
full-screen programs (vim, less, etc.), which keep their own Enter handling.
Set `exitClearsScreen` to `false` to restore the normal `exit` command.

| Key | Default | Description |
|-----|---------|-------------|
| `enabled` | `true` | Show/hide the terminal |
| `workspace` | `"all"` | Same matching rules as the other widgets |
| `xRatio` | `0.5` | Horizontal center 0–1 |
| `yRatio` | `0.5` | Vertical center 0–1 |
| `width` | `800` | Widget width px (≥200) |
| `height` | `400` | Widget height px (≥100) |
| `opacity` | `0.9` | 0–1 |
| `shell` | `""` | `""`=`$SHELL`, or a custom shell command line |
| `fontFamily` | `"monospace"` | Font family for terminal text |
| `fontSize` | `14` | Font size in pixels |
| `lineHeight` | `1.0` | Line-height multiplier (1.0–3.0; lower values are clamped to 1.0) |
| `padding` | `8` | Inner padding in px (0–64) |
| `cursorStyle` | `""` | `""`=follow app, `bar`, `block`, `underline`, `hollow` |
| `cursorBlink` | `true` | Blink the cursor when the app requests it |
| `exitClearsScreen` | `true` | `exit` clears the screen instead of ending the shell |

Centered on the desktop:

```json
{
  "widgets": {
    "terminal": { "enabled": true, "xRatio": 0.5, "yRatio": 0.5, "width": 900, "height": 500 }
  }
}
```

The terminal widget requires the `Primo.Terminal` C++ QML plugin to be
built and importable. Run `bin/build-terminal` from the plugin directory to
build it. Then set `QML2_IMPORT_PATH` to include the plugin's `qml/` directory
(e.g. `QML2_IMPORT_PATH="$HOME/.config/omarchy/plugins/primo.widgets/terminal/qml"`)
before launching the Omarchy shell, or install the module to a location in
Qt's default import path.

### Steam (`widgets.steam`)

Recently played Steam games as a capsule-art grid. **Local files only** —
no network, no API key. Recency comes from
`~/.local/share/Steam/userdata/*/config/localconfig.vdf`, names from
installed `appmanifest_*.acf` files across all library folders, art from the
local `appcache/librarycache` (both old `header.jpg` and new hashed
`library_capsule.jpg` layouts). Refreshed every `refreshInterval` seconds.
Click a tile to launch via `steam://rungameid` (needs `interactive`,
shares the input mask); uninstalled games with cached art still launch
(Steam will prompt to install).

Non-Steam shortcuts merge into the same recency-sorted grid from
`userdata/*/config/shortcuts.vdf` (`LastPlayTime`, playtime from
`localconfig.vdf` under the signed id) with art from the local
`config/grid` custom artwork (`_hero.jpg` first). Shortcut tiles carry a
small `non-Steam` badge and fall back to a letter tile when no custom art is
set — set artwork in the Steam client (Manage → Set custom artwork) to
promote one to a full capsule on the next poll. Like Steam games, shortcuts
launch via `steam://rungameid` using the 64-bit shortcut id
(`(unsigned 32-bit appid << 32) | 0x02000000`), so Steam applies the
shortcut's own launch options.

Battle.net games (umu-launcher prefix, e.g. `~/Games/battlenet`) merge into
the same grid from the local `Battle.net.config` (`Games.<uid>.LastPlayed`,
`LastActioned` fallback — no network). Names/launch codes come from a local
uid table (`hs_beta` → Hearthstone, `s1` → StarCraft, …), art from the local
Lutris coverart (`~/.local/share/lutris/coverart`, cropped to capsule).
Battle.net tiles carry a `Battle.net` badge, fall back to a letter tile when
no cover exists, and launch directly via
`umu-run Battle.net.exe --exec="launch <CODE>"`.

| Key | Default | Description |
|-----|---------|-------------|
| `enabled` | `false` | Show/hide |
| `count` | `5` | Games to show (1–15, most recent first) |
| `tileWidth` | `208` | Tile width px (≥120) |
| `tileHeight` | `120` | Art height px (≥60, cropped via `PreserveAspectCrop`) |
| `spacing` | `12` | Gap between tiles px |
| `cornerRadius` | `10` | Tile clip radius px |
| `showName` | `true` | Game name under tile |
| `showMeta` | `true` | Relative last-played + total hours (`3d ago  •  340h`) |
| `showBigPicture` | `true` | Extra Steam-logo tile at the end linking to Big Picture mode (`steam://open/bigpicture`); hidden when `interactive: false` |
| `bigPictureLabel` | `"Big Picture"` | Label under the Big Picture tile |
| `fontFamily` | `""` | `""`=Inter, `"system"`=platform, or family |
| `color` | `"#ffffff"` | Name and metadata text color |
| `opacity` | `0.95` | 0–1 |
| `interactive` | `true` | Click-to-launch via mask; `false` = display-only |
| `xRatio` | `0.17` | Horizontal center 0–1 |
| `yRatio` | `0.90` | Vertical center 0–1 |
| `refreshInterval` | `60` | Re-poll helper, seconds (≥15) |
| `requireArt` | `true` | Skip Steam games with no local capsule art (shortcuts always show — letter tile fallback) |
| `showShortcuts` | `true` | Merge non-Steam shortcuts into the grid |
| `showSourceBadge` | `true` | `non-Steam` badge on shortcut tiles, `Battle.net` badge on Battle.net tiles |
| `showBattlenet` | `true` | Merge Battle.net games (local umu prefix) into the grid |
| `battlenetPrefix` | `""` | `""`=auto (`~/Games/battlenet`); override prefix path |
| `battlenetConfig` | `""` | `""`=auto (newest `Battle.net.config` under the prefix); override path |
| `lutrisCoverDir` | `""` | `""`=auto (`~/.local/share/lutris/coverart`); art dir for Battle.net tiles |
| `hideIds` | `["480"]` | Appids to skip (Spacewar test app) |
| `steamId` | `""` | `""`=merge all `userdata/*`; or pin one id |
| `steamRoot` | `""` | `""`=auto (`~/.local/share/Steam`); override path |
| `names` | `{}` | Manual `{"appid": "Name"}` overrides (e.g. uninstalled games showing `App <id>`) |

Bottom-left below the clock:

```json
{
  "widgets": {
    "steam": { "enabled": true, "count": 5, "xRatio": 0.17, "yRatio": 0.9 }
  }
}
```


### Sticky notes (`widgets.stickyNotes`)

Markdown sticky notes pinned to the desktop. Each configured output gets its
own bottom-layer surface, masked to the notes on it, so the rest of the desktop
stays click-through. Notes honour `workspace` like the other widgets — a note
scoped to workspace 8 disappears on the others, and takes its input mask with
it. Notes are created from the `+` button in a note header; hiding the whole
board is a config flag. There is no bar icon.

| Key | Default | Description |
|-----|---------|-------------|
| `enabled` | `true` | Show/hide the note board |
| `workspace` | `"all"` | Same matching rules as the other widgets |
| `hidden` | `false` | Hide all notes without deleting them (reload in ~2s) |
| `alwaysOnTop` | `false` | `true` uses `WlrLayer.Top` so notes sit above windows |

The notes themselves live in the hidden file
`~/.config/omarchy/plugins/.primo.widgets.notes.json`, as a flat array:

| Key | Description |
|-----|-------------|
| `id` | Unique string id (`"n1"`, `"n2"`, … assigned on creation) |
| `text` | Raw CommonMark markdown |
| `x`, `y` | Position in the screen's usable area, i.e. below the bar |
| `w`, `h` | Size in px (minimum 180×120) |
| `color` | Palette index 0–6: yellow, green, pink, purple, blue, gray, charcoal |
| `screen` | Output name; if that output is gone or not in `outputs`, the note falls back to the first configured output |

In-note controls:

| | |
|---|---|
| Edit | Click the note body |
| Render | Click away, or `Esc` |
| Tick a box | Click ☐ / ☑ in the rendered view |
| Move | Drag the header — across configured monitors too |
| Move monitor | `◀` / `▶` in the header (hidden at the ends) |
| Resize | Drag the corner grip |
| Colour | `●` cycles the palette |
| New note | `+` in the header |
| Cheat sheet | `?` drops a note listing the syntax |
| Delete | `✕` — twice within 3s if the note has text |

Bodies are CommonMark rendered by Qt: headings, **bold**, *italic*, `code`,
quotes, tables, lists, links. Checklists are `- [ ]` / `- [x]`, and ticking a
box in the rendered view rewrites the markdown underneath. Only `http`,
`https`, `mailto` and `file` links open.

Notes are written to `.primo.widgets.notes.json` about 400ms after the last
change. It is hidden and sits at the **plugins root**, not inside the plugin
folder: Omarchy's shell watches that directory and reloads every plugin on a
visible write, so writing notes into `config.json` used to bounce the whole
shell on every drag. The watcher ignores entries whose first path segment is
hidden, which is why this file lives one level up. The write itself goes to a
hidden `.primo.widgets.notes.json.tmp` and is then `mv`-ed into place — Qt's
`atomicWrites` uses a visible `#…` temp name, which *does* trigger the watcher,
so it is deliberately not used here.

The plugin owns `.primo.widgets.notes.json` while running, so changes made by hand are
picked up on the next shell restart — stop the shell before editing it. On
first run, a blank note is created so there is something to click. Behaviour
settings in `config.json` still hot-reload in ~2s.

### Examples

Clock everywhere, but only show the Steam row on workspace 8 — which need not
exist yet; the row appears on its own once you create and focus it:

```json
{
  "outputs": ["DP-2", "DP-3"],
  "widgets": {
    "clock": { "workspace": "all" },
    "steam": { "enabled": true, "workspace": 8 }
  }
}
```

Enable date below clock:

```json
{
  "outputs": ["DP-2"],
  "widgets": {
    "clock": { "format": "h:mm", "yRatio": 0.20 },
    "date":  { "enabled": true, "format": "dddd, MMMM d", "yRatio": 0.33 }
  }
}
```


## Adding a new widget

1. Create `widgets/MyWidget.qml` with `property var widgetSettings` + `property color themeColor` (see `Clock.qml`, `Date.qml`, `Cava.qml`, `Steam.qml`).
2. Add defaults in `Service.qml` (`defaults.widgets.myWidget`). For clickable widgets, expose tile items via a `clickTargets` array (see `Steam.qml`) and merge them into the panel input mask.
3. Instantiate in `Service.qml` surface (for array widgets: `Repeater` + `Widgets.MyWidget { surfaceItem: surface; widgetSettings: modelData }`).
4. Add entry in `config.json` and document.

## Structure

```
primo.widgets/
  Service.qml        # host: config, screens, shared PanelWindow + mask
  steam_recent.py    # helper: local Steam recents -> JSON (no network)
  widgets/
    Clock.qml
    Date.qml
    Cava.qml         # cava-powered round audio visualizer
    PowerFlow.qml    # power dashboard (renderer)
    PowerFlowSource.qml  # collector process + telemetry state
    PowerFlowCord.qml    # animated Bezier cords
    Steam.qml        # recent-games capsule grid (uses steam_recent.py)
    StickyNotes.qml  # markdown sticky notes + their own layer surfaces
    StickyNotesModel.js  # markdown/checklist + screen math (from Omasticky)
    Terminal.qml     # terminal emulator widget (uses Primo.Terminal plugin)
  terminal/          # C++ QML plugin (Primo.Terminal) + vendored libghostty-vt
    CMakeLists.txt
    src/
      terminalitem.h
      terminalitem.cpp
    vendor/          # vendored libghostty-vt static lib + headers
      libghostty-vt.a
      include/ghostty/vt/*.h
      SHA256SUMS
    qml/Primo/Terminal/  # built QML module output (qmldir, plugin .so, etc.)
  fonts/
  bin/               # vendored power-flow collector + SHA256SUMS
  config.json
  manifest.json
  THIRD_PARTY_LICENSES.md
```

`DesktopClock.qml` remains as deprecated shim.

## Notes

- **Layer:** `Bottom` is behind tiled windows — widgets only usable on empty desktop by design. If you need over-windows, change `WlrLayershell.layer` to `Top`/`Overlay` in `Service.qml`.

## License

- Plugin code: [MIT](LICENSE)
- Sticky notes: adapted from [Omasticky](https://github.com/huligabuliga/Omasticky) © Jonas Clausen, MIT (`widgets/StickyNotes.qml`, `widgets/StickyNotesModel.js`)
- Power Flow: adapted from [Omarchy Power Flow](https://github.com/bjornramberg/omarchy-power-flow) © Björn Ramberg, MIT (`widgets/PowerFlow*.qml`, `bin/`); see [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)
- Bundled Inter font: [SIL OFL 1.1](fonts/OFL.txt)
- Bundled Plus Jakarta Sans font: [SIL OFL 1.1](fonts/PlusJakartaSans-OFL.txt)
