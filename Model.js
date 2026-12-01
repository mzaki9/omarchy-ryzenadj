// Pure JS telemetry parser, gauge normalizer, and history helpers for io.github.mzaki9.oma-ryzenadj.
// Compatible with both QML (`import "Model.js" as Model`) and Node.js (`require`).

var MAX_OUTPUT_CHARS = 65536
var MAX_PAYLOAD_CHARS = 131072
var MAX_ROWS = 128

function neutralizeMarkup(value, maxLen) {
  var limit = (typeof maxLen === "number" && maxLen > 0) ? maxLen : 160
  var s = value === undefined || value === null ? "" : String(value)
  s = s.replace(/[\x00-\x1f\x7f]/g, " ")
  s = s.replace(/[<>&]/g, " ")
  s = s.replace(/\s+/g, " ").replace(/^\s+|\s+$/g, "")
  if (s.length > limit) s = s.slice(0, limit)
  return s
}

function parseNumber(raw) {
  if (raw === undefined || raw === null) return null
  var s = String(raw).replace(/^\s+|\s+$/g, "").toLowerCase()
  if (s === "" || s === "nan" || s === "-nan" || s === "inf" || s === "-inf") return null
  var n = Number(s)
  return isFinite(n) ? n : null
}

function computeGaugeRatio(value, limit) {
  var v = Number(value)
  var l = Number(limit)
  if (value === null || limit === null || !isFinite(v) || !isFinite(l) || l <= 0) return 0
  var ratio = v / l
  if (ratio < 0) return 0
  if (ratio > 1) return 1
  return ratio
}

function gaugeTone(ratio, kind) {
  if (kind === "boost") return "normal"
  var r = Number(ratio)
  if (!isFinite(r)) return "normal"
  if (r >= 0.92) return "critical"
  if (r >= 0.78) return "warn"
  return "normal"
}

function _buildGauge(id, label, valEntry, limEntry, unit, param, kind, extraEntry, extraUnit) {
  var value = valEntry ? valEntry.value : null
  var limit = kind === "boost" ? 100 : (limEntry ? limEntry.value : null)
  var supported = kind === "boost"
    ? (value !== null)
    : (value !== null || limit !== null)
  var ratio = computeGaugeRatio(value, limit)
  var extraValue = extraEntry ? extraEntry.value : null
  return {
    id: id,
    label: label,
    value: value,
    limit: limit,
    unit: unit,
    param: param,
    kind: kind,
    ratio: ratio,
    tone: gaugeTone(ratio, kind),
    supported: supported,
    extraValue: extraValue,
    extraUnit: extraUnit || ""
  }
}

