# Pester 3.4 tests for src\Switch-ClaudeAccount.ps1.
# Dot-sourcing skips the entry guard; every system wrapper is mocked, so no test starts,
# stops or closes a real process.

$script:SwitchScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\Switch-ClaudeAccount.ps1'
. $script:SwitchScript

$script:DesktopPath = 'C:\Program Files\WindowsApps\Claude_1.0.0.0_x64__pzs8sxrjxfjjc\claude.exe'
$script:CodePath = 'C:\Users\u\AppData\Local\Claude-Data\claude_x\claude-code\2.1\claude.exe'
$script:CliPath = 'C:\Users\u\.local\bin\claude.exe'

function New-FakeProcess {
    param([int]$Id = 1, $Path)
    return [pscustomobject]@{ Id = $Id; Path = $Path }
}

Describe 'Get-ClaudeProcessGroups' {
    It 'treats a WindowsApps path as Desktop' {
        $groups = Get-ClaudeProcessGroups -Processes @((New-FakeProcess -Path $script:DesktopPath))

        @($groups.Desktop).Count | Should Be 1
        @($groups.Cli).Count | Should Be 0
    }

    It 'treats a Claude-Data claude-code path as Desktop' {
        $groups = Get-ClaudeProcessGroups -Processes @((New-FakeProcess -Path $script:CodePath))

        @($groups.Desktop).Count | Should Be 1
        @($groups.Cli).Count | Should Be 0
    }

    It 'treats a local claude.exe as Cli' {
        $groups = Get-ClaudeProcessGroups -Processes @((New-FakeProcess -Path $script:CliPath))

        @($groups.Desktop).Count | Should Be 0
        @($groups.Cli).Count | Should Be 1
    }

    It 'treats a null Path as Cli' {
        $fake = [pscustomobject]@{ Id = 1; Path = $null }
        $groups = Get-ClaudeProcessGroups -Processes @($fake)

        @($groups.Desktop).Count | Should Be 0
        @($groups.Cli).Count | Should Be 1
    }

    It 'returns empty arrays for empty input' {
        $groups = Get-ClaudeProcessGroups -Processes @()

        @($groups.Desktop).Count | Should Be 0
        @($groups.Cli).Count | Should Be 0
    }
}

Describe 'Get-ClaudeProcess' {
    It 'leaves out the Claude in Chrome helper' {
        Mock Get-ChromeHelperId { @(5) }
        Mock Get-Process {
            @((New-FakeProcess -Id 5 -Path $script:CliPath), (New-FakeProcess -Id 6 -Path $script:DesktopPath))
        }

        $result = @(Get-ClaudeProcess)

        $result.Count | Should Be 1
        $result[0].Id | Should Be 6
    }

    It 'keeps a real CLI when no helper runs' {
        Mock Get-ChromeHelperId { @() }
        Mock Get-Process { @((New-FakeProcess -Id 7 -Path $script:CliPath)) }

        @(Get-ClaudeProcess).Count | Should Be 1
    }
}

Describe 'Get-ChromeHelperId' {
    It 'returns only ids whose command line has --chrome-native-host' {
        Mock Get-CimInstance {
            @([pscustomobject]@{ ProcessId = 5; CommandLine = '"C:\u\claude.exe" --chrome-native-host' },
              [pscustomobject]@{ ProcessId = 7; CommandLine = '"C:\u\claude.exe"' })
        }

        $ids = @(Get-ChromeHelperId)

        $ids.Count | Should Be 1
        $ids[0] | Should Be 5
    }
}

