#!/usr/bin/env bash
# Apply this repository to the current machine. Safe to re-run.
set -Eeuo pipefail

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
stamp=$(date +%Y%m%d-%H%M%S)

say() { printf '%s\n' "$*"; }
die() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

# shellcheck source=lib/dotfiles.sh
. "$repo_dir/lib/dotfiles.sh"
DOTFILES_REPO_ROOT="$repo_dir"

# Install a repo file, backing up a differing target and recording it in state.
install_tracked() {
  local source=$1 target=$2 mode=$3 existed=1
  if [ -e "$target" ] || [ -L "$target" ]; then
    if [ -f "$target" ] && cmp -s "$source" "$target"; then
      dotfiles_state_file "$target" "${source#"$repo_dir"/}" file \
        "$(dotfiles_sha256 "$source")" "${DOTFILES_BACKUP_SET:-}" 1 1 || true
      return 0
    fi
    dotfiles_backup_file "$target" 1 || return 1
  else
    existed=0
    dotfiles_backup_missing "$target" 1 || return 1
  fi
  install -D -m "$mode" "$source" "$target" || return 1
  dotfiles_state_file "$target" "${source#"$repo_dir"/}" file \
    "$(dotfiles_sha256 "$source")" "${DOTFILES_BACKUP_SET:-}" "$existed" 1 || true
}

usage() {
  cat <<'EOF'
Usage: install.sh [--dry-run] [--only-cli] [--with-openbot-server]

Applies this dotfiles repository to the current Ubuntu machine. Safe to re-run.

  -n, --dry-run  show the packages that would be purged, then exit
      --only-cli skip GUI applications and install only CLI/TUI tools and the
                 services a terminal-only machine needs (Ubuntu Server)
      --with-openbot-server
                 also install the self-hosted OpenBot server, which adds a
                 dedicated `openbot` user and a boot-time service; it is
                 installed with --only-cli too, since it is headless
  -h, --help     show this help
EOF
}

dry_run=0
only_cli=0
openbot_server=0
while [ "$#" -gt 0 ]; do
  case $1 in
    -h|--help) usage; exit 0 ;;
    -n|--dry-run) dry_run=1 ;;
    --only-cli) only_cli=1 ;;
    --with-openbot-server) openbot_server=1 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

step=preflight
trap 'printf "\ninstall.sh: %s failed (line %s). Completed steps are safe to re-run.\n" "$step" "$LINENO" >&2' ERR

# --- guards ----------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || die "run as your user, not root (apt asks for sudo when needed)"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = ubuntu ] || die "unsupported OS: ${PRETTY_NAME:-unknown} (Ubuntu only)"

