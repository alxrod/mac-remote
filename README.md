# mac-remote

Control a Mac from an [Omarchy](https://omarchy.org) laptop with nothing installed on the Mac. You pick the Mac from Super+Space, and its screen opens in [openssc](https://github.com/tai/openssc), a client for macOS's built-in Screen Sharing. While that window is fullscreen, every key goes to the Mac, ⌘ shortcuts included. A small pill at the top of the screen hands the keyboard back to Omarchy.

## Before you start

- **On the Mac:** System Settings → General → Sharing → turn on **Screen Sharing**, and allow your account. Nothing else is installed or changed on the Mac.
- **Network:** the laptop must reach the Mac on TCP 5900. Tailscale works, and Add Mac lists the Macs on your tailnet.
- **On the laptop:** Omarchy with Hyprland's Lua config (Omarchy 4.6 or later).

## Install

On the laptop, as your own user (not root):

```sh
curl -fsSL https://github.com/alxrod/mac-remote/releases/latest/download/install.sh | bash
```

The installer:

1. checks that this is Omarchy on x86_64 or aarch64 with Hyprland 0.57 or later;
2. downloads the latest release's `manifest.json` and the package built for your CPU, and checks the package against the sha256 in the manifest (the packages aren't signed; `SHA256SUMS` in the release lists the same sums);
3. installs it with one `sudo pacman -U` (skipped when that version is already installed);
4. runs `mac-remote enable` as you (below), then says what to do next.

Options: `--version 0.1.0` installs that release instead of the latest, and `--no-enable` skips step 4. Piped, they go after `bash -s --`, as in `… | bash -s -- --no-enable`. To read it first: `curl -fsSLO https://github.com/alxrod/mac-remote/releases/latest/download/install.sh`, then `less install.sh && bash install.sh`. Run it again to update.

The packages are built from this repo by GitHub Actions ([`release.yml`](.github/workflows/release.yml)), in Arch containers set up like Omarchy's rc channel.

### Build it yourself

The recipe builds this checkout (openssc is downloaded and compiled with `cargo`, which takes a minute or two):

```sh
git clone https://github.com/alxrod/mac-remote
cd mac-remote/packaging
makepkg -si
mac-remote enable
```

### mac-remote enable

The installer runs this for you. It's the only step that touches your config, and it doesn't need `sudo`:

```sh
mac-remote enable
```

`enable` loads the Hyprland module, adds **Remote** to the Omarchy menu, installs and enables the shell plugin, and reloads Hyprland. It's safe to re-run. After a package upgrade, run it again to refresh your copy of the shell plugin (the installer does); the Hyprland module is picked up on the next Hyprland reload by itself.

`mac-remote status` shows what is installed and enabled. `mac-remote disable` undoes `enable`.

## Using it

- **Connect:** Super+Space → type `remote` → Enter, or press **Super+Shift+R**. Pick a Mac; type part of its name or address to filter. The last Mac you used is listed first.
- **Add a Mac:** choose **＋ Add Mac…**. It lists the Macs on your Tailscale network (offline ones are marked), or you can enter an address yourself (`host` or `user@host`). A Mac from Tailscale is saved under its Tailscale name with your username.
- **Password:** the first time you connect to a Mac, a small terminal asks for its password (your macOS login password) and stores it in the GNOME keyring, then connects. A "Connecting to <Mac>…" notification shows it has started. You can close the terminal once it says Done; the session keeps running. You won't be asked again.
- **Remove a Mac:** **− Remove Mac…** deletes it and its stored password.

### The keyboard in fullscreen

| openssc window | Keys go to |
|---|---|
| Normal size, or any other window focused | Omarchy, as usual |
| Fullscreen (Super+F) and focused | **The Mac.** Super acts as ⌘: Super+W closes a Mac tab, Super+Space opens Spotlight |
| Maximized (Super+Alt+F) or tiled full screen (Super+Ctrl+F) | Omarchy: only true fullscreen locks the keyboard |

A notification says which way keys are going whenever that changes.

- **The pill:** a thin tab at the top centre of the fullscreen window. Point at it and it opens into two buttons:
  - **🔒 Keys → Mac / 🔓 Keys → Omarchy** toggles the lock.
  - **⤢ Exit fullscreen** leaves fullscreen, which also unlocks.
- **Unlocking otherwise:** focusing another window, leaving fullscreen or closing openssc all hand the keyboard back. Anything that takes focus counts, such as a new window opening or the pointer moving onto another monitor's window. Coming back doesn't re-lock: use the pill's lock button.
- **Backup unlock:** **Super+Ctrl+Alt+Esc** always unlocks, even if the pill is missing.
- **Paste:** Ctrl+V pastes your local clipboard on the Mac.

