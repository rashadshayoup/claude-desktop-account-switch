# Pester 3.4 tests for src\SessionSync.ps1.
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\SessionSync.ps1')

function New-SyncRoot {
    param([string]$Base)
    $root = Join-Path $Base ('sync-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $root -Force | Out-Null
    return $root
}

function New-SyncDir {
    param([string]$Root, [string]$Name)
    $path = Join-Path $Root $Name
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function New-SyncFile {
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

function Get-DirSnapshot {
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

function New-SyncTwoWayFixture {
    param([string]$Base)
    $root = New-SyncRoot -Base $Base
    $dirA = New-SyncDir -Root $root -Name 'A'
    $dirB = New-SyncDir -Root $root -Name 'B'
    New-SyncFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"id":"aaaa"}' | Out-Null
    New-SyncFile -Dir $dirB -Name 'local_bbbb.json' -Content '{"id":"bbbb"}' | Out-Null
    New-SyncFile -Dir $dirA -Name 'local_shared.json' -Content '{"side":"A"}' | Out-Null
    New-SyncFile -Dir $dirB -Name 'local_shared.json' -Content '{"side":"B"}' | Out-Null
    New-SyncFile -Dir $dirA -Name 'archived-sessions.idx' `
        -Content '{"v":1,"archived":["local_aaaa"]}' | Out-Null
    New-SyncFile -Dir $dirB -Name 'archived-sessions.idx' `
        -Content '{"v":1,"archived":["local_bbbb"]}' | Out-Null
    return [pscustomobject]@{ Root = $root; DirA = $dirA; DirB = $dirB }
}

Describe 'Get-SessionSyncPlan' {
    It 'plans a session that exists only in the source folder' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $source = New-SyncFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"id":"aaaa"}'

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        ($plan -is [array]) | Should Be $true
        $plan.Count | Should Be 1
        $plan[0].Name | Should Be 'local_aaaa.json'
        $plan[0].Kind | Should Be 'session'
        $plan[0].Source | Should Be $source
        $plan[0].Target | Should Be (Join-Path $dirB 'local_aaaa.json')
    }

    It 'does not plan a session that both folders already have' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_shared.json' -Content '{"account":"A"}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_shared.json' -Content '{"account":"B"}' | Out-Null

        $aToB = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB
        $bToA = Get-SessionSyncPlan -FromDir $dirB -ToDir $dirA

        $aToB.Count | Should Be 0
        $bToA.Count | Should Be 0
    }

    It 'skips a local session when the destination has its deleted marker' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_xxxx.json' -Content '{"id":"xxxx"}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'deleted_xxxx' -Content '2026-01-01T00:00:00Z' | Out-Null

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        $plan.Count | Should Be 0
    }

    It 'skips a deleted marker when the destination still has the local session' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'deleted_yyyy' -Content '2026-01-01T00:00:00Z' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_yyyy.json' -Content '{"id":"yyyy"}' | Out-Null

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        $plan.Count | Should Be 0
    }

    It 'plans a deleted marker when the destination has neither file' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'deleted_zzzz' -Content '2026-01-01T00:00:00Z' | Out-Null

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        $plan.Count | Should Be 1
        $plan[0].Name | Should Be 'deleted_zzzz'
        $plan[0].Kind | Should Be 'deleted-marker'
        $plan[0].Target | Should Be (Join-Path $dirB 'deleted_zzzz')
    }

    It 'ignores unrelated files, index files and subfolders' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'scheduled-tasks.json' | Out-Null
        New-SyncFile -Dir $dirA -Name 'account-plugins-sent.json' | Out-Null
        New-SyncFile -Dir $dirA -Name 'archived-sessions.idx' | Out-Null
        New-SyncFile -Dir $dirA -Name 'local_backup.json.bak' | Out-Null
        New-SyncFile -Dir $dirA -Name 'nested\local_nested.json' | Out-Null

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        ($plan -is [array]) | Should Be $true
        ($null -eq $plan) | Should Be $false
        $plan.Count | Should Be 0
    }

    It 'sorts the plan by name' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_ccc.json' | Out-Null
        New-SyncFile -Dir $dirA -Name 'deleted_aaa' | Out-Null
        New-SyncFile -Dir $dirA -Name 'local_bbb.json' | Out-Null

        $plan = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB

        $plan.Count | Should Be 3
        (($plan | ForEach-Object { $_.Name }) -join ',') |
            Should Be 'deleted_aaa,local_bbb.json,local_ccc.json'
    }

    It 'throws when the source folder does not exist' {
        $root = New-SyncRoot -Base $TestDrive
        $dirB = New-SyncDir -Root $root -Name 'B'
        $missing = Join-Path $root 'missing'

        { Get-SessionSyncPlan -FromDir $missing -ToDir $dirB } | Should Throw
    }

    It 'throws when the destination folder does not exist' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $missing = Join-Path $root 'missing'

        { Get-SessionSyncPlan -FromDir $dirA -ToDir $missing } | Should Throw
    }
}

