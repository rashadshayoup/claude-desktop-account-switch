# Pester 3.4 tests for src\Sync-ClaudeSessions.ps1.
# The entry script runs as a child process so its exit codes are observable.

$script:EntryScript = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\Sync-ClaudeSessions.ps1'

function New-EntryRoot {
    param([string]$Base)
    $root = Join-Path $Base ('entry-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    return $root
}

function New-EntryAccountFolder {
    param([string]$Root, [string]$Account)
    $path = Join-Path $Root $Account
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function New-EntryFile {
    param([string]$Dir, [string]$Name, [string]$Content = '{}')
    $path = Join-Path $Dir $Name
    $parent = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $parent -PathType Container)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [IO.File]::WriteAllText($path, $Content, $utf8NoBom)
    return $path
}

function Get-EntrySnapshot {
    param([string]$Dir)
    $lines = New-Object System.Collections.ArrayList
    $files = @(Get-ChildItem -LiteralPath $Dir -Recurse -File | Sort-Object FullName)
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($Dir.Length).TrimStart([char]'\')
        $hash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        [void]$lines.Add($relative + '=' + $hash)
    }
    return ($lines -join "`n")
}

function Invoke-EntryScript {
    # Runs the entry script in a child Windows PowerShell so `exit` is observable.
    param(
        [string]$SessionsRoot,
        [switch]$WhatIf,
        [switch]$Refresh,
        [switch]$NoAccounts,
        [switch]$NoPrompt,
        [string]$ChoiceFile = '',
        [string]$AccountA = 'a\org',
        [string]$AccountB = 'b\org',
        [string]$GuardProcessName = 'no-such-process-zz9'
    )
    $arguments = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $script:EntryScript,
        '-SessionsRoot', $SessionsRoot
    )
    if (-not $NoAccounts) {
        if (-not [string]::IsNullOrWhiteSpace($AccountA)) { $arguments += @('-AccountA', $AccountA) }
        if (-not [string]::IsNullOrWhiteSpace($AccountB)) { $arguments += @('-AccountB', $AccountB) }
    }
    $arguments += @('-GuardProcessName', $GuardProcessName)
    if ($WhatIf) { $arguments += '-WhatIf' }
    if ($Refresh) { $arguments += '-Refresh' }
    if ($NoPrompt) { $arguments += '-NoPrompt' }
    if (-not [string]::IsNullOrWhiteSpace($ChoiceFile)) {
        $arguments += @('-ChoiceFile', $ChoiceFile)
    }
    $childOutput = & powershell @arguments 2>&1
    return [pscustomobject]@{
        ExitCode = $LASTEXITCODE
        Output   = (@($childOutput) -join "`n")
    }
}

Describe 'Sync-ClaudeSessions guard' {
    It 'refuses to run while the guarded process is running and changes nothing' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"title":"Alpha"}' | Out-Null
        $snapshotA = Get-EntrySnapshot -Dir $dirA
        $snapshotB = Get-EntrySnapshot -Dir $dirB
        $runningName = (Get-Process -Id $PID).ProcessName

        $result = Invoke-EntryScript -SessionsRoot $root -GuardProcessName $runningName

        $result.ExitCode | Should Be 1
        ($result.Output -match 'Quit') | Should Be $true
        (Get-EntrySnapshot -Dir $dirA) | Should Be $snapshotA
        (Get-EntrySnapshot -Dir $dirB) | Should Be $snapshotB
        (Join-Path $dirB 'local_aaaa.json') | Should Not Exist
    }

    It 'still refuses to run under -WhatIf' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"title":"Alpha"}' | Out-Null
        $runningName = (Get-Process -Id $PID).ProcessName

        $result = Invoke-EntryScript -SessionsRoot $root -WhatIf -GuardProcessName $runningName

        $result.ExitCode | Should Be 1
        ($result.Output -match 'Quit') | Should Be $true
        (Join-Path $dirB 'local_aaaa.json') | Should Not Exist
    }
}

