#!/usr/bin/env python3
"""Unprivileged telemetry reader and bounded helper dispatcher for Oma - RyzenAdj."""

import glob
import json
import os
import stat
import subprocess
import sys
import time

RYZENADJ_BIN = "/usr/bin/ryzenadj"
TRUSTED_HELPER = "/usr/local/libexec/oma-ryzenadj-helper"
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

PERF_MODES = ("auto", "power-saving", "max-performance")

_PERMISSION_MARKERS = (
    "cannot open /sys/bus/pci",
    "permission denied",
    "unable to get memory access",
    "pci bus is not writeable",
    "a password is required",
)


def is_trusted_root_executable(path):
    """Verify helper exists as a root-owned, non-symlink, non-group/world-writable executable."""
    try:
        if os.path.islink(path):
            return False
        st = os.stat(path)
        return (
            stat.S_ISREG(st.st_mode)
            and st.st_uid == 0
            and (st.st_mode & 0o022) == 0
            and (st.st_mode & 0o111) != 0
        )
    except OSError:
        return False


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


def run_cmd(cmd):
    """Execute a fixed argv list safely with bounded output and timeout."""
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
        return 124, "", "command timed out"
    except OSError as exc:
        return 127, "", str(exc)[:240]


def is_permission_error(rc, out, err):
    """Detect whether execution failed due to missing root/PCI/mem permissions."""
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
    """Validate and normalize an apply spec into bounded helper arguments."""
    if not isinstance(spec, dict):
        raise ValueError("Apply spec must be a JSON object")

    defaults = {"stapmW": 35, "fastW": 45, "slowW": 40, "tctlC": 85}
    normalized = {}
    for key, (lo, hi) in LIMIT_BOUNDS.items():
        raw = spec.get(key, defaults[key])
        if raw is None:
            raw = defaults[key]
        try:
            num = float(raw)
        except (TypeError, ValueError) as exc:
            raise ValueError(f"Invalid numeric value for {key}") from exc
        if num != num:
            raise ValueError(f"NaN value for {key}")
        normalized[key] = max(lo, min(hi, int(round(num))))

    perf_mode = spec.get("perfMode", "auto")
    if perf_mode is None:
        perf_mode = "auto"
    if not isinstance(perf_mode, str) or perf_mode not in PERF_MODES:
        raise ValueError("Invalid perfMode")
    normalized["perfMode"] = perf_mode

    helper_args = [
        "apply",
        str(normalized["stapmW"]),
        str(normalized["fastW"]),
        str(normalized["slowW"]),
        str(normalized["tctlC"]),
        perf_mode,
    ]
    return helper_args, normalized


def probe_once():
    """Probe telemetry via trusted root helper, direct access, or read-only sudo."""
    fallback = read_fallback_sensors()
    ts = int(time.time() * 1000)
    helper_installed = is_trusted_root_executable(TRUSTED_HELPER)

    if not os.path.exists(RYZENADJ_BIN):
        return {
            "ok": False,
            "missing": True,
            "needsAuth": False,
            "helperInstalled": helper_installed,
            "mode": "missing",
            "error": f"ryzenadj binary not found at {RYZENADJ_BIN}",
            "fallback": fallback,
            "ts": ts,
        }

    if helper_installed and os.path.exists(SUDO_BIN):
        h_rc, h_out, _h_err = run_cmd([SUDO_BIN, "-n", TRUSTED_HELPER, "info"])
        if h_rc == 0 and "|" in h_out:
            return {
                "ok": True,
                "missing": False,
                "needsAuth": False,
                "helperInstalled": True,
                "mode": "helper",
                "output": h_out,
                "fallback": fallback,
                "ts": ts,
            }

    rc, out, err = run_cmd([RYZENADJ_BIN, "-i"])
    if rc == 0 and "|" in out:
        return {
            "ok": True,
            "missing": False,
            "needsAuth": False,
            "helperInstalled": helper_installed,
            "mode": "direct",
            "output": out,
            "fallback": fallback,
            "ts": ts,
        }

    perm_err = is_permission_error(rc, out, err)
    if perm_err and os.path.exists(SUDO_BIN):
        s_rc, s_out, s_err = run_cmd([SUDO_BIN, "-n", RYZENADJ_BIN, "-i"])
        if s_rc == 0 and "|" in s_out:
            return {
                "ok": True,
                "missing": False,
                "needsAuth": False,
                "helperInstalled": helper_installed,
                "mode": "sudo-ro",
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
                "helperInstalled": helper_installed,
                "mode": "error",
                "error": _short_error(s_out, s_err),
                "fallback": fallback,
                "ts": ts,
            }

    return {
        "ok": False,
        "missing": False,
        "needsAuth": perm_err,
        "helperInstalled": helper_installed,
        "mode": "locked" if perm_err else "error",
        "error": _short_error(out, err),
        "fallback": fallback,
        "ts": ts,
    }


