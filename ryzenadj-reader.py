#!/usr/bin/env python3
"""Read and apply AMD RyzenAdj telemetry and unprivileged hwmon baseline sensors."""

import glob
import json
import os
import signal
import subprocess
import sys
import time

RYZENADJ_BIN = "/usr/bin/ryzenadj"
SUDO_BIN = "/usr/bin/sudo"
MAX_OUTPUT_BYTES = 65536
MAX_APPLY_JSON_BYTES = 4096
CMD_TIMEOUT_S = 5.0

LIMIT_BOUNDS = {
    "stapmW": (10, 100),
    "fastW": (10, 120),
    "slowW": (10, 100),
    "tctlC": (55, 100),
}

PERF_MODES = {
    "auto": None,
    "power-saving": "--power-saving",
    "max-performance": "--max-performance",
}

_PERMISSION_MARKERS = (
    "cannot open /sys/bus/pci",
    "permission denied",
    "unable to get memory access",
    "pci bus is not writeable",
    "a password is required",
)


def _read_text(path):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read().strip()
    except OSError:
        return None


def _read_float(path, scale=1.0, decimals=1):
    raw = _read_text(path)
    if raw is None or raw == "":
        return None
    try:
        val = float(raw) / scale
        return round(val, decimals)
    except ValueError:
        return None


def read_fallback_sensors():
    """Read unprivileged hwmon and cpufreq baseline sensors from sysfs."""
    cpu_temp = None
    gpu_temp = None
    gpu_power = None
    cpu_freq = None

    for hwmon_dir in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
        name = _read_text(os.path.join(hwmon_dir, "name"))
        if name == "k10temp" and cpu_temp is None:
            cpu_temp = _read_float(os.path.join(hwmon_dir, "temp1_input"), 1000.0, 1)
        elif name == "amdgpu":
            if gpu_temp is None:
                gpu_temp = _read_float(os.path.join(hwmon_dir, "temp1_input"), 1000.0, 1)
            if gpu_power is None:
                gpu_power = _read_float(os.path.join(hwmon_dir, "power1_input"), 1000000.0, 1)

    freq_vals = []
    for freq_path in sorted(glob.glob("/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq")):
        val = _read_float(freq_path, 1000.0, 1)
        if val is not None:
            freq_vals.append(val)
    if freq_vals:
        cpu_freq = round(sum(freq_vals) / len(freq_vals), 0)

    return {
        "cpuTempC": cpu_temp,
        "gpuTempC": gpu_temp,
        "gpuPowerW": gpu_power,
        "cpuFreqMHz": cpu_freq,
    }


def run_ryzenadj(cmd):
    """Execute a fixed command list safely with bounded output and timeout."""
    try:
        proc = subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            timeout=CMD_TIMEOUT_S,
            check=False,
        )
        out = (proc.stdout or "")[:MAX_OUTPUT_BYTES]
        err = (proc.stderr or "")[:MAX_OUTPUT_BYTES]
        return proc.returncode, out, err
    except subprocess.TimeoutExpired:
        return 124, "", "ryzenadj timed out"
    except OSError as exc:
        return 127, "", str(exc)[:240]


def is_permission_error(rc, out, err):
    """Detect whether ryzenadj failed due to missing root/PCI/mem permissions."""
    if rc == 0:
        return False
    combined = f"{out}\n{err}".lower()
    return any(marker in combined for marker in _PERMISSION_MARKERS)


def _short_error(out, err):
    text = (err or out or "ryzenadj failed").strip()
    lines = [line.strip() for line in text.splitlines() if line.strip()]
    summary = lines[-1] if lines else "ryzenadj failed"
    return summary[:240]


