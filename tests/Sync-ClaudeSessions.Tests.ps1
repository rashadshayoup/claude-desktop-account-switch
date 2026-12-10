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
        [switch]$NoAccounts,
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

        $result = Invoke-EntryScript -SessionsRoot $root -NoAccounts -WhatIf

        $result.ExitCode | Should Be 1
        ($result.Output.Contains('acc1\orgX')) | Should Be $true
        ($result.Output.Contains('acc2\orgY')) | Should Be $true
        ($result.Output.Contains('acc3\orgZ')) | Should Be $true
        ($result.Output.Contains('-AccountA')) | Should Be $true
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