Describe 'Sync-ClaudeSessions preconditions' {
    It 'exits 1 and names the missing account folder' {
        $root = New-EntryRoot -Base $TestDrive
        New-EntryAccountFolder -Root $root -Account 'a\org' | Out-Null
        $missing = Join-Path $root 'b\org'

        $result = Invoke-EntryScript -SessionsRoot $root

        $result.ExitCode | Should Be 1
        ($result.Output.Contains($missing)) | Should Be $true
    }
}

Describe 'Sync-ClaudeSessions -WhatIf' {
    It 'exits 0, prints the plan and changes nothing on disk' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"title":"Alpha title"}' |
            Out-Null
        New-EntryFile -Dir $dirB -Name 'local_bbbb.json' -Content '{"title":"Beta title"}' |
            Out-Null
        New-EntryFile -Dir $dirA -Name 'archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}' | Out-Null
        $snapshotA = Get-EntrySnapshot -Dir $dirA
        $snapshotB = Get-EntrySnapshot -Dir $dirB

        $result = Invoke-EntryScript -SessionsRoot $root -WhatIf

        $result.ExitCode | Should Be 0
        ($result.Output -match 'Dry run') | Should Be $true
        ($result.Output -match 'Account A -> B') | Should Be $true
        ($result.Output -match 'Account B -> A') | Should Be $true
        ($result.Output -match 'Alpha title') | Should Be $true
        ($result.Output -match 'Beta title') | Should Be $true
        ($result.Output -match 'Archived IDs added A -> B: 1') | Should Be $true
        (Get-EntrySnapshot -Dir $dirA) | Should Be $snapshotA
        (Get-EntrySnapshot -Dir $dirB) | Should Be $snapshotB
        (Join-Path $dirB 'local_aaaa.json') | Should Not Exist
        (Join-Path $dirB 'archived-sessions.idx') | Should Not Exist
        (Join-Path $dirA 'local_bbbb.json') | Should Not Exist
    }
}

Describe 'Sync-ClaudeSessions real run' {
    It 'copies both directions, lists titles and leaves both folders with the union' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"title":"Alpha title"}' |
            Out-Null
        New-EntryFile -Dir $dirB -Name 'local_bbbb.json' -Content '{"title":"Beta title"}' |
            Out-Null
        New-EntryFile -Dir $dirA -Name 'local_shared.json' -Content '{"title":"Shared A"}' |
            Out-Null
        New-EntryFile -Dir $dirB -Name 'local_shared.json' -Content '{"title":"Shared B"}' |
            Out-Null
        New-EntryFile -Dir $dirA -Name 'deleted_zzzz' -Content '2026-01-01T00:00:00Z' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root

        $result.ExitCode | Should Be 0
        ($result.Output -match '\[session\] local_aaaa\.json') | Should Be $true
        ($result.Output -match '\[session\] local_bbbb\.json') | Should Be $true
        ($result.Output -match '\[deleted\] deleted_zzzz') | Should Be $true
        ($result.Output -match 'Alpha title') | Should Be $true
        ($result.Output -match 'Beta title') | Should Be $true
        ($result.Output -match 'Done\. Start Claude Desktop again\.') | Should Be $true
        (Join-Path $dirB 'local_aaaa.json') | Should Exist
        (Join-Path $dirA 'local_bbbb.json') | Should Exist
        (Join-Path $dirB 'deleted_zzzz') | Should Exist
        ((Get-Content -Raw -LiteralPath (Join-Path $dirA 'local_shared.json')) |
                ConvertFrom-Json).title | Should Be 'Shared A'
        ((Get-Content -Raw -LiteralPath (Join-Path $dirB 'local_shared.json')) |
                ConvertFrom-Json).title | Should Be 'Shared B'
        $namesA = @(Get-ChildItem -LiteralPath $dirA -Filter 'local_*.json' |
                ForEach-Object { $_.Name } | Sort-Object)
        $namesB = @(Get-ChildItem -LiteralPath $dirB -Filter 'local_*.json' |
                ForEach-Object { $_.Name } | Sort-Object)
        ($namesA -join ',') | Should Be 'local_aaaa.json,local_bbbb.json,local_shared.json'
        ($namesB -join ',') | Should Be 'local_aaaa.json,local_bbbb.json,local_shared.json'
    }

    It 'still copies a session whose JSON cannot be parsed, without a title' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_broken.json' -Content 'not json' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root

        $result.ExitCode | Should Be 0
        ($result.Output -match '\[session\] local_broken\.json') | Should Be $true
        (Join-Path $dirB 'local_broken.json') | Should Exist
    }
}