def validate_apply_spec(spec):
    """Validate and normalize an apply spec into allowlisted ryzenadj CLI flags."""
    if not isinstance(spec, dict):
        raise ValueError("Apply spec must be a JSON object")

    flags = []
    normalized = {}

    flag_map = (
        ("stapmW", "--stapm-limit", True),
        ("fastW", "--fast-limit", True),
        ("slowW", "--slow-limit", True),
        ("tctlC", "--tctl-temp", False),
    )

    for key, cli_flag, is_watts in flag_map:
        if key not in spec or spec[key] is None:
            continue
        try:
            raw_num = float(spec[key])
        except (TypeError, ValueError) as exc:
            raise ValueError(f"Invalid numeric value for {key}") from exc
        if raw_num != raw_num:  # NaN check
            raise ValueError(f"NaN value for {key}")
        lo, hi = LIMIT_BOUNDS[key]
        clamped = max(lo, min(hi, int(round(raw_num))))
        normalized[key] = clamped
        arg_val = clamped * 1000 if is_watts else clamped
        flags.append(f"{cli_flag}={arg_val}")

    perf_mode = spec.get("perfMode", "auto")
    if perf_mode is None:
        perf_mode = "auto"
    if not isinstance(perf_mode, str) or perf_mode not in PERF_MODES:
        raise ValueError("Invalid perfMode")
    normalized["perfMode"] = perf_mode
    perf_flag = PERF_MODES[perf_mode]
    if perf_flag is not None:
        flags.append(perf_flag)

    if not flags:
        raise ValueError("No valid ryzenadj settings provided")

    return flags, normalized


def probe_once():
    """Attempt direct or passwordless-sudo ryzenadj -i, falling back cleanly."""
    fallback = read_fallback_sensors()
    ts = int(time.time() * 1000)

    if not os.path.exists(RYZENADJ_BIN):
        return {
            "ok": False,
            "missing": True,
            "needsAuth": False,
            "mode": "missing",
            "error": f"ryzenadj binary not found at {RYZENADJ_BIN}",
            "fallback": fallback,
            "ts": ts,
        }

    rc, out, err = run_ryzenadj([RYZENADJ_BIN, "-i"])
    if rc == 0 and "|" in out:
        return {
            "ok": True,
            "missing": False,
            "needsAuth": False,
            "mode": "direct",
            "output": out,
            "fallback": fallback,
            "ts": ts,
        }

    perm_err = is_permission_error(rc, out, err)
    if perm_err and os.path.exists(SUDO_BIN):
        s_rc, s_out, s_err = run_ryzenadj([SUDO_BIN, "-n", RYZENADJ_BIN, "-i"])
        if s_rc == 0 and "|" in s_out:
            return {
                "ok": True,
                "missing": False,
                "needsAuth": False,
                "mode": "sudo",
                "output": s_out,
                "fallback": fallback,
                "ts": ts,
            }
        perm_err = perm_err or is_permission_error(s_rc, s_out, s_err)
        if not perm_err:
            return {
                "ok": False,
                "missing": False,
                "needsAuth": False,
                "mode": "error",
                "error": _short_error(s_out, s_err),
                "fallback": fallback,
                "ts": ts,
            }

    return {
        "ok": False,
        "missing": False,
        "needsAuth": perm_err,
        "mode": "locked" if perm_err else "error",
        "error": _short_error(out, err),
        "fallback": fallback,
        "ts": ts,
    }


def apply_once(spec, interactive_root=False):
    """Validate and apply ryzenadj limits, then read back fresh telemetry."""
    fallback = read_fallback_sensors()
    ts = int(time.time() * 1000)

    if not os.path.exists(RYZENADJ_BIN):
        return {
            "ok": False,
            "missing": True,
            "applied": False,
            "applyOk": False,
            "needsAuth": False,
            "mode": "missing",
            "error": f"ryzenadj binary not found at {RYZENADJ_BIN}",
            "fallback": fallback,
            "ts": ts,
        }

    try:
        flags, normalized = validate_apply_spec(spec)
    except ValueError as exc:
        return {
            "ok": False,
            "missing": False,
            "applied": False,
            "applyOk": False,
            "needsAuth": False,
            "mode": "error",
            "error": str(exc)[:200],
            "fallback": fallback,
            "ts": ts,
        }

    preset_id = str(spec.get("presetId", "") or "")[:40]
    used_mode = "pkexec" if interactive_root else "direct"
    rc, out, err = run_ryzenadj([RYZENADJ_BIN, *flags])

    if rc != 0 and not interactive_root and is_permission_error(rc, out, err) and os.path.exists(SUDO_BIN):
        s_rc, s_out, s_err = run_ryzenadj([SUDO_BIN, "-n", RYZENADJ_BIN, *flags])
        rc, out, err = s_rc, s_out, s_err
        if rc == 0:
            used_mode = "sudo"

    if rc != 0:
        perm_err = is_permission_error(rc, out, err)
        return {
            "ok": False,
            "missing": False,
            "applied": False,
            "applyOk": False,
            "needsAuth": perm_err,
            "mode": "locked" if perm_err else "error",
            "error": _short_error(out, err),
            "presetId": preset_id,
            "fallback": fallback,
            "ts": ts,
        }

    # Read back fresh telemetry after applying
    read_cmd = [SUDO_BIN, "-n", RYZENADJ_BIN, "-i"] if used_mode == "sudo" else [RYZENADJ_BIN, "-i"]
    r_rc, r_out, r_err = run_ryzenadj(read_cmd)
    read_ok = r_rc == 0 and "|" in r_out

    return {
        "ok": read_ok,
        "missing": False,
        "applied": True,
        "applyOk": True,
        "needsAuth": False,
        "mode": used_mode,
        "appliedSpec": normalized,
        "presetId": preset_id,
        "output": r_out if read_ok else "",
        "error": "" if read_ok else _short_error(r_out, r_err),
        "fallback": fallback,
        "ts": ts,
    }


