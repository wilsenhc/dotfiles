#!/usr/bin/env bash
# Undo what install.sh installed and configured on this machine, using the
# state manifest, backup sets, and recorded attribution. Safe to re-run after
# a failure.
set -Eeuo pipefail

repo_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

say() { printf '%s\n' "$*"; }
die() { printf 'uninstall.sh: %s\n' "$*" >&2; exit 1; }

# shellcheck source=lib/dotfiles.sh
. "$repo_dir/lib/dotfiles.sh"

usage() {
  cat <<'EOF'
Usage: uninstall.sh [--dry-run] [--yes] [--keep-cli] [--keep-openbot-server]

Removes what install.sh installed and configured on this machine. Uses the
state manifest, backup sets, and attribution; refuses when no state exists.
Keeps runtime data, credentials, backup sets and this repository checkout.

  -n, --dry-run  show the full removal/restore plan, then exit
  -y, --yes      skip the confirmation prompt (required when not a TTY)
      --keep-cli leave the install.sh --only-cli footprint (CLI/TUI tools,
                 shell/profile config, dotfiles CLI, state and update timer)
      --keep-openbot-server
                 leave an installed OpenBot server (service, user and data)
  -h, --help     show this help
EOF
}

dry_run=0
assume_yes=0
keep_cli=0
keep_openbot_server=0
while [ "$#" -gt 0 ]; do
  case $1 in
    -h|--help) usage; exit 0 ;;
    -n|--dry-run) dry_run=1 ;;
    -y|--yes) assume_yes=1 ;;
    --keep-cli) keep_cli=1 ;;
    --keep-openbot-server) keep_openbot_server=1 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
  shift
done

# --- guards ----------------------------------------------------------------
[ "$(id -u)" -ne 0 ] || die "run as your user, not root (sudo is used when needed)"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = ubuntu ] || die "unsupported OS: ${PRETTY_NAME:-unknown} (Ubuntu only)"
command -v jq >/dev/null 2>&1 || die "jq is required to read the state manifest"
[ -f "$DOTFILES_STATE_FILE" ] || die "no state manifest at $DOTFILES_STATE_FILE; run install.sh first so the manifest exists"

SEP=$'\x1f'
legacy_mode=0
if jq -e '((.schema // 1) < 2) or (.attribution == null) or (.attribution.legacy == true)' \
  "$DOTFILES_STATE_FILE" >/dev/null 2>&1; then
  legacy_mode=1
fi

# Never prune backups while uninstalling: the earliest backup sets may hold the
# pre-install originals we need to restore.
export DOTFILES_BACKUP_NO_PRUNE=1

# --- plan storage ----------------------------------------------------------
declare -a plan_restore_user=()
declare -a plan_remove_user=()
declare -a plan_strip_blocks=()
declare -a plan_toml_keys=()
declare -a plan_artifacts=()
declare -a plan_packages=()
declare -a plan_skipped_packages=()
declare -a plan_system_entries=()
declare -a plan_warnings=()
declare -a plan_units=()
plan_openbot_server=0

declare -A planned_remove_pkg=()
declare -A seen_system_paths=()
declare -A gui_pkg_names=()
declare -A server_pkg_names=()
declare -A attributed_pkg_names=()
declare -A rc_removed_tools=()

add_warning() {
  plan_warnings+=("$*")
}

# --- files and marker blocks ----------------------------------------------
is_gui_managed_path() {
  case $1 in
    "$HOME/.config/zed/"*|\
    "$HOME/.local/bin/pia-dns-helper.sh"|\
    "$HOME/.config/systemd/user/pia-dns-helper.service"|\
    "$HOME/.local/share/lerd/dnsmasq/99-pia.conf")
      return 0 ;;
  esac
  return 1
}