function parseRyzenAdjOutput(raw) {
  var text = raw === undefined || raw === null ? "" : String(raw)
  var truncated = text.length > MAX_OUTPUT_CHARS
  if (truncated) text = text.slice(0, MAX_OUTPUT_CHARS)

  var meta = {
    family: "",
    smuVersion: "",
    ryzenAdjVersion: "",
    pmTableVersion: ""
  }
  var rows = []
  var byName = {}

  var lines = text.split(/\r?\n/)
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    if (!line) continue

    var famMatch = line.match(/^\s*CPU Family:\s*(.+)$/)
    if (famMatch) { meta.family = neutralizeMarkup(famMatch[1], 80); continue }

    var smuMatch = line.match(/^\s*SMU BIOS Interface Version:\s*(.+)$/)
    if (smuMatch) { meta.smuVersion = neutralizeMarkup(smuMatch[1], 40); continue }

    var verMatch = line.match(/^\s*Version:\s*(.+)$/)
    if (verMatch) { meta.ryzenAdjVersion = neutralizeMarkup(verMatch[1], 40); continue }

    var pmMatch = line.match(/^\s*PM Table Version:\s*(.+)$/)
    if (pmMatch) { meta.pmTableVersion = neutralizeMarkup(pmMatch[1], 40); continue }

    if (line.indexOf("|") >= 0 && rows.length < MAX_ROWS) {
      var trimmed = line.replace(/^\s+|\s+$/g, "")
      if (trimmed.charAt(0) !== "|") continue
      var parts = trimmed.split("|")
      if (parts.length < 4) continue
      var nameRaw = parts[1].replace(/^\s+|\s+$/g, "")
      var valRaw = parts[2].replace(/^\s+|\s+$/g, "")
      var paramRaw = parts[3].replace(/^\s+|\s+$/g, "")
      if (!nameRaw || nameRaw === "Name" || /^[-]+$/.test(nameRaw)) continue

      var cleanName = neutralizeMarkup(nameRaw, 64)
      var cleanValRaw = neutralizeMarkup(valRaw, 32)
      var cleanParam = neutralizeMarkup(paramRaw, 64)
      var numVal = parseNumber(valRaw)
      var entry = {
        name: cleanName,
        rawValue: cleanValRaw,
        value: numVal,
        param: cleanParam
      }
      rows.push(entry)
      byName[cleanName.toUpperCase()] = entry
    }
  }

  var powerGauges = [
    _buildGauge("stapm", "STAPM", byName["STAPM VALUE"], byName["STAPM LIMIT"], "W", "stapm-limit", "power", byName["STAPMTIMECONST"], "s"),
    _buildGauge("pptFast", "PPT Fast", byName["PPT VALUE FAST"], byName["PPT LIMIT FAST"], "W", "fast-limit", "power"),
    _buildGauge("pptSlow", "PPT Slow", byName["PPT VALUE SLOW"], byName["PPT LIMIT SLOW"], "W", "slow-limit", "power", byName["SLOWPPTTIMECONST"], "s"),
    _buildGauge("pptApu", "APU Slow", byName["PPT VALUE APU"], byName["PPT LIMIT APU"], "W", "apu-slow-limit", "power")
  ]

  var thermalGauges = [
    _buildGauge("coreTctl", "Core Tctl", byName["THM VALUE CORE"], byName["THM LIMIT CORE"], "°C", "tctl-temp", "thermal"),
    _buildGauge("apuSkin", "APU Skin", byName["STT VALUE APU"], byName["STT LIMIT APU"], "°C", "apu-skin-temp", "thermal"),
    _buildGauge("dgpuSkin", "dGPU Skin", byName["STT VALUE DGPU"], byName["STT LIMIT DGPU"], "°C", "dgpu-skin-temp", "thermal")
  ]

  var vrmGauges = [
    _buildGauge("tdcVdd", "TDC VDD", byName["TDC VALUE VDD"], byName["TDC LIMIT VDD"], "A", "vrm-current", "vrm"),
    _buildGauge("edcVdd", "EDC VDD", byName["EDC VALUE VDD"], byName["EDC LIMIT VDD"], "A", "vrmmax-current", "vrm"),
    _buildGauge("tdcSoc", "TDC SoC", byName["TDC VALUE SOC"], byName["TDC LIMIT SOC"], "A", "vrmsoc-current", "vrm"),
    _buildGauge("edcSoc", "EDC SoC", byName["EDC VALUE SOC"], byName["EDC LIMIT SOC"], "A", "vrmsocmax-current", "vrm")
  ]

  var boostGauges = [
    _buildGauge("cclkSetpoint", "CCLK Setpoint", byName["CCLK BOOST SETPOINT"], null, "%", "power-saving / max-performance", "boost"),
    _buildGauge("cclkBusy", "CCLK Busy", byName["CCLK BUSY VALUE"], null, "%", "", "boost")
  ]

  function supportedOnly(list) {
    var out = []
    for (var j = 0; j < list.length; j++) {
      if (list[j].supported) out.push(list[j])
    }
    return out
  }

  var groups = {
    power: powerGauges,
    thermal: thermalGauges,
    vrm: vrmGauges,
    boost: boostGauges
  }

  var visibleGroups = {
    power: supportedOnly(powerGauges),
    thermal: supportedOnly(thermalGauges),
    vrm: supportedOnly(vrmGauges),
    boost: supportedOnly(boostGauges)
  }

  var pptFastVal = byName["PPT VALUE FAST"] ? byName["PPT VALUE FAST"].value : null
  var stapmVal = byName["STAPM VALUE"] ? byName["STAPM VALUE"].value : null
  var stapmLim = byName["STAPM LIMIT"] ? byName["STAPM LIMIT"].value : null
  var thmCoreVal = byName["THM VALUE CORE"] ? byName["THM VALUE CORE"].value : null
  var thmCoreLim = byName["THM LIMIT CORE"] ? byName["THM LIMIT CORE"].value : null

  return {
    meta: meta,
    rows: rows,
    byName: byName,
    groups: groups,
    visibleGroups: visibleGroups,
    packagePowerW: pptFastVal !== null ? pptFastVal : stapmVal,
    stapmValueW: stapmVal,
    stapmLimitW: stapmLim,
    coreTempC: thmCoreVal,
    coreTempLimitC: thmCoreLim,
    truncated: truncated
  }
}

