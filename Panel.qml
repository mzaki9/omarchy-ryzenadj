import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// RyzenAdj visualizer bar widget, 1-click presets, and interactive Tune panel.
Panel {
  id: root
  moduleName: "io.github.mzaki9.oma-ryzenadj"
  ipcTarget: "io.github.mzaki9.oma-ryzenadj"
  manageIpc: false

  readonly property bool showReading: setting("showReading", false) === true
  readonly property bool reapplyOnStart: setting("reapplyOnStart", false) === true
  readonly property bool reapplyOnDrift: setting("reapplyOnDrift", false) === true
  readonly property string savedPresetId: String(setting("activePreset", "") || "")
  readonly property var savedCustomPreset: Model.clampPresetValues(setting("customPreset", Model.DEFAULT_CUSTOM_PRESET))

  property bool autoNeedsSudo: false
  property double lastAutoAttemptMs: 0
  property int consecutiveDriftFails: 0
  property double lastWatchdogTickMs: 0
  property bool lastOnBattery: UPower.onBattery

  readonly property var intervalOptions: [1000, 2000, 5000]
  property int intervalIndex: 1
  readonly property int pollIntervalMs: intervalOptions[intervalIndex % intervalOptions.length]

  property var parsed: null
  property var fallback: ({})
  property var history: []
  property string accessMode: "locked"
  property bool needsAuth: false
  property bool missingBinary: false
  property string errorText: ""
  property bool paused: false
  property string viewMode: "gauges" // "gauges" | "table" | "tune"
  property string chartMode: "both"  // "both" | "power" | "temp"
  property bool helperInstalled: false
  property bool copiedSudoers: false

  property int draftStapmW: savedCustomPreset.stapmW
  property int draftFastW: savedCustomPreset.fastW
  property int draftSlowW: savedCustomPreset.slowW
  property int draftTctlC: savedCustomPreset.tctlC
  property string draftPerfMode: savedCustomPreset.perfMode
  property bool applying: false
  property string statusBanner: ""
  property string pendingPresetId: ""
  property var pendingApplyValues: null

  readonly property var presets: Model.buildPresetList(root.savedCustomPreset)
  readonly property string detectedPresetId: Model.matchActivePreset(root.parsed, root.presets)
  readonly property string effectivePresetId: root.detectedPresetId !== "" ? root.detectedPresetId : root.savedPresetId

  readonly property bool hasRyzenData: parsed !== null && Array.isArray(parsed.rows) && parsed.rows.length > 0
  readonly property bool hasFallbackData: fallback && (
    fallback.cpuTempC !== null && fallback.cpuTempC !== undefined ||
    fallback.gpuTempC !== null && fallback.gpuTempC !== undefined ||
    fallback.gpuPowerW !== null && fallback.gpuPowerW !== undefined ||
    fallback.cpuFreqMHz !== null && fallback.cpuFreqMHz !== undefined
  )
  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property string ff: root.bar ? root.bar.fontFamily : Style.font.family
  readonly property string readerScript: Qt.resolvedUrl("ryzenadj-reader.py").toString().replace(/^file:\/\//, "")
  readonly property string helperDir: Qt.resolvedUrl("helpers").toString().replace(/^file:\/\//, "")
  readonly property string userName: {
    var u = Quickshell.env("USER")
    return (u && u.length > 0) ? u : "robot"
  }
  readonly property string helperSetupCommand: "sudo install -o root -g root -m 0755 '" + helperDir + "/oma-ryzenadj-helper' /usr/local/libexec/oma-ryzenadj-helper && sudo install -o root -g root -m 0644 '" + helperDir + "/io.github.mzaki9.oma-ryzenadj.policy' /usr/share/polkit-1/actions/io.github.mzaki9.oma-ryzenadj.policy && echo '" + userName + " ALL=(root) NOPASSWD: /usr/local/libexec/oma-ryzenadj-helper' | sudo tee /etc/sudoers.d/oma-ryzenadj-helper && sudo chmod 0440 /etc/sudoers.d/oma-ryzenadj-helper"

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function saveSettings(patch) {
    var next = Object.assign({}, root.settings || {}, patch || {})
    root.settings = next
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, next)
    }
  }

  function showStatusBanner(msg) {
    root.statusBanner = Model.neutralizeMarkup(msg, 120)
    bannerResetTimer.restart()
  }

  function presetLabel(preset) {
    if (!preset) return ""
    return strings.t(preset.labelKey, preset.fallbackLabel)
  }

  function presetTooltip(preset) {
    if (!preset) return ""
    var txt = presetLabel(preset) + " · " + preset.stapmW + "W / " + preset.fastW + "W · " + preset.tctlC + "°C"
    return Model.neutralizeMarkup(txt, 100)
  }

  function activePresetSummary() {
    var p = Model.findPresetById(root.presets, root.effectivePresetId)
    if (!p) return ""
    return p.stapmW + "W / " + p.fastW + "W · " + p.tctlC + "°C"
  }

  function loadPresetIntoDraft(preset) {
    if (!preset) return
    root.draftStapmW = preset.stapmW
    root.draftFastW = preset.fastW
    root.draftSlowW = preset.slowW
    root.draftTctlC = preset.tctlC
    root.draftPerfMode = preset.perfMode
  }

  function loadLiveIntoDraft() {
    var live = Model.extractLiveLimits(root.parsed, {
      stapmW: root.draftStapmW,
      fastW: root.draftFastW,
      slowW: root.draftSlowW,
      tctlC: root.draftTctlC,
      perfMode: root.draftPerfMode
    })
    root.draftStapmW = live.stapmW
    root.draftFastW = live.fastW
    root.draftSlowW = live.slowW
    root.draftTctlC = live.tctlC
    root.draftPerfMode = live.perfMode
  }

  function saveDraftAsCustomPreset() {
    var clamped = Model.clampPresetValues({
      stapmW: root.draftStapmW,
      fastW: root.draftFastW,
      slowW: root.draftSlowW,
      tctlC: root.draftTctlC,
      perfMode: root.draftPerfMode
    })
    root.saveSettings({ customPreset: clamped })
    root.showStatusBanner(strings.t("status.savedCustom"))
  }

  function sendApplySpec(values, presetId) {
    if (!values || applyProc.running || pkexecApplyProc.running) return
    root.applying = true
    root.errorText = ""
    root.pendingPresetId = String(presetId || "")
    root.pendingApplyValues = Model.clampPresetValues(values)
    var spec = Model.buildApplySpec(root.pendingApplyValues, root.pendingPresetId)
    applyProc.command = ["python3", root.readerScript, "--apply-silent", JSON.stringify(spec)]
    applyProc.running = true
  }

  function applyPresetById(id) {
    var preset = Model.findPresetById(root.presets, id)
    if (!preset) return false
    root.autoNeedsSudo = false
    root.consecutiveDriftFails = 0
    root.loadPresetIntoDraft(preset)
    root.sendApplySpec(preset, preset.id)
    return true
  }

  function applyDraftSettings() {
    root.autoNeedsSudo = false
    root.consecutiveDriftFails = 0
    var values = {
      stapmW: root.draftStapmW,
      fastW: root.draftFastW,
      slowW: root.draftSlowW,
      tctlC: root.draftTctlC,
      perfMode: root.draftPerfMode
    }
    root.saveSettings({ customPreset: Model.clampPresetValues(values) })
    root.sendApplySpec(values, "custom")
  }

  function toggleReapplyOnStart() {
    root.autoNeedsSudo = false
    root.saveSettings({ reapplyOnStart: !root.reapplyOnStart })
  }

  function toggleReapplyOnDrift() {
    root.autoNeedsSudo = false
    root.consecutiveDriftFails = 0
    root.lastWatchdogTickMs = Date.now()
    root.saveSettings({ reapplyOnDrift: !root.reapplyOnDrift })
  }

  function applyPresetSilent(id, _reason) {
    var preset = Model.findPresetById(root.presets, id)
    if (!preset) return
    var spec = Model.buildApplySpec(preset, preset.id)
    root.lastAutoAttemptMs = Date.now()
    if (silentApplyProc.running || applyProc.running || pkexecApplyProc.running) return
    silentApplyProc.command = ["python3", root.readerScript, "--apply-silent", JSON.stringify(spec)]
    silentApplyProc.running = true
  }

  function handleSilentApplyResponse(rawText) {
    var res = Model.parseHelperPayload(rawText)
    root.helperInstalled = res.helperInstalled
    if (res.needsAuth) {
      root.autoNeedsSudo = true
      return
    }
    if (res.applied && res.applyOk) {
      root.autoNeedsSudo = false
      root.handlePayload(rawText)
      var targetPreset = Model.findPresetById(root.presets, res.presetId || root.savedPresetId)
      if (targetPreset && Model.hasLimitDrifted(res.parsed, targetPreset, 2)) {
        root.consecutiveDriftFails = root.consecutiveDriftFails + 1
      } else {
        root.consecutiveDriftFails = 0
      }
    }
  }

  function recordParsedTelemetry(parsedObj, modeStr) {
    if (!parsedObj || !Array.isArray(parsedObj.rows) || parsedObj.rows.length === 0) return false
    root.parsed = parsedObj
    root.accessMode = modeStr
    root.needsAuth = false
    root.errorText = ""
    root.history = Model.appendHistory(root.history, {
      ts: Date.now(),
      powerW: parsedObj.packagePowerW,
      stapmW: parsedObj.stapmValueW,
      limitW: parsedObj.stapmLimitW,
      tempC: parsedObj.coreTempC,
      tempLimitC: parsedObj.coreTempLimitC
    }, 45)
    return true
  }

  function handlePayload(rawLine) {
    var res = Model.parseHelperPayload(rawLine)
    root.fallback = res.fallback || ({})
    root.accessMode = res.mode
    root.needsAuth = res.needsAuth
    root.missingBinary = res.missing
    root.helperInstalled = res.helperInstalled

    if (res.ok && res.parsed) {
      root.parsed = res.parsed
      root.errorText = ""
      root.history = Model.appendHistory(root.history, {
        ts: res.ts,
        powerW: res.parsed.packagePowerW,
        stapmW: res.parsed.stapmValueW,
        limitW: res.parsed.stapmLimitW,
        tempC: res.parsed.coreTempC,
        tempLimitC: res.parsed.coreTempLimitC
      }, 45)

      if (!res.applied && root.reapplyOnDrift && root.savedPresetId !== "" && !root.autoNeedsSudo) {
        var targetPreset = Model.findPresetById(root.presets, root.savedPresetId)
        if (targetPreset) {
          var cd = root.consecutiveDriftFails >= 2 ? 300000 : 30000
          if (!Model.hasLimitDrifted(res.parsed, targetPreset, 2)) {
            root.consecutiveDriftFails = 0
          } else if (Model.shouldReapplyForDrift(res.parsed, targetPreset, root.lastAutoAttemptMs, Date.now(), cd)) {
            root.applyPresetSilent(root.savedPresetId, "drift")
          }
        }
      }
    } else if (!res.applied) {
      root.errorText = res.error || ""
    }

    if (res.applied) {
      root.applying = false
      if (res.applyOk) {
        if (res.presetId !== "") {
          root.saveSettings({ activePreset: res.presetId })
          var p = Model.findPresetById(root.presets, res.presetId)
          root.showStatusBanner(strings.t("status.applied").replace("%1", p ? root.presetLabel(p) : res.presetId))
        } else {
          root.showStatusBanner(strings.t("status.applied").replace("%1", "custom"))
        }
      } else if (res.error) {
        root.showStatusBanner(strings.t("status.applyFailed").replace("%1", res.error))
      }
    }
  }

  function handleApplyResponse(rawText) {
    var res = Model.parseHelperPayload(rawText)
    root.helperInstalled = res.helperInstalled
    if (!res.applied && res.needsAuth && root.pendingApplyValues !== null) {
      var vals = root.pendingApplyValues
      pkexecApplyProc.command = root.helperInstalled
        ? ["pkexec", "/usr/local/libexec/oma-ryzenadj-helper"].concat(Model.buildHelperApplyArgs(vals))
        : ["pkexec", "/usr/bin/ryzenadj"].concat(Model.buildRyzenAdjArgs(vals))
      pkexecApplyProc.stdoutText = ""
      pkexecApplyProc.stderrText = ""
      pkexecApplyProc.running = true
      return
    }
    root.applying = false
    root.pendingApplyValues = null
    root.handlePayload(rawText)
  }

  function pollNow() {
    if (!probeProc.running) probeProc.running = true
  }

  function readOnceWithPkexec() {
    if (pkexecReadProc.running || root.missingBinary) return
    root.errorText = ""
    pkexecReadProc.command = root.helperInstalled
      ? ["pkexec", "/usr/local/libexec/oma-ryzenadj-helper", "info"]
      : ["pkexec", "/usr/bin/ryzenadj", "-i"]
    pkexecReadProc.stdoutText = ""
    pkexecReadProc.stderrText = ""
    pkexecReadProc.running = true
  }

  function togglePause() {
    root.paused = !root.paused
    if (!root.paused) root.pollNow()
  }

  function cycleInterval() {
    root.intervalIndex = (root.intervalIndex + 1) % root.intervalOptions.length
  }

  function cycleViewMode() {
    if (root.viewMode === "gauges") root.viewMode = "table"
    else if (root.viewMode === "table") root.viewMode = "tune"
    else root.viewMode = "gauges"
  }

  function cycleChartMode() {
    if (root.chartMode === "both") root.chartMode = "power"
    else if (root.chartMode === "power") root.chartMode = "temp"
    else root.chartMode = "both"
  }

  function copySudoersRule() {
    if (copyProc.running) return
    copyProc.running = true
    root.copiedSudoers = true
    copiedResetTimer.restart()
  }

  function toggleReading() {
    root.saveSettings({ showReading: !root.showReading })
  }

  function formatGaugeValue(g) {
    if (!g) return "—"
    var vStr = g.value !== null ? Commons.I18n.formatNumber(g.value, 1) : "—"
    if (g.kind === "boost") return vStr + g.unit
    var lStr = g.limit !== null ? Commons.I18n.formatNumber(g.limit, 1) : "—"
    return vStr + " / " + lStr + " " + g.unit
  }

  function formatGaugePercent(g) {
    if (!g || g.value === null || g.limit === null || g.limit <= 0) return ""
    return Commons.I18n.formatNumber(Math.round(g.ratio * 100), 0) + "%"
  }

  function formatGaugeExtra(g) {
    if (!g || g.extraValue === null || g.extraValue === undefined) return ""
    return "(" + Commons.I18n.formatNumber(g.extraValue, 0) + g.extraUnit + ")"
  }

  function statusBadgeText() {
    if (root.paused) return strings.t("status.paused")
    if (root.hasRyzenData) return strings.t("status.live") + " · " + root.accessMode.toUpperCase()
    if (root.needsAuth) return strings.t("status.locked")
    if (root.missingBinary || root.accessMode === "error") return strings.t("status.error")
    return strings.t("status.reading")
  }

  function heroSubtitleText() {
    if (root.missingBinary) return strings.t("subtitle.unavailable")
    if (root.hasRyzenData && root.parsed.meta) {
      var m = root.parsed.meta
      if (m.family !== "") {
        return strings.t("subtitle.meta")
          .replace("%1", m.family)
          .replace("%2", m.smuVersion || "—")
          .replace("%3", m.pmTableVersion || "—")
      }
    }
    return strings.t("subtitle.locked")
  }

  function stateIpc() {
    return JSON.stringify({
      mode: root.accessMode,
      needsAuth: root.needsAuth,
      hasData: root.hasRyzenData,
      packagePowerW: root.parsed ? root.parsed.packagePowerW : null,
      coreTempC: root.parsed ? root.parsed.coreTempC : null,
      activePreset: root.effectivePresetId,
      customPreset: root.savedCustomPreset,
      reapplyOnStart: root.reapplyOnStart,
      reapplyOnDrift: root.reapplyOnDrift,
      autoNeedsSudo: root.autoNeedsSudo,
      helperInstalled: root.helperInstalled,
      viewMode: root.viewMode,
      fallback: root.fallback,
      sampleCount: root.history.length
    })
  }

  function presetsIpc() {
    return JSON.stringify(root.presets)
  }

  function applyPresetIpc(id) {
    var ok = root.applyPresetById(id)
    return JSON.stringify({ ok: ok, presetId: ok ? String(id) : "" })
  }

  ShellIpc {
    target: "io.github.mzaki9.oma-ryzenadj"

    function open() { root.open() }
    function close() { root.close() }
    function show() { root.open() }
    function hide() { root.close() }
    function toggle() { root.toggle() }
    function refresh() { root.pollNow() }
    function toggleReading() { root.toggleReading() }
    function toggleReapplyOnStart() { root.toggleReapplyOnStart() }
    function toggleReapplyOnDrift() { root.toggleReapplyOnDrift() }
    function state(): string { return root.stateIpc() }
    function presets(): string { return root.presetsIpc() }
    function applyPreset(id: string): string { return root.applyPresetIpc(id) }
  }

  onOpenedChanged: {
    if (opened) pollNow()
  }

  Component.onCompleted: {
    root.lastWatchdogTickMs = Date.now()
    if (root.reapplyOnStart && root.savedPresetId !== "") {
      startReapplyTimer.restart()
    }
  }

  Process {
    id: probeProc
    command: ["python3", root.readerScript, "--probe"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handlePayload(text)
    }
  }

  Process {
    id: applyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handleApplyResponse(text)
    }
  }

  Process {
    id: silentApplyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.handleSilentApplyResponse(text)
    }
  }

  Timer {
    id: startReapplyTimer
    interval: 1500
    repeat: false
    onTriggered: {
      if (root.reapplyOnStart && root.savedPresetId !== "") {
        root.applyPresetSilent(root.savedPresetId, "start")
      }
    }
  }

  Timer {
    id: wakeDelayTimer
    interval: 2500
    repeat: false
    onTriggered: {
      if (root.reapplyOnDrift && root.savedPresetId !== "" && !root.autoNeedsSudo) {
        root.consecutiveDriftFails = 0
        root.applyPresetSilent(root.savedPresetId, "wake")
      }
    }
  }

  Timer {
    id: driftTimer
    interval: 30000
    running: root.reapplyOnDrift && root.savedPresetId !== "" && !root.paused && !root.autoNeedsSudo
    repeat: true
    onTriggered: {
      var now = Date.now()
      if (root.lastWatchdogTickMs > 0 && (now - root.lastWatchdogTickMs) > 45000) {
        root.lastWatchdogTickMs = now
        wakeDelayTimer.restart()
        return
      }
      root.lastWatchdogTickMs = now
      if (!root.opened) root.pollNow()
    }
  }

  Connections {
    target: UPower
    function onOnBatteryChanged() {
      if (UPower.onBattery !== root.lastOnBattery) {
        root.lastOnBattery = UPower.onBattery
        if (root.reapplyOnDrift && root.savedPresetId !== "" && !root.autoNeedsSudo) {
          wakeDelayTimer.restart()
        }
      }
    }
  }

  Process {
    id: pkexecReadProc
    property string stdoutText: ""
    property string stderrText: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: pkexecReadProc.stdoutText = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: pkexecReadProc.stderrText = text
    }
    onExited: function(code) {
      if (code === 0) {
        var parsedObj = Model.parseRyzenAdjOutput(pkexecReadProc.stdoutText)
        if (!root.recordParsedTelemetry(parsedObj, "pkexec")) {
          root.errorText = Model.neutralizeMarkup(pkexecReadProc.stderrText || "No telemetry returned", 180)
        }
      } else if (code === 126 || code === 127) {
        root.errorText = strings.t("auth.canceled")
        root.needsAuth = true
      } else {
        root.errorText = Model.neutralizeMarkup(pkexecReadProc.stderrText || pkexecReadProc.stdoutText || "ryzenadj failed", 180)
      }
    }
  }

  Process {
    id: pkexecApplyProc
    property string stdoutText: ""
    property string stderrText: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: pkexecApplyProc.stdoutText = text
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: pkexecApplyProc.stderrText = text
    }
    onExited: function(code) {
      root.applying = false
      var pid = root.pendingPresetId
      root.pendingPresetId = ""
      root.pendingApplyValues = null
      if (code === 0) {
        var parsedObj = Model.parseRyzenAdjOutput(pkexecApplyProc.stdoutText)
        root.recordParsedTelemetry(parsedObj, "pkexec")
        if (pid !== "") {
          root.saveSettings({ activePreset: pid })
          var p = Model.findPresetById(root.presets, pid)
          root.showStatusBanner(strings.t("status.applied").replace("%1", p ? root.presetLabel(p) : pid))
        } else {
          root.showStatusBanner(strings.t("status.applied").replace("%1", "custom"))
        }
      } else if (code === 126 || code === 127) {
        root.showStatusBanner(strings.t("auth.canceled"))
      } else {
        var err = Model.neutralizeMarkup(pkexecApplyProc.stderrText || pkexecApplyProc.stdoutText || "ryzenadj failed", 180)
        root.showStatusBanner(strings.t("status.applyFailed").replace("%1", err))
      }
    }
  }

  Process {
    id: copyProc
    command: ["wl-copy", "--", root.helperSetupCommand]
  }

  Timer {
    id: pollTimer
    interval: root.pollIntervalMs
    running: (root.opened || root.showReading) && !root.paused && !root.needsAuth && root.accessMode !== "pkexec"
    repeat: true
    onTriggered: root.pollNow()
  }

  Timer {
    id: copiedResetTimer
    interval: 2000
    repeat: false
    onTriggered: root.copiedSudoers = false
  }

  Timer {
    id: bannerResetTimer
    interval: 3000
    repeat: false
    onTriggered: root.statusBanner = ""
  }

  readonly property string barReading: root.showReading && !button.vertical
    ? Model.formatBarReading(root.parsed, root.fallback, Commons.I18n.formatNumber)
    : ""

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\uf2db"
    labelText: root.barReading
    slotSize: Style.bar.iconSlot * (root.barReading !== "" && !vertical ? 2.2 : 1)
    tooltipText: Model.formatBarTooltip(
      root.parsed,
      root.fallback,
      root.accessMode,
      root.needsAuth,
      Commons.I18n.formatNumber,
      strings.t
    )
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggleReading()
      else if (mouseButton === Qt.LeftButton) root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(430))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      implicitHeight: mainColumn.implicitHeight

      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onActivateRequested: {
        if (root.viewMode === "tune") root.applyDraftSettings()
        else if (root.hasRyzenData) root.togglePause()
        else if (root.needsAuth) root.readOnceWithPkexec()
      }
      onTextKey: function(t, _mods) {
        if (t === "r" || t === "R") root.pollNow()
        else if (t === "v" || t === "V") root.cycleViewMode()
        else if (t === "t" || t === "T") root.viewMode = (root.viewMode === "tune" ? "gauges" : "tune")
        else if (t === "g" || t === "G") root.cycleChartMode()
        else if (t >= "1" && t <= "5") {
          var idx = parseInt(t, 10) - 1
          if (idx >= 0 && idx < root.presets.length) root.applyPresetById(root.presets[idx].id)
        }
      }

      Column {
        id: mainColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(12)

        // ---------- Hero Header ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroNumbers.implicitHeight)

          Text {
            id: heroIcon
            textFormat: Text.PlainText
            text: "\uf2db"
            color: root.fg
            font.family: root.ff
            font.pixelSize: Style.font.display
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Column {
            id: heroLabels
            anchors.left: heroIcon.right
            anchors.leftMargin: Style.space(12)
            anchors.right: heroNumbers.left
            anchors.rightMargin: Style.space(10)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Row {
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                text: strings.t("title")
                color: root.fg
                font.family: root.ff
                font.pixelSize: Style.font.title
                font.bold: true
              }

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                radius: Style.space(4)
                color: root.hasRyzenData && !root.paused
                  ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18)
                  : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.1)
                implicitWidth: badgeText.implicitWidth + Style.space(10)
                implicitHeight: badgeText.implicitHeight + Style.space(4)

                Text {
                  id: badgeText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.statusBadgeText()
                  color: root.hasRyzenData && !root.paused ? Commons.Color.accent : root.fg
                  font.family: root.ff
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: root.heroSubtitleText()
              color: Commons.Color.muted
              font.family: root.ff
              font.pixelSize: Style.font.caption
              elide: Text.ElideRight
            }
          }

          Column {
            id: heroNumbers
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(1)

            Text {
              anchors.right: parent.right
              textFormat: Text.PlainText
              text: {
                if (root.parsed && root.parsed.packagePowerW !== null) {
                  return Commons.I18n.formatNumber(root.parsed.packagePowerW, 1) + " W"
                }
                if (root.fallback && root.fallback.cpuTempC !== null && root.fallback.cpuTempC !== undefined) {
                  return Commons.I18n.formatNumber(root.fallback.cpuTempC, 1) + " °C"
                }
                return "—"
              }
              color: root.fg
              font.family: root.ff
              font.pixelSize: Style.font.heading
              font.bold: true
            }

            Text {
              anchors.right: parent.right
              visible: root.parsed && root.parsed.coreTempC !== null
              textFormat: Text.PlainText
              text: root.parsed && root.parsed.coreTempC !== null
                ? Commons.I18n.formatNumber(root.parsed.coreTempC, 1) + " °C"
                : ""
              color: (root.parsed && root.parsed.coreTempC !== null && root.parsed.coreTempLimitC !== null && root.parsed.coreTempC >= root.parsed.coreTempLimitC * 0.9)
                ? Commons.Color.urgent
                : Commons.Color.muted
              font.family: root.ff
              font.pixelSize: Style.font.bodySmall
            }
          }
        }

        // ---------- 1-Click Power Presets ----------
        Column {
          visible: !root.missingBinary
          width: parent.width
          spacing: Style.space(6)

          Item {
            width: parent.width
            implicitHeight: Math.max(presetHdr.implicitHeight, presetSummary.implicitHeight)

            PanelSectionHeader {
              id: presetHdr
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("section.presets").toUpperCase()
              foreground: root.fg
              fontFamily: root.ff
            }

            Text {
              id: presetSummary
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              textFormat: Text.PlainText
              text: root.activePresetSummary()
              color: Commons.Color.muted
              font.family: root.ff
              font.pixelSize: Style.font.caption
            }
          }

          Row {
            id: presetRow
            width: parent.width
            spacing: Style.space(5)
            readonly property real cellWidth: root.presets.length > 0
              ? (width - spacing * (root.presets.length - 1)) / root.presets.length
              : 0

            Repeater {
              model: root.presets
              Button {
                required property var modelData
                width: presetRow.cellWidth
                text: root.presetLabel(modelData)
                tooltipText: root.presetTooltip(modelData)
                fontSize: Style.font.caption
                foreground: root.fg
                fontFamily: root.ff
                bordered: true
                active: root.effectivePresetId === modelData.id
                onClicked: if (!root.applying) root.applyPresetById(modelData.id)
              }
            }
          }

          Text {
            visible: root.statusBanner !== ""
            width: parent.width
            textFormat: Text.PlainText
            text: root.statusBanner
            color: Commons.Color.accent
            font.family: root.ff
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        // ---------- View Toolbar ----------
        Item {
          width: parent.width
          implicitHeight: Math.max(viewRow.implicitHeight, chartRow.implicitHeight)

          Row {
            id: viewRow
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            Button {
              text: strings.t("view.gauges")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.viewMode === "gauges"
              onClicked: root.viewMode = "gauges"
            }

            Button {
              visible: root.hasRyzenData
              text: strings.t("view.table")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.viewMode === "table"
              onClicked: root.viewMode = "table"
            }

            Button {
              text: strings.t("view.tune")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.viewMode === "tune"
              onClicked: root.viewMode = "tune"
            }
          }

          Row {
            id: chartRow
            visible: root.hasRyzenData && root.viewMode === "gauges"
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            Button {
              text: strings.t("chart.modeBoth")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.chartMode === "both"
              onClicked: root.chartMode = "both"
            }

            Button {
              text: strings.t("chart.modePower")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.chartMode === "power"
              onClicked: root.chartMode = "power"
            }

            Button {
              text: strings.t("chart.modeTemp")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.chartMode === "temp"
              onClicked: root.chartMode = "temp"
            }
          }
        }

        // ---------- Tune View ----------
        Flickable {
          id: tuneFlick
          visible: root.viewMode === "tune"
          width: parent.width
          height: Math.min(tuneView.implicitHeight, Style.space(420))
          contentWidth: width
          contentHeight: tuneView.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          TuneView {
            id: tuneView
            width: tuneFlick.width
            bar: root.bar
            foreground: root.fg
            accent: Commons.Color.accent
            urgent: Commons.Color.urgent
            muted: Commons.Color.muted
            fontFamily: root.ff
            stapmW: root.draftStapmW
            fastW: root.draftFastW
            slowW: root.draftSlowW
            tctlC: root.draftTctlC
            perfMode: root.draftPerfMode
            applying: root.applying
            hasLiveData: root.hasRyzenData
            reapplyOnStart: root.reapplyOnStart
            reapplyOnDrift: root.reapplyOnDrift
            autoNeedsSudo: root.autoNeedsSudo
            stapmLabel: strings.t("tune.stapm")
            fastLabel: strings.t("tune.fast")
            slowLabel: strings.t("tune.slow")
            tctlLabel: strings.t("tune.tctl")
            perfModeHeader: strings.t("section.perfMode")
            modeAutoLabel: strings.t("tune.modeAuto")
            modeSavingLabel: strings.t("tune.modeSaving")
            modePerfLabel: strings.t("tune.modePerf")
            applyLabel: strings.t("action.apply")
            applyingLabel: strings.t("action.applying")
            loadLiveLabel: strings.t("action.loadCurrent")
            saveCustomLabel: strings.t("action.saveCustom")
            automationHeader: strings.t("section.automation")
            reapplyStartLabel: strings.t("auto.reapplyStart")
            reapplyStartDesc: strings.t("auto.reapplyStartDesc")
            reapplyDriftLabel: strings.t("auto.reapplyDrift")
            reapplyDriftDesc: strings.t("auto.reapplyDriftDesc")
            autoNeedsSudoHint: strings.t("auto.needsSudoHint")
            onStapmEdited: function(v) { root.draftStapmW = v }
            onFastEdited: function(v) { root.draftFastW = v }
            onSlowEdited: function(v) { root.draftSlowW = v }
            onTctlEdited: function(v) { root.draftTctlC = v }
            onPerfModeSelected: function(m) { root.draftPerfMode = m }
            onApplyRequested: root.applyDraftSettings()
            onSaveCustomRequested: root.saveDraftAsCustomPreset()
            onLoadLiveRequested: root.loadLiveIntoDraft()
            onReapplyStartToggled: root.toggleReapplyOnStart()
            onReapplyDriftToggled: root.toggleReapplyOnDrift()
          }
        }

        // ---------- Locked / Auth View ----------
        Column {
          visible: !root.hasRyzenData && root.viewMode !== "tune"
          width: parent.width
          spacing: Style.space(10)

          // Unprivileged hwmon baseline card
          Rectangle {
            visible: root.hasFallbackData
            width: parent.width
            implicitHeight: baselineCol.implicitHeight + Style.space(16)
            radius: Style.cornerRadius
            color: Style.normalFillFor(root.fg, Commons.Color.accent, Commons.Color.urgent)
            border.width: Style.normalBorderWidth
            border.color: Style.normalBorderFor(root.fg, Commons.Color.accent, Commons.Color.urgent)

            Column {
              id: baselineCol
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(8)
              spacing: Style.space(8)

              PanelSectionHeader {
                text: strings.t("section.baseline").toUpperCase()
                foreground: root.fg
                fontFamily: root.ff
              }

              Row {
                width: parent.width
                spacing: Style.space(16)

                Column {
                  width: (parent.width - parent.spacing) / 2
                  spacing: Style.spacing.labelGap
                  InfoPair {
                    label: strings.t("baseline.cpuTemp")
                    value: root.fallback && root.fallback.cpuTempC !== null && root.fallback.cpuTempC !== undefined
                      ? Commons.I18n.formatNumber(root.fallback.cpuTempC, 1) + " °C" : "—"
                  }
                  InfoPair {
                    label: strings.t("baseline.cpuClock")
                    value: root.fallback && root.fallback.cpuFreqMHz !== null && root.fallback.cpuFreqMHz !== undefined
                      ? Commons.I18n.formatNumber(root.fallback.cpuFreqMHz, 0) + " MHz" : "—"
                  }
                }

                Column {
                  width: (parent.width - parent.spacing) / 2
                  spacing: Style.spacing.labelGap
                  InfoPair {
                    label: strings.t("baseline.gpuTemp")
                    value: root.fallback && root.fallback.gpuTempC !== null && root.fallback.gpuTempC !== undefined
                      ? Commons.I18n.formatNumber(root.fallback.gpuTempC, 1) + " °C" : "—"
                  }
                  InfoPair {
                    label: strings.t("baseline.gpuPower")
                    value: root.fallback && root.fallback.gpuPowerW !== null && root.fallback.gpuPowerW !== undefined
                      ? Commons.I18n.formatNumber(root.fallback.gpuPowerW, 1) + " W" : "—"
                  }
                }
              }
            }
          }

          // Privilege prompt card
          Rectangle {
            width: parent.width
            implicitHeight: authCol.implicitHeight + Style.space(18)
            radius: Style.cornerRadius
            color: Style.normalFillFor(root.fg, Commons.Color.accent, Commons.Color.urgent)
            border.width: Style.normalBorderWidth
            border.color: Style.normalBorderFor(root.fg, Commons.Color.accent, Commons.Color.urgent)

            Column {
              id: authCol
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.margins: Style.space(9)
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                width: parent.width
                text: strings.t("auth.title")
                color: root.fg
                font.family: root.ff
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }

              Text {
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.WordWrap
                text: strings.t("auth.body")
                color: Commons.Color.muted
                font.family: root.ff
                font.pixelSize: Style.font.caption
              }

              Text {
                visible: root.errorText !== ""
                textFormat: Text.PlainText
                width: parent.width
                wrapMode: Text.WordWrap
                text: root.errorText
                color: Commons.Color.urgent
                font.family: root.ff
                font.pixelSize: Style.font.caption
              }

              Row {
                width: parent.width
                spacing: Style.space(8)

                Button {
                  visible: !root.missingBinary
                  text: strings.t("action.unlock")
                  fontSize: Style.font.bodySmall
                  foreground: root.fg
                  fontFamily: root.ff
                  bordered: true
                  active: true
                  onClicked: root.readOnceWithPkexec()
                }

                Button {
                  visible: !root.missingBinary
                  text: root.copiedSudoers ? strings.t("action.copied") : strings.t("action.copySudoers")
                  fontSize: Style.font.bodySmall
                  foreground: root.fg
                  fontFamily: root.ff
                  bordered: true
                  onClicked: root.copySudoersRule()
                }
              }
            }
          }
        }

        // ---------- Live Telemetry View ----------
        Column {
          visible: root.hasRyzenData && root.viewMode !== "tune"
          width: parent.width
          spacing: Style.space(10)

          SparklineCanvas {
            visible: root.viewMode === "gauges"
            history: root.history
            chartMode: root.chartMode
            powerLimitW: root.parsed && root.parsed.stapmLimitW !== null ? root.parsed.stapmLimitW : 0
            tempLimitC: root.parsed && root.parsed.coreTempLimitC !== null ? root.parsed.coreTempLimitC : 95
            foreground: root.fg
            accent: Commons.Color.accent
            urgent: Commons.Color.urgent
            muted: Commons.Color.muted
            fontFamily: root.ff
            waitingText: strings.t("chart.waiting")
            powerLegend: strings.t("chart.modePower")
            tempLegend: strings.t("chart.modeTemp")
            limitLegend: strings.t("chart.limit")
          }

          // Scrollable gauges or raw PM table
          Flickable {
            id: dataFlick
            width: parent.width
            height: Math.min(scrollCol.implicitHeight, Style.space(340))
            contentWidth: width
            contentHeight: scrollCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds

            Column {
              id: scrollCol
              width: dataFlick.width
              spacing: Style.space(10)

              // ---- Gauges mode ----
              GaugeSection {
                visible: root.viewMode === "gauges" && root.parsed && root.parsed.visibleGroups.power.length > 0
                title: strings.t("section.power")
                gauges: root.parsed ? root.parsed.visibleGroups.power : []
              }

              GaugeSection {
                visible: root.viewMode === "gauges" && root.parsed && root.parsed.visibleGroups.thermal.length > 0
                title: strings.t("section.thermal")
                gauges: root.parsed ? root.parsed.visibleGroups.thermal : []
              }

              GaugeSection {
                visible: root.viewMode === "gauges" && root.parsed && root.parsed.visibleGroups.vrm.length > 0
                title: strings.t("section.vrm")
                gauges: root.parsed ? root.parsed.visibleGroups.vrm : []
              }

              GaugeSection {
                visible: root.viewMode === "gauges" && root.parsed && root.parsed.visibleGroups.boost.length > 0
                title: strings.t("section.boost")
                gauges: root.parsed ? root.parsed.visibleGroups.boost : []
              }

              // ---- Raw table mode ----
              Column {
                visible: root.viewMode === "table"
                width: parent.width
                spacing: Style.space(4)

                PanelSeparator { foreground: root.fg }

                Item {
                  width: parent.width
                  implicitHeight: Style.space(20)

                  Text {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.44
                    textFormat: Text.PlainText
                    text: strings.t("table.metric").toUpperCase()
                    color: Commons.Color.muted
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Text {
                    anchors.left: parent.left
                    anchors.leftMargin: parent.width * 0.44
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.24
                    horizontalAlignment: Text.AlignRight
                    textFormat: Text.PlainText
                    text: strings.t("table.value").toUpperCase()
                    color: Commons.Color.muted
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }

                  Text {
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width * 0.28
                    horizontalAlignment: Text.AlignRight
                    textFormat: Text.PlainText
                    text: strings.t("table.parameter").toUpperCase()
                    color: Commons.Color.muted
                    font.family: root.ff
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                }

                Repeater {
                  model: root.parsed ? root.parsed.rows : []

                  delegate: Item {
                    required property var modelData
                    required property int index
                    width: scrollCol.width
                    implicitHeight: Style.space(22)

                    Rectangle {
                      anchors.fill: parent
                      radius: Style.space(3)
                      color: index % 2 === 0 ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04) : "transparent"
                    }

                    Text {
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(4)
                      anchors.verticalCenter: parent.verticalCenter
                      width: parent.width * 0.42
                      textFormat: Text.PlainText
                      text: modelData.name
                      color: root.fg
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }

                    Text {
                      anchors.left: parent.left
                      anchors.leftMargin: parent.width * 0.44
                      anchors.verticalCenter: parent.verticalCenter
                      width: parent.width * 0.24
                      horizontalAlignment: Text.AlignRight
                      textFormat: Text.PlainText
                      text: modelData.rawValue
                      color: modelData.value === null ? Commons.Color.muted : root.fg
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                    }

                    Text {
                      anchors.right: parent.right
                      anchors.rightMargin: Style.space(4)
                      anchors.verticalCenter: parent.verticalCenter
                      width: parent.width * 0.28
                      horizontalAlignment: Text.AlignRight
                      textFormat: Text.PlainText
                      text: modelData.param
                      color: Commons.Color.muted
                      font.family: root.ff
                      font.pixelSize: Style.font.caption
                      elide: Text.ElideRight
                    }
                  }
                }
              }
            }
          }
        }

        // ---------- Footer Controls ----------
        PanelSeparator { foreground: root.fg }

        Item {
          width: parent.width
          implicitHeight: footerLeft.implicitHeight

          Row {
            id: footerLeft
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)

            Button {
              text: strings.t("action.refresh")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              onClicked: root.pollNow()
            }

            Button {
              visible: root.hasRyzenData
              text: root.paused ? strings.t("action.resume") : strings.t("action.pause")
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              active: root.paused
              onClicked: root.togglePause()
            }

            Button {
              text: Commons.I18n.formatNumber(root.pollIntervalMs / 1000, 0) + "s"
              fontSize: Style.font.caption
              foreground: root.fg
              fontFamily: root.ff
              bordered: true
              onClicked: root.cycleInterval()
            }
          }
        }
      }
    }
  }

  component GaugeSection: Column {
    property string title: ""
    property var gauges: []

    width: parent ? parent.width : implicitWidth
    spacing: Style.space(8)

    PanelSeparator { foreground: root.fg }

    PanelSectionHeader {
      text: title.toUpperCase()
      foreground: root.fg
      fontFamily: root.ff
    }

    Repeater {
      model: gauges
      delegate: GaugeRow {
        required property var modelData
        label: modelData.label
        param: modelData.param
        valueText: root.formatGaugeValue(modelData)
        percentText: root.formatGaugePercent(modelData)
        extraText: root.formatGaugeExtra(modelData)
        ratio: modelData.ratio
        tone: modelData.tone
        foreground: root.fg
        accent: Commons.Color.accent
        urgent: Commons.Color.urgent
        fontFamily: root.ff
      }
    }
  }

  component InfoPair: Row {
    property string label: ""
    property string value: ""

    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      text: label
      color: root.fg
      opacity: 0.6
      font.family: root.ff
      font.pixelSize: Style.font.bodySmall
    }

    Item {
      width: Math.max(0, parent.width - parent.children[0].implicitWidth - parent.children[2].implicitWidth - parent.spacing * 2)
      height: 1
    }

    Text {
      textFormat: Text.PlainText
      text: value
      color: root.fg
      font.family: root.ff
      font.pixelSize: Style.font.bodySmall
    }
  }
}
