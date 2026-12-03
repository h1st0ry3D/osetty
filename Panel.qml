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
    property bool vrrOn: false
    property var rates: []            // refresh rates offered at this resolution
    property bool loaded: false
    property string problem: ""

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
    // edid. Choosing one of these means SDR mode with that gamut.
    property string gamut: "srgb"
    readonly property var gamuts: [
        { id: "srgb", label: "sRGB", tip: "Accurate SDR: no conversion of the primaries" },
        { id: "wide", label: "Wide", tip: "BT.2020 primaries, signalled to the display as BT.2020. A primaries conversion, not a saturation boost" },
        { id: "dcip3", label: "DCI-P3", tip: "DCI-P3 primaries. A conversion, not a saturation boost" },
        { id: "edid", label: "EDID", tip: "Primaries from the display EDID (often inaccurate)" }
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

    function loadChoice() {
        if (loadProcess.running) return
        loadProcess.running = true
    }

    function saveState() {
        // Fire-and-forget: the choice must survive the copy that handled the
        // click, and a Process object here would need per-copy state.
        Quickshell.execDetached(["bash", "-c",
            "mkdir -p '" + root.stateDir + "' && printf '%s\\n' '{\"hdr\":\""
            + root.cmChoice + "\",\"gamut\":\"" + root.gamut + "\"}' > '"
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
                if (typeof parsed.hdr === "string"
                    && ["auto", "hdr", "sdr"].indexOf(parsed.hdr) >= 0)
                    root.cmChoice = parsed.hdr
                if (typeof parsed.gamut === "string"
                    && ["srgb", "wide", "dcip3", "edid"].indexOf(parsed.gamut) >= 0)
                    root.gamut = parsed.gamut
            }
        }
        // A rule that arrived while the file was being read waits for it, so a
        // bit-depth change on the copy that never clicked HDR still keeps auto.
        onExited: {
            root.stateChecked = true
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

        var chosen = physical[0]
        for (var i = 0; i < physical.length; i++) {
            if (physical[i].name === root.outputName) chosen = physical[i]
        }
        if (!root.outputName || chosen.name !== root.outputName) {
            for (var f = 0; f < physical.length; f++) {
                if (physical[f].focused) chosen = physical[f]
            }
        }

        root.outputName = chosen.name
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
        root.vrrOn = chosen.vrr === true
        root.modes = root.modesFor(chosen)
        root.rates = root.ratesForMode(chosen.width, chosen.height)
        root.loaded = true
        root.problem = ""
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
        command: ["hyprctl", "monitors", "-j"]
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
            : root.cmChoice === "hdr" ? "hdr"
            : root.cmChoice === "sdr" ? root.gamut
            : root.cmPreset
        var brightness = o.sdrbrightness !== undefined ? o.sdrbrightness : root.sdrBrightness
        var saturation = o.sdrsaturation !== undefined ? o.sdrsaturation : root.sdrSaturation
        var vrr = o.vrr !== undefined ? o.vrr : root.vrrOn
        var mode = o.mode !== undefined ? o.mode
            : root.modeWidth + "x" + root.modeHeight + "@" + root.modeHz

        var expr = 'hl.monitor({ output = "' + root.escapeOutput(root.outputName)
            + '", mode = "' + mode
            + '", position = "' + root.modeX + "x" + root.modeY
            + '", scale = ' + root.modeScale
            + ', bitdepth = ' + bit
            + ', cm = "' + cm + '"'
            + ', sdrbrightness = ' + Number(brightness).toFixed(2)
            + ', sdrsaturation = ' + Number(saturation).toFixed(2)
            + ', vrr = ' + (vrr ? 1 : 0)
            + ' })'

        if (applyProcess.running) {
            pendingExpr = expr
            return
        }
        applyProcess.command = ["hyprctl", "eval", expr]
        applyProcess.running = true
    }

    property string pendingExpr: ""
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
            if (root.pendingExpr !== "") {
                var next = root.pendingExpr
                root.pendingExpr = ""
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
        root.saveState()
        if (mode === "hdr") { root.cmPreset = "hdr"; root.rule({ cm: "hdr" }) }
        else if (mode === "auto") { root.cmPreset = "auto"; root.rule({ cm: "auto" }) }
        else { root.cmPreset = root.gamut; root.rule({ cm: root.gamut }) }
    }

    function setGamut(gamut) {
        root.gamut = gamut
        root.cmChoice = "sdr"
        root.cmPreset = gamut
        root.saveState()
        root.rule({ cm: gamut })
    }

    function setBitDepth(bits) {
        root.pixelFormat = bits === 10 ? "XBGR2101010" : "XRGB8888"
        root.rule({ bitdepth: bits })
    }

    /*
     * Saving writes one rule to ~/.config/hypr/osetty.lua, which monitors.lua
     * requires last (pcall, so the file can be missing). The panel never rewrites
     * monitors.lua itself: that file is the user's, chezmoi-managed and carrying
     * other people's blocks.
     */
    readonly property string savePath: (Quickshell.env("HOME") || "") + "/.config/hypr/osetty.lua"
    property string saveStatus: ""

    function cmToSave() {
        // `auto` cannot be read back (it resolves to srgb at 8 bpc, wide at 10),
        // so it is kept from the choice; everything else is saved as it runs.
        if (root.cmChoice === "auto") return "auto"
        return root.cmPreset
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

    function saveSettings() {
        if (!root.loaded || saveProcess.running) return
        var text = "-- Written by Osetty's Save button. Re-applied on every Hyprland start.\n"
            + "hl.monitor({\n"
            + "  output = \"" + root.outputName + "\",\n"
            + "  mode = \"" + root.modeToSave() + "\",\n"
            + "  position = \"" + root.modeX + "x" + root.modeY + "\",\n"
            + "  scale = " + root.modeScale + ",\n"
            + "  bitdepth = " + root.bitDepth + ",\n"
            + "  cm = \"" + root.cmToSave() + "\",\n"
            + "  sdrbrightness = " + Number(root.sdrBrightness).toFixed(2) + ",\n"
            + "  sdrsaturation = " + Number(root.sdrSaturation).toFixed(2) + ",\n"
            + "  vrr = " + (root.vrrOn ? 1 : 0) + ",\n"
            + "})\n"
        var dir = root.savePath.replace(/\/[^/]*$/, "")
        // The body has no single quotes, so a quoted heredoc is safe.
        var script = "mkdir -p '" + dir + "' && cat > '" + root.savePath + "' <<'OSETTY_EOF'\n"
            + text + "OSETTY_EOF\n"
        saveProcess.command = ["bash", "-c", script]
        saveProcess.running = true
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
                root.saveStatus = "Saved to ~/.config/hypr/osetty.lua"
                root.problem = ""
            } else {
                root.saveStatus = ""
                root.problem = "Could not save: " + saveProcess.failure
            }
            saveStatusTimer.restart()
        }
    }

    Timer {
        id: saveStatusTimer
        interval: 4000
        repeat: false
        onTriggered: root.saveStatus = ""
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
        root.refresh()
    }

    Component.onCompleted: {
        root.loadChoice()
        root.refresh()
    }

    onOpenedChanged: {
        if (root.opened) root.refresh()
    }

    // Only while open: a closed panel has nothing to show, and the bar glyph
    // needs no polling.
    Timer {
        interval: 4000
        repeat: true
        running: root.opened
        onTriggered: root.refresh()
    }

    // -- IPC ----------------------------------------------------------------
    IpcHandler {
        target: "h1st0ry3d.osetty.actions"

        function hdrAuto(): void { root.setHdr("auto") }
        function hdrOn(): void { root.setHdr("hdr") }
        function hdrOff(): void { root.setHdr("sdr") }
        function gamut(name: string): void {
            if (["srgb", "wide", "dcip3", "edid"].indexOf(name) >= 0) root.setGamut(name)
        }
        function bitDepth(bits: int): void { root.setBitDepth(bits === 10 ? 10 : 8) }
        function refreshRate(hz: int): void { root.setRate(hz) }
        function resolution(width: int, height: int): void {
            root.setResolution(width, height)
        }
        function vrr(): void { root.toggleVrr() }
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

                    // A gamut is a primaries conversion, not a saturation knob:
                    // sRGB content is converted *into* those primaries, so on a display
                    // that honours the signal the picture should look the same, and on
                    // one that misreads it, washed out. Measured on this panel the mean
                    // saturation moves a few percent (0.107 sRGB -> 0.092 wide at
                    // 8 bpc), which is why the buttons read as identical. Hyprland has
                    // no SDR saturation at all: only the HDR path below has one.
                    Text {
                        width: parent.width
                        text: "Colour space (SDR)"
                        textFormat: Text.PlainText
                        color: Util.alpha(Color.foreground, 0.7)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }

                    Row {
                        width: parent.width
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

                    // -- SDR mapping, only meaningful while HDR is engaged
                    Text {
                        width: parent.width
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
                        text: root.hdrActive
                            ? "SDR white and saturation only exist while the output is HDR: "
                              + "they map SDR content into the HDR image. That mapping is the "
                              + "only saturation control here; the gamut row only converts "
                              + "primaries."
                            : "Disabled: the output is SDR, and these two only shape SDR "
                              + "content inside an HDR image. Hyprland has no SDR saturation "
                              + "and the gamut row only converts primaries, so a saturated SDR "
                              + "look means HDR above."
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
