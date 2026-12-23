# Operations

## The `dotfiles` command

`install.sh` installs `bin/dotfiles` to `~/.local/bin/dotfiles`.

```bash
dotfiles doctor                 # check the machine against the expected setup
dotfiles backups                # list backup sets
dotfiles restore <timestamp>    # restore a set; keeps installer-created files
dotfiles restore <timestamp> --delete-created
dotfiles state                  # pretty-print the state manifest
dotfiles state --path           # print the manifest path
dotfiles update-check           # check repo and tool updates (what the timer runs)
```

## Backups

Every file the installer replaces or edits is copied first to:

```
~/.local/state/dotfiles/backups/<timestamp>/
```

The set has a `manifest.json` recording each target, whether it existed, its SHA-256, mode, and whether it is restorable. Directories are copied recursively; symlinks are preserved. The directory is mode `700` and the manifest is mode `600`.

Only the ten most recent sets are kept. A set with no entries is discarded.

`dotfiles restore <timestamp>` restores files that existed before install and overwrites their current contents. Files that the installer created are reported and kept unless `--delete-created` is passed. OpenCode snapshots are always skipped because they are redacted.

`install.sh` also saves pre-existing root-owned system files it overwrites under the same set in `_system/etc/...` (restore flag false so `dotfiles restore` skips them); `uninstall.sh` restores them with sudo. `uninstall.sh` writes its own pre-uninstall snapshot with restore false, and sets `DOTFILES_BACKUP_NO_PRUNE=1` so the earliest original backups stay available.

## State

`~/.local/state/dotfiles/state.json` is a machine-readable inventory (schema 2):

- schema version and hostname
- repository path, commit and remote
- managed files with source, kind, SHA-256, backup set, whether they existed, and original existence/backup pointers
- tool versions and the last check time
- backup sets and the last one written
- last run of each update/install command
- attribution: packages installed during the install run, GUI and OpenBot-server package subsets captured around their install steps, vendor tool/app/skill/plugin artifact paths with pre-existence, system repo/key/config file changes with backups, Docker/i386 tweak flags, and a legacy marker for upgraded schema-1 manifests

`install.sh` writes the full manifest and upgrades schema-1 manifests in place. `update-*` functions refresh the tool rows and last-run entries through `lib/dotfiles.sh`. The file is atomically replaced with `jq` and is never committed.

## Uninstall

`uninstall.sh` uses the state manifest, installed-state checks and backup sets to remove the installer's footprint. It prompts with a full plan and supports `--dry-run`, `--yes`, `--keep-cli` (leave the exact `--only-cli` footprint, state and update timer) and `--keep-openbot-server`. It restores displaced user files and system repo/key files when the target is still installer-managed, backs up the current files first, strips marker blocks without touching surrounding edits, skips packages pre-existing or needed by other software, and stops on runtime data and credentials. Failures are collected, reported and exit non-zero while keeping state for a re-run; a successful full uninstall removes `state.json` and logs but keeps backups and the checkout. Without a state manifest it refuses to run.

## Doctor

`dotfiles doctor` reports:

- Git identity (including includes)
- GitHub CLI authentication
- SSH keys
- Docker group membership
- PIA installation and service state
- OpenCode auth file
- Laravel Cloud authentication
- OpenBot desktop AppImage version
- OpenBot server service state when the server is installed (an absent server is not installed, not a failure)
- state manifest presence
- update-check timer state

`ok` means the check passed, `manual` is a step only you can complete, and `missing` is a missing installed component. The command exits `1` when anything is `missing`; `manual` does not fail.

## Update checks

The daily user timer runs `dotfiles update-check` at 10:00 with a randomized delay:

- `systemd/user/dotfiles-update-check.timer`
- `systemd/user/dotfiles-update-check.service`

The check runs `git fetch` in the repository, compares `HEAD` with its upstream, and calls `update-dev-tools --check` and `update-user-tools --check`. It never installs anything and never asks for sudo.

When something is pending it sends a desktop notification through `notify-send`. Every run also appends a line to `~/.local/state/dotfiles/update-check.log`, which is the fallback when no desktop session is available.

`--check` reuses each tool's published-version lookup. Tools without a separate latest-version endpoint report `? check unavailable`; `update-dev-tools` and `update-user-tools` still perform those updates when run normally.

Check the timer with:

```bash
systemctl --user status dotfiles-update-check.timer
systemctl --user list-timers dotfiles-update-check.timer
```

## Checksums

Verification is best-effort because publishers differ:

| Artifact | Verification |
| --- | --- |
| apt packages and vendor repositories | APT `InRelease` signatures and package hashes |
| Impeccable, git-removed-branches, Laravel Cloud CLI | npm registry integrity verified by Bun |
| opencode desktop | SHA-256 from the desktop manifest |
| WinBox | SHA-256 from MikroTik's `.sha256` sidecar |
| Ventoy | SHA-256 from the release's `sha256.txt` |
| XStreamingDesktop | no publisher checksum; GitHub serves the AppImage over HTTPS |
| OpenBot desktop | SHA-512 from the release manifest (`latest-linux.yml` or `latest-linux-arm64.yml`) |
| OpenBot server | the vendor `install-server.sh` checks the same manifest's SHA-512 |
| herdr | its official installer verifies the published SHA-256 |
| Bun, lerd | published sums/signatures exist, but the current install path pipes the vendor script; not yet verified |
| nvm | signed Git tag, but the installer script itself is not verified |
| PIA VPN | no publisher checksum; the makeself archive only self-checks its MD5 |
| GitKraken | no publisher checksum found |
| Bitwarden | no publisher checksum; the GitHub `.deb` is served over HTTPS |
| ttt | no publisher checksum; GitHub serves the binary over HTTPS |
| Zed | no publisher checksum; the installer downloads over HTTPS |
| RSCode | no publisher checksum for the AppImage; GitHub serves it over HTTPS |
| Obsidian | no publisher checksum for the AppImage; GitHub serves it over HTTPS |

A checksum mismatch stops that install or update. An unavailable checksum prints a warning and continues. PIA, GitKraken, Bitwarden, ttt, XStreamingDesktop, Zed, RSCode, Obsidian and nvm are therefore HTTPS-only and documented as such.

## Versioning

This repository installs the latest available version of every tool by design. There is no lockfile, no pinned apt snapshot and no version matrix: two installs on different dates can produce different versions. `update-all` is the supported way to keep an existing machine current.

OpenBot's staged rollout is the one vendor process this bypasses: the desktop AppImage is always installed from the newest release, while the app's own updater still honors the rollout when checked in Settings.

The ten backup sets provide rollback for managed files, not for package or tool versions.
