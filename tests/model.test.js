const test = require("node:test")
const assert = require("node:assert/strict")
const Model = require("../Model.js")

const SAMPLE_OUTPUT = `
CPU Family: Cezanne
SMU BIOS Interface Version: 18
Version: v0.19.0
PM Table Version: 400005
|        Name         |   Value   |     Parameter      |
|---------------------|-----------|--------------------|
| STAPM LIMIT         |    54.000 | stapm-limit        |
| STAPM VALUE         |    18.245 |                    |
| PPT LIMIT FAST      |    65.000 | fast-limit         |
| PPT VALUE FAST      |    22.110 |                    |
| PPT LIMIT SLOW      |    54.000 | slow-limit         |
| PPT VALUE SLOW      |    19.800 |                    |
| StapmTimeConst      |   200.000 | stapm-time         |
| SlowPPTTimeConst    |     5.000 | slow-time          |
| PPT LIMIT APU       |       nan | apu-slow-limit     |
| PPT VALUE APU       |       nan |                    |
| TDC LIMIT VDD       |    65.000 | vrm-current        |
| TDC VALUE VDD       |    12.400 |                    |
| TDC LIMIT SOC       |    15.000 | vrmsoc-current     |
| TDC VALUE SOC       |     3.100 |                    |
| EDC LIMIT VDD       |   100.000 | vrmmax-current     |
| EDC VALUE VDD       |    35.200 |                    |
| EDC LIMIT SOC       |    20.000 | vrmsocmax-current  |
| EDC VALUE SOC       |     4.500 |                    |
| THM LIMIT CORE      |    95.000 | tctl-temp          |
| THM VALUE CORE      |    76.500 |                    |
| STT LIMIT APU       |       nan | apu-skin-temp      |
| STT VALUE APU       |       nan |                    |
| STT LIMIT DGPU      |       nan | dgpu-skin-temp     |
| STT VALUE DGPU      |       nan |                    |
| CCLK Boost SETPOINT |    80.000 | power-saving / ... |
| CCLK BUSY VALUE     |    42.350 |                    |
`.trim()

test("parseRyzenAdjOutput parses metadata, gauges, time constants, and filters nan rows", () => {
  const parsed = Model.parseRyzenAdjOutput(SAMPLE_OUTPUT)

  assert.equal(parsed.meta.family, "Cezanne")
  assert.equal(parsed.meta.smuVersion, "18")
  assert.equal(parsed.meta.ryzenAdjVersion, "v0.19.0")
  assert.equal(parsed.meta.pmTableVersion, "400005")
  assert.equal(parsed.truncated, false)

  assert.equal(parsed.packagePowerW, 22.11)
  assert.equal(parsed.stapmValueW, 18.245)
  assert.equal(parsed.stapmLimitW, 54)
  assert.equal(parsed.coreTempC, 76.5)
  assert.equal(parsed.coreTempLimitC, 95)

  assert.equal(parsed.rows.length, 26)
  assert.equal(parsed.visibleGroups.power.length, 3)
  assert.equal(parsed.visibleGroups.thermal.length, 1)
  assert.equal(parsed.visibleGroups.vrm.length, 4)
  assert.equal(parsed.visibleGroups.boost.length, 2)

  const stapm = parsed.visibleGroups.power[0]
  assert.equal(stapm.id, "stapm")
  assert.equal(stapm.extraValue, 200)
  assert.equal(stapm.extraUnit, "s")
  assert.ok(Math.abs(stapm.ratio - 18.245 / 54) < 1e-6)
  assert.equal(stapm.tone, "normal")

  const core = parsed.visibleGroups.thermal[0]
  assert.equal(core.tone, "warn") // 76.5 / 95 = 0.805 >= 0.78

  const boost = parsed.visibleGroups.boost[0]
  assert.equal(boost.tone, "normal") // boost never triggers thermal/power warning
  assert.equal(boost.ratio, 0.8)
})

test("parseRyzenAdjOutput handles empty, malformed, and oversized input safely", () => {
  const empty = Model.parseRyzenAdjOutput("")
  assert.equal(empty.rows.length, 0)
  assert.equal(empty.packagePowerW, null)

  const oversized = Model.parseRyzenAdjOutput("A".repeat(70000))
  assert.equal(oversized.truncated, true)
  assert.equal(oversized.rows.length, 0)

  assert.equal(Model.parseNumber("nan"), null)
  assert.equal(Model.parseNumber("-nan"), null)
  assert.equal(Model.parseNumber("inf"), null)
  assert.equal(Model.parseNumber("42.5"), 42.5)
  assert.equal(Model.computeGaugeRatio(10, 0), 0)
  assert.equal(Model.computeGaugeRatio(80, 50), 1)
  assert.equal(Model.gaugeTone(0.95, "power"), "critical")
})

