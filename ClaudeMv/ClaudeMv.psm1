#Requires -Version 7.5
# ClaudeMv - move or rename a project folder without losing its Claude Code history.
# See README.md for what gets changed and how to restore from a backup.

# Files inside ~/.claude that are text and may contain project paths.
$script:TextExtensions = '.jsonl', '.json', '.md', '.txt', '.record', '.session-aliases'

# Windows and (default) macOS file systems ignore case; Linux does not, so App and app are different folders there.
$script:Comparison = if ($IsLinux) { [StringComparison]::Ordinal } else { [StringComparison]::OrdinalIgnoreCase }
$script:RegexOptions = if ($IsLinux) { [Text.RegularExpressions.RegexOptions]::None } else { [Text.RegularExpressions.RegexOptions]::IgnoreCase }

function Get-ClaudePaths {
    # Claude Code honours CLAUDE_CONFIG_DIR; otherwise data lives in ~/.claude and config in ~/.claude.json
    if ($env:CLAUDE_CONFIG_DIR) { $dir = $env:CLAUDE_CONFIG_DIR; $config = Join-Path $dir '.claude.json' }
    else { $dir = Join-Path $HOME '.claude'; $config = Join-Path $HOME '.claude.json' }
    [pscustomobject]@{
        Dir      = $dir
        Projects = Join-Path $dir 'projects'
        History  = Join-Path $dir 'history.jsonl'
        Settings = Join-Path $dir 'settings.json'
        Config   = $config
    }
}

function ConvertTo-ProjectKey([string]$Path) {
    # Claude names each history folder after the project path, with every non-alphanumeric char as '-'.
    # Names over 200 chars get truncated plus a hash we cannot reproduce, so refuse those.
    $key = $Path -replace '[^a-zA-Z0-9]', '-'
    if ($key.Length -gt 200) { throw "Path is too long for Claude's folder naming (over 200 chars once encoded): $Path" }
    $key
}

function ConvertTo-NormalPath([string]$Path) {
    # Same separators everywhere and no trailing separator, so paths can be compared as strings
    $sep = [IO.Path]::DirectorySeparatorChar
    ($Path -replace '[\\/]+', $sep).TrimEnd($sep)
}

function Test-PathUnder([string]$Path, [string]$Root) {
    $Path = ConvertTo-NormalPath $Path
    $Path.Equals($Root, $script:Comparison) -or $Path.StartsWith($Root + [IO.Path]::DirectorySeparatorChar, $script:Comparison)
}

function New-PathReplacer([string]$Old, [string]$New) {
    # Builds one regex that finds the old path in any of the spellings Claude writes:
    #   C:\x\old   C:\\x\\old (JSON)   C:\\\\x\\\\old (JSON in JSON)   C:/x/old   /c/x/old (Git Bash)
    # The separator is captured once and reused, so each match is rewritten in its own style.
    $oldParts = @($Old -split '[\\/]+' | Where-Object { $_ })
    $newParts = @($New -split '[\\/]+' | Where-Object { $_ })
    if ($oldParts[0] -match '^([A-Za-z]):$') {
        $letter = $Matches[1]
        $head = "(?<d>$letter`:|/$letter)(?<s>\\+|/)"
        $oldParts = $oldParts | Select-Object -Skip 1
    } else {
        # macOS/Linux path. With no drive letter to anchor it, require a start-of-path boundary so
        # /home/me/app doesn't match inside /mnt/backup/home/me/app, while still allowing a JSON escape such as \n before it.
        $head = '(?:(?<![\w./-])|(?<=\\[nrt]))(?<d>)(?<s>/)'
    }
    $drive = if ($newParts[0] -match '^[A-Za-z]:$') { $newParts[0] }
    [pscustomobject]@{
        # (?![\w.-]) stops C:\x\app matching C:\x\app-two or C:\x\app.txt, but C:\x\app\src still matches
        Pattern = $head + (($oldParts | ForEach-Object { [regex]::Escape($_) }) -join '\k<s>') + '(?![\w.-])'
        Drive   = $drive
        Rest    = @($newParts | Select-Object -Skip ([int][bool]$drive))
    }
}

