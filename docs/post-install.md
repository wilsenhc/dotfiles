# Post-install checklist

`install.sh` leaves authentication and account-bound steps to you. It ends by printing what is still outstanding as one copy-paste block; run `dotfiles post-install` any time to print it again. Then check the result with `dotfiles doctor`.

```bash
source ~/.bashrc        # PATH for nvm, bun, opencode, lerd and its Go/Rust shims
git config --global user.name "Your Name"
git config --global user.email "you@example.com"
gh auth login
opencode auth login
cloud auth
newgrp docker           # or log out and back in, for docker without sudo
dotfiles doctor
```

The block only lists steps that are still missing, so yours may differ. The sections below explain each one.

## Git

- [ ] Create `~/.gitconfig.local` with your identity:

  ```ini
  [user]
      name = Your Name
      email = you@example.com
  ```

- [ ] Or set it directly with `git config --global user.name` and `git config --global user.email`; the managed include stays intact either way.

## GitHub CLI

- [ ] Run `gh auth login`.
- [ ] Confirm with `gh auth status`.

## SSH

- [ ] Add your key under `~/.ssh` with the correct permissions (`600` for the private key, `700` for the directory).
- [ ] Load it with `ssh-add` if you use an agent.

SSH configuration is intentionally not managed by this repository.

## Docker

- [ ] Log out and back in, or run `newgrp docker`, so the `docker` group membership applies.
- [ ] Confirm with `docker run --rm hello-world`.

## PIA VPN

- [ ] Open PIA and sign in.
- [ ] Confirm the daemon is running: `systemctl status piavpn`.
- [ ] If you use lerd, read [pia-lerd.md](pia-lerd.md).

## OpenCode

- [ ] Sign in to your providers so `~/.local/share/opencode/auth.json` is populated.
- [ ] Run `dotfiles doctor` and confirm the OpenCode row is `ok`.

## Hermes Agent

- [ ] Run `hermes setup` the first time you use the agent: the installer skips the provider wizard, so there are no API keys yet.
- [ ] Optional: `hermes gateway install` runs the agent in the background at login, for routines and phone connections. The installer skips it too.
- [ ] On Ubuntu 23.10 and later, run `hermes desktop --install-apparmor-profile` once (sudo). It survives rebuilds, so the desktop app keeps Chromium's sandbox instead of falling back to `--no-sandbox` on its first menu launch after an update.

## Laravel Cloud

- [ ] Run `cloud auth` to sign in through the browser; the token is saved in `~/.config/cloud/config.json`.
- [ ] In CI, use `LARAVEL_CLOUD_TOKEN` instead and skip the sign-in.

## VS Code

- [ ] Sign in to Settings Sync, or install your extensions manually.
- [ ] VS Code settings and extensions are not managed by this repository.

## Final check

```bash
dotfiles doctor
dotfiles backups
dotfiles state
```

The update-check timer is installed and enabled by `install.sh`; confirm it with `systemctl --user status dotfiles-update-check.timer`.
