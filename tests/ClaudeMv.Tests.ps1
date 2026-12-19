#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0' }
# Run with:  Invoke-Pester ./tests
# Builds a fake ~/.claude in $TestDrive (via CLAUDE_CONFIG_DIR), so the real one is never touched.
# Runs on Windows, macOS and Linux; Windows-only path spellings are only checked on Windows.

BeforeAll {
    Import-Module "$PSScriptRoot/../ClaudeMv/ClaudeMv.psd1" -Force
    function Key([string]$p) { $p -replace '[^a-zA-Z0-9]', '-' }
    function Esc([string]$p) { $p.Replace('\', '\\') }            # JSON-escaped form
    function Fwd([string]$p) { $p.Replace('\', '/') }
    function Bash([string]$p) { '/' + $p.Substring(0, 1).ToLower() + (Fwd $p.Substring(2)) }   # C:\x -> /c/x
    function Get-TestText([string]$p) { [IO.File]::ReadAllText($p) }
    function Set-TestFile([string]$p, [string]$t) { New-Item -ItemType Directory -Force (Split-Path $p) | Out-Null; [IO.File]::WriteAllText($p, $t) }
    function Should-Contain([string]$Text, [string]$Part) { $Text | Should -Match ([regex]::Escape($Part)) }
}

Describe 'Move-ClaudeProject' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid())
        $script:old = Join-Path $root 'code' 'old.app'
        $script:new = Join-Path $root 'code' 'new app'
        $script:sibling = "$old-two"
        $script:cfgDir = Join-Path $root 'claude'
        $env:CLAUDE_CONFIG_DIR = $cfgDir
        New-Item -ItemType Directory -Force (Join-Path $old 'src'), (Join-Path $old '.git') | Out-Null

        $script:proj = Join-Path $cfgDir 'projects' (Key $old)
        $sub = Join-Path $cfgDir 'projects' (Key (Join-Path $old 'src'))
        $lines = @(
            "{`"cwd`":`"$(Esc $old)`",`"sibling`":`"$(Esc $sibling)`"}"
            "{`"file`":`"$(Fwd $old)/src/a.txt`",`"raw`":`"see $(Join-Path $old 'src').`"}"
            "{`"tool`":`"$(Esc (Join-Path $proj 'x' 'tool-results' '1.txt'))`"}"
            "{`"out`":`"line1\n$(Esc $old)\n`"}"                                       # path straight after a JSON \n
        )
        if ($IsWindows) { $lines += "{`"bash`":`"$(Bash $old)/src`",`"nested`":`"$((Esc $old).Replace('\', '\\'))`"}" }
        else { $lines += "{`"nest`":`"/mnt/backup$old`"}" }                           # must not match mid-path
        Set-TestFile (Join-Path $proj 's1.jsonl') ($lines -join "`n")
        Set-TestFile (Join-Path $proj 'memory' 'MEMORY.md') "Project lives at $old"
        Set-TestFile (Join-Path $proj 'keep.zip') $old
        Set-TestFile (Join-Path $sub 's2.jsonl') "{`"cwd`":`"$(Esc (Join-Path $old 'src'))`"}"
        Set-TestFile (Join-Path $cfgDir 'projects' 'other' '.session-aliases') $proj
        Set-TestFile (Join-Path $cfgDir 'history.jsonl') "{`"project`":`"$(Esc (Join-Path $old 'src'))`"}`n{`"project`":`"$(Esc $sibling)`"}"

        $projects = [ordered]@{ (Fwd $old) = @{ hasTrustDialogAccepted = $true; allowedTools = @() }; (Fwd $new) = @{ stale = $true } }
        if ($IsWindows) { $projects['LOWERCASE'] = @{ lastCost = 1 } }   # real Windows configs hold c:/x and C:/x side by side
        $config = [ordered]@{ when = '2026-07-20T07:00:00Z'; projects = $projects; githubRepoPaths = @{ 'me/app' = @($old) } }
        $lower = (Fwd $old).Substring(0, 1).ToLower() + (Fwd $old).Substring(1)
        Set-TestFile (Join-Path $cfgDir '.claude.json') (($config | ConvertTo-Json -Depth 10) -replace 'LOWERCASE', $lower)
    }
    AfterEach { $env:CLAUDE_CONFIG_DIR = $null }

    It 'moves the folder and migrates history, transcripts and config' {
        $r = Move-ClaudeProject $old $new -Force -OnConflict Overwrite 6>$null
        Test-Path $old | Should -BeFalse
        Test-Path (Join-Path $new 'src') | Should -BeTrue
        $r.HistoryFolders | Should -Be 2
        Test-Path $proj | Should -BeFalse
        $newProj = Join-Path $cfgDir 'projects' (Key $new)
        Test-Path (Join-Path $cfgDir 'projects' (Key (Join-Path $new 'src')) 's2.jsonl') | Should -BeTrue

        $t = Get-TestText (Join-Path $newProj 's1.jsonl')
        Should-Contain $t "`"cwd`":`"$(Esc $new)`""
        Should-Contain $t "$(Fwd $new)/src/a.txt"
        Should-Contain $t "see $(Join-Path $new 'src')."
        Should-Contain $t (Esc (Join-Path $newProj 'x'))
        Should-Contain $t "line1\n$(Esc $new)\n"
        Should-Contain $t (Esc $sibling)                                    # sibling untouched
        if ($IsWindows) {
            Should-Contain $t "$(Bash $new)/src"
            Should-Contain $t (Esc $new).Replace('\', '\\')
        } else {
            Should-Contain $t "/mnt/backup$old"                             # mid-path match left alone
        }
        Get-TestText (Join-Path $newProj 'memory' 'MEMORY.md') | Should -Be "Project lives at $new"
        Get-TestText (Join-Path $newProj 'keep.zip') | Should -Be $old     # binary files skipped
        Get-TestText (Join-Path $cfgDir 'projects' 'other' '.session-aliases') | Should -Be $newProj
        Should-Contain (Get-TestText (Join-Path $cfgDir 'history.jsonl')) (Esc (Join-Path $new 'src'))

        $cfg = Get-Content (Join-Path $cfgDir '.claude.json') -Raw | ConvertFrom-Json -AsHashtable -DateKind String
        $cfg.projects.Keys | Should -Be @((Fwd $new))
        $cfg.projects[(Fwd $new)].hasTrustDialogAccepted | Should -BeTrue
        $cfg.githubRepoPaths['me/app'] | Should -Be $new
        $cfg.when | Should -Be '2026-07-20T07:00:00Z'
        Test-Path (Join-Path $r.Backup '.claude.json') | Should -BeTrue
        Test-Path (Join-Path $r.Backup 'projects' (Key $old) 's1.jsonl') | Should -BeTrue
    }

    It 'changes nothing with -WhatIf' {
        $before = Get-ChildItem $root -Recurse -File | ForEach-Object { "$($_.FullName)|$(Get-TestText $_.FullName)" }
        Move-ClaudeProject $old $new -WhatIf 6>$null
        Get-ChildItem $root -Recurse -File | ForEach-Object { "$($_.FullName)|$(Get-TestText $_.FullName)" } | Should -Be $before
    }

    It 'merges into an existing history folder and keeps the existing file on a clash' {
        $target = Join-Path $cfgDir 'projects' (Key $new)
        Set-TestFile (Join-Path $target 'memory' 'MEMORY.md') 'existing'
        Move-ClaudeProject $old $new -Force -OnConflict Merge -WarningAction SilentlyContinue 6>$null
        Get-TestText (Join-Path $target 'memory' 'MEMORY.md') | Should -Be 'existing'
        Test-Path (Join-Path $target 's1.jsonl') | Should -BeTrue
        Test-Path $proj | Should -BeFalse
    }

    It 'aborts without changes when Claude already has a project at the new path' {
        { Move-ClaudeProject $old $new -Force -OnConflict Abort -WarningAction SilentlyContinue 6>$null } | Should -Throw '*Aborted*'
        Test-Path $old | Should -BeTrue
        Test-Path (Join-Path $proj 's1.jsonl') | Should -BeTrue
    }

    It 'overwrites an existing history folder when asked to' {
        $target = Join-Path $cfgDir 'projects' (Key $new)
        Set-TestFile (Join-Path $target 'memory' 'MEMORY.md') 'existing'
        Set-TestFile (Join-Path $target 'leftover.jsonl') '{}'
        Move-ClaudeProject $old $new -Force -OnConflict Overwrite -WarningAction SilentlyContinue 6>$null
        Get-TestText (Join-Path $target 'memory' 'MEMORY.md') | Should -Be "Project lives at $new"
        Test-Path (Join-Path $target 'leftover.jsonl') | Should -BeFalse
    }

    It 'refuses while a Claude session runs in the project' {
        Set-TestFile (Join-Path $cfgDir 'sessions' "$PID.json") (@{ pid = $PID; cwd = (Join-Path $old 'src') } | ConvertTo-Json)
        { Move-ClaudeProject $old $new -Force -OnConflict Merge 6>$null } | Should -Throw '*session is running*'
        Test-Path $old | Should -BeTrue
    }

    It 'refuses when the destination exists' {
        New-Item -ItemType Directory $new | Out-Null
        { Move-ClaudeProject $old $new } | Should -Throw '*already exists*'
        Test-Path (Join-Path $proj 's1.jsonl') | Should -BeTrue
    }
}

