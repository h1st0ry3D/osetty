# Osetty

Omarchy plugin for some quick settings like monitor refresh rate, colors & HDR.

This first version is the Monitor section: HDR mode, bit depth, SDR white and
saturation, refresh rate and VRR, read from and written to the running Hyprland
session.

![the panel](preview.png)

```
bar icon (gear) -> panel
  Osetty                    [save]
  3840x2160@60 · HDR auto · 10-bit
  ------------------------------
  Monitor
  HDR      [ Auto ] [ HDR ] [ SDR ]
  Preset wide · XBGR2101010
  Colour (SDR)  [ sRGB ] [ Wide ] [ DCI-P3 ] [ EDID ]
  Bit depth        [ 8-bit ] [ 10-bit ]
  SDR white (HDR only) 1.30   [----------o----]
  SDR saturation (HDR only) 1.35 [--------o------]
  ------------------------------
  Resolution
  [ 720p ] [ 1080p ] [ 1440p ] [ 4K ]
  ------------------------------
  Refresh rate
  Now 60 Hz at 3840x2160
  [ 30 ] [ 45 ] [ 60 ] [ 120 ] [ 144 ]
  Offered here: 24, 25, 30, 50, 60 Hz
  [x] Adaptive sync (VRR)
```

## How it works

- Reads `hyprctl monitors -j`, so the panel shows what the compositor is doing
  rather than what a config file asks for.
- Applies changes with `hyprctl eval` and a complete `hl.monitor({...})` rule.
  Hyprland's Lua config rejects `hyprctl keyword`, and a rule that named only one
  field would drop mode, position, scale and VRR from the display.
- Every output is offered except headless ones (empty EDID description). Those
  are Sunshine's `STREAM` target: re-applying a rule there rebuilds the capture
  mode under a live stream.
- Rate buttons are limited to the rates the display offers *at the current
  resolution*; the rest are greyed out instead of silently doing nothing.
- Resolution buttons are the four usual sizes (720p, 1080p, 1440p, 4K). A size
  the display has no mode for is greyed out. Changing size keeps the current
  refresh rate when that size offers it, otherwise it takes the fastest rate the
  size has — a mode string with an unsupported rate is silently ignored by
  Hyprland.
- What the panel shows is always the compositor: buttons and sliders follow
  `colorManagementPreset` from `hyprctl monitors`, so a config change or another
  client's rule is reflected immediately, and the SDR sliders are live the moment
  the panel opens on an HDR output. The remembered choice in
  `~/.local/state/osetty/state.json` exists only because `auto` cannot be read
  back (auto@8 bpc resolves to `srgb`); it never decides what is highlighted.

## What is HDR-only, and what is not

| control | applies to |
|---|---|
| `sdrsaturation`, `sdrbrightness` | HDR only — they map SDR content into the HDR image |
| bit depth | both — measured: `cm=hdr` + 8 bpc gives `XRGB8888`+`hdr`, `cm=srgb` + 10 bpc gives `XBGR2101010`+`srgb` |
| gamut row | SDR only, and a primaries conversion rather than a saturation boost |
| resolution, refresh rate, VRR | both |

Bit depth is not gated on HDR, because it is not an HDR setting: Hyprland runs
either depth on either preset. The one real coupling is `cm = "auto"`, which
resolves by depth — 8 bpc gives sRGB, 10 bpc gives wide gamut — so the panel says
so under the row, and warns when HDR is running at 8 bpc (HDR keeps very little
precision there and gradients band).

`sdrsaturation` and `sdrbrightness` are not SDR settings. They scale **untagged
SDR surfaces onto a PQ output**; the shader is `saturate(pixColor, dstxyz,
sdrSaturation)` and `dstxyz` is the HDR target. On an SDR output there is no
mapping step, so they are inert — measured identical to three decimal places on
an SDR output with the value at 1.0 and at 2.0. They are therefore labelled
"(HDR only)" and disabled unless the live preset is `hdr`/`hdredid`.

Hyprland has no SDR saturation option at all (`hyprctl getoption
render:sdr_saturation` → no such option; the only saturation key anywhere is
`sdrsaturation`). The **Colour space (SDR)** row is not a saturation control
either: `srgb`, `wide`, `dcip3`, `edid` convert sRGB content *into* those
primaries. On a display that honours the signal the picture should stay the
same; on one that misreads it, it looks washed out. Measured on a Samsung 4K TV
at 8 bpc, mean HSL saturation over the same crop:

