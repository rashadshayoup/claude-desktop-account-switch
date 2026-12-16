<#
.SYNOPSIS
  Close Claude Desktop, sync the session sidebar between both accounts, reopen Claude Desktop.
.DESCRIPTION
  Exit codes: 0 = synced and reopened; 1 = stopped before syncing (a CLI is running, or Desktop
  would not close); otherwise the sync script's own non-zero exit code (Desktop is still reopened).
  -Refresh also copies the newer copy of each shared session over the older one (see the sync script).
  Never touches credentials.
#>
param(
    [int]$TimeoutSec = 20,
    [switch]$Force,
    [switch]$WhatIf,
    [switch]$NoPause,
    [switch]$Refresh,
    [string]$AppId = 'Claude_pzs8sxrjxfjjc!Claude',
    [string]$SyncScript = (Join-Path $PSScriptRoot 'Sync-ClaudeSessions.ps1')
)

# Thin wrappers: the only places that touch the system. Tests mock these.
function Get-ChromeHelperId {
    # Ids of the Claude in Chrome helper (claude.exe --chrome-native-host): not a Claude session.
    @(Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue |
        Where-Object { [string]$_.CommandLine -like '*--chrome-native-host*' } |
        ForEach-Object { [int]$_.ProcessId })
}

function Get-ClaudeProcess {
    $helperIds = @(Get-ChromeHelperId)
    @(Get-Process -Name 'claude' -ErrorAction SilentlyContinue |
        Where-Object { $helperIds -notcontains $_.Id })
}

function Close-ClaudeWindow {
    param($Process)
    [void]$Process.CloseMainWindow()
}

function Stop-ClaudeProcess {
    param($Process)
    Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue
}

function Read-ForceAnswer { Read-Host 'Claude did not close. Force-quit it? (y/N)' }

function Invoke-SyncScript {
    # Run the sync in a child Windows PowerShell so its exit code is observable; same console.
    param([string]$Path, [switch]$WhatIf, [switch]$Refresh)
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $Path)
    if ($WhatIf) { $arguments += '-WhatIf' }
    if ($Refresh) { $arguments += '-Refresh' }
    & powershell.exe @arguments | Out-Host
    return [int]$LASTEXITCODE
}

function Start-ClaudeDesktop {
    param([string]$AppId)
    Start-Process explorer.exe -ArgumentList "shell:AppsFolder\$AppId"
}

function Wait-ForExit {
    param([int]$Seconds)
    Start-Sleep -Seconds $Seconds
}

function Get-ClaudeProcessGroups {
    # Split running 'claude' processes into Desktop (the app and its Code sessions) and CLI.
    param([object[]]$Processes)
    $desktop = @()
    $cli = @()
    foreach ($process in @($Processes)) {
        if ($null -eq $process) { continue }
        $path = [string]$process.Path
        $isDesktop = ($path -like '*\WindowsApps\Claude_*') -or
            ($path -like '*\Claude-Data\*\claude-code\*')
        if ($isDesktop) {
            $desktop += $process
        }
        else {
            $cli += $process
        }
    }
    return @{ Desktop = @($desktop); Cli = @($cli) }
}

function Invoke-ClaudeSwitch {
    # Returns 0 (synced and reopened), 1 (stopped before syncing) or the sync's exit code.
    param(
        [int]$TimeoutSec,
        [switch]$Force,
        [switch]$WhatIf,
        [switch]$NoPause,
        [switch]$Refresh,
        [string]$AppId,
        [string]$SyncScript
    )

    $groups = Get-ClaudeProcessGroups -Processes @(Get-ClaudeProcess)

    # A CLI may be live work: never close, stop, sync or start while one runs.
    if (@($groups.Cli).Count -gt 0) {
        foreach ($cliProcess in @($groups.Cli)) {
            Write-Host ("Claude CLI is running: Id " + $cliProcess.Id + ', Path ' + $cliProcess.Path)
        }
        Write-Host 'Close it before switching; nothing was changed.'
        return 1
    }

    $remaining = @($groups.Desktop)
    if ($remaining.Count -gt 0) {
        foreach ($desktopProcess in $remaining) {
            Close-ClaudeWindow -Process $desktopProcess
        }

        $elapsed = 0
        while ($remaining.Count -gt 0 -and $elapsed -lt $TimeoutSec) {
            Wait-ForExit -Seconds 1
            $elapsed++
            $remaining = @((Get-ClaudeProcessGroups -Processes @(Get-ClaudeProcess)).Desktop)
        }

        if ($remaining.Count -gt 0) {
            $forceQuit = [bool]$Force
            if (-not $forceQuit) {
                $answer = Read-ForceAnswer
                if (($answer -eq 'y') -or ($answer -eq 'Y')) { $forceQuit = $true }
            }
            if (-not $forceQuit) {
                Write-Host 'Claude Desktop did not close. Nothing was synced.'
                return 1
            }
            foreach ($desktopProcess in $remaining) {
                Stop-ClaudeProcess -Process $desktopProcess
            }
            Wait-ForExit -Seconds 2
        }
    }

    $code = Invoke-SyncScript -Path $SyncScript -WhatIf:$WhatIf -Refresh:$Refresh

    # Reopen Desktop whatever the sync result: the account switch is the next manual step.
    Start-ClaudeDesktop -AppId $AppId

    if ($code -eq 0) {
        if ($WhatIf) {
            Write-Host 'Dry run done: nothing was changed.'
        }
        else {
            Write-Host 'Sessions synced. Now switch account in Claude: Settings > Log out, then sign in.'
        }
        if (-not $NoPause) {
            Write-Host 'This window closes in 8 seconds.'
            Wait-ForExit -Seconds 8
        }
    }
    else {
        Write-Host ('Sync failed with exit code ' + $code + '.') -ForegroundColor Red
        if (-not $NoPause) {
            $null = Read-Host 'Press Enter to close'
        }
    }
    return [int]$code
}

# Dot-sourcing (tests) only defines the helpers above; a normal run does the switch.
if ($MyInvocation.InvocationName -ne '.') {
    exit (Invoke-ClaudeSwitch -TimeoutSec $TimeoutSec -Force:$Force -WhatIf:$WhatIf -NoPause:$NoPause -Refresh:$Refresh -AppId $AppId -SyncScript $SyncScript)
}