def apply_silent(spec):
    """Apply bounded limits silently ONLY through the verified root-owned helper."""
    fallback = read_fallback_sensors()
    ts = int(time.time() * 1000)
    helper_installed = is_trusted_root_executable(TRUSTED_HELPER)

    if not os.path.exists(RYZENADJ_BIN):
        return {
            "ok": False,
            "missing": True,
            "applied": False,
            "applyOk": False,
            "needsAuth": False,
            "helperInstalled": helper_installed,
            "mode": "missing",
            "error": f"ryzenadj binary not found at {RYZENADJ_BIN}",
            "fallback": fallback,
            "ts": ts,
        }

    try:
        helper_args, normalized = validate_apply_spec(spec)
    except ValueError as exc:
        return {
            "ok": False,
            "missing": False,
            "applied": False,
            "applyOk": False,
            "needsAuth": False,
            "helperInstalled": helper_installed,
            "mode": "error",
            "error": str(exc)[:200],
            "fallback": fallback,
            "ts": ts,
        }

    preset_id = str(spec.get("presetId", "") or "")[:40]

    if not helper_installed or not os.path.exists(SUDO_BIN):
        return {
            "ok": False,
            "missing": False,
            "applied": False,
            "applyOk": False,
            "needsAuth": True,
            "helperInstalled": helper_installed,
            "mode": "locked",
            "error": "Root-owned oma-ryzenadj-helper is not installed",
            "presetId": preset_id,
            "fallback": fallback,
            "ts": ts,
        }

    rc, out, err = run_cmd([SUDO_BIN, "-n", TRUSTED_HELPER, *helper_args])
    if rc != 0:
        perm_err = is_permission_error(rc, out, err)
        return {
            "ok": False,
            "missing": False,
            "applied": False,
            "applyOk": False,
            "needsAuth": perm_err,
            "helperInstalled": True,
            "mode": "locked" if perm_err else "error",
            "error": _short_error(out, err),
            "presetId": preset_id,
            "fallback": fallback,
            "ts": ts,
        }

    read_ok = "|" in out
    return {
        "ok": read_ok,
        "missing": False,
        "applied": True,
        "applyOk": True,
        "needsAuth": False,
        "helperInstalled": True,
        "mode": "helper",
        "appliedSpec": normalized,
        "presetId": preset_id,
        "output": out if read_ok else "",
        "error": "" if read_ok else "No telemetry returned after apply",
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


def main():
    args = sys.argv[1:]
    if not args or args == ["--probe"]:
        _emit_json(probe_once())
        return 0
    if len(args) == 2 and args[0] == "--apply-silent":
        try:
            spec = _parse_apply_json(args[1])
            _emit_json(apply_silent(spec))
        except (json.JSONDecodeError, ValueError) as exc:
            _emit_json({
                "ok": False,
                "missing": False,
                "applied": False,
                "applyOk": False,
                "needsAuth": False,
                "helperInstalled": is_trusted_root_executable(TRUSTED_HELPER),
                "mode": "error",
                "error": f"Invalid apply JSON: {str(exc)[:160]}",
                "fallback": read_fallback_sensors(),
                "ts": int(time.time() * 1000),
            })
        return 0
    sys.stderr.write("Usage: ryzenadj-reader.py [--probe | --apply-silent <json>]\n")
    return 2


if __name__ == "__main__":
    sys.exit(main())