test("neutralizeMarkup strips markup-shaped input and control chars", () => {
  const tracker = '<img src="https://example.invalid/tracker"><b>Cezanne</b>\n\t&amp;'
  const clean = Model.neutralizeMarkup(tracker)
  assert.equal(clean.includes("<"), false)
  assert.equal(clean.includes(">"), false)
  assert.equal(clean.includes("&"), false)
  assert.equal(clean.includes("\n"), false)
  assert.ok(clean.length <= 160)
})

test("formatBarTooltip and formatBarReading sanitize untrusted metadata", () => {
  const malicious = `
CPU Family: <img src="https://example.invalid/pwn">
| PPT VALUE FAST | 31.4 | fast-limit |
| THM VALUE CORE | 68.2 | tctl-temp |
`.trim()
  const parsed = Model.parseRyzenAdjOutput(malicious)
  assert.equal(parsed.meta.family.includes("<"), false)

  const tooltip = Model.formatBarTooltip(parsed, {}, "direct", false)
  assert.equal(tooltip.includes("<"), false)
  assert.ok(tooltip.includes("31.4"))
  assert.ok(tooltip.includes("68.2"))

  assert.equal(Model.formatBarReading(parsed, {}), "31W")
  assert.equal(Model.formatBarReading(null, { cpuTempC: 55.4 }), "55°")
  assert.equal(Model.formatBarReading(null, {}), "")

  const evilTooltip = Model.formatBarTooltip(null, { cpuTempC: 50 }, "locked", true, null, () => '<script>alert(1)</script> %1')
  assert.equal(evilTooltip.includes("<"), false)
})

test("appendHistory caps ring buffer and computeSeriesStats summarizes range", () => {
  let hist = []
  for (let i = 1; i <= 50; i++) {
    hist = Model.appendHistory(hist, { ts: i, powerW: i, tempC: 40 + i }, 45)
  }
  assert.equal(hist.length, 45)
  assert.equal(hist[0].powerW, 6)
  assert.equal(hist[44].powerW, 50)

  const stats = Model.computeSeriesStats(hist, "powerW")
  assert.equal(stats.hasData, true)
  assert.equal(stats.min, 6)
  assert.equal(stats.max, 50)
  assert.equal(stats.current, 50)
})

test("parseHelperPayload handles live, locked, and corrupt JSON lines", () => {
  const lockedJson = JSON.stringify({
    ok: false,
    needsAuth: true,
    mode: "locked",
    error: "<b>Permission denied</b>",
    fallback: { cpuTempC: 48.2, gpuTempC: 45.0, gpuPowerW: 4.1, cpuFreqMHz: 1800 },
    ts: 12345
  })
  const locked = Model.parseHelperPayload(lockedJson)
  assert.equal(locked.ok, false)
  assert.equal(locked.needsAuth, true)
  assert.equal(locked.error.includes("<"), false)
  assert.equal(locked.fallback.cpuTempC, 48.2)
  assert.equal(locked.fallback.cpuFreqMHz, 1800)

  const liveJson = JSON.stringify({
    ok: true,
    mode: "pkexec",
    output: SAMPLE_OUTPUT,
    fallback: { cpuTempC: 76.5 },
    ts: 99999
  })
  const live = Model.parseHelperPayload(liveJson)
  assert.equal(live.ok, true)
  assert.equal(live.mode, "pkexec")
  assert.equal(live.parsed.packagePowerW, 22.11)

  const corrupt = Model.parseHelperPayload("{bad json")
  assert.equal(corrupt.ok, false)
  assert.equal(corrupt.parsed, null)

  const appliedJson = JSON.stringify({
    ok: true,
    applied: true,
    applyOk: true,
    helperInstalled: true,
    presetId: "balanced",
    mode: "helper",
    output: SAMPLE_OUTPUT,
    fallback: { cpuTempC: 76.5 },
    ts: 100000
  })
  const applied = Model.parseHelperPayload(appliedJson)
  assert.equal(applied.applied, true)
  assert.equal(applied.applyOk, true)
  assert.equal(applied.helperInstalled, true)
  assert.equal(applied.presetId, "balanced")
})