function Convert-PathText([string]$Text, $Replacer, [hashtable]$KeyMap) {
    $opts = $script:RegexOptions
    $count = [regex]::Matches($Text, $Replacer.Pattern, $opts).Count
    if ($count) {
        $evaluator = {
            param($m)
            $s = $m.Groups['s'].Value
            $prefix = if (-not $Replacer.Drive) { '' }
                      elseif ($m.Groups['d'].Value.StartsWith('/')) { '/' + $Replacer.Drive.Substring(0, 1).ToLower() }
                      else { $Replacer.Drive }
            $prefix + $s + ($Replacer.Rest -join $s)
        }.GetNewClosure()
        $Text = [regex]::Replace($Text, $Replacer.Pattern, [Text.RegularExpressions.MatchEvaluator]$evaluator, $opts)
    }
    # Encoded folder names (e.g. in .session-aliases and tool-result paths), with strict boundaries
    foreach ($oldKey in $KeyMap.Keys) {
        $pattern = '(?<![A-Za-z0-9-])' + [regex]::Escape($oldKey) + '(?![A-Za-z0-9-])'
        $n = [regex]::Matches($Text, $pattern, $opts).Count
        if ($n) { $count += $n; $Text = [regex]::Replace($Text, $pattern, $KeyMap[$oldKey], $opts) }
    }
    [pscustomobject]@{ Text = $Text; Count = $count }
}

function Update-TextFile {
    # Rewrites one file in place (UTF-8, no BOM) only if something changed. -Text overrides the file's content.
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$File, $Replacer, [hashtable]$KeyMap, [string]$Text)
    if (-not $PSBoundParameters.ContainsKey('Text')) {
        if (-not (Test-Path -LiteralPath $File)) { return 0 }
        $Text = [IO.File]::ReadAllText($File)
        $force = $false
    } else { $force = $true }
    $result = Convert-PathText $Text $Replacer $KeyMap
    if (($result.Count -or $force) -and $PSCmdlet.ShouldProcess($File, "Rewrite $($result.Count) path reference(s)")) {
        [IO.File]::WriteAllText($File, $result.Text, [Text.UTF8Encoding]::new($false))
    }
    $result.Count
}

function Move-MergeDirectory {
    # Plain rename if the target is free; otherwise move file by file, keeping the target's copy on a clash.
    [CmdletBinding(SupportsShouldProcess)]
    param([string]$From, [string]$To)
    if (-not (Test-Path -LiteralPath $To)) { Move-Item -LiteralPath $From -Destination $To; return }
    foreach ($file in Get-ChildItem -LiteralPath $From -Recurse -File -Force) {
        $dest = Join-Path $To $file.FullName.Substring($From.Length)
        if (Test-Path -LiteralPath $dest) { Write-Warning "Kept existing $dest (the moved copy is in the backup)"; continue }
        if ($PSCmdlet.ShouldProcess($dest, 'Merge file')) {
            New-Item -ItemType Directory -Force -Path (Split-Path $dest) -WhatIf:$false | Out-Null
            Move-Item -LiteralPath $file.FullName -Destination $dest
        }
    }
    Remove-Item -LiteralPath $From -Recurse -Force
}

function Get-LiveSession([string]$Dir) {
    # Claude Code writes sessions/<pid>.json for every running session
    foreach ($f in Get-ChildItem (Join-Path $Dir 'sessions') -Filter *.json -File -ErrorAction Ignore) {
        try { $s = Get-Content -LiteralPath $f.FullName -Raw | ConvertFrom-Json } catch { continue }
        if ($s.pid -and (Get-Process -Id $s.pid -ErrorAction Ignore)) { $s }
    }
}

