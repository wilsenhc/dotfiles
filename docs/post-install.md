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

## OpenBot server

The desktop app needs no terminal sign-in. A machine installed with `--with-openbot-server` also has a self-hosted server:

- [ ] Run `sudo openbot login` and enter your email and the code OpenBot sends. Running it again when already signed in only prints the status.
- [ ] Optional: `sudo openbot mobile-connect` shows a QR code for the phone app.
- [ ] `sudo openbot status` shows the version, account, server state and memory.

The server runs as the dedicated `openbot` user, keeps its data in `/var/lib/openbot`, and cannot read your home. `sudo openbot update` installs the newest release; `update-user-tools` also does it.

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