# Locate the pre-install state of a user path: restore <backup>, created,
# missing (had a backup but it is gone), or unknown.
origin_for_target() {
  local target=$1 manifest set entry existed rel
  if [ -d "$DOTFILES_BACKUP_DIR" ]; then
    while IFS= read -r manifest; do
      [ -n "$manifest" ] || continue
      set=${manifest%/manifest.json}
      entry=$(jq -c --arg t "$target" \
        '[.entries[]? | select(.target == $t and .restore != false)][0] // empty' \
        "$manifest" 2>/dev/null) || entry=
      [ -n "$entry" ] || continue
      existed=$(jq -r '.existed' <<<"$entry" 2>/dev/null) || existed=
      if [ "$existed" = true ]; then
        rel=$(jq -r '.backup // ""' <<<"$entry" 2>/dev/null) || rel=
        if [ -n "$rel" ] && { [ -e "$set/$rel" ] || [ -L "$set/$rel" ]; }; then
          printf 'restore%s%s\n' "$SEP" "$set/$rel"
        else
          printf 'missing%s\n' "$SEP"
        fi
      else
        printf 'created%s\n' "$SEP"
      fi
      return 0
    done < <(find "$DOTFILES_BACKUP_DIR" -mindepth 2 -maxdepth 2 -name manifest.json \
      -print 2>/dev/null | sort)
  fi

  existed=$(jq -r --arg t "$target" \
    'if (.attribution.origin // {}) | has($t) then .attribution.origin[$t] else empty end' \
    "$DOTFILES_STATE_FILE" 2>/dev/null) || existed=
  if [ "$existed" = false ]; then
    printf 'created%s\n' "$SEP"
    return 0
  fi
  if [ "$existed" = true ]; then
    set=$(jq -r --arg t "$target" '.attribution.origin_backup[$t] // empty' \
      "$DOTFILES_STATE_FILE" 2>/dev/null) || set=
    if [ -n "$set" ] && [ -d "$set" ]; then
      case $target in
        "$HOME"/*) rel=${target#"$HOME"/} ;;
        *) rel="_root$target" ;;
      esac
      if [ -e "$set/$rel" ] || [ -L "$set/$rel" ]; then
        printf 'restore%s%s\n' "$SEP" "$set/$rel"
        return 0
      fi
    fi
  fi
  printf 'unknown%s\n' "$SEP"
}

add_restore_or_remove() {
  local target=$1 action=$2 backup=$3
  case $action in
    restore)
      plan_restore_user+=("$target$SEP$backup")
      ;;
    created)
      plan_remove_user+=("$target")
      ;;
    missing)
      plan_remove_user+=("$target")
      add_warning "original backup for $target is missing or pruned; removing the installer copy without restoring"
      ;;
    *)
      plan_remove_user+=("$target")
      add_warning "original state for $target is unknown; removing the installer copy without restoring"
      ;;
  esac
}

plan_marker_block() {
  local target=$1 start end action origin_existed=1
  case $target in
    "$HOME/.bashrc")
      start='### START: User Specific Aliases and Functions ###'
      end='### END: User Specific Aliases and Functions ###' ;;
    "$HOME/.profile")
      start='### START: dotfiles login environment ###'
      end='### END: dotfiles login environment ###' ;;
    "$HOME/.gitconfig")
      start='# >>> dotfiles managed include >>>'
      end='# <<< dotfiles managed include <<<' ;;
    *)
      add_warning "unknown marker-block target $target; left unchanged"
      return 0 ;;
  esac
  [ -f "$target" ] || return 0
  if ! grep -qxF "$start" "$target" || ! grep -qxF "$end" "$target"; then
    add_warning "marker block not found in $target; left unchanged"
    return 0
  fi
  IFS=$SEP read -r action _ <<<"$(origin_for_target "$target")"
  if [ "$action" = created ]; then origin_existed=0; fi
  plan_strip_blocks+=("$target$SEP$start$SEP$end$SEP$origin_existed")
}

plan_symlink() {
  local target=$1 source=$2 expected action backup
  if [ ! -L "$target" ]; then
    if [ -e "$target" ]; then
      add_warning "$target is no longer a symlink; leaving the customised path in place"
    fi
    return 0
  fi
  expected="$repo_dir/$source"
  if [ -e "$expected" ] && [ "$(readlink -f "$target")" != "$(readlink -f "$expected")" ]; then
    add_warning "$target points elsewhere; leaving the customised symlink in place"
    return 0
  fi
  IFS=$SEP read -r action backup <<<"$(origin_for_target "$target")"
  add_restore_or_remove "$target" "$action" "$backup"
}

plan_regular_file() {
  local target=$1 sha=$2 cur action backup
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then return 0; fi
  if [ -L "$target" ] || [ ! -f "$target" ]; then
    add_warning "$target is no longer the installed file; leaving the customised path in place"
    return 0
  fi
  if [ -n "$sha" ]; then
    cur=$(dotfiles_sha256 "$target") || cur=
    if [ "$cur" != "$sha" ]; then
      add_warning "$target was modified since install; leaving it in place"
      return 0
    fi
  fi
  IFS=$SEP read -r action backup <<<"$(origin_for_target "$target")"
  add_restore_or_remove "$target" "$action" "$backup"
}

plan_retired_file() {
  local target=$1 action backup
  if [ -e "$target" ] || [ -L "$target" ]; then
    add_warning "$target exists again; leaving it instead of restoring the retired backup"
    return 0
  fi
  IFS=$SEP read -r action backup <<<"$(origin_for_target "$target")"
  case $action in
    restore) plan_restore_user+=("$target$SEP$backup") ;;
    missing)
      add_warning "original of retired $target is missing or pruned; it cannot be restored" ;;
    unknown)
      add_warning "original of retired $target is unknown; nothing restored" ;;
  esac
}

plan_toml_key() {
  local target=$1 action origin_existed=1
  [ -f "$target" ] || return 0
  if ! grep -qE '^[[:space:]]*prompt_new_tab_name[[:space:]]*=[[:space:]]*false([[:space:]]*#.*)?$' "$target"; then
    if grep -qE '^[[:space:]]*prompt_new_tab_name[[:space:]]*=' "$target"; then
      add_warning "$target: prompt_new_tab_name changed since install; left as is"
    fi
    return 0
  fi
  IFS=$SEP read -r action _ <<<"$(origin_for_target "$target")"
  if [ "$action" = created ]; then origin_existed=0; fi
  plan_toml_keys+=("$target$SEP$origin_existed")
}

plan_managed_files() {
  local entry target source kind sha
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    target=$(jq -r '.target // ""' <<<"$entry")
    source=$(jq -r '.source // ""' <<<"$entry")
    kind=$(jq -r '.kind // "file"' <<<"$entry")
    sha=$(jq -r '.sha256 // ""' <<<"$entry")
    [ -n "$target" ] || continue
    if [ "$keep_cli" = 1 ] && ! is_gui_managed_path "$target"; then
      continue
    fi
    case $kind in
      marker-block|include-block) plan_marker_block "$target" ;;
      toml-key) plan_toml_key "$target" ;;
      symlink) plan_symlink "$target" "$source" ;;
      file)
        if [ "$source" = retired ]; then
          plan_retired_file "$target"
        else
          plan_regular_file "$target" "$sha"
        fi
        ;;
      *) add_warning "unknown managed entry kind '$kind' for $target; left unchanged" ;;
    esac
  done < <(jq -c '.managed_files[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
}

# --- artifacts -------------------------------------------------------------
plan_attributed_artifacts() {
  local entry path label category existed
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    path=$(jq -r '.key // ""' <<<"$entry")
    label=$(jq -r '.value.label // ""' <<<"$entry")
    category=$(jq -r '.value.category // "cli"' <<<"$entry")
    existed=$(jq -r '.value.existed // false' <<<"$entry")
    [ -n "$path" ] || continue
    [ "$existed" = true ] && continue
    if [ "$keep_cli" = 1 ] && [ "$category" = cli ]; then continue; fi
    if [ "$keep_openbot_server" = 1 ] && [ "$label" = openbot-server ]; then continue; fi
    if [ "$label" = openbot-server ]; then plan_openbot_server=1; fi
    plan_artifacts+=("$label$SEP$category$SEP$path$SEP$existed$SEP$0")
  done < <(jq -c '.attribution.artifacts // {} | to_entries[]' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
}

add_legacy_artifact() {
  local label=$1 category=$2 path=$3
  if [ "$keep_cli" = 1 ] && [ "$category" = cli ]; then return 0; fi
  if [ "$keep_openbot_server" = 1 ] && [ "$label" = openbot-server ]; then return 0; fi
  if [ -e "$path" ] || [ -L "$path" ]; then
    if [ "$label" = openbot-server ]; then plan_openbot_server=1; fi
    plan_artifacts+=("${label}${SEP}${category}${SEP}${path}${SEP}false${SEP}1")
  fi
}

plan_legacy_artifacts() {
  add_warning "legacy state: tools and apps are inferred from known install paths; review this plan carefully"
  add_legacy_artifact nvm cli "$HOME/.nvm"
  add_legacy_artifact bun cli "$HOME/.bun"
  add_legacy_artifact git-removed-branches cli "$HOME/.bun/bin/git-removed-branches"
  add_legacy_artifact laravel-cloud-cli cli "$HOME/.bun/bin/cloud"
  add_legacy_artifact lerd cli "$HOME/.local/bin/lerd"
  add_legacy_artifact lerd cli "$HOME/.local/bin/lerd-tray"
  add_legacy_artifact lerd cli "$HOME/.local/share/lerd"
  add_legacy_artifact opencode-cli cli "$HOME/.opencode"
  add_legacy_artifact ttt cli "$HOME/.local/bin/ttt"
  add_legacy_artifact herdr cli "$HOME/.local/bin/herdr"
  add_legacy_artifact impeccable cli "$HOME/.config/opencode/skills/impeccable"
  add_legacy_artifact impeccable cli "$HOME/.config/opencode/commands/impeccable.md"
  add_warning "legacy state: skills installed by packages/skills.txt cannot be attributed and are left in place"

  add_legacy_artifact zed gui "$HOME/.local/zed.app"
  add_legacy_artifact zed gui "$HOME/.local/bin/zed"
  add_legacy_artifact zed gui "$HOME/.local/share/applications/dev.zed.Zed.desktop"
  add_legacy_artifact herdr-app gui "$HOME/.local/share/herdr-app"
  add_legacy_artifact herdr-app gui "$HOME/.local/bin/herdr-app"
  add_legacy_artifact herdr-app gui "$HOME/.local/bin/herdr-core"
  add_legacy_artifact herdr-app gui "$HOME/.local/bin/hc"
  add_legacy_artifact herdr-app gui "$HOME/.local/share/applications/herdr-app.desktop"
  add_legacy_artifact herdr-app gui "$HOME/.local/share/icons/hicolor/scalable/apps/herdr-app.svg"
  add_legacy_artifact winbox gui "$HOME/Applications/WinBox"
  add_legacy_artifact winbox gui "$HOME/Applications/WinBox.version"
  add_legacy_artifact winbox gui "$HOME/.local/share/applications/winbox.desktop"
  add_legacy_artifact ventoy gui "$HOME/Applications/Ventoy"
  add_legacy_artifact ventoy gui "$HOME/.local/share/applications/ventoy.desktop"
  add_legacy_artifact xstreaming gui "$HOME/Applications/XStreamingDesktop"
  add_legacy_artifact xstreaming gui "$HOME/.local/share/applications/xstreaming.desktop"
  add_legacy_artifact rscode gui "$HOME/Applications/RSCode"
  add_legacy_artifact rscode gui "$HOME/.local/share/applications/rscode.desktop"
  add_legacy_artifact obsidian gui "$HOME/Applications/Obsidian"
  add_legacy_artifact obsidian gui "$HOME/.local/share/applications/obsidian.desktop"
  add_legacy_artifact openbot-desktop gui "$HOME/Applications/OpenBot"
  add_legacy_artifact openbot-desktop gui "$HOME/.local/share/applications/openbot.desktop"
  add_legacy_artifact pia gui /opt/piavpn
  add_legacy_artifact pia gui /usr/local/bin/piactl
  add_legacy_artifact pia gui /usr/share/applications/piavpn.desktop
  add_legacy_artifact openbot-server server /opt/OpenBot
  add_legacy_artifact openbot-server server /usr/local/bin/openbot
  add_legacy_artifact openbot-server server /etc/systemd/system/openbot.service
}

# --- apt packages ----------------------------------------------------------
load_gui_package_names() {
  local name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    gui_pkg_names[${name%%:*}]=1
  done < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/apt-gui.txt" 2>/dev/null || true)
  for name in \
    code microsoft-edge-stable google-chrome-stable cloudflare-warp \
    slack-desktop spotify-client steam-launcher bruno tableplus \
    anicraft artcraft-launcher craft-anything deckcraft effectcraft \
    gridcraft pdfcraft photocraft vectorcraft wordcraft ghostty \
    opencode gitkraken bitwarden; do
    gui_pkg_names[$name]=1
  done
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    gui_pkg_names[${name%%:*}]=1
  done < <(jq -r '.attribution.gui_packages[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    server_pkg_names[${name%%:*}]=1
  done < <(jq -r '.attribution.server_packages[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    attributed_pkg_names[${name%%:*}]=1
  done < <(jq -r '.attribution.packages[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
}

is_gui_pkg() {
  local base=${1%%:*}
  [ -n "${gui_pkg_names[$base]:-}" ]
}

pkg_installed() {
  [ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" = installed ]
}

plan_apt_packages() {
  local -a candidates=() list=()
  local p base
  if [ "$legacy_mode" = 1 ]; then
    add_warning "legacy state: apt package candidates come from declared lists; packages that pre-existed may be included"
    if [ "$keep_cli" = 1 ]; then
      while IFS= read -r p; do
        [ -n "$p" ] || continue
        pkg_installed "$p" && candidates+=("$p")
      done < <(grep -vE '^[[:space:]]*(#|$)' "$repo_dir/packages/apt-gui.txt" 2>/dev/null || true)
      for p in code microsoft-edge-stable google-chrome-stable cloudflare-warp \
        slack-desktop spotify-client steam-launcher bruno tableplus \
        anicraft artcraft-launcher craft-anything deckcraft effectcraft \
        gridcraft pdfcraft photocraft vectorcraft wordcraft ghostty \
        opencode gitkraken bitwarden; do
        pkg_installed "$p" && candidates+=("$p")
      done
    else
      for list_file in "$repo_dir/packages/apt.txt" "$repo_dir/packages/apt-gui.txt"; do
        while IFS= read -r p; do
          [ -n "$p" ] || continue
          pkg_installed "$p" && candidates+=("$p")
        done < <(grep -vE '^[[:space:]]*(#|$)' "$list_file" 2>/dev/null || true)
      done
      for p in docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
        gh cloudflared code microsoft-edge-stable google-chrome-stable \
        cloudflare-warp slack-desktop spotify-client steam-launcher bruno \
        tableplus anicraft artcraft-launcher craft-anything deckcraft \
        effectcraft gridcraft pdfcraft photocraft vectorcraft wordcraft \
        ghostty opencode gitkraken bitwarden; do
        pkg_installed "$p" && candidates+=("$p")
      done
    fi
  else
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      base=${p%%:*}
      if [ "$keep_openbot_server" = 1 ] && [ -n "${server_pkg_names[$base]:-}" ]; then continue; fi
      if [ "$keep_cli" = 1 ]; then
        if is_gui_pkg "$p"; then
          :
        elif [ -n "${server_pkg_names[$base]:-}" ]; then
          :
        else
          continue
        fi
      fi
      candidates+=("$p")
    done < <(jq -r '.attribution.packages[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
  fi

  if [ "$legacy_mode" = 1 ] && dotfiles_openbot_server_installed; then
    add_warning "legacy state: OpenBot server packages are not attributed and are left installed"
  fi

  list=()
  if [ "${#candidates[@]}" -gt 0 ]; then
    mapfile -t list < <(printf '%s\n' "${candidates[@]}" | sort -u)
  fi
  candidates=("${list[@]}")

  local -A cand=()
  for p in "${candidates[@]}"; do
    cand[$p]=1
    cand[${p%%:*}]=1
  done

  local -a safe=() skipped=()
  local ok rem
  for p in "${candidates[@]}"; do
    pkg_installed "$p" || continue
    ok=1
    while IFS= read -r rem; do
      [ -n "$rem" ] || continue
      rem=${rem%%:*}
      if [ -z "${cand[$rem]:-}" ]; then
        ok=0
        break
      fi
    done < <(apt-get -s purge "$p" 2>/dev/null | awk '/^Remv / { print $2 }' || true)
    if [ "$ok" = 1 ]; then
      safe+=("$p")
    else
      skipped+=("$p")
    fi
  done

  plan_packages=()
  if [ "${#safe[@]}" -gt 0 ]; then
    mapfile -t plan_packages < <(printf '%s\n' "${safe[@]}" | sort -u)
  fi
  if [ "${#skipped[@]}" -gt 0 ]; then
    mapfile -t plan_skipped_packages < <(printf '%s\n' "${skipped[@]}" | sort -u)
  fi
  for p in "${plan_packages[@]}"; do
    planned_remove_pkg[$p]=1
    planned_remove_pkg[${p%%:*}]=1
  done
}

pkg_will_remain() {
  pkg_installed "$1" || return 1
  [ -z "${planned_remove_pkg[$1]:-}" ] || return 1
  [ -z "${planned_remove_pkg[${1%%:*}]:-}" ] || return 1
  return 0
}

# --- system repo/key/config files -----------------------------------------
repo_keyword_for_path() {
  local path=$1 base
  base=$(basename "$path")
  case $base in
    *microsoft*) printf 'microsoft\n'; return 0 ;;
    *google-chrome*|*google_chrome*) printf 'google-chrome\n'; return 0 ;;
    *docker*) printf 'docker\n'; return 0 ;;
    *github-cli*|*githubcli*) printf 'github-cli\n'; return 0 ;;
    *cloudflared*) printf 'cloudflared\n'; return 0 ;;
    *cloudflare-warp*|*cloudflare-client*) printf 'cloudflare-warp\n'; return 0 ;;
    *slack*) printf 'slack\n'; return 0 ;;
    *spotify*) printf 'spotify\n'; return 0 ;;
    *steam*) printf 'steam\n'; return 0 ;;
    *bruno*) printf 'bruno\n'; return 0 ;;
    *tableplus*) printf 'tableplus\n'; return 0 ;;
    *artcraft*) printf 'artcraft\n'; return 0 ;;
    *ghostty*|*mkasberg*) printf 'ghostty\n'; return 0 ;;
  esac
  if [ -f "$path" ] && [ -r "$path" ]; then
    if grep -qsE 'microsoft' "$path"; then printf 'microsoft\n'; return 0
    elif grep -qsE 'google\.com/linux/chrome|dl\.google\.com' "$path"; then printf 'google-chrome\n'; return 0
    elif grep -qsF 'download.docker.com' "$path"; then printf 'docker\n'; return 0
    elif grep -qsF 'cli.github.com' "$path"; then printf 'github-cli\n'; return 0
    elif grep -qsF 'pkg.cloudflare.com/cloudflared' "$path"; then printf 'cloudflared\n'; return 0
    elif grep -qsF 'cloudflareclient.com' "$path"; then printf 'cloudflare-warp\n'; return 0
    elif grep -qsE 'slacktechnologies' "$path"; then printf 'slack\n'; return 0
    elif grep -qsF 'spotify' "$path"; then printf 'spotify\n'; return 0
    elif grep -qsF 'steampowered' "$path"; then printf 'steam\n'; return 0
    elif grep -qsF 'usebruno' "$path"; then printf 'bruno\n'; return 0
    elif grep -qsF 'tableplus' "$path"; then printf 'tableplus\n'; return 0
    elif grep -qsF 'getartcraft.com' "$path"; then printf 'artcraft\n'; return 0
    elif grep -qsE 'ghostty|mkasberg' "$path"; then printf 'ghostty\n'; return 0
    fi
  fi
  return 0
}

repo_keyword_is_gui() {
  case $1 in
    docker|github-cli|cloudflared) return 1 ;;
    microsoft|google-chrome|cloudflare-warp|slack|spotify|steam|bruno|tableplus|artcraft|ghostty) return 0 ;;
  esac
  return 1
}

repo_packages_for_keyword() {
  case $1 in
    microsoft) printf 'code microsoft-edge-stable\n' ;;
    google-chrome) printf 'google-chrome-stable\n' ;;
    docker) printf 'docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin\n' ;;
    github-cli) printf 'gh\n' ;;
    cloudflared) printf 'cloudflared\n' ;;
    cloudflare-warp) printf 'cloudflare-warp\n' ;;
    slack) printf 'slack-desktop\n' ;;
    spotify) printf 'spotify-client\n' ;;
    steam) printf 'steam-launcher\n' ;;
    bruno) printf 'bruno\n' ;;
    tableplus) printf 'tableplus\n' ;;
    artcraft) printf 'anicraft artcraft-launcher craft-anything deckcraft effectcraft gridcraft pdfcraft photocraft vectorcraft wordcraft\n' ;;
    ghostty) printf 'ghostty\n' ;;
    *) printf '\n' ;;
  esac
}

repo_needed_preview() {
  local keyword=$1 p
  local -a repo_pkgs=()
  mapfile -t repo_pkgs < <(repo_packages_for_keyword "$keyword" | tr ' ' '\n')
  for p in "${repo_pkgs[@]}"; do
    [ -n "$p" ] || continue
    if pkg_will_remain "$p"; then return 0; fi
  done
  return 1
}

plan_system_files() {
  local entry target kind existed backup sha mode key action
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    target=$(jq -r '.target // ""' <<<"$entry")
    kind=$(jq -r '.kind // "file"' <<<"$entry")
    existed=$(jq -r '.existed // false' <<<"$entry")
    backup=$(jq -r '.backup // ""' <<<"$entry")
    sha=$(jq -r '.sha256 // ""' <<<"$entry")
    mode=$(jq -r '.mode // "644"' <<<"$entry")
    [ -n "$target" ] || continue
    [ -z "${seen_system_paths[$target]:-}" ] || continue
    seen_system_paths[$target]=1

    key=$(repo_keyword_for_path "$target")
    if [ "$keep_cli" = 1 ]; then
      case $target in
        /etc/docker/daemon.json) continue ;;
        /etc/apparmor.d/openbot) ;;
        *)
          if [ -n "$key" ] && ! repo_keyword_is_gui "$key"; then continue; fi ;;
      esac
    fi
    if [ -n "$key" ] && repo_needed_preview "$key"; then
      add_warning "keeping $target: packages from its repository remain installed"
      continue
    fi

    if [ "$kind" = moved ]; then
      plan_system_entries+=("move$SEP$target$SEP$kind$SEP$backup$SEP$sha$SEP$mode")
      continue
    fi
    if [ "$existed" = true ]; then
      if [ -n "$backup" ] && [ -e "$backup" ]; then
        action=restore
      else
        action=remove
        add_warning "backup for system file $target is missing; removing the installer copy without restoring"
      fi
    else
      action=remove
    fi
    plan_system_entries+=("$action$SEP$target$SEP$kind$SEP$backup$SEP$sha$SEP$mode")
  done < <(jq -c '.attribution.system_files[]?' "$DOTFILES_STATE_FILE" 2>/dev/null || true)
  if [ "$legacy_mode" = 1 ]; then
    add_legacy_system_files
  fi
}

add_legacy_system_files() {
  local target key action found
  local -a candidates=(
    /etc/apt/sources.list.d/microsoft.sources
    /etc/apt/sources.list.d/google-chrome.sources
    /etc/apt/sources.list.d/docker.sources
    /etc/apt/sources.list.d/github-cli.sources
    /etc/apt/sources.list.d/cloudflared.sources
    /etc/apt/sources.list.d/cloudflare-client.sources
    /etc/apt/sources.list.d/slack.sources
    /etc/apt/sources.list.d/spotify.sources
    /etc/apt/sources.list.d/steam-stable.sources
    /etc/apt/sources.list.d/bruno.sources
    /etc/apt/sources.list.d/tableplus.sources
    /etc/apt/sources.list.d/artcraft.sources
    /usr/share/keyrings/microsoft.gpg
    /usr/share/keyrings/google-chrome.gpg
    /etc/apt/keyrings/docker.asc
    /etc/apt/keyrings/githubcli-archive-keyring.gpg
    /usr/share/keyrings/cloudflare-main.gpg
    /usr/share/keyrings/cloudflare-warp-archive-keyring.gpg
    /usr/share/keyrings/slacktechnologies_slack-archive-keyring.gpg
    /etc/apt/keyrings/spotify.gpg
    /usr/share/keyrings/steam.gpg
    /etc/apt/keyrings/bruno.gpg
    /usr/share/keyrings/tableplus-archive-keyring.gpg
    /etc/apt/keyrings/artcraft.gpg
    /etc/docker/daemon.json
    /etc/apparmor.d/openbot
  )
  while IFS= read -r found; do
    [ -n "$found" ] || continue
    candidates+=("$found")
  done < <(
    find /etc/apt/sources.list.d /etc/apt/keyrings /usr/share/keyrings \
      -maxdepth 1 \( -type f -o -type l \) \
      \( -name '*ghostty*' -o -name '*mkasberg*' \) -print 2>/dev/null || true
  )
  for target in "${candidates[@]}"; do
    [ -e "$target" ] || [ -L "$target" ] || continue
    [ -z "${seen_system_paths[$target]:-}" ] || continue
    key=$(repo_keyword_for_path "$target")
    if [ "$keep_cli" = 1 ]; then
      case $target in
        /etc/docker/daemon.json) continue ;;
        /etc/apparmor.d/openbot) ;;
        *)
          if [ -n "$key" ] && ! repo_keyword_is_gui "$key"; then continue; fi ;;
      esac
    fi
    if [ -n "$key" ] && repo_needed_preview "$key"; then
      add_warning "keeping $target: packages from its repository remain installed"
      continue
    fi
    seen_system_paths[$target]=1
    action=legacy-remove
    plan_system_entries+=("$action$SEP$target$SEP$SEP$SEP$SEP")
  done
}

# --- other planning --------------------------------------------------------
plan_tweaks_and_units() {
  local entry target unit
  # Managed systemd user units being removed/restored need stopping first.
  for entry in "${plan_remove_user[@]}" "${plan_restore_user[@]}"; do
    [ -n "$entry" ] || continue
    target=${entry%%"$SEP"*}
    case $target in
      "$HOME/.config/systemd/user/"*)
        unit=${target##*/}
        case " ${plan_units[*]:-} " in
          *" $unit "*) ;;
          *) plan_units+=("$unit") ;;
        esac
        ;;
    esac
  done
}

