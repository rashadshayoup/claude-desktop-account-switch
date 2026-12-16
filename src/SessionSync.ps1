# Session index sync helpers (dot-source this file; no top-level code).
# Layout and rules: README.md ("How it finds your two accounts", "Sync rules")

function Get-SessionSyncPlan {
    # Returns the files to copy FROM $FromDir TO $ToDir as an array of
    # [pscustomobject]@{ Name; Kind; Source; Target }, Kind = 'session' | 'deleted-marker'.
    # Rules 2 and 3 are applied using the To folder as it is now; no files are changed.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FromDir,
        [Parameter(Mandatory)][string]$ToDir
    )
    Set-StrictMode -Version 2.0

    foreach ($folder in @($FromDir, $ToDir)) {
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            throw "Session sync folder does not exist: '$folder'."
        }
    }

    $plan = New-Object System.Collections.ArrayList
    $fromFiles = @(Get-ChildItem -LiteralPath $FromDir -File -ErrorAction Stop)

    foreach ($file in $fromFiles) {
        $name = $file.Name

        if ($name -like 'local_*.json') {
            $id = $name.Substring('local_'.Length, $name.Length - 'local_'.Length - '.json'.Length)
            $toLocal = Join-Path $ToDir ('local_' + $id + '.json')
            $toDeleted = Join-Path $ToDir ('deleted_' + $id)
            if ((Test-Path -LiteralPath $toLocal -PathType Leaf) -or
                (Test-Path -LiteralPath $toDeleted -PathType Leaf)) {
                continue
            }
            [void]$plan.Add([pscustomobject]@{
                Name   = $name
                Kind   = 'session'
                Source = $file.FullName
                Target = $toLocal
            })
        }
        elseif ($name -like 'deleted_*') {
            $id = $name.Substring('deleted_'.Length)
            $toLocal = Join-Path $ToDir ('local_' + $id + '.json')
            $toDeleted = Join-Path $ToDir ('deleted_' + $id)
            if ((Test-Path -LiteralPath $toLocal -PathType Leaf) -or
                (Test-Path -LiteralPath $toDeleted -PathType Leaf)) {
                continue
            }
            [void]$plan.Add([pscustomobject]@{
                Name   = $name
                Kind   = 'deleted-marker'
                Source = $file.FullName
                Target = $toDeleted
            })
        }
    }

    # Comma keeps the array an array (including empty) instead of unrolling to $null.
    return ,@($plan | Sort-Object -Property Name)
}

function Copy-SessionFileSafely {
    # Copies $Source to $Target without overwriting, then verifies both files by SHA-256.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Target
    )
    Set-StrictMode -Version 2.0

    # overwrite = $false: throws if $Target already exists.
    [IO.File]::Copy($Source, $Target, $false)

    try {
        $sourceHash = (Get-FileHash -LiteralPath $Source -Algorithm SHA256 -ErrorAction Stop).Hash
        $targetHash = (Get-FileHash -LiteralPath $Target -Algorithm SHA256 -ErrorAction Stop).Hash
    }
    catch {
        Remove-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
        throw
    }

    if ($sourceHash -ne $targetHash) {
        Remove-Item -LiteralPath $Target -Force -ErrorAction SilentlyContinue
        throw "Copy verification failed: SHA-256 of '$Target' does not match '$Source'."
    }
}

