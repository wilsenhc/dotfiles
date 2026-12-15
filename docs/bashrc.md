# Shell fragments

Everything that used to live between the two marker comments in `~/.bashrc` is now in `bash/`, split by concern.

## How they load

- `~/.bashrc` contains a managed block (written by `install.sh`) that loops over `~/.bashrc.d/*.sh` in lexical order and sources each file.
- `~/.bashrc.d` is a symlink to this repository's `bash/` directory, so a fragment added here loads in every new shell.
- The numeric prefix is load order; the rest of the name says what the fragment is for. Fragments must be quiet when sourced: no output, no prompts.

To add one: create `bash/<number>-<name>.sh`, run `install.sh` (only needed if the symlink is new), open a new shell.

## 00-env.sh

Sets the shared environment for both login and interactive shells:

- adds `~/.local/bin`, Bun, opencode, Composer, lerd's mise shims and lerd to `PATH` when present
- sets `PAGER=less` and `LESS=-R` unless already set
- leaves `EDITOR` and `BROWSER` to `~/.profile.local`

`profile/00-env.sh` sources it for login sessions, so the same values apply when only `.profile` runs.

## 99-local.sh

Sources `~/.bashrc.local` if it exists, giving machine-specific interactive settings a home outside the repository.

## profile/

`~/.profile.d` points here and is sourced by the managed block in `~/.profile`:

- `00-env.sh` sources `bash/00-env.sh` for login-session PATH and PAGER.
- `99-local.sh` sources `~/.profile.local` if it exists.

## 10-aliases.sh

### Aliases

| Alias | Expands to | Notes |
| --- | --- | --- |
| `art` | `[ -f artisan ] && php artisan` | Laravel artisan; only works in a project directory. |
| `sail` | `sh $( [ -f sail ] && echo sail \|\| echo vendor/bin/sail)` | Prefers a project-local `sail` script, falls back to `vendor/bin/sail`. |

### update-dev-tools

Upgrades every developer tool installed on the machine and prints one row per tool.

```bash
update-dev-tools            # summary only
update-dev-tools -v         # full command output (--verbose works too)
update-dev-tools --check    # report pending updates without changing anything
update-dev-tools --all      # include GUI tools even on a --only-cli machine
```

- Starts with a dim `==> update-dev-tools` title, so a chained run shows which step is executing.
- Refuses to run as root: it updates tools under `$HOME`, and root would target `/root`.
- Follows the install mode saved by `install.sh`: on a `--only-cli` machine the GUI rows (`opencode-gui`, `opencode-rune`, `herdr-app`, `gitkraken`, `bitwarden`, `zed`) print `· skipped (--only-cli)`. `--only-cli` forces that, `--all` turns it off for the run.
- Missing tools are **skipped**: a tool whose command is absent prints `· skipped (not installed)` and the run continues.
- Reinstallers that always download (bun, herdr app, zed, opencode desktop) only run when the published version is newer than the installed one.
- `--check` prints `· up to date`, `↑ update available`, or `? check unavailable` and never downloads or installs. Tools without a separate latest-version endpoint cannot be checked this way.
- Successful runs record tool versions in `~/.local/state/dotfiles/state.json`.
- Exit status is `0` when nothing failed, `1` if any update failed; on failure the log directory is printed instead of deleted.
- Set `NO_COLOR=1` to disable the color output.

