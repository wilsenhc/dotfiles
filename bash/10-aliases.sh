# Shell aliases and update functions.
# Loaded from ~/.bashrc.d/ by the managed block in ~/.bashrc; see docs/bashrc.md.

# Share state/backup helpers with install.sh and bin/dotfiles without making
# every shell depend on ~/.local/bin being on PATH.
_dotfiles_fragment=$(readlink -f "${BASH_SOURCE[0]}" 2>/dev/null || true)
if [ -n "$_dotfiles_fragment" ]; then
  _dotfiles_repo=$(dirname "$(dirname "$_dotfiles_fragment")")
  if [ -r "$_dotfiles_repo/lib/dotfiles.sh" ]; then
    # shellcheck disable=SC1090
    . "$_dotfiles_repo/lib/dotfiles.sh"
  fi
fi
unset _dotfiles_fragment _dotfiles_repo

# laravel artisan
alias art='[ -f artisan ] && php artisan'

# laravel sail alias
alias sail='sh $([ -f sail ] && echo sail || echo vendor/bin/sail)'

# internal: install the opencode desktop .deb after verifying the publisher's
# SHA-256 from the desktop manifest.
_udt_opencode_install() {
  local version=$1 arch=$2 deb expected rc
  deb=$(mktemp --suffix=.deb) || return 1
  if ! curl -fsSL "https://opencode.ai/files/bin/$version/opencode-desktop-linux-$arch.deb" -o "$deb"; then
    rm -f "$deb"
    return 1
  fi
  expected=$(dotfiles_opencode_deb_sha256 "$arch")
  if [ -z "$expected" ]; then
    printf 'warning: opencode desktop checksum unavailable; continuing\n' >&2
  elif ! dotfiles_verify_sha256 "$deb" "$expected"; then
    printf 'error: opencode desktop checksum mismatch\n' >&2
    rm -f "$deb"
    return 1
  fi
  sudo -n apt-get install -y "$deb"
  rc=$?
  rm -f "$deb"
  return "$rc"
}

# internal: install an opencode-rune .deb from "<tag> <version> <sha256> <url>"
# after verifying the publisher's SHA-256.
_udt_opencode_rune_install() {
  local sha url deb rc
  read -r _ _ sha url <<<"$1"
  [ -n "$url" ] || return 1
  deb=$(mktemp --suffix=.deb) || return 1
  if ! curl -fsSL "$url" -o "$deb"; then
    rm -f "$deb"
    return 1
  fi
  if [ -z "$sha" ]; then
    printf 'warning: opencode-rune checksum unavailable; continuing\n' >&2
  elif ! dotfiles_verify_sha256 "$deb" "$sha"; then
    printf 'error: opencode-rune checksum mismatch\n' >&2
    rm -f "$deb"
    return 1
  fi
  sudo -n apt-get install -y "$deb"
  rc=$?
  rm -f "$deb"
  return "$rc"
}

# internal: install the Bitwarden desktop .deb. $1 is the "<version> <url>"
# release string from dotfiles_bitwarden_release; apt resolves the .deb's
# dependencies. Called by update-dev-tools, which authenticates sudo up front.
_udt_bitwarden_install() {
  local url deb rc
  url=${1#* }
  [ -n "$url" ] && [ "$url" != "$1" ] || return 1
  deb=$(mktemp --suffix=.deb) || return 1
  if curl -fsSL --max-time 900 "$url" -o "$deb"; then
    sudo -n env DEBIAN_FRONTEND=noninteractive apt-get install -y "$deb"
    rc=$?
  else
    rc=1
  fi
  rm -f "$deb"
  return "$rc"
}

# internal: update global skills, then drop any listed in skills-remove.txt.
# `skills update` skips upstream deletions when it cannot prompt.
_udt_global_skills() {
  local rc=0
  env AI_AGENT=opencode bunx skills update -g -y || rc=$?
  dotfiles_prune_skills
  return "$rc"
}

# update-dev-tools: update every developer tool installed on this machine.
# Usage: update-dev-tools [-v|--verbose] [--check] [--only-cli|--all]
# Missing tools are reported as skipped; see docs/bashrc.md.
update-dev-tools() {
  local verbose=0 check=0 only_cli=
  while [ "$#" -gt 0 ]; do
    case $1 in
      -v|--verbose) verbose=1 ;;
      --check) check=1 ;;
      --only-cli) only_cli=1 ;;
      --all) only_cli=0 ;;
      *) printf 'update-dev-tools: unknown option %s\n' "$1" >&2; return 1 ;;
    esac
    shift
  done
  # The saved install mode is the default; --only-cli/--all override it here.
  if [ -z "$only_cli" ]; then
    if dotfiles_only_cli; then only_cli=1; else only_cli=0; fi
  fi

  if [ "$(id -u)" -eq 0 ]; then
    printf 'update-dev-tools: run as your user, not root (it updates tools under %s)\n' "$HOME" >&2
    return 1
  fi

  local dim='' grn='' red='' rst=''
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    dim=$'\033[2m' grn=$'\033[32m' red=$'\033[31m' rst=$'\033[0m'
  fi

  if [ "$check" = 1 ]; then
    printf '\n%s==> update-dev-tools --check%s\n' "$dim" "$rst"
  else
    printf '\n%s==> update-dev-tools%s\n' "$dim" "$rst"
  fi

  _udt_ver() {
    if [ "$1" = herdr-plugins ]; then
      # herdr has no per-plugin --version; the registry JSON carries them all
      herdr plugin list --json 2>/dev/null |
        grep -o '"version":"[^"]*"' | cut -d'"' -f4 | paste -sd, -
    elif [ "$1" = global-skills ]; then
      # skills have no version; the lock hash moves when one is updated
      md5sum "$HOME/.agents/.skill-lock.json" 2>/dev/null | cut -c1-7
    elif [ "$1" = impeccable ]; then
      # the installed SKILL.md carries the compiled skill version
      local skill="$HOME/.config/opencode/skills/impeccable/SKILL.md"
      [ -f "$skill" ] || skill="$HOME/.agents/skills/impeccable/SKILL.md"
      sed -n 's/^[[:space:]]*version:[[:space:]]*//p' "$skill" 2>/dev/null |
        head -n1 | tr -d "\"'"
    elif [ "$1" = opencode-gui ]; then
      # the desktop app is a .deb, so its version lives in dpkg
      dpkg-query -W -f='${Version}' opencode 2>/dev/null
    elif [ "$1" = opencode-rune ]; then
      dpkg-query -W -f='${Version}' opencode-rune 2>/dev/null
    elif [ "$1" = gitkraken ]; then
      dpkg-query -W -f='${Version}' gitkraken 2>/dev/null
    elif [ "$1" = bitwarden ]; then
      dpkg-query -W -f='${Version}' bitwarden 2>/dev/null
    elif [ "$1" = go ]; then
      go version 2>/dev/null | sed -n 's/^go version go\([0-9.]*\).*/\1/p'
    elif [ "$1" = rust ]; then
      cargo --version 2>/dev/null | sed -n 's/^cargo \([0-9.]*\).*/\1/p'
    else
      "$1" --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?' | head -n1
    fi
  }

  # a tool is present when the command its update path needs exists
  _udt_present() {
    case $1 in
      node|npm)      command -v nvm >/dev/null 2>&1 ;;
      go)            command -v lerd >/dev/null 2>&1 && command -v go >/dev/null 2>&1 ;;
      rust)          command -v lerd >/dev/null 2>&1 && command -v cargo >/dev/null 2>&1 ;;
      opencode-gui)  dpkg-query -W opencode >/dev/null 2>&1 ;;
      opencode-rune) dpkg-query -W opencode-rune >/dev/null 2>&1 ;;
      gitkraken)     dpkg-query -W gitkraken >/dev/null 2>&1 ;;
      bitwarden)     dpkg-query -W bitwarden >/dev/null 2>&1 ;;
      herdr-plugins) command -v herdr >/dev/null 2>&1 ;;
      impeccable)
        command -v bunx >/dev/null 2>&1 &&
          { [ -f "$HOME/.config/opencode/skills/impeccable/SKILL.md" ] ||
            [ -f "$HOME/.agents/skills/impeccable/SKILL.md" ]; }
        ;;
      global-skills) command -v bun >/dev/null 2>&1 ;;
      *)             command -v "$1" >/dev/null 2>&1 ;;
    esac
  }

  local logdir
  logdir=$(mktemp -d "${TMPDIR:-/tmp}/update-dev-tools.XXXXXX") || return 1
  local arch
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=amd64
  local tool label cmd before after rc failed=0 skip latest release
  # needs_root: the update installs a .deb with sudo -n; sudo_auth caches one
  # interactive sudo -v for the whole run (0 unknown, 1 ok, -1 failed)
  local needs_root sudo_auth=0
  for tool in node npm bun lerd go rust opencode opencode-gui opencode-rune herdr-core herdr herdr-app herdr-plugins impeccable global-skills git-removed-branches cloud gitkraken bitwarden ttt zed; do
    label=$tool
    if [ "$tool" = herdr ]; then label=herdr-cli; fi
    if [ "$tool" = cloud ]; then label=laravel-cloud-cli; fi
    case $tool in
      opencode-gui|opencode-rune|herdr-app|gitkraken|bitwarden|zed)
        if [ "$only_cli" = 1 ]; then
          printf '%-32s %s· skipped (--only-cli)%s\n' "$label" "$dim" "$rst"
          continue
        fi
        ;;
    esac
    if ! _udt_present "$tool"; then
      if [ "$verbose" = 1 ]; then
        printf '\n%s==> %s%s\n' "$dim" "$label" "$rst"
      fi
      printf '%-32s %s· skipped (not installed)%s\n' "$label" "$dim" "$rst"
      continue
    fi

    before=$(_udt_ver "$tool")
    skip=0
    needs_root=0
    latest=
    case $tool in
      node)       cmd=(nvm install --lts) ;;
      npm)        cmd=(nvm install-latest-npm) ;;
      herdr)      cmd=(herdr update) ;;
      herdr-core) cmd=(herdr-core update) ;;
      herdr-app)
        # The app has no update command of its own; its official installer
        # updates it. It always downloads, so only run it when behind.
        latest=$(curl -fsSL https://releases.herdr.dev/app/latest.json 2>/dev/null |
          sed -n 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(bash -o pipefail -c 'curl -fsSL https://releases.herdr.dev/app/install.sh | sh')
        ;;
      bun)
        # bun upgrade goes through api.github.com, which 403s when rate
        # limited; the official installer works. It always downloads, so only
        # run it when behind.
        latest=$(curl -fsSL https://registry.npmjs.org/bun/latest 2>/dev/null |
          grep -o '"version":"[^"]*"' | head -n1 | cut -d'"' -f4)
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(bash -o pipefail -c 'curl -fsSL https://bun.sh/install | bash')
        ;;
      lerd)       cmd=(lerd update) ;;
      # Go and Rust are lerd's mise runtimes, so lerd keeps them current
      go|rust)    cmd=(lerd runtime:install "$tool") ;;
      opencode)   cmd=(opencode upgrade) ;;
      opencode-gui)
        # The desktop app is a .deb from a versioned URL with no apt repo, so
        # installing it needs root; sudo -n fails fast when there is none
        # rather than prompting inside the batch. It always downloads ~250MB.
        latest=$(curl -fsSL https://opencode.ai/update/api/latest/desktop/opencode/latest-linux.yml 2>/dev/null |
          sed -n 's/^version:[[:space:]]*//p' | head -n1)
        # unknown latest, not installed, or already current: leave it alone
        if [ -z "$latest" ] || [ -z "$before" ] || [ "$latest" = "$before" ]; then skip=1; fi
        cmd=(_udt_opencode_install "$latest" "$arch")
        needs_root=1
        ;;
      opencode-rune)
        # Same shape as opencode-gui: a .deb from GitHub releases with no apt
        # repo, so root is needed and it only downloads when behind.
        release=$(dotfiles_opencode_rune_release 2>/dev/null) || release=
        latest=$(printf '%s\n' "$release" | cut -d' ' -f2)
        if [ -z "$latest" ] || [ -z "$before" ] ||
           ! dpkg --compare-versions "$latest" gt "$before"; then skip=1; fi
        cmd=(_udt_opencode_rune_install "$release")
        needs_root=1
        ;;
      # last, so plugins update against the herdr CLI installed just above
      herdr-plugins) cmd=(herdr plugin update --yes) ;;
      # Impeccable's CLI updates both the skill and the /impeccable command
      impeccable)
        latest=$(bun info impeccable version 2>/dev/null)
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(timeout 600 bunx impeccable@latest update -y --global)
        ;;
      # AI_AGENT pins the target to the canonical ~/.agents/skills store, so a
      # leftover harness config dir cannot recreate per-agent links; -y so it
      # never stops on a prompt
      global-skills) cmd=(_udt_global_skills) ;;
      git-removed-branches)
        latest=$(bun info git-removed-branches version 2>/dev/null)
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(bun install -g git-removed-branches)
        ;;
      cloud)
        latest=$(bun info @laravel/cloud-cli version 2>/dev/null)
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(bun install -g @laravel/cloud-cli)
        ;;
      gitkraken)
        # Same shape as opencode-gui: a .deb, no apt repo, so root is needed
        # and sudo -n fails fast rather than prompting. The download URL
        # redirects to a versioned path, so the latest version costs no
        # download: read the Location header and ask for one byte.
        latest=$(curl -s -o /dev/null -D - --max-time 20 -r 0-0 \
            https://release.gitkraken.com/linux/gitkraken-amd64.deb 2>/dev/null |
          sed -n 's#.*/linux/x64/\([^/]*\)/.*#\1#p' | head -n1)
        # unknown latest, not installed, or not newer: leave it alone
        if [ -z "$latest" ] || [ -z "$before" ] ||
           ! dpkg --compare-versions "$latest" gt "$before"; then skip=1; fi
        cmd=(bash -o pipefail -c 'curl -fsSL https://release.gitkraken.com/linux/gitkraken-amd64.deb -o /tmp/gitkraken-amd64.deb && sudo -n dpkg -i /tmp/gitkraken-amd64.deb && rm -f /tmp/gitkraken-amd64.deb')
        needs_root=1
        ;;
      bitwarden)
        # Same shape as gitkraken: a GitHub-release .deb with no apt repo, so
        # root is needed and the .deb is only fetched when behind.
        release=$(dotfiles_bitwarden_release 2>/dev/null) || release=
        latest=${release%% *}
        if [ -z "$latest" ] || [ -z "$before" ] ||
           ! dpkg --compare-versions "$latest" gt "$before"; then skip=1; fi
        cmd=(_udt_bitwarden_install "$release")
        needs_root=1
        ;;
      ttt)
        # The official installer always downloads, so only run it when behind.
        # The tag comes from the release redirect's Location header and is
        # handed to the installer so it does not spend a GitHub API lookup
        # (the API is rate limited); an empty tag lets it resolve its own.
        release=$(curl -s -o /dev/null -D - --max-time 20 \
            https://github.com/eugenioenko/ttt/releases/latest 2>/dev/null |
          sed -n 's#.*/releases/tag/\([^/[:space:]]*\).*#\1#p' | head -n1)
        latest=${release#v}
        if [ -n "$latest" ] && [ -n "$before" ] &&
           ! dpkg --compare-versions "$latest" gt "$before"; then skip=1; fi
        cmd=(bash -o pipefail -c 'curl -sSfL https://raw.githubusercontent.com/eugenioenko/ttt/main/install.sh | sh -s -- "$1"' _ "$release")
        ;;
      zed)
        # The official installer always downloads, so only run it when behind.
        # Its download URL redirects to the versioned release, so the latest
        # version costs no download: read the Location header and ask for one
        # byte. The endpoint wants uname's arch names, not dpkg's.
        local zed_arch
        case $arch in
          amd64) zed_arch=x86_64 ;;
          arm64) zed_arch=aarch64 ;;
          *) zed_arch= ;;
        esac
        if [ -n "$zed_arch" ]; then
          latest=$(curl -s -o /dev/null -D - --max-time 20 -r 0-0 \
              "https://cloud.zed.dev/releases/stable/latest/download?asset=zed&arch=$zed_arch&os=linux&source=install.sh" 2>/dev/null |
            sed -n 's#.*/releases/download/v\([^/]*\)/.*#\1#p' | head -n1)
        fi
        [ -n "$latest" ] && [ "$latest" = "$before" ] && skip=1
        cmd=(bash -o pipefail -c 'curl -f https://zed.dev/install.sh | sh')
        ;;
    esac

    if [ "$check" = 1 ]; then
      if [ -z "$before" ] || [ -z "$latest" ]; then
        printf '%-32s %s? check unavailable%s\n' "$label" "$dim" "$rst"
      elif [ "$skip" = 1 ]; then
        printf '%-32s %s· up to date (%s)%s\n' "$label" "$dim" "$before" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' "$label" "$grn" "$before" "$latest" "$rst"
      fi
      continue
    fi

    if [ "$verbose" = 1 ]; then
      printf '\n%s==> %s%s\n' "$dim" "$label" "$rst"
    fi
    # A .deb tool runs sudo -n inside a redirected log, so its prompt would be
    # invisible. Ask once here, where the prompt reaches the terminal.
    if [ "$skip" = 0 ] && [ "$needs_root" = 1 ]; then
      if [ "$sudo_auth" = 0 ]; then
        if sudo -v; then sudo_auth=1; else sudo_auth=-1; fi
      fi
      if [ "$sudo_auth" = -1 ]; then
        printf '%-32s %sx failed (sudo authentication)%s\n' "$label" "$red" "$rst"
        failed=1
        continue
      fi
    fi
    if [ "$skip" = 1 ]; then
      rc=0
    elif [ "$verbose" = 1 ]; then
      "${cmd[@]}" </dev/null 2>&1 | tee "$logdir/$tool.log"
      rc=${PIPESTATUS[0]}
    else
      printf '%s%-32s ...%s' "$dim" "$label" "$rst"
      # stdin closed so a tool that asks a question fails instead of waiting
      # forever on a prompt hidden in the log (lerd update asks on a tty)
      "${cmd[@]}" </dev/null >"$logdir/$tool.log" 2>&1
      rc=$?
      printf '\r\033[K'
    fi
    after=$(_udt_ver "$tool")
    if [ -n "$after" ]; then
      dotfiles_state_tool "$tool" "$after" || true
    fi

    if [ "$rc" -ne 0 ]; then
      printf '%-32s %sx failed (exit %s)%s\n' "$label" "$red" "$rc" "$rst"
      failed=1
    elif [ -n "$before" ] && [ "$after" != "$before" ]; then
      printf '%-32s %s↑ updated %s => %s%s\n' "$label" "$grn" "$before" "$after" "$rst"
    elif [ -n "$after" ]; then
      printf '%-32s %s· already latest (%s)%s\n' "$label" "$dim" "$after" "$rst"
    else
      printf '%-32s %s✓ done%s\n' "$label" "$grn" "$rst"
    fi
  done

  if [ "$check" = 0 ]; then
    dotfiles_state_last_run update-dev-tools || true
  fi
  if [ "$failed" = 1 ]; then
    printf '\n%slogs: %s%s\n' "$dim" "$logdir" "$rst"
    return 1
  fi
  rm -rf "$logdir"
}

