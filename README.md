# Oma - RyzenAdj

Minimal Omarchy Shell bar widget to visualize and tune AMD Ryzen power limits, thermals, and VRM currents via `ryzenadj`.

![Oma - RyzenAdj preview](preview.png)

## Requirements

- Omarchy Shell
- `ryzenadj` (`yay -S ryzenadj`)
- `python3`
- `wl-copy` (optional, for the copy-sudoers button)

## Install

```sh
yay -S ryzenadj
omarchy plugin add https://github.com/mzaki9/omarchy-ryzenadj.git --enable
```

Optional bar placement and visibility:

```sh
omarchy bar move io.github.mzaki9.oma-ryzenadj --before omarchy.power
omarchy bar set io.github.mzaki9.oma-ryzenadj hideUntilHover false
```

## Passwordless sudo (optional)

`ryzenadj` requires root to read `/dev/mem` and PCI SMU registers. Without `sudoers`, the widget falls back to `hwmon` sensors and prompts via `pkexec` when you unlock or apply a preset.

To allow passwordless reads and preset writes:

```sh
echo "$USER ALL=(root) NOPASSWD: /usr/bin/ryzenadj" | sudo tee /etc/sudoers.d/ryzenadj-info
sudo chmod 0440 /etc/sudoers.d/ryzenadj-info
```

## Usage

- **Left-click**: Open telemetry, presets, and tuning popup
- **Right-click**: Toggle compact live readout (`W` / `°`) in the bar
- **Presets**: `Silent` (20W/25W, 75°C), `Balanced` (35W/45W, 85°C), `Perf` (50W/60W, 92°C), `Turbo` (65W/75W, 95°C), and `Custom`
- **Tune**: Adjust `STAPM`, `PPT Fast`, `PPT Slow`, `Tctl`, and performance mode, then apply or save to `Custom`
- **Automation**: Optional `Reapply on start` and `Reapply on wake / drift` toggles in the `Tune` tab (runs silently when passwordless `sudo` is configured)

### Shortcuts & IPC

- `1`–`5`: Apply preset (`Silent`..`Custom`) · `t`: Tune view · `v`: Cycle view · `g`: Cycle chart · `r`: Refresh · `Space`: Pause/Resume · `Esc`: Close

```sh
omarchy-shell io.github.mzaki9.oma-ryzenadj presets
omarchy-shell io.github.mzaki9.oma-ryzenadj applyPreset balanced
omarchy-shell io.github.mzaki9.oma-ryzenadj state
```

## Cleanup

```sh
omarchy plugin remove io.github.mzaki9.oma-ryzenadj --yes
sudo rm -f /etc/sudoers.d/ryzenadj-info
yay -Rns ryzenadj   # optional
```

## License

MIT