### The Mac's shape

The package's openssc tags its window `aspect:<width>x<height>` with the Mac's screen size, and updates the tag if the Mac changes resolution. [omarchy-canvas](https://github.com/alxrod/omarchy-canvas) keeps tagged windows at that shape in every tiled layout, so the Mac's screen is never stretched. Without it, the tag has no effect. The change is carried as [`openssc/0001-Tag-the-window-with-the-Mac-screen-shape.patch`](openssc/0001-Tag-the-window-with-the-Mac-screen-shape.patch).

The package's openssc also clips the decoder's 8×8 tiles at the edge of the picture. Without that, a Mac whose screen size (after `scale`) isn't a multiple of 8, such as a 2940×1912 MacBook screen, crashes the decoder on the first frame and leaves the window black. That change is [`openssc/0002-Clip-MVS-tiles-that-overhang-the-framebuffer-edge.patch`](openssc/0002-Clip-MVS-tiles-that-overhang-the-framebuffer-edge.patch).

## The Mac list

`~/.config/mac-remote/macs.json` is a list you can edit by hand. It's yours: the package never ships or removes it.

```json
[
  {"name": "my-mac", "host": "100.64.0.10", "user": "alice"},
  {"name": "Studio", "host": "studio.local", "user": "alice", "scale": 1}
]
```

- `scale` is optional. It defaults to `0.5`, which asks the Mac for a half-size picture and keeps the lag down on high-resolution displays.
- Each `host` may appear only once. It's also the key for the Mac's password in the keyring.
- If the file has a mistake, the Remote menu shows a notification naming it instead of opening.
- mac-connect rewrites the file through a temp file. If `macs.json` is a symlink (for example into a dotfiles repo), Add and Remove replace the link with a plain file.

## Troubleshooting

- **"Can't reach <Mac>":** the Mac didn't answer on the Screen Sharing port within 5 seconds. Check it's awake, online (`tailscale status` shows offline Macs) and has Screen Sharing on.
- **"Wrong password for <Mac>":** click **Re-enter password** and type it again.
- **Other failures** name the Mac and give openssc's error. Every session's output is appended to `~/.local/state/mac-remote/openssc.log`.
- **The window title says "OpenSSC — disconnected":** the network dropped mid-session. Close the window and connect again.
- **No pill in fullscreen:** run `mac-remote status`. If the shell plugin isn't enabled, run `mac-remote enable` again once the Omarchy shell is running. The keyboard lock still works without the pill, and Super+Ctrl+Alt+Esc still unlocks.
- **Keys don't reach the Mac:** click the openssc window first. The lock only applies while it's focused and fullscreen.
- **Every key acts twice, or `status` warns about a hand-installed copy:** an older copy installed by hand (a `require("hypr.mac-remote")` line in `hyprland.lua`, `~/.config/hypr/mac-remote.lua`, `~/.local/bin/mac-connect` or `openssc`, or a `<user>.mac-remote` plugin) is still loaded. Remove what `mac-remote status` lists.

## How it works

```
Super+Space ─▶ mac-connect ─▶ omarchy-menu-select (your Macs)
                   │ password from the GNOME keyring (SS_PASSWORD)
                   ▼
                openssc ── Apple Screen Sharing, TCP 5900 ──▶ Mac
                   ▲
Hyprland ─keys─────┘   fullscreen ─▶ mac-remote.lua ─▶ pass-through submap (the lock)
                                           │
                                           └─▶ mac-remote.controls pill ─hyprctl eval─┐
                                                       ▲                              │
                                                       └── submap event ◀─────────────┘
```

1. **`mac-connect`** keeps the Mac list, asks the keyring for the password, and starts openssc with it in the environment, never on the command line.
2. **`mac-remote.lua`** is loaded through a stub in Omarchy's toggles folder. When an openssc session window goes fullscreen, it switches Hyprland into the `mac-remote-passthrough` submap. That submap has no shortcuts except the backup unlock, so every key goes to the focused window. Being in the submap *is* the lock.
3. **The pill** is an Omarchy shell plugin. It only shows the lock state, which it reads from Hyprland's own submap event, and its buttons call the module.

## Files

Installed by the package, for every user:

| Path | What |
|---|---|
| `/usr/bin/mac-connect` | `pick` (default), `connect HOST`, `ask HOST`, `add`, `remove`. |
| `/usr/bin/mac-remote` | `enable`, `disable`, `status`. |
| `/usr/lib/mac-remote/openssc` | openssc, built from [tai/openssc](https://github.com/tai/openssc) at the commit pinned in the PKGBUILD with `openssc/*.patch` applied. Kept out of `PATH`, so it never clashes with another openssc. |
| `/usr/share/mac-remote/mac-remote.lua` | The Hyprland module. |
| `/usr/share/mac-remote/plugin/` | The shell plugin (`mac-remote.controls`): the pill. |

Written by `mac-remote enable` in your home, and removed by `disable`:

| Path | What |
|---|---|
| `~/.local/state/omarchy/toggles/hypr/mac-remote.lua` | A stub Omarchy's Hyprland config already loads. It runs `/usr/share/mac-remote/mac-remote.lua` only while that exists, so removing the package never breaks your config. Nothing is added to `hyprland.lua`. |
| `~/.config/omarchy/extensions/omarchy-menu.jsonc` | Two lines after the opening `{`: a `// mac-remote: added by …` marker and the `"remote"` row. Skipped if you already have a `"remote"` row. |
| `~/.config/omarchy/plugins/mac-remote.controls/` | A copy of the plugin (Omarchy refuses symlinked plugins), enabled. |

Yours, never touched by `enable`, `disable` or the package:

| Path | What |
|---|---|
| `~/.config/mac-remote/macs.json` | Your Macs. Mode 600. |
| `~/.local/state/mac-remote/` | `last` (last-used host) and `openssc.log`. |
| GNOME keyring | One password per Mac: `service mac-remote host <host>`. |

## Uninstall

```sh
mac-remote disable        # as each user that enabled it
sudo pacman -R mac-remote
```

To also delete your Macs and their passwords: `rm -r ~/.config/mac-remote ~/.local/state/mac-remote && secret-tool clear service mac-remote`.

## Tests

```sh
./test.sh
```

The tests are sealed: each runs in a scratch `HOME`, with fake `omarchy`, `omarchy-shell`, `omarchy-menu-*`, `hyprctl`, `systemctl`, `tailscale`, keyring and openssc commands first on `PATH`, and every other real `omarchy*` and `hypr*` command blocked, as are `sudo`, `pacman` and `makepkg`. The installer's tests add fake `curl`, `pacman`, `sudo` and `mac-remote` and serve a release from a scratch folder. They never touch the desktop, your config, your keyring or the network. They need `bash`, `jq` and `lua`; with `python3` they also test the installer and the release manifest, and with `makepkg` they write the AUR recipe and check its `.SRCINFO`. Lint with `shellcheck -x bin/* install.sh ci/*.sh packaging/aur/release.sh test.sh test/*.sh test/fakes/*`.

## Releases

1. Bump `pkgver` (or `pkgrel`) in [`packaging/PKGBUILD`](packaging/PKGBUILD) and merge.
2. Tag `v<pkgver>` and push the tag. [`release.yml`](.github/workflows/release.yml) builds the x86_64 and aarch64 packages ([`ci/build-release.sh`](ci/build-release.sh)) and publishes the GitHub release with them, `manifest.json`, `SHA256SUMS` and `install.sh`. Running the workflow by hand (`gh workflow run release.yml --ref <branch>`), and on pull requests that change the recipe, the build or the installer, is a dry run: the same builds, kept as workflow artifacts, nothing published.
3. For the AUR: [`packaging/aur/release.sh`](packaging/aur/release.sh) writes `packaging/aur/mac-remote/` (the same PKGBUILD with the tag's tarball and its sha256, and `.SRCINFO`); push that folder to `ssh://aur@aur.archlinux.org/mac-remote.git`.

## Limits and risks

- **openssc is a small, reverse-engineered client** with one maintainer. A macOS update could break it. The pinned commit includes a fix ([tai/openssc#1](https://github.com/tai/openssc/pull/1)) without which macOS 27 drops every session right after connecting. When that pull request merges, the pin moves to the merge commit.
- **Standard Screen Sharing, not High Performance mode.** Lag is acceptable at `scale` 0.5 but not native.
- **The pill uses Omarchy's shell plugin interface,** which is fairly new and could change in an update. The keyboard lock and Super+Ctrl+Alt+Esc don't depend on it.
- **The password is in openssc's environment while it runs.** Only your own user can read that.

## License

MIT, see [LICENSE](LICENSE). openssc is by Taisuke Yamada, also under the MIT License ([openssc/LICENSE](openssc/LICENSE)); the patches in `openssc/` are changes to it.
