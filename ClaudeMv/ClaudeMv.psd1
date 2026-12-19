@{
    RootModule        = 'ClaudeMv.psm1'
    ModuleVersion     = '1.0.0'
    GUID              = 'b6a1f0d2-6c39-4f2e-9d0a-3c7e5f1a8b24'
    Author            = 'graememeyer'
    Description       = 'Move or rename a project folder without losing its Claude Code conversation history.'
    PowerShellVersion = '7.5'
    FunctionsToExport = @('Move-ClaudeProject')
    AliasesToExport   = @('claude-mv', 'Rename-ClaudeProject')
    CmdletsToExport   = @()
    VariablesToExport = @()
}