def _emit_json(payload):
    sys.stdout.write(json.dumps(payload, separators=(",", ":")) + "\n")
    sys.stdout.flush()


def _parse_apply_json(raw_json):
    if not raw_json or len(raw_json) > MAX_APPLY_JSON_BYTES:
        raise ValueError("Apply payload empty or too large")
    return json.loads(raw_json)


def run_interactive():
    """Long-lived root helper loop driven via stdin commands ('poll', 'apply <json>', 'quit')."""
    running = True

    def _handle_signal(_signum, _frame):
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, _handle_signal)
    signal.signal(signal.SIGINT, _handle_signal)

    def emit_snapshot():
        fallback = read_fallback_sensors()
        ts = int(time.time() * 1000)
        if not os.path.exists(RYZENADJ_BIN):
            _emit_json({
                "ok": False,
                "missing": True,
                "needsAuth": False,
                "mode": "missing",
                "error": f"ryzenadj binary not found at {RYZENADJ_BIN}",
                "fallback": fallback,
                "ts": ts,
            })
            return

        rc, out, err = run_ryzenadj([RYZENADJ_BIN, "-i"])
        if rc == 0 and "|" in out:
            _emit_json({
                "ok": True,
                "missing": False,
                "needsAuth": False,
                "mode": "pkexec",
                "output": out,
                "fallback": fallback,
                "ts": ts,
            })
        else:
            _emit_json({
                "ok": False,
                "missing": False,
                "needsAuth": False,
                "mode": "error",
                "error": _short_error(out, err),
                "fallback": fallback,
                "ts": ts,
            })

    emit_snapshot()

    while running:
        try:
            line = sys.stdin.readline()
        except OSError:
            break
        if line == "":
            break
        cmd = line.strip()
        if cmd == "quit":
            break
        if cmd == "poll":
            emit_snapshot()
        elif cmd.startswith("apply "):
            raw_json = cmd[6:].strip()
            try:
                spec = _parse_apply_json(raw_json)
                _emit_json(apply_once(spec, interactive_root=True))
            except (json.JSONDecodeError, ValueError) as exc:
                _emit_json({
                    "ok": False,
                    "missing": False,
                    "applied": False,
                    "applyOk": False,
                    "needsAuth": False,
                    "mode": "error",
                    "error": f"Invalid apply JSON: {str(exc)[:160]}",
                    "fallback": read_fallback_sensors(),
                    "ts": int(time.time() * 1000),
                })

    return 0


def main():
    args = sys.argv[1:]
    if not args or args == ["--probe"]:
        _emit_json(probe_once())
        return 0
    if args == ["--interactive"]:
        return run_interactive()
    if len(args) == 2 and args[0] == "--apply":
        try:
            spec = _parse_apply_json(args[1])
            _emit_json(apply_once(spec, interactive_root=False))
        except (json.JSONDecodeError, ValueError) as exc:
            _emit_json({
                "ok": False,
                "missing": False,
                "applied": False,
                "applyOk": False,
                "needsAuth": False,
                "mode": "error",
                "error": f"Invalid apply JSON: {str(exc)[:160]}",
                "fallback": read_fallback_sensors(),
                "ts": int(time.time() * 1000),
            })
        return 0
    sys.stderr.write("Usage: ryzenadj-reader.py [--probe | --interactive | --apply <json>]\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