function Move-ClaudeProject {
    <#
    .SYNOPSIS
    Moves or renames a project folder and migrates its Claude Code history, settings and references.
    .DESCRIPTION
    Moves the folder, then renames ~/.claude/projects/<encoded-path> (and the folders of any
    sub-folders Claude was started in), rewrites the old path inside transcripts, memory,
    history.jsonl, settings.json and ~/.claude.json, and repairs git worktree links.
    Everything it changes in ~/.claude is copied to ~/.claude/claude-mv-backups/<timestamp> first.
    Close Claude Code sessions before running it.
    .EXAMPLE
    Move-ClaudeProject C:\Code\old-name C:\Code\new-name -WhatIf
    Shows what would change, without changing anything.
    .EXAMPLE
    claude-mv .\my-app D:\Projects\my-app
    Moves the project to another drive.
    .EXAMPLE
    Rename-ClaudeProject C:\Code\app C:\Code\app2 -OnConflict Overwrite
    Replaces history Claude still holds for an old C:\Code\app2, without asking.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Path,
        [Parameter(Mandatory, Position = 1)][string]$Destination,
        # What to do if Claude already has history or settings for the new path:
        # Ask (default), Abort, Overwrite (replace it) or Merge (combine, keeping existing files on a clash)
        [ValidateSet('Ask', 'Abort', 'Overwrite', 'Merge')][string]$OnConflict = 'Ask',
        # Skip the prompt shown when other Claude sessions are running
        [switch]$Force,
        # Do not back up the ~/.claude files before changing them
        [switch]$NoBackup
    )
    $ErrorActionPreference = 'Stop'
    $P = Get-ClaudePaths
    $old = ConvertTo-NormalPath $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Path)
    $new = ConvertTo-NormalPath $PSCmdlet.GetUnresolvedProviderPathFromPSPath($Destination)

    # --- 1. Validate -------------------------------------------------------------------------
    if (-not (Test-Path -LiteralPath $old -PathType Container)) { throw "Source folder not found: $old" }
    if (Test-Path -LiteralPath $new) { throw "Destination already exists: $new" }
    if (Test-PathUnder $new $old) { throw "Destination cannot be inside the source folder." }
    if (Test-PathUnder $PWD.ProviderPath $old) { throw "Your shell is inside $old. cd out of it first." }
    $null = ConvertTo-ProjectKey $old; $null = ConvertTo-ProjectKey $new

    # --- 2. Find the history folders to move: the project itself plus sub-folders Claude ran in --
    $config = if (Test-Path -LiteralPath $P.Config) { Get-Content -LiteralPath $P.Config -Raw | ConvertFrom-Json -AsHashtable -DateKind String }
    $candidates = [Collections.Generic.HashSet[string]]::new([StringComparer]::FromComparison($script:Comparison))
    $null = $candidates.Add($old)
    if ($config -and $config['projects']) { foreach ($k in $config.projects.Keys) { $null = $candidates.Add((ConvertTo-NormalPath $k)) } }
    if (Test-Path -LiteralPath $P.History) {
        $seen = [Collections.Generic.HashSet[string]]::new()
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($P.History), '"project":"((?:[^"\\]|\\.)*)"')) {
            if ($seen.Add($m.Groups[1].Value)) { $null = $candidates.Add((ConvertTo-NormalPath $m.Groups[1].Value.Replace('\\', '\'))) }
        }
    }
    $moves = foreach ($c in $candidates) {
        if (-not (Test-PathUnder $c $old)) { continue }
        try {
            $oldKey = ConvertTo-ProjectKey $c
            $newKey = ConvertTo-ProjectKey ($new + $c.Substring($old.Length))
        } catch { Write-Warning "Skipping history for $c : $_"; continue }
        $from = Join-Path $P.Projects $oldKey
        if (Test-Path -LiteralPath $from) {
            [pscustomobject]@{ From = $from; To = Join-Path $P.Projects $newKey; OldKey = $oldKey; NewKey = $newKey }
        }
    }
    $moves = @($moves | Sort-Object From -Unique)
    $keyMap = @{}; foreach ($m in $moves) { $keyMap[$m.OldKey] = $m.NewKey }
    if (-not $moves) { Write-Warning "No Claude history found for $old. The folder will still be moved." }

    # Is there already a Claude project at the new path (left over from a deleted or moved folder)?
    $clashes = @($moves | Where-Object { Test-Path -LiteralPath $_.To } | ForEach-Object To)
    if ($config -and $config['projects']) {
        $clashes += @($config.projects.Keys | Where-Object { Test-PathUnder $_ $new } | ForEach-Object { "~/.claude.json entry $_" })
    }
    if ($clashes) {
        Write-Warning ("Claude already has a project at $new :`n  " + ($clashes -join "`n  "))
        if ($OnConflict -eq 'Ask' -and -not $WhatIfPreference) {
            $options = [Management.Automation.Host.ChoiceDescription[]]@('&Abort', '&Overwrite', '&Merge')
            $pick = $Host.UI.PromptForChoice('Project already exists', 'Abort, overwrite the existing history, or merge both?', $options, 0)
            $OnConflict = @('Abort', 'Overwrite', 'Merge')[$pick]
        }
        if ($OnConflict -eq 'Abort') { throw "Aborted: Claude already has a project at $new. Nothing has been changed." }
    }

    # --- 3. Make sure Claude is not using these files -----------------------------------------
    $live = @(Get-LiveSession $P.Dir)
    $inUse = @($live | Where-Object { $_.cwd -and (Test-PathUnder $_.cwd $old) })
    if ($inUse) { throw "A Claude session is running in $($inUse[0].cwd) (pid $($inUse[0].pid)). Exit it first." }
    if ($live -and -not $Force -and -not $WhatIfPreference -and
        -not $PSCmdlet.ShouldContinue("$($live.Count) other Claude session(s) are running and may overwrite ~/.claude.json. Continue?", 'Claude is running')) { return }

    # --- 4. Show the plan ---------------------------------------------------------------------
    Write-Host "Move  $old`n   -> $new"
    foreach ($m in $moves) { Write-Host ("History {0} -> {1}{2}" -f $m.OldKey, $m.NewKey, ($(if (Test-Path -LiteralPath $m.To) { " (exists: $($OnConflict.ToLower()))" }))) }

    # --- 5. Back up everything in ~/.claude that may change -----------------------------------
    $aliases = @(Get-ChildItem -LiteralPath $P.Projects -Filter '.session-aliases' -Recurse -Depth 1 -File -Force -ErrorAction Ignore)
    $backup = $null
    if (-not $NoBackup -and -not $WhatIfPreference) {
        $backup = Join-Path $P.Dir "claude-mv-backups/$(Get-Date -Format yyyyMMdd-HHmmss)"
        $items = @($moves.From) + @($moves.To) + $P.History + $P.Settings + $P.Config + @($aliases.FullName)
        foreach ($item in $items | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Sort-Object -Unique) {
            $rel = if ($item.StartsWith($P.Dir, 'OrdinalIgnoreCase')) { $item.Substring($P.Dir.Length).TrimStart('\', '/') } else { Split-Path $item -Leaf }
            $dest = Join-Path $backup $rel
            New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
            Copy-Item -LiteralPath $item -Destination $dest -Recurse -Force
        }
        Write-Host "Backup  $backup"
    }

    # --- 6. Move the folder first: the step most likely to fail, and nothing else has changed yet
    $parent = Split-Path $new
    if (-not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
    try { Move-Item -LiteralPath $old -Destination $new }
    catch [IO.IOException] {
        # Windows will not move a folder that any process (shell, editor, Claude) has open or as its cwd
        throw "Could not move $old, it is in use. Close any editor, shell or Claude session in it and retry. Nothing has been changed. ($($_.Exception.Message))"
    }

    # --- 7. Migrate references ----------------------------------------------------------------
    $replacer = New-PathReplacer $old $new
    $projectDir = if (Test-Path -LiteralPath $new) { $new } else { $old }   # still $old under -WhatIf
    $rewritten = 0; $replacements = 0
    try {
        $files = @(foreach ($m in $moves) {
                Get-ChildItem -LiteralPath $m.From -Recurse -File -Force | Where-Object Extension -In $script:TextExtensions
            }) + $aliases
        $paths = @($files.FullName) + $P.History + $P.Settings + (Join-Path $projectDir '.claude/settings.local.json')
        foreach ($f in $paths | Sort-Object -Unique) {
            $n = Update-TextFile -File $f -Replacer $replacer -KeyMap $keyMap
            if ($n) { $rewritten++; $replacements += $n }
        }

        if ($config -and $config['projects']) {
            # The text rename below must not create duplicate keys. Two causes, both seen in real configs:
            # a stale entry already under the new path, and case variants (C:/x and c:/x) of the old path.
            $text = $null; $kept = [Collections.Generic.Dictionary[string, string]]::new([StringComparer]::FromComparison($script:Comparison))
            foreach ($k in @($config.projects.Keys)) {
                $newK = (Convert-PathText $k $replacer @{}).Text
                if ($newK -ceq $k) { continue }
                foreach ($stale in @($config.projects.Keys | Where-Object { $_.Equals($newK, $script:Comparison) })) {
                    Write-Warning "Replacing old ~/.claude.json entry for $stale"
                    $config.projects.Remove($stale); $text = 'dirty'
                }
                if ($kept.ContainsKey($newK)) {
                    # Keep whichever variant holds more settings
                    $other = $kept[$newK]
                    $drop = if ($config.projects[$k].Count -gt $config.projects[$other].Count) { $other } else { $k }
                    if ($drop -ceq $other) { $kept[$newK] = $k }
                    Write-Warning "Merging duplicate ~/.claude.json entry $drop"
                    $config.projects.Remove($drop); $text = 'dirty'
                } else { $kept[$newK] = $k }
            }
            if ($text) { $text = $config | ConvertTo-Json -Depth 100 }
            $n = if ($text) { Update-TextFile -File $P.Config -Replacer $replacer -KeyMap $keyMap -Text $text }
                 else { Update-TextFile -File $P.Config -Replacer $replacer -KeyMap $keyMap }
            if ($n) { $rewritten++; $replacements += $n }
        }

        foreach ($m in $moves) {
            if ($OnConflict -eq 'Overwrite' -and (Test-Path -LiteralPath $m.To)) { Remove-Item -LiteralPath $m.To -Recurse -Force }   # it is in the backup
            Move-MergeDirectory -From $m.From -To $m.To
        }

        if ((Test-Path -LiteralPath (Join-Path $new '.git')) -and (Get-Command git -ErrorAction Ignore) -and
            $PSCmdlet.ShouldProcess($new, 'git worktree repair')) {
            git -C $new worktree repair 2>&1 | Write-Verbose
        }
    } catch {
        Write-Host "Migration failed: $_" -ForegroundColor Red
        Write-Host "The folder is now at $new. To undo: Move-Item '$new' '$old'"
        if ($backup) { Write-Host "Restore ~/.claude from $backup (see README.md, 'Restoring')." }
        throw
    }

    # --- 8. Summary ---------------------------------------------------------------------------
    if ($WhatIfPreference) { Write-Host "Dry run: would update $replacements reference(s) in $rewritten file(s) and move $($moves.Count) history folder(s)." }
    else {
        Write-Host "Done: $replacements reference(s) updated in $rewritten file(s), $($moves.Count) history folder(s) moved."
        Write-Host "Resume with: cd '$new'; claude --resume"
    }
    [pscustomobject]@{ Path = $old; Destination = $new; HistoryFolders = $moves.Count; FilesRewritten = $rewritten; Replacements = $replacements; Backup = $backup }
}

Set-Alias -Name claude-mv -Value Move-ClaudeProject
Set-Alias -Name Rename-ClaudeProject -Value Move-ClaudeProject
Export-ModuleMember -Function Move-ClaudeProject -Alias claude-mv, Rename-ClaudeProject