rc_plan_for_artifact() {
  case $1 in
    nvm) rc_removed_tools[nvm]=1 ;;
    bun) rc_removed_tools[bun]=1 ;;
    opencode-cli) rc_removed_tools[opencode]=1 ;;
    lerd) rc_removed_tools[lerd]=1 ;;
  esac
}

plan_rc_cleanups() {
  local entry label
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ <<<"$entry"
    rc_plan_for_artifact "$label"
  done
}

plan_legacy_herdr_plugins() {
  [ "$legacy_mode" = 1 ] || return 0
  [ "$keep_cli" = 0 ] || return 0
  if command -v herdr >/dev/null 2>&1 && [ -r "$repo_dir/packages/herdr-plugins.txt" ]; then
    plan_artifacts+=("herdr-legacy-plugins${SEP}cli${SEP}${SEP}false${SEP}1")
  fi
}

# --- printing the plan -----------------------------------------------------
print_list() {
  local header=$1
  shift
  [ "$#" -gt 0 ] || return 0
  say "$header"
  local item a b c _
  for item in "$@"; do
    case $header in
      *Restore\ originals*) IFS=$SEP read -r a b <<<"$item"; say "  restore ${a#"$HOME"/} from backup" ;;
      *Remove\ user\ files*) say "  remove ${item#"$HOME"/}" ;;
      *Strip\ managed\ blocks*) IFS=$SEP read -r a _ <<<"$item"; say "  strip managed block in ${a#"$HOME"/}" ;;
      *Revert\ config\ keys*) IFS=$SEP read -r a _ <<<"$item"; say "  revert prompt_new_tab_name in ${a#"$HOME"/}" ;;
      *Tools\ and\ apps*) IFS=$SEP read -r a b c _ <<<"$item"; if [ -n "$c" ]; then say "  remove $a ($b): ${c/"$HOME"/\~}"; else say "  remove $a ($b)"; fi ;;
      *Apt\ packages*) say "  $item" ;;
      *System\ files*) IFS=$SEP read -r a b _ <<<"$item"; say "  $a $b" ;;
      *) say "  $item" ;;
    esac
  done
}