function Add-ArchivedIds {
    # Rule 5: archive in $ToIdx the IDs of sessions copied into To in this run that From has archived.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FromIdx,
        [Parameter(Mandatory)][string]$ToIdx,
        [string[]]$CopiedNames = @(),
        [switch]$WhatIf
    )
    Set-StrictMode -Version 2.0

    if ($null -eq $CopiedNames) { $CopiedNames = @() }
    $copied = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($copiedName in $CopiedNames) {
        if ($null -ne $copiedName) { [void]$copied.Add([string]$copiedName) }
    }
    if ($copied.Count -eq 0) { return 0 }

    # From's archived entries. A missing or empty index means nothing to add.
    $fromArchived = @()
    if (Test-Path -LiteralPath $FromIdx -PathType Leaf) {
        $fromRaw = Get-Content -LiteralPath $FromIdx -Raw -ErrorAction Stop
        if (-not [string]::IsNullOrWhiteSpace($fromRaw)) {
            $fromObj = $fromRaw | ConvertFrom-Json
            if (($null -ne $fromObj) -and $fromObj.PSObject.Properties['archived']) {
                $fromArchived = @(@($fromObj.archived) | Where-Object { $_ -is [string] })
            }
        }
    }
    if (@($fromArchived).Count -eq 0) { return 0 }

    # To's current entries and version.
    $toArchived = @()
    $toVersion = 1
    $toExists = Test-Path -LiteralPath $ToIdx -PathType Leaf
    if ($toExists) {
        $toRaw = Get-Content -LiteralPath $ToIdx -Raw -ErrorAction Stop
        if (-not [string]::IsNullOrWhiteSpace($toRaw)) {
            $toObj = $toRaw | ConvertFrom-Json
            if ($null -ne $toObj) {
                if ($toObj.PSObject.Properties['archived']) {
                    $toArchived = @(@($toObj.archived) | Where-Object { $null -ne $_ })
                }
                if ($toObj.PSObject.Properties['v']) { $toVersion = $toObj.v }
            }
        }
    }

    $toSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($toEntry in $toArchived) { [void]$toSet.Add([string]$toEntry) }

    # Add in From's order, once each, and only when that session was copied into To.
    $added = New-Object System.Collections.ArrayList
    foreach ($fromEntry in $fromArchived) {
        $entry = [string]$fromEntry
        if (-not $copied.Contains($entry + '.json')) { continue }
        if ($toSet.Contains($entry)) { continue }
        if (-not $toSet.Add($entry)) { continue }
        [void]$added.Add($entry)
    }
    if ($added.Count -eq 0) { return 0 }
    if ($WhatIf) { return $added.Count }

    if ($toExists) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupPath = "$ToIdx.bak-$stamp"
        Copy-Item -LiteralPath $ToIdx -Destination $backupPath -Force -ErrorAction Stop
    }

    $merged = New-Object System.Collections.ArrayList
    foreach ($toEntry in $toArchived) { [void]$merged.Add($toEntry) }
    foreach ($addedEntry in $added) { [void]$merged.Add($addedEntry) }

    $outObject = [pscustomobject][ordered]@{
        v        = $toVersion
        archived = @($merged)
    }
    $json = $outObject | ConvertTo-Json -Compress -Depth 10
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [IO.File]::WriteAllText($ToIdx, $json, $utf8NoBom)

    return $added.Count
}

function Get-SessionCompletedTurns {
    # Reads completedTurns from a session JSON file. Missing, unreadable or invalid counts as 0.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    Set-StrictMode -Version 2.0

    try {
        $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return 0 }
        $session = $raw | ConvertFrom-Json
        if (($null -eq $session) -or (-not $session.PSObject.Properties['completedTurns'])) {
            return 0
        }
        $value = $session.completedTurns
        if ($null -eq $value) { return 0 }
        if (($value -is [int]) -or ($value -is [long])) { return [int]$value }
        return 0
    }
    catch {
        return 0
    }
}

function Get-SessionLastActivityAt {
    # Reads lastActivityAt (epoch ms) from a session JSON file. Missing, unreadable or invalid is 0.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )
    Set-StrictMode -Version 2.0

    try {
        $session = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json
        if (($null -eq $session) -or (-not $session.PSObject.Properties['lastActivityAt'])) {
            return [long]0
        }
        $value = $session.lastActivityAt
        if (($value -is [int]) -or ($value -is [long])) { return [long]$value }
        return [long]0
    }
    catch {
        return [long]0
    }
}

function Get-SessionRefreshPlan {
    # Returns the shared sessions whose two copies differ, as an array of
    # [pscustomobject]@{ Name; Source; Target; SourceTurns; TargetTurns }. Source is the side
    # with the later lastActivityAt. completedTurns is counted per account, so it only decides
    # when the activity times are equal or missing. No files are changed.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DirA,
        [Parameter(Mandatory)][string]$DirB
    )
    Set-StrictMode -Version 2.0

    foreach ($folder in @($DirA, $DirB)) {
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            throw "Session sync folder does not exist: '$folder'."
        }
    }

    $plan = New-Object System.Collections.ArrayList
    $filesA = @(Get-ChildItem -LiteralPath $DirA -File -ErrorAction Stop)

    foreach ($fileA in $filesA) {
        $name = $fileA.Name
        if ($name -notlike 'local_*.json') { continue }

        $id = $name.Substring('local_'.Length, $name.Length - 'local_'.Length - '.json'.Length)
        $localA = Join-Path $DirA $name
        $localB = Join-Path $DirB $name
        if (-not (Test-Path -LiteralPath $localB -PathType Leaf)) { continue }
        if ((Test-Path -LiteralPath (Join-Path $DirA ('deleted_' + $id)) -PathType Leaf) -or
            (Test-Path -LiteralPath (Join-Path $DirB ('deleted_' + $id)) -PathType Leaf)) {
            continue
        }

        $turnsA = Get-SessionCompletedTurns -Path $localA
        $turnsB = Get-SessionCompletedTurns -Path $localB
        $activityA = Get-SessionLastActivityAt -Path $localA
        $activityB = Get-SessionLastActivityAt -Path $localB
        if ($activityA -ne $activityB) {
            $aIsNewer = $activityA -gt $activityB
        }
        elseif ($turnsA -ne $turnsB) {
            $aIsNewer = $turnsA -gt $turnsB
        }
        else { continue }
        if ($aIsNewer) {
            $source = $localA
            $target = $localB
            $sourceTurns = $turnsA
            $targetTurns = $turnsB
        }
        else {
            $source = $localB
            $target = $localA
            $sourceTurns = $turnsB
            $targetTurns = $turnsA
        }
        [void]$plan.Add([pscustomobject]@{
            Name        = $name
            Source      = $source
            Target      = $target
            SourceTurns = $sourceTurns
            TargetTurns = $targetTurns
        })
    }

    # Comma keeps the array an array (including empty) instead of unrolling to $null.
    return ,@($plan | Sort-Object -Property Name)
}