Describe 'Sync-ClaudeSessions refresh' {
    It 'refreshes the older copy when -Refresh is set and backs it up' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_shared.json' `
            -Content '{"title":"Old","completedTurns":2}' | Out-Null
        New-EntryFile -Dir $dirB -Name 'local_shared.json' `
            -Content '{"title":"New","completedTurns":7}' | Out-Null
        New-EntryFile -Dir $dirA -Name 'archived-sessions.idx' `
            -Content '{"archived":[]}' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -Refresh

        $result.ExitCode | Should Be 0
        ($result.Output -match 'Refreshed local_shared\.json: 2 -> 7 turns') | Should Be $true
        ((Get-Content -Raw -LiteralPath (Join-Path $dirA 'local_shared.json')) |
                ConvertFrom-Json).title | Should Be 'New'
        $backups = @(Get-ChildItem -LiteralPath $dirA -File `
                -Filter 'local_shared.json.bak-*')
        $backups.Count | Should Be 1
        ((Get-Content -Raw -LiteralPath $backups[0].FullName) |
                ConvertFrom-Json).title | Should Be 'Old'
        (Join-Path $dirA 'archived-sessions.idx') | Should Exist
    }

    It 'prints Would refresh and changes nothing with -Refresh -WhatIf' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_shared.json' `
            -Content '{"title":"Old","completedTurns":2}' | Out-Null
        New-EntryFile -Dir $dirB -Name 'local_shared.json' `
            -Content '{"title":"New","completedTurns":7}' | Out-Null
        $snapshotA = Get-EntrySnapshot -Dir $dirA
        $snapshotB = Get-EntrySnapshot -Dir $dirB

        $result = Invoke-EntryScript -SessionsRoot $root -Refresh -WhatIf

        $result.ExitCode | Should Be 0
        ($result.Output -match 'Would refresh local_shared\.json: 2 -> 7 turns') |
            Should Be $true
        (Get-EntrySnapshot -Dir $dirA) | Should Be $snapshotA
        (Get-EntrySnapshot -Dir $dirB) | Should Be $snapshotB
    }

    It 'reports no refreshes when turns are equal or -Refresh is not given' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_same.json' `
            -Content '{"title":"Same A","completedTurns":4}' | Out-Null
        New-EntryFile -Dir $dirB -Name 'local_same.json' `
            -Content '{"title":"Same B","completedTurns":4}' | Out-Null

        $plain = Invoke-EntryScript -SessionsRoot $root

        $plain.ExitCode | Should Be 0
        ($plain.Output -match 'No sessions needed a refresh\.') | Should Be $false

        $withRefresh = Invoke-EntryScript -SessionsRoot $root -Refresh

        $withRefresh.ExitCode | Should Be 0
        ($withRefresh.Output -match 'No sessions needed a refresh\.') | Should Be $true
        ((Get-Content -Raw -LiteralPath (Join-Path $dirA 'local_same.json')) |
                ConvertFrom-Json).title | Should Be 'Same A'
    }
}

Describe 'Sync-ClaudeSessions dot-sourcing' {
    It 'defines Test-ClaudeRunning without running the sync' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"title":"Alpha"}' |
            Out-Null
        $snapshotA = Get-EntrySnapshot -Dir $dirA
        $snapshotB = Get-EntrySnapshot -Dir $dirB

        . $script:EntryScript -SessionsRoot $root -AccountA 'a\org' -AccountB 'b\org' `
            -GuardProcessName 'no-such-process-zz9'

        (Get-Command Test-ClaudeRunning -ErrorAction SilentlyContinue) | Should Not BeNullOrEmpty
        (Test-ClaudeRunning -Name 'no-such-process-zz9') | Should Be $false
        (Get-EntrySnapshot -Dir $dirA) | Should Be $snapshotA
        (Get-EntrySnapshot -Dir $dirB) | Should Be $snapshotB
        (Join-Path $dirB 'local_aaaa.json') | Should Not Exist
    }

    It 'Test-ClaudeRunning ignores the Claude in Chrome helper but not a real process' {
        $root = New-EntryRoot -Base $TestDrive
        New-EntryAccountFolder -Root $root -Account 'a\org' | Out-Null
        New-EntryAccountFolder -Root $root -Account 'b\org' | Out-Null
        . $script:EntryScript -SessionsRoot $root -AccountA 'a\org' -AccountB 'b\org' `
            -GuardProcessName 'no-such-process-zz9'
        Mock Get-CimInstance {
            @([pscustomobject]@{ ProcessId = 5; CommandLine = 'claude.exe --chrome-native-host' })
        }
        Mock Get-Process { @([pscustomobject]@{ Id = 5 }) }

        (Test-ClaudeRunning -Name 'claude') | Should Be $false

        Mock Get-Process { @([pscustomobject]@{ Id = 5 }, [pscustomobject]@{ Id = 9 }) }

        (Test-ClaudeRunning -Name 'claude') | Should Be $true
    }
}

Describe 'Find-AccountFolders' {
    It 'picks, for each account, the org folder that has sessions' {
        . $script:EntryScript
        $root = New-EntryRoot -Base $TestDrive
        $acc1x = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        New-EntryAccountFolder -Root $root -Account 'acc1\orgY' | Out-Null
        $acc2y = New-EntryAccountFolder -Root $root -Account 'acc2\orgY'
        New-EntryAccountFolder -Root $root -Account 'acc2\orgX' | Out-Null
        for ($i = 1; $i -le 35; $i++) {
            New-EntryFile -Dir $acc1x -Name ('local_{0:D2}.json' -f $i) | Out-Null
        }
        for ($i = 1; $i -le 39; $i++) {
            New-EntryFile -Dir $acc2y -Name ('local_{0:D2}.json' -f $i) | Out-Null
        }

        $found = @(Find-AccountFolders -SessionsRoot $root)

        $found.Count | Should Be 2
        $found[0].Relative | Should Be 'acc1\orgX'
        $found[0].Sessions | Should Be 35
        $found[1].Relative | Should Be 'acc2\orgY'
        $found[1].Sessions | Should Be 39
    }

    It 'skips an account whose org folders have no sessions' {
        . $script:EntryScript
        $root = New-EntryRoot -Base $TestDrive
        $acc1x = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        New-EntryAccountFolder -Root $root -Account 'acc3\orgZ' | Out-Null
        New-EntryFile -Dir $acc1x -Name 'local_a1.json' | Out-Null

        $found = @(Find-AccountFolders -SessionsRoot $root)

        $found.Count | Should Be 1
        $found[0].Relative | Should Be 'acc1\orgX'
        $found[0].Sessions | Should Be 1
    }

    It 'returns an empty array for a missing root' {
        . $script:EntryScript

        @(Find-AccountFolders -SessionsRoot (Join-Path $TestDrive 'no-such-root')).Count |
            Should Be 0
    }
}

Describe 'Resolve-SessionsRoot' {
    It 'returns a given path unchanged' {
        . $script:EntryScript
        $given = Join-Path $TestDrive 'not-checked-here'

        (Resolve-SessionsRoot -Path $given) | Should Be $given
    }

    It 'finds the claude_* sessions folder under LocalAppData' {
        . $script:EntryScript
        $local = Join-Path $TestDrive ('local-' + [guid]::NewGuid().ToString('N'))
        $expected = Join-Path $local 'Claude-Data\claude_abc\claude-code-sessions'
        New-Item -ItemType Directory -Path $expected -Force | Out-Null

        (Resolve-SessionsRoot -LocalAppData $local) | Should Be $expected
    }

    It 'returns empty when there is no data folder' {
        . $script:EntryScript
        $local = Join-Path $TestDrive ('local-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $local -Force | Out-Null

        (Resolve-SessionsRoot -LocalAppData $local) | Should Be ''
    }
}

Describe 'Sync-ClaudeSessions auto-detect' {
    It 'detects two accounts and prints both' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $dirB = New-EntryAccountFolder -Root $root -Account 'acc2\orgY'
        New-EntryFile -Dir $dirA -Name 'local_a1.json' -Content '{"title":"Alpha"}' | Out-Null
        New-EntryFile -Dir $dirB -Name 'local_b1.json' -Content '{"title":"Beta"}' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -WhatIf

        $result.ExitCode | Should Be 0
        ($result.Output.Contains('Account A:')) | Should Be $true
        ($result.Output.Contains('Account B:')) | Should Be $true
        ($result.Output -match 'Dry run') | Should Be $true
    }

    It 'prints recent session titles for each detected account' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $dirB = New-EntryAccountFolder -Root $root -Account 'acc2\orgY'
        New-EntryFile -Dir $dirA -Name 'local_same.json' -Content '{"title":"Alpha recognisable"}' |
            Out-Null
        New-EntryFile -Dir $dirB -Name 'local_same.json' -Content '{"title":"Beta recognisable"}' |
            Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -WhatIf

        $result.ExitCode | Should Be 0
        ($result.Output.Contains('Alpha recognisable')) | Should Be $true
        ($result.Output.Contains('Beta recognisable')) | Should Be $true
    }

    It 'uses a saved choice for three accounts without prompting' {
        $root = New-EntryRoot -Base $TestDrive
        $dir1 = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $dir2 = New-EntryAccountFolder -Root $root -Account 'acc2\orgY'
        $dir3 = New-EntryAccountFolder -Root $root -Account 'acc3\orgZ'
        New-EntryFile -Dir $dir1 -Name 'local_1.json' | Out-Null
        New-EntryFile -Dir $dir2 -Name 'local_2.json' | Out-Null
        New-EntryFile -Dir $dir3 -Name 'local_3.json' | Out-Null
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        New-EntryFile -Dir $TestDrive -Name (Split-Path -Leaf $choiceFile) `
            -Content ("acc1\orgX`nacc2\orgY`n") | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -NoPrompt -WhatIf `
            -ChoiceFile $choiceFile

        $result.ExitCode | Should Be 0
        ($result.Output.Contains('saved choice')) | Should Be $true
    }

    It 'exits 1 when only one account has sessions' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        New-EntryAccountFolder -Root $root -Account 'acc2\orgY' | Out-Null
        New-EntryFile -Dir $dirA -Name 'local_a1.json' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -WhatIf

        $result.ExitCode | Should Be 1
        ($result.Output.Contains('need 2')) | Should Be $true
    }

    It 'lists three accounts and asks for -AccountA and -AccountB' {
        $root = New-EntryRoot -Base $TestDrive
        $dir1 = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $dir2 = New-EntryAccountFolder -Root $root -Account 'acc2\orgY'
        $dir3 = New-EntryAccountFolder -Root $root -Account 'acc3\orgZ'
        New-EntryFile -Dir $dir1 -Name 'local_1.json' | Out-Null
        New-EntryFile -Dir $dir2 -Name 'local_2.json' | Out-Null
        New-EntryFile -Dir $dir3 -Name 'local_3.json' | Out-Null
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -NoPrompt -WhatIf `
            -ChoiceFile $choiceFile

        $result.ExitCode | Should Be 1
        ($result.Output.Contains('acc1\orgX')) | Should Be $true
        ($result.Output.Contains('acc2\orgY')) | Should Be $true
        ($result.Output.Contains('acc3\orgZ')) | Should Be $true
        ($result.Output.Contains('-AccountA')) | Should Be $true
        ($result.Output.Contains('-NoPrompt')) | Should Be $true
    }

    It 'exits 1 when only -AccountA is given' {
        $root = New-EntryRoot -Base $TestDrive
        $dirA = New-EntryAccountFolder -Root $root -Account 'a\org'
        $dirB = New-EntryAccountFolder -Root $root -Account 'b\org'
        New-EntryFile -Dir $dirA -Name 'local_aaaa.json' | Out-Null
        New-EntryFile -Dir $dirB -Name 'local_bbbb.json' | Out-Null

        $result = Invoke-EntryScript -SessionsRoot $root -AccountA 'a\org' -AccountB '' -WhatIf

        $result.ExitCode | Should Be 1
        ($result.Output.Contains('or neither')) | Should Be $true
    }
}

