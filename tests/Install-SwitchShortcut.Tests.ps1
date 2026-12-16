# Pester 3.4 tests for src\Install-SwitchShortcut.ps1.
# Every path used here lives under $TestDrive; the real Desktop is never written.

$script:InstallerScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\Install-SwitchShortcut.ps1'
. $script:InstallerScript

function New-FakeSwitchScript {
    # A stand-in for Switch-ClaudeAccount.ps1 whose folder name contains a space.
    param([string]$Base)
    $folder = Join-Path $Base 'fake script folder'
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $path = Join-Path $folder 'Switch-ClaudeAccount.ps1'
    Set-Content -LiteralPath $path -Value '# fake switch script' -Encoding UTF8
    return $path
}

function Get-ShortcutData {
    # Read a .lnk back through WScript.Shell, like the owner's shell would.
    param([string]$Path)
    $shell = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $shell.CreateShortcut($Path)
        return [pscustomobject]@{
            TargetPath       = $shortcut.TargetPath
            Arguments        = $shortcut.Arguments
            WorkingDirectory = $shortcut.WorkingDirectory
            Description      = $shortcut.Description
            IconLocation     = $shortcut.IconLocation
        }
    }
    finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
}

Describe 'New-SwitchShortcut' {
    It 'writes the .lnk and returns 0' {
        $fakeScript = New-FakeSwitchScript -Base $TestDrive
        $shortcutPath = Join-Path $TestDrive 'Switch Claude account.lnk'

        $result = New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath

        $result | Should Be 0
        $shortcutPath | Should Exist
    }

    It 'points at powershell.exe running the full script path in the script folder' {
        $fakeScript = New-FakeSwitchScript -Base $TestDrive
        $fullScriptPath = (Resolve-Path -LiteralPath $fakeScript).Path
        $shortcutPath = Join-Path $TestDrive 'readback.lnk'

        New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath | Out-Null
        $data = Get-ShortcutData -Path $shortcutPath

        $data.TargetPath.EndsWith('\powershell.exe', [StringComparison]::OrdinalIgnoreCase) |
            Should Be $true
        $data.Arguments.Contains('-ExecutionPolicy Bypass') | Should Be $true
        $data.Arguments.Contains('-File "' + $fullScriptPath + '"') | Should Be $true
        $data.WorkingDirectory | Should Be (Split-Path -Parent $fullScriptPath)
    }

    It 'passes -Refresh to the switch script after the script path' {
        $fakeScript = New-FakeSwitchScript -Base $TestDrive
        $fullScriptPath = (Resolve-Path -LiteralPath $fakeScript).Path
        $shortcutPath = Join-Path $TestDrive 'refresh.lnk'

        New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath | Out-Null
        $data = Get-ShortcutData -Path $shortcutPath

        $data.Arguments.EndsWith('-File "' + $fullScriptPath + '" -Refresh') | Should Be $true
    }

    It 'returns 1 and writes no .lnk when the script is missing' {
        $missingScript = Join-Path $TestDrive 'no such folder\Switch-ClaudeAccount.ps1'
        $shortcutPath = Join-Path $TestDrive 'missing script.lnk'

        $result = New-SwitchShortcut -ScriptPath $missingScript -ShortcutPath $shortcutPath

        $result | Should Be 1
        $shortcutPath | Should Not Exist
    }

    It 'overwrites an existing shortcut and still returns 0' {
        $fakeScript = New-FakeSwitchScript -Base $TestDrive
        $fullScriptPath = (Resolve-Path -LiteralPath $fakeScript).Path
        $shortcutPath = Join-Path $TestDrive 'twice.lnk'

        $first = New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath
        $second = New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath

        $first | Should Be 0
        $second | Should Be 0
        $shortcutPath | Should Exist
        $data = Get-ShortcutData -Path $shortcutPath
        $data.Arguments.Contains('-File "' + $fullScriptPath + '"') | Should Be $true
    }

    It 'creates the shortcut parent folder when it does not exist' {
        $fakeScript = New-FakeSwitchScript -Base $TestDrive
        $parent = Join-Path $TestDrive 'created by installer\deeper'
        $shortcutPath = Join-Path $parent 'Switch Claude account.lnk'

        $result = New-SwitchShortcut -ScriptPath $fakeScript -ShortcutPath $shortcutPath

        $result | Should Be 0
        $parent | Should Exist
        $shortcutPath | Should Exist
    }
}