function Invoke-SessionRefresh {
    # Overwrites each older shared copy with the newer one, after backing the old file up.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DirA,
        [Parameter(Mandatory)][string]$DirB,
        [switch]$WhatIf
    )
    Set-StrictMode -Version 2.0

    $plan = Get-SessionRefreshPlan -DirA $DirA -DirB $DirB

    if (-not $WhatIf) {
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        foreach ($item in @($plan)) {
            Copy-Item -LiteralPath $item.Target -Destination ($item.Target + '.bak-' + $stamp) `
                -Force -ErrorAction Stop
            Copy-Item -LiteralPath $item.Source -Destination $item.Target `
                -Force -ErrorAction Stop
        }
    }

    # Comma keeps the array an array (including empty) instead of unrolling to $null.
    return ,@($plan)
}

function Invoke-SessionSync {
    # Rule 4: plan both directions before copying, then copy and update both archived indexes.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DirA,
        [Parameter(Mandatory)][string]$DirB,
        [switch]$WhatIf
    )
    Set-StrictMode -Version 2.0

    # Both plans are read-only snapshots of the folders as they are before any copy.
    $planAtoB = Get-SessionSyncPlan -FromDir $DirA -ToDir $DirB
    $planBtoA = Get-SessionSyncPlan -FromDir $DirB -ToDir $DirA

    $idxA = Join-Path $DirA 'archived-sessions.idx'
    $idxB = Join-Path $DirB 'archived-sessions.idx'

    if ($WhatIf) {
        # Nothing is copied, so keep today's behaviour: archive the planned session names.
        $plannedNamesAtoB = New-Object System.Collections.ArrayList
        $plannedNamesBtoA = New-Object System.Collections.ArrayList
        foreach ($item in @($planAtoB)) {
            if ($item.Kind -eq 'session') { [void]$plannedNamesAtoB.Add($item.Name) }
        }
        foreach ($item in @($planBtoA)) {
            if ($item.Kind -eq 'session') { [void]$plannedNamesBtoA.Add($item.Name) }
        }

        $addedToB = Add-ArchivedIds -FromIdx $idxA -ToIdx $idxB `
            -CopiedNames @($plannedNamesAtoB) -WhatIf
        $addedToA = Add-ArchivedIds -FromIdx $idxB -ToIdx $idxA `
            -CopiedNames @($plannedNamesBtoA) -WhatIf
    }
    else {
        # Only names whose copy really succeeded are archived, so a later failure keeps their state.
        $copiedNamesAtoB = New-Object System.Collections.ArrayList
        $copiedNamesBtoA = New-Object System.Collections.ArrayList
        $copyErrorInFlight = $false

        try {
            foreach ($item in @($planAtoB)) {
                Copy-SessionFileSafely -Source $item.Source -Target $item.Target
                if ($item.Kind -eq 'session') { [void]$copiedNamesAtoB.Add($item.Name) }
            }
            foreach ($item in @($planBtoA)) {
                Copy-SessionFileSafely -Source $item.Source -Target $item.Target
                if ($item.Kind -eq 'session') { [void]$copiedNamesBtoA.Add($item.Name) }
            }
        }
        catch {
            $copyErrorInFlight = $true
            throw
        }
        finally {
            # An archive update must not replace a copy error that is already propagating.
            try {
                $addedToB = Add-ArchivedIds -FromIdx $idxA -ToIdx $idxB `
                    -CopiedNames @($copiedNamesAtoB)
            }
            catch {
                if ($copyErrorInFlight) {
                    Write-Warning "Could not update '$idxB' after a copy failure: $($_.Exception.Message)"
                }
                else { throw }
            }
            try {
                $addedToA = Add-ArchivedIds -FromIdx $idxB -ToIdx $idxA `
                    -CopiedNames @($copiedNamesBtoA)
            }
            catch {
                if ($copyErrorInFlight) {
                    Write-Warning "Could not update '$idxA' after a copy failure: $($_.Exception.Message)"
                }
                else { throw }
            }
        }
    }

    return [pscustomobject]@{
        AtoB             = @($planAtoB)
        BtoA             = @($planBtoA)
        ArchivedAddedToB = [int]$addedToB
        ArchivedAddedToA = [int]$addedToA
        WhatIf           = [bool]$WhatIf
    }
}