function New-PickerEntry {
    param([string]$Relative, [int]$Sessions = 1, [datetime]$LastWrite = (Get-Date))
    return [pscustomobject]@{
        Relative  = $Relative
        Sessions  = $Sessions
        LastWrite = $LastWrite
    }
}

Describe 'Get-RecentSessionTitles' {
    It 'returns the newest titles first, limited to Count, skipping files without a title' {
        . $script:EntryScript
        $root = New-EntryRoot -Base $TestDrive
        $dir = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $now = Get-Date
        New-EntryFile -Dir $dir -Name 'local_old.json' -Content '{"title":"Old"}' | Out-Null
        New-EntryFile -Dir $dir -Name 'local_mid.json' -Content '{"title":"Mid"}' | Out-Null
        New-EntryFile -Dir $dir -Name 'local_new.json' -Content '{"title":"New"}' | Out-Null
        New-EntryFile -Dir $dir -Name 'local_blank.json' -Content '{}' | Out-Null
        (Get-Item -LiteralPath (Join-Path $dir 'local_old.json')).LastWriteTime = $now.AddHours(-3)
        (Get-Item -LiteralPath (Join-Path $dir 'local_mid.json')).LastWriteTime = $now.AddHours(-2)
        (Get-Item -LiteralPath (Join-Path $dir 'local_new.json')).LastWriteTime = $now.AddHours(-1)
        (Get-Item -LiteralPath (Join-Path $dir 'local_blank.json')).LastWriteTime = $now

        $titles = @(Get-RecentSessionTitles -Dir $dir -Count 2)

        ($titles -join ',') | Should Be 'New,Mid'
    }

    It 'returns an empty array for a missing folder' {
        . $script:EntryScript

        @(Get-RecentSessionTitles -Dir (Join-Path $TestDrive 'no-such-dir') -Count 3).Count |
            Should Be 0
    }
}