function parseHelperPayload(line) {
  var empty = {
    ok: false,
    mode: "error",
    needsAuth: false,
    missing: false,
    helperInstalled: false,
    applied: false,
    applyOk: false,
    presetId: "",
    error: "Invalid helper payload",
    parsed: null,
    fallback: {},
    ts: 0
  }
  if (line === undefined || line === null) return empty
  var s = String(line).replace(/^\s+|\s+$/g, "")
  if (!s || s.length > MAX_PAYLOAD_CHARS) return empty

  var obj = null
  try {
    obj = JSON.parse(s)
  } catch (e) {
    return empty
  }
  if (!obj || typeof obj !== "object") return empty

  var ok = obj.ok === true
  var fb = (obj.fallback && typeof obj.fallback === "object") ? obj.fallback : {}
  var cleanFallback = {
    cpuTempC: parseNumber(fb.cpuTempC),
    gpuTempC: parseNumber(fb.gpuTempC),
    gpuPowerW: parseNumber(fb.gpuPowerW),
    cpuFreqMHz: parseNumber(fb.cpuFreqMHz)
  }

  return {
    ok: ok,
    mode: neutralizeMarkup(obj.mode || (ok ? "direct" : "error"), 24),
    needsAuth: obj.needsAuth === true,
    missing: obj.missing === true,
    helperInstalled: obj.helperInstalled === true,
    applied: obj.applied === true,
    applyOk: obj.applyOk === true,
    presetId: neutralizeMarkup(obj.presetId || "", 40),
    error: obj.error ? neutralizeMarkup(obj.error, 200) : "",
    parsed: ok ? parseRyzenAdjOutput(obj.output || "") : null,
    fallback: cleanFallback,
    ts: typeof obj.ts === "number" && isFinite(obj.ts) ? obj.ts : 0
  }
}

var BUILTIN_PRESETS = [
  { id: "silent", labelKey: "preset.silent", fallbackLabel: "Silent", stapmW: 20, fastW: 25, slowW: 22, tctlC: 75, perfMode: "power-saving" },
  { id: "balanced", labelKey: "preset.balanced", fallbackLabel: "Balanced", stapmW: 35, fastW: 45, slowW: 40, tctlC: 85, perfMode: "power-saving" },
  { id: "performance", labelKey: "preset.performance", fallbackLabel: "Perf", stapmW: 50, fastW: 60, slowW: 54, tctlC: 92, perfMode: "max-performance" },
  { id: "turbo", labelKey: "preset.turbo", fallbackLabel: "Turbo", stapmW: 65, fastW: 75, slowW: 65, tctlC: 95, perfMode: "max-performance" }
]

var DEFAULT_CUSTOM_PRESET = {
  stapmW: 35,
  fastW: 45,
  slowW: 40,
  tctlC: 85,
  perfMode: "auto"
}

function _clampInt(val, min, max, fallback) {
  var n = parseNumber(val)
  if (n === null) return fallback
  var r = Math.round(n)
  if (r < min) return min
  if (r > max) return max
  return r
}