Describe 'Copy-SessionFileSafely' {
    It 'copies the file when the target does not exist' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $source = New-SyncFile -Dir $dirA -Name 'local_aaaa.json' -Content '{"id":"aaaa"}'
        $target = Join-Path $dirB 'local_aaaa.json'

        Copy-SessionFileSafely -Source $source -Target $target

        $target | Should Exist
        (Get-Content -Raw -LiteralPath $target) | Should Be (Get-Content -Raw -LiteralPath $source)
    }

    It 'refuses to overwrite an existing target and leaves its content unchanged' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $source = New-SyncFile -Dir $dirA -Name 'local_aaaa.json' -Content 'source content'
        $target = New-SyncFile -Dir $dirB -Name 'local_aaaa.json' -Content 'keep me'

        { Copy-SessionFileSafely -Source $source -Target $target } | Should Throw

        (Get-Content -Raw -LiteralPath $target) | Should Be 'keep me'
        (Get-Content -Raw -LiteralPath $source) | Should Be 'source content'
    }
}

Describe 'Add-ArchivedIds' {
    It 'adds only archived IDs of copied sessions and preserves existing To entries' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_b","local_keep","local_a","local_c"]}'
        $toIdx = New-SyncFile -Dir $root -Name 'B\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_keep"]}'
        $original = Get-Content -Raw -LiteralPath $toIdx
        # local_c.json was not copied, so its archived ID must not be added.
        $copied = @('local_a.json', 'local_keep.json', 'local_b.json')

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx -CopiedNames $copied

        $added | Should Be 2
        $obj = (Get-Content -Raw -LiteralPath $toIdx) | ConvertFrom-Json
        (@($obj.archived) -join ',') | Should Be 'local_keep,local_b,local_a'
        $backups = @(Get-ChildItem -LiteralPath (Split-Path -Parent $toIdx) `
                -Filter 'archived-sessions.idx.bak-*')
        $backups.Count | Should Be 1
        (Get-Content -Raw -LiteralPath $backups[0].FullName) | Should Be $original
    }

    It 'creates the To index when it does not exist' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $toIdx = Join-Path $dirB 'archived-sessions.idx'

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx -CopiedNames @('local_aaaa.json')

        $added | Should Be 1
        $toIdx | Should Exist
        $json = Get-Content -Raw -LiteralPath $toIdx
        $json | Should Match '^\{"v":1,"archived":\["local_aaaa"\]\}$'
        $obj = $json | ConvertFrom-Json
        @($obj.archived).Count | Should Be 1
        @($obj.archived)[0] | Should Be 'local_aaaa'
    }

    It 'writes the To index as UTF-8 without a BOM' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $toIdx = Join-Path $dirB 'archived-sessions.idx'

        Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx -CopiedNames @('local_aaaa.json') | Out-Null

        $bytes = [IO.File]::ReadAllBytes($toIdx)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and
            $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $hasBom | Should Be $false
    }

    It 'writes nothing when no copied session is archived in From' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $toIdx = New-SyncFile -Dir $root -Name 'B\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_keep"]}'
        $original = Get-Content -Raw -LiteralPath $toIdx

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx -CopiedNames @('local_other.json')

        $added | Should Be 0
        (Get-Content -Raw -LiteralPath $toIdx) | Should Be $original
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $toIdx) `
                -Filter 'archived-sessions.idx.bak-*').Count | Should Be 0
    }

    It 'does nothing when the From index is missing or empty' {
        $root = New-SyncRoot -Base $TestDrive
        $toIdx = New-SyncFile -Dir $root -Name 'B\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_keep"]}'
        $original = Get-Content -Raw -LiteralPath $toIdx
        $missingFrom = Join-Path $root 'A\archived-sessions.idx'
        $emptyFrom = New-SyncFile -Dir $root -Name 'C\archived-sessions.idx' -Content ''

        $addedMissing = Add-ArchivedIds -FromIdx $missingFrom -ToIdx $toIdx `
            -CopiedNames @('local_aaaa.json')
        $addedEmpty = Add-ArchivedIds -FromIdx $emptyFrom -ToIdx $toIdx `
            -CopiedNames @('local_aaaa.json')

        $addedMissing | Should Be 0
        $addedEmpty | Should Be 0
        (Get-Content -Raw -LiteralPath $toIdx) | Should Be $original
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $toIdx) `
                -Filter 'archived-sessions.idx.bak-*').Count | Should Be 0
    }

    It 'reports the number of IDs it would add under -WhatIf and writes nothing' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $toIdx = New-SyncFile -Dir $root -Name 'B\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_keep"]}'
        $original = Get-Content -Raw -LiteralPath $toIdx

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx `
            -CopiedNames @('local_aaaa.json') -WhatIf

        $added | Should Be 1
        (Get-Content -Raw -LiteralPath $toIdx) | Should Be $original
        @(Get-ChildItem -LiteralPath (Split-Path -Parent $toIdx) `
                -Filter 'archived-sessions.idx.bak-*').Count | Should Be 0
    }

    It 'does not create the To index under -WhatIf when it is absent' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $toIdx = Join-Path $dirB 'archived-sessions.idx'

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx `
            -CopiedNames @('local_aaaa.json') -WhatIf

        $added | Should Be 1
        $toIdx | Should Not Exist
    }

    It 'keeps the existing v value from the To index' {
        $root = New-SyncRoot -Base $TestDrive
        $fromIdx = New-SyncFile -Dir $root -Name 'A\archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_aaaa"]}'
        $toIdx = New-SyncFile -Dir $root -Name 'B\archived-sessions.idx' -Content '{"v":7,"archived":[]}'

        $added = Add-ArchivedIds -FromIdx $fromIdx -ToIdx $toIdx -CopiedNames @('local_aaaa.json')

        $added | Should Be 1
        $obj = (Get-Content -Raw -LiteralPath $toIdx) | ConvertFrom-Json
        $obj.v | Should Be 7
        (@($obj.archived) -join ',') | Should Be 'local_aaaa'
    }
}