print_plan() {
  say ""
  say "==> uninstall plan"
  say ""
  if [ "${#plan_restore_user[@]}" -gt 0 ]; then
    print_list "Restore originals (${#plan_restore_user[@]}):" "${plan_restore_user[@]}"
  fi
  if [ "${#plan_remove_user[@]}" -gt 0 ]; then
    print_list "Remove user files (${#plan_remove_user[@]}):" "${plan_remove_user[@]}"
  fi
  if [ "${#plan_strip_blocks[@]}" -gt 0 ]; then
    print_list "Strip managed blocks (${#plan_strip_blocks[@]}):" "${plan_strip_blocks[@]}"
  fi
  if [ "${#plan_toml_keys[@]}" -gt 0 ]; then
    print_list "Revert config keys (${#plan_toml_keys[@]}):" "${plan_toml_keys[@]}"
  fi
  if [ "${#plan_artifacts[@]}" -gt 0 ]; then
    print_list "Tools and apps (${#plan_artifacts[@]}):" "${plan_artifacts[@]}"
  fi
  if [ "${#plan_packages[@]}" -gt 0 ]; then
    print_list "Apt packages to purge (${#plan_packages[@]}):" "${plan_packages[@]}"
    if [ "$keep_cli" = 1 ] && [ "$legacy_mode" = 0 ]; then
      say "  (auto-installed dependencies attributed to install.sh and left unused by apt are purged afterwards)"
    fi
  fi
  if [ "${#plan_skipped_packages[@]}" -gt 0 ]; then
    say "Apt packages kept (needed by other installed packages or pre-existing):"
    for item in "${plan_skipped_packages[@]}"; do say "  $item"; done
  fi
  if [ "${#plan_system_entries[@]}" -gt 0 ]; then
    print_list "System files (${#plan_system_entries[@]}):" "${plan_system_entries[@]}"
  fi
  if [ "${#plan_warnings[@]}" -gt 0 ]; then
    say ""
    say "Warnings:"
    for item in "${plan_warnings[@]}"; do say "  - $item"; done
  fi
  say ""
  if [ "$keep_cli" = 1 ]; then
    say "Kept: CLI/TUI tools, shell/profile config, dotfiles CLI, update timer, state and backups"
  else
    say "Kept: backup sets, runtime data/credentials, and $repo_dir"
  fi
  if [ "$keep_openbot_server" = 1 ]; then
    say "Kept: OpenBot server, its user and /var/lib/openbot data"
  elif [ "$plan_openbot_server" = 1 ]; then
    say "Kept: OpenBot account data (user and /var/lib/openbot) even when the server is removed"
  fi
  if [ "$keep_cli" = 1 ]; then
    say "Removed: GUI apps/repositories/config (and OpenBot server unless kept)"
  fi
  say ""
}

