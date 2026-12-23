# dotfiles

My dotfiles, shell scripts and configuration files, kept in one repository so that any Ubuntu machine I use can be set up the same way every time.

## Goal

- **Repeatable** — the same packages, tools and managed configuration on every machine. Versions are not pinned; see [Versioning](#versioning).
- **Installable** — one script applies the repository to a fresh Ubuntu installation.
- **Safe to re-run** — anything the installer replaces is backed up first and can be restored.

## Status

Implemented:

- apt package installation and removal, plus the vendor repositories listed below
- shell fragments loaded from `~/.bashrc.d`, with aliases and the update commands
- Git config, login environment, host-local `.local` includes, OpenCode config and snapshots, and Zed settings
- backup sets, state manifest, `dotfiles doctor`, restore, and the daily update check
- uninstall.sh, which reverses the installer from the state manifest and backup sets
- non-apt developer/user tools, OpenBot (desktop, plus a server with `--with-openbot-server`), global AI skills, and the PIA + lerd DNS helper
- best-effort checksum verification and CI for ShellCheck and installer flags

Not managed by this repository yet:

- SSH configuration (intentionally left manual)
- prompt, history and completion customization
- other editor and application configs such as VS Code, Ghostty and tmux
- credential stores and secrets
- a general linker for arbitrary application configs (only Git, profile, OpenCode and Zed are managed)
- unattended autoinstall and full checksum coverage for every vendor

## Layout

```
dotfiles/
├── install.sh           applies this repository to the current machine
├── uninstall.sh         reverses install.sh using its state and backups
├── bash/                shell fragments, linked to ~/.bashrc.d
├── bin/                 dotfiles CLI and helpers installed into ~/.local/bin
├── home/                managed config files (Git, herdr, OpenCode, Zed)
├── lib/                 shared state and backup helpers
├── profile/             login fragments, linked to ~/.profile.d
├── packages/apt.txt     apt packages install.sh installs
├── packages/apt-gui.txt GUI packages install.sh --only-cli skips
├── packages/apt-remove.txt  apt packages install.sh purges
├── packages/herdr-plugins.txt  herdr plugins install.sh installs
├── packages/skills.txt  global AI/agent skills install.sh installs
├── packages/skills-remove.txt  global skills install.sh and update-dev-tools remove
├── systemd/user/        user units installed into ~/.config/systemd/user
├── docs/bashrc.md       what every alias, function and hook does
├── docs/configuration.md  Git, login environment and host-local files
├── docs/operations.md   backups, state, uninstall, doctor, checksums and update checks
├── docs/pia-lerd.md     the PIA VPN + lerd DNS compatibility setup
├── docs/post-install.md manual sign-in checklist
├── .shellcheckrc        ShellCheck policy used locally and in CI
├── .github/workflows/   syntax and ShellCheck CI
├── LICENSE
└── README.md
```

## Install

```bash
git clone https://github.com/wilsenhc/dotfiles.git ~/dotfiles
~/dotfiles/install.sh
```

Any clone location works; the script resolves paths from its own directory.

`install.sh --help` lists the flags; `--dry-run` prints the packages it would purge and exits without changing anything. `--only-cli` is for headless machines such as Ubuntu Server: it skips every GUI application (desktop apps, AppImages, desktop-only vendor repositories) and installs only the CLI/TUI tools and services a terminal needs. Fonts and `notify-send` are kept, and `--with-openbot-server` still installs the headless OpenBot server when it is passed.

`install.sh`:

1. Refuses to run as root or on anything but Ubuntu.
2. Purges the packages listed in `packages/apt-remove.txt` (LibreOffice by default).
3. Installs the packages listed in `packages/apt.txt` (the Microsoft-fonts EULA is preseeded so the run stays unattended).
4. Links `~/.bashrc.d` to `bash/` and `~/.profile.d` to `profile/`, moving existing directories aside through the backup system.
5. Replaces the marker block in `~/.bashrc` with a loop that sources `~/.bashrc.d/*.sh`; everything outside the markers is untouched.
6. Appends a marker block to `~/.profile` that sources `~/.profile.d/*.sh`.
7. Adds a managed `[include]` block to `~/.gitconfig`, preserving user settings and keeping identity in `~/.gitconfig.local`.
8. Removes `~/.bash_aliases` after backing it up, since its contents now live in the repo.
9. Installs the `dotfiles` CLI, snapshots and links the OpenCode config, and enables the daily update-check timer.
10. Adds the vendor repositories below and installs their apps.
11. Installs the non-apt developer/user tools (nvm, Bun, lerd, Go and Rust through lerd, opencode, ttt, Zed, herdr, WinBox, Ventoy, XStreamingDesktop, RSCode, Obsidian, OpenBot desktop, PIA VPN, GitKraken, Bitwarden, git-removed-branches, Laravel Cloud CLI), every herdr plugin in `packages/herdr-plugins.txt`, disables herdr's new-tab name prompt so that plugin can name new tabs, installs the plugin's naming settings from `home/herdr-automatic-rename/config.sh`, the global skills manifest, and Impeccable's OpenCode skill and `/impeccable` command. When lerd is also present, it installs the PIA DNS helper and zone pin.

`--with-openbot-server` also installs the self-hosted OpenBot server from the vendor installer. It adds a dedicated `openbot` system user (home `/var/lib/openbot`), about twenty apt packages, and a boot-time `openbot.service` that runs headless under Xvfb. The server keeps its own data and cannot read your home, so leave the flag off on machines that should only run the desktop app. Signing in is a manual step: `sudo openbot login`.

The install mode is recorded in the state manifest (`~/.local/state/dotfiles/state.json`), so the updaters know whether the machine is CLI-only. On a `--only-cli` machine `update-all` skips the GUI tools; `--all` on an updater overrides that for one run, and `--only-cli` forces it on a full install. The manifest also records attribution for uninstall: packages installed during the run (including by vendor installers), system repository/key files it wrote or moved, vendor tool/app paths, skills and plugins, and OS tweaks. Existing schema-1 manifests are upgraded in place and `uninstall.sh` treats their declared lists and known paths as conservative, confirmed candidates.

Files it replaces under `$HOME` are copied to `~/.local/state/dotfiles/backups/<timestamp>/` with a manifest; the last ten sets are kept. `dotfiles restore <timestamp>` puts a set back. Pre-existing system files overwritten for apt repositories or `/etc/docker/daemon.json` are also backed up in that set under `_system/`, and conflicting apt source files moved aside by the installer can be restored by `uninstall.sh`. Running the installer again is safe: completed steps are repeated idempotently, and the tool installers may pick up newer upstream releases. It ends by printing the steps only you can run (sign-ins, the docker group) as one copy-paste block; `dotfiles post-install` prints it again at any time.

## Uninstall

`uninstall.sh` is the inverse of `install.sh`. It reads the state manifest and refuses to run when none exists, so run `install.sh` first if the manifest was lost.

```bash
~/dotfiles/uninstall.sh --dry-run    # show the full plan, change nothing
~/dotfiles/uninstall.sh              # confirm, then remove/restore
~/dotfiles/uninstall.sh --yes        # non-interactive confirmation
~/dotfiles/uninstall.sh --keep-cli   # leave the --only-cli footprint
~/dotfiles/uninstall.sh --keep-openbot-server
```

Without flags it follows what this machine actually installed: attributed apt packages (skipping packages that pre-existed or are still needed by other software), vendor repositories and keys it created, managed shell/profile/git/OpenCode/Zed/herdr files (restoring pre-install originals recorded in the backup sets), non-apt CLI tools and GUI apps, global skills, herdr plugins, user units, the OpenBot server (service, binaries and attributed server packages; the `openbot` user and `/var/lib/openbot` data stay), and OS tweaks it made (`docker` group membership, i386 architecture only when no i386 packages remain, Docker logging config, PIA helper and lerd DNS pin). Modified managed files and paths with missing/pruned backups are reported; the installer artifact is removed only when safe. The confirmation plan lists what stays.

It never deletes runtime data or credentials (Docker images/volumes, lerd data, PIA profiles, OpenCode auth, OpenBot account data); packages purged by `apt-remove.txt` stay removed. A pre-uninstall backup snapshot is kept alongside the earlier sets, and the repository checkout stays in place. On a partial failure it continues the remaining items, exits non-zero, and keeps `state.json` so a re-run can resume; after a fully successful full uninstall the manifest and logs are removed while backups stay. Under `--keep-cli` everything CLI-side (tools, shell/profile config, dotfiles CLI, update timer, state and backups) stays intact and only the GUI side and server are removed. CI covers its syntax, ShellCheck and a temp-HOME dry-run/apply smoke test.

## Updating

`update-all` runs the four updaters in order:

```bash
update-all          # summary only
update-all -v       # full command output
```

It runs `update-dotfiles`, `update-apt-all`, `update-dev-tools` and `update-user-tools`, and each can also be run alone. `update-user-tools` covers WinBox, Ventoy, XStreamingDesktop, RSCode, Obsidian, PIA VPN, the OpenBot desktop app and an installed OpenBot server. `update-dev-tools` and `update-user-tools` accept `--only-cli` and `--all`: without one they follow the mode recorded by the installer, so a CLI-only machine never updates GUI apps. See [docs/bashrc.md](docs/bashrc.md) for the per-tool behavior.

`dotfiles update-check` reports repository commits and tool updates without installing anything. The daily user timer runs it at 10:00, sends a desktop notification when something is pending, and logs to `~/.local/state/dotfiles/update-check.log`.

## Versioning

Every installer fetches the latest available version. There is no lockfile, no apt snapshot and no version matrix: two installs on different dates can produce different versions. That is intentional. `update-all` is the supported way to keep an existing machine current, and the backup sets cover managed files, not package or tool versions.

The OpenBot desktop app is the one exception to a vendor's own release process: it is always installed from the newest release, so the staged rollout its in-app updater honors is bypassed. In-app checks still honor it.

## Shell

| Fragment | Contains |
| --- | --- |
| `bash/00-env.sh` | shared `PATH`, `PAGER` and `LESS` for login and interactive shells |
| `bash/10-aliases.sh` | `art`, `sail`, and the update functions: `update-dotfiles`, `update-apt-all`, `update-dev-tools`, `update-user-tools`, `update-all`, plus state recording |
| `bash/30-xone-pair.sh` | `xone-pair`, the Xbox Wireless Adapter pairing helper |
| `bash/90-herdr-hook.sh` | herdr live tab-naming hook |
| `bash/99-local.sh` | sources `~/.bashrc.local` |

See [docs/bashrc.md](docs/bashrc.md) for what each one does and the tools it depends on.

## Configuration, state and backups

- Git settings, login environment, host-local files, OpenCode config and snapshots: [docs/configuration.md](docs/configuration.md)
- Backups, restore, state manifest, doctor, checksums and the update timer: [docs/operations.md](docs/operations.md)
- Manual sign-in steps after install: [docs/post-install.md](docs/post-install.md), or `dotfiles post-install` for the outstanding ones as one copy-paste block

`dotfiles doctor` checks the machine, `dotfiles backups` lists restore points, and `dotfiles state` prints the inventory at `~/.local/state/dotfiles/state.json`.

## Packages

`packages/apt.txt` is the apt package list, one per line; comments and blank lines are ignored. It holds the dev tools and user apps installed from the Ubuntu repositories.

## Removals

`packages/apt-remove.txt` lists packages `install.sh` purges before installing anything. Entries are shell-style globs expanded against installed packages, so `libreoffice*` removes every installed LibreOffice component. Shared dependencies are left alone; when nothing matches, the step is skipped.

`packages/skills-remove.txt` names global skills to remove when they are still installed. `skills add` and `skills update` never delete a skill removed from its source without an interactive prompt, so both `install.sh` and `update-dev-tools` prune the listed names. Add an entry when a skill is dropped from `wilsenhc/skills` or another source.

## Third-party apps

On Ubuntu, `install.sh` also registers these vendor repositories and installs their packages. With `--only-cli` the GUI rows (everything except Docker, GitHub CLI and `cloudflared`) are skipped, including their repositories and signing keys:

| Vendor | Apps |
| --- | --- |
| Microsoft | VS Code, Microsoft Edge |
| Google | Google Chrome (amd64) |
| Docker | Docker Engine, CLI, containerd, buildx, Compose |
| GitHub | GitHub CLI (`gh`) |
| Cloudflare | `cloudflared`, Cloudflare WARP |
| Slack | Slack Desktop |
| Spotify | Spotify |
| Valve | Steam launcher (amd64) |
| Bruno | Bruno (amd64) |
| TablePlus | TablePlus |
| Ghostty | Ghostty (PPA) |
| ArtCraft | Launcher and Craft apps (AniCraft, Craft Anything, DeckCraft, EffectCraft, GridCraft, PdfCraft, PhotoCraft, VectorCraft, WordCraft) |

Docker follows Docker's Ubuntu instructions: its keyring and `.sources` file, the five engine packages, and the post-install step that adds you to the `docker` group. It also enables rotation for dockerd's `json-file` logs (10 MB per file, 3 files) by writing `/etc/docker/daemon.json` when that file does not exist yet. Group membership only applies to a new session, so log out and back in (or run `newgrp docker`) before using `docker` without `sudo`.

Because ArtCraft now comes from an apt repository, `update-apt-all` keeps its launcher and apps current; `update-user-tools` is reduced to WinBox, Ventoy, XStreamingDesktop, RSCode, Obsidian, PIA VPN and OpenBot.

## Developer and user tools

Not everything ships through apt. `install.sh` also installs:

| Tool | Method |
| --- | --- |
| nvm | latest release, then the latest LTS Node, default alias, and latest npm |
| Bun | official installer |
| lerd | official installer; provides the composer shim |
| Go, Rust | `lerd runtime:install go` and `lerd runtime:install rust`, so lerd's bundled mise installs and pins them; `bash/00-env.sh` puts mise's shims on `PATH` |
| opencode | official installer for the CLI, plus the latest desktop `.deb` |
| Bitwarden | latest amd64 `.deb` from the `bitwarden/clients` GitHub release; `update-dev-tools` keeps it current |
| ttt | official installer to `~/.local/bin`; `update-dev-tools` keeps it current |
| Zed | official installer into `~/.local`; `update-dev-tools` keeps it current |
| herdr | CLI and desktop-app installers |
| herdr plugins | `herdr plugin install` for every entry in `packages/herdr-plugins.txt`; already-installed entries are skipped |
| herdr config | sets `[ui] prompt_new_tab_name = false` in `~/.config/herdr/config.toml` (or `$HERDR_CONFIG_PATH`), so the automatic-rename plugin names new tabs instead of herdr asking for a name; other keys and comments are preserved |
| herdr rename config | installs `~/.config/herdr-automatic-rename/config.sh` from `home/herdr-automatic-rename/config.sh`: one tab number in `[3] lazygit` form, agent tabs showing the program's real name (`claude`, `opencode`, `codex`), no directory/branch context, no sidebar topics |
| WinBox | latest MikroTik zip into `~/Applications/WinBox`; `update-user-tools` keeps it current |
| Ventoy | latest SourceForge `ventoy-*-linux.tar.gz` into `~/Applications/Ventoy`, plus a menu entry for its GUI; `update-user-tools` installs it when missing and keeps it current |
| XStreamingDesktop | latest GitHub release AppImage into `~/Applications/XStreamingDesktop`, plus a menu entry with the AppImage's own icon; `update-user-tools` installs it when missing and keeps it current |
| RSCode | latest GitHub release AppImage into `~/Applications/RSCode`, plus a menu entry with the AppImage's icon; `update-user-tools` installs it when missing and keeps it current |
| Obsidian | latest GitHub release AppImage into `~/Applications/Obsidian`, plus a menu entry with the AppImage's icon; `update-user-tools` installs it when missing and keeps it current |
| OpenBot desktop | latest GitHub release AppImage as `~/Applications/OpenBot/OpenBot.AppImage`, plus a menu entry with the AppImage's icon and the AppArmor profile it needs on Ubuntu 23.10+; `update-user-tools` installs it when missing and keeps it current |
| OpenBot server | vendor `install-server.sh`, only with `install.sh --with-openbot-server`: `openbot` system user, 1280x800 virtual display, boot-time service; `update-user-tools` keeps it current |
| PIA VPN | official Linux `.run` from the `pia-foss/desktop` release into `/opt/piavpn`; `update-user-tools` keeps it current |
| GitKraken | current official `.deb` (amd64) |
| git-removed-branches | `bun install -g git-removed-branches`; run `git removed-branches` to list and `git removed-branches --prune` to delete |
| Laravel Cloud CLI | `bun install -g @laravel/cloud-cli`; run `cloud auth` once to sign in |
| Impeccable | `bunx impeccable install --providers=opencode -y --global`, then `bunx impeccable update -y --global` |
| Global AI/agent skills | `bunx skills add <source> -g -s '*' -y -a opencode` for every entry in `packages/skills.txt`; `-a claude-code` is added when Claude Code is installed. Skills named in `packages/skills-remove.txt` are removed, here and by `update-dev-tools` |

Impeccable has its own installer because it registers the `/impeccable` command as well as the skill, so it is not in `packages/skills.txt`.

With `--only-cli`, the GUI tools in this table are skipped: Zed, opencode desktop, GitKraken, the herdr desktop app, WinBox, Ventoy, XStreamingDesktop, RSCode, Obsidian, OpenBot desktop and PIA VPN. herdr's CLI and plugins, opencode's CLI and every other terminal tool are still installed.

PIA VPN publishes no apt repository. `install.sh` runs the official `.run` installer, which sets up the `/opt/piavpn` install and its systemd service; `update-user-tools` downloads and reruns a newer one over the existing install, keeping settings and account data. On machines with lerd, `install.sh` also installs the PIA DNS helper and pins the PIA API zone in lerd's DNS config (`~/.local/share/lerd/dnsmasq/`); see [docs/pia-lerd.md](docs/pia-lerd.md).

OpenBot publishes no `.deb`, so the desktop app is an AppImage that updates itself from **Settings → Updates**. `update-user-tools` also updates it from the release manifest, so `update-all` keeps the machine current without opening the app; that path installs the newest release and bypasses electron-updater's staged rollout. The AppArmor profile the AppImage needs on Ubuntu 23.10+ is extracted from the image and installed to `/etc/apparmor.d/openbot`, so the app can start on first launch. A menu entry and the `openbot://` handler are written at install time, so OpenBot is in the Application Menu before its first start; the app replaces them with its own on start. For an installed server, `update-user-tools` runs `sudo openbot update`, which reuses the release the server's own timer staged and restarts the service for about a minute; running agent turns stop. See [docs/bashrc.md](docs/bashrc.md) for the rows and checks.

## Unattended install

The longer-term goal is an unattended setup for a clean Ubuntu installation, so a fresh machine gets the packages and shell configuration without interactive steps. The installer itself only needs the sudo password; a full autoinstall/cloud-init file is not implemented yet.

Ubuntu's autoinstall reference, for when it is:
<https://canonical-subiquity.readthedocs-hosted.com/en/latest/intro-to-autoinstall.html>

## Notes

- Target platform: Ubuntu only. `install.sh` refuses other distributions because several packages and all vendor repositories are Ubuntu-specific.
- SSH configuration is intentionally not managed; keys and host rules stay manual.
- Machine-specific non-secret values belong in `~/.gitconfig.local`, `~/.profile.local` or `~/.bashrc.local`. Secrets belong in a password manager.
- The xone-pair helper and the PIA + lerd DNS workaround are portable, checked-in exceptions to the “hardware stays out” rule; general hardware quirks still stay out.
- Versions are latest-by-design; see [Versioning](#versioning).

## License

MIT. See [LICENSE](LICENSE).