test("presets, clamping, live matching, and apply spec sanitization", () => {
  assert.equal(Model.BUILTIN_PRESETS.length, 4)

  const clamped = Model.clampPresetValues({
    stapmW: 5,
    fastW: 999,
    slowW: "nan",
    tctlC: 150,
    perfMode: "invalid-mode"
  })
  assert.deepEqual(clamped, {
    stapmW: 10,
    fastW: 120,
    slowW: 40,
    tctlC: 100,
    perfMode: "auto"
  })

  const presets = Model.buildPresetList({ stapmW: 54, fastW: 65, slowW: 54, tctlC: 95, perfMode: "max-performance" })
  assert.equal(presets.length, 5)
  assert.equal(presets[4].id, "custom")
  assert.equal(presets[4].isCustom, true)

  const parsed = Model.parseRyzenAdjOutput(SAMPLE_OUTPUT)
  assert.equal(Model.matchActivePreset(parsed, presets), "custom")
  assert.equal(Model.matchActivePreset(parsed, Model.BUILTIN_PRESETS), "")

  const live = Model.extractLiveLimits(parsed, { perfMode: "power-saving" })
  assert.deepEqual(live, {
    stapmW: 54,
    fastW: 65,
    slowW: 54,
    tctlC: 95,
    perfMode: "power-saving"
  })

  const spec = Model.buildApplySpec({ stapmW: 35, fastW: 45, slowW: 40, tctlC: 85, perfMode: "power-saving" }, "<img src=x>balanced")
  assert.equal(spec.presetId.includes("<"), false)
  assert.equal(spec.stapmW, 35)
})

test("hasLimitDrifted and shouldReapplyForDrift detect drift and respect cooldown", () => {
  const parsed = Model.parseRyzenAdjOutput(SAMPLE_OUTPUT) // 54 / 65 / 54 / 95
  const matching = { stapmW: 54, fastW: 65, slowW: 54, tctlC: 95 }
  const withinTol = { stapmW: 55, fastW: 64, slowW: 53, tctlC: 94 }
  const powerDrifted = { stapmW: 35, fastW: 65, slowW: 54, tctlC: 95 }
  const tempDrifted = { stapmW: 54, fastW: 65, slowW: 54, tctlC: 85 }

  assert.equal(Model.hasLimitDrifted(parsed, matching, 2), false)
  assert.equal(Model.hasLimitDrifted(parsed, withinTol, 2), false)
  assert.equal(Model.hasLimitDrifted(parsed, powerDrifted, 2), true)
  assert.equal(Model.hasLimitDrifted(parsed, tempDrifted, 2), true)
  assert.equal(Model.hasLimitDrifted(null, matching, 2), false)
  assert.equal(Model.hasLimitDrifted(parsed, null, 2), false)

  assert.equal(Model.shouldReapplyForDrift(parsed, powerDrifted, 0, 50000, 30000), true)
  assert.equal(Model.shouldReapplyForDrift(parsed, powerDrifted, 40000, 50000, 30000), false)
  assert.equal(Model.shouldReapplyForDrift(parsed, powerDrifted, 10000, 50000, 30000), true)
  assert.equal(Model.shouldReapplyForDrift(parsed, matching, 10000, 50000, 30000), false)
})

test("buildRyzenAdjArgs and buildHelperApplyArgs produce bounded CLI flags", () => {
  const args = Model.buildRyzenAdjArgs({ stapmW: 35, fastW: 45, slowW: 40, tctlC: 85, perfMode: "power-saving" })
  assert.deepEqual(args, [
    "--stapm-limit=35000",
    "--fast-limit=45000",
    "--slow-limit=40000",
    "--tctl-temp=85",
    "--power-saving",
    "-i"
  ])

  const autoArgs = Model.buildRyzenAdjArgs({ stapmW: 200, fastW: 5, slowW: 50, tctlC: 150, perfMode: "auto" })
  assert.deepEqual(autoArgs, [
    "--stapm-limit=100000",
    "--fast-limit=10000",
    "--slow-limit=50000",
    "--tctl-temp=100",
    "-i"
  ])

  const helperArgs = Model.buildHelperApplyArgs({ stapmW: 50, fastW: 60, slowW: 54, tctlC: 92, perfMode: "max-performance" })
  assert.deepEqual(helperArgs, ["apply", "50", "60", "54", "92", "max-performance"])
})
