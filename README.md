# ClaudeMv

Move or rename a project folder without losing its Claude Code conversation history.

Claude Code keeps each project's history in `~/.claude/projects/<encoded-path>/`. If you rename or move the folder, `claude --resume` stops finding it. `Move-ClaudeProject` (aliases `claude-mv` and `Rename-ClaudeProject`) moves the folder and migrates everything that refers to it.

Requires **PowerShell 7.5+** on Windows, macOS or Linux. An end-to-end test against the real Claude Code CLI runs on all three in CI.

## Install

From the [PowerShell Gallery](https://www.powershellgallery.com/packages/ClaudeMv):

```powershell
Install-PSResource ClaudeMv        # or: Install-Module ClaudeMv
Update-PSResource ClaudeMv         # later, to update
```

Or copy the `ClaudeMv` folder into a folder on your `$env:PSModulePath`, or import it directly with `Import-Module C:\path\to\ClaudeMv`.

## Use

Close any Claude Code session running in the project, then run it from outside the project folder:

```powershell
claude-mv C:\Code\old-name C:\Code\new-name -WhatIf   # dry run: shows what would change
claude-mv C:\Code\old-name C:\Code\new-name           # do it
cd C:\Code\new-name; claude --resume
```

| Option | Effect |
|---|---|
| `-WhatIf` | Dry run. Changes nothing. |
| `-OnConflict` | What to do if Claude already has history or a `~/.claude.json` entry for the new path, for example from a folder you deleted earlier. `Ask` (default) prompts you to Abort (default), Overwrite or Merge. Pass `Abort`, `Overwrite` or `Merge` to decide up front. Overwrite replaces the existing history; Merge combines both and keeps existing files on a name clash. Either way the old project's `~/.claude.json` entry wins, and everything replaced is in the backup. |
| `-Force` | Don't ask when Claude sessions are running in *other* projects. A session inside the project being moved always blocks the move. |
| `-NoBackup` | Skip the backup. |

## What it changes

1. **Moves the folder** first. If that fails (a locked file, for example), nothing else has been changed.
2. **Rewrites the old path** wherever it appears, in each spelling Claude uses (`C:\x`, `C:\\x`, `C:/x`, `/c/x`), in:
   - the project's transcripts, subagent logs, tool results and `memory/` notes
   - `.session-aliases` files in all projects
   - `~/.claude/history.jsonl` and `~/.claude/settings.json`
   - `<project>/.claude/settings.local.json`
   - `~/.claude.json`: the per-project trust and permission entry, and `githubRepoPaths`. If an old entry already sits under the new path, it is replaced. If the project has entries under both `C:/…` and `c:/…` (this happens when a shell reports the drive letter in lower case), they become one entry, and the one with more settings is kept.

   Paths are matched whole, so `C:\Code\app` won't touch `C:\Code\app-two`.
3. **Renames the history folder** `~/.claude/projects/<encoded-old>` to `<encoded-new>`. It also renames the history folders of any sub-folders Claude was started in, such as `app\src` or Claude worktrees. If the target folder already exists, `-OnConflict` decides what happens (see above).
4. Runs `git worktree repair` if the project is a git repo.

`file-history`, `session-env`, `tasks` and `shell-snapshots` are keyed by session ID, not by path, so they need no changes. Older guides that move them, or `todos`, are out of date.

`CLAUDE_CONFIG_DIR` is honoured if you set it.

**Limits:** Claude truncates history-folder names over 200 characters and adds a hash, so the tool refuses such paths. Paths inside other projects' conversations are left alone. The destination folder itself must not exist; if it does, the move stops before changing anything.

**Symlinks (mostly macOS):** Claude records a project's real path, with symlinks resolved; for example `/tmp/x` is stored as `/private/tmp/x`. Pass the real path. If you pass a path through a symlink, the tool won't find the history. It warns "No Claude history found" and only moves the folder.

**Case:** paths are compared ignoring case on Windows and macOS, and case-sensitively on Linux, matching how each file system behaves by default.

## Restoring

Before any change, everything it touches in `~/.claude` is copied to `~/.claude/claude-mv-backups/<timestamp>/`. The layout mirrors `~/.claude`, and `.claude.json` sits at the top. To undo a move:

```powershell
$b = "$HOME\.claude\claude-mv-backups\<timestamp>"
Move-Item C:\Code\new-name C:\Code\old-name
Remove-Item "$HOME\.claude\projects\<encoded-new-name>" -Recurse   # only if it did not exist before
Copy-Item "$b\projects", "$b\history.jsonl", "$b\settings.json" "$HOME\.claude" -Recurse -Force
Copy-Item "$b\.claude.json" "$HOME\.claude.json" -Force
```

Delete old backups when you no longer need them.

## Tests

```powershell
Install-Module Pester -Scope CurrentUser   # Pester 5 or later
Invoke-Pester ./tests
```

The tests build a fake `~/.claude` in a temp folder, so your real one is never touched. They run on Windows, macOS and Linux. `.github/workflows/test.yml` runs them on all three on every push and pull request, and monthly.

### End-to-end test

`tests/e2e.ps1` uses the real Claude Code CLI. It starts a session and tells Claude a secret word, moves the project, then continues the session from the new folder and checks Claude still knows the word. It uses a throwaway `CLAUDE_CONFIG_DIR`, and the latest Haiku model by default.

```powershell
$env:CLAUDE_CODE_OAUTH_TOKEN = '...'   # from `claude setup-token`, or set ANTHROPIC_API_KEY instead
./tests/e2e.ps1
```

`.github/workflows/e2e.yml` runs it on all three OSes on pushes to `main` that change the module, monthly, and on demand. It needs a `CLAUDE_CODE_OAUTH_TOKEN` repository secret and never runs on pull requests. Print mode (`claude -p`) doesn't write `history.jsonl` or `~/.claude.json` project entries, so those parts are covered only by the Pester tests.

## Releasing

1. Bump `ModuleVersion` in `ClaudeMv/ClaudeMv.psd1` and push.
2. `gh release create v<version> --generate-notes`

`.github/workflows/publish.yml` checks the tag matches `ModuleVersion`, runs the Pester tests and publishes to the PowerShell Gallery using the `NUGETAPIKEY` repository secret.

## License

[MIT](LICENSE)