Describe 'Invoke-SessionSync' {
    It 'syncs both directions and leaves files that exist on both sides unchanged' {
        $fixture = New-SyncTwoWayFixture -Base $TestDrive
        $dirA = $fixture.DirA
        $dirB = $fixture.DirB
        $sharedA = Join-Path $dirA 'local_shared.json'
        $sharedB = Join-Path $dirB 'local_shared.json'
        $hashA = (Get-FileHash -LiteralPath $sharedA -Algorithm SHA256).Hash
        $hashB = (Get-FileHash -LiteralPath $sharedB -Algorithm SHA256).Hash

        $result = Invoke-SessionSync -DirA $dirA -DirB $dirB

        $result.WhatIf | Should Be $false
        $result.AtoB.Count | Should Be 1
        $result.AtoB[0].Name | Should Be 'local_aaaa.json'
        $result.BtoA.Count | Should Be 1
        $result.BtoA[0].Name | Should Be 'local_bbbb.json'
        $result.ArchivedAddedToB | Should Be 1
        $result.ArchivedAddedToA | Should Be 1

        (Join-Path $dirB 'local_aaaa.json') | Should Exist
        (Join-Path $dirA 'local_bbbb.json') | Should Exist
        (Get-FileHash -LiteralPath $sharedA -Algorithm SHA256).Hash | Should Be $hashA
        (Get-FileHash -LiteralPath $sharedB -Algorithm SHA256).Hash | Should Be $hashB

        $idxA = (Get-Content -Raw -LiteralPath (Join-Path $dirA 'archived-sessions.idx')) |
            ConvertFrom-Json
        $idxB = (Get-Content -Raw -LiteralPath (Join-Path $dirB 'archived-sessions.idx')) |
            ConvertFrom-Json
        (@($idxA.archived) -join ',') | Should Be 'local_aaaa,local_bbbb'
        (@($idxB.archived) -join ',') | Should Be 'local_bbbb,local_aaaa'
        @(Get-ChildItem -LiteralPath $dirA -Filter 'archived-sessions.idx.bak-*').Count |
            Should Be 1
        @(Get-ChildItem -LiteralPath $dirB -Filter 'archived-sessions.idx.bak-*').Count |
            Should Be 1
    }

    It 'makes no changes under -WhatIf but returns the same plan' {
        $fixture = New-SyncTwoWayFixture -Base $TestDrive
        $dirA = $fixture.DirA
        $dirB = $fixture.DirB
        $expectedAtoB = Get-SessionSyncPlan -FromDir $dirA -ToDir $dirB
        $expectedBtoA = Get-SessionSyncPlan -FromDir $dirB -ToDir $dirA
        $snapshotA = Get-DirSnapshot -Dir $dirA
        $snapshotB = Get-DirSnapshot -Dir $dirB

        $result = Invoke-SessionSync -DirA $dirA -DirB $dirB -WhatIf

        (Get-DirSnapshot -Dir $dirA) | Should Be $snapshotA
        (Get-DirSnapshot -Dir $dirB) | Should Be $snapshotB
        $result.WhatIf | Should Be $true
        $result.AtoB.Count | Should Be $expectedAtoB.Count
        $result.BtoA.Count | Should Be $expectedBtoA.Count
        (($result.AtoB | ForEach-Object { $_.Name }) -join ',') |
            Should Be (($expectedAtoB | ForEach-Object { $_.Name }) -join ',')
        (($result.BtoA | ForEach-Object { $_.Name }) -join ',') |
            Should Be (($expectedBtoA | ForEach-Object { $_.Name }) -join ',')
        $result.ArchivedAddedToB | Should Be 1
        $result.ArchivedAddedToA | Should Be 1
    }

    It 'plans nothing on the second run' {
        $fixture = New-SyncTwoWayFixture -Base $TestDrive
        $dirA = $fixture.DirA
        $dirB = $fixture.DirB

        $first = Invoke-SessionSync -DirA $dirA -DirB $dirB
        $second = Invoke-SessionSync -DirA $dirA -DirB $dirB

        $first.AtoB.Count | Should Be 1
        $first.BtoA.Count | Should Be 1
        $second.AtoB.Count | Should Be 0
        $second.BtoA.Count | Should Be 0
        ($second.AtoB -is [array]) | Should Be $true
        ($second.BtoA -is [array]) | Should Be $true
        $second.ArchivedAddedToB | Should Be 0
        $second.ArchivedAddedToA | Should Be 0
        @(Get-ChildItem -LiteralPath $dirA -Filter 'archived-sessions.idx.bak-*').Count |
            Should Be 1
        @(Get-ChildItem -LiteralPath $dirB -Filter 'archived-sessions.idx.bak-*').Count |
            Should Be 1
    }

    It 'archives every session copied when both directions succeed' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_a1.json' | Out-Null
        New-SyncFile -Dir $dirA -Name 'local_a2.json' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_b1.json' | Out-Null
        New-SyncFile -Dir $dirA -Name 'archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_a1","local_a2"]}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_b1"]}' | Out-Null

        $result = Invoke-SessionSync -DirA $dirA -DirB $dirB

        $result.ArchivedAddedToB | Should Be 2
        $result.ArchivedAddedToA | Should Be 1
        $idxA = (Get-Content -Raw -LiteralPath (Join-Path $dirA 'archived-sessions.idx')) |
            ConvertFrom-Json
        $idxB = (Get-Content -Raw -LiteralPath (Join-Path $dirB 'archived-sessions.idx')) |
            ConvertFrom-Json
        (@($idxA.archived) -join ',') | Should Be 'local_a1,local_a2,local_b1'
        (@($idxB.archived) -join ',') | Should Be 'local_b1,local_a1,local_a2'
    }

    It 'keeps the archive state of sessions copied before a later copy fails' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_a1.json' -Content '{"id":"a1"}' | Out-Null
        New-SyncFile -Dir $dirA -Name 'local_a2.json' -Content '{"id":"a2"}' | Out-Null
        New-SyncFile -Dir $dirA -Name 'archived-sessions.idx' `
            -Content '{"v":1,"archived":["local_a1","local_a2"]}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'archived-sessions.idx' `
            -Content '{"v":1,"archived":[]}' | Out-Null
        # A folder at the a2 target makes the second A->B copy throw after a1 was copied.
        New-Item -ItemType Directory -Path (Join-Path $dirB 'local_a2.json') -Force | Out-Null

        { Invoke-SessionSync -DirA $dirA -DirB $dirB } | Should Throw

        (Join-Path $dirB 'local_a1.json') | Should Exist
        $idxB = (Get-Content -Raw -LiteralPath (Join-Path $dirB 'archived-sessions.idx')) |
            ConvertFrom-Json
        (@($idxB.archived) -join ',') | Should Be 'local_a1'
        (@($idxB.archived) -contains 'local_a2') | Should Be $false
    }
}