Describe 'ConvertTo-ProjectKey' {
    It 'encodes every non-alphanumeric character as a dash' {
        InModuleScope ClaudeMv { ConvertTo-ProjectKey 'C:\My Code\a_b.c' } | Should -Be 'C--My-Code-a-b-c'
        InModuleScope ClaudeMv { ConvertTo-ProjectKey '/Users/me/my.app' } | Should -Be '-Users-me-my-app'
    }
    It 'refuses names Claude would truncate' {
        { InModuleScope ClaudeMv { ConvertTo-ProjectKey ('C:\' + 'a' * 200) } } | Should -Throw '*too long*'
    }
}

Describe 'Path rewriting' {
    It 'handles a drive change in every Windows spelling' -Skip:$IsLinux {
        InModuleScope ClaudeMv {
            $r = New-PathReplacer 'C:\Code\Old App' 'D:\Work\new'
            (Convert-PathText 'C:\\Code\\Old App\\x | c:/code/old app | /c/Code/Old App/y | C:\Code\Old App2' $r @{}).Text
        } | Should -Be 'D:\\Work\\new\\x | D:/Work/new | /d/Work/new/y | C:\Code\Old App2'
    }
    It 'matches macOS/Linux paths only where a path starts' {
        InModuleScope ClaudeMv {
            $r = New-PathReplacer '/home/me/app' '/srv/new'
            (Convert-PathText '"/home/me/app/x" | /mnt/backup/home/me/app | line\n/home/me/app | /home/me/app-two' $r @{}).Text
        } | Should -Be '"/srv/new/x" | /mnt/backup/home/me/app | line\n/srv/new | /home/me/app-two'
    }
    It 'is case-sensitive on Linux' -Skip:(-not $IsLinux) {
        InModuleScope ClaudeMv {
            $r = New-PathReplacer '/home/me/app' '/srv/new'
            (Convert-PathText '/home/me/App /home/me/app' $r @{}).Text
        } | Should -Be '/home/me/App /srv/new'
    }
}