function clampPresetValues(spec) {
  var src = (spec && typeof spec === "object") ? spec : {}
  var mode = typeof src.perfMode === "string" ? src.perfMode : DEFAULT_CUSTOM_PRESET.perfMode
  if (mode !== "power-saving" && mode !== "max-performance" && mode !== "auto") {
    mode = DEFAULT_CUSTOM_PRESET.perfMode
  }
  return {
    stapmW: _clampInt(src.stapmW, 10, 100, DEFAULT_CUSTOM_PRESET.stapmW),
    fastW: _clampInt(src.fastW, 10, 120, DEFAULT_CUSTOM_PRESET.fastW),
    slowW: _clampInt(src.slowW, 10, 100, DEFAULT_CUSTOM_PRESET.slowW),
    tctlC: _clampInt(src.tctlC, 55, 100, DEFAULT_CUSTOM_PRESET.tctlC),
    perfMode: mode
  }
}

function buildPresetList(customPreset) {
  var list = []
  for (var i = 0; i < BUILTIN_PRESETS.length; i++) {
    var p = BUILTIN_PRESETS[i]
    list.push({
      id: p.id,
      labelKey: p.labelKey,
      fallbackLabel: p.fallbackLabel,
      stapmW: p.stapmW,
      fastW: p.fastW,
      slowW: p.slowW,
      tctlC: p.tctlC,
      perfMode: p.perfMode,
      isCustom: false
    })
  }
  var custom = clampPresetValues(customPreset)
  list.push({
    id: "custom",
    labelKey: "preset.custom",
    fallbackLabel: "Custom",
    stapmW: custom.stapmW,
    fastW: custom.fastW,
    slowW: custom.slowW,
    tctlC: custom.tctlC,
    perfMode: custom.perfMode,
    isCustom: true
  })
  return list
}

function findPresetById(presets, id) {
  if (!Array.isArray(presets) || !id) return null
  var target = String(id)
  for (var i = 0; i < presets.length; i++) {
    if (presets[i] && presets[i].id === target) return presets[i]
  }
  return null
}

function _approxEqual(a, b, tol) {
  return typeof a === "number" && isFinite(a) && typeof b === "number" && isFinite(b) && Math.abs(a - b) <= tol
}

function matchActivePreset(parsed, presets) {
  if (!parsed || !parsed.byName || !Array.isArray(presets)) return ""
  var byName = parsed.byName
  var stapm = byName["STAPM LIMIT"] ? byName["STAPM LIMIT"].value : null
  var fast = byName["PPT LIMIT FAST"] ? byName["PPT LIMIT FAST"].value : null
  var slow = byName["PPT LIMIT SLOW"] ? byName["PPT LIMIT SLOW"].value : null
  var tctl = byName["THM LIMIT CORE"] ? byName["THM LIMIT CORE"].value : null
  if (stapm === null || fast === null || slow === null || tctl === null) return ""

  for (var i = 0; i < presets.length; i++) {
    var p = presets[i]
    if (!p) continue
    if (_approxEqual(stapm, p.stapmW, 1) &&
        _approxEqual(fast, p.fastW, 1) &&
        _approxEqual(slow, p.slowW, 1) &&
        _approxEqual(tctl, p.tctlC, 1)) {
      return p.id
    }
  }
  return ""
}

function extractLiveLimits(parsed, fallbackSpec) {
  var fb = clampPresetValues(fallbackSpec)
  if (!parsed || !parsed.byName) return fb
  var byName = parsed.byName
  return clampPresetValues({
    stapmW: byName["STAPM LIMIT"] && byName["STAPM LIMIT"].value !== null ? byName["STAPM LIMIT"].value : fb.stapmW,
    fastW: byName["PPT LIMIT FAST"] && byName["PPT LIMIT FAST"].value !== null ? byName["PPT LIMIT FAST"].value : fb.fastW,
    slowW: byName["PPT LIMIT SLOW"] && byName["PPT LIMIT SLOW"].value !== null ? byName["PPT LIMIT SLOW"].value : fb.slowW,
    tctlC: byName["THM LIMIT CORE"] && byName["THM LIMIT CORE"].value !== null ? byName["THM LIMIT CORE"].value : fb.tctlC,
    perfMode: fb.perfMode
  })
}