| preset | mean saturation |
|---|---|
| `srgb` | 0.1068 |
| `wide` | 0.0923 |
| `edid` | 0.0855 |

A few percent, in the *dimmer* direction — which is why the buttons read as
identical. There is also no hardware CTM on nvidia-drm (`modetest -c` exposes no
CTM/degamma/gamma_lut property), so nothing can apply a real SDR saturation
transform at the output.

The only saturation control that exists is the HDR path: `cm = "hdr"` (or
`hdredid`) plus `sdrsaturation`/`sdrbrightness`, which map SDR content into the
HDR image. That is the saturated look. SDR is the plain, untonemapped one.

Practical split: **HDR** for the desktop (the saturated look), **SDR** for
fullscreen games that go flat when tonemapped into an HDR output. Both are one
button in the panel.

## Saving

A change applies straight away but lives only until the next `hyprctl reload` or
restart, which re-applies the config. The floppy button in the panel header (or
`actions save`) writes the current settings to:

```text
~/.config/hypr/osetty.lua
```

`monitors.lua` loads that file last, and only once:

```lua
-- Osetty's saved settings (~/.config/hypr/osetty.lua, written by its Save
-- button). Loaded last so a saved rule wins over the defaults above. Missing
-- file is fine: pcall keeps the config valid until the first save.
pcall(require, "hypr.osetty")
```

The panel never rewrites `monitors.lua`: that file is the user's, chezmoi-managed
and carries other people's blocks (ostreamy's STREAM park, for one). Adding the
`pcall` line once is the only edit it needs.

Saved rule:

```lua
hl.monitor({
  output = "HDMI-A-1",
  mode = "preferred",
  position = "0x0",
  scale = 1.25,
  bitdepth = 10,
  cm = "hdr",
  sdrbrightness = 1.30,
  sdrsaturation = 1.35,
  vrr = 0,
})
```

`mode` is written as `"preferred"` while the panel is on the display's preferred
mode, so the file keeps following the display; a resolution picked in the panel
that is not preferred is written out explicitly. Verified: change anything, do
not save, run `hyprctl reload` — the saved values come back.

## Requires

- Omarchy with the Quickshell shell, Hyprland 0.55+ (Lua config)

## Install

```bash
git clone <repo> ~/github/osetty
ln -s ../../../github/osetty ~/.config/omarchy/plugins/h1st0ry3d.osetty
omarchy plugin enable h1st0ry3d.osetty --section right --before omarchy.monitor
```

`omarchy plugin enable` adds the bar entry; add the plugin entry too if the
panel should be loadable on demand:

```json
{ "plugins": [ { "id": "h1st0ry3d.osetty", "enabled": true } ] }
```

## Scripting

```bash
omarchy-shell h1st0ry3d.osetty.actions hdrAuto
omarchy-shell h1st0ry3d.osetty.actions hdrOn
omarchy-shell h1st0ry3d.osetty.actions hdrOff
omarchy-shell h1st0ry3d.osetty.actions gamut wide
omarchy-shell h1st0ry3d.osetty.actions bitDepth 10
omarchy-shell h1st0ry3d.osetty.actions refreshRate 60
omarchy-shell h1st0ry3d.osetty.actions resolution 2560 1440
omarchy-shell h1st0ry3d.osetty.actions save
omarchy-shell h1st0ry3d.osetty.actions vrr
omarchy-shell h1st0ry3d.osetty.actions refresh
omarchy-shell h1st0ry3d.osetty.actions panel
```

`panel` toggles the popup from a keybinding; the shell's own `shell summon` path
only reaches first-party bar widgets.

## Adding another section

Each section is a `PanelSectionHeader` plus rows in the one `Column` in
`Panel.qml`, and a `hl.monitor` (or other `hl.*`) call in a setter. Panel height
is fixed at `Style.space(700)` on purpose: deriving it from loaded content made
the card open at zero height, and re-deriving it right after opening is the
resize path that has aborted Qt Wayland. Longer sections scroll.
