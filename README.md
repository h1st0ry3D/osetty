# Osetty

Omarchy plugin for some quick settings like monitor refresh rate, colors, HDR
and audio output.

This first version is the Monitor section: HDR mode, bit depth, SDR white and
saturation, refresh rate and VRR, read from and written to the running Hyprland
session.

![the panel](preview.png)

```
bar icon (gear) -> panel
  Osetty                    [save]
  3840x2160@60 · HDR auto · 10-bit
  ------------------------------
  Audio output
  [ SAMSUNG ]
  [ LG TV SSCR2 ]
  [ Digital Output (S/PDIF) ]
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

## Stability on display changes

Layout changes send all the rules of one step in one `hyprctl eval` (mirror
and extend move both displays together), so they never pass through an
overlapping half-moved state. Changing the primary display while mirrored first
clears the old mirror with the two displays placed side by side, then makes the
old primary mirror the new one; Hyprland refuses the swap in the other order.

While the panel is open, a layout change closes it and waits 200ms for its
fade-out before touching the outputs. Qt Wayland can crash
(`QWaylandWindow::setGeometry`) when a mapped panel window is reconfigured
during an output change; this was the source of the Quickshell crash
notification when toggling Mirror, Extend or Primary.

SDR rules explicitly write `supports_hdr = -1` (while HDR, `auto` and the HDR
presets write `supports_hdr = 0`). On NVIDIA with Hyprland 0.57, an HDR-capable
display left on HDR auto support can start or switch with a black/no-signal
screen; turning HDR support off for explicit SDR output avoids that path.
The chosen SDR gamut, bit depth, VRR and transfer function are unaffected.

## Saving

A change applies straight away but lives only until the next `hyprctl reload` or
restart, which re-applies the config. The floppy button in the panel header (or
`actions save`) writes the settings to:

```text
~/.config/hypr/osetty.lua
```

The file holds **one rule per display**. Hyprland reloads the config whenever it
is saved, so a file that named only the display the panel was on would put every
other display back on defaults. Save therefore writes:

- the display the panel shows, with the values as edited there;
- every other connected display, with the values it is running right now, so
  re-applying them changes nothing;
- the block of any display that is not connected at the moment, exactly as it
  was, so unplugging a monitor does not lose its settings.

The panel's own choices are remembered per display too, in
`~/.local/state/osetty/state.json` (`{"version": 2, "outputs": {...}}`): the
`auto` HDR choice that the compositor cannot report back, the `sdr_eotf` choice,
and that display's HDR calibration. A record from an older single-record state
file is only applied to the display the panel is showing, never to another one.

Consequence: with two displays connected, use the Display picker at the top of
the panel to switch to the other display before changing its settings; its own
choices and calibration are loaded when you select it.

## Mirror or extend

With two displays, the **Second display** section under Refresh rate sets how
they relate. The **Primary display** row picks which display is the primary —
never the list order, and never just the one the picker happens to be on. The
choice is stored in the state file like the picker's, so every copy of the
widget and every action agrees on it.

- **Mirror** (the default) leaves the primary as it is and makes the other
  display mirror it, at the primary's resolution. Saved as
  `mirror = "<primary>"` in the other display's block.
- **Extend** places them side by side as one desktop, with **Left** / **Right**
  choosing which side the primary sits on. Positions are computed from the
  logical width of each display (mode width divided by its scale), so mixed
  scales land flush instead of overlapping.

Both apply at once and are written by Save. The state the panel shows is read
back from the compositor each poll, so changing the layout with Hyprland or
Omarchy's own monitor panel updates the buttons too. `mirror` is sent only when
one of these actions changes it: Hyprland keeps the existing mirror when the
field is omitted, so moving a slider on the mirrored display cannot undo it.

Saved monitor rules are written per connector name (`HDMI-A-1`, `DP-1`).
Swapping the cables between GPU ports reuses those names for the other display,
so old blocks then apply to the wrong screen and the remembered per-display
state no longer matches; after swapping cables, select the display again and
press Save (or migrate the blocks/state) to re-bind them.

A caveat that matters for scripting: while one display mirrors another,
`hyprctl monitors -j` lists only the source. The panel, Save and these actions
all use `hyprctl monitors all -j` so the mirrored display stays visible.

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

Saved rule, here with HDR chosen:

```lua
hl.monitor({
  output = "HDMI-A-1",
  mode = "preferred",
  position = "0x0",
  scale = 1.25,
  bitdepth = 10,
  cm = "hdr",
  sdrbrightness = 1.00,
  sdrsaturation = 1.00,
  vrr = 0,
  supports_hdr = 0,
  sdr_min_luminance = 0.005,
  sdr_max_luminance = 250,
  max_luminance = 310,
  max_avg_luminance = 300,
  min_luminance = 0.060,
})
```

The last five fields are named only when the preset is `hdr` or `hdredid`.
Apart from the white level slider below, they have no sliders of their own:
they are the panel's calibrated values, read back from the compositor where
it reports them, and every HDR rule and every saved HDR rule carries them.
The values are for this panel, a Samsung GQ32Q50RGUXZG (the 32" Q50R):
measured at about 310 nits peak and 300 nits full-screen with 5430:1
contrast, hence about 0.06 nits of black. It is edge-lit with no local
dimming, so peak and full-screen are nearly the same.

Controls that only apply in one mode are hidden in the other: while HDR is
on, the Colour space (SDR) row is gone; while SDR is on, the HDR primaries
row and the three SDR-mapping sliders (and their explanation) are gone. Bit
depth and the restore button stay, since they apply or switch in both modes.

Two HDR-only controls sit with those fields:

- **HDR primaries** chooses what `hdr` is encoded in. `BT.2020` is standard
  and leaves the gamut mapping to the display; `EDID` (`hdredid`) maps in the
  compositor to the panel's own primaries instead. They look identical on a
  display that honours the BT.2020 flag, and very different on one that treats
  a PC signal as Rec.709 whatever the flag says: the BT.2020 encoding then
  shows washed out, and no saturation setting compensates. Flip between the
  two and keep the one that pops.
- **SDR white level** is `sdr_max_luminance`, where SDR white lands in nits.
  It is the level to raise, toward this set's 300 nit full-screen, when the
  HDR desktop is dimmer than SDR was; the "SDR white" slider above multiplies
  the encoded PQ signal instead and will skew the tone curve.

The SDR button is the default SDR look, sRGB, whatever gamut was picked
last; the Colour space row still picks the others directly. That row now
offers all six SDR presets Hyprland has (`srgb`, `wide`, `dcip3`, `dp3`,
`adobe`, `edid`), and under it the **SDR transfer** row picks `sdr_eotf`
(`default` follows the global `render:cm_sdr_eotf`). Hyprland does not
report `sdr_eotf` back, so that choice is remembered in the state file.

There is no SDR saturation slider to add: Hyprland has none. Its only
saturation lives in the SDR-to-HDR mapping, so an SDR output cannot be made
more saturated from the compositor, and the gamut rows above only convert
primaries. The saturation control for SDR is on the TV itself (Picture →
Expert Settings → Color, and Color Space Settings Native vs Auto).

Restore defaults is split by mode. **Restore SDR default settings** (shown in
SDR) drops this display's saved block and remembered record, then reloads, so
Omarchy's monitor panel and Hyprland's defaults apply: no value of this panel's
is used. **Restore HDR default settings** (shown in HDR) does the same cleanup
but keeps HDR on, sending only `cm = "hdr"` with the sliders at `1.00` and no
nits or metadata fields, so the SDR-to-HDR mapping is Hyprland's own default
(80 nit white, 0.2 nit black, no display overrides) rather than any number from
here.

Neither button touches the other display. Writing the file makes Hyprland
reload it, so the other connected displays' blocks are rebuilt from what they
are running at that moment, not from what the file said before; a display that
is not connected keeps its old block. Without that, resetting one display could
apply a stale block to another and change its mode.

The reload can also leave the two displays on the same spot: the reset one
falls back to automatic placement while the other keeps its position. After a
reset the panel waits for the reload to settle, applies the HDR mapping if that
is what it was doing, and then fixes only an *overlapping* layout (side by side,
current mode). A valid layout is left untouched, so a reset never moves the
other display. A mirror that pointed at the reset display is cleared, since
there is no rule left to mirror.

- `sdr_min_luminance` and `sdr_max_luminance` are where SDR black and white
  land in nits. Set the white level here, and leave `sdrbrightness` at `1.00`:
  that multiplier is applied to the encoded PQ signal, not to the light output,
  so `1.30` on 250 nits announces a white of about 2000 nits, and the display
  tone-maps the whole desktop down.
- `max_luminance`, `max_avg_luminance` and `min_luminance` are the display's own
  peak, full-screen and black levels. They are what the display is told it is
  showing. A display whose EDID omits them, as this Samsung's does, leaves
  Hyprland announcing a 10000 nit mastering display with no peak or average
  level, and the display tone-maps the desktop into a dull picture. No amount of
  `sdrsaturation` compensates for that.

`mode` is written as `"preferred"` while the panel is on the display's preferred
mode, so the file keeps following the display; a resolution picked in the panel
that is not preferred is written out explicitly. Verified: change anything, do
not save, run `hyprctl reload` — the saved values come back.

## Right-click menu

Right-clicking the gear opens a small menu with:

- **Restore default settings** — runs the same restore-defaults action as the
  panel for the display currently selected (SDR or HDR defaults, matching its
  current mode).
- **Clear stored settings** — asks for a second click, then removes
  `~/.config/hypr/osetty.lua` and `~/.local/state/osetty/state.json` and reloads
  Hyprland, returning every display to Omarchy/Hyprland's own defaults.

## Audio output

The **Audio output** section lists every output pactl can switch to, including
connected HDMI displays that are not currently active sinks. This matters on
Nvidia GPUs: the HDA card exposes only the HDMI port of its active profile, so
the shell's own audio applet shows one display at a time even when two are
connected. The panel reads `pactl list cards` and `pactl list sinks` and lists
each available port beside the active sinks (S/PDIF, USB headset, ...).

Picking an active sink just makes it the default. Picking an inactive HDMI port
switches the card profile (`pactl set-card-profile`), waits for the matching
sink, makes it the default and moves playing streams to it. The list is polled
while the panel is open; nothing runs while it is closed. Switching does not
touch volume or mute.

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
omarchy-shell h1st0ry3d.osetty.actions restoreDefaults
omarchy-shell h1st0ry3d.osetty.actions restoreHdrDefaults
omarchy-shell h1st0ry3d.osetty.actions restoreDisplayDefaults
omarchy-shell h1st0ry3d.osetty.actions clearStoredSettings
omarchy-shell h1st0ry3d.osetty.actions hdrPrimaries hdredid
omarchy-shell h1st0ry3d.osetty.actions sdrWhiteLevel 300
omarchy-shell h1st0ry3d.osetty.actions gamut dp3
omarchy-shell h1st0ry3d.osetty.actions sdrEotf gamma22
omarchy-shell h1st0ry3d.osetty.actions select DP-1
omarchy-shell h1st0ry3d.osetty.actions primary DP-1
omarchy-shell h1st0ry3d.osetty.actions mirrorDisplays
omarchy-shell h1st0ry3d.osetty.actions extendDisplays
omarchy-shell h1st0ry3d.osetty.actions arrange right
omarchy-shell h1st0ry3d.osetty.actions gamut wide
omarchy-shell h1st0ry3d.osetty.actions bitDepth 10
omarchy-shell h1st0ry3d.osetty.actions refreshRate 60
omarchy-shell h1st0ry3d.osetty.actions resolution 2560 1440
omarchy-shell h1st0ry3d.osetty.actions save
omarchy-shell h1st0ry3d.osetty.actions vrr
omarchy-shell h1st0ry3d.osetty.actions audioOutput SAMSUNG
omarchy-shell h1st0ry3d.osetty.actions audioOutput "LG TV SSCR2"
omarchy-shell h1st0ry3d.osetty.actions refreshAudio
omarchy-shell h1st0ry3d.osetty.actions refresh
omarchy-shell h1st0ry3d.osetty.actions panel
```

`panel` toggles the popup from a keybinding; the shell's own `shell summon` path
only reaches first-party bar widgets.

## Adding another section

Each section is a `PanelSectionHeader` plus rows in the one `Column` in
`Panel.qml`, and a `hl.monitor` (or other `hl.*`) call in a setter. The card
fits the content height, capped by the screen's available card height, so the
usual controls all show without scrolling; sections longer than a full screen
scroll inside.