# internal: print the apt change rows from two dpkg snapshots and the
# upgradable list captured before the upgrade.
# Usage: _update_apt_rows <before> <after> <upgradable>
_update_apt_rows() {
  awk '
    FNR==NR {
      old[$1] = $2
      next
    }
    FILENAME==ARGV[2] {
      new[$1] = $2
      next
    }
    {
      if (($1 in old) && old[$1] == new[$1]) kept[$1] = new[$1]
      next
    }
    END {
      for (p in new) {
        if (!(p in old)) print "2\t" p "\t" new[p] "\t"
        else if (old[p] != new[p]) print "1\t" p "\t" old[p] "\t" new[p]
      }
      for (p in old) {
        if (!(p in new)) print "3\t" p "\t" old[p] "\t"
      }
      for (p in kept) print "4\t" p "\t" kept[p] "\t"
    }
  ' "$1" "$2" "$3" | sort -t $'\t' -k1,1n -k2,2 |
    while IFS=$'\t' read -r group pkg v1 v2; do
      case $group in
        1) printf '%-32s %s↑ updated %s => %s%s\n' "$pkg" "$grn" "$v1" "$v2" "$rst" ;;
        2) printf '%-32s %s+ added (%s)%s\n' "$pkg" "$grn" "$v1" "$rst" ;;
        3) printf '%-32s %s- removed (%s)%s\n' "$pkg" "$red" "$v1" "$rst" ;;
        4) printf '%-32s %s· kept back (%s)%s\n' "$pkg" "$dim" "$v1" "$rst" ;;
      esac
    done
}

# update-apt-all: refresh apt, upgrade the system, and summarise what changed.
# Usage: update-apt-all [-v|--verbose]
# apt output is hidden unless -v; the summary comes from dpkg snapshots.
update-apt-all() {
  local verbose=0
  case "${1:-}" in -v|--verbose) verbose=1 ;; esac

  if [ "$(id -u)" -eq 0 ]; then
    printf 'update-apt-all: run as your user, not root (apt asks for sudo when needed)\n' >&2
    return 1
  fi

  local dim='' grn='' red='' rst=''
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    dim=$'\033[2m' grn=$'\033[32m' red=$'\033[31m' rst=$'\033[0m'
  fi

  printf '\n%s==> update-apt-all%s\n' "$dim" "$rst"

  # authenticate up front, so the prompt never lands in the middle of a row
  if ! sudo -v; then
    printf 'update-apt-all: sudo authentication failed\n' >&2
    return 1
  fi

  local logdir
  logdir=$(mktemp -d "${TMPDIR:-/tmp}/update-apt-all.XXXXXX") || return 1

  local before after upgradable
  before=$logdir/before
  after=$logdir/after
  upgradable=$logdir/upgradable
  dpkg-query -W -f='${binary:Package} ${Version}\n' | sort > "$before"
  : > "$upgradable"

  local rc=0 failed=0
  # conffile prompts would be hidden with the output, so resolve them: keep
  # the existing config unless the package declares a safe default
  local dpkg_opts=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

  if [ "$verbose" = 1 ]; then
    sudo apt update 2>&1 | tee "$logdir/apt-update.log"
    rc=${PIPESTATUS[0]}
  else
    printf '%s%-32s ...%s' "$dim" "apt update" "$rst"
    sudo apt update </dev/null >"$logdir/apt-update.log" 2>&1
    rc=$?
    printf '\r\033[K'
  fi

  if [ "$rc" -ne 0 ]; then
    printf '%-32s %sx failed (exit %s)%s\n' "apt update" "$red" "$rc" "$rst"
    tail -n 10 "$logdir/apt-update.log" | sed 's/^/  /'
    printf '%-32s %s· skipped (update failed)%s\n' "apt upgrade" "$dim" "$rst"
    failed=1
  else
    printf '%-32s %s✓ done%s\n' "apt update" "$grn" "$rst"

    # captured before the upgrade, so packages apt keeps back (held, phased)
    # can be told apart from the ones it actually changed
    LC_ALL=C apt list --upgradable 2>/dev/null |
      sed -n 's|^\([^/]*\)/.*|\1|p' | sort -u > "$upgradable"

    if [ "$verbose" = 1 ]; then
      sudo apt dist-upgrade -y --autoremove --purge "${dpkg_opts[@]}" 2>&1 | tee "$logdir/apt-upgrade.log"
      rc=${PIPESTATUS[0]}
    else
      printf '%s%-32s ...%s' "$dim" "apt upgrade" "$rst"
      sudo apt dist-upgrade -y --autoremove --purge "${dpkg_opts[@]}" </dev/null >"$logdir/apt-upgrade.log" 2>&1
      rc=$?
      printf '\r\033[K'
    fi

    if [ "$rc" -ne 0 ]; then
      printf '%-32s %sx failed (exit %s)%s\n' "apt upgrade" "$red" "$rc" "$rst"
      tail -n 10 "$logdir/apt-upgrade.log" | sed 's/^/  /'
      failed=1
    else
      printf '%-32s %s✓ done%s\n' "apt upgrade" "$grn" "$rst"
    fi

    dpkg-query -W -f='${binary:Package} ${Version}\n' | sort > "$after"
    local rows
    rows=$(_update_apt_rows "$before" "$after" "$upgradable")
    if [ -n "$rows" ]; then
      printf '%s\n' "$rows"
    else
      printf '%-32s %s· nothing changed%s\n' "apt" "$dim" "$rst"
    fi
  fi

  dotfiles_state_last_run update-apt-all || true
  if [ "$failed" = 1 ]; then
    printf '\n%slogs: %s%s\n' "$dim" "$logdir" "$rst"
    return 1
  fi
  rm -rf "$logdir"
}