| Label | Update path | Version read from |
| --- | --- | --- |
| `node` | `nvm install --lts` | `node --version` |
| `npm` | `nvm install-latest-npm` | `npm --version` |
| `bun` | official installer, only when behind | `bun --version` |
| `lerd` | `lerd update` | `lerd --version` |
| `go` | `lerd runtime:install go` (lerd's mise) | `go version` |
| `rust` | `lerd runtime:install rust` (lerd's mise) | `cargo --version` |
| `opencode` | `opencode upgrade` | `opencode --version` |
| `opencode-gui` | download + `sudo -n apt-get install` the latest `.deb`, only when behind | `dpkg-query` |
| `opencode-rune` | download + `sudo -n apt-get install` the latest GitHub-release `.deb`, only when newer | `dpkg-query` |
| `herdr-core` | `herdr-core update` | `herdr-core --version` |
| `herdr-cli` | `herdr update` | `herdr --version` |
| `herdr-app` | official installer, only when behind | `herdr-app --version` |
| `herdr-plugins` | `herdr plugin update --yes` (after the herdr CLI) | `herdr plugin list --json` |
| `impeccable` | `timeout 600 bunx impeccable@latest update -y --global`, only when behind | `version:` in the installed `SKILL.md` |
| `global-skills` | `AI_AGENT=opencode bunx skills update -g -y` (canonical store only), then removes the skills in `packages/skills-remove.txt` | hash of `~/.agents/.skill-lock.json` |
| `git-removed-branches` | `bun install -g git-removed-branches`, only when behind | `git-removed-branches --version` |
| `laravel-cloud-cli` | `bun install -g @laravel/cloud-cli`, only when behind | `cloud --version` |
| `gitkraken` | download + `sudo -n dpkg -i` the latest .deb, only when newer | `dpkg-query` |
| `bitwarden` | download + `sudo -n apt-get install` the latest GitHub-release .deb, only when newer | `dpkg-query` |
| `ttt` | official installer, only when behind | `ttt --version` |
| `zed` | official installer, only when behind | `zed --version` |

Notes:
- `node` and `npm` need `nvm`; `impeccable` and `global-skills` need `bunx`. The latest Impeccable version comes from `bun info impeccable version`.
- `go` and `rust` need `lerd` and are skipped without it: they are lerd's runtimes, installed through its bundled mise, so the update row is `lerd runtime:install` and the version is read from the installed toolchain. There is no separate latest-version check; mise installs only when a newer release exists.
- `impeccable` updates the official OpenCode install, including the `/impeccable` command; it is not part of the `global-skills` set.
- `opencode-gui`, `opencode-rune`, `gitkraken` and `bitwarden` install with `sudo`; when one of them is actually behind, the run authenticates once up front (`sudo -v`) so the prompt is not swallowed by the per-tool log, then installs with `sudo -n`. A run that already authenticated (for example `update-apt-all` in `update-all`) is not asked again; a refused or timed-out password reports failure for the row instead of hanging.
- The opencode desktop app downloads roughly 250 MB, opencode-rune roughly 180 MB, and Bitwarden roughly 130 MB, and only when a newer version exists.
- Bitwarden's latest version comes from the GitHub releases list, filtered to the `desktop-v` tags (the newest release in the repository is often the web or CLI app); the .deb is fetched only when it is actually newer.
- GitKraken reads the latest version from the download redirect's `Location` header by requesting one byte, so the version check costs no download; the .deb is fetched only when it is actually newer.
- Zed does the same: its download URL redirects to the versioned release, so the check costs no download and the installer only runs when a newer version exists.
- ttt also reads the latest tag from the release redirect, and passes it to its installer so the installer skips its own rate-limited GitHub API lookup.

### update-dotfiles

Fast-forwards the repository that owns `~/.bashrc.d` to its upstream branch.

```bash
update-dotfiles             # summary only
update-dotfiles -v          # stream git's output as well
```

```
==> update-dotfiles
dotfiles                         · already latest (a1db2e2)
```

- Finds the repository from the `~/.bashrc.d` symlink, so it works wherever the repo was cloned.
- Refuses to run with modified tracked files; untracked files are left alone.
- Uses `git pull --ff-only`: it never merges, rebases or stashes. A diverged branch or missing upstream fails and prints git's message.
- After an update, open a new shell to load the new fragments.
- Exit status is `0` when the pull succeeds (even if nothing changed), `1` otherwise.
- Set `NO_COLOR=1` to disable the color output.

### update-apt-all

Refreshes apt, runs a full upgrade, and summarises what changed — one row per package.

```bash
update-apt-all              # summary only; apt output is hidden
update-apt-all -v           # stream apt's output as well
```

```
==> update-apt-all
apt update                       ✓ done
apt upgrade                      ✓ done
base-files                       ↑ updated 13.3 => 13.4
linux-headers                    + added (6.8.0-40.40)
old-lib                          - removed (1.0)
linux-generic                    · kept back (6.8.0-31.31)
```

- Refuses to run as root; sudo is used only for the apt commands.
- Authenticates sudo up front (`sudo -v`), so the password prompt appears before the first row instead of interrupting it.
- The summary is computed by diffing `dpkg-query` snapshots taken before and after, so dependency installs and removals appear too.
- Row meanings: `↑ updated old => new`, `+ added (version)`, `- removed (version)`, `· kept back (version)`.
- **Kept back** means apt listed the package as upgradable but its version did not change — held packages and Ubuntu's phased updates, the usual reason `apt list -u` shows something the upgrade does not apply.
- With nothing changed, prints `apt · nothing changed`.
- apt's own output is hidden unless `-v`; on failure the last ten log lines are shown and the log directory is kept and printed. On success it is deleted.
- Conffile prompts are resolved with `--force-confdef --force-confold`: existing configuration files win, so a hidden run can never stall waiting for an answer.
- When `apt update` fails, the upgrade is skipped and reported, but the function still returns normally after summarising.
- Exit status is `0` when both phases succeed, `1` otherwise.
- Set `NO_COLOR=1` to disable the color output.

### update-user-tools

Updates the user-facing apps that still live outside apt: WinBox, Ventoy, XStreamingDesktop, RSCode, Obsidian, PIA VPN, and OpenBot (desktop and server).

```bash
update-user-tools          # summary only; command output is hidden
update-user-tools -v       # stream downloads and installs
update-user-tools --check  # report pending WinBox/Ventoy/XStreaming/RSCode/Obsidian/PIA/OpenBot updates only
update-user-tools --all    # include GUI apps even on a --only-cli machine
```

```
==> update-user-tools
winbox                           · already latest (4.5)
ventoy                           · already latest (1.1.19)
xstreaming                       · already latest (1.10.3)
rscode                           · already latest (1.150.0.1)
obsidian                         · already latest (1.15.1)
pia                              · already latest (3.8.0+08539)
openbot-desktop                  · already latest (0.87.0)
openbot-server                   · already latest (0.87.0)
```

- Refuses to run as root.
- Follows the install mode saved by `install.sh`: on a `--only-cli` machine every GUI app is skipped and only an installed OpenBot server is updated (and reported by `--check`). `--only-cli` forces that, `--all` turns it off for the run.
- **WinBox**: distributed by MikroTik as a zip, manually unpacked into `~/Applications/WinBox`; there is no package manager. `install.sh` installs it when missing; this function updates an existing copy. The current version is read from `mikrotik.com/download/winbox` and remembered in `~/Applications/WinBox.version`. When it differs, the zip is downloaded and its binary compared by SHA-256 with the installed one: identical writes the marker, different replaces `WinBox` and `assets/`. Every run also rewrites the desktop entry, both `~/.local/share/applications/winbox.desktop` and the copy inside the install folder, so the paths always match the current location. User data in `~/.local/share/MikroTik/WinBox` is untouched. MikroTik publishes no checksum for the zip, so that download is HTTPS-only.
- **Ventoy**: distributed as a SourceForge `ventoy-<version>-linux.tar.gz` containing the GUI and CLI, unpacked flat into `~/Applications/Ventoy`; there is no package manager. `install.sh` installs it on a fresh machine, and this function installs it when missing and updates it otherwise. The latest version and tarball URL come from the project's SourceForge RSS feed, and the download is verified against the release's `sha256.txt`. An update replaces the folder while preserving a `Ventoy2Disk.ini` fallback config; the GUI's normal settings live in `~/.config/ventoy`, and files on Ventoy USB drives are never touched. The installed version is read from `ventoy/version`. Every run rewrites the desktop entry, both `~/.local/share/applications/ventoy.desktop` and the copy inside the install folder, pointing at the architecture's `VentoyGUI.*` binary. The GUI requires root and re-launches itself through `pkexec`, so opening the entry asks for your password.
- **XStreamingDesktop**: distributed as the AppImage on its GitHub release, installed in its own `~/Applications/XStreamingDesktop` folder as `XStreaming.AppImage` next to its icon, a `version` marker and a small `xstreaming` launcher (the updater and the desktop entry both rely on those names); there is no apt repository. `install.sh` installs it when missing, and this function installs it when missing and updates it otherwise; the version comes from the release tag, falling back to the public release page when the unauthenticated GitHub API quota is spent. The AppImage is unpacked only to read its 256px icon, which is written next to it as `xstreaming.png`. The launcher runs the AppImage with `--no-sandbox`, as the AppImage's own entry does, and sends stdout to `/dev/null`: the app logs from its main process, and a launcher that hands it a closed pipe otherwise kills it with an uncaught `EPIPE`. Stderr and the exit status go to `~/.cache/xstreaming/xstreaming.log`, rotated to `xstreaming.log.prev` on each launch, so a crash leaves its real error behind. Every run also rewrites `~/.local/share/applications/xstreaming.desktop`. Running an AppImage needs the FUSE 2 runtime, which `packages/apt.txt` installs as `libfuse2t64`. Nothing is written inside the AppImage, so settings live in the app's own config directory and survive updates.
- **RSCode**: distributed as the AppImage on its GitHub release, installed in its own `~/Applications/RSCode` folder as `RSCode.AppImage` next to its icon and a `version` marker; there is no apt repository. `install.sh` installs it when missing, and this function installs it when missing and updates it otherwise. The version comes from the release tag, falling back to the public release page when the unauthenticated GitHub API quota is spent; the AppImage URL is built from that tag (`RSCode-<version>-linux-x64.AppImage`, or `linux-arm64`). The AppImage is unpacked only to read its own `rscode.png` icon. Every run also rewrites `~/.local/share/applications/rscode.desktop`, which launches the AppImage directly. Running an AppImage needs the FUSE 2 runtime, which `packages/apt.txt` installs as `libfuse2t64`.
- **Obsidian**: distributed as the AppImage on its GitHub release (`obsidianmd/obsidian-releases`), installed in its own `~/Applications/Obsidian` folder as `Obsidian.AppImage` next to its icon and a `version` marker; there is no apt repository. `install.sh` installs it when missing, and this function installs it when missing and updates it otherwise. The version comes from the release tag, falling back to the public release page when the unauthenticated GitHub API quota is spent; the AppImage URL is built from that tag (`Obsidian-<version>.AppImage`, or `-arm64`). The AppImage is unpacked only to read its 512px icon from the bundled hicolor set (`obsidian.png` at the image root is a symlink). Every run also rewrites `~/.local/share/applications/obsidian.desktop`, which launches the AppImage with `--no-sandbox`, as the AppImage's own entry does. Running an AppImage needs the FUSE 2 runtime, which `packages/apt.txt` installs as `libfuse2t64`.
- **PIA VPN**: distributed as an official makeself `.run` installer, installed under `/opt/piavpn` with a systemd service. The installed version comes from `piactl --version`; the release tag and `.run` URL come from the `pia-foss/desktop` GitHub release, using the API and falling back to the public release page when the unauthenticated API quota is spent. The build number in the file name makes the full version (`3.8.0+08539`). Only when it is newer is the roughly 78 MB installer downloaded and rerun; it upgrades in place and keeps settings. Because it writes to `/opt` and systemd, the update authenticates sudo up front; `update-all` usually still has the timestamp from `update-apt-all`. The PIA + lerd DNS helper and zone pin are installed separately by `install.sh`; see [pia-lerd.md](pia-lerd.md).
- **OpenBot desktop**: distributed as the latest GitHub release AppImage; OpenBot publishes no `.deb`. `install.sh` installs it as `~/Applications/OpenBot/OpenBot.AppImage`, and this function installs it when missing and updates an existing copy. `install.sh` and this function also write `~/.local/share/applications/openbot.desktop` and extract the AppImage's icon to `~/Applications/OpenBot/openbot.png`, so the Application Menu has OpenBot before its first start; the app rewrites the entry and the `openbot://` handler on start. The installed version is read from the `openbot.desktop` file inside the AppImage, so it stays right when the app updates itself; only when the release manifest names a newer one is the roughly 268 MB image downloaded, its SHA-512 checked, and the file replaced atomically. The same image supplies the AppArmor profile installed to `/etc/apparmor.d/openbot`, which Ubuntu 23.10+ needs before the app will start; the profile is refreshed when the image changes and the row authenticates sudo first.
- **OpenBot server**: installed only by `install.sh --with-openbot-server` with the vendor's `install-server.sh`, which creates the dedicated `openbot` user and a boot-time service. This function updates an installed server with `sudo openbot update`; that reuses the release the server's own update timer staged and restarts the service for about a minute, so running turns stop. The installed version is read from `/opt/OpenBot/app/*.desktop` (no sudo) and the desktop app's release manifest supplies the newest one.
- The ArtCraft Launcher and Craft apps are installed from ArtCraft's APT repository by `install.sh`, so `update-apt-all` keeps them current and they no longer need their own updater.
- `--check` reports WinBox, Ventoy, XStreaming, RSCode, Obsidian, PIA and OpenBot updates without downloading or installing; it is what the daily timer calls. An OpenBot server that is not installed is reported as skipped.
- WinBox and Ventoy downloads are verified against their published SHA-256 files before use; OpenBot's AppImage against the SHA-512 in its release manifest. RSCode and Obsidian publish no checksum for their AppImage, so those downloads are HTTPS-only.
- Failures mark the row and keep the log directory, which is printed at the end; exit status is `1` if any item failed.
- Set `NO_COLOR=1` to disable the color output.

### update-all

Runs the four updaters in order: dotfiles, apt, developer tools, then user tools.

```bash
update-all                  # all four, quietly
update-all -v               # all four, with full command output
update-all --all            # all four, including GUI tools on a --only-cli machine
```

- Every phase always runs, even if the previous one fails; the exit status is `1` if any failed.
- Each phase prints its own title, so a chained run shows which step is executing.
- `-v` is passed to all four; `--only-cli` and `--all` are passed to the two tool updaters.
- Refuses to run as root.
- If `update-dotfiles` pulls new fragments, the current shell keeps the old functions until a new shell is opened.

## State, backups and the update timer

`install.sh` installs `~/.local/bin/dotfiles`. It manages the state manifest, backup sets, the read-only doctor, restore, and the daily notification-only update check. See [operations.md](operations.md) and [configuration.md](configuration.md).

## 30-xone-pair.sh

Defines `xone-pair`, which opens the Xbox Wireless Adapter's 60-second pairing window and waits for a controller to connect.

- Needs the `xone-dongle` driver (`/sys/bus/usb/drivers/xone-dongle/`), `journalctl`, and `sudo` for `modprobe` / writing the pairing window.
- Recovers a radio left without firmware by a boot-time probe that raced the root filesystem: it reloads the driver and retries.
- Forces a fresh window by writing `0` then `1`, because writing `1` while it already reads `1` is a no-op in the driver.
- Hardware-specific but harmless on machines without the adapter: it just reports that no adapter is bound.

## 90-herdr-hook.sh

Sources `shell/hook.bash` from the `herdr-automatic-rename` plugin when it is installed (under `~/.config/herdr/plugins/github-installations/`, with the older `~/.config/herdr/plugins/github/` layout also supported), giving live tab names. `install.sh` installs the plugin from `packages/herdr-plugins.txt`; the hook is a no-op when the plugin is absent.

## ~/.bash_aliases

Retired. Ubuntu's `.bashrc` sources `~/.bash_aliases` if present, but its only content (the `xone-pair` function) now lives in `30-xone-pair.sh`. `install.sh` moves any existing `~/.bash_aliases` to a timestamped backup.
