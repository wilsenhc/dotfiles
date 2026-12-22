# Configuration

## Git

`home/gitconfig` holds the shared Git settings:

- `init.defaultBranch=main`
- `pull.ff=only`
- `fetch.prune=true`
- `push.autoSetupRemote=true`
- `color.ui=auto`
- aliases `st`, `co`, `br`, `lg`, `last`, `unstage`, and `removed-branches`

`git removed-branches` lists local branches whose remote was deleted; `git removed-branches --prune` deletes them. The command comes from the globally installed `git-removed-branches` package, and the alias is defined in `home/gitconfig`.

`install.sh` adds a managed `[include]` block to `~/.gitconfig` rather than symlinking the file, so `git config --global` never writes into the repository. The managed file includes `~/.gitconfig.local`, which is where the machine-specific identity belongs:

```ini
[user]
    name = Your Name
    email = you@example.com
```

The repository itself contains no name or email, and `~/.gitconfig.local` is not managed or backed up as part of the repo.

## Login environment

`~/.profile` is read by login shells: TTY logins, SSH logins, and some display-manager sessions. It is not read by every GUI application or by non-login interactive shells; those read `~/.bashrc`.

`install.sh` appends a marker block to `~/.profile` that sources `~/.profile.d/*.sh`. `~/.profile.d` points at the repository's `profile/` directory, the same pattern as `~/.bashrc.d` and `bash/`.

- `profile/00-env.sh` sources `bash/00-env.sh`, keeping the login and interactive environments identical.
- `profile/99-local.sh` sources `~/.profile.local` if it exists.
- `bash/99-local.sh` sources `~/.bashrc.local` if it exists.

`bash/00-env.sh` adds these directories to `PATH` when they exist:

- `~/.local/bin`
- `~/.bun/bin`
- `~/.opencode/bin`
- `~/.config/composer/vendor/bin`
- `~/.local/share/mise/shims`
- `~/.local/share/lerd/bin`

The mise shims come from lerd: it installs Go and Rust with its bundled mise, so the shell needs mise's shims to find them. lerd's own shims are added after them and keep precedence.

It also sets `PAGER=less` and `LESS=-R` unless already set. `EDITOR` and `BROWSER` are deliberately left to `~/.profile.local`.

If `TERM` is `xterm-ghostty` and the machine has no terminfo entry for it (a headless server without Ghostty installed), it falls back to `TERM=xterm-256color` so `clear`, `less`, `vim` and similar tools keep working.

If a GUI application needs an environment variable that it does not inherit from `.profile`, use `~/.config/environment.d/*.conf`; that directory is not managed by this repository.

## Host-local files

Machine-specific, non-secret values live in:

- `~/.gitconfig.local`
- `~/.profile.local`
- `~/.bashrc.local`

These files are not tracked and are not stored in the backup manifest. Secrets, API keys, passwords and tokens belong in a password manager, not these files.

## OpenCode

`install.sh` symlinks `home/opencode/opencode.jsonc` into `~/.config/opencode/opencode.jsonc`, like the Zed settings. The tracked file holds only the shared definitions — `instructions`, `lsp` and `mcp.servers`, including each server's command, URL and non-secret environment variables. Paths under the user's home use `{env:HOME}`, which OpenCode substitutes with the target machine's home directory, so the same file works for any user. Do not put credentials in it; OpenCode expands `{env:...}` references at load time instead.

Edits OpenCode makes to the global config go through the symlink into the repository. `install.sh` also snapshots the user-authored OpenCode configuration before installing or updating tools. The snapshot is stored in the normal backup set but is redacted and excluded from `dotfiles restore`:

- included: `opencode.jsonc`, `tui.jsonc`, `cli.json`, `AGENTS.md`, `commands/`, `plugins/`, `herdr-tui-session.js`, `herdr-opencode/`
- excluded: `node_modules/`, installed skills, `service.json`, `auth.json`, the OpenCode database and logs
- redacted: keys whose names match `env`, `apiKey`, `token`, `secret` or `password`, including `x-api-key` headers

Because the snapshot has no credentials, restoring it would silently lose access tokens and service passwords. `dotfiles restore` reports it as a skipped snapshot instead. Plugin code may still reference environment variable names (for example `process.env.HERDR_PANE_ID`); only values and credential-bearing keys are excluded.

## herdr

`install.sh` installs `home/herdr-automatic-rename/config.sh` as `~/.config/herdr-automatic-rename/config.sh`, the settings file the `herdr-automatic-rename` plugin reads. It keeps one tab number in `[3] lazygit` form, names each tab after its program's real name (agent tabs read `claude`, `opencode`, `codex`) rather than the task or session topic, and stops directory/branch context and sidebar topics. The plugin's full option list is `config.example.sh` in its checkout under `~/.config/herdr/plugins/`; host-specific additions belong in that copied file, which the next `install.sh` run backs up as a differing target.

## Zed

`install.sh` symlinks every file in `home/zed/` into `~/.config/zed/`, so the settings Zed writes are the ones in the repository:

- tracked: `settings.json`; drop `keymap.json`, `tasks.json`, `snippets/` or `themes/` into `home/zed/` and the next run links them too
- not tracked: Zed's state (`db/`, `conversations/`, `logs/`) and installed extensions under `~/.local/share/zed/extensions/`

Zed has no include mechanism, so machine-specific values have to live in the same `settings.json`; keep them out when possible. Extensions can be declared in the file with `auto_install_extensions` instead of syncing the extensions directory.