function buildApplySpec(values, presetId) {
  var clamped = clampPresetValues(values)
  return {
    stapmW: clamped.stapmW,
    fastW: clamped.fastW,
    slowW: clamped.slowW,
    tctlC: clamped.tctlC,
    perfMode: clamped.perfMode,
    presetId: neutralizeMarkup(presetId || "", 40)
  }
}

function buildRyzenAdjArgs(values) {
  var c = clampPresetValues(values)
  var args = [
    "--stapm-limit=" + (c.stapmW * 1000),
    "--fast-limit=" + (c.fastW * 1000),
    "--slow-limit=" + (c.slowW * 1000),
    "--tctl-temp=" + c.tctlC
  ]
  if (c.perfMode === "power-saving") args.push("--power-saving")
  else if (c.perfMode === "max-performance") args.push("--max-performance")
  args.push("-i")
  return args
}

function buildHelperApplyArgs(values) {
  var c = clampPresetValues(values)
  return [
    "apply",
    String(c.stapmW),
    String(c.fastW),
    String(c.slowW),
    String(c.tctlC),
    c.perfMode
  ]
}

function hasLimitDrifted(parsed, preset, tolerance) {
  var tol = (typeof tolerance === "number" && isFinite(tolerance) && tolerance >= 0) ? tolerance : 2
  if (!parsed || !parsed.byName || !preset) return false
  var byName = parsed.byName
  var pairs = [
    ["STAPM LIMIT", preset.stapmW],
    ["PPT LIMIT FAST", preset.fastW],
    ["PPT LIMIT SLOW", preset.slowW],
    ["THM LIMIT CORE", preset.tctlC]
  ]
  var checked = 0
  for (var i = 0; i < pairs.length; i++) {
    var entry = byName[pairs[i][0]]
    var expected = pairs[i][1]
    if (!entry || entry.value === null || !isFinite(entry.value) || typeof expected !== "number" || !isFinite(expected)) {
      continue
    }
    checked++
    if (Math.abs(entry.value - expected) > tol) return true
  }
  return checked > 0 ? false : false
}

function shouldReapplyForDrift(parsed, preset, lastAttemptMs, nowMs, cooldownMs) {
  var cd = (typeof cooldownMs === "number" && isFinite(cooldownMs) && cooldownMs > 0) ? cooldownMs : 30000
  if (!parsed || !preset) return false
  if (typeof lastAttemptMs === "number" && lastAttemptMs > 0 && typeof nowMs === "number" && (nowMs - lastAttemptMs) < cd) {
    return false
  }
  return hasLimitDrifted(parsed, preset, 2)
}

function appendHistory(history, sample, maxPoints) {
  var cap = (typeof maxPoints === "number" && maxPoints > 0) ? maxPoints : 45
  var list = Array.isArray(history) ? history.slice() : []
  if (!sample || typeof sample !== "object") return list

  var powerW = parseNumber(sample.powerW)
  var stapmW = parseNumber(sample.stapmW)
  var limitW = parseNumber(sample.limitW)
  var tempC = parseNumber(sample.tempC)
  var tempLimitC = parseNumber(sample.tempLimitC)

  if (powerW === null && stapmW === null && tempC === null) return list

  list.push({
    ts: typeof sample.ts === "number" && isFinite(sample.ts) ? sample.ts : Date.now(),
    powerW: powerW,
    stapmW: stapmW,
    limitW: limitW,
    tempC: tempC,
    tempLimitC: tempLimitC
  })

  if (list.length > cap) {
    list = list.slice(list.length - cap)
  }
  return list
}