Describe 'Invoke-ClaudeSwitch' {
    It 'stops before syncing when a CLI is running' {
        Mock Get-ClaudeProcess { [pscustomobject]@{ Id = 7; Path = 'C:\Users\u\.local\bin\claude.exe' } }
        Mock Close-ClaudeWindow {}
        Mock Stop-ClaudeProcess {}
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 1
        Assert-MockCalled Close-ClaudeWindow -Times 0 -Exactly -Scope It
        Assert-MockCalled Stop-ClaudeProcess -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-SyncScript -Times 0 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 0 -Exactly -Scope It
    }

    It 'closes Desktop gracefully, then syncs and reopens once' {
        $global:switchTestDesktopClosed = $false
        Mock Get-ClaudeProcess {
            if ($global:switchTestDesktopClosed) { return @() }
            return [pscustomobject]@{ Id = 1; Path = 'C:\Program Files\WindowsApps\Claude_1.0_x64__pzs8sxrjxfjjc\claude.exe' }
        }
        Mock Close-ClaudeWindow { $global:switchTestDesktopClosed = $true }
        Mock Stop-ClaudeProcess {}
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 0
        Assert-MockCalled Close-ClaudeWindow -Times 1 -Exactly -Scope It
        Assert-MockCalled Stop-ClaudeProcess -Times 0 -Exactly -Scope It
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }

    It 'syncs and reopens when nothing is running' {
        Mock Get-ClaudeProcess { @() }
        Mock Close-ClaudeWindow {}
        Mock Stop-ClaudeProcess {}
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 0
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }

    It 'stops without syncing when Desktop stays and the answer is n' {
        Mock Get-ClaudeProcess { [pscustomobject]@{ Id = 1; Path = 'C:\Program Files\WindowsApps\Claude_1.0_x64__pzs8sxrjxfjjc\claude.exe' } }
        Mock Close-ClaudeWindow {}
        Mock Stop-ClaudeProcess {}
        Mock Read-ForceAnswer { 'n' }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 1
        Assert-MockCalled Invoke-SyncScript -Times 0 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 0 -Exactly -Scope It
        Assert-MockCalled Stop-ClaudeProcess -Times 0 -Exactly -Scope It
    }

    It 'force-quits and syncs when Desktop stays and the answer is y' {
        Mock Get-ClaudeProcess { [pscustomobject]@{ Id = 1; Path = 'C:\Program Files\WindowsApps\Claude_1.0_x64__pzs8sxrjxfjjc\claude.exe' } }
        Mock Close-ClaudeWindow {}
        Mock Stop-ClaudeProcess {}
        Mock Read-ForceAnswer { 'y' }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 0
        Assert-MockCalled Stop-ClaudeProcess -Times 1 -Exactly -Scope It
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }

    It 'force-quits without asking when -Force is set' {
        Mock Get-ClaudeProcess { [pscustomobject]@{ Id = 1; Path = 'C:\Program Files\WindowsApps\Claude_1.0_x64__pzs8sxrjxfjjc\claude.exe' } }
        Mock Close-ClaudeWindow {}
        Mock Stop-ClaudeProcess {}
        Mock Read-ForceAnswer { 'n' }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -Force

        $code | Should Be 0
        Assert-MockCalled Read-ForceAnswer -Times 0 -Exactly -Scope It
        Assert-MockCalled Stop-ClaudeProcess -Times 1 -Exactly -Scope It
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }

    It 'still reopens Desktop and returns the sync code when the sync fails' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 2 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -NoPause

        $code | Should Be 2
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }

    It 'passes -WhatIf through to the sync script' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -WhatIf

        $code | Should Be 0
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It -ParameterFilter { $WhatIf }
    }

    It 'passes -Refresh through to the sync script' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -Refresh -NoPause

        $code | Should Be 0
        Assert-MockCalled Invoke-SyncScript -Times 1 -Exactly -Scope It -ParameterFilter { $Refresh }
    }

    It 'does not pass -Refresh when it is not given' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $null = Invoke-ClaudeSwitch -TimeoutSec 2 -NoPause

        Assert-MockCalled Invoke-SyncScript -Times 0 -Exactly -Scope It -ParameterFilter { $Refresh }
    }

    It 'waits 8 seconds on success unless -NoPause' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2

        $code | Should Be 0
        Assert-MockCalled Wait-ForExit -Times 1 -Exactly -Scope It -ParameterFilter { $Seconds -eq 8 }
    }

    It 'does not wait 8 seconds on success with -NoPause' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -NoPause

        $code | Should Be 0
        Assert-MockCalled Wait-ForExit -Times 0 -Exactly -Scope It -ParameterFilter { $Seconds -eq 8 }
    }

    It 'reports a dry run instead of a real sync with -WhatIf' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 0 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}
        Mock Write-Host {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -WhatIf -NoPause

        $code | Should Be 0
        Assert-MockCalled Write-Host -Times 0 -Exactly -Scope It -ParameterFilter { $Object -like '*Sessions synced*' }
    }

    It 'returns sync exit code 1 and still reopens Desktop' {
        Mock Get-ClaudeProcess { @() }
        Mock Invoke-SyncScript { 1 }
        Mock Start-ClaudeDesktop {}
        Mock Wait-ForExit {}

        $code = Invoke-ClaudeSwitch -TimeoutSec 2 -NoPause

        $code | Should Be 1
        Assert-MockCalled Start-ClaudeDesktop -Times 1 -Exactly -Scope It
    }
}
