import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui

/*
 * Osetty: Omarchy settings from the bar.
 *
 * This is the plugin's first section, Monitor. It reads `hyprctl monitors -j`,
 * so what it shows is what the compositor is actually doing, and it applies
 * changes through `hyprctl eval` (< 0.55 Lua config: `hyprctl keyword` is
 * rejected by the Lua parsers).
 *
 * Changes are runtime only. A monitor rule written here lives until the next
 * `hyprctl reload` or compositor restart, which re-applies ~/.config/hypr/
 * monitors.lua. Persisting a choice means editing that file; this panel does
 * not write user config on its own.
 *
 * Only outputs with an EDID description are offered. A headless output (the
 * STREAM target Sunshine captures) has no description, and re-applying a rule
 * to it would rebuild the capture mode under a live stream.
 */
Panel {
    id: root

    moduleName: "h1st0ry3d.osetty"
    ipcTarget: "h1st0ry3d.osetty"
    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight

    // -- what the compositor reports ----------------------------------------
    property var outputs: []          // physical outputs only
    property string outputName: ""    // the one shown in the panel
    // The display picked with the Display picker, shared by every copy of the
    // panel (bar widget and popup) through the state file: each copy otherwise
    // keeps its own choice, and a save could then write one display's values
    // into another display's block.
    property string selectedOutput: ""
    // The primary display, shared like the picker's choice. The other display
    // mirrors it, or sits beside it in extended mode. Never inferred from the
    // list order.
    property string primaryOutput: ""
    property int modeWidth: 0
    property int modeHeight: 0
    property int modeX: 0
    property int modeY: 0
    property real modeScale: 1
    property int modeHz: 0
    property string cmPreset: "srgb"
    property string pixelFormat: ""
    property real sdrBrightness: 1
    property real sdrSaturation: 1
    // The rest of the SDR -> HDR mapping, and the HDR metadata the display is
    // told. Apart from the white level slider below and the restore button,
    // these have no controls of their own: calibrated values, sent with every
    // HDR rule and written by Save.
    // sdrMinLuminance/sdrMaxLuminance are where SDR black and white land in
    // nits; raising the white slider instead scales the encoded PQ signal, so
    // 1.3 on 250 nits announces a ~2000 nit white. The last three are the
    // display's own peak, full-screen and black levels. A display whose EDID
    // omits them leaves Hyprland announcing a 10000 nit mastering display, which
    // the display then tone-maps into a dull picture.
    //
    // The values are this panel's: a Samsung GQ32Q50RGUXZG (the 32" Q50R),
    // measured at about 310 nits peak and 300 nits full-screen with 5430:1
    // contrast, hence about 0.06 nits of black. It is edge-lit with no local
    // dimming, so its peak and full-screen levels are nearly the same.
    property real sdrMinLuminance: 0.005
    property real sdrMaxLuminance: 250
    property int maxLuminance: 310
    property int maxAvgLuminance: 300
    property real minLuminance: 0.06
    property bool vrrOn: false
    // Two displays: mirror, or extend with this display on one side of the
    // other. Mirrored is the default; the live session decides what the panel
    // shows as soon as it is read.
    property string displayMode: "mirror"
    property string arrangement: "left"
    property var rates: []            // refresh rates offered at this resolution
    property bool loaded: false
    property string problem: ""
    // Every output pactl can switch to: active sinks plus the available but
    // inactive ports of each card. An Nvidia HDA card only exposes the HDMI
    // port of its active profile, so the other connected display is listed as
    // a port whose selection switches the card profile.
    property var audioOutputs: []
    property bool audioLoaded: false
    property bool audioRefreshPending: false
    property string audioProblem: ""
    readonly property bool audioBusy: audioSwitchProcess.running

    readonly property int bitDepth: root.pixelFormat.indexOf("2101010") >= 0 ? 10 : 8

    // The three buttons the panel offers. `cm` has more values than that
    // (wide, dcip3, edid, hdredid); anything that is not HDR reads as SDR here.
    readonly property string hdrMode: {
        if (root.cmPreset === "hdr" || root.cmPreset === "hdredid")
            return "hdr"
        if (root.cmPreset === "auto")
            return "auto"
        return "sdr"
    }

    // What the person picked from those three, or "" while nothing was picked.
    // Hyprland reports the *resolved* preset, so `auto` at 8 bpc reads back as
    // `srgb`; without remembering the choice, a later bit-depth change would
    // quietly turn auto into plain sRGB. The bar widget and the panel are two
    // copies with separate properties, so the choice lives in a small state
    // file and both copies read it.
    // Remembered only to keep `auto` intact: Hyprland reports the resolved
    // preset, so auto@8bpc reads back as `srgb`. It never decides what the panel
    // shows — the compositor does. A choice that outlives a config change was
    // lighting the HDR button while the output was SDR.
    property string cmChoice: ""
    readonly property string selectedMode: root.hdrMode

    // The SDR gamut. `cm` is one field, so an SDR look is a preset too:
    // srgb (accurate), wide (BT.2020 primaries, the saturated one), dcip3,
    // dp3, adobe, edid. Choosing one of these means SDR mode with that gamut.
    property string gamut: "srgb"
    readonly property var gamuts: [
        { id: "srgb", label: "sRGB", tip: "Accurate SDR: no conversion of the primaries" },
        { id: "wide", label: "Wide", tip: "BT.2020 primaries, signalled to the display as BT.2020. A primaries conversion, not a saturation boost" },
        { id: "dcip3", label: "DCI-P3", tip: "DCI-P3 primaries. A conversion, not a saturation boost" },
        { id: "dp3", label: "DP3", tip: "Display P3 primaries (D65 white). A conversion, not a saturation boost" },
        { id: "adobe", label: "Adobe", tip: "Adobe RGB primaries, very wide greens. A conversion, not a saturation boost" },
        { id: "edid", label: "EDID", tip: "Primaries from the display EDID (often inaccurate)" }
    ]
    // The assumed SDR transfer function (`sdr_eotf`). Hyprland does not report
    // it in `hyprctl monitors`, so unlike the gamut it is remembered here and
    // in the state file, and only ever shows what this panel last sent.
    // "default" follows the global render:cm_sdr_eotf.
    property string sdrEotf: "default"
    readonly property var sdrEotfs: [
        { id: "default", label: "Default", tip: "Follow Hyprland's global render:cm_sdr_eotf" },
        { id: "srgb", label: "sRGB", tip: "Treat SDR content as piecewise sRGB" },
        { id: "gamma22", label: "Gamma 2.2", tip: "Treat SDR content as gamma 2.2, darker shadows and more contrast" }
    ]
    // Which gamut button to light up: the saved one while SDR is chosen, else
    // whatever the compositor resolved to when the output is in SDR.
    readonly property string selectedGamut: {
        if (root.cmChoice === "sdr") return root.gamut
        if (root.selectedMode === "sdr") return root.cmPreset
        return ""
    }
    // sdrsaturation/sdrbrightness only exist in the SDR->HDR mapping, so they do
    // nothing on an SDR output and are disabled there instead of looking broken.
    readonly property bool hdrActive: root.cmPreset === "hdr"
        || root.cmPreset === "hdredid"

    readonly property string stateDir: (Quickshell.env("HOME") || "") + "/.local/state/osetty"
    readonly property string stateFile: root.stateDir + "/state.json"

    // Remembered choices, one record per display. A record keeps what the
    // compositor cannot report back (the `auto` choice, sdr_eotf) and the HDR
    // calibration, which belongs to the display. Records live per output so two
    // displays never overwrite each other's.
    property var choiceMap: ({})
    readonly property var sdrGamuts: ["srgb", "wide", "dcip3", "dp3", "adobe", "edid"]
    readonly property var eotfs: ["default", "srgb", "gamma22"]
    // The output whose record was last applied, so switching the picker reloads
    // that display's own choices without re-applying the same record every poll.
    property string choiceAppliedFor: ""

    function choiceFor(name) {
        var key = String(name)
        var rec = root.choiceMap[key]
        if (rec && typeof rec === "object") return rec
        // Records written before per-display state: one record for every output.
        // Only the display the panel shows may take it; another display's block
        // must not inherit choices made for this one.
        var legacy = root.choiceMap[""]
        return legacy && typeof legacy === "object" ? legacy : ({})
    }

    // The record written for this display itself, never another display's.
    function ownChoiceFor(name) {
        var rec = root.choiceMap[String(name)]
        return rec && typeof rec === "object" ? rec : ({})
    }

    function rememberChoice() {
        if (!root.outputName) return
        var next = ({})
        for (var k in root.choiceMap) {
            // The pre-per-display record is not a display; never write it back.
            if (k !== "") next[k] = root.choiceMap[k]
        }
        next[root.outputName] = {
            "hdr": root.cmChoice,
            "gamut": root.gamut,
            "eotf": root.sdrEotf,
            "cal": {
                "sdrMinLuminance": Number(root.sdrMinLuminance),
                "sdrMaxLuminance": Number(root.sdrMaxLuminance),
                "maxLuminance": Number(root.maxLuminance),
                "maxAvgLuminance": Number(root.maxAvgLuminance),
                "minLuminance": Number(root.minLuminance)
            }
        }
        root.choiceMap = next
        root.saveState()
    }

    function applyChoice(name) {
        var rec = root.choiceFor(name)
        if (typeof rec.hdr === "string" && ["auto", "hdr", "sdr"].indexOf(rec.hdr) >= 0)
            root.cmChoice = rec.hdr
        if (typeof rec.gamut === "string" && root.sdrGamuts.indexOf(rec.gamut) >= 0)
            root.gamut = rec.gamut
        if (typeof rec.eotf === "string" && root.eotfs.indexOf(rec.eotf) >= 0)
            root.sdrEotf = rec.eotf
        var cal = rec.cal
        if (cal && typeof cal === "object") {
            if (Number(cal.sdrMinLuminance) > 0) root.sdrMinLuminance = Number(cal.sdrMinLuminance)
            if (Number(cal.sdrMaxLuminance) > 0) root.sdrMaxLuminance = Number(cal.sdrMaxLuminance)
            if (Number(cal.maxLuminance) > 0) root.maxLuminance = Number(cal.maxLuminance)
            if (Number(cal.maxAvgLuminance) > 0) root.maxAvgLuminance = Number(cal.maxAvgLuminance)
            if (Number(cal.minLuminance) > 0) root.minLuminance = Number(cal.minLuminance)
        } else if (rec.hdr === undefined) {
            // A display with no record of its own must not inherit the
            // calibration of the one the panel showed before: those numbers
            // belong to another panel. Neutral values, leaving the metadata
            // fields out, until this display gets its own record.
            root.sdrMinLuminance = 0.005
            root.sdrMaxLuminance = 250
            root.maxLuminance = 0
            root.maxAvgLuminance = 0
            root.minLuminance = 0
        }
        root.choiceAppliedFor = String(name)
    }

    function loadChoice() {
        if (loadProcess.running) return
        loadProcess.running = true
    }

    function saveState() {
        // Fire-and-forget: the choice must survive the copy that handled the
        // click, and a Process object here would need per-copy state. Output
        // names carry no single quotes, so the quoted heredoc-safe string holds.
        var payload = JSON.stringify({ "version": 2, "outputs": root.choiceMap,
                              "selected": root.selectedOutput, "primary": root.primaryOutput })
        Quickshell.execDetached(["bash", "-c",
            "mkdir -p '" + root.stateDir + "' && printf '%s\\n' '" + payload + "' > '"
            + root.stateFile + "'"])
    }

    Process {
        id: loadProcess
        running: false
        command: ["cat", root.stateFile]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: {
                var parsed = null
                try { parsed = JSON.parse(String(text || "")) } catch (e) { parsed = null }
                if (!parsed) return
                if (parsed.version === 2 && parsed.outputs && typeof parsed.outputs === "object") {
                    root.choiceMap = parsed.outputs
                    if (typeof parsed.selected === "string") root.selectedOutput = parsed.selected
                    if (typeof parsed.primary === "string") root.primaryOutput = parsed.primary
                }
                else if (typeof parsed.hdr === "string" || typeof parsed.gamut === "string")
                    // The one-record file of earlier versions: keep it as the
                    // fallback record until each display saves one of its own.
                    root.choiceMap = { "": { "hdr": parsed.hdr, "gamut": parsed.gamut, "eotf": parsed.eotf } }
            }
        }
        // A rule that arrived while the file was being read waits for it, so a
        // bit-depth change on the copy that never clicked HDR still keeps auto.
        onExited: {
            root.stateChecked = true
            // The display this copy shows, whose record was not applied yet.
            if (root.outputName !== "" && root.choiceAppliedFor !== root.outputName) {
                root.applyChoice(root.outputName)
                root.syncChoice()
            }
            if (root.selectedOutput !== "") root.refresh()
            if (root.pendingAfterLoad === null) return
            var next = root.pendingAfterLoad
            root.pendingAfterLoad = null
            root.rule(next)
        }
    }

    readonly property string displayLabel: root.modeWidth + "x" + root.modeHeight
        + "@" + root.modeHz

    readonly property var rateChoices: [30, 45, 60, 120, 144]

    // Every mode the display offers, so a resolution can keep the refresh rate
    // it had and only fall back when that size does not offer it.
    property var modes: []
    readonly property var resolutions: [
        { label: "720p", width: 1280, height: 720 },
        { label: "1080p", width: 1920, height: 1080 },
        { label: "1440p", width: 2560, height: 1440 },
        { label: "4K", width: 3840, height: 2160 }
    ]
    readonly property bool busy: applyProcess.running

    function escapeOutput(name) {
        return String(name).replace(/[\\"]/g, "\\$&")
    }

    // -- reading -------------------------------------------------------------
    function ingest(text) {
        var list = []
        try {
            list = JSON.parse(String(text || ""))
        } catch (e) {
            list = []
        }
        if (!Array.isArray(list)) list = []

        // A headless output has no EDID: Hyprland reports an empty description.
        var physical = list.filter(function(m) {
            return m && m.name && !m.disabled && String(m.description || "") !== ""
        })
        root.outputs = physical

        if (physical.length === 0) {
            root.loaded = false
            root.problem = "No physical output found."
            return
        }

        // The picker's choice wins in every copy; a copy that has not read the
        // state yet falls back to its own display, then to the focused one.
        var chosen = physical[0]
        var wanted = root.selectedOutput !== "" ? root.selectedOutput
            : (root.outputName !== "" ? root.outputName : "")
        var found = false
        for (var i = 0; i < physical.length; i++) {
            if (wanted !== "" && physical[i].name === wanted) {
                chosen = physical[i]
                found = true
            }
        }
        if (!found && wanted === "") {
            for (var f = 0; f < physical.length; f++) {
                if (physical[f].focused) chosen = physical[f]
            }
        }

        root.outputName = chosen.name
        root.selectedOutput = chosen.name
        root.modeWidth = Number(chosen.width) || 0
        root.modeHeight = Number(chosen.height) || 0
        root.modeX = Number(chosen.x) || 0
        root.modeY = Number(chosen.y) || 0
        root.modeScale = Number(chosen.scale) || 1
        root.modeHz = Math.round(Number(chosen.refreshRate) || 0)
        root.cmPreset = String(chosen.colorManagementPreset || "srgb")
        root.pixelFormat = String(chosen.currentFormat || "")
        root.sdrBrightness = Number(chosen.sdrBrightness) || 1
        root.sdrSaturation = Number(chosen.sdrSaturation) || 1
        // SDR black and white in nits are read back only while HDR is running:
        // in SDR they are the untouched defaults, not the mapping to carry into
        // the next HDR rule.
        if (root.hdrActive) {
            if (Number(chosen.sdrMaxLuminance) > 0) root.sdrMaxLuminance = Number(chosen.sdrMaxLuminance)
            if (Number(chosen.sdrMinLuminance) > 0) root.sdrMinLuminance = Number(chosen.sdrMinLuminance)
        }
        root.vrrOn = chosen.vrr === true
        // Mirror or extend, from what the compositor is doing. The display the
        // panel shows is the primary: it is the one the other display mirrors.
        var otherLive = null
        for (var j = 0; j < physical.length; j++) {
            if (physical[j].name !== chosen.name) {
                otherLive = physical[j]
                break
            }
        }
        // A primary that is gone (unplugged) falls back to the display shown.
        var primaryKnown = false
        for (var p = 0; p < physical.length; p++) {
            if (physical[p].name === root.primaryOutput) primaryKnown = true
        }
        if (!primaryKnown) root.primaryOutput = chosen.name
        var chosenMirrors = String(chosen.mirrorOf || "none") !== "none"
        // hyprctl reports the mirror source as a monitor id, not a name.
        var otherMirrors = otherLive && String(otherLive.mirrorOf || "none") === String(chosen.id)
        if (chosenMirrors || otherMirrors) {
            root.displayMode = "mirror"
        } else if (otherLive) {
            root.displayMode = "extend"
            root.arrangement = root.primaryIsLeftOf(otherLive) ? "left" : "right"
        }
        root.modes = root.modesFor(chosen)
        root.rates = root.ratesForMode(chosen.width, chosen.height)
        root.loaded = true
        root.problem = ""
        // The picker moved to another display, or the first read landed after
        // the state file: load that display's own record before showing it, so
        // its `auto` choice and calibration are not the previous display's.
        if (root.stateChecked && root.choiceAppliedFor !== chosen.name) {
            root.applyChoice(chosen.name)
        }
        root.syncChoice()

        // An IPC or click can arrive before the first read lands (a panel copy
        // starts empty). Replay that request against the state just read.
        if (root.deferredRule !== null) {
            var deferred = root.deferredRule
            root.deferredRule = null
            root.rule(deferred)
        }
    }

    // "3840x2160@60.00Hz" -> { width, height, hz }. Duplicates are dropped: the
    // same size and rate can appear twice with different timings.
    function modesFor(output) {
        var list = output.availableModes || []
        var out = []
        for (var i = 0; i < list.length; i++) {
            var parts = String(list[i]).match(/^(\d+)x(\d+)@([0-9.]+)Hz$/)
            if (!parts) continue
            var w = parseInt(parts[1], 10)
            var h = parseInt(parts[2], 10)
            var hz = Math.round(parseFloat(parts[3]))
            if (!isFinite(hz)) continue
            var seen = false
            for (var k = 0; k < out.length; k++) {
                if (out[k].width === w && out[k].height === h && out[k].hz === hz) {
                    seen = true
                    break
                }
            }
            if (!seen) out.push({ width: w, height: h, hz: hz })
        }
        return out
    }

    // Only the rates offered at one resolution: a display can expose 144 Hz at
    // 1440p and nothing above 60 at 4K, and a mode string with a rate it does
    // not support is silently ignored.
    function ratesForMode(width, height) {
        var seen = []
        for (var i = 0; i < root.modes.length; i++) {
            var m = root.modes[i]
            if (m.width !== width || m.height !== height) continue
            if (seen.indexOf(m.hz) >= 0) continue
            seen.push(m.hz)
        }
        seen.sort(function(a, b) { return a - b })
        return seen
    }

    function resolutionAvailable(width, height) {
        return root.ratesForMode(width, height).length > 0
    }

    // Keep the current rate when the new size offers it, else the fastest it has.
    function rateForSize(width, height) {
        var offered = root.ratesForMode(width, height)
        if (offered.length === 0) return 0
        if (offered.indexOf(root.modeHz) >= 0) return root.modeHz
        return offered[offered.length - 1]
    }

    function rateAvailable(hz) {
        return root.rates.indexOf(hz) >= 0
    }

    function refresh() {
        if (monitorsProcess.running) return
        monitorsProcess.running = true
    }

    Process {
        id: monitorsProcess
        running: false
        command: ["hyprctl", "monitors", "all", "-j"]
        stdout: StdioCollector {
            waitForEnd: true
            onStreamFinished: root.ingest(String(text || ""))
        }
        onExited: function(code) {
            if (code !== 0) {
                root.loaded = false
                root.problem = "hyprctl monitors failed."
            }
        }
    }

    // -- writing -------------------------------------------------------------
    /*
     * One rule, always complete. Re-applying a monitor rule replaces it, so a
     * rule that named only `cm` would drop mode, position, scale and VRR from
     * the display and move the desktop. Every field the panel knows is sent.
     */
    // `auto` is the only preset whose text cannot be read back (8 bpc resolves to
    // srgb, 10 bpc to wide), so it is kept while the display is on one of those.
    // Everything else follows the compositor, so a config change or another
    // client's rule immediately shows up as the truth in the panel.
    function syncChoice() {
        var live = root.hdrMode
        if (live === "sdr" && root.cmChoice === "auto"
                && (root.cmPreset === "srgb" || root.cmPreset === "wide")) {
            return
        }
        if (root.cmChoice !== live) root.cmChoice = live
    }

    function rule(overrides) {
        var o = overrides || {}
        // No state yet: remember what was asked and apply it once the read lands.
        if (root.outputName === "") {
            root.deferredRule = o
            root.refresh()
            return
        }
        // The saved HDR choice has not been read yet on this copy: read it, then
        // come back with the same request.
        if (!root.stateChecked) {
            root.pendingAfterLoad = o
            root.loadChoice()
            return
        }
        var bit = o.bitdepth !== undefined ? o.bitdepth : root.bitDepth
        // The live preset, not the three-button view of it: `wide`, `dcip3` and
        // the rest must survive a bit-depth or refresh change. Only an explicit
        // HDR choice rewrites it.
        var cm = o.cm !== undefined ? o.cm
            : root.cmChoice === "auto" ? "auto"
            // Both HDR presets are the remembered "hdr" choice; the live
            // primaries variant (hdr vs hdredid) must survive slider moves.
            : root.cmChoice === "hdr" ? (root.cmPreset === "hdredid" ? "hdredid" : "hdr")
            : root.cmChoice === "sdr" ? root.gamut
            : root.cmPreset
        var brightness = o.sdrbrightness !== undefined ? o.sdrbrightness : root.sdrBrightness
        var saturation = o.sdrsaturation !== undefined ? o.sdrsaturation : root.sdrSaturation
        var vrr = o.vrr !== undefined ? o.vrr : root.vrrOn
        // HDR-only fields, so they are named when HDR is chosen and left out of
        // an SDR rule. `hdrDefaults` leaves them out in HDR too, for a reset to
        // the compositor's own mapping.
        var hdrFields = o.hdrDefaults ? "" : root.hdrFields(cm)
        var mode = o.mode !== undefined ? o.mode
            : root.modeWidth + "x" + root.modeHeight + "@" + root.modeHz
        var position = o.position !== undefined ? o.position
            : root.modeX + "x" + root.modeY
        // `mirror` is sent only when an action changes it. Hyprland keeps the
        // existing mirror when the field is omitted, so a slider move on the
        // mirrored display cannot silently undo the mirror.
        var mirror = o.mirror !== undefined ? String(o.mirror) : null

        var expr = 'hl.monitor({ output = "' + root.escapeOutput(root.outputName)
            + '", mode = "' + mode
            + '", position = "' + position
            + '", scale = ' + root.modeScale
            + ', bitdepth = ' + bit
            + ', cm = "' + cm + '"'
            + ', sdrbrightness = ' + Number(brightness).toFixed(2)
            + ', sdrsaturation = ' + Number(saturation).toFixed(2)
            + ', vrr = ' + (vrr ? 1 : 0)
            + ', sdr_eotf = "' + root.sdrEotf + '"'
            + root.hdrSupportInline(cm)
            + (mirror !== null ? ', mirror = "' + root.escapeOutput(mirror) + '"' : '')
            + hdrFields
            + ' })'

        root.sendRule(expr)
    }

    function sendRule(expr) {
        if (applyProcess.running) {
            root.pendingExprs.push(expr)
            return
        }
        applyProcess.command = ["hyprctl", "eval", expr]
        applyProcess.running = true
    }

    function inlineHdrFields(cm, cal) {
        var lines = root.hdrFieldLines(cm, cal)
        var out = ""
        for (var i = 0; i < lines.length; i++) out += ", " + lines[i]
        return out
    }

    // Hyprland 0.57 on NVIDIA can start an HDR-capable display black (or drop
    // the signal) when a saved rule leaves HDR support on auto while asking for
    // SDR. An explicit SDR preset turns HDR support off for that rule; HDR and
    // auto put it back on auto (0), so the display follows its EDID again.
    function supportsHdrOutput(cm) {
        return cm === "auto" || cm === "hdr" || cm === "hdredid"
    }

    function hdrSupportLine(cm) {
        return "supports_hdr = " + (root.supportsHdrOutput(cm) ? "0" : "-1")
    }

    function hdrSupportInline(cm) {
        return ", supports_hdr = " + (root.supportsHdrOutput(cm) ? "0" : "-1")
    }

    function isPrimary(name) {
        return String(name) === root.primaryOutput
    }

    // The primary display as the compositor reports it.
    function primaryMonitor() {
        for (var i = 0; i < root.outputs.length; i++) {
            if (root.outputs[i].name === root.primaryOutput) return root.outputs[i]
        }
        return null
    }

    function primaryIsLeftOf(other) {
        var primary = root.primaryMonitor()
        if (!primary || !other) return true
        return (Number(primary.x) || 0) <= (Number(other.x) || 0)
    }

    // The other physical display, for mirror and arrangement.
    function otherOutput() {
        for (var i = 0; i < root.outputs.length; i++) {
            if (root.outputs[i].name !== root.outputName) return root.outputs[i]
        }
        return null
    }

    // Mirror and arrangement need the current geometry, and the panel only
    // polls its list while it is open: fetch a fresh list, then run `then`.
    property var pendingAfterOutputs: null

    function withFreshOutputs(then) {
        root.pendingAfterOutputs = then
        if (outputsProcess.running) return
        outputsProcess.running = true
    }

    // The state file is the one place every copy agrees on; read it with the
    // monitor list so an action never acts on this copy's stale selection.
    function adoptSelection(stateText) {
        var parsed = null
        try { parsed = JSON.parse(String(stateText || "")) } catch (e) { parsed = null }
        if (!parsed) return
        if (typeof parsed.selected === "string" && parsed.selected !== "") {
            root.selectedOutput = parsed.selected
            root.outputName = parsed.selected
        }
        if (typeof parsed.primary === "string" && parsed.primary !== "")
            root.primaryOutput = parsed.primary
    }

    Process {
        id: outputsProcess
        command: ["bash", "-c",
            "cat '" + root.stateFile + "' 2>/dev/null; printf '\\n__OSETTY_STATE__\\n'; hyprctl monitors all -j"]
        stdout: StdioCollector {
            id: outputsText
            waitForEnd: true
        }
        onExited: function(code) {
            var marker = "__OSETTY_STATE__"
            var text = String(outputsText.text || "")
            var split = text.indexOf(marker)
            var stateText = split >= 0 ? text.substring(0, split) : ""
            var monitorsText = split >= 0 ? text.substring(split + marker.length) : text
            root.adoptSelection(stateText)
            var list = []
            try { list = JSON.parse(monitorsText) } catch (e) { list = [] }
            if (Array.isArray(list)) {
                root.outputs = list.filter(function(m) {
                    return m && m.name && !m.disabled && String(m.description || "") !== ""
                })
            }
            var then = root.pendingAfterOutputs
            root.pendingAfterOutputs = null
            if (then) then()
        }
    }

    // hyprctl reports `mirrorOf` as a monitor id ("0") or "none"; a saved rule
    // wants the name. An id that matches no connected display is dropped rather
    // than written.
    function mirrorName(value) {
        var v = String(value === undefined || value === null ? "" : value)
        if (v === "" || v === "none") return ""
        for (var i = 0; i < root.outputs.length; i++) {
            if (String(root.outputs[i].id) === v) return root.outputs[i].name
        }
        return ""
    }

    readonly property bool canArrange: root.outputs.length > 1

    // A rule for any display (including the primary, which may not be the one
    // the panel is showing), from its live values with only position and mirror
    // overridden. Returns the expression so layout changes can send several in
    // one eval.
    function applyFor(monitor, overrides) {
        if (!monitor) return ""
        var o = overrides || {}
        var rec = root.ownChoiceFor(monitor.name)
        var eotf = typeof rec.eotf === "string" ? rec.eotf : "default"
        var cm = String(monitor.colorManagementPreset || "srgb")
        var cal = rec.cal && typeof rec.cal === "object" ? rec.cal : {
            "sdrMinLuminance": Number(monitor.sdrMinLuminance),
            "sdrMaxLuminance": Number(monitor.sdrMaxLuminance),
            "maxLuminance": 0,
            "maxAvgLuminance": 0,
            "minLuminance": 0
        }
        var mirror = o.mirror !== undefined ? String(o.mirror)
            : root.mirrorName(monitor.mirrorOf)
        var position = o.position !== undefined ? o.position
            : (Number(monitor.x) || 0) + "x" + (Number(monitor.y) || 0)
        return 'hl.monitor({ output = "' + root.escapeOutput(monitor.name)
            + '", mode = "' + root.modeStringFor(monitor)
            + '", position = "' + position
            + '", scale = ' + (Number(monitor.scale) || 1)
            + ', bitdepth = ' + (String(monitor.currentFormat || "").indexOf("2101010") >= 0 ? 10 : 8)
            + ', cm = "' + cm + '"'
            + ', sdrbrightness = ' + (Number(monitor.sdrBrightness) || 1).toFixed(2)
            + ', sdrsaturation = ' + (Number(monitor.sdrSaturation) || 1).toFixed(2)
            + ', vrr = ' + (monitor.vrr === true ? 1 : 0)
            + ', sdr_eotf = "' + eotf + '"'
            + root.hdrSupportInline(cm)
            + ', mirror = "' + root.escapeOutput(mirror) + '"'
            + root.inlineHdrFields(cm, cal)
            + ' })'
    }

    function otherThan(name) {
        for (var i = 0; i < root.outputs.length; i++) {
            if (root.outputs[i].name !== String(name)) return root.outputs[i]
        }
        return null
    }

    // Mirror: the primary stays as it is and the other display mirrors it,
    // whichever of them the panel happens to be showing. Both rules travel in
    // one `hyprctl eval`, like Omarchy's own monitor layout script: two evals
    // make the displays pass through a half-moved state, where they overlap or
    // stop mirroring for a frame and Hyprland warns about the overlap.
    function applyMirror() {
        var primary = root.primaryMonitor()
        var other = primary ? root.otherThan(primary.name) : null
        if (!primary || !other) return
        root.displayMode = "mirror"
        root.runLayoutEvals([
            root.applyFor(primary, { mirror: "" }) + " "
                + root.applyFor(other, { mirror: primary.name })
        ])
    }

    function setPrimary(name) {
        if (!root.outputName) return
        var wanted = String(name)
        var previous = root.primaryOutput
        if (wanted === previous) return
        root.primaryOutput = wanted
        root.saveState()
        root.withFreshOutputs(function() {
            if (root.outputs.length < 2) return
            if (root.displayMode === "mirror") {
                var primary = root.primaryMonitor()
                var other = primary ? root.otherThan(primary.name) : null
                if (!primary || !other) return
                root.displayMode = "mirror"
                // Hyprland refuses to make a display mirror the one that is
                // currently mirroring it until the old mirror is cleared.
                // First clear it in one eval with a side-by-side position so
                // the displays never overlap, then set the new mirror.
                if (previous !== "" && other.name === previous) {
                    var slot = root.logicalWidthOf(primary)
                    var first = root.applyFor(primary, { mirror: "", position: "0x0" })
                        + " " + root.applyFor(other, { mirror: "", position: slot + "x0" })
                    root.runLayoutEvals([
                        first,
                        root.applyFor(other, { mirror: primary.name, position: "0x0" })
                    ])
                } else {
                    root.applyMirror()
                }
            } else {
                root.applyArrangement(root.arrangement)
            }
        })
    }

    // Mirror: this display stays as it is and the other one mirrors it. Extend:
    // side by side, this display as the primary on the chosen side.
    function setDisplayMode(mode) {
        root.withFreshOutputs(function() {
            if (root.outputs.length < 2) return
            if (mode === "mirror") root.applyMirror()
            else root.applyArrangement(root.arrangement)
        })
    }

    function setArrangement(side) {
        if (side !== "left" && side !== "right") return
        root.arrangement = side
        root.withFreshOutputs(function() {
            if (root.outputs.length < 2 || root.displayMode !== "extend") return
            root.applyArrangement(side)
        })
    }

    // Logical widths, since a position is in logical pixels after the scale.
    function logicalWidthOf(monitor) {
        return Math.round(Number(monitor.width) / (Number(monitor.scale) || 1))
    }

    function layoutsOverlap(a, b) {
        if (!a || !b) return false
        var a0 = Number(a.x) || 0, a1 = a0 + root.logicalWidthOf(a)
        var b0 = Number(b.x) || 0, b1 = b0 + root.logicalWidthOf(b)
        return a0 < b1 && b0 < a1
    }

    // A reset can leave the two displays on the same spot: the reset one falls
    // back to automatic placement while the other keeps its explicit position,
    // and Hyprland warns that they overlap. Only in that case is the layout put
    // right (side by side, current mode); a valid layout is left untouched, so a
    // reset never moves the other display.
    function normalizeLayout() {
        if (root.outputs.length < 2) return
        if (!root.layoutsOverlap(root.outputs[0], root.outputs[1])) return
        root.applyArrangement(root.arrangement)
    }

    // Extended: the primary on the chosen side, the other display beside it.
    function applyArrangement(side) {
        var primary = root.primaryMonitor()
        var other = primary ? root.otherThan(primary.name) : null
        if (!primary || !other) return
        root.displayMode = "extend"
        root.arrangement = side
        var primaryWidth = Math.round(Number(primary.width) / (Number(primary.scale) || 1))
        var otherWidth = Math.round(Number(other.width) / (Number(other.scale) || 1))
        var primaryPosition = side === "left" ? "0x0" : otherWidth + "x0"
        var otherPosition = side === "left" ? primaryWidth + "x0" : "0x0"
        root.runLayoutEvals([
            root.applyFor(primary, { mirror: "", position: primaryPosition }) + " "
                + root.applyFor(other, { mirror: "", position: otherPosition })
        ])
    }

    // A layout change moves or resizes the outputs, which makes their layer
    // surfaces reconfigure. Close the panel and let its fade-out finish before
    // touching the monitors: Qt Wayland can crash while reconfiguring a mapped
    // window during an output change. Calls with the panel closed (IPC) run at
    // once; each entry is one `hyprctl eval`.
    property var pendingLayoutEvals: []

    function runLayoutEvals(evals) {
        if (!evals || evals.length === 0) return
        if (root.opened) {
            root.pendingLayoutEvals = evals
            root.close()
            layoutCloseTimer.restart()
            return
        }
        for (var i = 0; i < evals.length; i++) root.sendRule(evals[i])
    }

    Timer {
        id: layoutCloseTimer
        interval: 200
        repeat: false
        onTriggered: {
            // Do not move outputs under a panel reopened during the wait.
            if (root.opened) {
                layoutCloseTimer.restart()
                return
            }
            var evals = root.pendingLayoutEvals
            root.pendingLayoutEvals = []
            for (var i = 0; i < evals.length; i++) root.sendRule(evals[i])
        }
    }

    // Rules wait here when another is already running. Several registers can be
    // queued at once (extend writes one rule per display), so this is a queue:
    // a single slot silently dropped the first rule and left layouts overlapping.
    property var pendingExprs: []
    property var deferredRule: null
    property bool stateChecked: false
    property var pendingAfterLoad: null

    Process {
        id: applyProcess
        running: false
        property string failure: ""
        stdout: StdioCollector { waitForEnd: true }
        stderr: StdioCollector {
            waitForEnd: true
            onStreamFinished: applyProcess.failure = String(text || "").trim()
        }
        onExited: function(code) {
            if (code !== 0) {
                root.problem = applyProcess.failure !== ""
                    ? applyProcess.failure : "Hyprland refused the monitor rule."
            } else {
                root.problem = ""
            }
            if (root.pendingExprs.length > 0) {
                var next = root.pendingExprs.shift()
                applyProcess.command = ["hyprctl", "eval", next]
                applyProcess.running = true
                return
            }
            settle.restart()
        }
    }

    // A rule lands a frame later; reading too early shows the old values and
    // the buttons snap back under the pointer.
    Timer {
        id: settle
        interval: 300
        repeat: false
        onTriggered: root.refresh()
    }

    // Dragging a slider would otherwise send one rule per pixel of travel.
    Timer {
        id: sliderSettle
        interval: 180
        repeat: false
        onTriggered: root.rule({})
    }

    function setHdr(mode) {
        root.cmChoice = mode
        // The SDR button is the default SDR look: sRGB, whatever gamut was
        // picked last. The Colour space row still picks the others directly.
        if (mode === "sdr") root.gamut = "srgb"
        root.rememberChoice()
        if (mode === "hdr") { root.cmPreset = "hdr"; root.rule({ cm: "hdr" }) }
        else if (mode === "auto") { root.cmPreset = "auto"; root.rule({ cm: "auto" }) }
        else { root.cmPreset = "srgb"; root.rule({ cm: "srgb" }) }
    }

    function setGamut(gamut) {
        root.gamut = gamut
        root.cmChoice = "sdr"
        root.cmPreset = gamut
        root.rememberChoice()
        root.rule({ cm: gamut })
    }

    // The assumed SDR transfer function. Sent with every rule (see rule());
    // the preset does not change, only how untagged SDR surfaces are read.
    function setSdrEotf(mode) {
        if (["default", "srgb", "gamma22"].indexOf(mode) < 0) return
        root.sdrEotf = mode
        root.rememberChoice()
        root.rule({})
    }

    function setBitDepth(bits) {
        root.pixelFormat = bits === 10 ? "XBGR2101010" : "XRGB8888"
        root.rule({ bitdepth: bits })
    }

    // Which primaries the HDR image is encoded in. "hdr" uses BT.2020 and
    // leaves the mapping to the display; "hdredid" uses the primaries from
    // the display's EDID and maps in the compositor. They differ only where
    // the display mishandles one of them: a TV that treats a PC signal as
    // Rec.709 whatever the flag says shows the BT.2020 encoding washed out,
    // saturation slider or not, while the EDID encoding lands as sent. The
    // remembered choice stays plain "hdr"; the variant is the live preset,
    // which rule() preserves above.
    function setHdrPrimaries(mode) {
        if (mode !== "hdr" && mode !== "hdredid") return
        root.cmChoice = "hdr"
        root.cmPreset = mode
        root.rememberChoice()
        root.rule({ cm: mode })
    }

    // SDR white in nits: where SDR white lands in the HDR image. The slider
    // above it multiplies the encoded signal instead, so this is the level
    // to raise (toward this set's 300 nit full-screen) when the HDR desktop
    // is dimmer than SDR was.
    function setSdrWhiteLevel(nits) {
        root.sdrMaxLuminance = Math.max(80, Math.min(400, Number(nits) || 250))
        root.rule({})
    }

    // Back to the system's own defaults for this display, split by mode.
    //
    // SDR: drop this display's saved block and remembered record, then reload,
    // so Omarchy's monitor panel and Hyprland's defaults apply: no value of this
    // panel's is used.
    //
    // HDR: same cleanup, but HDR has to be switched back on by hand, since a
    // reload lands on SDR. The rule sent afterwards names only `cm = "hdr"` and
    // the sliders at 1.00 and leaves the nits and metadata out, so the mapping
    // is Hyprland's own default rather than any number from here.
    property string resetTarget: ""

    function restoreDefaults() {
        if (!root.loaded) return
        root.resetTarget = "sdr"
        root.removeChoiceAndBlock()
    }

    function restoreHdrDefaults() {
        if (!root.loaded) return
        root.resetTarget = "hdr"
        root.removeChoiceAndBlock()
    }

    function removeChoiceAndBlock() {
        root.withFreshOutputs(function() {
            if (!root.outputName) return
            var next = ({})
            for (var k in root.choiceMap) {
                if (k !== root.outputName) next[k] = root.choiceMap[k]
            }
            root.choiceMap = next
            root.saveState()
            resetRead.running = true
        })
    }

    // The panel's own properties, back to untouched defaults, for the display
    // that no longer has a record of its own.
    function clearPanelChoice() {
        root.cmChoice = ""
        root.gamut = "srgb"
        root.sdrEotf = "default"
        root.sdrBrightness = 1
        root.sdrSaturation = 1
        root.sdrMinLuminance = 0.005
        root.sdrMaxLuminance = 250
        root.maxLuminance = 0
        root.maxAvgLuminance = 0
        root.minLuminance = 0
        root.choiceAppliedFor = ""
    }

    Process {
        id: resetRead
        running: false
        // File, shared state and the live monitor list in one run: the other
        // displays' blocks are rebuilt from what they run now, so the reload
        // after writing cannot change them.
        command: ["bash", "-c",
            "cat '" + root.savePath + "' 2>/dev/null"
            + "; printf '\\n__OSETTY_STATE__\\n'; cat '" + root.stateFile + "' 2>/dev/null"
            + "; printf '\\n__OSETTY_MONITORS__\\n'; hyprctl monitors all -j"]
        stdout: StdioCollector {
            id: resetFile
            waitForEnd: true
        }
        onExited: function(code) {
            var stateMarker = "__OSETTY_STATE__"
            var monitorMarker = "__OSETTY_MONITORS__"
            var text = String(resetFile.text || "")
            var monitorsAt = text.indexOf(monitorMarker)
            var beforeMonitors = monitorsAt >= 0 ? text.substring(0, monitorsAt) : text
            var monitorsText = monitorsAt >= 0 ? text.substring(monitorsAt + monitorMarker.length) : ""
            var stateAt = beforeMonitors.indexOf(stateMarker)
            var fileText = stateAt >= 0 ? beforeMonitors.substring(0, stateAt) : beforeMonitors
            var stateText = stateAt >= 0 ? beforeMonitors.substring(stateAt + stateMarker.length) : ""
            root.adoptSelection(stateText)
            var list = []
            try { list = JSON.parse(monitorsText) } catch (e) { list = [] }
            if (Array.isArray(list) && list.length > 0) {
                root.outputs = list.filter(function(m) {
                    return m && m.name && !m.disabled && String(m.description || "") !== ""
                })
            }
            root.writeDefaults(fileText)
        }
    }

    // Write the file without this display's block, keeping every other block,
    // then reload so the system's defaults apply to it again.
    function writeDefaults(existingText) {
        // Every connected display but the one being reset, from its live values;
        // only a display that is not connected keeps its old block. Keeping the
        // file text of a connected display would apply whatever it said last,
        // which is how a reset here could turn the other display to SDR.
        var kept = []
        var connected = {}
        for (var i = 0; i < root.outputs.length; i++) {
            var monitor = root.outputs[i]
            if (monitor.name === root.outputName) {
                connected[monitor.name] = true
                continue
            }
            // A display that mirrored the one being reset would reload pointing
            // at a display with no rule left, and share its position until then.
            kept.push(root.mirrorName(monitor.mirrorOf) === root.outputName
                ? root.blockForOutput(monitor, { "mirror": "" })
                : root.blockForOutput(monitor))
            connected[monitor.name] = true
        }
        var preserved = root.preservedBlocks(existingText)
        for (var name in preserved) {
            if (!connected[name]) {
                kept.push(preserved[name])
                connected[name] = true
            }
        }
        var text = "-- Written by Osetty's Save button: one rule per display, re-applied on\n"
            + "-- every Hyprland start. Saving keeps the other displays' blocks.\n"
        if (kept.length > 0) text += "\n" + kept.join("\n\n") + "\n"
        var dir = root.savePath.replace(/\/[^/]*$/, "")
        var script = "mkdir -p '" + dir + "' && cat > '" + root.savePath + "' <<'OSETTY_EOF'\n"
            + text + "OSETTY_EOF\n"
        saveProcess.command = ["bash", "-c", script]
        saveProcess.running = true
    }

    // HDR after a reset: the mapping on Hyprland's defaults. `hdrDefaults` keeps
    // the nits and metadata fields out of the rule, so nothing here overrides
    // the compositor's own values.
    function applyHdrDefaultMapping() {
        root.sdrBrightness = 1
        root.sdrSaturation = 1
        root.sdrMinLuminance = 0.2
        root.sdrMaxLuminance = 80
        root.maxLuminance = 0
        root.maxAvgLuminance = 0
        root.minLuminance = 0
        root.gamut = "srgb"
        root.cmChoice = "hdr"
        root.cmPreset = "hdr"
        root.rule({ cm: "hdr", sdrbrightness: 1, sdrsaturation: 1, hdrDefaults: true })
    }

    /*
     * Saving writes ~/.config/hypr/osetty.lua, which monitors.lua requires last
     * (pcall, so the file can be missing). The panel never rewrites monitors.lua
     * itself: that file is the user's, chezmoi-managed and carrying other
     * people's blocks.
     *
     * The file holds one rule per display. Hyprland reloads the config when it
     * is saved, and a rule that named one display would put every other one back
     * on defaults, so Save writes the current display's values as edited and the
     * live values of every other connected display. A block for a display that
     * is not connected right now is kept as it was, so its settings survive an
     * unplug.
     */
    readonly property string savePath: (Quickshell.env("HOME") || "") + "/.config/hypr/osetty.lua"
    property string saveStatus: ""

    function cmToSave() {
        // `auto` cannot be read back (it resolves to srgb at 8 bpc, wide at 10),
        // so it is kept from the choice; everything else is saved as it runs.
        if (root.cmChoice === "auto") return "auto"
        return root.cmPreset
    }

    // "preferred" when the display runs the first mode it offers. For a display
    // other than the one the panel shows, from hyprctl's own mode list.
    function modeStringFor(monitor) {
        var hz = Math.round(Number(monitor.refreshRate) || 0)
        var first = String((monitor.availableModes || [])[0] || "")
        var pref = first.match(/^(\d+)x(\d+)@([\d.]+)Hz$/)
        if (pref && Number(pref[1]) === Number(monitor.width)
                && Number(pref[2]) === Number(monitor.height)
                && Math.round(Number(pref[3])) === hz) {
            return "preferred"
        }
        return Number(monitor.width) + "x" + Number(monitor.height) + "@" + hz
    }

    // The HDR nits and metadata for one rule, as Lua field lines. Only for an
    // HDR preset: the metadata is only sent in HDR, and the SDR black and white
    // levels only shape SDR content inside an HDR image. Callers pass the
    // calibration of the display the rule is for, never another display's.
    function hdrFieldLines(cm, cal) {
        if (cm !== "hdr" && cm !== "hdredid") return []
        var lines = []
        if (Number(cal.sdrMinLuminance) > 0)
            lines.push("sdr_min_luminance = " + Number(cal.sdrMinLuminance).toFixed(3))
        if (Number(cal.sdrMaxLuminance) > 0)
            lines.push("sdr_max_luminance = " + Math.round(cal.sdrMaxLuminance))
        if (Number(cal.maxLuminance) > 0)
            lines.push("max_luminance = " + Math.round(cal.maxLuminance))
        if (Number(cal.maxAvgLuminance) > 0)
            lines.push("max_avg_luminance = " + Math.round(cal.maxAvgLuminance))
        if (Number(cal.minLuminance) > 0)
            lines.push("min_luminance = " + Number(cal.minLuminance).toFixed(3))
        return lines
    }

    function ruleBlock(fields) {
        return "hl.monitor({\n  " + fields.join(",\n  ") + "\n})"
    }

    // The panel's values for the display it shows.
    function blockForCurrent() {
        var cm = root.cmToSave()
        var cal = {
            "sdrMinLuminance": root.sdrMinLuminance,
            "sdrMaxLuminance": root.sdrMaxLuminance,
            "maxLuminance": root.maxLuminance,
            "maxAvgLuminance": root.maxAvgLuminance,
            "minLuminance": root.minLuminance
        }
        var fields = [
            "output = \"" + root.escapeOutput(root.outputName) + "\"",
            "mode = \"" + root.modeToSave() + "\"",
            "position = \"" + root.modeX + "x" + root.modeY + "\"",
            "scale = " + root.modeScale,
            "bitdepth = " + root.bitDepth,
            "cm = \"" + cm + "\"",
            "sdrbrightness = " + Number(root.sdrBrightness).toFixed(2),
            "sdrsaturation = " + Number(root.sdrSaturation).toFixed(2),
            "vrr = " + (root.vrrOn ? 1 : 0),
            "sdr_eotf = \"" + root.sdrEotf + "\"",
            root.hdrSupportLine(cm)
        ]
        // A display that mirrors another keeps doing so after a reload.
        for (var i = 0; i < root.outputs.length; i++) {
            if (root.outputs[i].name !== root.outputName) continue
            var source = root.mirrorName(root.outputs[i].mirrorOf)
            if (source !== "")
                fields.push("mirror = \"" + root.escapeOutput(source) + "\"")
        }
        return root.ruleBlock(fields.concat(root.hdrFieldLines(cm, cal)))
    }

    // A display the panel does not show: what it runs right now, so putting it
    // back changes nothing. Its own record may only restore `auto`, which the
    // compositor cannot report back; it never switches the display to another
    // preset, because a save must not change a display the panel is not on.
    function blockForOutput(monitor, overrides) {
        var o = overrides || {}
        var rec = root.ownChoiceFor(monitor.name)
        var live = String(monitor.colorManagementPreset || "srgb")
        var cm = live
        if (rec.hdr === "auto" && (live === "srgb" || live === "wide")) cm = "auto"
        var eotf = (typeof rec.eotf === "string" && root.eotfs.indexOf(rec.eotf) >= 0)
            ? rec.eotf : "default"
        // Its own calibration when remembered, else what it is running, never
        // the panel's display's numbers.
        var cal = rec.cal && typeof rec.cal === "object" ? rec.cal : {
            "sdrMinLuminance": Number(monitor.sdrMinLuminance),
            "sdrMaxLuminance": Number(monitor.sdrMaxLuminance)
        }
        var fields = [
            "output = \"" + root.escapeOutput(monitor.name) + "\"",
            "mode = \"" + root.modeStringFor(monitor) + "\"",
            "position = \"" + (Number(monitor.x) || 0) + "x" + (Number(monitor.y) || 0) + "\"",
            "scale = " + (Number(monitor.scale) || 1),
            "bitdepth = " + (String(monitor.currentFormat || "").indexOf("2101010") >= 0 ? 10 : 8),
            "cm = \"" + cm + "\"",
            "sdrbrightness = " + Number(Number(monitor.sdrBrightness) || 1).toFixed(2),
            "sdrsaturation = " + Number(Number(monitor.sdrSaturation) || 1).toFixed(2),
            "vrr = " + (monitor.vrr === true ? 1 : 0),
            "sdr_eotf = \"" + eotf + "\"",
            root.hdrSupportLine(cm)
        ]
        // A display that mirrors another keeps doing so after a reload.
        var mirrored = o.mirror !== undefined ? String(o.mirror) : root.mirrorName(monitor.mirrorOf)
        if (mirrored !== "")
            fields.push("mirror = \"" + root.escapeOutput(mirrored) + "\"")
        return root.ruleBlock(fields.concat(root.hdrFieldLines(cm, cal)))
    }

    // Blocks already in the file, by display, for those not connected now.
    function preservedBlocks(text) {
        var out = {}
        var re = /hl\.monitor\(\s*\{[\s\S]*?\}\)/g
        var match
        while ((match = re.exec(String(text || ""))) !== null) {
            var name = match[0].match(/output\s*=\s*"([^"]+)"/)
            if (name) out[name[1]] = match[0]
        }
        return out
    }

    // The nits and metadata fields of an HDR rule, as Lua. Empty for any other
    // preset: the display metadata is only sent in HDR, and the SDR black and
    // white levels only shape SDR content inside an HDR image.
    function hdrFields(cm) {
        if (cm !== "hdr" && cm !== "hdredid") return ""
        return ', sdr_min_luminance = ' + Number(root.sdrMinLuminance).toFixed(3)
            + ', sdr_max_luminance = ' + Math.round(root.sdrMaxLuminance)
            + ', max_luminance = ' + root.maxLuminance
            + ', max_avg_luminance = ' + root.maxAvgLuminance
            + ', min_luminance = ' + Number(root.minLuminance).toFixed(3)
    }

    // "preferred" unless the panel is on a mode the display does not prefer, so a
    // saved file keeps following the display for the common case.
    function modeToSave() {
        var first = root.modes.length > 0 ? root.modes[0] : null
        if (first && first.width === root.modeWidth && first.height === root.modeHeight
                && first.hz === root.modeHz) {
            return "preferred"
        }
        return root.modeWidth + "x" + root.modeHeight + "@" + root.modeHz
    }

    // Read first: the file's other displays' blocks are kept, so saving one
    // display cannot reset another.
    function saveSettings() {
        if (!root.loaded || saveProcess.running || readSaveProcess.running) return
        readSaveProcess.running = true
    }

    function writeSettings(existingText) {
        // The panel's display gets its record here too, so a save keeps its
        // `auto` choice and calibration for the next time it is shown.
        root.rememberChoice()
        var connected = {}
        var blocks = []
        blocks.push(root.blockForCurrent())
        connected[root.outputName] = true
        for (var i = 0; i < root.outputs.length; i++) {
            var monitor = root.outputs[i]
            if (connected[monitor.name]) continue
            blocks.push(root.blockForOutput(monitor))
            connected[monitor.name] = true
        }
        // A display that is not connected now keeps the block it had.
        var preserved = root.preservedBlocks(existingText)
        for (var name in preserved) {
            if (!connected[name]) {
                blocks.push(preserved[name])
                connected[name] = true
            }
        }
        var text = "-- Written by Osetty's Save button: one rule per display, re-applied on\n"
            + "-- every Hyprland start. Saving keeps the other displays' blocks.\n"
            + blocks.join("\n\n") + "\n"
        var dir = root.savePath.replace(/\/[^/]*$/, "")
        // The body has no single quotes, so a quoted heredoc is safe.
        var script = "mkdir -p '" + dir + "' && cat > '" + root.savePath + "' <<'OSETTY_EOF'\n"
            + text + "OSETTY_EOF\n"
        saveProcess.command = ["bash", "-c", script]
        saveProcess.running = true
    }

    Process {
        id: readSaveProcess
        running: false
        // The file and the live monitor list in one run: the other displays'
        // blocks are built from what is actually running now, with no separate
        // poll that could be stale or land on another copy of the widget.
        command: ["bash", "-c",
            "cat '" + root.savePath + "' 2>/dev/null"
            + "; printf '\\n__OSETTY_STATE__\\n'; cat '" + root.stateFile + "' 2>/dev/null"
            + "; printf '\\n__OSETTY_MONITORS__\\n'; hyprctl monitors all -j"]
        stdout: StdioCollector {
            id: savedState
            waitForEnd: true
        }
        onExited: function(code) {
            var stateMarker = "__OSETTY_STATE__"
            var marker = "__OSETTY_MONITORS__"
            var text = String(savedState.text || "")
            var monitorsAt = text.indexOf(marker)
            var beforeMonitors = monitorsAt >= 0 ? text.substring(0, monitorsAt)
                : text
            var monitorsText = monitorsAt >= 0 ? text.substring(monitorsAt + marker.length) : ""
            var stateAt = beforeMonitors.indexOf(stateMarker)
            var fileText = stateAt >= 0 ? beforeMonitors.substring(0, stateAt) : beforeMonitors
            var stateText = stateAt >= 0 ? beforeMonitors.substring(stateAt + stateMarker.length) : ""
            root.adoptSelection(stateText)
            var list = []
            try { list = JSON.parse(monitorsText) } catch (e) { list = [] }
            if (Array.isArray(list) && list.length > 0) {
                root.outputs = list.filter(function(m) {
                    return m && m.name && !m.disabled && String(m.description || "") !== ""
                })
                // The panel's display as it really is, so its saved position,
                // scale and mode match the session after a mirror or arrangement.
                for (var i = 0; i < list.length; i++) {
                    var m = list[i]
                    if (m && m.name === root.outputName) {
                        root.modeWidth = Number(m.width) || root.modeWidth
                        root.modeHeight = Number(m.height) || root.modeHeight
                        root.modeX = Number(m.x) || 0
                        root.modeY = Number(m.y) || 0
                        root.modeScale = Number(m.scale) || root.modeScale
                        root.modeHz = Math.round(Number(m.refreshRate) || root.modeHz)
                        root.cmPreset = String(m.colorManagementPreset || root.cmPreset)
                        root.pixelFormat = String(m.currentFormat || root.pixelFormat)
                        root.vrrOn = m.vrr === true
                    }
                }
            }
            root.writeSettings(fileText)
        }
    }

    Process {
        id: saveProcess
        running: false
        property string failure: ""
        stdout: StdioCollector { waitForEnd: true }
        stderr: StdioCollector {
            waitForEnd: true
            onStreamFinished: saveProcess.failure = String(text || "").trim()
        }
        onExited: function(code) {
            if (code === 0) {
                if (root.resetTarget === "hdr") {
                    root.resetTarget = ""
                    root.saveStatus = "HDR mapping reset to Hyprland's defaults; "
                        + "this display's saved block is gone"
                    root.problem = ""
                    // Reload first, so the file has settled, then put the HDR
                    // mapping back; both after the compositor has applied them.
                    root.resetAppliesHdr = true
                    reloadProcess.running = true
                } else if (root.resetTarget === "sdr") {
                    root.resetTarget = ""
                    root.saveStatus = "Reset " + root.outputName
                        + " to the system defaults; the saved block is gone"
                    root.problem = ""
                    root.clearPanelChoice()
                    reloadProcess.running = true
                } else {
                    root.saveStatus = "Saved " + root.outputs.length + " display"
                        + (root.outputs.length === 1 ? "" : "s") + " to ~/.config/hypr/osetty.lua"
                    root.problem = ""
                }
            } else {
                root.resetTarget = ""
                root.saveStatus = ""
                root.problem = "Could not save: " + saveProcess.failure
            }
            saveStatusTimer.restart()
        }
    }


    property bool resetAppliesHdr: false

    // Re-apply the config: the display just removed falls back to Omarchy's
    // monitor settings and Hyprland's defaults, with no values from this panel.
    // Explicit, so the order is known: the file's own reload may land later.
    Process {
        id: reloadProcess
        running: false
        command: ["hyprctl", "reload"]
        onExited: function(code) {
            root.refresh()
            // Hyprland also reloads by itself when the file is written, and that
            // reload can land after this one. Everything below therefore waits
            // for the storm to pass, so it is the last thing applied.
            postResetSettle.restart()
        }
    }

    Timer {
        id: postResetSettle
        interval: 1600
        repeat: false
        onTriggered: {
            if (root.resetAppliesHdr) {
                root.resetAppliesHdr = false
                root.applyHdrDefaultMapping()
            }
            root.withFreshOutputs(function() { root.normalizeLayout() })
        }
    }

    Timer {
        id: saveStatusTimer
        interval: 4000
        repeat: false
        onTriggered: root.saveStatus = ""
    }

    // -- audio --------------------------------------------------------------
    // The shell's own audio applet lists PipeWire sinks, and an Nvidia HDA card
    // only exposes the ports of its active profile: picking an HDMI port is a
    // card profile switch. This list starts from pactl's cards and offers every
    // available port, active or not, beside any other active sink (S/PDIF, a
    // USB headset, ...). Selecting an inactive port switches the card profile,
    // waits for its sink, makes it the default and moves playing streams.
    readonly property string audioSwitchScript: [
        "set -u",
        "card=\"$1\"; profile=\"$2\"; sink=\"$3\"",
        "if [ -n \"$sink\" ]; then",
        "  target=\"$sink\"",
        "  pactl set-default-sink \"$target\" || exit 1",
        "else",
        "  if [ -z \"$card\" ] || [ -z \"$profile\" ]; then exit 2; fi",
        "  pactl set-card-profile \"$card\" \"$profile\" || exit 1",
        "  base=${card/#alsa_card./alsa_output.}",
        "  p=${profile#output:}",
        "  p=${p%%+*}",
        "  target=\"$base.$p\"",
        "  i=0",
        "  while [ \"$i\" -lt 60 ]; do",
        "    if pactl list short sinks | awk -v t=\"$target\" '$2 == t { found = 1 } END { exit !found }'; then break; fi",
        "    sleep 0.05",
        "    i=$((i + 1))",
        "  done",
        "  pactl set-default-sink \"$target\" || exit 1",
        "fi",
        "pactl list short sink-inputs | awk '{ print $1 }' | while IFS= read -r id; do",
        "  if [ -n \"$id\" ]; then pactl move-sink-input \"$id\" \"$target\" >/dev/null 2>&1 || true; fi",
        "done"
    ].join("\n")

    readonly property string audioQueryScript: [
        "current=$(timeout 2 pactl get-default-sink 2>/dev/null || true)",
        "sinks=$(timeout 2 pactl -f json list sinks 2>/dev/null || printf '[]')",
        "cards=$(timeout 2 pactl -f json list cards 2>/dev/null || printf '[]')",
        "jq -n --arg current \"$current\" --argjson sinks \"$sinks\" --argjson cards \"$cards\" '",
        'def best_profile($card; $port):',
        '  [ $port.profiles[]? as $pn',
        '    | $card.profiles[$pn] as $prof',
        '    | select($prof != null and $prof.available == true and $prof.sinks == 1',
        '             and ($pn | startswith("output:")))',
        '    | {',
        '        name: $pn,',
        '        prof: $prof,',
        '        rank: (if (($pn | test("surround")) | not) and ($pn | test("stereo")) then 0',
        '               elif (($pn | test("surround")) | not) then 1',
        '               else 2 end)',
        '      }',
        '  ]',
        '  | sort_by(.rank, -.prof.priority)',
        '  | .[0] // null;',
        '',
        '($cards // []) as $cs',
        '| ($sinks // []) as $ss',
        '| ([',
        '    $cs[] as $c',
        '    | ([ $ss[]? | select((.properties["device.name"] // "") == $c.name) ]) as $actives',
        '    | ([ $actives[]?.active_port ] | unique) as $activePorts',
        '    | [ $c.ports | keys_unsorted[]? as $pn',
        '        | $c.ports[$pn] as $port',
        '        | if ($activePorts | index($pn)) != null then',
        '            ([ $actives[]? | select(.active_port == $pn) ][0]) as $s',
        '            | (($port.properties["device.product.name"] // "")',
        '               | if . != "" then . else ($port.description // $s.description // $s.name) end) as $label',
        '            | {',
        '                key: ("sink:" + $s.name),',
        '                label: $label,',
        '                detail: (($s.description // $s.name) + " · " + ($c.profiles[$c.active_profile].description // $c.active_profile)),',
        '                sink: $s.name,',
        '                card: $c.name,',
        '                profile: $c.active_profile,',
        '                port: $pn,',
        '                selected: ($s.name == $current)',
        '              }',
        '          else',
        '            select($pn | test("output|iec958"))',
        '            | select(($port.availability // "") == "available")',
        '            | best_profile($c; $port) as $bp',
        '            | select($bp != null and $bp.name != $c.active_profile)',
        '            | {',
        '                key: ("port:" + $c.name + ":" + $bp.name),',
        '                label: (($port.properties["device.product.name"] // "")',
        '                        | if . != "" then . else ($port.description // $pn) end),',
        '                detail: (($c.properties["device.description"] // $c.name)',
        '                         + " · " + $bp.prof.description),',
        '                sink: "",',
        '                card: $c.name,',
        '                profile: $bp.name,',
        '                port: $pn,',
        '                selected: false',
        '              }',
        '          end',
        '      ]',
        '  ] | add // [])',
        '+ [ $ss[]?',
        '    | select((.name | test("[.]pro-output-")) | not)',
        '    | select((.properties["device.name"] // "") as $dn',
        '             | ([ $cs[]? | select(.name == $dn) ] | length) == 0)',
        '    | {',
        '        key: ("sink:" + .name),',
        '        label: (.description // .name),',
        '        detail: (.description // .name),',
        '        sink: .name,',
        '        card: "",',
        '        profile: "",',
        '        port: "",',
        '        selected: (.name == $current)',
        '      }',
        '  ]',
        "'"
    ].join("\n")

    function refreshAudio() {
        if (audioReadProcess.running) {
            root.audioRefreshPending = true
            return
        }
        audioReadProcess.running = true
    }

    function selectAudioOutput(entry) {
        if (!entry || root.audioBusy) return
        if (String(entry.sink || "") !== "" && entry.selected === true) return
        root.audioProblem = ""
        audioSwitchProcess.command = ["bash", "-c", root.audioSwitchScript,
            "osetty-audio", String(entry.card || ""), String(entry.profile || ""),
            String(entry.sink || "")]
        audioSwitchProcess.running = true
    }

    Process {
        id: audioReadProcess
        running: false
        command: ["bash", "-c", root.audioQueryScript]
        stdout: StdioCollector {
            id: audioText
            waitForEnd: true
        }
        onExited: function(code) {
            root.audioLoaded = true
            var list = []
            try { list = JSON.parse(String(audioText.text || "")) } catch (e) { list = [] }
            if (!Array.isArray(list)) list = []
            var cleaned = []
            for (var i = 0; i < list.length && i < 32; i++) {
                var entry = list[i]
                if (!entry || typeof entry.key !== "string") continue
                cleaned.push({
                    key: String(entry.key).substring(0, 160),
                    label: String(entry.label || entry.key).substring(0, 80),
                    detail: String(entry.detail || "").substring(0, 240),
                    sink: String(entry.sink || ""),
                    card: String(entry.card || ""),
                    profile: String(entry.profile || ""),
                    selected: entry.selected === true
                })
            }
            root.audioOutputs = cleaned
            if (root.audioRefreshPending) {
                root.audioRefreshPending = false
                root.refreshAudio()
            }
        }
    }

    Process {
        id: audioSwitchProcess
        running: false
        property string failure: ""
        stdout: StdioCollector { waitForEnd: true }
        stderr: StdioCollector {
            waitForEnd: true
            onStreamFinished: audioSwitchProcess.failure = String(text || "").trim()
        }
        onExited: function(code) {
            if (code !== 0) {
                root.audioProblem = audioSwitchProcess.failure !== ""
                    ? audioSwitchProcess.failure : "Could not switch audio output."
            } else {
                root.audioProblem = ""
            }
            audioSettle.restart()
        }
    }

    Timer {
        id: audioSettle
        interval: 250
        repeat: false
        onTriggered: root.refreshAudio()
    }

    function setResolution(width, height) {
        var hz = root.rateForSize(width, height)
        if (hz === 0) return
        root.modeWidth = width
        root.modeHeight = height
        root.modeHz = hz
        root.rates = root.ratesForMode(width, height)
        root.rule({ mode: width + "x" + height + "@" + hz })
    }

    function setRate(hz) {
        root.modeHz = hz
        root.rule({ mode: root.modeWidth + "x" + root.modeHeight + "@" + hz })
    }

    function toggleVrr() {
        root.vrrOn = !root.vrrOn
        root.rule({ vrr: root.vrrOn })
    }

    function selectOutput(name) {
        root.outputName = String(name)
        root.selectedOutput = String(name)
        root.saveState()
        root.refresh()
    }

    Component.onCompleted: {
        root.loadChoice()
        root.refresh()
        root.refreshAudio()
    }

    onOpenedChanged: {
        if (root.opened) {
            root.refresh()
            root.refreshAudio()
        }
    }

    // Only while open: a closed panel has nothing to show, and the bar glyph
    // needs no polling.
    Timer {
        interval: 4000
        repeat: true
        running: root.opened
        onTriggered: {
            root.refresh()
            root.refreshAudio()
        }
    }

    // -- IPC ----------------------------------------------------------------
    IpcHandler {
        target: "h1st0ry3d.osetty.actions"

        function hdrAuto(): void { root.setHdr("auto") }
        function hdrOn(): void { root.setHdr("hdr") }
        function hdrOff(): void { root.setHdr("sdr") }
        function restoreDefaults(): void { root.restoreDefaults() }
        function restoreHdrDefaults(): void { root.restoreHdrDefaults() }
        function hdrPrimaries(name: string): void { root.setHdrPrimaries(name) }
        function sdrWhiteLevel(nits: int): void { root.setSdrWhiteLevel(nits) }
        // Pick a display without the picker: same as its button.
        function select(name: string): void { root.selectOutput(name) }
        function primary(name: string): void { root.setPrimary(name) }
        function mirrorDisplays(): void { root.setDisplayMode("mirror") }
        function extendDisplays(): void { root.setDisplayMode("extend") }
        function arrange(side: string): void { root.setArrangement(side) }
        function gamut(name: string): void {
            if (["srgb", "wide", "dcip3", "dp3", "adobe", "edid"].indexOf(name) >= 0) root.setGamut(name)
        }
        function sdrEotf(name: string): void { root.setSdrEotf(name) }
        function bitDepth(bits: int): void { root.setBitDepth(bits === 10 ? 10 : 8) }
        function refreshRate(hz: int): void { root.setRate(hz) }
        function resolution(width: int, height: int): void {
            root.setResolution(width, height)
        }
        function vrr(): void { root.toggleVrr() }
        function audioOutput(name: string): void {
            for (var i = 0; i < root.audioOutputs.length; i++) {
                var entry = root.audioOutputs[i]
                if (String(entry.key) === name || String(entry.label) === name) {
                    root.selectAudioOutput(entry)
                    return
                }
            }
        }
        function refreshAudio(): void { root.refreshAudio() }
        function refresh(): void { root.refresh() }
        function save(): void { root.saveSettings() }
        // The shell's own summon path only reaches first-party bar widgets, so the
        // panel is also reachable from here for keys and scripts.
        function panel(): void { root.toggle() }
    }

    // -- bar icon -----------------------------------------------------------
    BarIconButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        // U+F013 is fa-cog, the gear: this is the settings panel.
        text: "\uf013"
        tooltipText: root.loaded
            ? "Osetty: " + root.outputName + " " + root.displayLabel
              + ", " + (root.hdrMode === "hdr" ? "HDR" : root.hdrMode === "auto" ? "HDR auto" : "SDR")
              + ", " + root.bitDepth + "-bit" + (root.vrrOn ? ", VRR" : "")
            : "Osetty: settings"
        onPressed: function(button) { root.toggle() }
    }

    // -- panel --------------------------------------------------------------
    KeyboardPanel {
        id: dropdown
        anchorItem: button
        owner: root
        bar: root.bar
        open: root.opened
        focusTarget: keyCatcher
        contentWidth: dropdown.fittedContentWidth(Style.space(340))
        // Fixed height on purpose: following the loaded content made the card open
        // at zero height and grow late, and re-deriving the height right after
        // opening is the resize path that has aborted Qt Wayland before. The
        // sections scroll inside instead.
        contentHeight: dropdown.fittedContentHeight(Style.space(920), Style.space(920))

        PanelKeyCatcher {
            id: keyCatcher
            anchors.fill: parent
            onCloseRequested: root.close()
            onTabRequested: function(direction) { root.switchPanel(direction) }

            Flickable {
                anchors.fill: parent
                contentWidth: width
                contentHeight: col.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: col
                    width: parent.width
                    spacing: Style.space(8)
                    topPadding: Style.space(12)
                    bottomPadding: Style.space(12)

                    PanelHero {
                        id: hero
                        width: parent.width
                        title: "Osetty"
                        meta: root.loaded
                            ? root.displayLabel + " · "
                              + (root.selectedMode === "hdr" ? "HDR"
                                 : root.selectedMode === "auto" ? "HDR auto" : "SDR")
                              + " · " + root.bitDepth + "-bit"
                            : (root.problem !== "" ? root.problem : "Reading the display...")
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                        iconComponent: Component {
                            Text {
                                text: button.text
                                textFormat: Text.PlainText
                                color: root.problem !== "" ? "#f44" : hero.foreground
                                font.family: hero.fontFamily
                                font.pixelSize: Style.font.displayLarge
                            }
                        }
                        trailingControl: Component {
                            Button {
                                // U+F0C7 is fa-floppy-o: save to the Hyprland config.
                                iconText: "\uf0c7"
                                bordered: true
                                enabled: root.loaded && !root.busy
                                tooltipText: "Save to ~/.config/hypr/osetty.lua so it "
                                    + "survives a reboot"
                                onClicked: root.saveSettings()
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.saveStatus !== ""
                        text: root.saveStatus
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        visible: root.problem !== "" && root.loaded
                        text: root.problem
                        textFormat: Text.PlainText
                        color: "#f44"
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        wrapMode: Text.WordWrap
                    }

                    PanelSeparator { foreground: Color.foreground }

                    // -- display picker, only when there is a choice
                    Column {
                        width: parent.width
                        spacing: Style.space(6)
                        visible: root.outputs.length > 1

                        PanelSectionHeader {
                            text: "Display"
                            foreground: Color.foreground
                            fontFamily: Style.font.family
                        }

                        Row {
                            width: parent.width
                            spacing: Style.space(6)
                            readonly property real cellWidth:
                                (width - spacing * (root.outputs.length - 1))
                                / Math.max(1, root.outputs.length)

                            Repeater {
                                model: root.outputs
                                delegate: Button {
                                    required property var modelData
                                    width: parent.cellWidth
                                    bordered: true
                                    selected: root.outputName === modelData.name
                                    text: modelData.name
                                    tooltipText: modelData.name + ", "
                                        + modelData.width + "x" + modelData.height
                                    onClicked: root.selectOutput(modelData.name)
                                }
                            }
                        }
                    }

                    PanelSeparator {
                        foreground: Color.foreground
                        visible: root.outputs.length > 1
                    }

                    // -- audio output section
                    PanelSectionHeader {
                        text: "Audio output"
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                    }

                    Column {
                        width: parent.width
                        spacing: Style.space(6)

                        Repeater {
                            model: root.audioOutputs
                            delegate: Button {
                                required property var modelData
                                width: parent.width
                                bordered: true
                                leftAlign: true
                                selected: modelData.selected === true
                                enabled: !root.audioBusy
                                text: modelData.label
                                tooltipText: {
                                    var tip = modelData.selected
                                        ? "Playing through " + modelData.detail
                                        : "Switch to " + modelData.detail
                                    if (modelData.sink === "" && modelData.profile !== "")
                                        tip += "\nSwitches the card's port profile for this output."
                                    return tip
                                }
                                onClicked: root.selectAudioOutput(modelData)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.audioOutputs.length === 0
                        text: root.audioLoaded
                            ? "No audio outputs found."
                            : "Reading audio outputs..."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Text {
                        width: parent.width
                        visible: root.audioOutputs.length > 0
                        text: "Both connected HDMI displays are listed: the GPU exposes one "
                            + "HDMI audio port at a time, so picking the other one switches its "
                            + "audio port and moves playing streams there."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        visible: root.audioProblem !== ""
                        text: root.audioProblem
                        textFormat: Text.PlainText
                        color: "#f44"
                        font.family: Style.font.family
                        font.pixelSize: Style.font.bodySmall
                        wrapMode: Text.WordWrap
                    }

                    PanelSeparator { foreground: Color.foreground }

                    // -- monitor section
                    PanelSectionHeader {
                        text: "Monitor"
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                    }

                    Text {
                        width: parent.width
                        text: "HDR"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        spacing: Style.space(6)
                        readonly property real cellWidth: (width - spacing * 2) / 3

                        Repeater {
                            model: [
                                { mode: "auto", label: "Auto", tip: "Follow the content: SDR desktop, HDR when a client submits HDR" },
                                { mode: "hdr", label: "HDR", tip: "Always HDR (wide gamut, PQ). SDR windows are tonemapped" },
                                { mode: "sdr", label: "SDR", tip: "Always SDR (sRGB). HDR content is tonemapped down" }
                            ]
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.selectedMode === modelData.mode
                                enabled: root.loaded && !root.busy
                                text: modelData.label
                                tooltipText: modelData.tip
                                onClicked: root.setHdr(modelData.mode)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.loaded
                        text: "Preset " + root.cmPreset + " · " + root.pixelFormat
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    // HDR primaries (HDR only, hidden in SDR). BT.2020 leaves the
                    // gamut mapping to the display; EDID maps in the compositor to
                    // the panel's own primaries. Only the display can tell them
                    // apart: one that mishandles the BT.2020 flag shows it washed out.
                    Text {
                        width: parent.width
                        visible: root.hdrActive
                        text: "HDR primaries (HDR only)"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: root.hdrActive
                        spacing: Style.space(6)
                        readonly property real cellWidth: (width - spacing) / 2

                        Repeater {
                            model: [
                                { mode: "hdr", label: "BT.2020", tip: "Standard HDR: encoded in BT.2020, the display maps it to its panel" },
                                { mode: "hdredid", label: "EDID", tip: "Encoded in this display's own primaries, mapped by the compositor. Try this if BT.2020 looks washed out" }
                            ]
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.cmPreset === modelData.mode
                                enabled: root.loaded && !root.busy && root.hdrActive
                                text: modelData.label
                                tooltipText: modelData.tip
                                onClicked: root.setHdrPrimaries(modelData.mode)
                            }
                        }
                    }

                    // A gamut is a primaries conversion, not a saturation knob:
                    // sRGB content is converted *into* those primaries, so on a display
                    // that honours the signal the picture should look the same, and on
                    // one that misreads it, washed out. Measured on this panel the mean
                    // saturation moves a few percent (0.107 sRGB -> 0.092 wide at
                    // 8 bpc), which is why the buttons read as identical. Hyprland has
                    // no SDR saturation at all: only the HDR path below has one.
                    // Hidden while HDR is on, where the primaries row above is
                    // the one that applies.
                    Text {
                        width: parent.width
                        visible: !root.hdrActive
                        text: "Colour space (SDR)"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: !root.hdrActive
                        spacing: Style.space(6)
                        readonly property real cellWidth:
                            (width - spacing * (root.gamuts.length - 1)) / root.gamuts.length

                        Repeater {
                            model: root.gamuts
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.selectedGamut === modelData.id
                                enabled: root.loaded && !root.busy
                                text: modelData.label
                                tooltipText: modelData.tip + ". Picks SDR with this gamut."
                                onClicked: root.setGamut(modelData.id)
                            }
                        }
                    }

                    // SDR transfer function (SDR only, hidden in HDR). How
                    // untagged SDR surfaces are read: "default" follows the
                    // global render:cm_sdr_eotf. Hyprland does not report it
                    // back, so the buttons show this panel's last choice.
                    Text {
                        width: parent.width
                        visible: !root.hdrActive
                        text: "SDR transfer (SDR)"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: !root.hdrActive
                        spacing: Style.space(6)
                        readonly property real cellWidth:
                            (width - spacing * (root.sdrEotfs.length - 1)) / root.sdrEotfs.length

                        Repeater {
                            model: root.sdrEotfs
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.sdrEotf === modelData.id
                                enabled: root.loaded && !root.busy
                                text: modelData.label
                                tooltipText: modelData.tip
                                onClicked: root.setSdrEotf(modelData.id)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: "Bit depth (SDR and HDR)"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        spacing: Style.space(6)
                        readonly property real cellWidth: (width - spacing) / 2

                        Repeater {
                            model: [8, 10]
                            delegate: Button {
                                required property int modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.bitDepth === modelData
                                enabled: root.loaded && !root.busy
                                text: modelData + "-bit"
                                tooltipText: modelData === 10
                                    ? "10 bpc: less banding, needed for wide gamut"
                                    : "8 bpc: the safe default for cables and capture"
                                onClicked: root.setBitDepth(modelData)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: root.hdrActive && root.bitDepth === 8
                            ? "8 bpc under HDR works, but leaves HDR little precision: "
                              + "gradients band. 10 bpc is the usual choice here."
                            : root.selectedMode === "auto"
                              ? "auto follows the depth: 8 bpc resolves to sRGB, 10 bpc to "
                                + "wide gamut."
                              : "Independent of HDR: an SDR output runs at 8 or 10 bpc too."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    // -- SDR mapping, only meaningful while HDR is engaged, so
                    // hidden in SDR rather than shown disabled.
                    Text {
                        width: parent.width
                        visible: root.hdrActive
                        text: "SDR white (HDR only) " + Number(root.sdrBrightness).toFixed(2)
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    PanelSlider {
                        id: brightnessSlider
                        bar: root.bar
                        width: parent.width
                        visible: root.hdrActive
                        minimum: 0.5
                        maximum: 2.0
                        step: 0.05
                        value: root.sdrBrightness
                        enabled: root.loaded && root.hdrActive
                        onMoved: function(v) { root.sdrBrightness = v; sliderSettle.restart() }
                        onReleased: function(v) { root.sdrBrightness = v; root.rule({ sdrbrightness: v }) }
                    }

                    Text {
                        width: parent.width
                        visible: root.hdrActive
                        text: "SDR saturation (HDR only) " + Number(root.sdrSaturation).toFixed(2)
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    PanelSlider {
                        id: saturationSlider
                        bar: root.bar
                        width: parent.width
                        visible: root.hdrActive
                        minimum: 0.5
                        maximum: 2.0
                        step: 0.05
                        value: root.sdrSaturation
                        enabled: root.loaded && root.hdrActive
                        onMoved: function(v) { root.sdrSaturation = v; sliderSettle.restart() }
                        onReleased: function(v) { root.sdrSaturation = v; root.rule({ sdrsaturation: v }) }
                    }

                    Text {
                        width: parent.width
                        visible: root.hdrActive
                        text: "SDR white level (HDR only) " + Math.round(root.sdrMaxLuminance) + " nits"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    PanelSlider {
                        id: whiteLevelSlider
                        bar: root.bar
                        width: parent.width
                        visible: root.hdrActive
                        minimum: 80
                        maximum: 400
                        step: 10
                        value: root.sdrMaxLuminance
                        enabled: root.loaded && root.hdrActive
                        onMoved: function(v) { root.sdrMaxLuminance = v; sliderSettle.restart() }
                        onReleased: function(v) { root.sdrMaxLuminance = v; root.rule({}) }
                    }

                    Button {
                        width: parent.width
                        visible: !root.hdrActive
                        bordered: true
                        enabled: root.loaded && !root.busy
                        text: "Restore SDR default settings"
                        tooltipText: "Drops this display's saved Osetty settings and reloads, so the "
                            + "system's own SDR defaults apply again: Omarchy's monitor panel and "
                            + "Hyprland. No values of this panel's are used"
                        onClicked: root.restoreDefaults()
                    }

                    Button {
                        width: parent.width
                        visible: root.hdrActive
                        bordered: true
                        enabled: root.loaded && !root.busy
                        text: "Restore HDR default settings"
                        tooltipText: "Drops this display's saved Osetty settings and puts HDR on "
                            + "Hyprland's own SDR-to-HDR defaults: white and saturation at 1.00, "
                            + "80 nit SDR white, no metadata overrides. No values of this "
                            + "panel's are used"
                        onClicked: root.restoreHdrDefaults()
                    }

                    Text {
                        width: parent.width
                        visible: root.hdrActive
                        text: "SDR white, saturation and white level only exist while the output "
                            + "is HDR: they map SDR content into the HDR image. White level is "
                            + "where SDR white lands in nits; raise it toward this set's 300 "
                            + "to match SDR brightness. That mapping is the only saturation "
                            + "control here; the gamut row only converts primaries."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    PanelSeparator { foreground: Color.foreground }

                    // -- resolution section
                    PanelSectionHeader {
                        text: "Resolution"
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                    }

                    Row {
                        width: parent.width
                        spacing: Style.space(6)
                        readonly property real cellWidth:
                            (width - spacing * (root.resolutions.length - 1))
                            / root.resolutions.length

                        Repeater {
                            model: root.resolutions
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded
                                    && root.modeWidth === modelData.width
                                    && root.modeHeight === modelData.height
                                // Greyed out where the display has no mode of that size.
                                enabled: root.loaded && !root.busy
                                    && root.resolutionAvailable(modelData.width, modelData.height)
                                text: modelData.label
                                tooltipText: {
                                    var rates = root.ratesForMode(modelData.width, modelData.height)
                                    if (rates.length === 0)
                                        return "Not offered by this display"
                                    return modelData.width + "x" + modelData.height
                                        + " at " + rates.join(", ") + " Hz"
                                }
                                onClicked: root.setResolution(modelData.width, modelData.height)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: root.loaded
                            ? "Refresh rate follows the size: " + root.modeHz
                              + " Hz is kept when it is offered, else the fastest one is used."
                            : ""
                        visible: root.loaded
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    PanelSeparator { foreground: Color.foreground }

                    // -- refresh rate section
                    PanelSectionHeader {
                        text: "Refresh rate"
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                    }

                    Text {
                        width: parent.width
                        text: root.loaded
                            ? "Now " + root.modeHz + " Hz at " + root.modeWidth + "x" + root.modeHeight
                            : "Reading the display..."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    Row {
                        width: parent.width
                        spacing: Style.space(6)
                        readonly property real cellWidth:
                            (width - spacing * (root.rateChoices.length - 1))
                            / root.rateChoices.length

                        Repeater {
                            model: root.rateChoices
                            delegate: Button {
                                required property int modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.modeHz === modelData
                                // Greyed out when the display does not offer this rate
                                // at the current resolution, instead of failing silently.
                                enabled: root.loaded && !root.busy && root.rateAvailable(modelData)
                                text: String(modelData)
                                tooltipText: root.rateAvailable(modelData)
                                    ? "Switch to " + modelData + " Hz"
                                    : "Not offered at " + root.modeWidth + "x" + root.modeHeight
                                onClicked: root.setRate(modelData)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: "Offered here: " + (root.rates.length > 0
                            ? root.rates.join(", ") + " Hz" : "none")
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    Toggle {
                        width: parent.width
                        label: "Adaptive sync (VRR)"
                        description: root.vrrOn
                            ? "Engaged. VRR follows the panel's own range"
                            : "Off. Some panels flicker with VRR in the desktop"
                        checked: root.vrrOn
                        enabled: root.loaded && !root.busy
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                        onClicked: root.toggleVrr()
                    }

                    // -- mirror or extend, only with a second display
                    PanelSeparator {
                        foreground: Color.foreground
                        visible: root.canArrange
                    }

                    PanelSectionHeader {
                        text: "Second display"
                        visible: root.canArrange
                        foreground: Color.foreground
                        fontFamily: Style.font.family
                    }

                    // Which display is the primary: the one the other mirrors,
                    // and the one the arrangement is measured from. Shared by
                    // every copy of the panel, never taken from list order.
                    Text {
                        width: parent.width
                        visible: root.canArrange
                        text: "Primary display"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: root.canArrange
                        spacing: Style.space(6)
                        readonly property real cellWidth:
                            (width - spacing * Math.max(0, root.outputs.length - 1))
                            / Math.max(1, root.outputs.length)

                        Repeater {
                            model: root.outputs
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.isPrimary(modelData.name)
                                enabled: root.loaded && !root.busy
                                text: modelData.name
                                tooltipText: root.isPrimary(modelData.name)
                                    ? modelData.name + " is the primary display"
                                    : "Make " + modelData.name + " the primary display"
                                onClicked: root.setPrimary(modelData.name)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.canArrange
                        text: "Mode"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: root.canArrange
                        spacing: Style.space(6)
                        readonly property real cellWidth: (width - spacing) / 2

                        Repeater {
                            model: [
                                { mode: "mirror", label: "Mirror", tip: "The display that is not primary mirrors the primary, at the primary's resolution. The default for a TV and a second screen" },
                                { mode: "extend", label: "Extend", tip: "Side by side as one desktop, the two displays where the primary is put" }
                            ]
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.displayMode === modelData.mode
                                enabled: root.loaded && !root.busy
                                text: modelData.label
                                tooltipText: modelData.tip
                                onClicked: root.setDisplayMode(modelData.mode)
                            }
                        }
                    }

                    // Arrangement only matters side by side; hidden while mirrored.
                    Text {
                        width: parent.width
                        visible: root.canArrange && root.displayMode === "extend"
                        text: "Primary display on"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
                        visible: root.canArrange && root.displayMode === "extend"
                        spacing: Style.space(6)
                        readonly property real cellWidth: (width - spacing) / 2

                        Repeater {
                            model: [
                                { side: "left", label: "Left", tip: "The primary on the left of the other display" },
                                { side: "right", label: "Right", tip: "The primary on the right of the other display" }
                            ]
                            delegate: Button {
                                required property var modelData
                                width: parent.cellWidth
                                bordered: true
                                selected: root.loaded && root.arrangement === modelData.side
                                enabled: root.loaded && !root.busy
                                text: modelData.label
                                tooltipText: modelData.tip
                                onClicked: root.setArrangement(modelData.side)
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        visible: root.canArrange
                        text: root.displayMode === "mirror"
                            ? "The display that is not primary mirrors the primary, at the "
                              + "primary's resolution. Mirror is the default for a TV or a "
                              + "projector."
                            : "Both displays are one desktop: the primary sits on the "
                              + root.arrangement + " of the other, and each keeps its own "
                              + "resolution."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        text: "Changes apply straight away but live only until the next "
                            + "hyprctl reload or restart, which re-applies the config. The save "
                            + "button in the header writes them to ~/.config/hypr/osetty.lua, "
                            + "which monitors.lua loads last."
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.55)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WordWrap
                    }
                }
            }
        }
    }
}