Describe 'Write-AccountSummary' {
    It 'cuts a long title to 70 characters ending in ...' {
        . $script:EntryScript
        $root = New-EntryRoot -Base $TestDrive
        $dir = New-EntryAccountFolder -Root $root -Account 'acc1\orgX'
        $long = 'X' * 80
        New-EntryFile -Dir $dir -Name 'local_1.json' `
            -Content ('{"title":"' + $long + '"}') | Out-Null
        $entry = New-PickerEntry -Relative 'acc1\orgX'

        $output = @(Write-AccountSummary -Label 'Account A:' -Entry $entry -SessionsRoot $root 6>&1)
        $text = ($output | ForEach-Object { $_.ToString() }) -join "`n"

        ($text.Contains(('X' * 67) + '...')) | Should Be $true
        ($text.Contains('X' * 68)) | Should Be $false
    }
}

Describe 'Read-SavedChoice' {
    It 'returns the first two non-empty trimmed lines' {
        . $script:EntryScript
        $path = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -LiteralPath $path -Value @('  acc1\orgX  ', '', 'acc2\orgY', 'extra')

        $saved = @(Read-SavedChoice -Path $path)

        $saved.Count | Should Be 2
        $saved[0] | Should Be 'acc1\orgX'
        $saved[1] | Should Be 'acc2\orgY'
    }

    It 'returns $null for one line and for a missing file' {
        . $script:EntryScript
        $oneLine = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -LiteralPath $oneLine -Value @('acc1\orgX')
        $missing = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')

        ($null -eq (Read-SavedChoice -Path $oneLine)) | Should Be $true
        ($null -eq (Read-SavedChoice -Path $missing)) | Should Be $true
    }
}