# internal: versioned path of the current WinBox Linux zip on MikroTik's page
_uut_winbox_zip() {
  curl -fsSL --max-time 20 https://mikrotik.com/download/winbox 2>/dev/null |
    grep -oE 'routeros/winbox/[0-9.]+/WinBox_Linux\.zip' | head -n1
}

# internal: verify the WinBox zip against MikroTik's .sha256 sidecar.
# Returns 0 verified, 1 mismatch, 2 checksum unavailable.
_uut_winbox_verify() {
  local zip=$1 file=$2 expected actual
  expected=$(curl -fsSL --max-time 20 "https://download.mikrotik.com/$zip.sha256" 2>/dev/null |
    awk '{print $1}' | head -n1)
  [ -n "$expected" ] || return 2
  actual=$(dotfiles_sha256 "$file") || return 1
  [ "$expected" = "$actual" ]
}

# internal: download, verify and unpack the WinBox zip.
# Usage: _uut_winbox_fetch <zip path> <work dir>
_uut_winbox_fetch() {
  local zip=$1 dir=$2 verify_rc=0
  curl -fsSL --max-time 600 "https://download.mikrotik.com/$zip" -o "$dir/winbox.zip" || return 1
  _uut_winbox_verify "$zip" "$dir/winbox.zip" || verify_rc=$?
  if [ "$verify_rc" -eq 1 ]; then
    printf 'error: WinBox checksum mismatch\n' >&2
    return 1
  fi
  if [ "$verify_rc" -eq 2 ]; then
    printf 'warning: WinBox checksum unavailable; continuing\n' >&2
  fi
  unzip -oq "$dir/winbox.zip" -d "$dir/winbox"
}

# internal: (re)write WinBox's desktop entry, in the menu and in its folder.
# Usage: _uut_winbox_desktop <install dir>
_uut_winbox_desktop() {
  local dir=$1 entry="$HOME/.local/share/applications/winbox.desktop"
  mkdir -p "${entry%/*}" || return 1
  {
    printf '[Desktop Entry]\n'
    printf 'Name=WinBox\n'
    printf 'Comment=MikroTik WinBox Configuration Tool\n'
    printf 'Exec=%s/WinBox\n' "$dir"
    printf 'Icon=%s/assets/img/winbox.png\n' "$dir"
    printf 'Terminal=false\n'
    printf 'Type=Application\n'
    printf 'Categories=Network;Admin;\n'
    printf 'StartupNotify=true\n'
  } > "$entry" || return 1
  cp -f "$entry" "$dir/winbox.desktop" || return 1
}

# internal: replace WinBox's binary and assets, keeping everything else.
# Usage: _uut_winbox_install <unpacked dir> <install dir> <version> <marker>
_uut_winbox_install() {
  local src=$1 dir=$2 version=$3 marker=$4
  install -m 755 "$src/WinBox" "$dir/WinBox.new" || return 1
  mv -f "$dir/WinBox.new" "$dir/WinBox" || return 1
  rm -rf "$dir/assets" || return 1
  cp -a "$src/assets" "$dir/assets" || return 1
  _uut_winbox_desktop "$dir" || return 1
  printf '%s\n' "$version" > "$marker" || return 1
}

