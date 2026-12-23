# Shared helpers for install.sh, bin/dotfiles and the update functions.
# Sourced, not executed; keep this file quiet.

DOTFILES_STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
DOTFILES_STATE_FILE="$DOTFILES_STATE_DIR/state.json"
DOTFILES_BACKUP_DIR="$DOTFILES_STATE_DIR/backups"
DOTFILES_BACKUP_KEEP="${DOTFILES_BACKUP_KEEP:-10}"

dotfiles_now() { date -u +%FT%TZ; }

dotfiles_repo_root() {
  if [ -n "${DOTFILES_REPO_ROOT:-}" ] && [ -d "$DOTFILES_REPO_ROOT" ]; then
    printf '%s\n' "$DOTFILES_REPO_ROOT"
    return 0
  fi
  local link
  link=$(readlink -f "$HOME/.bashrc.d" 2>/dev/null) || link=
  if [ -n "$link" ] && [ -d "$link" ]; then
    dirname "$link"
    return 0
  fi
  return 1
}

# Remove global skills named in packages/skills-remove.txt that are still
# installed. `skills` only deletes skills removed upstream when it can prompt,
# and install.sh/update-dev-tools run it non-interactively, so they are listed.
# Usage: dotfiles_prune_skills [repo_dir]
dotfiles_prune_skills() {
  local repo_dir=${1:-} list name
  [ -n "$repo_dir" ] || repo_dir=$(dotfiles_repo_root 2>/dev/null) || return 0
  list="$repo_dir/packages/skills-remove.txt"
  [ -r "$list" ] || return 0
  command -v bunx >/dev/null 2>&1 || return 0
  while IFS= read -r name; do
    case $name in ''|'#'*) continue ;; esac
    if [ -d "$HOME/.agents/skills/$name" ] || [ -d "$HOME/.claude/skills/$name" ]; then
      if env AI_AGENT=opencode bunx skills remove -g -y "$name" >/dev/null 2>&1; then
        printf 'removed global skill: %s\n' "$name"
      fi
    fi
  done <"$list"
}

dotfiles_sha256() {
  [ -f "$1" ] || return 1
  sha256sum "$1" | cut -d' ' -f1
}

# Verify a file against an expected SHA-256. Returns 0 on match, 1 on mismatch.
dotfiles_verify_sha256() {
  local file=$1 expected=$2 actual
  [ -n "$expected" ] && [ -f "$file" ] || return 1
  actual=$(dotfiles_sha256 "$file") || return 1
  [ "$actual" = "$expected" ]
}

# Print the published opencode desktop .deb SHA-256 for amd64 or arm64.
dotfiles_opencode_deb_sha256() {
  local arch=$1
  curl -fsSL --max-time 20 https://opencode.ai/update/api/latest/desktop/opencode 2>/dev/null |
    jq -r --arg key "opencode-desktop-linux-$arch.deb" '.metadata.files[$key].sha256 // empty' 2>/dev/null
}

# Print the latest Bitwarden desktop release as "<version> <amd64 .deb url>".
# The desktop app has no apt repo and no stable download URL: its .deb is a
# GitHub release asset named after the version. The newest release in the
# repository is often the web or CLI app, so the desktop-v tags are filtered.
dotfiles_bitwarden_release() {
  local json tag
  json=$(curl -fsSL --max-time 20 \
    'https://api.github.com/repos/bitwarden/clients/releases?per_page=100' 2>/dev/null) || return 1
  tag=$(printf '%s' "$json" |
    jq -r '[.[] | select(.tag_name | startswith("desktop-v"))][0].tag_name // empty' 2>/dev/null) || return 1
  [ -n "$tag" ] || return 1
  printf '%s %s\n' "${tag#desktop-v}" \
    "https://github.com/bitwarden/clients/releases/download/$tag/bit-Bitwarden-${tag#desktop-v}-amd64.deb"
}

# --- OpenBot ---------------------------------------------------------------

# The desktop app is one AppImage; its own updater and update-user-tools both
# replace this exact path, so the launcher and AppArmor profile stay valid.
dotfiles_openbot_desktop_app() {
  printf '%s\n' "$HOME/Applications/OpenBot/OpenBot.AppImage"
}