Describe 'Select-AccountPair' {
    # One mock for the whole Describe, in the same scope as the dot-sourced helpers. Re-mocking
    # inside every It can leave the real wrapper in front of the mock, and a real Read-Host
    # would block the headless test run.
    . $script:EntryScript
    Mock Read-AccountChoice { return $global:pickAnswers.Dequeue() }
    # Safety net: if the wrapper were ever reached for real, Read-Host must not block the run.
    Mock Read-Host { return '' }

    It 'returns the picked pair and saves it on valid input 1 3' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('1 3')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile

        @($pair).Count | Should Be 2
        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc3\orgZ'
        $lines = @(Get-Content -LiteralPath $choiceFile)
        $lines.Count | Should Be 2
        $lines[0] | Should Be 'acc1\orgX'
        $lines[1] | Should Be 'acc3\orgZ'
        Assert-MockCalled Read-AccountChoice -Times 1 -Scope It
    }

    It 'asks again after duplicate numbers and accepts 1,2' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('2,2')
        $global:pickAnswers.Enqueue('1,2')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile

        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc2\orgY'
        Assert-MockCalled Read-AccountChoice -Times 2 -Scope It
    }

    It 'returns $null after three bad inputs and saves nothing' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('0 1')
        $global:pickAnswers.Enqueue('1')
        $global:pickAnswers.Enqueue('9 10')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile

        ($null -eq $pair) | Should Be $true
        (Test-Path -LiteralPath $choiceFile) | Should Be $false
        Assert-MockCalled Read-AccountChoice -Times 3 -Scope It
    }

    It 'uses a valid saved file without calling Read-AccountChoice' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -LiteralPath $choiceFile -Value @('acc1\orgX', 'acc2\orgY')
        $global:pickAnswers = New-Object System.Collections.Queue

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile

        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc2\orgY'
        Assert-MockCalled Read-AccountChoice -Times 0 -Scope It
    }

    It 'asks when the saved file names a missing account' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -LiteralPath $choiceFile -Value @('acc1\orgX', 'accX\orgZ')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('1 3')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile

        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc3\orgZ'
        Assert-MockCalled Read-AccountChoice -Times 1 -Scope It
    }

    It 'asks again with -Reselect even when a valid saved file exists' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        Set-Content -LiteralPath $choiceFile -Value @('acc1\orgX', 'acc2\orgY')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('1 3')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile `
            -Reselect

        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc3\orgZ'
        Assert-MockCalled Read-AccountChoice -Times 1 -Scope It
    }

    It 'returns $null with -NoPrompt and no saved file, without asking' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        $global:pickAnswers = New-Object System.Collections.Queue

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile `
            -NoPrompt

        ($null -eq $pair) | Should Be $true
        (Test-Path -LiteralPath $choiceFile) | Should Be $false
        Assert-MockCalled Read-AccountChoice -Times 0 -Scope It
    }

    It 'returns the pair with -WhatIf but does not write the file' {
        $root = New-EntryRoot -Base $TestDrive
        $entries = @(
            (New-PickerEntry -Relative 'acc1\orgX'),
            (New-PickerEntry -Relative 'acc2\orgY'),
            (New-PickerEntry -Relative 'acc3\orgZ')
        )
        $choiceFile = Join-Path $TestDrive ('choice-' + [guid]::NewGuid().ToString('N') + '.txt')
        $global:pickAnswers = New-Object System.Collections.Queue
        $global:pickAnswers.Enqueue('1 3')

        $pair = Select-AccountPair -Found $entries -SessionsRoot $root -ChoiceFile $choiceFile `
            -WhatIf

        $pair[0] | Should Be 'acc1\orgX'
        $pair[1] | Should Be 'acc3\orgZ'
        (Test-Path -LiteralPath $choiceFile) | Should Be $false
        Assert-MockCalled Read-AccountChoice -Times 1 -Scope It
    }
}