# internal: install WinBox when it is missing; update-user-tools keeps an
# existing copy current. Called by install.sh after the apt packages exist.
_uut_winbox_install_latest() {
  local dir="$HOME/Applications/WinBox"
  local marker="$HOME/Applications/WinBox.version"
  local zip version tmp rc

  if [ -x "$dir/WinBox" ]; then
    version=$(cat "$marker" 2>/dev/null)
    printf 'winbox already installed%s\n' "${version:+ ($version)}"
    return 0
  fi

  zip=$(_uut_winbox_zip)
  [ -n "$zip" ] || return 1
  version=${zip#routeros/winbox/}
  version=${version%%/*}

  tmp=$(mktemp -d) || return 1
  if ! _uut_winbox_fetch "$zip" "$tmp"; then
    rm -rf "$tmp"
    return 1
  fi

  mkdir -p "$dir" || { rm -rf "$tmp"; return 1; }
  if _uut_winbox_install "$tmp/winbox" "$dir" "$version" "$marker"; then
    printf 'winbox installed (%s)\n' "$version"
    rc=0
  else
    rc=1
  fi
  rm -rf "$tmp"
  return "$rc"
}

# internal: the GUI binary for this architecture, e.g. VentoyGUI.x86_64.
_uut_ventoy_gui() {
  case $(dpkg --print-architecture 2>/dev/null) in
    amd64) printf 'VentoyGUI.x86_64\n' ;;
    i386) printf 'VentoyGUI.i386\n' ;;
    arm64) printf 'VentoyGUI.aarch64\n' ;;
    mips64el) printf 'VentoyGUI.mips64el\n' ;;
    *) return 1 ;;
  esac
}

# internal: installed Ventoy detected by its architecture-specific GUI.
_uut_ventoy_installed() {
  local dir=$1 gui
  gui=$(_uut_ventoy_gui) || return 1
  [ -x "$dir/$gui" ]
}

# internal: latest Ventoy release from the SourceForge feed, as
# "<version> <url>". The feed lists the Linux tarball next to the other
# release files, so it identifies both without guessing a file name.
_uut_ventoy_release() {
  local rss path version
  rss=$(curl -fsSL --max-time 20 'https://sourceforge.net/projects/ventoy/rss?path=/' 2>/dev/null) || {
    printf 'ventoy: could not reach the SourceForge release feed\n' >&2
    return 1
  }
  path=$(printf '%s' "$rss" |
    grep -oE '/v[0-9][0-9.]*/ventoy-[0-9][0-9.]*-linux\.tar\.gz' | head -n1)
  if [ -z "$path" ]; then
    printf 'ventoy: release feed lists no Linux archive\n' >&2
    return 1
  fi
  version=${path#/v}
  version=${version%%/*}
  printf '%s https://sourceforge.net/projects/ventoy/files%s/download\n' "$version" "$path"
}

# internal: verify the Ventoy tarball against the release's sha256.txt.
# Returns 0 verified, 1 mismatch, 2 checksum unavailable.
_uut_ventoy_verify() {
  local version=$1 file=$2 expected actual
  expected=$(curl -fsSL --max-time 20 \
    "https://sourceforge.net/projects/ventoy/files/v${version}/sha256.txt/download" 2>/dev/null |
    tr -d '\r' | awk -v f="ventoy-${version}-linux.tar.gz" '$2 == f || $2 == "*" f {print $1; exit}')
  [ -n "$expected" ] || return 2
  actual=$(dotfiles_sha256 "$file") || return 1
  [ "$expected" = "$actual" ]
}

# internal: download, verify and unpack the Ventoy tarball.
# Usage: _uut_ventoy_fetch <version> <url> <work dir>
_uut_ventoy_fetch() {
  local version=$1 url=$2 dir=$3 verify_rc=0
  curl -fsSL --max-time 600 "$url" -o "$dir/ventoy.tar.gz" || return 1
  _uut_ventoy_verify "$version" "$dir/ventoy.tar.gz" || verify_rc=$?
  if [ "$verify_rc" -eq 1 ]; then
    printf 'error: Ventoy checksum mismatch\n' >&2
    return 1
  fi
  if [ "$verify_rc" -eq 2 ]; then
    printf 'warning: Ventoy checksum unavailable; continuing\n' >&2
  fi
  mkdir -p "$dir/ventoy" || return 1
  # Entries are ./ventoy-x.y.z/..., so two components are stripped.
  tar -xzf "$dir/ventoy.tar.gz" -C "$dir/ventoy" --strip-components=2 || return 1
  rm -f "$dir/ventoy.tar.gz"
}

# internal: (re)write Ventoy's desktop entry, in the menu and in its folder.
# Usage: _uut_ventoy_desktop <install dir>
_uut_ventoy_desktop() {
  local dir=$1 gui entry="$HOME/.local/share/applications/ventoy.desktop"
  gui=$(_uut_ventoy_gui) || return 1
  mkdir -p "${entry%/*}" || return 1
  {
    printf '[Desktop Entry]\n'
    printf 'Name=Ventoy\n'
    printf 'GenericName=Bootable USB Creator\n'
    printf 'Comment=Create bootable USB drives from ISO, WIM, IMG and VHD files\n'
    printf 'Exec=%s/%s\n' "$dir" "$gui"
    printf 'Icon=%s/WebUI/static/img/VentoyLogo.png\n' "$dir"
    printf 'Terminal=false\n'
    printf 'Type=Application\n'
    printf 'Categories=Utility;\n'
    printf 'Keywords=USB;boot;ISO;Ventoy;\n'
    printf 'StartupNotify=true\n'
  } > "$entry" || return 1
  cp -f "$entry" "$dir/ventoy.desktop" || return 1
}

# internal: atomically replace Ventoy's files, keeping GUI preferences that
# fell back to the install folder instead of ~/.config/ventoy.
# Usage: _uut_ventoy_install <unpacked dir> <install dir>
_uut_ventoy_install() {
  local src=$1 dir=$2
  local staging="$dir.new" old="$dir.old"
  mkdir -p "${dir%/*}" || return 1
  rm -rf "$staging" "$old" || return 1
  mkdir -p "$staging" || return 1
  cp -a "$src/." "$staging/" || { rm -rf "$staging"; return 1; }

  if [ -f "$dir/Ventoy2Disk.ini" ]; then
    cp -f "$dir/Ventoy2Disk.ini" "$staging/Ventoy2Disk.ini" ||
      { rm -rf "$staging"; return 1; }
  fi

  if [ -e "$dir" ]; then
    mv "$dir" "$old" || { rm -rf "$staging"; return 1; }
  fi
  if ! mv "$staging" "$dir"; then
    if [ -e "$old" ]; then mv "$old" "$dir" || true; fi
    return 1
  fi
  rm -rf "$old" || true
  _uut_ventoy_desktop "$dir" || return 1
}

# internal: download and install one release, cleaning the work tree.
# Usage: _uut_ventoy_update <version> <url> <install dir>
_uut_ventoy_update() {
  local version=$1 url=$2 dir=$3 tmp rc=1
  tmp=$(mktemp -d) || return 1
  if _uut_ventoy_fetch "$version" "$url" "$tmp" &&
     _uut_ventoy_install "$tmp/ventoy" "$dir"; then
    rc=0
  fi
  rm -rf "$tmp"
  return "$rc"
}

# internal: install Ventoy when it is missing; update-user-tools installs and
# updates it. Called by install.sh after the apt packages exist.
_uut_ventoy_install_latest() {
  local dir="$HOME/Applications/Ventoy"
  local release version url current
  if _uut_ventoy_installed "$dir"; then
    current=$(cat "$dir/ventoy/version" 2>/dev/null) || current=
    printf 'ventoy already installed%s\n' "${current:+ ($current)}"
    _uut_ventoy_desktop "$dir" || true
    return 0
  fi

  release=$(_uut_ventoy_release) || return 1
  read -r version url <<<"$release"
  if [ -z "$version" ] || [ -z "$url" ]; then
    printf 'ventoy: release lookup found no version or archive URL\n' >&2
    return 1
  fi
  _uut_ventoy_update "$version" "$url" "$dir" || return 1
  printf 'ventoy installed (%s)\n' "$version"
}

# internal: latest XStreamingDesktop release, as "<version> <url>" for its
# AppImage. The GitHub API allows 60 unauthenticated calls an hour per address,
# so the release page is the fallback, and it carries the same tag and URL.
_uut_xstreaming_release() {
  local body tag url
  body=$(curl -fsSL --max-time 20 \
    https://api.github.com/repos/Geocld/XStreamingDesktop/releases/latest 2>/dev/null) || body=
  if [ -z "$body" ]; then
    body=$(curl -fsSL --max-time 20 \
      https://github.com/Geocld/XStreamingDesktop/releases/latest 2>/dev/null) || {
      printf 'xstreaming: could not reach the GitHub API or the release page\n' >&2
      return 1
    }
  fi

  tag=$(printf '%s' "$body" |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
  if [ -z "$tag" ]; then
    tag=$(printf '%s' "$body" |
      grep -oE '/Geocld/XStreamingDesktop/releases/tag/[^"/]+' | head -n1)
    tag=${tag##*/}
  fi
  url=$(printf '%s' "$body" |
    grep -oE 'https://[^"\\<> ]*XStreaming-[0-9][^"\\<> ]*\.AppImage' | head -n1)
  if [ -z "$tag" ] || [ -z "$url" ]; then
    printf 'xstreaming: release lookup found no tag or AppImage URL\n' >&2
    return 1
  fi
  printf '%s %s\n' "${tag#v}" "$url"
}

# internal: download the XStreaming AppImage.
# Usage: _uut_xstreaming_fetch <url> <work dir>
_uut_xstreaming_fetch() {
  local url=$1 dir=$2
  mkdir -p "$dir" || return 1
  curl -fsSL --max-time 900 "$url" -o "$dir/XStreaming.AppImage" || return 1
  chmod +x "$dir/XStreaming.AppImage" || return 1
}

# internal: (re)write XStreaming's launcher script. The app logs to stdout, and
# when a launcher hands it a closed pipe those writes fail with EPIPE and take
# the main process down, so stdout goes to /dev/null. Stderr is kept in a log
# rotated on each launch, where a crash's real error is written.
# Usage: _uut_xstreaming_launcher <install dir>
_uut_xstreaming_launcher() {
  local dir=$1
  mkdir -p "$dir" || return 1
  {
    printf '#!/bin/sh\n'
    printf '# Written by update-user-tools; re-run it to regenerate.\n'
    printf 'dir=$(dirname "$0")\n'
    printf 'log="$HOME/.cache/xstreaming/xstreaming.log"\n'
    printf 'mkdir -p "${log%%/*}"\n'
    printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
    printf '"$dir/XStreaming.AppImage" --no-sandbox "$@" >/dev/null 2>"$log"\n'
    printf 'printf "exit %%s\\n" "$?" >>"$log"\n'
  } > "$dir/xstreaming" || return 1
  chmod 755 "$dir/xstreaming"
}

# internal: (re)write XStreaming's desktop entry.
# Usage: _uut_xstreaming_desktop <install dir>
_uut_xstreaming_desktop() {
  local dir=$1 entry="$HOME/.local/share/applications/xstreaming.desktop"
  mkdir -p "${entry%/*}" || return 1
  {
    printf '[Desktop Entry]\n'
    printf 'Name=XStreaming\n'
    printf 'Comment=Xbox remote streaming client\n'
    printf 'Exec=%s/xstreaming %%U\n' "$dir"
    printf 'Icon=%s/xstreaming.png\n' "$dir"
    printf 'Terminal=false\n'
    printf 'Type=Application\n'
    printf 'Categories=Game;\n'
    printf 'StartupWMClass=XStreaming\n'
  } > "$entry" || return 1
}

# internal: replace the AppImage and its icon, and rewrite the desktop entry.
# Usage: _uut_xstreaming_install <work dir> <install dir> <version> <marker>
_uut_xstreaming_install() {
  local work=$1 dir=$2 version=$3 marker=$4
  local icon="$work/squashfs-root/usr/share/icons/hicolor/256x256/apps/xstreaming.png"
  (cd "$work" && ./XStreaming.AppImage --appimage-extract \
    'usr/share/icons/hicolor/256x256/apps/xstreaming.png' >/dev/null 2>&1) || return 1
  [ -f "$icon" ] || return 1
  mkdir -p "$dir" || return 1
  install -m 755 "$work/XStreaming.AppImage" "$dir/XStreaming.AppImage.new" || return 1
  install -m 644 "$icon" "$dir/xstreaming.png.new" || return 1
  mv -f "$dir/XStreaming.AppImage.new" "$dir/XStreaming.AppImage" || return 1
  mv -f "$dir/xstreaming.png.new" "$dir/xstreaming.png" || return 1
  printf '%s\n' "$version" > "$marker" || return 1
  _uut_xstreaming_launcher "$dir" || return 1
  _uut_xstreaming_desktop "$dir" || return 1
}

# internal: download and install one release, cleaning the work tree.
# Usage: _uut_xstreaming_update <version> <url> <install dir> <marker>
_uut_xstreaming_update() {
  local version=$1 url=$2 dir=$3 marker=$4 tmp rc=1
  tmp=$(mktemp -d) || return 1
  if _uut_xstreaming_fetch "$url" "$tmp" &&
     _uut_xstreaming_install "$tmp" "$dir" "$version" "$marker"; then
    rc=0
  fi
  rm -rf "$tmp"
  return "$rc"
}

# internal: install XStreaming when it is missing; update-user-tools installs
# and updates it. Called by install.sh after the apt packages exist.
_uut_xstreaming_install_latest() {
  local dir="$HOME/Applications/XStreamingDesktop"
  local marker="$dir/version"
  local release version url current

  if [ -x "$dir/XStreaming.AppImage" ]; then
    current=$(cat "$marker" 2>/dev/null) || current=
    printf 'xstreaming already installed%s\n' "${current:+ ($current)}"
    _uut_xstreaming_launcher "$dir" || true
    _uut_xstreaming_desktop "$dir" || true
    return 0
  fi

  release=$(_uut_xstreaming_release) || return 1
  read -r version url <<<"$release"
  if [ -z "$version" ] || [ -z "$url" ]; then
    printf 'xstreaming: release lookup found no version or AppImage URL\n' >&2
    return 1
  fi
  _uut_xstreaming_update "$version" "$url" "$dir" "$marker" || return 1
  printf 'xstreaming installed (%s)\n' "$version"
}

# internal: latest RSCode release for this architecture, as "<version> <url>"
# for its AppImage. The GitHub API allows 60 unauthenticated calls an hour per
# address, so the release page is the fallback, and it carries the same tag.
_uut_rscode_release() {
  local arch body tag url
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=amd64
  case $arch in
    amd64) arch=x64 ;;
    arm64) arch=arm64 ;;
    *) return 1 ;;
  esac
  body=$(curl -fsSL --max-time 20 \
    https://api.github.com/repos/rokartur/rscode/releases/latest 2>/dev/null) || body=
  if [ -z "$body" ]; then
    body=$(curl -fsSL --max-time 20 \
      https://github.com/rokartur/rscode/releases/latest 2>/dev/null) || {
      printf 'rscode: could not reach the GitHub API or the release page\n' >&2
      return 1
    }
  fi

  tag=$(printf '%s' "$body" |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
  if [ -z "$tag" ]; then
    tag=$(printf '%s' "$body" |
      grep -oE '/rokartur/rscode/releases/tag/[^"/]+' | head -n1)
    tag=${tag##*/}
  fi
  if [ -z "$tag" ]; then
    printf 'rscode: release lookup found no tag\n' >&2
    return 1
  fi
  # The release names each AppImage after the tag, e.g.
  # RSCode-1.150.0.1-linux-x64.AppImage.
  url="https://github.com/rokartur/rscode/releases/download/$tag/RSCode-${tag#v}-linux-$arch.AppImage"
  printf '%s %s\n' "${tag#v}" "$url"
}

# internal: download the RSCode AppImage.
# Usage: _uut_rscode_fetch <url> <work dir>
_uut_rscode_fetch() {
  local url=$1 dir=$2
  mkdir -p "$dir" || return 1
  curl -fsSL --max-time 900 "$url" -o "$dir/RSCode.AppImage" || return 1
  chmod +x "$dir/RSCode.AppImage" || return 1
}

# internal: extract RSCode's icon from the AppImage.
# Usage: _uut_rscode_icon <appimage> <work dir> <install dir>
_uut_rscode_icon() {
  local app=$1 work=$2 dir=$3
  ( cd "$work" && "$app" --appimage-extract '*.png' >/dev/null 2>&1) || return 1
  [ -f "$work/squashfs-root/rscode.png" ] || return 1
  install -D -m 644 "$work/squashfs-root/rscode.png" "$dir/rscode.png"
}

# internal: (re)write RSCode's desktop entry.
# Usage: _uut_rscode_desktop <install dir>
_uut_rscode_desktop() {
  local dir=$1 entry="$HOME/.local/share/applications/rscode.desktop"
  mkdir -p "${entry%/*}" || return 1
  {
    printf '[Desktop Entry]\n'
    printf 'Name=RSCode\n'
    printf 'Comment=Code Editing. Redefined.\n'
    printf 'GenericName=Text Editor\n'
    printf 'Exec=%s/RSCode.AppImage %%F\n' "$dir"
    printf 'Icon=%s/rscode.png\n' "$dir"
    printf 'Terminal=false\n'
    printf 'Type=Application\n'
    printf 'StartupNotify=false\n'
    printf 'StartupWMClass=com.rokartur.rscode\n'
    printf 'Categories=TextEditor;Development;IDE;\n'
    printf 'MimeType=application/x-rscode-workspace;\n'
  } > "$entry" || return 1
}

# internal: replace the AppImage and its icon, and rewrite the desktop entry.
# Usage: _uut_rscode_install <work dir> <install dir> <version> <marker>
_uut_rscode_install() {
  local work=$1 dir=$2 version=$3 marker=$4
  mkdir -p "$dir" || return 1
  install -m 755 "$work/RSCode.AppImage" "$dir/RSCode.AppImage.new" || return 1
  mv -f "$dir/RSCode.AppImage.new" "$dir/RSCode.AppImage" || return 1
  _uut_rscode_icon "$dir/RSCode.AppImage" "$work" "$dir" || true
  printf '%s\n' "$version" > "$marker" || return 1
  _uut_rscode_desktop "$dir" || return 1
}

# internal: download and install one release, cleaning the work tree.
# Usage: _uut_rscode_update <version> <url> <install dir> <marker>
_uut_rscode_update() {
  local version=$1 url=$2 dir=$3 marker=$4 tmp rc=1
  tmp=$(mktemp -d) || return 1
  if _uut_rscode_fetch "$url" "$tmp" &&
     _uut_rscode_install "$tmp" "$dir" "$version" "$marker"; then
    rc=0
  fi
  rm -rf "$tmp"
  return "$rc"
}

# internal: install RSCode when it is missing; update-user-tools installs and
# updates it. Called by install.sh.
_uut_rscode_install_latest() {
  local dir="$HOME/Applications/RSCode"
  local marker="$dir/version"
  local release version url current

  if [ -x "$dir/RSCode.AppImage" ]; then
    current=$(cat "$marker" 2>/dev/null) || current=
    printf 'rscode already installed%s\n' "${current:+ ($current)}"
    _uut_rscode_desktop "$dir" || true
    return 0
  fi

  release=$(_uut_rscode_release) || return 1
  read -r version url <<<"$release"
  if [ -z "$version" ] || [ -z "$url" ]; then
    printf 'rscode: release lookup found no version or AppImage URL\n' >&2
    return 1
  fi
  _uut_rscode_update "$version" "$url" "$dir" "$marker" || return 1
  printf 'rscode installed (%s)\n' "$version"
}

# internal: latest Obsidian release for this architecture, as "<version> <url>"
# for its AppImage. The GitHub API allows 60 unauthenticated calls an hour per
# address, so the release page is the fallback, and it carries the same tag.
_uut_obsidian_release() {
  local arch body tag suffix=
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=amd64
  case $arch in
    amd64) ;;
    arm64) suffix=-arm64 ;;
    *) return 1 ;;
  esac
  body=$(curl -fsSL --max-time 20 \
    https://api.github.com/repos/obsidianmd/obsidian-releases/releases/latest 2>/dev/null) || body=
  if [ -z "$body" ]; then
    body=$(curl -fsSL --max-time 20 \
      https://github.com/obsidianmd/obsidian-releases/releases/latest 2>/dev/null) || {
      printf 'obsidian: could not reach the GitHub API or the release page\n' >&2
      return 1
    }
  fi

  tag=$(printf '%s' "$body" |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
  if [ -z "$tag" ]; then
    tag=$(printf '%s' "$body" |
      grep -oE '/obsidianmd/obsidian-releases/releases/tag/[^"/]+' | head -n1)
    tag=${tag##*/}
  fi
  if [ -z "$tag" ]; then
    printf 'obsidian: release lookup found no tag\n' >&2
    return 1
  fi
  # The release names each AppImage after the tag without its v, e.g.
  # Obsidian-1.15.1.AppImage or Obsidian-1.15.1-arm64.AppImage.
  printf '%s %s\n' "${tag#v}" \
    "https://github.com/obsidianmd/obsidian-releases/releases/download/$tag/Obsidian-${tag#v}${suffix}.AppImage"
}

# internal: download the Obsidian AppImage.
# Usage: _uut_obsidian_fetch <url> <work dir>
_uut_obsidian_fetch() {
  local url=$1 dir=$2
  mkdir -p "$dir" || return 1
  curl -fsSL --max-time 900 "$url" -o "$dir/Obsidian.AppImage" || return 1
  chmod +x "$dir/Obsidian.AppImage" || return 1
}

# internal: extract Obsidian's icon from the AppImage.
# Usage: _uut_obsidian_icon <appimage> <work dir> <install dir>
_uut_obsidian_icon() {
  local app=$1 work=$2 dir=$3 icon
  # obsidian.png at the image root is a symlink into usr/share/icons, so the
  # hicolor icons are extracted directly; the largest one becomes the icon.
  ( cd "$work" && "$app" --appimage-extract 'usr/share/icons/hicolor/*/apps/obsidian.png' >/dev/null 2>&1 ) || return 1
  icon=$(find "$work/squashfs-root/usr/share/icons/hicolor" -path '*apps/obsidian.png' -type f 2>/dev/null | sort -V | tail -n1)
  [ -n "$icon" ] || return 1
  install -D -m 644 "$icon" "$dir/obsidian.png"
}

# internal: (re)write Obsidian's desktop entry.
# Usage: _uut_obsidian_desktop <install dir>
_uut_obsidian_desktop() {
  local dir=$1 entry="$HOME/.local/share/applications/obsidian.desktop"
  mkdir -p "${entry%/*}" || return 1
  {
    printf '[Desktop Entry]\n'
    printf 'Name=Obsidian\n'
    printf 'Comment=Knowledge base and markdown notes\n'
    printf 'Exec=%s/Obsidian.AppImage --no-sandbox %%U\n' "$dir"
    printf 'Icon=%s/obsidian.png\n' "$dir"
    printf 'Terminal=false\n'
    printf 'Type=Application\n'
    printf 'StartupWMClass=md.obsidian.Obsidian\n'
    printf 'Categories=Office;\n'
    printf 'MimeType=application/pdf;text/markdown;application/x-obsidian-canvas;application/x-obsidian-base;x-scheme-handler/obsidian;\n'
  } > "$entry" || return 1
}

# internal: replace the AppImage and its icon, and rewrite the desktop entry.
# Usage: _uut_obsidian_install <work dir> <install dir> <version> <marker>
_uut_obsidian_install() {
  local work=$1 dir=$2 version=$3 marker=$4
  mkdir -p "$dir" || return 1
  install -m 755 "$work/Obsidian.AppImage" "$dir/Obsidian.AppImage.new" || return 1
  mv -f "$dir/Obsidian.AppImage.new" "$dir/Obsidian.AppImage" || return 1
  _uut_obsidian_icon "$dir/Obsidian.AppImage" "$work" "$dir" || true
  printf '%s\n' "$version" > "$marker" || return 1
  _uut_obsidian_desktop "$dir" || return 1
}

# internal: download and install one release, cleaning the work tree.
# Usage: _uut_obsidian_update <version> <url> <install dir> <marker>
_uut_obsidian_update() {
  local version=$1 url=$2 dir=$3 marker=$4 tmp rc=1
  tmp=$(mktemp -d) || return 1
  if _uut_obsidian_fetch "$url" "$tmp" &&
     _uut_obsidian_install "$tmp" "$dir" "$version" "$marker"; then
    rc=0
  fi
  rm -rf "$tmp"
  return "$rc"
}

# internal: install Obsidian when it is missing; update-user-tools installs and
# updates it. Called by install.sh.
_uut_obsidian_install_latest() {
  local dir="$HOME/Applications/Obsidian"
  local marker="$dir/version"
  local release version url current

  if [ -x "$dir/Obsidian.AppImage" ]; then
    current=$(cat "$marker" 2>/dev/null) || current=
    printf 'obsidian already installed%s\n' "${current:+ ($current)}"
    _uut_obsidian_desktop "$dir" || true
    return 0
  fi

  release=$(_uut_obsidian_release) || return 1
  read -r version url <<<"$release"
  if [ -z "$version" ] || [ -z "$url" ]; then
    printf 'obsidian: release lookup found no version or AppImage URL\n' >&2
    return 1
  fi
  _uut_obsidian_update "$version" "$url" "$dir" "$marker" || return 1
  printf 'obsidian installed (%s)\n' "$version"
}

# internal: current PIA release for this architecture, as "<version> <url>".
# PIA has no apt repo: the official installer is a makeself .run, and the
# release body carries its versioned download URL.
_uut_pia_release() {
  local arch body tag url build
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=amd64
  case $arch in amd64|arm64) ;; *) return 1 ;; esac

  # The API allows 60 unauthenticated calls an hour per address and answers
  # 403 once they are spent, so fall back to the release page, which carries
  # the same tag and installer URL without a quota.
  body=$(curl -fsSL --max-time 20 \
    https://api.github.com/repos/pia-foss/desktop/releases/latest 2>/dev/null) || body=
  if [ -z "$body" ]; then
    body=$(curl -fsSL --max-time 20 \
      https://github.com/pia-foss/desktop/releases/latest 2>/dev/null) || {
      printf 'pia: could not reach the GitHub API or the release page\n' >&2
      return 1
    }
  fi

  tag=$(printf '%s' "$body" |
    sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1)
  if [ -z "$tag" ]; then
    tag=$(printf '%s' "$body" |
      grep -oE '/pia-foss/desktop/releases/tag/[^"/]+' | head -n1)
    tag=${tag##*/}
  fi
  if [ "$arch" = arm64 ]; then
    url=$(printf '%s' "$body" | grep -oE 'https://[^"\\<> ]*pia-linux-arm64-[0-9][^"\\<> ]*\.run' | head -n1)
  else
    url=$(printf '%s' "$body" | grep -oE 'https://[^"\\<> ]*pia-linux-[0-9][^"\\<> ]*\.run' | head -n1)
  fi
  if [ -z "$tag" ] || [ -z "$url" ]; then
    printf 'pia: release lookup found no tag or installer URL\n' >&2
    return 1
  fi

  # piactl reports tag+build, e.g. 3.8.0+08539, from pia-linux-3.8-08539.run
  build=${url##*-}
  build=${build%.run}
  printf '%s+%s %s\n' "${tag#v}" "$build" "$url"
}

# internal: installed PIA version, e.g. 3.7.2+08420
_uut_pia_version() {
  local ctl=/opt/piavpn/bin/piactl
  [ -x "$ctl" ] || ctl=$(command -v piactl 2>/dev/null) || return 1
  "$ctl" --version 2>/dev/null
}

# internal: download and run the PIA installer; it upgrades in place.
# Usage: _uut_pia_install <url>
_uut_pia_install() {
  local url=$1 tmp rc
  tmp=$(mktemp -d) || return 1
  if ! curl -fsSL --max-time 600 "$url" -o "$tmp/pia.run"; then
    rm -rf "$tmp"
    return 1
  fi
  chmod +x "$tmp/pia.run" || { rm -rf "$tmp"; return 1; }
  # --nox11 stops makeself from opening an xterm when stdout is a pipe;
  # --systemd is deterministic on Ubuntu. The installer invokes sudo itself.
  DEBIAN_FRONTEND=noninteractive "$tmp/pia.run" --nox11 -- --systemd
  rc=$?
  rm -rf "$tmp"
  return "$rc"
}

# internal: install PIA when it is missing; update-user-tools keeps it current.
_uut_pia_install_latest() {
  local release version url current
  if [ -x /opt/piavpn/bin/pia-client ]; then
    current=$(_uut_pia_version)
    printf 'pia already installed%s\n' "${current:+ ($current)}"
    return 0
  fi

  release=$(_uut_pia_release) || return 1
  read -r version url <<<"$release"
  sudo -v || return 1
  _uut_pia_install "$url" || return 1
  printf 'pia installed (%s)\n' "$version"
}

# internal: latest OpenBot release for this architecture, as
# "<version> <file name> <sha512>". The manifest is the one the app's own
# updater reads, so the lookup costs no GitHub API quota.
_uut_openbot_release() {
  local arch manifest name body version path sha512
  arch=$(dpkg --print-architecture 2>/dev/null) || arch=amd64
  case $arch in
    amd64) manifest=latest-linux.yml name=x86_64 ;;
    arm64) manifest=latest-linux-arm64.yml name=arm64 ;;
    *) return 1 ;;
  esac
  body=$(curl -fsSL --max-time 30 \
    "https://github.com/nightly-labs/openbot/releases/latest/download/$manifest" 2>/dev/null) || {
    printf 'openbot: could not reach the release manifest\n' >&2
    return 1
  }
  version=$(sed -n 's/^version: *//p' <<<"$body" | head -n 1)
  path=$(sed -n 's/^path: *//p' <<<"$body" | head -n 1)
  sha512=$(sed -n 's/^sha512: *//p' <<<"$body" | head -n 1)
  if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
     [ "$path" != "OpenBot-$version-$name.AppImage" ] ||
     [[ ! $sha512 =~ ^[A-Za-z0-9+/]{86}==$ ]]; then
    printf 'openbot: release manifest is not valid\n' >&2
    return 1
  fi
  printf '%s %s %s\n' "$version" "$path" "$sha512"
}

# internal: install the AppArmor profile the desktop AppImage needs on Ubuntu
# 23.10+. It comes from the installed image, so it always matches that build.
# sudo must already be authenticated; update-user-tools and install.sh do that.
_uut_openbot_apparmor() {
  local app=$1 tmp source profile=/etc/apparmor.d/openbot
  tmp=$(mktemp -d) || return 1
  if ! ( cd "$tmp" && "$app" --appimage-extract 'resources/linux/openbot.apparmor' >/dev/null 2>&1 ); then
    rm -rf "$tmp"
    return 1
  fi
  source=$tmp/squashfs-root/resources/linux/openbot.apparmor
  if cmp -s "$source" "$profile"; then
    rm -rf "$tmp"
    return 0
  fi
  # The profile needs AppArmor 4. Older systems do not restrict unprivileged
  # user namespaces, so they need no profile at all.
  if [ ! -d /sys/kernel/security/apparmor ]; then
    rm -rf "$tmp"
    return 2
  fi
  if [ ! -e /etc/apparmor.d/abi/4.0 ] && command -v apparmor_parser >/dev/null &&
     ! sudo -n apparmor_parser --skip-kernel-load --skip-cache "$source" >/dev/null 2>&1; then
    rm -rf "$tmp"
    printf 'warning: AppArmor 4 is unavailable; the OpenBot profile was not installed\n' >&2
    return 2
  fi
  if sudo -n install -m 0644 "$source" "$profile" &&
     sudo -n apparmor_parser --replace "$profile" >/dev/null 2>&1; then
    rm -rf "$tmp"
    printf 'openbot: AppArmor profile installed\n'
    return 0
  fi
  rm -rf "$tmp"
  printf 'warning: could not install the OpenBot AppArmor profile\n' >&2
  return 1
}

# internal: bootstrap the Application Menu entry and openbot:// handler before
# the app's first start. The app writes its own entry on every start, so an
# existing entry is left alone.
_uut_openbot_desktop_entry() {
  local app=$1 data entry icon tmp source mimeapps
  data=${XDG_DATA_HOME:-$HOME/.local/share}
  entry=$data/applications/openbot.desktop
  icon=${app%/*}/openbot.png

  if [ ! -e "$entry" ]; then
    tmp=$(mktemp -d) || return 1
    if ! ( cd "$tmp" && "$app" --appimage-extract 'resources/icons/icon-production.png' >/dev/null 2>&1 ); then
      rm -rf "$tmp"
      return 1
    fi
    source=$tmp/squashfs-root/resources/icons/icon-production.png
    install -D -m 0644 "$source" "$icon" || { rm -rf "$tmp"; return 1; }
    rm -rf "$tmp"

    mkdir -p "${entry%/*}" || return 1
    {
      printf '[Desktop Entry]\n'
      printf 'Type=Application\n'
      printf 'Name=OpenBot\n'
      printf 'Comment=A local-first multi-agent desktop workspace.\n'
      printf 'Exec="%s" %%U\n' "${app//%/%%}"
      printf 'Icon=%s\n' "$icon"
      printf 'Terminal=false\n'
      printf 'StartupNotify=true\n'
      printf 'Categories=Development;\n'
      printf 'StartupWMClass=openbot\n'
      printf 'MimeType=x-scheme-handler/openbot;\n'
    } >"$entry" || return 1
    chmod 0644 "$entry" || true
  fi
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "${entry%/*}" >/dev/null 2>&1 || true
  fi
  if command -v xdg-mime >/dev/null 2>&1; then
    # xdg-mime writes mimeapps.list.new over an existing file; on a fresh home
    # it needs one to read first, or it leaves the .new behind.
    mimeapps=${XDG_CONFIG_HOME:-$HOME/.config}/mimeapps.list
    mkdir -p "${mimeapps%/*}" 2>/dev/null || true
    [ -e "$mimeapps" ] || touch "$mimeapps" 2>/dev/null || true
    xdg-mime default openbot.desktop x-scheme-handler/openbot >/dev/null 2>&1 || true
  fi
}

# internal: download and install one desktop release, then its AppArmor
# profile. The image is replaced atomically, so a running app keeps working.
_uut_openbot_install() {
  local version=$1 path=$2 sha512=$3 app tmp actual
  app=$(dotfiles_openbot_desktop_app)
  tmp=$(mktemp -d) || return 1
  if ! curl -fsSL --max-time 900 \
      "https://github.com/nightly-labs/openbot/releases/download/v$version/$path" \
      -o "$tmp/OpenBot.AppImage"; then
    rm -rf "$tmp"
    return 1
  fi
  actual=$(openssl dgst -sha512 -binary "$tmp/OpenBot.AppImage" | openssl base64 -A)
  if [ "$actual" != "$sha512" ]; then
    printf 'error: openbot checksum mismatch\n' >&2
    rm -rf "$tmp"
    return 1
  fi
  mkdir -p "${app%/*}" || { rm -rf "$tmp"; return 1; }
  if ! install -m 755 "$tmp/OpenBot.AppImage" "$app.new" ||
     ! mv -f "$app.new" "$app"; then
    rm -f "$app.new"
    rm -rf "$tmp"
    return 1
  fi
  rm -rf "$tmp"
  _uut_openbot_apparmor "$app" ||
    printf 'warning: OpenBot AppArmor profile is not up to date\n' >&2
  return 0
}

# internal: install the desktop app when it is missing; update-user-tools keeps
# an existing copy current. Called by install.sh.
_uut_openbot_install_latest() {
  local app current release version path sha512
  app=$(dotfiles_openbot_desktop_app)
  if [ -x "$app" ]; then
    current=$(dotfiles_openbot_version "$app") || current=
    printf 'openbot already installed%s\n' "${current:+ ($current)}"
    _uut_openbot_apparmor "$app" ||
      printf 'warning: OpenBot AppArmor profile is not up to date\n' >&2
    _uut_openbot_desktop_entry "$app" ||
      printf 'warning: could not write the OpenBot menu entry\n' >&2
    return 0
  fi
  release=$(_uut_openbot_release) || return 1
  read -r version path sha512 <<<"$release"
  _uut_openbot_install "$version" "$path" "$sha512" || return 1
  printf 'openbot installed (%s)\n' "$version"
  _uut_openbot_desktop_entry "$app" ||
    printf 'warning: could not write the OpenBot menu entry\n' >&2
}

# internal: install the self-hosted server with the vendor script; only
# install.sh --with-openbot-server calls this. The vendor defaults to its own
# `openbot` user, keeps that user and the signed-in account on a re-run, and
# refuses an older release. update-user-tools keeps an installed server current.
_uut_openbot_server_install_latest() {
  local version script rc
  if dotfiles_openbot_server_installed; then
    version=$(dotfiles_openbot_server_version) || version=
    printf 'openbot server already installed%s\n' "${version:+ ($version)}"
    return 0
  fi
  script=$(mktemp) || return 1
  if ! curl -fsSL --max-time 60 -o "$script" \
      https://raw.githubusercontent.com/nightly-labs/openbot/main/scripts/install-server.sh; then
    rm -f "$script"
    return 1
  fi
  sudo bash "$script" --display-size 1280x800
  rc=$?
  rm -f "$script"
  [ "$rc" = 0 ] || return "$rc"
  version=$(dotfiles_openbot_server_version) || version=
  printf 'openbot server installed%s\n' "${version:+ ($version)}"
}

# internal: report pending user-tool updates without changing anything.
# $1 is 1 for a CLI-only install, where every item but the headless OpenBot
# server is a GUI app.
_uut_check() {
  local only_cli=${1:-0}
  local zip latest current release
  local ventoy_latest ventoy_current
  local xs_latest xs_current
  local rs_latest rs_current
  local od_latest od_current
  local pia_latest pia_url pia_current
  local ob_release ob_latest ob_current

  if [ "$only_cli" = 1 ]; then
    if ! dotfiles_openbot_server_installed; then
      printf '%-32s %s· skipped (not installed)%s\n' openbot-server "$dim" "$rst"
    else
      local srv_release srv_latest srv_current
      srv_release=$(_uut_openbot_release 2>/dev/null) || srv_release=
      srv_latest=${srv_release%% *}
      srv_current=$(dotfiles_openbot_server_version) || srv_current=
      if [ -z "$srv_latest" ] || [ -z "$srv_current" ]; then
        printf '%-32s %s? check unavailable%s\n' openbot-server "$dim" "$rst"
      elif ! dpkg --compare-versions "$srv_latest" gt "$srv_current"; then
        printf '%-32s %s· up to date (%s)%s\n' openbot-server "$dim" "$srv_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' openbot-server "$grn" "$srv_current" "$srv_latest" "$rst"
      fi
    fi
    return 0
  fi

  ob_release=$(_uut_openbot_release 2>/dev/null) || ob_release=
  ob_latest=${ob_release%% *}

  if [ ! -x "$HOME/Applications/WinBox/WinBox" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' winbox "$dim" "$rst"
  else
    zip=$(_uut_winbox_zip)
    latest=$zip
    latest=${latest#routeros/winbox/}
    latest=${latest%%/*}
    current=$(cat "$HOME/Applications/WinBox.version" 2>/dev/null)
    if [ -z "$zip" ]; then
      printf '%-32s %s? check unavailable%s\n' winbox "$dim" "$rst"
    elif [ "$latest" = "$current" ]; then
      printf '%-32s %s· up to date (%s)%s\n' winbox "$dim" "$current" "$rst"
    else
      printf '%-32s %s↑ update available (%s => %s)%s\n' winbox "$grn" "$current" "$latest" "$rst"
    fi
  fi

  if ! _uut_ventoy_installed "$HOME/Applications/Ventoy"; then
    printf '%-32s %s· skipped (not installed)%s\n' ventoy "$dim" "$rst"
  else
    ventoy_current=$(cat "$HOME/Applications/Ventoy/ventoy/version" 2>/dev/null)
    if ! release=$(_uut_ventoy_release 2>/dev/null); then
      printf '%-32s %s? check unavailable%s\n' ventoy "$dim" "$rst"
    else
      read -r ventoy_latest _ <<<"$release"
      if [ -z "$ventoy_current" ] || [ -z "$ventoy_latest" ]; then
        printf '%-32s %s? check unavailable%s\n' ventoy "$dim" "$rst"
      elif ! dpkg --compare-versions "$ventoy_latest" gt "$ventoy_current"; then
        printf '%-32s %s· up to date (%s)%s\n' ventoy "$dim" "$ventoy_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' ventoy "$grn" "$ventoy_current" "$ventoy_latest" "$rst"
      fi
    fi
  fi

  if [ ! -x "$HOME/Applications/XStreamingDesktop/XStreaming.AppImage" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' xstreaming "$dim" "$rst"
  else
    xs_current=$(cat "$HOME/Applications/XStreamingDesktop/version" 2>/dev/null)
    if ! release=$(_uut_xstreaming_release 2>/dev/null); then
      printf '%-32s %s? check unavailable%s\n' xstreaming "$dim" "$rst"
    else
      read -r xs_latest _ <<<"$release"
      if [ -z "$xs_current" ] || [ -z "$xs_latest" ]; then
        printf '%-32s %s? check unavailable%s\n' xstreaming "$dim" "$rst"
      elif ! dpkg --compare-versions "$xs_latest" gt "$xs_current"; then
        printf '%-32s %s· up to date (%s)%s\n' xstreaming "$dim" "$xs_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' xstreaming "$grn" "$xs_current" "$xs_latest" "$rst"
      fi
    fi
  fi

  if [ ! -x "$HOME/Applications/RSCode/RSCode.AppImage" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' rscode "$dim" "$rst"
  else
    rs_current=$(cat "$HOME/Applications/RSCode/version" 2>/dev/null)
    if ! release=$(_uut_rscode_release 2>/dev/null); then
      printf '%-32s %s? check unavailable%s\n' rscode "$dim" "$rst"
    else
      read -r rs_latest _ <<<"$release"
      if [ -z "$rs_current" ] || [ -z "$rs_latest" ]; then
        printf '%-32s %s? check unavailable%s\n' rscode "$dim" "$rst"
      elif ! dpkg --compare-versions "$rs_latest" gt "$rs_current"; then
        printf '%-32s %s· up to date (%s)%s\n' rscode "$dim" "$rs_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' rscode "$grn" "$rs_current" "$rs_latest" "$rst"
      fi
    fi
  fi

  if [ ! -x "$HOME/Applications/Obsidian/Obsidian.AppImage" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' obsidian "$dim" "$rst"
  else
    od_current=$(cat "$HOME/Applications/Obsidian/version" 2>/dev/null)
    if ! release=$(_uut_obsidian_release 2>/dev/null); then
      printf '%-32s %s? check unavailable%s\n' obsidian "$dim" "$rst"
    else
      read -r od_latest _ <<<"$release"
      if [ -z "$od_current" ] || [ -z "$od_latest" ]; then
        printf '%-32s %s? check unavailable%s\n' obsidian "$dim" "$rst"
      elif ! dpkg --compare-versions "$od_latest" gt "$od_current"; then
        printf '%-32s %s· up to date (%s)%s\n' obsidian "$dim" "$od_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' obsidian "$grn" "$od_current" "$od_latest" "$rst"
      fi
    fi
  fi

  if [ ! -x /opt/piavpn/bin/piactl ]; then
    printf '%-32s %s· skipped (not installed)%s\n' pia "$dim" "$rst"
  else
    pia_current=$(_uut_pia_version)
    if ! release=$(_uut_pia_release 2>/dev/null); then
      printf '%-32s %s? check unavailable%s\n' pia "$dim" "$rst"
    else
      read -r pia_latest pia_url <<<"$release"
      if [ -z "$pia_current" ] || [ -z "$pia_latest" ]; then
        printf '%-32s %s? check unavailable%s\n' pia "$dim" "$rst"
      elif ! dpkg --compare-versions "$pia_latest" gt "$pia_current"; then
        printf '%-32s %s· up to date (%s)%s\n' pia "$dim" "$pia_current" "$rst"
      else
        printf '%-32s %s↑ update available (%s => %s)%s\n' pia "$grn" "$pia_current" "$pia_latest" "$rst"
      fi
    fi
  fi

  if [ ! -x "$(dotfiles_openbot_desktop_app)" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' openbot-desktop "$dim" "$rst"
  else
    ob_current=$(dotfiles_openbot_version "$(dotfiles_openbot_desktop_app)")
    if [ -z "$ob_latest" ] || [ -z "$ob_current" ]; then
      printf '%-32s %s? check unavailable%s\n' openbot-desktop "$dim" "$rst"
    elif ! dpkg --compare-versions "$ob_latest" gt "$ob_current"; then
      printf '%-32s %s· up to date (%s)%s\n' openbot-desktop "$dim" "$ob_current" "$rst"
    else
      printf '%-32s %s↑ update available (%s => %s)%s\n' openbot-desktop "$grn" "$ob_current" "$ob_latest" "$rst"
    fi
  fi

  if ! dotfiles_openbot_server_installed; then
    printf '%-32s %s· skipped (not installed)%s\n' openbot-server "$dim" "$rst"
  else
    ob_current=$(dotfiles_openbot_server_version)
    if [ -z "$ob_latest" ] || [ -z "$ob_current" ]; then
      printf '%-32s %s? check unavailable%s\n' openbot-server "$dim" "$rst"
    elif ! dpkg --compare-versions "$ob_latest" gt "$ob_current"; then
      printf '%-32s %s· up to date (%s)%s\n' openbot-server "$dim" "$ob_current" "$rst"
    else
      printf '%-32s %s↑ update available (%s => %s)%s\n' openbot-server "$grn" "$ob_current" "$ob_latest" "$rst"
    fi
  fi
}

# internal: update an installed OpenBot server. The vendor CLI owns the staged
# release and the restart. $1 is the log directory, $2 the "<version> ..."
# release string. Called by update-user-tools, which provides _uut_run and the
# color variables. Returns 1 when the update failed.
_uut_openbot_server_update() {
  local logdir=$1 ob_release=$2
  local ob_srv_current ob_srv_latest ob_srv_after
  if ! dotfiles_openbot_server_installed; then
    printf '%-32s %s· skipped (not installed)%s\n' openbot-server "$dim" "$rst"
    return 0
  fi
  ob_srv_current=$(dotfiles_openbot_server_version) || ob_srv_current=
  ob_srv_latest=${ob_release%% *}
  if [ -z "$ob_srv_current" ] || [ -z "$ob_srv_latest" ]; then
    printf '%-32s %s? check unavailable%s\n' openbot-server "$dim" "$rst"
  elif ! dpkg --compare-versions "$ob_srv_latest" gt "$ob_srv_current"; then
    printf '%-32s %s· already latest (%s)%s\n' openbot-server "$dim" "$ob_srv_current" "$rst"
  elif ! sudo -v; then
    printf '%-32s %sx failed (sudo authentication)%s\n' openbot-server "$red" "$rst"
    return 1
  elif _uut_run openbot-server sudo -n openbot update; then
    ob_srv_after=$(dotfiles_openbot_server_version) || ob_srv_after=$ob_srv_current
    if [ "$ob_srv_after" = "$ob_srv_current" ]; then
      printf '%-32s %s· already latest (%s)%s\n' openbot-server "$dim" "$ob_srv_current" "$rst"
    else
      printf '%-32s %s↑ updated %s => %s%s\n' openbot-server "$grn" "$ob_srv_current" "$ob_srv_after" "$rst"
    fi
  else
    printf '%-32s %sx failed (update)%s\n' openbot-server "$red" "$rst"
    return 1
  fi
  dotfiles_state_tool openbot-server "$(dotfiles_openbot_server_version)" || true
}

# update-user-tools: update the user-facing apps that live outside apt.
# Usage: update-user-tools [-v|--verbose] [--check] [--only-cli|--all]
update-user-tools() {
  local verbose=0 check=0 only_cli=
  while [ "$#" -gt 0 ]; do
    case $1 in
      -v|--verbose) verbose=1 ;;
      --check) check=1 ;;
      --only-cli) only_cli=1 ;;
      --all) only_cli=0 ;;
      *) printf 'update-user-tools: unknown option %s\n' "$1" >&2; return 1 ;;
    esac
    shift
  done
  # The saved install mode is the default; --only-cli/--all override it here.
  if [ -z "$only_cli" ]; then
    if dotfiles_only_cli; then only_cli=1; else only_cli=0; fi
  fi

  if [ "$(id -u)" -eq 0 ]; then
    printf 'update-user-tools: run as your user, not root (it updates files under %s)\n' "$HOME" >&2
    return 1
  fi

  local dim='' grn='' red='' rst=''
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    dim=$'\033[2m' grn=$'\033[32m' red=$'\033[31m' rst=$'\033[0m'
  fi

  if [ "$check" = 1 ]; then
    printf '\n%s==> update-user-tools --check%s\n' "$dim" "$rst"
    _uut_check "$only_cli"
    return 0
  fi

  printf '\n%s==> update-user-tools%s\n' "$dim" "$rst"

  local logdir
  logdir=$(mktemp -d "${TMPDIR:-/tmp}/update-user-tools.XXXXXX") || return 1

  local failed=0
  _uut_run() {
    local label=$1
    shift
    local rc
    if [ "$verbose" = 1 ]; then
      "$@" 2>&1 | tee "$logdir/$label.log"
      rc=${PIPESTATUS[0]}
    else
      printf '%s%-32s ...%s' "$dim" "$label" "$rst"
      "$@" </dev/null >"$logdir/$label.log" 2>&1
      rc=$?
      printf '\r\033[K'
    fi
    return "$rc"
  }

  # Every remaining item is a GUI app, so a CLI-only machine updates only the
  # headless OpenBot server.
  if [ "$only_cli" = 1 ]; then
    local ob_release=
    if dotfiles_openbot_server_installed; then
      ob_release=$(_uut_openbot_release 2>/dev/null) || ob_release=
    fi
    _uut_openbot_server_update "$logdir" "$ob_release" || failed=1
    dotfiles_state_last_run update-user-tools || true
    if [ "$failed" = 1 ]; then
      printf '\n%slogs: %s%s\n' "$dim" "$logdir" "$rst"
      return 1
    fi
    rm -rf "$logdir"
    return 0
  fi

  # --- WinBox: a zip from MikroTik, no package manager, no checksum ---
  local wb_dir="$HOME/Applications/WinBox"
  local wb_marker="$HOME/Applications/WinBox.version"
  if [ ! -x "$wb_dir/WinBox" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' winbox "$dim" "$rst"
  else
    local zip latest current
    zip=$(_uut_winbox_zip)
    latest=$zip
    latest=${latest#routeros/winbox/}
    latest=${latest%%/*}
    current=$(cat "$wb_marker" 2>/dev/null)
    if [ -z "$zip" ]; then
      printf '%-32s %sx failed (no release found)%s\n' winbox "$red" "$rst"
      failed=1
    elif [ "$latest" = "$current" ]; then
      if _uut_winbox_desktop "$wb_dir"; then
        printf '%-32s %s· already latest (%s)%s\n' winbox "$dim" "$latest" "$rst"
      else
        printf '%-32s %sx failed (desktop entry)%s\n' winbox "$red" "$rst"
        failed=1
      fi
    elif _uut_run winbox _uut_winbox_fetch "$zip" "$logdir"; then
      local new_hash old_hash
      new_hash=$(sha256sum "$logdir/winbox/WinBox" | cut -d' ' -f1)
      old_hash=$(sha256sum "$wb_dir/WinBox" | cut -d' ' -f1)
      if [ "$new_hash" = "$old_hash" ]; then
        printf '%s\n' "$latest" > "$wb_marker"
        if _uut_winbox_desktop "$wb_dir"; then
          printf '%-32s %s· already latest (%s)%s\n' winbox "$dim" "$latest" "$rst"
        else
          printf '%-32s %sx failed (desktop entry)%s\n' winbox "$red" "$rst"
          failed=1
        fi
      elif _uut_run winbox _uut_winbox_install "$logdir/winbox" "$wb_dir" "$latest" "$wb_marker"; then
        if [ -n "$current" ]; then
          printf '%-32s %s↑ updated %s => %s%s\n' winbox "$grn" "$current" "$latest" "$rst"
        else
          printf '%-32s %s↑ updated => %s%s\n' winbox "$grn" "$latest" "$rst"
        fi
      else
        printf '%-32s %sx failed (exit %s)%s\n' winbox "$red" "$?" "$rst"
        failed=1
      fi
    else
      printf '%-32s %sx failed (download)%s\n' winbox "$red" "$rst"
      failed=1
    fi
  fi
  if [ -x "$wb_dir/WinBox" ]; then
    dotfiles_state_tool winbox "$(cat "$wb_marker" 2>/dev/null)" || true
  fi

  # --- Ventoy: SourceForge tarball, no apt repo, installs when missing ---
  local vt_dir="$HOME/Applications/Ventoy"
  local vt_current vt_release vt_latest vt_url
  vt_current=$(cat "$vt_dir/ventoy/version" 2>/dev/null) || vt_current=
  if ! vt_release=$(_uut_ventoy_release 2>"$logdir/ventoy.log"); then
    printf '%-32s %sx failed (release lookup)%s\n' ventoy "$red" "$rst"
    failed=1
  else
    read -r vt_latest vt_url <<<"$vt_release"
    if [ -z "$vt_latest" ] || [ -z "$vt_url" ]; then
      printf '%-32s %sx failed (version)%s\n' ventoy "$red" "$rst"
      failed=1
    elif ! _uut_ventoy_installed "$vt_dir"; then
      if _uut_run ventoy _uut_ventoy_update "$vt_latest" "$vt_url" "$vt_dir"; then
        printf '%-32s %s+ installed (%s)%s\n' ventoy "$grn" "$vt_latest" "$rst"
      else
        printf '%-32s %sx failed (install)%s\n' ventoy "$red" "$rst"
        failed=1
      fi
    elif [ -n "$vt_current" ] && ! dpkg --compare-versions "$vt_latest" gt "$vt_current"; then
      if _uut_ventoy_desktop "$vt_dir"; then
        printf '%-32s %s· already latest (%s)%s\n' ventoy "$dim" "$vt_current" "$rst"
      else
        printf '%-32s %sx failed (desktop entry)%s\n' ventoy "$red" "$rst"
        failed=1
      fi
    elif _uut_run ventoy _uut_ventoy_update "$vt_latest" "$vt_url" "$vt_dir"; then
      local vt_after
      vt_after=$(cat "$vt_dir/ventoy/version" 2>/dev/null) || vt_after=$vt_latest
      if [ -n "$vt_current" ]; then
        printf '%-32s %s↑ updated %s => %s%s\n' ventoy "$grn" "$vt_current" "$vt_after" "$rst"
      else
        printf '%-32s %s↑ updated => %s%s\n' ventoy "$grn" "$vt_after" "$rst"
      fi
    else
      printf '%-32s %sx failed (update)%s\n' ventoy "$red" "$rst"
      failed=1
    fi
  fi
  if _uut_ventoy_installed "$vt_dir"; then
    vt_current=$(cat "$vt_dir/ventoy/version" 2>/dev/null) || vt_current=
    dotfiles_state_tool ventoy "$vt_current" || true
  fi

  # --- XStreamingDesktop: AppImage from GitHub releases, no apt repo ---
  local xs_dir="$HOME/Applications/XStreamingDesktop"
  local xs_marker="$xs_dir/version"
  local xs_current xs_release xs_latest xs_url
  xs_current=$(cat "$xs_marker" 2>/dev/null) || xs_current=
  if ! xs_release=$(_uut_xstreaming_release 2>"$logdir/xstreaming.log"); then
    printf '%-32s %sx failed (release lookup)%s\n' xstreaming "$red" "$rst"
    failed=1
  else
    read -r xs_latest xs_url <<<"$xs_release"
    if [ -z "$xs_latest" ] || [ -z "$xs_url" ]; then
      printf '%-32s %sx failed (version)%s\n' xstreaming "$red" "$rst"
      failed=1
    elif [ ! -x "$xs_dir/XStreaming.AppImage" ]; then
      if _uut_run xstreaming _uut_xstreaming_update "$xs_latest" "$xs_url" "$xs_dir" "$xs_marker"; then
        printf '%-32s %s+ installed (%s)%s\n' xstreaming "$grn" "$xs_latest" "$rst"
      else
        printf '%-32s %sx failed (install)%s\n' xstreaming "$red" "$rst"
        failed=1
      fi
    elif [ -n "$xs_current" ] && ! dpkg --compare-versions "$xs_latest" gt "$xs_current"; then
      if _uut_xstreaming_launcher "$xs_dir" && _uut_xstreaming_desktop "$xs_dir"; then
        printf '%-32s %s· already latest (%s)%s\n' xstreaming "$dim" "$xs_current" "$rst"
      else
        printf '%-32s %sx failed (desktop entry)%s\n' xstreaming "$red" "$rst"
        failed=1
      fi
    elif _uut_run xstreaming _uut_xstreaming_update "$xs_latest" "$xs_url" "$xs_dir" "$xs_marker"; then
      printf '%-32s %s↑ updated %s => %s%s\n' xstreaming "$grn" "$xs_current" "$xs_latest" "$rst"
    else
      printf '%-32s %sx failed (update)%s\n' xstreaming "$red" "$rst"
      failed=1
    fi
  fi
  if [ -x "$xs_dir/XStreaming.AppImage" ]; then
    dotfiles_state_tool xstreaming "$(cat "$xs_marker" 2>/dev/null)" || true
  fi

  # --- RSCode: a GitHub release AppImage, no apt repo ---
  local rs_dir="$HOME/Applications/RSCode"
  local rs_marker="$rs_dir/version"
  local rs_current rs_release rs_latest rs_url
  rs_current=$(cat "$rs_marker" 2>/dev/null) || rs_current=
  if ! rs_release=$(_uut_rscode_release 2>"$logdir/rscode.log"); then
    printf '%-32s %sx failed (release lookup)%s\n' rscode "$red" "$rst"
    failed=1
  else
    read -r rs_latest rs_url <<<"$rs_release"
    if [ -z "$rs_latest" ] || [ -z "$rs_url" ]; then
      printf '%-32s %sx failed (version)%s\n' rscode "$red" "$rst"
      failed=1
    elif [ ! -x "$rs_dir/RSCode.AppImage" ]; then
      if _uut_run rscode _uut_rscode_update "$rs_latest" "$rs_url" "$rs_dir" "$rs_marker"; then
        printf '%-32s %s+ installed (%s)%s\n' rscode "$grn" "$rs_latest" "$rst"
      else
        printf '%-32s %sx failed (install)%s\n' rscode "$red" "$rst"
        failed=1
      fi
    elif [ -n "$rs_current" ] && ! dpkg --compare-versions "$rs_latest" gt "$rs_current"; then
      if _uut_rscode_desktop "$rs_dir"; then
        printf '%-32s %s· already latest (%s)%s\n' rscode "$dim" "$rs_current" "$rst"
      else
        printf '%-32s %sx failed (desktop entry)%s\n' rscode "$red" "$rst"
        failed=1
      fi
    elif _uut_run rscode _uut_rscode_update "$rs_latest" "$rs_url" "$rs_dir" "$rs_marker"; then
      printf '%-32s %s↑ updated %s => %s%s\n' rscode "$grn" "$rs_current" "$rs_latest" "$rst"
    else
      printf '%-32s %sx failed (update)%s\n' rscode "$red" "$rst"
      failed=1
    fi
  fi
  if [ -x "$rs_dir/RSCode.AppImage" ]; then
    dotfiles_state_tool rscode "$(cat "$rs_marker" 2>/dev/null)" || true
  fi

  # --- Obsidian: a GitHub release AppImage, no apt repo ---
  local od_dir="$HOME/Applications/Obsidian"
  local od_marker="$od_dir/version"
  local od_current od_release od_latest od_url
  od_current=$(cat "$od_marker" 2>/dev/null) || od_current=
  if ! od_release=$(_uut_obsidian_release 2>"$logdir/obsidian.log"); then
    printf '%-32s %sx failed (release lookup)%s\n' obsidian "$red" "$rst"
    failed=1
  else
    read -r od_latest od_url <<<"$od_release"
    if [ -z "$od_latest" ] || [ -z "$od_url" ]; then
      printf '%-32s %sx failed (version)%s\n' obsidian "$red" "$rst"
      failed=1
    elif [ ! -x "$od_dir/Obsidian.AppImage" ]; then
      if _uut_run obsidian _uut_obsidian_update "$od_latest" "$od_url" "$od_dir" "$od_marker"; then
        printf '%-32s %s+ installed (%s)%s\n' obsidian "$grn" "$od_latest" "$rst"
      else
        printf '%-32s %sx failed (install)%s\n' obsidian "$red" "$rst"
        failed=1
      fi
    elif [ -n "$od_current" ] && ! dpkg --compare-versions "$od_latest" gt "$od_current"; then
      if _uut_obsidian_desktop "$od_dir"; then
        printf '%-32s %s· already latest (%s)%s\n' obsidian "$dim" "$od_current" "$rst"
      else
        printf '%-32s %sx failed (desktop entry)%s\n' obsidian "$red" "$rst"
        failed=1
      fi
    elif _uut_run obsidian _uut_obsidian_update "$od_latest" "$od_url" "$od_dir" "$od_marker"; then
      printf '%-32s %s↑ updated %s => %s%s\n' obsidian "$grn" "$od_current" "$od_latest" "$rst"
    else
      printf '%-32s %sx failed (update)%s\n' obsidian "$red" "$rst"
      failed=1
    fi
  fi
  if [ -x "$od_dir/Obsidian.AppImage" ]; then
    dotfiles_state_tool obsidian "$(cat "$od_marker" 2>/dev/null)" || true
  fi

  # --- PIA VPN: official .run installer, no apt repo, needs root ---
  local pia_ctl=/opt/piavpn/bin/piactl
  if [ ! -x "$pia_ctl" ]; then
    printf '%-32s %s· skipped (not installed)%s\n' pia "$dim" "$rst"
  else
    local pia_current pia_release pia_latest pia_url pia_after
    pia_current=$(_uut_pia_version)
    if ! pia_release=$(_uut_pia_release 2>"$logdir/pia.log"); then
      printf '%-32s %sx failed (release lookup)%s\n' pia "$red" "$rst"
      failed=1
    else
      read -r pia_latest pia_url <<<"$pia_release"
      if [ -z "$pia_current" ] || [ -z "$pia_latest" ]; then
        printf '%-32s %sx failed (version)%s\n' pia "$red" "$rst"
        failed=1
      elif ! dpkg --compare-versions "$pia_latest" gt "$pia_current"; then
        printf '%-32s %s· already latest (%s)%s\n' pia "$dim" "$pia_current" "$rst"
      elif ! sudo -v; then
        printf '%-32s %sx failed (sudo authentication)%s\n' pia "$red" "$rst"
        failed=1
      elif _uut_run pia _uut_pia_install "$pia_url"; then
        pia_after=$(_uut_pia_version)
        printf '%-32s %s↑ updated %s => %s%s\n' pia "$grn" "$pia_current" "$pia_after" "$rst"
      else
        printf '%-32s %sx failed (exit %s)%s\n' pia "$red" "$?" "$rst"
        failed=1
      fi
    fi
  fi
  if [ -x "$pia_ctl" ]; then
    dotfiles_state_tool pia "$(_uut_pia_version)" || true
  fi

  # --- OpenBot desktop: a GitHub AppImage, also owned by install.sh ---
  local ob_app ob_current ob_before ob_release ob_latest ob_path ob_sha
  ob_app=$(dotfiles_openbot_desktop_app)
  ob_current=$(dotfiles_openbot_version "$ob_app") || ob_current=
  if ! ob_release=$(_uut_openbot_release 2>"$logdir/openbot.log"); then
    printf '%-32s %sx failed (release lookup)%s\n' openbot-desktop "$red" "$rst"
    failed=1
  else
    read -r ob_latest ob_path ob_sha <<<"$ob_release"
    if [ -z "$ob_latest" ] || [ -z "$ob_path" ] || [ -z "$ob_sha" ]; then
      printf '%-32s %sx failed (version)%s\n' openbot-desktop "$red" "$rst"
      failed=1
    elif [ ! -x "$ob_app" ]; then
      if ! sudo -v; then
        printf '%-32s %sx failed (sudo authentication)%s\n' openbot-desktop "$red" "$rst"
        failed=1
      elif _uut_run openbot _uut_openbot_install "$ob_latest" "$ob_path" "$ob_sha"; then
        printf '%-32s %s+ installed (%s)%s\n' openbot-desktop "$grn" "$ob_latest" "$rst"
      else
        printf '%-32s %sx failed (install)%s\n' openbot-desktop "$red" "$rst"
        failed=1
      fi
    elif [ -n "$ob_current" ] && ! dpkg --compare-versions "$ob_latest" gt "$ob_current"; then
      printf '%-32s %s· already latest (%s)%s\n' openbot-desktop "$dim" "$ob_current" "$rst"
    elif ! sudo -v; then
      printf '%-32s %sx failed (sudo authentication)%s\n' openbot-desktop "$red" "$rst"
      failed=1
    else
      ob_before=$ob_current
      if _uut_run openbot _uut_openbot_install "$ob_latest" "$ob_path" "$ob_sha"; then
        ob_current=$(dotfiles_openbot_version "$ob_app") || ob_current=$ob_latest
        if [ -n "$ob_before" ]; then
          printf '%-32s %s↑ updated %s => %s%s\n' openbot-desktop "$grn" "$ob_before" "$ob_current" "$rst"
        else
          printf '%-32s %s↑ updated => %s%s\n' openbot-desktop "$grn" "$ob_current" "$rst"
        fi
      else
        printf '%-32s %sx failed (update)%s\n' openbot-desktop "$red" "$rst"
        failed=1
      fi
    fi
  fi
  if [ -x "$ob_app" ]; then
    _uut_openbot_desktop_entry "$ob_app" ||
      printf 'warning: could not write the OpenBot menu entry\n' >&2
    dotfiles_state_tool openbot-desktop "$(dotfiles_openbot_version "$ob_app")" || true
  fi

  # --- OpenBot server: the vendor CLI owns the staged release and the restart ---
  _uut_openbot_server_update "$logdir" "$ob_release" || failed=1

  dotfiles_state_last_run update-user-tools || true
  if [ "$failed" = 1 ]; then
    printf '\n%slogs: %s%s\n' "$dim" "$logdir" "$rst"
    return 1
  fi
  rm -rf "$logdir"
}

# update-dotfiles: fast-forward the repository that owns ~/.bashrc.d.
# Usage: update-dotfiles [-v|--verbose]
update-dotfiles() {
  local verbose=0
  case "${1:-}" in -v|--verbose) verbose=1 ;; esac

  if [ "$(id -u)" -eq 0 ]; then
    printf 'update-dotfiles: run as your user, not root\n' >&2
    return 1
  fi

  local dim='' grn='' red='' rst=''
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    dim=$'\033[2m' grn=$'\033[32m' red=$'\033[31m' rst=$'\033[0m'
  fi

  printf '\n%s==> update-dotfiles%s\n' "$dim" "$rst"

  local link repo before after log rc
  link=$(readlink -f "$HOME/.bashrc.d" 2>/dev/null) || link=
  repo=
  [ -n "$link" ] && repo=$(dirname "$link")
  if [ -z "$repo" ] || ! git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf '%-32s %sx failed (dotfiles repo not found)%s\n' dotfiles "$red" "$rst"
    return 1
  fi
  if ! git -C "$repo" diff --quiet || ! git -C "$repo" diff --cached --quiet; then
    printf '%-32s %sx failed (uncommitted changes)%s\n' dotfiles "$red" "$rst"
    return 1
  fi

  before=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null) || before=
  if [ -z "$before" ]; then
    printf '%-32s %sx failed (not a git checkout)%s\n' dotfiles "$red" "$rst"
    return 1
  fi

  log=$(mktemp) || return 1
  if [ "$verbose" = 1 ]; then
    git -C "$repo" pull --ff-only 2>&1 | tee "$log"
    rc=${PIPESTATUS[0]}
  else
    git -C "$repo" pull --ff-only >"$log" 2>&1
    rc=$?
  fi
  if [ "$rc" -ne 0 ]; then
    printf '%-32s %sx failed (git pull)%s\n' dotfiles "$red" "$rst"
    sed 's/^/  /' "$log"
    rm -f "$log"
    return 1
  fi
  rm -f "$log"

  after=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null) || after=$before
  if [ "$after" = "$before" ]; then
    printf '%-32s %s· already latest (%s)%s\n' dotfiles "$dim" "$after" "$rst"
  else
    printf '%-32s %s↑ updated %s => %s%s\n' dotfiles "$grn" "$before" "$after" "$rst"
    printf '%sopen a new shell to load the updated fragments%s\n' "$dim" "$rst"
  fi
  dotfiles_state_repo "$repo" || true
  dotfiles_state_last_run update-dotfiles || true
}

# update-all: dotfiles first, then the apt upgrade, developer tools and user tools.
# Usage: update-all [-v|--verbose] [--only-cli|--all]
# Every phase runs even if the previous one fails; exit status is non-zero if any did.
update-all() {
  local verbose=0 mode_args=()
  while [ "$#" -gt 0 ]; do
    case $1 in
      -v|--verbose) verbose=1 ;;
      --only-cli|--all) mode_args+=("$1") ;;
      *) printf 'update-all: unknown option %s\n' "$1" >&2; return 1 ;;
    esac
    shift
  done

  if [ "$(id -u)" -eq 0 ]; then
    printf 'update-all: run as your user, not root (it updates your home and apt)\n' >&2
    return 1
  fi

  local rc=0 args=()
  if [ "$verbose" = 1 ]; then args+=(-v); fi
  update-dotfiles "${args[@]}" || rc=1
  update-apt-all "${args[@]}" || rc=1
  update-dev-tools "${args[@]}" "${mode_args[@]}" || rc=1
  update-user-tools "${args[@]}" "${mode_args[@]}" || rc=1
  return "$rc"
}
