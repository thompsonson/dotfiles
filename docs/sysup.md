# System Update Utility (sysup)

`sysup` is a cross-platform system update utility that manages all package managers and tools from a single entry point. It works on macOS, Linux, and WSL.

**Source:** `~/.local/bin/sysup` (`dot_local/bin/executable_sysup` in chezmoi)

## Synopsis

```bash
sysup                   # Show what's outdated (same as sysup status)
sysup status            # Read-only: check each package manager for updates
sysup upgrade           # Apply all updates (uses full-upgrade for apt)
sysup repair            # Fix broken packages and resolve dependency issues
sysup clean             # Clear package manager and tool caches
sysup doctor            # Check which tools are installed + versions
sysup version           # Show sysup version
sysup help              # Show built-in help
```

## Commands

| Command | Description |
|---------|-------------|
| `sysup` / `sysup status` | Check each package manager for available updates (read-only) |
| `sysup upgrade` | Apply all updates across every installed package manager |
| `sysup repair` | Fix broken packages, resolve dependencies, clean caches (with confirmation) |
| `sysup clean` | Clear package manager and tool caches to free disk space |
| `sysup doctor` | Report installed tools, versions, and key filesystem paths |
| `sysup version` | Print the sysup version |
| `sysup help` | Show the built-in help text |

## Modules

Modules are checked in the order listed below. Each module is **skipped** if its tool isn't installed.

| Module | What it does | Platform |
|--------|-------------|----------|
| `brew` | Updates Homebrew formulae. On macOS, also upgrades casks. Runs `brew cleanup --prune=30` after upgrading. | All |
| `apt` | Updates and full-upgrades system packages via `apt-get dist-upgrade`. Handles dependency changes for kernels, drivers, and distros like Pop!_OS. Requires `sudo`. Runs `autoremove` and `autoclean` after upgrading. | Linux/WSL |
| `fnm` | Checks the current Node.js version against the latest LTS. Installs and sets LTS as default on upgrade. | All |
| `uv` | Runs `uv self update` (skipped if uv is brew-managed) and `uv tool upgrade --all`. | All |
| `pipx` | Runs `pipx upgrade-all` to update all pipx-managed Python packages. | All |
| `tpm` | Checks if TPM is installed. On upgrade, runs the TPM updater (`~/.tmux/plugins/tpm/bin/update_plugins all`). | All |
| `vscode` | Counts installed VS Code extensions. On upgrade, re-installs each extension with `--force` to trigger updates. | All |
| `chezmoi` | Checks for pending dotfile changes. On upgrade, runs `chezmoi update --force` to pull and apply from the repo. | All |

### Module behavior

- **status**: Each module checks for available updates and reports them. No changes are made.
- **upgrade**: Each module applies its updates. A summary at the end shows which modules succeeded, failed, or were skipped.
- **repair**: Runs recovery steps for brew and apt. Prompts for confirmation before proceeding.

## Repair

`sysup repair` fixes broken package states without reinstalling the OS. It prompts for confirmation before running.

| Manager | Steps | What it fixes |
|---------|-------|---------------|
| `apt` | `dpkg --configure -a` → `apt --fix-broken install` → `apt clean` → `apt autoremove` | Interrupted installs, unmet dependencies, corrupted package database, orphaned packages |
| `brew` | fix insecure `~/.homebrew` trust-store permissions → `brew doctor` → `brew cleanup --prune=0` → `brew autoremove` | Stale caches, orphaned dependencies, configuration issues, silently-skipped tap-trust checks |

### When to use repair

- Software installs failing with dependency errors
- Updates stopping halfway through
- Package manager reporting broken packages
- Applications failing after a system update

## Clean

`sysup clean` clears package manager and tool caches to free disk space. It shows the size of each cache before cleaning and reports how much space was freed.

| Tool | Command | What it clears |
|------|---------|----------------|
| `uv` | `uv cache clean` | Downloaded Python packages and wheels |
| `brew` | `brew cleanup --prune=0` | Old formula versions and stale downloads |
| `pip` | `pip cache purge` | Cached pip downloads |
| `npm` | `npm cache clean --force` | Cached npm packages |
| `docker` | `docker builder prune -a -f` | Build cache only (images/containers untouched) |
| `go` | `go clean -modcache` | Downloaded Go modules |
| `claude-tmp-clean` | `claude-tmp-clean --delete` | Idle Claude Code session folders under `$CLAUDE_CODE_TMPDIR/claude-<uid>`; see [claude-tmp-clean.md](claude-tmp-clean.md) |

Each tool is skipped if not installed. A total freed summary is shown at the end.

## Doctor

`sysup doctor` reports system information, installed tools with versions, and key filesystem paths.

### Tool groups

| Group | Tools checked |
|-------|--------------|
| Package Managers | brew, apt-get, chezmoi, fnm, node, npm, uv, pipx, nix (+ pkg on Termux) |
| Development Tools | git, zsh, tmux, fzf, docker, python3, just, gh, curl, sysbak, rsnapshot, kubectl, cmake, git-lfs, devenv, direnv, opencode |
| Modern CLI Replacements | eza, bat, fd, rg, delta, btop, zoxide, jq, sensors, sar, sqlite3, yq, pandoc, ffmpeg, yt-dlp |

### Key paths

| Path | Description |
|------|-------------|
| `~/.tmux/plugins/tpm` | Tmux Plugin Manager |
| `~/.oh-my-zsh` | Oh My Zsh framework |
| `~/.config/dev/config.toml` | Dev session manager config |
| `~/.config/sysbak/config` | Backup manager config |
| `~/Projects` | Project discovery directory |

Each tool and path is shown with a green check (✓), yellow warning (⚠ installed but version unavailable), or red cross (✗ not installed).

### Homebrew Health

When `brew` is installed, `sysup doctor` also reports (read-only — `sysup repair` applies the fix):

| Check | Flags when |
|-------|-----------|
| Trust-store permissions | `~/.homebrew` is group/world-writable — brew silently refuses to write `trust.json` and skips its tap-trust check |
| Tap trust | Any formula installed from a non-core tap isn't in `~/.homebrew/trust.json` |

### Linux Daemon Health

On Linux, if `pop-upgrade` is installed (Pop!_OS), `sysup doctor` adds a **Linux Daemon Health** section showing whether the daemon is running and its current CPU usage. A daemon using >5% CPU is flagged as potentially stuck.

## Typical Workflow

```bash
sysup              # What needs updating?
sysup upgrade      # Update everything
sysup clean        # Free disk space from caches
sysup repair       # Fix broken packages
sysup doctor       # Verify all tools are present
```

## Adding a New Module (for contributors)

Each module follows the same pattern:

1. Create functions: `<name>_status()`, `<name>_upgrade()`, and optionally `<name>_repair()`
2. Gate both functions with `if ! has <tool>; then summary_skip "<name>"; return; fi`
3. Use `summary_ok`, `summary_skip`, or `summary_fail` to report results
4. Add calls to both functions in `cmd_status()` and `cmd_upgrade()`
5. Add the tool to the appropriate `tools_*` array in `cmd_doctor()` so it appears in doctor output
6. If the tool has a non-standard version flag, add a case to `get_version()`

### Version detection

The `get_version()` function handles tools with non-standard `--version` output. For most tools, it extracts just the version number. Add a new `case` entry if your tool's output format differs from `<tool> --version` printing a parseable version string.
