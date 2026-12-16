<#
.SYNOPSIS
  Create (or overwrite) a Desktop shortcut "Switch Claude account" that runs Switch-ClaudeAccount.ps1.
.DESCRIPTION
  Exit codes: 0 = shortcut written; 1 = the script to run was not found.
#>
param(
    [string]$ScriptPath = (Join-Path $PSScriptRoot 'Switch-ClaudeAccount.ps1'),
    [string]$ShortcutPath = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Switch Claude account.lnk')
)

function New-SwitchShortcut {
    # Write the .lnk and return 0, or print why not and return 1.
    param([string]$ScriptPath, [string]$ShortcutPath)

    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        Write-Host ("Script not found: '" + $ScriptPath + "'.") -ForegroundColor Red
        return 1
    }

    $scriptFullPath = (Resolve-Path -LiteralPath $ScriptPath).Path
    $shortcutFolder = Split-Path -Parent $ShortcutPath
    if (-not [string]::IsNullOrWhiteSpace($shortcutFolder) -and
        -not (Test-Path -LiteralPath $shortcutFolder -PathType Container)) {
        New-Item -ItemType Directory -Path $shortcutFolder -Force | Out-Null
    }

    $shell = $null
    try {
        $shell = New-Object -ComObject WScript.Shell
        $shortcut = $shell.CreateShortcut($ShortcutPath)
        $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        # -Refresh: each switch also brings the older copy of a shared session up to the newer one (backed up first).
        $shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $scriptFullPath + '" -Refresh'
        $shortcut.WorkingDirectory = Split-Path -Parent $scriptFullPath
        $shortcut.Description = 'Close Claude, sync and refresh sessions between accounts, reopen Claude'
        $shortcut.IconLocation = "$env:SystemRoot\System32\shell32.dll,238"
        $shortcut.Save()
    }
    finally {
        if ($null -ne $shell) {
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        }
    }

    Write-Host ('Shortcut created: ' + $ShortcutPath)
    return 0
}

# Dot-sourcing (tests) only defines the helper above; a normal run writes the shortcut.
if ($MyInvocation.InvocationName -ne '.') {
    exit (New-SwitchShortcut -ScriptPath $ScriptPath -ShortcutPath $ShortcutPath)
}