function computeSeriesStats(history, key) {
  if (!Array.isArray(history) || history.length === 0) {
    return { min: null, max: null, current: null, hasData: false }
  }
  var min = Infinity
  var max = -Infinity
  var current = null
  var count = 0
  for (var i = 0; i < history.length; i++) {
    var pt = history[i]
    if (!pt || typeof pt[key] !== "number" || !isFinite(pt[key])) continue
    var val = pt[key]
    if (val < min) min = val
    if (val > max) max = val
    current = val
    count++
  }
  if (count === 0) return { min: null, max: null, current: null, hasData: false }
  return { min: min, max: max, current: current, hasData: true }
}

function _formatNum(val, decimals, formatNumberFn) {
  if (typeof formatNumberFn === "function") {
    return String(formatNumberFn(val, decimals))
  }
  return Number(val).toFixed(decimals)
}

function formatBarReading(parsed, fallback, formatNumberFn) {
  if (parsed && typeof parsed.packagePowerW === "number" && isFinite(parsed.packagePowerW)) {
    return _formatNum(Math.round(parsed.packagePowerW), 0, formatNumberFn) + "W"
  }
  if (parsed && typeof parsed.coreTempC === "number" && isFinite(parsed.coreTempC)) {
    return _formatNum(Math.round(parsed.coreTempC), 0, formatNumberFn) + "°"
  }
  if (fallback && typeof fallback.cpuTempC === "number" && isFinite(fallback.cpuTempC)) {
    return _formatNum(Math.round(fallback.cpuTempC), 0, formatNumberFn) + "°"
  }
  return ""
}

function formatBarTooltip(parsed, fallback, mode, needsAuth, formatNumberFn, tFn) {
  var t = typeof tFn === "function" ? tFn : function(_k, fb) { return fb }
  if (parsed && (parsed.packagePowerW !== null || parsed.coreTempC !== null)) {
    var pStr = parsed.packagePowerW !== null ? _formatNum(parsed.packagePowerW, 1, formatNumberFn) : "—"
    var cStr = parsed.coreTempC !== null ? _formatNum(parsed.coreTempC, 1, formatNumberFn) : "—"
    var tpl = t("tooltip.live", "Oma - RyzenAdj · %1 W · %2 °C")
    return neutralizeMarkup(tpl.replace("%1", pStr).replace("%2", cStr), 120)
  }
  if (fallback && typeof fallback.cpuTempC === "number" && isFinite(fallback.cpuTempC)) {
    var fbStr = _formatNum(fallback.cpuTempC, 1, formatNumberFn)
    var fbTpl = t("tooltip.fallback", "Oma - RyzenAdj · %1 °C (locked)")
    return neutralizeMarkup(fbTpl.replace("%1", fbStr), 120)
  }
  return neutralizeMarkup(t("tooltip.locked", "Oma - RyzenAdj · Locked (click to unlock)"), 120)
}

if (typeof module !== "undefined") {
  module.exports = {
    BUILTIN_PRESETS: BUILTIN_PRESETS,
    DEFAULT_CUSTOM_PRESET: DEFAULT_CUSTOM_PRESET,
    neutralizeMarkup: neutralizeMarkup,
    parseNumber: parseNumber,
    computeGaugeRatio: computeGaugeRatio,
    gaugeTone: gaugeTone,
    parseRyzenAdjOutput: parseRyzenAdjOutput,
    parseHelperPayload: parseHelperPayload,
    clampPresetValues: clampPresetValues,
    buildPresetList: buildPresetList,
    findPresetById: findPresetById,
    matchActivePreset: matchActivePreset,
    extractLiveLimits: extractLiveLimits,
    buildApplySpec: buildApplySpec,
    buildRyzenAdjArgs: buildRyzenAdjArgs,
    buildHelperApplyArgs: buildHelperApplyArgs,
    hasLimitDrifted: hasLimitDrifted,
    shouldReapplyForDrift: shouldReapplyForDrift,
    appendHistory: appendHistory,
    computeSeriesStats: computeSeriesStats,
    formatBarReading: formatBarReading,
    formatBarTooltip: formatBarTooltip
  }
}