# --- execution helpers -----------------------------------------------------
finish_failure() {
  local what=$1
  printf 'uninstall.sh: failed: %s (continuing)\n' "$what" >&2
  failures=$((failures + 1))
}

snapshot_pre_uninstall() {
  local entry target backup
  for entry in "${plan_restore_user[@]}"; do
    IFS=$SEP read -r target backup <<<"$entry"
    if [ -e "$target" ] || [ -L "$target" ]; then
      dotfiles_backup_file "$target" 0 >/dev/null 2>&1 || true
    fi
  done
  for target in "${plan_remove_user[@]}"; do
    if [ -e "$target" ] || [ -L "$target" ]; then
      dotfiles_backup_file "$target" 0 >/dev/null 2>&1 || true
    fi
  done
  for entry in "${plan_strip_blocks[@]}" "${plan_toml_keys[@]}"; do
    target=${entry%%"$SEP"*}
    if [ -f "$target" ]; then
      dotfiles_backup_file "$target" 0 >/dev/null 2>&1 || true
    fi
  done
}

execute_user_files() {
  local entry target backup start end origin_existed unit
  # stop user units that are about to be removed/restored
  for unit in "${plan_units[@]}"; do
    [ -n "$unit" ] || continue
    systemctl --user disable --now "$unit" >/dev/null 2>&1 || systemctl --user disable "$unit" >/dev/null 2>&1 || true
  done

  for entry in "${plan_strip_blocks[@]}"; do
    IFS=$SEP read -r target start end origin_existed <<<"$entry"
    if ! grep -qxF "$start" "$target" || ! grep -qxF "$end" "$target"; then
      add_warning "marker block in $target disappeared before execution; left unchanged"
      continue
    fi
    local tmp
    tmp=$(mktemp) || { finish_failure "strip block in $target"; continue; }
    if awk -v s="$start" -v e="$end" '
      $0 == s { skip = 1; next }
      $0 == e { skip = 0; next }
      !skip { print }
    ' "$target" > "$tmp" && cat "$tmp" > "$target"; then
      if [ "$origin_existed" = 0 ] && ! grep -q '[^[:space:]]' "$target"; then
        rm -f -- "$target" || finish_failure "remove empty $target"
      fi
    else
      finish_failure "strip block in $target"
    fi
    rm -f "$tmp"
  done

  for entry in "${plan_toml_keys[@]}"; do
    IFS=$SEP read -r target origin_existed <<<"$entry"
    local tmp
    tmp=$(mktemp) || { finish_failure "revert key in $target"; continue; }
    if awk '!/^[[:space:]]*prompt_new_tab_name[[:space:]]*=[[:space:]]*false([[:space:]]*#.*)?$/' "$target" > "$tmp" &&
       cat "$tmp" > "$target"; then
      if [ "$origin_existed" = 0 ] && ! grep -q '[^[:space:]]' "$target"; then
        rm -f -- "$target" || finish_failure "remove empty $target"
      fi
    else
      finish_failure "revert key in $target"
    fi
    rm -f "$tmp"
  done

  for entry in "${plan_restore_user[@]}"; do
    IFS=$SEP read -r target backup <<<"$entry"
    if [ ! -e "$backup" ] && [ ! -L "$backup" ]; then
      finish_failure "restore $target (backup missing)"
      continue
    fi
    mkdir -p "$(dirname "$target")" || { finish_failure "create parent for $target"; continue; }
    if rm -rf -- "$target" && cp -a -- "$backup" "$target"; then
      say "restored ${target#"$HOME"/}"
    else
      finish_failure "restore $target"
    fi
  done

  for target in "${plan_remove_user[@]}"; do
    if [ -e "$target" ] || [ -L "$target" ]; then
      if rm -rf -- "$target"; then
        say "removed ${target#"$HOME"/}"
      else
        finish_failure "remove $target"
      fi
    fi
  done
}

