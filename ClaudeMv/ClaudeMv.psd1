@{
    RootModule           = 'ClaudeMv.psm1'
    ModuleVersion        = '1.0.0'
    GUID                 = 'b6a1f0d2-6c39-4f2e-9d0a-3c7e5f1a8b24'
    Author               = 'graememeyer'
    Copyright            = '(c) 2026 Graeme Meyer. MIT License.'
    Description          = 'Move or rename a project folder without losing its Claude Code conversation history. Migrates history folders, transcripts, memory, history.jsonl, settings and ~/.claude.json entries, with -WhatIf, backups and safety checks. Windows, macOS and Linux.'
    PowerShellVersion    = '7.5'
    CompatiblePSEditions = @('Core')
    FunctionsToExport    = @('Move-ClaudeProject')
    AliasesToExport      = @('claude-mv', 'Rename-ClaudeProject')
    CmdletsToExport      = @()
    VariablesToExport    = @()
    PrivateData          = @{
        PSData = @{
            Tags         = @('Claude', 'ClaudeCode', 'AI', 'Rename', 'Move', 'Project', 'History', 'Windows', 'macOS', 'Linux', 'PSEdition_Core')
            ProjectUri   = 'https://github.com/graememeyer/ps-claude-mv'
            LicenseUri   = 'https://github.com/graememeyer/ps-claude-mv/blob/main/LICENSE'
            ReleaseNotes = 'https://github.com/graememeyer/ps-claude-mv/releases'
        }
    }
}
