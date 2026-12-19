#Requires -Version 7.5
<#
End-to-end test against the real Claude Code CLI:
  1. start a session in a new project and tell Claude a secret word
  2. move the project with Move-ClaudeProject
  3. continue the session from the new location and check Claude still knows the word

Needs `claude` on PATH and CLAUDE_CODE_OAUTH_TOKEN (or ANTHROPIC_API_KEY) set.
Uses a throwaway CLAUDE_CONFIG_DIR, so your real ~/.claude is never touched.
Usage: ./tests/e2e.ps1 [-Model haiku]
#>
param([string]$Model = 'haiku')
$ErrorActionPreference = 'Stop'
Import-Module "$PSScriptRoot/../ClaudeMv/ClaudeMv.psd1" -Force

function Step([string]$Message) { Write-Host "==> $Message" -ForegroundColor Cyan }
function Assert([bool]$Condition, [string]$Message) { if (-not $Condition) { throw "FAILED: $Message" } }
function Key([string]$Path) { $Path -replace '[^a-zA-Z0-9]', '-' }
function Invoke-Claude([string]$Dir, [string[]]$Arguments) {
    Push-Location $Dir
    try {
        $out = & claude -p --model $Model @Arguments 2>&1 | Out-String
        if ($LASTEXITCODE) { throw "claude exited with $LASTEXITCODE`: $out" }
        $out.Trim()
    } finally { Pop-Location }
}

# RUNNER_TEMP is a plain path on every CI runner. The system temp folder is a symlink on macOS
# (/var -> /private/var) and can be an 8.3 short name on Windows, which would muddy the test.
$base = $env:RUNNER_TEMP ? $env:RUNNER_TEMP : [IO.Path]::GetTempPath()
$work = Join-Path $base "claude-mv-e2e-$(Get-Random)"
$old = Join-Path $work 'code' 'e2e old.app'          # space and dot exercise the folder-name encoding
$new = Join-Path $work 'moved' 'e2e-new'
$env:CLAUDE_CONFIG_DIR = Join-Path $work 'config'
$projects = Join-Path $env:CLAUDE_CONFIG_DIR 'projects'
New-Item -ItemType Directory -Force $old, $env:CLAUDE_CONFIG_DIR | Out-Null
$word = "kiwi-$(Get-Random -Minimum 1000 -Maximum 9999)"

try {
    Step "Starting a session in '$old'"
    $reply = Invoke-Claude $old @("Remember this secret word: $word. Reply with just: ok")
    Write-Host "    Claude: $reply"
    $oldHistory = Join-Path $projects (Key $old)
    $found = (Get-ChildItem $projects -Directory -ErrorAction Ignore).Name -join ', '
    Assert (Test-Path $oldHistory) "expected history folder '$(Key $old)', found: $found"
    Assert (@(Get-ChildItem $oldHistory -Filter *.jsonl).Count -eq 1) 'expected one transcript'

    Step "Moving the project to '$new'"
    Move-ClaudeProject $old $new -Force -OnConflict Abort | Out-Null
    $newHistory = Join-Path $projects (Key $new)
    Assert (-not (Test-Path $old)) 'old folder still exists'
    Assert (Test-Path $new) 'new folder missing'
    Assert (-not (Test-Path $oldHistory)) 'old history folder still exists'
    Assert (Test-Path $newHistory) 'new history folder missing'
    $transcript = Get-ChildItem $newHistory -Filter *.jsonl | Get-Content -Raw
    foreach ($spelling in $old, $old.Replace('\', '\\'), $old.Replace('\', '/')) {
        Assert (-not $transcript.Contains($spelling)) "transcript still contains the old path ($spelling)"
    }

    Step 'Continuing the session from the new location'
    $answer = Invoke-Claude $new @('--continue', 'What was the secret word? Reply with just the word.')
    Write-Host "    Claude: $answer"
    Assert ($answer -match [regex]::Escape($word)) "Claude did not recall '$word' after the move"
    Assert (@(Get-ChildItem $newHistory -Filter *.jsonl).Count -eq 1) 'continuing started a new transcript instead of resuming'
    Assert (-not (Test-Path $oldHistory)) 'Claude recreated the old history folder'

    Write-Host 'PASSED: the session survived the move.' -ForegroundColor Green
} finally {
    Remove-Item $work -Recurse -Force -ErrorAction Ignore
}