artifact_remove_path() {
  local path=$1
  if [ -e "$path" ] || [ -L "$path" ]; then
    case $path in
      "$HOME"/*)
        rm -rf -- "$path" ;;
      *)
        sudo rm -rf -- "$path" ;;
    esac
  fi
}

execute_herdr_plugins() {
  local entry label path repo plugin_name
  local -a plugin_entries=()
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ <<<"$entry"
    if [ "$label" = herdr-legacy-plugins ]; then
      # legacy: remove every plugin named in packages/herdr-plugins.txt
      if command -v herdr >/dev/null 2>&1 && [ -r "$repo_dir/packages/herdr-plugins.txt" ]; then
        while IFS= read -r repo; do
          case $repo in ''|'#'*) continue ;; esac
          plugin_name=$(herdr plugin list --json 2>/dev/null | jq -r --arg repo "$repo" \
            '.result.plugins[]? | select(.source.kind == "github" and (.source.owner + "/" + .source.repo) == $repo) | .name // empty' 2>/dev/null | head -n 1) || plugin_name=
          if [ -n "$plugin_name" ]; then
            herdr plugin uninstall "$plugin_name" >/dev/null 2>&1 || herdr plugin uninstall "$repo" >/dev/null 2>&1 || true
          fi
        done < "$repo_dir/packages/herdr-plugins.txt"
      fi
      continue
    fi
    case $label in
      herdr-plugin:*) plugin_entries+=("$entry") ;;
    esac
  done
  for entry in "${plugin_entries[@]}"; do
    IFS=$SEP read -r label _ path _ <<<"$entry"
    repo=${label#herdr-plugin:}
    if command -v herdr >/dev/null 2>&1; then
      plugin_name=$(herdr plugin list --json 2>/dev/null | jq -r --arg repo "$repo" \
        '.result.plugins[]? | select(.source.kind == "github" and (.source.owner + "/" + .source.repo) == $repo) | .name // empty' 2>/dev/null | head -n 1) || plugin_name=
      if [ -n "$plugin_name" ]; then
        herdr plugin uninstall "$plugin_name" >/dev/null 2>&1 || herdr plugin uninstall "$repo" >/dev/null 2>&1 || true
      fi
    fi
    if [ -n "$path" ] && { [ -e "$path" ] || [ -L "$path" ]; }; then
      artifact_remove_path "$path" || finish_failure "remove plugin path $path"
    fi
    say "removed herdr plugin $repo"
  done
}

execute_lerd_hook() {
  local entry label path
  local -a lerd_paths=()
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ path _ <<<"$entry"
    [ "$label" = lerd ] || continue
    [ -n "$path" ] || continue
    case $path in
      "$HOME/.local/share/lerd") ;; # data directory is kept
      *) lerd_paths+=("$path") ;;
    esac
  done
  if command -v lerd >/dev/null 2>&1; then
    if lerd uninstall --keep-data >/dev/null 2>&1; then
      say "removed lerd (data kept)"
    else
      finish_failure "lerd uninstall --keep-data"
      say "warning: lerd uninstall failed; removing lerd binaries only (data left in ~/.local/share/lerd)"
    fi
  fi
  for path in "${lerd_paths[@]}"; do
    if [ -e "$path" ] || [ -L "$path" ]; then
      rm -f -- "$path" || finish_failure "remove $path"
    fi
  done
  if ! command -v lerd >/dev/null 2>&1; then
    say "lerd binaries removed (data left in ~/.local/share/lerd)"
  fi
}

execute_pia_hook() {
  local entry label path
  local profile="$HOME/.config/privateinternetaccess" tmp="" saved=0
  if [ -d "$profile" ]; then
    tmp=$(mktemp -d) || tmp=""
    if [ -n "$tmp" ] && cp -a "$profile" "$tmp/profile"; then saved=1; fi
  fi
  if [ -x /opt/piavpn/bin/pia-uninstall.sh ] && sudo -n true 2>/dev/null; then
    printf 'yes\n\n' | sudo /opt/piavpn/bin/pia-uninstall.sh startuninstall >/dev/null 2>&1 ||
      printf 'yes\n\n' | sudo /opt/piavpn/bin/pia-uninstall.sh >/dev/null 2>&1 || true
  fi
  if [ "$saved" = 1 ] && [ -d "$tmp/profile" ] && [ ! -d "$profile" ]; then
    mkdir -p "${profile%/*}"
    cp -a "$tmp/profile" "$profile" || true
  fi
  [ -z "$tmp" ] || rm -rf -- "$tmp"

  # Anything the vendor uninstaller left behind (or if it could not run).
  if [ -f /etc/systemd/system/piavpn.service ]; then
    sudo systemctl disable --now piavpn >/dev/null 2>&1 || true
  fi
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ path _ <<<"$entry"
    [ "$label" = pia ] || continue
    if [ -e "$path" ] || [ -L "$path" ]; then
      artifact_remove_path "$path" || finish_failure "remove PIA path $path"
    fi
  done
  say "removed PIA VPN (profile data kept)"
}

execute_openbot_server_hook() {
  local entry label path unit_path
  local -a units=() server_paths=()
  local found_any=0
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ path _ <<<"$entry"
    if [ "$label" = openbot-server ]; then
      found_any=1
      [ -n "$path" ] && server_paths+=("$path")
    fi
  done
  [ "$found_any" = 1 ] || return 0
  sudo systemctl stop openbot.service >/dev/null 2>&1 || true
  sudo systemctl disable openbot.service >/dev/null 2>&1 || true
  unit_path=$(systemctl show -p FragmentPath --value openbot.service 2>/dev/null || true)
  [ -n "$unit_path" ] && units+=("$unit_path")
  for path in /etc/systemd/system/openbot.service /lib/systemd/system/openbot.service \
    /usr/lib/systemd/system/openbot.service /usr/local/lib/systemd/system/openbot.service; do
    [ -e "$path" ] && units+=("$path")
  done
  for unit_path in "${units[@]}"; do
    [ -n "$unit_path" ] || continue
    sudo rm -f -- "$unit_path" || finish_failure "remove $unit_path"
  done
  sudo rm -f -- /etc/systemd/system/multi-user.target.wants/openbot.service \
    /etc/systemd/system/default.target.wants/openbot.service 2>/dev/null || true
  for path in "${server_paths[@]}"; do
    [ -n "$path" ] || continue
    case $path in
      /etc/systemd/system/openbot.service) ;; # handled above
      *) sudo rm -rf -- "$path" || finish_failure "remove OpenBot server path $path" ;;
    esac
  done
  sudo systemctl daemon-reload >/dev/null 2>&1 || true
  say "removed OpenBot server (openbot user and /var/lib/openbot data kept)"
}

execute_generic_artifacts() {
  local entry label path
  for entry in "${plan_artifacts[@]}"; do
    IFS=$SEP read -r label _ path _ <<<"$entry"
    case $label in
      herdr-plugin:*|herdr-legacy-plugins|lerd|pia|openbot-server) continue ;;
    esac
    [ -n "$path" ] || continue
    if [ -e "$path" ] || [ -L "$path" ]; then
      if artifact_remove_path "$path"; then
        say "removed ${path#"$HOME"/}"
      else
        finish_failure "remove $path"
      fi
    fi
  done
}

execute_rc_cleanup() {
  local rc
  local -a clean_rc_files=("$HOME/.bashrc" "$HOME/.profile" "$HOME/.bash_profile")
  for rc in "${clean_rc_files[@]}"; do
    [ -f "$rc" ] || continue
    local tmp
    tmp=$(mktemp) || { finish_failure "clean shell config $rc"; continue; }
    if awk \
      -v nvm="${rc_removed_tools[nvm]:-0}" \
      -v bun="${rc_removed_tools[bun]:-0}" \
      -v opencode="${rc_removed_tools[opencode]:-0}" \
      -v lerd="${rc_removed_tools[lerd]:-0}" '
      function is_tool_line(s) {
        if (nvm == 1) {
          if (s == "# nvm") return 1
          if (s ~ /^export NVM_DIR=/) return 1
          if (s ~ /^\[ -s "\$NVM_DIR\/nvm\.sh" \]/) return 1
          if (s ~ /^\[ -s "\$NVM_DIR\/bash_completion" \]/) return 1
        }
        if (bun == 1) {
          if (s == "# bun") return 1
          if (s ~ /^export BUN_INSTALL=/) return 1
          if (s ~ /^export PATH=.*\$BUN_INSTALL\/bin/) return 1
          if (s ~ /\.bun\/bin/) return 1
        }
        if (opencode == 1) {
          if (s == "# opencode") return 1
          if (s ~ /^export PATH=.*\.opencode\/bin/) return 1
        }
        if (lerd == 1) {
          if (s == "# Lerd" || s == "# lerd") return 1
          if (s ~ /^export PATH=.*\.local\/share\/lerd\/bin/) return 1
        }
        return 0
      }
      !is_tool_line($0) { print }
    ' "$rc" > "$tmp"; then
      if ! cmp -s "$tmp" "$rc"; then cat "$tmp" > "$rc" || finish_failure "write $rc"; fi
    else
      finish_failure "clean shell config $rc"
    fi
    rm -f "$tmp"
  done
}

execute_packages() {
  [ "${#plan_packages[@]}" -gt 0 ] || return 0
  local -a purge_now=()
  local p base
  for p in "${plan_packages[@]}"; do
    base=${p%%:*}
    if [ "$base" = jq ]; then
      deferred_jq_pkg=$p
      continue
    fi
    purge_now+=("$p")
  done
  if [ "${#purge_now[@]}" -gt 0 ]; then
    if sudo env DEBIAN_FRONTEND=noninteractive apt-get purge -y "${purge_now[@]}"; then
      say "purged ${#purge_now[@]} package(s)"
    else
      finish_failure "purge apt packages"
      return 0
    fi
  fi
  # With the GUI side gone, apt may no longer need auto-installed GUI
  # dependencies. Remove only those that install.sh itself attributed and
  # that are not server packages being kept.
  if [ "$keep_cli" = 1 ] && [ "$legacy_mode" = 0 ] && [ "${#purge_now[@]}" -gt 0 ]; then
    local -a extra=()
    while IFS= read -r p; do
      [ -n "$p" ] || continue
      base=${p%%:*}
      [ -n "${attributed_pkg_names[$base]:-}" ] || continue
      [ -z "${planned_remove_pkg[$base]:-}" ] || continue
      if [ "$keep_openbot_server" = 1 ] && [ -n "${server_pkg_names[$base]:-}" ]; then continue; fi
      extra+=("$p")
    done < <(sudo apt-get -s autoremove 2>/dev/null | awk '/^Remv / { print $2 }' || true)
    if [ "${#extra[@]}" -gt 0 ]; then
      mapfile -t extra < <(printf '%s\n' "${extra[@]}" | sort -u)
      if sudo env DEBIAN_FRONTEND=noninteractive apt-get purge -y "${extra[@]}"; then
        say "purged ${#extra[@]} unused attributed dependency package(s)"
      else
        finish_failure "purge unused GUI dependency packages"
      fi
    fi
  fi
}

system_path_repo_needed_now() {
  local target=$1 key p
  local -a repo_pkgs=()
  key=$(repo_keyword_for_path "$target")
  if [ -n "$key" ]; then
    mapfile -t repo_pkgs < <(repo_packages_for_keyword "$key" | tr ' ' '\n')
    for p in "${repo_pkgs[@]}"; do
      [ -n "$p" ] || continue
      if pkg_installed "$p"; then return 0; fi
    done
  fi
  case $target in
    /etc/apt/keyrings/*|/usr/share/keyrings/*|/etc/apt/trusted.gpg.d/*)
      if grep -RqsF -- "$target" /etc/apt/sources.list.d /etc/apt/sources.list 2>/dev/null; then
        return 0
      fi ;;
  esac
  if [ "$target" = /etc/apparmor.d/openbot ] && [ -x "$(dotfiles_openbot_desktop_app 2>/dev/null || true)" ]; then
    return 0
  fi
  return 1
}

system_sha_now() {
  local target=$1
  [ -f "$target" ] || return 1
  if [ -r "$target" ]; then
    sha256sum "$target" 2>/dev/null | cut -d' ' -f1
  else
    sudo sha256sum "$target" 2>/dev/null | cut -d' ' -f1
  fi
}

execute_system_files() {
  local entry action target _ backup sha mode now_sha
  local -a ordered=()
  # Handle apt source lists before keys so keyring reference checks see the
  # source files that will remain after this run.
  for entry in "${plan_system_entries[@]}"; do
    IFS=$SEP read -r _ target _ <<<"$entry"
    case $target in
      /etc/apt/sources.list.d/*|/etc/apt/sources.list) ordered+=("$entry") ;;
    esac
  done
  for entry in "${plan_system_entries[@]}"; do
    IFS=$SEP read -r _ target _ <<<"$entry"
    case $target in
      /etc/apt/sources.list.d/*|/etc/apt/sources.list) ;;
      *) ordered+=("$entry") ;;
    esac
  done
  while IFS= read -r entry; do
    IFS=$SEP read -r action target _ backup sha mode <<<"$entry"
    [ -n "$target" ] || continue
    if system_path_repo_needed_now "$target"; then
      add_warning "kept $target (still needed by remaining packages or services)"
      continue
    fi
    case $action in
      legacy-remove)
        if [ "$target" = /etc/docker/daemon.json ]; then
          if [ -f "$target" ] && grep -q '"max-size": "10m"' "$target" 2>/dev/null; then
            sudo rm -f -- "$target" || finish_failure "remove $target"
          else
            add_warning "kept $target (legacy state and contents do not match the installer's file)"
          fi
        else
          if [ "$target" = /etc/apparmor.d/openbot ]; then
            sudo apparmor_parser -R "$target" >/dev/null 2>&1 || true
          fi
          sudo rm -f -- "$target" || finish_failure "remove $target"
          say "removed $target"
        fi
        ;;
      remove)
        if [ -f "$target" ] && [ -n "$sha" ]; then
          now_sha=$(system_sha_now "$target" 2>/dev/null || true)
          if [ -n "$now_sha" ] && [ "$now_sha" != "$sha" ]; then
            add_warning "kept $target (modified since install)"
            continue
          fi
        fi
        if [ "$target" = /etc/apparmor.d/openbot ]; then
          sudo apparmor_parser -R "$target" >/dev/null 2>&1 || true
        fi
        sudo rm -f -- "$target" || finish_failure "remove $target"
        say "removed $target"
        ;;
      move)
        if [ ! -e "$backup" ]; then
          add_warning "moved file backup for $target is missing at $backup"
          continue
        fi
        if [ -e "$target" ] || [ -L "$target" ]; then
          add_warning "kept moved original $backup because $target is occupied"
          continue
        fi
        mkdir -p "$(dirname "$target")" 2>/dev/null || true
        if sudo mv -f -- "$backup" "$target"; then
          say "restored $target from $(basename "$backup")"
        else
          finish_failure "restore moved file $target"
        fi
        ;;
      restore)
        if [ -f "$target" ] && [ -n "$sha" ]; then
          now_sha=$(system_sha_now "$target" 2>/dev/null || true)
          if [ -n "$now_sha" ] && [ "$now_sha" != "$sha" ]; then
            add_warning "kept $target (modified since install)"
            continue
          fi
        fi
        if [ ! -e "$backup" ]; then
          finish_failure "restore system file $target (backup missing)"
          continue
        fi
        mkdir -p "$(dirname "$target")" 2>/dev/null || true
        if [ -L "$target" ]; then sudo rm -f -- "$target" || true; fi
        if sudo install -m "${mode:-644}" -o root -g root -- "$backup" "$target"; then
          say "restored $target"
        else
          finish_failure "restore system file $target"
        fi
        ;;
    esac
  done < <(printf '%s\n' "${ordered[@]}" 2>/dev/null || true)
}

execute_tweaks() {
  if [ "$keep_cli" = 0 ] && [ "$tweak_docker_added" = true ]; then
    if id -nG "$USER" 2>/dev/null | tr ' ' '\n' | grep -qx docker; then
      if sudo gpasswd -d "$USER" docker >/dev/null 2>&1; then
        say "removed $USER from the docker group"
      else
        finish_failure "remove $USER from the docker group"
      fi
    fi
  fi
  if [ "$tweak_i386_added" = true ]; then
    if dpkg --print-foreign-architectures | grep -qx i386; then
      if dpkg-query -W -f='${Architecture}\n' 2>/dev/null | grep -qx i386; then
        add_warning "kept i386 architecture: i386 packages are still installed"
      elif sudo dpkg --remove-architecture i386 >/dev/null 2>&1; then
        say "removed i386 architecture"
      else
        finish_failure "remove i386 architecture"
      fi
    fi
  fi
}

cleanup_state_after_success() {
  [ "$keep_cli" = 0 ] || return 0
  local entry
  if [ -d "$DOTFILES_STATE_DIR" ]; then
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      [ "$entry" = "$DOTFILES_STATE_DIR/backups" ] && continue
      rm -rf -- "$entry" || true
    done < <(find "$DOTFILES_STATE_DIR" -mindepth 1 -maxdepth 1 -print 2>/dev/null || true)
  fi
}

# --- build the plan --------------------------------------------------------
plan_managed_files
plan_attributed_artifacts
if [ "$legacy_mode" = 1 ]; then
  plan_legacy_artifacts
  plan_legacy_herdr_plugins
fi
plan_tweaks_and_units
load_gui_package_names
plan_apt_packages
plan_system_files
plan_rc_cleanups

print_plan
warnings_at_prompt=${#plan_warnings[@]}

if [ "$dry_run" = 1 ]; then
  say "Dry run: no changes made."
  exit 0
fi

if [ "$assume_yes" = 0 ]; then
  if [ ! -t 0 ]; then
    die "refusing to run non-interactively without --yes"
  fi
  printf 'Proceed with uninstall? [y/N] '
  answer=
  read -r answer || answer=
  case $answer in
    y|Y|yes|YES) ;;
    *) say "Aborted."; exit 1 ;;
  esac
fi

# --- execute ---------------------------------------------------------------
failures=0
tweak_docker_added=$(jq -r '.attribution.tweaks.docker_group_added // false' "$DOTFILES_STATE_FILE" 2>/dev/null || echo false)
tweak_i386_added=$(jq -r '.attribution.tweaks.i386_arch_added // false' "$DOTFILES_STATE_FILE" 2>/dev/null || echo false)

needs_sudo=0
if [ "${#plan_packages[@]}" -gt 0 ] || [ "${#plan_system_entries[@]}" -gt 0 ]; then needs_sudo=1; fi
if [ "$tweak_i386_added" = true ] || { [ "$keep_cli" = 0 ] && [ "$tweak_docker_added" = true ]; }; then needs_sudo=1; fi
for plan_entry in "${plan_artifacts[@]}"; do
  IFS=$SEP read -r plan_label _ <<<"$plan_entry"
  case $plan_label in
    lerd|pia|openbot-server) needs_sudo=1 ;;
  esac
done
# Authenticate sudo once if any step needs root; individual calls still prompt
# if the cached credential expires during long operations.
if [ "$needs_sudo" = 1 ]; then
  sudo -v || add_warning "sudo authentication failed; system changes may fail"
fi
snapshot_pre_uninstall
dotfiles_backup_finish >/dev/null 2>&1 || true

execute_user_files
execute_herdr_plugins
# Special hooks before generic paths and before binary removal.
special_loop_found_lerd=0
special_loop_found_pia=0
for plan_entry in "${plan_artifacts[@]}"; do
  IFS=$SEP read -r plan_label _rest <<<"$plan_entry"
  case $plan_label in
    lerd) special_loop_found_lerd=1 ;;
    pia) special_loop_found_pia=1 ;;
  esac
done
[ "$special_loop_found_lerd" = 0 ] || execute_lerd_hook
[ "$special_loop_found_pia" = 0 ] || execute_pia_hook
execute_openbot_server_hook
execute_generic_artifacts
execute_rc_cleanup
deferred_jq_pkg=""
execute_packages
execute_system_files
execute_tweaks

# Remove jq last: while earlier steps may have failed, state.json must stay
# readable so a rerun can resume.
if [ "$failures" -eq 0 ] && [ -n "$deferred_jq_pkg" ]; then
  if sudo env DEBIAN_FRONTEND=noninteractive apt-get purge -y "$deferred_jq_pkg"; then
    say "purged $deferred_jq_pkg"
  else
    finish_failure "purge $deferred_jq_pkg"
  fi
fi

if systemctl --user is-active --quiet lerd-dns 2>/dev/null &&
   [ ! -e "$HOME/.local/share/lerd/dnsmasq/99-pia.conf" ]; then
  systemctl --user restart lerd-dns >/dev/null 2>&1 || true
fi
systemctl --user daemon-reload >/dev/null 2>&1 || true

if [ "$failures" -gt 0 ]; then
  say ""
  say "Uninstall finished with $failures failure(s); state manifest kept so a re-run can resume."
  for ((plan_i = warnings_at_prompt; plan_i < ${#plan_warnings[@]}; plan_i++)); do
    say "warning: ${plan_warnings[$plan_i]}"
  done
  exit 1
fi

cleanup_state_after_success
say ""
say "Uninstall complete."
if [ "$keep_cli" = 1 ]; then
  say "CLI footprint kept; state manifest, update timer and backup sets are intact."
else
  say "Backup sets kept in $DOTFILES_BACKUP_DIR; state manifest and logs removed."
fi
say "Repository checkout left in place: $repo_dir"
if [ -d /var/lib/openbot ]; then
  say "Kept OpenBot data and user: /var/lib/openbot (remove account data manually if wanted)"
fi
for ((plan_i = warnings_at_prompt; plan_i < ${#plan_warnings[@]}; plan_i++)); do
  say "note: ${plan_warnings[$plan_i]}"
done
exit 0