# --- removals --------------------------------------------------------------
step=removals
mapfile -t remove_patterns < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/apt-remove.txt" || true)
remove_pkgs=()
for pattern in "${remove_patterns[@]}"; do
  while read -r status pkg; do
    if [ "$status" = installed ] && [ -n "$pkg" ]; then remove_pkgs+=("$pkg"); fi
  done < <(dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n' "$pattern" 2>/dev/null || true)
done
if [ "${#remove_pkgs[@]}" -gt 0 ]; then
  mapfile -t remove_pkgs < <(printf '%s\n' "${remove_pkgs[@]}" | sort -u)
fi

if [ "$dry_run" = 1 ]; then
  if [ "${#remove_pkgs[@]}" -gt 0 ]; then
    say "Would remove ${#remove_pkgs[@]} package(s): ${remove_pkgs[*]}"
  else
    say "No packages to remove."
  fi
  say "Dry run: no changes made."
  exit 0
fi

# Snapshot installed packages and system repo/key files so uninstall.sh can
# tell what this run added, including by vendor installers.
if ! dotfiles_attribution_begin; then
  say "warning: could not start attribution snapshot; uninstall.sh may not know what this run changed"
fi
trap 'dotfiles_attribution_cleanup' EXIT

if [ "${#remove_pkgs[@]}" -gt 0 ]; then
  say "Removing ${#remove_pkgs[@]} packages from packages/apt-remove.txt..."
  sudo env DEBIAN_FRONTEND=noninteractive apt-get purge -y "${remove_pkgs[@]}"
else
  say "No packages to remove."
fi

# --- packages --------------------------------------------------------------
step="apt packages"
mapfile -t packages < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/apt.txt" || true)
if [ "$only_cli" = 1 ]; then
  # apt-gui.txt names the GUI packages in apt.txt that a terminal-only machine
  # does not need; everything else (including fonts and notify-send) stays.
  mapfile -t apt_gui < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/apt-gui.txt" 2>/dev/null || true)
  cli_packages=()
  for package in "${packages[@]}"; do
    gui=0
    for gui_package in "${apt_gui[@]}"; do
      if [ "$package" = "$gui_package" ]; then gui=1; break; fi
    done
    [ "$gui" = 1 ] || cli_packages+=("$package")
  done
  packages=("${cli_packages[@]}")
fi
if [ "${#packages[@]}" -gt 0 ]; then
  say "Installing ${#packages[@]} packages from packages/apt.txt..."
  # ttf-mscorefonts-installer stops on the EULA prompt otherwise
  printf '%s\n' 'ttf-mscorefonts-installer msttcorefonts/accepted-mscorefonts-eula select true' |
    sudo debconf-set-selections
  sudo apt-get update || say "warning: some apt sources failed; continuing so the third-party repositories can be repaired"
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
else
  say "packages/apt.txt has no entries; skipping apt"
fi

dotfiles_state_init || say "warning: could not initialize the state manifest"
dotfiles_state_repo "$repo_dir" || true
# Record the install mode so the update functions know whether this machine
# wants GUI tools; a later run without --only-cli clears it again.
if [ "$only_cli" = 1 ]; then
  dotfiles_state_merge '.install={only_cli:true} | .updated_at=$now' \
    --arg now "$(dotfiles_now)" || true
else
  dotfiles_state_merge '.install={only_cli:false} | .updated_at=$now' \
    --arg now "$(dotfiles_now)" || true
fi
trap 'dotfiles_attribution_finish >/dev/null 2>&1 || true; dotfiles_backup_finish >/dev/null 2>&1 || true; dotfiles_attribution_cleanup' EXIT

# --- shell fragments -------------------------------------------------------
step="shell fragments"
bashrc_d="$HOME/.bashrc.d"
fragments=$(readlink -f "$repo_dir/bash")
bashrc_d_existed=1
if [ -L "$bashrc_d" ] && [ "$(readlink -f "$bashrc_d")" = "$fragments" ]; then
  say "~/.bashrc.d already points at $repo_dir/bash"
else
  if [ -L "$bashrc_d" ] || [ -e "$bashrc_d" ]; then
    dotfiles_backup_file "$bashrc_d" 1
    rm -rf "$bashrc_d"
  else
    bashrc_d_existed=0
    dotfiles_backup_missing "$bashrc_d" 1
  fi
  ln -s "$repo_dir/bash" "$bashrc_d"
  say "linked ~/.bashrc.d -> $repo_dir/bash"
fi
dotfiles_state_file "$bashrc_d" "bash" symlink "" "${DOTFILES_BACKUP_SET:-}" "$bashrc_d_existed" 1 || true

# --- ~/.bashrc marker block ------------------------------------------------
step="~/.bashrc marker block"
bashrc="$HOME/.bashrc"
bashrc_existed=1
if [ ! -e "$bashrc" ]; then
  bashrc_existed=0
  dotfiles_backup_missing "$bashrc"
fi
block_start='### START: User Specific Aliases and Functions ###'
block_end='### END: User Specific Aliases and Functions ###'
block_content=$(cat <<'EOF'
# Managed by install.sh from the dotfiles repo; edit ~/.bashrc.d/*.sh instead.
if [ -d "$HOME/.bashrc.d" ]; then
  for _f in "$HOME"/.bashrc.d/*.sh; do
    [ -r "$_f" ] && . "$_f"
  done
  unset _f
fi
EOF
)
if ! dotfiles_upsert_block "$bashrc" "$block_start" "$block_end" "$block_content" "$bashrc_existed"; then
  die "~/.bashrc has an unmatched marker block; fix it by hand first"
fi
say "~/.bashrc marker block is up to date"
dotfiles_state_file "$bashrc" "install.sh" marker-block \
  "$(dotfiles_sha256 "$bashrc")" "${DOTFILES_BACKUP_SET:-}" "$bashrc_existed" 1 || true

# --- ~/.profile.d fragments ------------------------------------------------
step="~/.profile.d"
profile_d="$HOME/.profile.d"
profile_fragments="$repo_dir/profile"
profile_existed=1
if [ -L "$profile_d" ] && [ "$(readlink -f "$profile_d")" = "$profile_fragments" ]; then
  say "~/.profile.d already points at $profile_fragments"
else
  if [ -L "$profile_d" ] || [ -e "$profile_d" ]; then
    dotfiles_backup_file "$profile_d" 1
    rm -rf "$profile_d"
  else
    profile_existed=0
    dotfiles_backup_missing "$profile_d" 1
  fi
  ln -s "$profile_fragments" "$profile_d"
  say "linked ~/.profile.d -> $profile_fragments"
fi
dotfiles_state_file "$profile_d" "profile" symlink "" "${DOTFILES_BACKUP_SET:-}" "$profile_existed" 1 || true

# --- ~/.profile marker block ------------------------------------------------
step="~/.profile marker block"
profile="$HOME/.profile"
profile_existed=1
if [ ! -e "$profile" ]; then
  profile_existed=0
  dotfiles_backup_missing "$profile"
fi
profile_start='### START: dotfiles login environment ###'
profile_end='### END: dotfiles login environment ###'
profile_content=$(cat <<'EOF'
# Managed by install.sh from the dotfiles repo; edit ~/.profile.d/*.sh instead.
if [ -d "$HOME/.profile.d" ]; then
  for _f in "$HOME"/.profile.d/*.sh; do
    [ -r "$_f" ] && . "$_f"
  done
  unset _f
fi
EOF
)
if ! dotfiles_upsert_block "$profile" "$profile_start" "$profile_end" "$profile_content" "$profile_existed"; then
  die "~/.profile has an unmatched marker block; fix it by hand first"
fi
say "~/.profile marker block is up to date"
dotfiles_state_file "$profile" "install.sh" marker-block \
  "$(dotfiles_sha256 "$profile")" "${DOTFILES_BACKUP_SET:-}" "$profile_existed" 1 || true

# --- ~/.gitconfig include ---------------------------------------------------
step="~/.gitconfig"
gitconfig="$HOME/.gitconfig"
gitconfig_existed=1
if [ ! -e "$gitconfig" ]; then
  gitconfig_existed=0
  dotfiles_backup_missing "$gitconfig"
fi
git_start='# >>> dotfiles managed include >>>'
git_end='# <<< dotfiles managed include <<<'
git_content=$(printf '[include]\n    path = "%s"\n' "$repo_dir/home/gitconfig")
if ! dotfiles_upsert_block "$gitconfig" "$git_start" "$git_end" "$git_content" "$gitconfig_existed"; then
  die "~/.gitconfig has an unmatched marker block; fix it by hand first"
fi
say "~/.gitconfig includes $repo_dir/home/gitconfig"
dotfiles_state_file "$gitconfig" "home/gitconfig" include-block \
  "$(dotfiles_sha256 "$repo_dir/home/gitconfig")" "${DOTFILES_BACKUP_SET:-}" "$gitconfig_existed" 1 || true

# --- ~/.config/zed ---------------------------------------------------------
step="Zed configs"
zed_config_dir="$HOME/.config/zed"
mkdir -p "$zed_config_dir"
for zed_source in "$repo_dir"/home/zed/*; do
  [ -e "$zed_source" ] || continue
  zed_target="$zed_config_dir/${zed_source##*/}"
  zed_existed=1
  if [ -L "$zed_target" ] && [ "$(readlink -f "$zed_target")" = "$(readlink -f "$zed_source")" ]; then
    say "$zed_target already points at $zed_source"
  else
    if [ -L "$zed_target" ] || [ -e "$zed_target" ]; then
      dotfiles_backup_file "$zed_target" 1
      rm -rf "$zed_target"
    else
      zed_existed=0
      dotfiles_backup_missing "$zed_target" 1
    fi
    ln -s "$zed_source" "$zed_target"
    say "linked $zed_target -> $zed_source"
  fi
  dotfiles_state_file "$zed_target" "home/zed/${zed_source##*/}" symlink "" \
    "${DOTFILES_BACKUP_SET:-}" "$zed_existed" 1 || true
done

# --- retired ~/.bash_aliases -----------------------------------------------
step="~/.bash_aliases"
aliases="$HOME/.bash_aliases"
if [ -e "$aliases" ] || [ -L "$aliases" ]; then
  dotfiles_backup_file "$aliases" 1
  rm -f "$aliases"
  say "removed ~/.bash_aliases (backup kept)"
  dotfiles_state_file "$aliases" "retired" file "" "${DOTFILES_BACKUP_SET:-}" 1 1 || true
fi

# --- dotfiles CLI and update-check timer ------------------------------------
step="dotfiles CLI"
install_tracked "$repo_dir/bin/dotfiles" "$HOME/.local/bin/dotfiles" 755

step="OpenCode config snapshot"
if [ -d "$HOME/.config/opencode" ]; then
  if dotfiles_backup_opencode; then
    say "snapshotted OpenCode configs (redacted)"
    if [ -n "${DOTFILES_BACKUP_SET:-}" ]; then
      dotfiles_state_merge '.opencode={snapshot:$path,redacted:true} | .updated_at=$now' \
        --arg path "$DOTFILES_BACKUP_SET" --arg now "$(dotfiles_now)" || true
    fi
  else
    say "warning: could not snapshot OpenCode configs"
  fi
fi

step="OpenCode config"
opencode_config_dir="$HOME/.config/opencode"
mkdir -p "$opencode_config_dir"
opencode_source="$repo_dir/home/opencode/opencode.jsonc"
opencode_target="$opencode_config_dir/opencode.jsonc"
opencode_existed=1
if [ -L "$opencode_target" ] && [ "$(readlink -f "$opencode_target")" = "$(readlink -f "$opencode_source")" ]; then
  say "$opencode_target already points at $opencode_source"
else
  if [ -L "$opencode_target" ] || [ -e "$opencode_target" ]; then
    dotfiles_backup_file "$opencode_target" 1
    rm -f "$opencode_target"
  else
    opencode_existed=0
    dotfiles_backup_missing "$opencode_target" 1
  fi
  ln -s "$opencode_source" "$opencode_target"
  say "linked $opencode_target -> $opencode_source"
fi
dotfiles_state_file "$opencode_target" "home/opencode/opencode.jsonc" symlink "" \
  "${DOTFILES_BACKUP_SET:-}" "$opencode_existed" 1 || true

step="update-check timer"
install_tracked "$repo_dir/systemd/user/dotfiles-update-check.service" \
  "$HOME/.config/systemd/user/dotfiles-update-check.service" 644
install_tracked "$repo_dir/systemd/user/dotfiles-update-check.timer" \
  "$HOME/.config/systemd/user/dotfiles-update-check.timer" 644
if systemctl --user daemon-reload &&
   systemctl --user enable dotfiles-update-check.timer >/dev/null 2>&1 &&
   systemctl --user restart dotfiles-update-check.timer >/dev/null 2>&1; then
  say "update-check timer enabled"
else
  say "warning: could not enable dotfiles-update-check.timer; run systemctl --user enable --now dotfiles-update-check.timer"
fi

# --- third-party repositories and apps -------------------------------------
# Repo-backed apps from the external list. GitKraken, Bitwarden and opencode
# are installed in the non-apt step below.
step="third-party repositories"
if [ "${ID:-}" = ubuntu ]; then
  ubuntu_codename=${UBUNTU_CODENAME:-$VERSION_CODENAME}
  ubuntu_major=${VERSION_ID%%.*}
  arch=$(dpkg --print-architecture)
  third_party=()

  # move any other source file that already declares the same URI aside, so
  # apt does not warn about duplicate targets. Backups go outside
  # sources.list.d, where apt would warn about the .bak-<timestamp> extension.
  drop_source_uri() {
    local uri=$1 keep=$2 f
    sudo install -d -m 0755 /var/backups/apt-sources
    for f in /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
      [ -e "$f" ] || continue
      [ "$f" = "$keep" ] && continue
      if grep -qF "$uri" "$f" 2>/dev/null; then
        sudo mv "$f" "/var/backups/apt-sources/${f##*/}.bak-$stamp"
      fi
    done
  }

  say "Adding third-party repositories and installing their apps..."
  sudo install -m 0755 -d /etc/apt/keyrings

  # Microsoft: VS Code and Edge share one signing key.
  if [ "$only_cli" = 0 ]; then
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/microsoft.gpg
    sudo chmod 644 /usr/share/keyrings/microsoft.gpg
    for pair in "vscode|https://packages.microsoft.com/repos/code" \
                "microsoft-edge|https://packages.microsoft.com/repos/edge-stable"; do
      name=${pair%%|*}
      uri=${pair#*|}
      sudo tee "/etc/apt/sources.list.d/$name.sources" >/dev/null <<EOF
Types: deb
URIs: $uri
Suites: stable
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/microsoft.gpg
EOF
    done
    third_party+=(code microsoft-edge-stable)
  fi

  # Google Chrome is amd64 only.
  if [ "$only_cli" = 0 ] && [ "$arch" = amd64 ]; then
    curl -fsSL https://dl.google.com/linux/linux_signing_key.pub |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/google-chrome.gpg
    sudo chmod 644 /usr/share/keyrings/google-chrome.gpg
    sudo tee /etc/apt/sources.list.d/google-chrome.sources >/dev/null <<EOF
Types: deb
URIs: https://dl.google.com/linux/chrome-stable/deb/
Suites: stable
Components: main
Architectures: amd64
Signed-By: /usr/share/keyrings/google-chrome.gpg
EOF
    third_party+=(google-chrome-stable)
  fi

  # Docker: drop conflicting distro packages first, then add the official repo.
  conflicts=()
  for pkg in docker.io docker-compose docker-compose-v2 docker-doc docker-buildx podman-docker containerd runc; do
    if dpkg-query -W "$pkg" >/dev/null 2>&1; then conflicts+=("$pkg"); fi
  done
  if [ "${#conflicts[@]}" -gt 0 ]; then
    say "Removing conflicting container packages: ${conflicts[*]}"
    sudo env DEBIAN_FRONTEND=noninteractive apt-get remove -y "${conflicts[@]}"
  fi
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg |
    sudo tee /etc/apt/keyrings/docker.asc >/dev/null
  sudo chmod 644 /etc/apt/keyrings/docker.asc
  drop_source_uri download.docker.com /etc/apt/sources.list.d/docker.sources
  sudo tee /etc/apt/sources.list.d/docker.sources >/dev/null <<EOF
Types: deb
URIs: https://download.docker.com/linux/ubuntu
Suites: $ubuntu_codename
Components: stable
Architectures: $arch
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  third_party+=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)

  # GitHub CLI: newer than the universe/ESM package.
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg |
    sudo tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  sudo chmod 644 /etc/apt/keyrings/githubcli-archive-keyring.gpg
  sudo tee /etc/apt/sources.list.d/github-cli.sources >/dev/null <<EOF
Types: deb
URIs: https://cli.github.com/packages/
Suites: stable
Components: main
Architectures: $arch
Signed-By: /etc/apt/keyrings/githubcli-archive-keyring.gpg
EOF
  third_party+=(gh)

  # Cloudflare tunnel client.
  curl -fsSL https://pkg.cloudflare.com/cloudflare-main.gpg |
    sudo tee /usr/share/keyrings/cloudflare-main.gpg >/dev/null
  sudo chmod 644 /usr/share/keyrings/cloudflare-main.gpg
  sudo tee /etc/apt/sources.list.d/cloudflared.sources >/dev/null <<EOF
Types: deb
URIs: https://pkg.cloudflare.com/cloudflared/
Suites: any
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/cloudflare-main.gpg
EOF
  third_party+=(cloudflared)

  # Cloudflare WARP client.
  if [ "$only_cli" = 0 ]; then
    curl -fsSL https://pkg.cloudflareclient.com/pubkey.gpg |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
    sudo chmod 644 /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
    sudo tee /etc/apt/sources.list.d/cloudflare-client.sources >/dev/null <<EOF
Types: deb
URIs: https://pkg.cloudflareclient.com/
Suites: $ubuntu_codename
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
EOF
    third_party+=(cloudflare-warp)
  fi

  # Slack.
  if [ "$only_cli" = 0 ]; then
    curl -fsSL https://packagecloud.io/slacktechnologies/slack/gpgkey |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/slacktechnologies_slack-archive-keyring.gpg
    sudo chmod 644 /usr/share/keyrings/slacktechnologies_slack-archive-keyring.gpg
    sudo tee /etc/apt/sources.list.d/slack.sources >/dev/null <<EOF
Types: deb
URIs: https://packagecloud.io/slacktechnologies/slack/debian/
Suites: jessie
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/slacktechnologies_slack-archive-keyring.gpg
EOF
    third_party+=(slack-desktop)
  fi

  # Spotify.
  if [ "$only_cli" = 0 ]; then
    drop_source_uri repository.spotify.com /etc/apt/sources.list.d/spotify.sources
    curl -fsSL https://download.spotify.com/debian/pubkey_5384CE82BA52C83A.gpg |
      sudo gpg --dearmor --yes -o /etc/apt/keyrings/spotify.gpg
    sudo chmod 644 /etc/apt/keyrings/spotify.gpg
    sudo tee /etc/apt/sources.list.d/spotify.sources >/dev/null <<EOF
Types: deb
URIs: https://repository.spotify.com/
Suites: stable
Components: non-free
Architectures: $arch
Signed-By: /etc/apt/keyrings/spotify.gpg
EOF
    third_party+=(spotify-client)
  fi

  # Steam needs i386 and is amd64 only.
  if [ "$only_cli" = 0 ] && [ "$arch" = amd64 ]; then
    curl -fsSL https://repo.steampowered.com/steam/archive/stable/steam.gpg |
      sudo tee /usr/share/keyrings/steam.gpg >/dev/null
    sudo chmod 644 /usr/share/keyrings/steam.gpg
    sudo tee /etc/apt/sources.list.d/steam-stable.sources >/dev/null <<EOF
Types: deb
URIs: https://repo.steampowered.com/steam/
Suites: stable
Components: steam
Architectures: amd64 i386
Signed-By: /usr/share/keyrings/steam.gpg
EOF
    i386_added=0
    if ! dpkg --print-foreign-architectures | grep -qx i386; then i386_added=1; fi
    sudo dpkg --add-architecture i386
    dotfiles_state_merge '
      .schema = 2 |
      .attribution = ((.attribution // {}) | .tweaks = ((.tweaks // {}) |
        .i386_arch_added = (if .i386_arch_added == null then ($added == "1") else .i386_arch_added end))) |
      .updated_at=$now
    ' --arg added "$i386_added" --arg now "$(dotfiles_now)" || true
    third_party+=(steam-launcher)
  fi

  # Bruno (amd64 only). Its vendor key URL has been returning 404, so the same
  # key is fetched from the keyserver by fingerprint when that happens.
  if [ "$only_cli" = 0 ] && [ "$arch" = amd64 ]; then
    if ! curl -fsSL https://debian.usebruno.com/bruno-archive-keyring.gpg |
         sudo gpg --dearmor --yes -o /etc/apt/keyrings/bruno.gpg 2>/dev/null; then
      # the vendor URL 404s; Ubuntu's keyserver carries the same key with its UID
      curl -fsSL "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0xE598552E09C999055FEFA7159FA6017ECABE0266" |
        sudo gpg --dearmor --yes -o /etc/apt/keyrings/bruno.gpg
    fi
    sudo chmod 644 /etc/apt/keyrings/bruno.gpg
    drop_source_uri debian.usebruno.com /etc/apt/sources.list.d/bruno.sources
    sudo tee /etc/apt/sources.list.d/bruno.sources >/dev/null <<EOF
Types: deb
URIs: https://debian.usebruno.com/
Suites: bruno
Components: stable
Architectures: amd64
Signed-By: /etc/apt/keyrings/bruno.gpg
EOF
    third_party+=(bruno)
  fi

  # TablePlus: its repo path follows the Ubuntu major version.
  if [ "$only_cli" = 0 ]; then
    drop_source_uri deb.tableplus.com /etc/apt/sources.list.d/tableplus.sources
    curl -fsSL https://deb.tableplus.com/apt.tableplus.com.gpg.key |
      sudo gpg --dearmor --yes -o /usr/share/keyrings/tableplus-archive-keyring.gpg
    sudo chmod 644 /usr/share/keyrings/tableplus-archive-keyring.gpg
    sudo tee /etc/apt/sources.list.d/tableplus.sources >/dev/null <<EOF
Types: deb
URIs: https://deb.tableplus.com/debian/$ubuntu_major/
Suites: tableplus
Components: main
Architectures: $arch
Signed-By: /usr/share/keyrings/tableplus-archive-keyring.gpg
EOF
    third_party+=(tableplus)
  fi

  # ArtCraft: launcher and Craft apps, updated by apt like everything else.
  if [ "$only_cli" = 0 ]; then
    sudo curl -fsSL https://getartcraft.com/keys/artcraft.gpg -o /etc/apt/keyrings/artcraft.gpg
    sudo chmod 644 /etc/apt/keyrings/artcraft.gpg
    sudo curl -fsSL https://getartcraft.com/apt/artcraft.sources -o /etc/apt/sources.list.d/artcraft.sources
    third_party+=(anicraft artcraft-launcher craft-anything deckcraft effectcraft gridcraft pdfcraft photocraft vectorcraft wordcraft)
  fi

  # Ghostty lives in a PPA.
  if [ "$only_cli" = 0 ]; then
    if ! command -v add-apt-repository >/dev/null 2>&1; then
      sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y software-properties-common
    fi
    sudo add-apt-repository -y ppa:mkasberg/ghostty-ubuntu >/dev/null
    third_party+=(ghostty)
  fi

  sudo apt-get update
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "${third_party[@]}"

  # Docker post-install: non-root use requires a fresh login session.
  sudo systemctl enable --now docker
  sudo groupadd --force docker
  docker_group_added=0
  if ! id -nG "$USER" 2>/dev/null | tr ' ' '\n' | grep -qx docker; then docker_group_added=1; fi
  sudo usermod -aG docker "$USER"
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .tweaks = ((.tweaks // {}) |
      .docker_group_added = (if .docker_group_added == null then ($added == "1") else .docker_group_added end))) |
    .updated_at=$now
  ' --arg added "$docker_group_added" --arg now "$(dotfiles_now)" || true
  if [ -d "$HOME/.docker" ]; then
    sudo chown -R "$USER:$(id -gn)" "$HOME/.docker"
    sudo chmod -R g+rwx "$HOME/.docker"
  fi

  # json-file logs grow without bound by default. An existing daemon.json is
  # left alone, so a hand-written config keeps its own logging settings.
  if [ ! -e /etc/docker/daemon.json ]; then
    sudo install -d -m 0755 /etc/docker
    sudo tee /etc/docker/daemon.json >/dev/null <<'EOF'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
EOF
    if sudo systemctl restart docker; then
      say "Docker log rotation enabled (10m per file, 3 files)"
    else
      say "warning: could not restart docker; log rotation applies on its next start"
    fi
  else
    say "Docker log rotation: /etc/docker/daemon.json exists, left unchanged"
  fi
else
  say "Skipping third-party apps: their repositories are Ubuntu-specific"
fi

# --- developer and user tools (non-apt) ------------------------------------
step="developer and user tools"
say "Installing developer and user tools..."

# nvm: resolve the latest release first, since the install script URL is versioned.
dotfiles_attribution_spy nvm cli "$HOME/.nvm" || true
nvm_tag=$(curl -sIL --max-time 20 -o /dev/null -w '%{url_effective}' https://github.com/nvm-sh/nvm/releases/latest | sed 's|.*/tag/||')
[ -n "$nvm_tag" ] || die "could not resolve the latest nvm release"
curl -fsSL "https://raw.githubusercontent.com/nvm-sh/nvm/$nvm_tag/install.sh" | bash
export NVM_DIR="$HOME/.nvm"
# shellcheck disable=SC1091
. "$NVM_DIR/nvm.sh"
nvm install --lts
nvm alias default 'lts/*'
nvm install-latest-npm

dotfiles_attribution_spy bun cli "$HOME/.bun" || true
curl -fsSL https://bun.sh/install | bash
export PATH="$HOME/.bun/bin:$PATH"

# git-removed-branches is a Node CLI; Bun owns the global package install.
step="git-removed-branches"
dotfiles_attribution_spy git-removed-branches cli \
  "$HOME/.bun/bin/git-removed-branches" \
  "$HOME/.bun/install/global/node_modules/git-removed-branches" || true
bun install -g git-removed-branches
dotfiles_state_tool git-removed-branches "$(git-removed-branches --version 2>/dev/null)" bun || true

# Laravel Cloud CLI is also a Node CLI, so Bun installs it globally too.
step="laravel cloud cli"
dotfiles_attribution_spy laravel-cloud-cli cli \
  "$HOME/.bun/bin/cloud" \
  "$HOME/.bun/install/global/node_modules/@laravel/cloud-cli" || true
bun install -g @laravel/cloud-cli
dotfiles_state_tool laravel-cloud-cli "$(cloud --version 2>/dev/null)" bun || true

# lerd also provides the composer shim used by its containers
dotfiles_attribution_spy lerd cli \
  "$HOME/.local/bin/lerd" "$HOME/.local/bin/lerd-tray" "$HOME/.local/share/lerd" || true
curl -fsSL https://lerd.sh/install.sh | bash

# Go and Rust come from lerd's bundled mise, the runtimes its Go and Rust
# framework sites look for, so lerd installs and pins them instead of apt or
# rustup. bash/00-env.sh puts mise's shims on PATH.
step="lerd go and rust"
lerd_bin=$(command -v lerd || printf '%s\n' "$HOME/.local/bin/lerd")
for runtime in go rust; do
  if "$lerd_bin" runtime:install "$runtime"; then
    say "lerd: $runtime installed"
  else
    say "warning: could not install $runtime through lerd; run: lerd runtime:install $runtime"
  fi
done

dotfiles_attribution_spy opencode-cli cli "$HOME/.opencode" || true
curl -fsSL https://opencode.ai/v2/install | bash

# ttt: one Go binary; its installer writes ~/.local/bin/ttt on Linux and needs
# no root. Pass the tag from the release redirect so the installer skips its
# GitHub API lookup, which is rate limited.
step=ttt
dotfiles_attribution_spy ttt cli "$HOME/.local/bin/ttt" || true
ttt_tag=$(curl -s -o /dev/null -D - --max-time 20 \
    https://github.com/eugenioenko/ttt/releases/latest 2>/dev/null |
  sed -n 's#.*/releases/tag/\([^/[:space:]]*\).*#\1#p' | head -n1)
curl -sSfL https://raw.githubusercontent.com/eugenioenko/ttt/main/install.sh | sh -s -- "$ttt_tag"

# GUI editors and desktop clients: skipped on a CLI-only machine.
if [ "$only_cli" = 0 ]; then
  # Zed editor: the official script unpacks it into ~/.local and links `zed`.
  dotfiles_attribution_spy zed gui \
    "$HOME/.local/zed.app" "$HOME/.local/bin/zed" \
    "$HOME/.local/share/applications/dev.zed.Zed.desktop" || true
  curl -f https://zed.dev/install.sh | sh

  gui_pkgs_before=$(mktemp) || gui_pkgs_before=
  if [ -n "$gui_pkgs_before" ]; then
    dotfiles_installed_packages > "$gui_pkgs_before" || true
  fi
  arch=$(dpkg --print-architecture)
  tmpdir=$(mktemp -d)

  # opencode desktop: the latest API URL redirects to the current versioned .deb
  if [ "$arch" = amd64 ] || [ "$arch" = arm64 ]; then
    curl -fsSL "https://opencode.ai/update/api/latest/desktop/opencode/opencode-desktop-linux-$arch.deb" -o "$tmpdir/opencode-desktop.deb"
    opencode_sha=$(dotfiles_opencode_deb_sha256 "$arch")
    if [ -z "$opencode_sha" ]; then
      say "warning: opencode desktop checksum unavailable; continuing"
    elif ! dotfiles_verify_sha256 "$tmpdir/opencode-desktop.deb" "$opencode_sha"; then
      die "opencode desktop checksum mismatch"
    fi
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$tmpdir/opencode-desktop.deb"
  fi

  # GitKraken has no apt repo; install the current .deb like update-dev-tools does
  if [ "$arch" = amd64 ]; then
    curl -fsSL https://release.gitkraken.com/linux/gitkraken-amd64.deb -o "$tmpdir/gitkraken.deb"
    sudo dpkg -i "$tmpdir/gitkraken.deb"
  fi

  # Bitwarden has no apt repo either, and publishes the desktop app as a
  # GitHub release .deb (amd64 only). apt resolves the .deb's dependencies.
  if [ "$arch" = amd64 ]; then
    step=Bitwarden
    if bitwarden_release=$(dotfiles_bitwarden_release); then
      bitwarden_url=${bitwarden_release#* }
      curl -fsSL "$bitwarden_url" -o "$tmpdir/bitwarden.deb"
      sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$tmpdir/bitwarden.deb"
    else
      say "warning: could not resolve the Bitwarden release; update-dev-tools will retry it"
    fi
  fi
  rm -rf "$tmpdir"
  if [ -n "$gui_pkgs_before" ]; then
    dotfiles_attribution_record_gui_since "$gui_pkgs_before" || true
    rm -f "$gui_pkgs_before"
  fi
fi

dotfiles_attribution_spy herdr cli "$HOME/.local/bin/herdr" || true
curl -fsSL https://herdr.dev/install.sh | sh
if [ "$only_cli" = 0 ]; then
  dotfiles_attribution_spy herdr-app gui \
    "$HOME/.local/share/herdr-app" "$HOME/.local/bin/herdr-app" \
    "$HOME/.local/bin/herdr-core" "$HOME/.local/bin/hc" \
    "$HOME/.local/share/applications/herdr-app.desktop" \
    "$HOME/.local/share/icons/hicolor/scalable/apps/herdr-app.svg" || true
  curl -fsSL https://releases.herdr.dev/app/install.sh | sh
fi

# herdr plugins: the CLI installs from GitHub, so a rerun is skipped for an
# entry already present in `herdr plugin list`. A failed plugin is reported and
# does not stop the rest of the install.
step="herdr plugins"
if command -v herdr >/dev/null 2>&1; then
  mapfile -t herdr_plugins < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/herdr-plugins.txt" || true)
  herdr_installed=$(herdr plugin list --json 2>/dev/null || true)
  for herdr_plugin in "${herdr_plugins[@]}"; do
    if printf '%s' "$herdr_installed" |
      jq -e --arg repo "$herdr_plugin" \
        '.result.plugins[]? | select(.source.kind == "github" and (.source.owner + "/" + .source.repo) == $repo)' \
        >/dev/null 2>&1; then
      say "herdr plugin $herdr_plugin already installed"
    elif herdr plugin install "$herdr_plugin" --yes; then
      say "herdr plugin $herdr_plugin installed"
      herdr_plugin_path=$(herdr plugin list --json 2>/dev/null | jq -r --arg repo "$herdr_plugin" \
        '.result.plugins[]? | select(.source.kind == "github" and (.source.owner + "/" + .source.repo) == $repo) | .source.managed_path // empty' 2>/dev/null | head -n 1)
      if [ -n "$herdr_plugin_path" ]; then
        dotfiles_state_artifact "herdr-plugin:$herdr_plugin" cli 0 "$herdr_plugin_path" || true
      fi
    else
      say "warning: herdr plugin $herdr_plugin failed to install; continuing"
    fi
  done
else
  say "warning: herdr CLI not found; skipping plugins"
fi

# herdr config: the automatic-rename plugin names tabs, but herdr's new-tab
# prompt defaults on, and a name typed there counts as a manual rename, which
# opts that tab out of automatic naming. Turn it off while leaving the rest of
# the user's config (theme, keys, ...) untouched.
step="herdr config"
herdr_config="${HERDR_CONFIG_PATH:-$HOME/.config/herdr/config.toml}"
if command -v herdr >/dev/null 2>&1; then
  herdr_config_existed=1
  if [ ! -e "$herdr_config" ]; then
    herdr_config_existed=0
    dotfiles_backup_missing "$herdr_config" 1 || true
  fi
  if dotfiles_toml_ensure_bool "$herdr_config" ui prompt_new_tab_name false "$herdr_config_existed"; then
    say "herdr: new-tab name prompt disabled"
    dotfiles_state_file "$herdr_config" "install.sh" toml-key \
      "$(dotfiles_sha256 "$herdr_config")" "${DOTFILES_BACKUP_SET:-}" "$herdr_config_existed" 1 || true
    if ! herdr config check >/dev/null 2>&1; then
      say "warning: herdr config check reported a problem; run: herdr config check"
    elif herdr server reload-config >/dev/null 2>&1; then
      say "herdr config reloaded"
    else
      say "herdr config applies on the next herdr start"
    fi
  else
    say "warning: could not update $herdr_config; set [ui] prompt_new_tab_name = false by hand"
  fi
else
  say "warning: herdr CLI not found; skipping config"
fi

# herdr automatic-rename settings: one tab number ("[3] lazygit"), agent tabs
# named after the real program, and no sidebar topics. See the config's header.
step="herdr rename config"
install_tracked "$repo_dir/home/herdr-automatic-rename/config.sh" \
  "$HOME/.config/herdr-automatic-rename/config.sh" 644

# WinBox, Ventoy, XStreamingDesktop, RSCode and OpenBot desktop are GUI apps,
# skipped on a CLI-only machine. The fragment owns the download helpers so this
# install and update-user-tools share one code path.
# shellcheck source=bash/10-aliases.sh
. "$repo_dir/bash/10-aliases.sh"
if [ "$only_cli" = 0 ]; then
  # WinBox: a zip from MikroTik, no package manager.
  step=WinBox
  dotfiles_attribution_spy winbox gui \
    "$HOME/Applications/WinBox" "$HOME/Applications/WinBox.version" \
    "$HOME/.local/share/applications/winbox.desktop" || true
  if ! _uut_winbox_install_latest; then
    say "warning: WinBox install failed; update-user-tools will retry it"
  fi

  # Ventoy: a SourceForge tarball with the GUI and CLI, no package manager.
  step=Ventoy
  dotfiles_attribution_spy ventoy gui \
    "$HOME/Applications/Ventoy" "$HOME/.local/share/applications/ventoy.desktop" || true
  if ! _uut_ventoy_install_latest; then
    say "warning: Ventoy install failed; update-user-tools will retry it"
  fi

  # XStreamingDesktop: a GitHub AppImage, also owned by update-user-tools.
  step=XStreamingDesktop
  dotfiles_attribution_spy xstreaming gui \
    "$HOME/Applications/XStreamingDesktop" \
    "$HOME/.local/share/applications/xstreaming.desktop" || true
  if ! _uut_xstreaming_install_latest; then
    say "warning: XStreaming install failed; update-user-tools will retry it"
  fi

  # RSCode: a GitHub AppImage, also owned by update-user-tools.
  step=RSCode
  dotfiles_attribution_spy rscode gui \
    "$HOME/Applications/RSCode" "$HOME/.local/share/applications/rscode.desktop" || true
  if ! _uut_rscode_install_latest; then
    say "warning: RSCode install failed; update-user-tools will retry it"
  fi

  # Obsidian: a GitHub AppImage, also owned by update-user-tools.
  step=Obsidian
  dotfiles_attribution_spy obsidian gui \
    "$HOME/Applications/Obsidian" \
    "$HOME/.local/share/applications/obsidian.desktop" || true
  if ! _uut_obsidian_install_latest; then
    say "warning: Obsidian install failed; update-user-tools will retry it"
  fi

  # OpenBot desktop: a GitHub AppImage, also owned by update-user-tools. It
  # writes its own launcher on first start; the AppArmor profile it needs on
  # Ubuntu 23.10+ is installed from the image before then.
  step="OpenBot desktop"
  dotfiles_attribution_spy openbot-desktop gui \
    "$HOME/Applications/OpenBot" \
    "$HOME/.local/share/applications/openbot.desktop" || true
  sudo -v || say "warning: sudo is unavailable; the OpenBot AppArmor profile may not install"
  if ! _uut_openbot_install_latest; then
    say "warning: OpenBot install failed; update-user-tools will retry it"
  fi
  if [ -x "$(dotfiles_openbot_desktop_app)" ]; then
    dotfiles_state_tool openbot-desktop "$(dotfiles_openbot_version "$(dotfiles_openbot_desktop_app)")" || true
  fi
fi

# OpenBot server: opt-in, because it adds a boot-time service and about twenty
# packages. The vendor installer keeps its `openbot` user and the signed-in
# account across a re-run; update-user-tools keeps an installed server current.
if [ "$openbot_server" = 1 ]; then
  step="OpenBot server"
  dotfiles_attribution_spy openbot-server server \
    /opt/OpenBot /usr/local/bin/openbot /etc/systemd/system/openbot.service || true
  server_pkgs_before=$(mktemp) || server_pkgs_before=
  if [ -n "$server_pkgs_before" ]; then
    dotfiles_installed_packages > "$server_pkgs_before" || true
  fi
  if ! _uut_openbot_server_install_latest; then
    say "warning: OpenBot server install failed; rerun install.sh --with-openbot-server"
  fi
  if [ -n "$server_pkgs_before" ]; then
    dotfiles_attribution_record_server_since "$server_pkgs_before" || true
    rm -f "$server_pkgs_before"
  fi
  if dotfiles_openbot_server_installed; then
    dotfiles_state_tool openbot-server "$(dotfiles_openbot_server_version)" || true
  fi
fi

# PIA VPN: an official .run installer, also owned by update-user-tools.
if [ "$only_cli" = 0 ]; then
  step="PIA VPN"
  dotfiles_attribution_spy pia gui \
    /opt/piavpn /usr/local/bin/piactl /usr/share/applications/piavpn.desktop || true
  pia_pkgs_before=$(mktemp) || pia_pkgs_before=
  if [ -n "$pia_pkgs_before" ]; then
    dotfiles_installed_packages > "$pia_pkgs_before" || true
  fi
  if ! _uut_pia_install_latest; then
    say "warning: PIA install failed; update-user-tools will retry it"
  fi
  if [ -n "$pia_pkgs_before" ]; then
    dotfiles_attribution_record_gui_since "$pia_pkgs_before" || true
    rm -f "$pia_pkgs_before"
  fi
fi

# PIA + Lerd: PIA's resolver and lerd both want 127.0.0.1:5300, and lerd's
# watcher overwrites the tunnel interface's DNS after connect. Install the
# helper that re-asserts PIA's tunnel DNS, and pin the PIA zone in lerd's DNS
# config so its API host is not lost to UDP DNS poisoning.
step="PIA + Lerd DNS"
if [ "$only_cli" = 0 ] && [ -x /opt/piavpn/bin/piactl ] &&
   { command -v lerd >/dev/null 2>&1 || [ -d "$HOME/.local/share/lerd" ]; }; then
  install_tracked "$repo_dir/bin/pia-dns-helper.sh" "$HOME/.local/bin/pia-dns-helper.sh" 755
  install_tracked "$repo_dir/systemd/user/pia-dns-helper.service" \
    "$HOME/.config/systemd/user/pia-dns-helper.service" 644

  pia_ips=$(curl -fsSL --max-time 8 -H 'accept: application/dns-json' \
      'https://cloudflare-dns.com/dns-query?name=api.privateinternetaccess.com&type=A' 2>/dev/null |
    grep -oE '"data":"[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+"' | cut -d'"' -f4 |
    sort -u || true)
  if [ -n "$pia_ips" ]; then
    pia_conf="$HOME/.local/share/lerd/dnsmasq/99-pia.conf"
    # lerd's own resolver takes one address per line; dnsmasq's slash-joined
    # form is silently ignored.
    pia_pin=$(printf '%s\n' "$pia_ips" | sed 's#^#address=/privateinternetaccess.com/#')
    if [ "$(cat "$pia_conf" 2>/dev/null)" != "$pia_pin" ]; then
      pia_conf_existed=1
      if [ -e "$pia_conf" ] || [ -L "$pia_conf" ]; then
        dotfiles_backup_file "$pia_conf" 1 || true
      else
        pia_conf_existed=0
        dotfiles_backup_missing "$pia_conf" 1 || true
      fi
      mkdir -p "${pia_conf%/*}"
      printf '%s\n' "$pia_pin" >"$pia_conf"
      dotfiles_state_file "$pia_conf" "install.sh" file \
        "$(dotfiles_sha256 "$pia_conf")" "${DOTFILES_BACKUP_SET:-}" "$pia_conf_existed" 1 || true
      if systemctl --user is-active --quiet lerd-dns; then
        systemctl --user restart lerd-dns ||
          say "warning: could not restart lerd-dns; the PIA zone pin applies on its next start"
      fi
    fi
  else
    say "warning: could not resolve the PIA zone; lerd DNS pin left unchanged"
  fi

  if [ -n "$(command -v resolvectl)" ] &&
     sudo -n -l "$(command -v resolvectl)" >/dev/null 2>&1; then
    if systemctl --user daemon-reload &&
       systemctl --user enable pia-dns-helper >/dev/null 2>&1 &&
       systemctl --user restart pia-dns-helper >/dev/null 2>&1; then
      say "PIA + Lerd DNS helper enabled."
    else
      say "warning: could not start pia-dns-helper; run: systemctl --user enable --now pia-dns-helper"
    fi
  else
    say "warning: passwordless resolvectl is unavailable; pia-dns-helper not started"
  fi
fi

# Global AI/agent skills. ~/.agents/skills holds the single copy, which
# OpenCode, Codex, Cursor and the other universal agents read directly. Add an
# --agent entry only for an installed harness with its own global skills
# directory. Passing --agent also keeps -y from falling back to every known
# agent when no installed agent is detected.
step="global skills"
skills_attr_before=$(mktemp) || skills_attr_before=
if [ -n "$skills_attr_before" ]; then
  for skill_attr_dir in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
    if [ -d "$skill_attr_dir" ]; then
      find "$skill_attr_dir" -mindepth 1 -maxdepth 1 -printf '%p\n' 2>/dev/null || true
    fi
  done | sort -u > "$skills_attr_before"
fi
skill_agents=(-a opencode)
if command -v claude >/dev/null 2>&1; then
  skill_agents+=(-a claude-code)
fi
while IFS= read -r skill_source; do
  case $skill_source in ''|'#'*) continue ;; esac
  bunx skills add "$skill_source" -g -s '*' -y "${skill_agents[@]}"
done < "$repo_dir/packages/skills.txt"

# `skills add` never deletes a skill removed upstream, so prune the ones listed
# in packages/skills-remove.txt. update-dev-tools prunes them too.
dotfiles_prune_skills "$repo_dir"

if [ -n "$skills_attr_before" ]; then
  while IFS= read -r skill_attr_path; do
    [ -n "$skill_attr_path" ] || continue
    if grep -qxF "$skill_attr_path" "$skills_attr_before"; then continue; fi
    dotfiles_state_artifact "skill:$(basename "$skill_attr_path")" cli 0 "$skill_attr_path" || true
  done < <(
    for skill_attr_dir in "$HOME/.agents/skills" "$HOME/.claude/skills"; do
      if [ -d "$skill_attr_dir" ]; then
        find "$skill_attr_dir" -mindepth 1 -maxdepth 1 -printf '%p\n' 2>/dev/null || true
      fi
    done | sort -u
  )
  rm -f "$skills_attr_before"
fi

# Impeccable ships its own CLI: it installs the OpenCode skill and the
# /impeccable command together. The generic skills list used to install only
# the skill into ~/.agents, so remove that copy before the official install.
step=Impeccable
dotfiles_attribution_spy impeccable cli \
  "$HOME/.agents/skills/impeccable" \
  "$HOME/.config/opencode/skills/impeccable" \
  "$HOME/.config/opencode/commands/impeccable.md" || true
if [ -f "$HOME/.agents/skills/impeccable/SKILL.md" ]; then
  bunx skills remove -g -y impeccable >/dev/null 2>&1 || true
fi
if [ -f "$HOME/.config/opencode/skills/impeccable/SKILL.md" ]; then
  timeout 600 bunx impeccable@latest update -y --global
else
  bunx impeccable@latest install -y --global --providers=opencode
fi

dotfiles_attribution_finish || say "warning: could not finish attribution snapshot"
say "Developer and user tools installed."

dotfiles_state_last_run install || true
step="post-install summary"
say ""
say "Done. Installed state: ~/.local/state/dotfiles/state.json"
if ! "$HOME/.local/bin/dotfiles" post-install; then
  say "See docs/post-install.md for the remaining manual steps."
fi
