# Ports

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE) ![Omarchy plugin](https://img.shields.io/badge/Omarchy-shell%20plugin-informational)

A keyboard-driven popup for the [Omarchy](https://omarchy.org) shell that shows what is listening on your machine and lets you stop it. It takes its colors, font and motion from the live Omarchy theme.

> **Screenshot:** _placeholder. Add one at `docs/screenshot.png` and link it here._
>
> `![Ports](docs/screenshot.png)`

## What it does

- Lists every listening TCP port (from `ss -tlnpH`).
- For each one: port, bind address, process name, PID, full command line, and how long it has been running.
- Tags each as **localhost** (loopback only) or **exposed** (reachable beyond this machine, e.g. `0.0.0.0`).
- Puts common dev servers first under *Dev servers* and labels them: `node`, `vite`, `python`, `docker`, `postgres`, plus `redis`, `mysql`, `web` (nginx/caddy/apache), `ruby` and `php`.
- Filters as you type. Every word has to match somewhere in the row (port, name, command, kind, address, `exposed`/`local`).
- Auto-refreshes every 2 seconds while open. The cursor stays on the same process.
- Stops a process with **SIGTERM** (Enter) or **SIGKILL** (Shift+K), always after a confirmation. System and root-owned processes get an extra warning.
- Sockets owned by other users are shown with a **needs root** hint instead of failing.
- Shows an empty state when nothing is listening.

## Usage

1. Press **`SUPER + ALT + P`**. The popup opens over your desktop, listing everything that is listening, dev servers first.
2. Start typing to narrow it down: `3000`, `vite`, `postgres`, `exposed`, or several words together (`node 5173`).
3. Move with the arrow keys (or `Ctrl+J` / `Ctrl+K`).
4. Press **Enter** to stop the selected process. A confirmation appears naming the process, PID and port. Press **Enter** or **y** to send SIGTERM, **Esc** or **n** to cancel.
   - If it ignores SIGTERM, select it again and press **Shift+K** to force kill it.
   - System and root-owned processes show a red warning in the confirmation.
5. `Ctrl+O` opens the port in your browser, `Ctrl+C` copies the port number.
6. **Esc** clears the filter, then closes the popup.

Typical uses: "what is already on :3000?", "why is my dev server still running?", "is this service exposed to my network or only to localhost?".

## Keys

| Key | Action |
| --- | --- |
| type | filter |
| `↑` `↓`, `Ctrl+J` `Ctrl+K`, `Ctrl+N` `Ctrl+P` | move the selection |
| `PgUp` `PgDn` `Home` `End` | jump |
| `Enter` | stop the selected process (SIGTERM), after confirming |
| `Shift+K` | force kill (SIGKILL), after confirming |
| `Enter` / `y`, `Esc` / `n` | answer the confirmation |
| `Ctrl+O` | open `http://localhost:<port>` in the default browser |
| `Ctrl+C` | copy the port number |
| `Esc` | clear the filter, then close |

Plain `j` and `k` are not bound, because typing filters the list and `k` is a letter in `kafka`, `vk` and `k8s`. Navigation uses `Ctrl+J` / `Ctrl+K` and the arrows.

## Bar button

A small network icon sits in the bar's **tray** drawer (next to the other tray items, beside the battery's group). Click it to open the popup. Installing puts it there by default. To move it:

```bash
omarchy bar move saksham.ports --section right      # onto the bar itself
omarchy bar move saksham.ports --section tray       # back into the tray
```

## Keybind

**`SUPER + ALT + P`** toggles the popup. It was free in the default Omarchy bindings. The line, in `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + P", "Ports", { panel = "saksham.ports" })
```

Without a keybind: `omarchy-shell shell toggle saksham.ports`.

## Dependencies

All of these ship with Omarchy.

- Omarchy with the shell plugin system (Quickshell)
- `python3` (scanning, `/proc` reading, signalling)
- `ss` (iproute2)
- `wl-copy` (wl-clipboard), for `Ctrl+C`
- `xdg-open`, for `Ctrl+O`
- Optional, for the tests: `node`

## Install

```bash
git clone https://github.com/sakshammjn/omarchy-ports ~/omarchy-ports
cd ~/omarchy-ports
./install.sh --bind        # symlink into ~/.config/omarchy/plugins/, enable, add the keybind
```

Options: `--copy` copies the files instead of linking; `--uninstall` removes the plugin. By hand:

```bash
ln -s "$PWD" ~/.config/omarchy/plugins/saksham.ports   # or: cp -r
omarchy plugin enable saksham.ports
```

Then add the keybind line above to `~/.config/hypr/bindings.lua`.

## How it works

- `Ports.qml` is an Omarchy *overlay* plugin (the same kind as the emoji picker). It only draws and handles keys.
- `BarWidget.qml` is the bar/tray button. It only summons the overlay.
- `ports.py scan` runs `ss -tlnpH` with a fixed argument list, parses it defensively (malformed lines are skipped), and reads `/proc/<pid>` for the command line, owner and start time. It prints JSON.
- `ports.py kill <pid> <start> <TERM|KILL>` re-reads the process's start time first, and refuses if it no longer matches what you saw. A PID reused between the refresh and your keypress is never hit. It also refuses PID 1 and any other signal.
- Nothing from `ss` or `/proc` is ever passed to a shell, and every displayed string is rendered as plain text.
- The refresh timer only runs while the popup is open.

## Limits

- Without root, `ss` cannot say which process owns a socket belonging to another user. Those rows show **needs root**, with a hint to run `sudo ss -tlnp`. Processes you can see but do not own can be listed but not signalled; you get a message instead of a crash.
- TCP listeners only. UDP and Unix sockets are not shown.

## Development

```bash
python3 -I -m unittest discover -s tests   # scanner, parser, kill safety
node --test tests/                         # filtering, ordering, selection
omarchy plugin validate .
```

## Troubleshooting

- **Nothing happens on the keybind.** Check `omarchy plugin list | grep ports` shows it enabled, and run `omarchy-shell shell toggle saksham.ports` by hand. After editing `bindings.lua`, run `hyprctl reload`. In Lua binds modifiers are joined with `+`: `SUPER + ALT + P`.
- **A port shows "Owner hidden / needs root".** It belongs to another user, so `ss` can't name the process without root. Run `sudo ss -tlnp` to see it.
- **"Not allowed" when stopping something.** You don't own that process. Use `sudo kill <pid>` from a terminal if you really mean it.
- **A process is still listed after SIGTERM.** It may be shutting down or ignoring the signal. Use `Shift+K`.
- **Plugin changed but the popup looks old.** Run `omarchy-shell shell reloadPlugins`.

## Contributing

Issues and pull requests are welcome. Please run both test suites and `omarchy plugin validate .` before opening a PR, and keep commits small.

## License

MIT, see [LICENSE](LICENSE).
