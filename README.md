# Oma - RyzenAdj

Minimal Omarchy Shell bar widget to visualize and tune AMD Ryzen power limits, thermals, and VRM currents via `ryzenadj`.

![Oma - RyzenAdj preview](preview.png)

## Requirements

- Omarchy Shell
- `ryzenadj` (`yay -S ryzenadj`)
- `python3`
- `wl-copy` (optional, for copying the helper setup command)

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

## Privileged helper (optional)

`ryzenadj` requires root to read `/dev/mem` and PCI SMU registers. Out of the box, the widget shows unprivileged `hwmon`/`cpufreq` sensors and invokes `/usr/bin/ryzenadj` directly via `pkexec` with bounded flags for on-demand reads and preset changes—no plugin-owned scripts ever run as root.

To enable live polling and unattended startup/wake reapply, install the root-owned validator helper (`helpers/oma-ryzenadj-helper`, Python `-I` isolated mode with strict allowlist and bounds), its Polkit policy, and a sudoers rule scoped strictly to `/usr/local/libexec/oma-ryzenadj-helper`:

```sh
PLUGIN_DIR="$HOME/.config/omarchy/plugins/io.github.mzaki9.oma-ryzenadj"
sudo install -o root -g root -m 0755 "$PLUGIN_DIR/helpers/oma-ryzenadj-helper" /usr/local/libexec/oma-ryzenadj-helper
sudo install -o root -g root -m 0644 "$PLUGIN_DIR/helpers/io.github.mzaki9.oma-ryzenadj.policy" /usr/share/polkit-1/actions/io.github.mzaki9.oma-ryzenadj.policy
echo "$USER ALL=(root) NOPASSWD: /usr/local/libexec/oma-ryzenadj-helper" | sudo tee /etc/sudoers.d/oma-ryzenadj-helper
sudo chmod 0440 /etc/sudoers.d/oma-ryzenadj-helper
```

## Usage

- **Left-click**: Open telemetry, presets, and tuning popup
- **Right-click**: Toggle compact live readout (`W` / `°`) in the bar
- **Presets**: `Silent` (20W/25W, 75°C), `Balanced` (35W/45W, 85°C), `Perf` (50W/60W, 92°C), `Turbo` (65W/75W, 95°C), and `Custom`
- **Tune**: Adjust `STAPM`, `PPT Fast`, `PPT Slow`, `Tctl`, and performance mode, then apply or save to `Custom`
- **Automation**: Optional `Reapply on start` and `Reapply on wake / drift` toggles in the `Tune` tab (requires the root-owned helper above)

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
sudo rm -f /etc/sudoers.d/oma-ryzenadj-helper /usr/local/libexec/oma-ryzenadj-helper /usr/share/polkit-1/actions/io.github.mzaki9.oma-ryzenadj.policy
yay -Rns ryzenadj   # optional
```

## License

MIT