Describe 'Get-SessionRefreshPlan' {
    It 'picks the side with strictly more completedTurns in both directions' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $a1 = New-SyncFile -Dir $dirA -Name 'local_one.json' `
            -Content '{"id":"one","completedTurns":5}'
        $b1 = New-SyncFile -Dir $dirB -Name 'local_one.json' `
            -Content '{"id":"one","completedTurns":9}'
        $a2 = New-SyncFile -Dir $dirA -Name 'local_two.json' `
            -Content '{"id":"two","completedTurns":12}'
        $b2 = New-SyncFile -Dir $dirB -Name 'local_two.json' `
            -Content '{"id":"two","completedTurns":3}'

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        ($plan -is [array]) | Should Be $true
        $plan.Count | Should Be 2
        $plan[0].Name | Should Be 'local_one.json'
        $plan[0].Source | Should Be $b1
        $plan[0].Target | Should Be $a1
        $plan[0].SourceTurns | Should Be 9
        $plan[0].TargetTurns | Should Be 5
        $plan[1].Name | Should Be 'local_two.json'
        $plan[1].Source | Should Be $a2
        $plan[1].Target | Should Be $b2
        $plan[1].SourceTurns | Should Be 12
        $plan[1].TargetTurns | Should Be 3
    }

    It 'plans nothing when both copies have equal turns' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_same.json' `
            -Content '{"completedTurns":4}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_same.json' `
            -Content '{"completedTurns":4}' | Out-Null

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 0
    }

    It 'picks the later lastActivityAt even when that copy has fewer completedTurns' {
        # The real case: one account kept working today (71 turns), the other copy was older
        # but had counted more turns (79). The newer chat must win.
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $newA = New-SyncFile -Dir $dirA -Name 'local_ncb.json' `
            -Content '{"cliSessionId":"today","lastActivityAt":1797427505484,"completedTurns":71}'
        $oldB = New-SyncFile -Dir $dirB -Name 'local_ncb.json' `
            -Content '{"cliSessionId":"older","lastActivityAt":1797237766687,"completedTurns":79}'

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 1
        $plan[0].Source | Should Be $newA
        $plan[0].Target | Should Be $oldB
        $plan[0].SourceTurns | Should Be 71
        $plan[0].TargetTurns | Should Be 79
    }

    It 'falls back to completedTurns when lastActivityAt is equal, and skips full ties' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_tie.json' `
            -Content '{"lastActivityAt":1797000000000,"completedTurns":3}' | Out-Null
        $bTie = New-SyncFile -Dir $dirB -Name 'local_tie.json' `
            -Content '{"lastActivityAt":1797000000000,"completedTurns":4}'
        New-SyncFile -Dir $dirA -Name 'local_same.json' `
            -Content '{"lastActivityAt":1797000000000,"completedTurns":4}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_same.json' `
            -Content '{"lastActivityAt":1797000000000,"completedTurns":4}' | Out-Null

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 1
        $plan[0].Name | Should Be 'local_tie.json'
        $plan[0].Source | Should Be $bTie
    }

    It 'prefers the copy that has a lastActivityAt over one that has none' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $aDated = New-SyncFile -Dir $dirA -Name 'local_one.json' `
            -Content '{"lastActivityAt":1797000000000,"completedTurns":1}'
        New-SyncFile -Dir $dirB -Name 'local_one.json' -Content '{"completedTurns":9}' | Out-Null

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 1
        $plan[0].Source | Should Be $aDated
    }

    It 'treats a missing, unreadable or invalid completedTurns as 0' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_missing.json' -Content '{"id":"missing"}' |
            Out-Null
        $bMissing = New-SyncFile -Dir $dirB -Name 'local_missing.json' `
            -Content '{"completedTurns":2}'
        New-SyncFile -Dir $dirA -Name 'local_broken.json' -Content 'not json' | Out-Null
        $bBroken = New-SyncFile -Dir $dirB -Name 'local_broken.json' `
            -Content '{"completedTurns":1}'

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 2
        $plan[0].Name | Should Be 'local_broken.json'
        $plan[0].Source | Should Be $bBroken
        $plan[0].SourceTurns | Should Be 1
        $plan[0].TargetTurns | Should Be 0
        $plan[1].Name | Should Be 'local_missing.json'
        $plan[1].Source | Should Be $bMissing
        $plan[1].SourceTurns | Should Be 2
        $plan[1].TargetTurns | Should Be 0
    }

    It 'excludes a shared session when either side has its deleted marker' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_one.json' -Content '{"completedTurns":1}' |
            Out-Null
        New-SyncFile -Dir $dirB -Name 'local_one.json' -Content '{"completedTurns":5}' |
            Out-Null
        New-SyncFile -Dir $dirB -Name 'deleted_one' -Content '2026-01-01T00:00:00Z' |
            Out-Null
        New-SyncFile -Dir $dirA -Name 'local_two.json' -Content '{"completedTurns":6}' |
            Out-Null
        New-SyncFile -Dir $dirB -Name 'local_two.json' -Content '{"completedTurns":2}' |
            Out-Null
        New-SyncFile -Dir $dirA -Name 'deleted_two' -Content '2026-01-01T00:00:00Z' |
            Out-Null

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 0
    }

    It 'ignores sessions that exist on only one side' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_onlya.json' `
            -Content '{"completedTurns":8}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_onlyb.json' `
            -Content '{"completedTurns":9}' | Out-Null

        $plan = Get-SessionRefreshPlan -DirA $dirA -DirB $dirB

        $plan.Count | Should Be 0
    }
}

Describe 'Invoke-SessionRefresh' {
    It 'replaces the older copy, keeps a backup and returns the plan items' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        $oldA = New-SyncFile -Dir $dirA -Name 'local_shared.json' `
            -Content '{"id":"shared","title":"Old","completedTurns":2}'
        $newB = New-SyncFile -Dir $dirB -Name 'local_shared.json' `
            -Content '{"id":"shared","title":"New","completedTurns":7}'

        $result = Invoke-SessionRefresh -DirA $dirA -DirB $dirB

        $result.Count | Should Be 1
        $result[0].Name | Should Be 'local_shared.json'
        $result[0].SourceTurns | Should Be 7
        $result[0].TargetTurns | Should Be 2
        (Get-Content -Raw -LiteralPath $oldA) | Should Be (Get-Content -Raw -LiteralPath $newB)
        $backups = @(Get-ChildItem -LiteralPath $dirA -File -Filter 'local_shared.json.bak-*')
        $backups.Count | Should Be 1
        (Get-Content -Raw -LiteralPath $backups[0].FullName) | Should Be '{"id":"shared","title":"Old","completedTurns":2}'
    }

    It 'changes nothing with -WhatIf but still returns the plan' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_shared.json' `
            -Content '{"completedTurns":1}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_shared.json' `
            -Content '{"completedTurns":6}' | Out-Null
        $beforeA = Get-DirSnapshot -Dir $dirA
        $beforeB = Get-DirSnapshot -Dir $dirB

        $result = Invoke-SessionRefresh -DirA $dirA -DirB $dirB -WhatIf

        $result.Count | Should Be 1
        (Get-DirSnapshot -Dir $dirA) | Should Be $beforeA
        (Get-DirSnapshot -Dir $dirB) | Should Be $beforeB
    }

    It 'never deletes other files in either folder' {
        $root = New-SyncRoot -Base $TestDrive
        $dirA = New-SyncDir -Root $root -Name 'A'
        $dirB = New-SyncDir -Root $root -Name 'B'
        New-SyncFile -Dir $dirA -Name 'local_shared.json' `
            -Content '{"completedTurns":1}' | Out-Null
        New-SyncFile -Dir $dirB -Name 'local_shared.json' `
            -Content '{"completedTurns":3}' | Out-Null
        $keepA = New-SyncFile -Dir $dirA -Name 'archived-sessions.idx' `
            -Content '{"archived":[]}'
        $keepB = New-SyncFile -Dir $dirB -Name 'local_only.json' -Content '{"id":"only"}'
        $markerA = New-SyncFile -Dir $dirA -Name 'deleted_other' -Content 'stamp'

        Invoke-SessionRefresh -DirA $dirA -DirB $dirB | Out-Null

        (Get-Content -Raw -LiteralPath $keepA) | Should Be '{"archived":[]}'
        (Get-Content -Raw -LiteralPath $keepB) | Should Be '{"id":"only"}'
        (Get-Content -Raw -LiteralPath $markerA) | Should Be 'stamp'
        (Test-Path -LiteralPath (Join-Path $dirA 'local_only.json')) | Should Be $false
    }
}