# Print an OpenBot AppImage's version from the desktop file inside it. Unlike a
# marker file this stays correct after the app updates itself, and extracting
# one entry is instant.
dotfiles_openbot_version() {
  local app=${1:-} tmp version
  [ -n "$app" ] && [ -x "$app" ] || return 1
  tmp=$(mktemp -d) || return 1
  if ! ( cd "$tmp" && "$app" --appimage-extract 'openbot.desktop' >/dev/null 2>&1 ); then
    rm -rf "$tmp"
    return 1
  fi
  version=$(sed -n 's/^X-AppImage-Version=//p' "$tmp/squashfs-root/openbot.desktop" 2>/dev/null |
    head -n 1)
  rm -rf "$tmp"
  [ -n "$version" ] && printf '%s\n' "$version"
}

# The server keeps the same desktop file under /opt/OpenBot/app, readable
# without sudo.
dotfiles_openbot_server_version() {
  sed -n 's/^X-AppImage-Version=//p' /opt/OpenBot/app/*.desktop 2>/dev/null | head -n 1
}

dotfiles_openbot_server_installed() {
  [ -x /usr/local/bin/openbot ] && [ -d /opt/OpenBot/app ]
}

# --- state -----------------------------------------------------------------

dotfiles_state_init() {
  command -v jq >/dev/null 2>&1 || return 1
  mkdir -p "$DOTFILES_STATE_DIR" || return 1
  chmod 700 "$DOTFILES_STATE_DIR" 2>/dev/null || true
  if [ ! -f "$DOTFILES_STATE_FILE" ]; then
    jq -n --arg host "$(hostname 2>/dev/null || echo unknown)" --arg now "$(dotfiles_now)" \
      '{schema:2,host:$host,updated_at:$now,repo:{},managed_files:[],tools:{},backups:[],last_run:{},opencode:{},
        attribution:{packages:[],gui_packages:[],server_packages:[],artifacts:{},system_files:[],tweaks:{},origin:{},origin_backup:{}}}' \
      >"$DOTFILES_STATE_FILE" || return 1
    chmod 600 "$DOTFILES_STATE_FILE" 2>/dev/null || true
    return 0
  fi
  local tmp
  tmp=$(mktemp "${DOTFILES_STATE_DIR}/state.XXXXXX") || return 1
  if ! jq '
    (.schema // 1) as $old_schema |
    .schema = 2 |
    .attribution = ((.attribution // {}) |
      .legacy = (if .legacy == null then ($old_schema < 2) else .legacy end) |
      .packages = (.packages // []) |
      .gui_packages = (.gui_packages // []) |
      .server_packages = (.server_packages // []) |
      .artifacts = (.artifacts // {}) |
      .system_files = (.system_files // []) |
      .tweaks = (.tweaks // {}) |
      .origin = (.origin // {}) |
      .origin_backup = (.origin_backup // {})
    ) | .updated_at=$now
  ' --arg now "$(dotfiles_now)" "$DOTFILES_STATE_FILE" >"$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  chmod 600 "$tmp" 2>/dev/null || true
  mv -f "$tmp" "$DOTFILES_STATE_FILE"
}

# Usage: dotfiles_state_merge <filter> [jq options...]
dotfiles_state_merge() {
  local filter=$1
  shift
  dotfiles_state_init || return 1
  local tmp
  tmp=$(mktemp "${DOTFILES_STATE_DIR}/state.XXXXXX") || return 1
  if jq "$@" "$filter" "$DOTFILES_STATE_FILE" >"$tmp"; then
    chmod 600 "$tmp" 2>/dev/null || true
    mv "$tmp" "$DOTFILES_STATE_FILE"
  else
    rm -f "$tmp"
    return 1
  fi
}

dotfiles_state_repo() {
  local root=${1:-} commit remote
  [ -n "$root" ] || root=$(dotfiles_repo_root) || return 1
  commit=$(git -C "$root" rev-parse --short HEAD 2>/dev/null || true)
  remote=$(git -C "$root" config --get remote.origin.url 2>/dev/null || true)
  dotfiles_state_merge '.repo={path:$root,commit:$commit,remote:$remote} | .updated_at=$now' \
    --arg root "$root" --arg commit "$commit" --arg remote "$remote" --arg now "$(dotfiles_now)"
}

# Usage: dotfiles_state_file <target> [source] [kind] [sha] [backup] [existed] [restore]
dotfiles_state_file() {
  local target=$1 source=${2:-} kind=${3:-file} sha=${4:-} backup=${5:-} existed=${6:-1} restore=${7:-1}
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) |
      .origin = (.origin // {}) |
      .origin_backup = (.origin_backup // {}) |
      .origin[$target] = (if .origin[$target] == null then ($existed == "1") else .origin[$target] end) |
      (if $backup != "" then .origin_backup[$target] = (if .origin_backup[$target] == null then $backup else .origin_backup[$target] end) else . end)
    ) |
    .managed_files = ((.managed_files // []) | map(select(.target != $target)) + [{
      target:$target, source:$source, kind:$kind, sha256:$sha, backup:$backup,
      existed:($existed == "1"), restore:($restore == "1")
    }]) | .updated_at=$now
  ' --arg target "$target" --arg source "$source" --arg kind "$kind" --arg sha "$sha" \
    --arg backup "$backup" --arg existed "$existed" --arg restore "$restore" --arg now "$(dotfiles_now)"
}

dotfiles_state_packages_add() {
  [ "$#" -gt 0 ] || return 0
  local pkgs
  pkgs=$(printf '%s\n' "$@" | jq -R . | jq -s 'map(select(length > 0))') || return 1
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .packages = (((.packages // []) + $pkgs) | unique)) |
    .updated_at=$now
  ' --argjson pkgs "$pkgs" --arg now "$(dotfiles_now)"
}

dotfiles_state_gui_packages_add() {
  [ "$#" -gt 0 ] || return 0
  local pkgs
  pkgs=$(printf '%s\n' "$@" | jq -R . | jq -s 'map(select(length > 0))') || return 1
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .gui_packages = (((.gui_packages // []) + $pkgs) | unique)) |
    .updated_at=$now
  ' --argjson pkgs "$pkgs" --arg now "$(dotfiles_now)"
}

dotfiles_state_server_packages_add() {
  [ "$#" -gt 0 ] || return 0
  local pkgs
  pkgs=$(printf '%s\n' "$@" | jq -R . | jq -s 'map(select(length > 0))') || return 1
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .server_packages = (((.server_packages // []) + $pkgs) | unique)) |
    .updated_at=$now
  ' --argjson pkgs "$pkgs" --arg now "$(dotfiles_now)"
}

# Record a path installed by a vendor installer or skill/plugin command. The
# first recorded existence wins across reruns.
# Usage: dotfiles_state_artifact <label> <category> <existed:0|1> <path>
dotfiles_state_artifact() {
  local label=$1 category=$2 existed=$3 path=$4
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .artifacts = (.artifacts // {})) |
    if .attribution.artifacts[$path] == null then
      .attribution.artifacts[$path] = {label:$label, category:$category, existed:($existed == "1")}
    else . end |
    .updated_at=$now
  ' --arg label "$label" --arg category "$category" --arg existed "$existed" \
    --arg path "$path" --arg now "$(dotfiles_now)"
}

# Snapshot current existence of candidate artifact paths before an installer
# runs. Reruns preserve the first recorded result.
# Usage: dotfiles_attribution_spy <label> <category> <path>...
dotfiles_attribution_spy() {
  local label=$1 category=$2 path existed
  shift 2
  for path in "$@"; do
    existed=0
    if [ -e "$path" ] || [ -L "$path" ]; then existed=1; fi
    dotfiles_state_artifact "$label" "$category" "$existed" "$path" || return 1
  done
}

# Record a system-level file change (owned by root, so restored with sudo).
# Usage: dotfiles_state_system_file <target> <kind> <existed:0|1> <backup> <sha> <mode>
dotfiles_state_system_file() {
  local target=$1 kind=$2 existed=$3 backup=$4 sha=$5 mode=$6
  dotfiles_state_merge '
    .schema = 2 |
    .attribution = ((.attribution // {}) | .system_files = (.system_files // [])) |
    .attribution.system_files = ((.attribution.system_files // []) |
      map(select(.target != $target)) + [{
        target:$target, kind:$kind, existed:($existed == "1"),
        backup:$backup, sha256:$sha, mode:$mode
      }]) |
    .updated_at=$now
  ' --arg target "$target" --arg kind "$kind" --arg existed "$existed" \
    --arg backup "$backup" --arg sha "$sha" --arg mode "$mode" --arg now "$(dotfiles_now)"
}

dotfiles_state_tool() {
  local name=$1 version=${2:-} source=${3:-}
  dotfiles_state_merge '.tools[$name]={version:$version,source:$source,checked_at:$now} | .updated_at=$now' \
    --arg name "$name" --arg version "$version" --arg source "$source" --arg now "$(dotfiles_now)"
}

dotfiles_state_last_run() {
  local name=$1
  dotfiles_state_merge '.last_run[$name]=$now | .updated_at=$now' \
    --arg name "$name" --arg now "$(dotfiles_now)"
}

# --- installer attribution ------------------------------------------------

DOTFILES_SYSTEM_SNAPSHOT_DIRS=(
  /etc/apt/sources.list.d
  /etc/apt/keyrings
  /usr/share/keyrings
  /etc/apt/trusted.gpg.d
)
DOTFILES_SYSTEM_SNAPSHOT_FILES=(
  /etc/apt/sources.list
  /etc/docker/daemon.json
  /etc/apparmor.d/openbot
)

# Print the currently installed dpkg package names, one per line.
dotfiles_installed_packages() {
  dpkg-query -W -f='${db:Status-Status} ${binary:Package}\n' 2>/dev/null |
    awk '$1 == "installed" { print $2 }' | sort -u
}

# Snapshot system repo/key files into <out>.list (tab-separated) and copies
# under <out>.files<absolute path> so pre-existing content can be restored.
_dotfiles_system_snapshot() {
  local out=$1 p d f mode sha dest
  mkdir -p "$out.files" || return 1
  : > "$out.list" || return 1
  {
    for d in "${DOTFILES_SYSTEM_SNAPSHOT_DIRS[@]}"; do
      if [ -d "$d" ]; then
        find "$d" -xdev -mindepth 1 -maxdepth 1 \( -type f -o -type l \) -print 2>/dev/null || true
      fi
    done
    for f in "${DOTFILES_SYSTEM_SNAPSHOT_FILES[@]}"; do
      if [ -e "$f" ] || [ -L "$f" ]; then printf '%s\n' "$f"; fi
    done
  } | sort -u | while IFS= read -r p; do
    [ -n "$p" ] || continue
    if [ -L "$p" ]; then
      printf 'L\t%s\t%s\n' "$p" "$(readlink "$p" 2>/dev/null || true)" >> "$out.list"
    elif [ -f "$p" ] && [ -r "$p" ]; then
      mode=$(stat -c '%a' "$p" 2>/dev/null || printf '644')
      sha=$(sha256sum "$p" 2>/dev/null | cut -d' ' -f1) || continue
      [ -n "$sha" ] || continue
      dest="$out.files$p"
      mkdir -p "${dest%/*}" 2>/dev/null || true
      cp -p -- "$p" "$dest" 2>/dev/null || true
      printf 'F\t%s\t%s\t%s\n' "$p" "$mode" "$sha" >> "$out.list"
    fi
  done
  return 0
}

# Start recording what this install run changes: installed packages and
# system repo/key/config files, so vendor installers are covered too.
dotfiles_attribution_begin() {
  DOTFILES_ATTRIBUTION_WORK=$(mktemp -d "${TMPDIR:-/tmp}/dotfiles-attr.XXXXXX") || return 1
  dotfiles_installed_packages > "$DOTFILES_ATTRIBUTION_WORK/pkgs.before" || return 1
  _dotfiles_system_snapshot "$DOTFILES_ATTRIBUTION_WORK/sys.before" || true
  return 0
}

dotfiles_attribution_cleanup() {
  if [ -n "${DOTFILES_ATTRIBUTION_WORK:-}" ] && [ -d "$DOTFILES_ATTRIBUTION_WORK" ]; then
    rm -rf -- "$DOTFILES_ATTRIBUTION_WORK"
  fi
  DOTFILES_ATTRIBUTION_WORK=
}

# Copy a baseline system file into the current backup set and record it in the
# backup manifest (restore=0: dotfiles restore skips root files). Prints the
# absolute backup path.
_dotfiles_system_backup_baseline() {
  local work=$1 path=$2 sig=$3 baseline dest mode sha
  baseline="$work/sys.before.files$path"
  [ -f "$baseline" ] || return 1
  dotfiles_backup_begin || return 1
  dest="$DOTFILES_BACKUP_SET/_system$path"
  mkdir -p "${dest%/*}" || return 1
  cp -p -- "$baseline" "$dest" || return 1
  mode=$(printf '%s' "$sig" | cut -d'|' -f2)
  sha=$(printf '%s' "$sig" | cut -d'|' -f3)
  dotfiles_backup_record "$path" "_system$path" file "$sha" "$mode" 1 0 0 || return 1
  printf '%s\n' "$dest"
}

# Finish attribution: diff packages and system files, record additions, and
# back up any pre-existing files install.sh overwrote.
dotfiles_attribution_finish() {
  local work=${DOTFILES_ATTRIBUTION_WORK:-}
  [ -n "$work" ] && [ -d "$work" ] || return 0
  [ -f "$work/finish.done" ] && return 0
  : > "$work/finish.done" 2>/dev/null || true
  command -v jq >/dev/null 2>&1 || return 0
  [ -f "$DOTFILES_STATE_FILE" ] || return 0
  # Ensure the backup set variables live in this shell, not only in a
  # command-substitution subshell when a system baseline is copied.
  dotfiles_backup_begin || true

  local added_file="$work/pkgs.added"
  dotfiles_installed_packages > "$work/pkgs.after" || true
  comm -13 "$work/pkgs.before" "$work/pkgs.after" > "$added_file" 2>/dev/null || true
  if [ -s "$added_file" ]; then
    local added_pkgs=()
    mapfile -t added_pkgs < "$added_file"
    dotfiles_state_packages_add "${added_pkgs[@]}" || true
  fi

  _dotfiles_system_snapshot "$work/sys.after" || true
  declare -A before_sig=() after_sig=()
  local typ path mode sha rest
  if [ -f "$work/sys.before.list" ]; then
    while IFS=$'\t' read -r typ path mode sha; do
      [ -n "${path:-}" ] || continue
      if [ "$typ" = L ]; then before_sig["$path"]="L|$mode"; else before_sig["$path"]="F|$mode|$sha"; fi
    done < "$work/sys.before.list"
  fi
  if [ -f "$work/sys.after.list" ]; then
    while IFS=$'\t' read -r typ path mode sha; do
      [ -n "${path:-}" ] || continue
      if [ "$typ" = L ]; then after_sig["$path"]="L|$mode"; else after_sig["$path"]="F|$mode|$sha"; fi
    done < "$work/sys.after.list"
  fi
  {
    for path in "${!before_sig[@]}"; do printf '%s\n' "$path"; done
    for path in "${!after_sig[@]}"; do printf '%s\n' "$path"; done
  } | sort -u > "$work/sys.paths"

  local before after backup base_mode after_sha moved
  while IFS= read -r path; do
    [ -n "$path" ] || continue
    before=${before_sig[$path]:-}
    after=${after_sig[$path]:-}
    [ "$before" = "$after" ] && continue
    if [ -z "$before" ] && [ -n "$after" ]; then
      typ=${after%%|*}; rest=${after#*|}
      if [ "$typ" = L ]; then
        dotfiles_state_system_file "$path" file 0 "" "" "" || true
      else
        base_mode=${rest%%|*}; after_sha=${rest#*|}
        dotfiles_state_system_file "$path" file 0 "" "$after_sha" "$base_mode" || true
      fi
    elif [ -n "$before" ] && [ -z "$after" ]; then
      moved="/var/backups/apt-sources/$(basename "$path").bak-${stamp:-}"
      if [ -f "$moved" ]; then
        dotfiles_state_system_file "$path" moved 1 "$moved" "" "" || true
      else
        backup=""
        base_mode=""
        if [ "${before%%|*}" = F ]; then
          backup=$(_dotfiles_system_backup_baseline "$work" "$path" "$before" 2>/dev/null) || backup=""
          base_mode=$(printf '%s' "$before" | cut -d'|' -f2)
        fi
        dotfiles_state_system_file "$path" file 1 "$backup" "" "$base_mode" || true
      fi
    else
      after_sha=""
      if [ "${after%%|*}" = F ]; then after_sha=${after##*|}; fi
      backup=""
      base_mode=""
      if [ "${before%%|*}" = F ]; then
        backup=$(_dotfiles_system_backup_baseline "$work" "$path" "$before" 2>/dev/null) || backup=""
        base_mode=$(printf '%s' "$before" | cut -d'|' -f2)
      fi
      dotfiles_state_system_file "$path" file 1 "$backup" "$after_sha" "$base_mode" || true
    fi
  done < "$work/sys.paths"
  return 0
}

# Record package changes since a snapshot file in the given attribution list.
dotfiles_attribution_packages_since() {
  local field=$1 before=$2 after added
  [ -f "$before" ] || return 0
  after=$(mktemp) || return 1
  added=$(mktemp) || { rm -f "$after"; return 1; }
  dotfiles_installed_packages > "$after" || true
  comm -13 "$before" "$after" > "$added" 2>/dev/null || true
  if [ -s "$added" ]; then
    local pkgs=()
    mapfile -t pkgs < "$added"
    case $field in
      gui) dotfiles_state_gui_packages_add "${pkgs[@]}" || true ;;
      server) dotfiles_state_server_packages_add "${pkgs[@]}" || true ;;
    esac
  fi
  rm -f "$after" "$added"
}

# Record package changes since a snapshot file as GUI-side additions.
dotfiles_attribution_record_gui_since() {
  dotfiles_attribution_packages_since gui "$1"
}

# Record package changes since a snapshot file as OpenBot server additions.
dotfiles_attribution_record_server_since() {
  dotfiles_attribution_packages_since server "$1"
}

# True when install.sh was run with --only-cli, so GUI applications are not
# part of this machine. Recorded in the state manifest; DOTFILES_ONLY_CLI=1 or
# =0 overrides it for one run (the updaters' --only-cli and --all options).
dotfiles_only_cli() {
  case ${DOTFILES_ONLY_CLI:-} in
    1) return 0 ;;
    0) return 1 ;;
  esac
  [ -r "$DOTFILES_STATE_FILE" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1
  [ "$(jq -r '.install.only_cli // false' "$DOTFILES_STATE_FILE" 2>/dev/null)" = true ]
}

# --- marker blocks ---------------------------------------------------------

# Replace a marker block and keep everything outside it. With backup=1, back
# up the file first when the block actually changes.
# Usage: dotfiles_upsert_block <file> <start> <end> <content> [backup]
dotfiles_upsert_block() {
  local file=$1 start=$2 end=$3 content=$4 backup=${5:-0}
  local tmp mode has_start has_end
  [ -e "$file" ] || : >"$file"
  has_start=$(grep -cxF "$start" "$file" 2>/dev/null || true)
  has_end=$(grep -cxF "$end" "$file" 2>/dev/null || true)
  has_start=${has_start:-0}
  has_end=${has_end:-0}
  [ "$has_start" = "$has_end" ] || return 2

  tmp=$(mktemp) || return 1
  awk -v s="$start" -v e="$end" '
    $0==s {skip=1; next}
    $0==e {skip=0; next}
    !skip {print}
  ' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }
  printf '%s\n%s\n%s\n' "$start" "$content" "$end" >>"$tmp" || { rm -f "$tmp"; return 1; }

  if cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi
  if [ "$backup" = 1 ]; then
    dotfiles_backup_file "$file" 1 || return 1
  fi
  mode=$(stat -c '%a' "$file" 2>/dev/null || echo 644)
  chmod "$mode" "$tmp" 2>/dev/null || true
  mv "$tmp" "$file"
}

# Ensure `<table>.<key> = <value>` in a TOML file without touching the rest.
# Creates the file and table when missing, replaces the key only when its value
# differs, and keeps everything else (comments, other tables) intact. With
# backup=1, back up the file first when it actually changes.
# Usage: dotfiles_toml_ensure_bool <file> <table> <key> <true|false> [backup]
dotfiles_toml_ensure_bool() {
  local file=$1 table=$2 key=$3 value=$4 backup=${5:-0}
  local tmp mode
  case $file in
    */*) mkdir -p "${file%/*}" || return 1 ;;
  esac
  [ -e "$file" ] || : >"$file"
  tmp=$(mktemp) || return 1
  awk -v table="$table" -v key="$key" -v value="$value" '
    function header(s) {
      sub(/[ \t]*#.*/, "", s)
      gsub(/^[ \t]+|[ \t]+$/, "", s)
      if (s ~ /^\[/) {
        gsub(/^\[[ \t]+/, "[", s)
        gsub(/[ \t]+\]$/, "]", s)
      }
      return s
    }
    function is_key(s) {
      return s ~ ("^[ \t]*" key "[ \t]*=")
    }
    function is_false(s,   t) {
      t = s
      sub(/#.*/, "", t)
      sub("^[ \t]*" key "[ \t]*=[ \t]*", "", t)
      gsub(/[ \t]+$/, "", t)
      return t == "false"
    }
    function flush(   i, last) {
      if (!in_target) return
      last = 0
      for (i = 2; i <= count; i++) {
        if (is_key(section[i])) found = 1
        if (section[i] !~ /^[ \t]*$/) last = i
      }
      print section[1]
      for (i = 2; i <= count; i++) {
        if (is_key(section[i])) {
          print (is_false(section[i]) ? section[i] : key " = " value)
        } else {
          print section[i]
          if (i == last && !found) print key " = " value
        }
      }
      if (!found && last == 0) print key " = " value
      in_target = 0
      count = 0
      found = 0
    }
    {
      h = header($0)
      if (h ~ /^\[[A-Za-z0-9_.-]+\]$/) {
        flush()
        if (h == "[" table "]") {
          in_target = 1
          seen_target = 1
          count = 1
          section[1] = $0
          next
        }
        print
        next
      }
      if (in_target) {
        count++
        section[count] = $0
        next
      }
      print
    }
    END {
      flush()
      if (!seen_target) {
        if (NR > 0) print ""
        print "[" table "]"
        print key " = " value
      }
    }
  ' "$file" >"$tmp" || { rm -f "$tmp"; return 1; }

  if cmp -s "$tmp" "$file"; then
    rm -f "$tmp"
    return 0
  fi
  if [ "$backup" = 1 ]; then
    dotfiles_backup_file "$file" 1 || { rm -f "$tmp"; return 1; }
  fi
  mode=$(stat -c '%a' "$file" 2>/dev/null || echo 644)
  chmod "$mode" "$tmp" 2>/dev/null || true
  mv "$tmp" "$file"
}

# --- backups ---------------------------------------------------------------

dotfiles_backup_begin() {
  [ -n "${DOTFILES_BACKUP_SET:-}" ] && return 0
  local stamp
  mkdir -p "$DOTFILES_BACKUP_DIR" || return 1
  chmod 700 "$DOTFILES_BACKUP_DIR" 2>/dev/null || true
  stamp=$(date +%Y%m%d-%H%M%S)
  DOTFILES_BACKUP_SET="$DOTFILES_BACKUP_DIR/$stamp"
  if [ -e "$DOTFILES_BACKUP_SET" ]; then
    DOTFILES_BACKUP_SET="$DOTFILES_BACKUP_DIR/$stamp-$$"
  fi
  mkdir -p "$DOTFILES_BACKUP_SET" || return 1
  chmod 700 "$DOTFILES_BACKUP_SET" 2>/dev/null || true
  DOTFILES_BACKUP_ENTRIES="$DOTFILES_BACKUP_SET/.entries.jsonl"
  : >"$DOTFILES_BACKUP_ENTRIES" || return 1
}

# Usage: dotfiles_backup_record <target> <backup-rel> [kind] [sha] [mode] [existed] [restore] [redacted]
dotfiles_backup_record() {
  local target=$1 backup=$2 kind=${3:-file} sha=${4:-} mode=${5:-} existed=${6:-1} restore=${7:-1} redacted=${8:-0}
  [ -n "${DOTFILES_BACKUP_SET:-}" ] || return 1
  jq -cn --arg target "$target" --arg backup "$backup" --arg kind "$kind" --arg sha "$sha" \
    --arg mode "$mode" --arg existed "$existed" --arg restore "$restore" --arg redacted "$redacted" \
    '{target:$target,backup:$backup,kind:$kind,sha256:$sha,mode:$mode,existed:($existed=="1"),restore:($restore=="1"),redacted:($redacted=="1")}' \
    >>"$DOTFILES_BACKUP_ENTRIES"
}

# Copy an existing path into the current backup set.
# Usage: dotfiles_backup_file <target> [restore] [kind]
dotfiles_backup_file() {
  local target=$1 restore=${2:-1} kind=${3:-} rel dest sha mode
  dotfiles_backup_begin || return 1
  if [ ! -e "$target" ] && [ ! -L "$target" ]; then
    dotfiles_backup_record "$target" "" "$kind" "" "" 0 "$restore" 0
    return 0
  fi
  if [ -z "$kind" ]; then
    if [ -L "$target" ]; then kind='symlink'
    elif [ -d "$target" ]; then kind='dir'
    else kind='file'
    fi
  fi
  case $target in
    "$HOME"/*) rel=${target#"$HOME"/} ;;
    *) rel="_root$target" ;;
  esac
  dest="$DOTFILES_BACKUP_SET/$rel"
  mkdir -p "$(dirname "$dest")" || return 1
  cp -a -- "$target" "$dest" || return 1
  sha=
  [ "$kind" = file ] && sha=$(dotfiles_sha256 "$target")
  mode=$(stat -c '%a' "$target" 2>/dev/null || true)
  dotfiles_backup_record "$target" "$rel" "$kind" "$sha" "$mode" 1 "$restore" 0
}

# Record a path that did not exist before this run.
dotfiles_backup_missing() {
  local target=$1 restore=${2:-1}
  dotfiles_backup_begin || return 1
  dotfiles_backup_record "$target" "" file "" "" 0 "$restore" 0
}

# Copy an arbitrary source file into the backup set under the target's path.
dotfiles_backup_copy() {
  local target=$1 source=$2 restore=${3:-1} kind=${4:-file}
  local rel dest sha mode
  dotfiles_backup_begin || return 1
  case $target in
    "$HOME"/*) rel=${target#"$HOME"/} ;;
    *) rel="_root$target" ;;
  esac
  dest="$DOTFILES_BACKUP_SET/$rel"
  mkdir -p "$(dirname "$dest")" || return 1
  cp -a -- "$source" "$dest" || return 1
  sha=
  [ "$kind" = file ] && sha=$(dotfiles_sha256 "$dest")
  mode=$(stat -c '%a' "$source" 2>/dev/null || true)
  dotfiles_backup_record "$target" "$rel" "$kind" "$sha" "$mode" 1 "$restore" 0
}

# Snapshot user-authored OpenCode config plus plugin code. JSON values under
# env/apiKey/token/secret/password keys are dropped; credential stores and
# installed skills are never copied. Snapshots are excluded from restore.
dotfiles_backup_opencode() {
  local dir="$HOME/.config/opencode" f d rel
  [ -d "$dir" ] || return 0
  dotfiles_backup_begin || return 1
  for f in opencode.jsonc tui.jsonc cli.json; do
    [ -f "$dir/$f" ] || continue
    jq -e . "$dir/$f" >/dev/null 2>&1 || continue
    rel="opencode/$f"
    mkdir -p "$DOTFILES_BACKUP_SET/opencode" || return 1
    if jq 'walk(if type=="object" then with_entries(select((.key|test("env|api.?key|token|secret|password";"i"))|not)) else . end)' \
      "$dir/$f" >"$DOTFILES_BACKUP_SET/$rel"; then
      dotfiles_backup_record "$dir/$f" "$rel" file "$(dotfiles_sha256 "$DOTFILES_BACKUP_SET/$rel")" 600 1 0 1
    else
      rm -f "$DOTFILES_BACKUP_SET/$rel"
    fi
  done
  for f in AGENTS.md herdr-tui-session.js; do
    [ -f "$dir/$f" ] || continue
    dotfiles_backup_copy "$dir/$f" "$dir/$f" 0 file
  done
  for d in commands plugins herdr-opencode; do
    [ -d "$dir/$d" ] || continue
    dotfiles_backup_copy "$dir/$d" "$dir/$d" 0 dir
  done
}

dotfiles_backup_prune() {
  local keep=${DOTFILES_BACKUP_KEEP:-10}
  case $keep in ''|*[!0-9]*) keep=10 ;; esac
  mapfile -t _dotfiles_sets < <(
    find "$DOTFILES_BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null |
      sort -nr | tail -n +$((keep + 1)) | cut -d' ' -f2-
  )
  local d existing
  for d in "${_dotfiles_sets[@]}"; do
    rm -rf -- "$d"
  done
  unset _dotfiles_sets
  existing=$(find "$DOTFILES_BACKUP_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%p\n' 2>/dev/null |
    jq -R -s 'split("\n") | map(select(length > 0))')
  dotfiles_state_merge '.backups = [.backups[] | select(.path as $p | ($existing | index($p)) != null)]' \
    --argjson existing "$existing" || true
}

dotfiles_backup_finish() {
  [ -n "${DOTFILES_BACKUP_SET:-}" ] || return 0
  local set=$DOTFILES_BACKUP_SET entries=$DOTFILES_BACKUP_ENTRIES count=0 created
  if [ -s "$entries" ]; then
    count=$(wc -l <"$entries")
    created=$(dotfiles_now)
    if jq -s --arg created "$created" --arg host "$(hostname 2>/dev/null || echo unknown)" \
      --arg repo "$(dotfiles_repo_root || true)" \
      '{schema:1,created_at:$created,host:$host,repo:$repo,entries:.}' "$entries" \
      >"$set/manifest.json"; then
      chmod 600 "$set/manifest.json" 2>/dev/null || true
      rm -f "$entries"
      dotfiles_state_merge '
        .backups = ((.backups // []) | map(select(.path != $path)) + [{
          path:$path, created_at:$created, entries:($entries|tonumber)
        }]) | .last_backup=$path | .updated_at=$created
      ' --arg path "$set" --arg created "$created" --arg entries "$count" || true
    else
      rm -f "$set/manifest.json"
    fi
  else
    rm -rf -- "$set"
  fi
  if [ "${DOTFILES_BACKUP_NO_PRUNE:-0}" != 1 ]; then
    dotfiles_backup_prune
  fi
  unset DOTFILES_BACKUP_SET DOTFILES_BACKUP_ENTRIES
}
