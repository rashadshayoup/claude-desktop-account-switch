<#
.SYNOPSIS
  Two-way sync of Claude Desktop Code-session sidebar entries between two accounts.
.DESCRIPTION
  Copies local session files and deletion markers between two account folders under the
  Claude Desktop data directory, in both directions.

  Rules (see also README.md):
  1. Nothing in either folder is overwritten or deleted; each account keeps its own title,
     archive state and ordering. The one exception is -Refresh (below), which backs up first.
  2. local_X.json is copied when the target has neither local_X.json nor deleted_X.
  3. deleted_X is copied when the target has neither deleted_X nor local_X.json.
  4. Both directions are planned from the folders as they were before any copy, so nothing bounces.
  5. archived-sessions.idx gains only the IDs of sessions copied in this run that are archived
     in the source account; the old index is backed up before it is written.
  6. Every copy is verified by SHA-256.
  7. -WhatIf prints the plan and writes nothing.
  8. The script refuses to run while any claude process is running (Desktop or CLI).
  9. No transcripts, credentials, settings, plugins or connectors are touched.
  The Claude Desktop data folder and both account folders are auto-detected. When that finds more
  than two accounts, a numbered picker asks which two to sync and saves the choice in -ChoiceFile
  for next time. Each account is shown with a few recent session titles so it can be recognised.
.PARAMETER ChoiceFile
  File that remembers the two account folders picked last time. Defaults to accounts.txt in the repo
  root. Only used when more than two accounts are found.
.PARAMETER Reselect
  Ignore the saved choice and show the account picker again.
.PARAMETER NoPrompt
  Never ask; list the accounts and exit when more than two are found. Useful in tests and scripts.
.PARAMETER Refresh
  After the normal sync, copy the newer copy of each shared session over the older one, backing
  up the older file first. Respects -WhatIf.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\src\Sync-ClaudeSessions.ps1 -WhatIf
  Finds the data folder and both account folders automatically; prints the plan only.
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\src\Sync-ClaudeSessions.ps1 -AccountA 'acc1\orgX' -AccountB 'acc2\orgY'
  Uses the two account folders given explicitly.
#>
param(
    [string]$SessionsRoot = '',
    [string]$AccountA = '',
    [string]$AccountB = '',
    [string]$ChoiceFile = '',
    [switch]$Reselect,
    [switch]$NoPrompt,
    [switch]$WhatIf,
    [switch]$Refresh,
    # Process name the guard looks for. Only tests change it (to a name that never runs).
    [string]$GuardProcessName = 'claude'
)

$ErrorActionPreference = 'Stop'

try {
    . (Join-Path $PSScriptRoot 'SessionSync.ps1')
}
catch {
    Write-Host ('Sync failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 2
}

function Test-ClaudeRunning {
    # Rule 8: true when a process with this name (Desktop or CLI) is running.
    # The Claude in Chrome helper (--chrome-native-host) is not a Claude session: ignore it.
    param([string]$Name = 'claude')
    $helperIds = @(Get-CimInstance Win32_Process -Filter ("Name='" + $Name + ".exe'") -ErrorAction SilentlyContinue |
        Where-Object { [string]$_.CommandLine -like '*--chrome-native-host*' } |
        ForEach-Object { [int]$_.ProcessId })
    $running = @(Get-Process -Name $Name -ErrorAction SilentlyContinue |
        Where-Object { $helperIds -notcontains $_.Id })
    return ($running.Count -gt 0)
}

function Get-SessionTitle {
    # Best effort: the source file's title, or '' when it cannot be read or parsed.
    param([string]$Path)
    try {
        $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return '' }
        $session = $raw | ConvertFrom-Json
        if (($null -ne $session) -and $session.PSObject.Properties['title'] -and
            ($null -ne $session.title)) {
            return [string]$session.title
        }
    }
    catch {
        return ''
    }
    return ''
}

function Write-SyncDirection {
    # Print one direction's plan: a header, then one indented line per item.
    param(
        [string]$Header,
        [object[]]$Items
    )
    Write-Host $Header
    if (@($Items).Count -eq 0) {
        Write-Host '  nothing to copy'
        return
    }
    foreach ($item in @($Items)) {
        if ($item.Kind -eq 'deleted-marker') {
            Write-Host ('  [deleted] ' + $item.Name)
            continue
        }
        $line = '  [session] ' + $item.Name
        $title = Get-SessionTitle -Path $item.Source
        if (-not [string]::IsNullOrWhiteSpace($title)) {
            $line += ' - ' + $title
        }
        Write-Host $line
    }
}

function Resolve-SessionsRoot {
    # The explicit path when given, else the first Claude-Data claude_* sessions folder, else ''.
    param([string]$Path, [string]$LocalAppData = $env:LOCALAPPDATA)
    if (-not [string]::IsNullOrWhiteSpace($Path)) { return $Path }
    if ([string]::IsNullOrWhiteSpace($LocalAppData)) { return '' }
    $dataRoot = Join-Path $LocalAppData 'Claude-Data'
    if (-not (Test-Path -LiteralPath $dataRoot -PathType Container)) { return '' }
    $candidates = @(Get-ChildItem -LiteralPath $dataRoot -Directory -Filter 'claude_*' -ErrorAction SilentlyContinue |
        Sort-Object Name |
        ForEach-Object { Join-Path $_.FullName 'claude-code-sessions' } |
        Where-Object { Test-Path -LiteralPath $_ -PathType Container })
    if ($candidates.Count -eq 0) { return '' }
    return $candidates[0]
}

function Find-AccountFolders {
    # One entry per account folder that has Code sessions: its org folder with the most
    # local_*.json files (ties: the most recently written folder), sorted by relative path.
    param([string]$SessionsRoot)
    if ([string]::IsNullOrWhiteSpace($SessionsRoot)) { return @() }
    if (-not (Test-Path -LiteralPath $SessionsRoot -PathType Container)) { return @() }
    $entries = New-Object System.Collections.ArrayList
    foreach ($accountDir in @(Get-ChildItem -LiteralPath $SessionsRoot -Directory -ErrorAction SilentlyContinue)) {
        $bestOrg = $null
        foreach ($orgDir in @(Get-ChildItem -LiteralPath $accountDir.FullName -Directory -ErrorAction SilentlyContinue)) {
            $sessions = @(Get-ChildItem -LiteralPath $orgDir.FullName -File -Filter 'local_*.json' -ErrorAction SilentlyContinue)
            if ($sessions.Count -eq 0) { continue }
            $candidate = [pscustomobject]@{
                Relative  = $accountDir.Name + '\' + $orgDir.Name
                Sessions  = $sessions.Count
                LastWrite = $orgDir.LastWriteTime
            }
            if (($null -eq $bestOrg) -or ($candidate.Sessions -gt $bestOrg.Sessions) -or
                (($candidate.Sessions -eq $bestOrg.Sessions) -and
                    ($candidate.LastWrite -gt $bestOrg.LastWrite))) {
                $bestOrg = $candidate
            }
        }
        if ($null -ne $bestOrg) { [void]$entries.Add($bestOrg) }
    }
    return @($entries | Sort-Object Relative)
}

function Get-RecentSessionTitles {
    # Up to $Count titles of the newest local_*.json files in $Dir, newest first.
    # Empty or unreadable titles are skipped; a missing folder gives an empty array.
    param([string]$Dir, [int]$Count = 3)
    if ([string]::IsNullOrWhiteSpace($Dir)) { return @() }
    if ($Count -le 0) { return @() }
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return @() }
    $titles = New-Object System.Collections.ArrayList
    $files = @(Get-ChildItem -LiteralPath $Dir -File -Filter 'local_*.json' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending)
    foreach ($file in $files) {
        if ($titles.Count -ge $Count) { break }
        $title = Get-SessionTitle -Path $file.FullName
        if ([string]::IsNullOrWhiteSpace($title)) { continue }
        [void]$titles.Add($title)
    }
    return @($titles)
}

function Write-AccountSummary {
    # Print one account line plus its few newest session titles, one per line.
    param([string]$Label, $Entry, [string]$SessionsRoot)
    $lastUsed = ''
    if ($null -ne $Entry.LastWrite) {
        try { $lastUsed = ([datetime]$Entry.LastWrite).ToString('yyyy-MM-dd') } catch { $lastUsed = '' }
    }
    Write-Host ($Label + ' ' + $Entry.Relative + ' (' + $Entry.Sessions + ' sessions, last used ' +
        $lastUsed + ')')
    $titles = @(Get-RecentSessionTitles -Dir (Join-Path $SessionsRoot $Entry.Relative) -Count 3)
    if ($titles.Count -eq 0) {
        Write-Host '      (no titles)'
        return
    }
    foreach ($title in $titles) {
        if ($title.Length -gt 70) { $title = $title.Substring(0, 67) + '...' }
        Write-Host ('      - ' + $title)
    }
}

function Read-AccountChoice {
    # Wrapper so tests can mock the prompt instead of waiting for input.
    param([string]$Prompt)
    return (Read-Host $Prompt)
}

function Read-SavedChoice {
    # The first two non-empty trimmed lines of a saved choice file, or $null when unusable.
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    try {
        $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop |
            Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
            ForEach-Object { $_.Trim() })
    }
    catch {
        return $null
    }
    if ($lines.Count -lt 2) { return $null }
    return @($lines[0], $lines[1])
}

function Select-AccountPair {
    # Pick two of the found accounts: a saved valid choice, the interactive picker, or $null.
    param(
        $Found,
        [string]$SessionsRoot,
        [string]$ChoiceFile,
        [switch]$Reselect,
        [switch]$NoPrompt,
        [switch]$WhatIf
    )
    $found = @($Found)
    if (-not $Reselect) {
        $saved = Read-SavedChoice -Path $ChoiceFile
        if ($null -ne $saved) {
            $relatives = @($found | ForEach-Object { [string]$_.Relative })
            if (($saved[0] -ne $saved[1]) -and ($relatives -contains $saved[0]) -and
                ($relatives -contains $saved[1])) {
                Write-Host 'Using your saved choice (run with -Reselect to change it):'
                return @($saved[0], $saved[1])
            }
        }
    }
    if ($NoPrompt) { return $null }

    Write-Host ('Found ' + $found.Count + ' accounts with Code sessions:')
    for ($i = 0; $i -lt $found.Count; $i++) {
        Write-AccountSummary -Label ('[' + ($i + 1) + ']') -Entry $found[$i] -SessionsRoot $SessionsRoot
    }

    $first = $null
    $second = $null
    for ($attempt = 1; $attempt -le 3; $attempt++) {
        $answer = Read-AccountChoice -Prompt 'Type the two numbers to sync, e.g. 1 3'
        $numbers = @()
        if ($null -ne $answer) {
            $numbers = @(([string]$answer) -split '[,\s]+' | Where-Object { $_ -ne '' })
        }
        $valid = $false
        if ($numbers.Count -eq 2) {
            $n1 = 0
            $n2 = 0
            if ([int]::TryParse($numbers[0], [ref]$n1) -and [int]::TryParse($numbers[1], [ref]$n2)) {
                if (($n1 -ge 1) -and ($n1 -le $found.Count) -and ($n2 -ge 1) -and
                    ($n2 -le $found.Count) -and ($n1 -ne $n2)) {
                    $valid = $true
                    $first = $found[$n1 - 1].Relative
                    $second = $found[$n2 - 1].Relative
                }
            }
        }
        if ($valid) { break }
        Write-Host ('Please type two different numbers between 1 and ' + $found.Count + '.')
    }
    if ($null -eq $first) { return $null }

    if ($WhatIf) {
        Write-Host 'Dry run: choice not saved.'
    }
    else {
        $parent = Split-Path -Parent $ChoiceFile
        if (-not [string]::IsNullOrWhiteSpace($parent) -and
            (-not (Test-Path -LiteralPath $parent -PathType Container))) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $utf8NoBom = New-Object System.Text.UTF8Encoding $false
        [IO.File]::WriteAllText($ChoiceFile, ($first + "`n" + $second + "`n"), $utf8NoBom)
        Write-Host 'Saved. Next time these two are used automatically.'
    }
    return @($first, $second)
}

# Dot-sourcing (tests) only defines the helpers above; a normal run does the sync.
if ($MyInvocation.InvocationName -ne '.') {
    if (Test-ClaudeRunning -Name $GuardProcessName) {
        Write-Host ('Claude is running (Desktop or CLI). Quit it fully, including the tray icon ' +
            'and any CLI windows, then run this again.') -ForegroundColor Yellow
        exit 1
    }

    $SessionsRoot = Resolve-SessionsRoot -Path $SessionsRoot
    if ([string]::IsNullOrWhiteSpace($SessionsRoot) -or
        (-not (Test-Path -LiteralPath $SessionsRoot -PathType Container))) {
        Write-Host ('Claude Desktop data folder not found. Is the Claude Desktop app (Microsoft Store / MSIX ' +
            'version) installed and has the Code tab been used? Or pass -SessionsRoot.') -ForegroundColor Red
        exit 1
    }

    if ([string]::IsNullOrWhiteSpace($ChoiceFile)) {
        $ChoiceFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'accounts.txt'
    }

    $accountAGiven = -not [string]::IsNullOrWhiteSpace($AccountA)
    $accountBGiven = -not [string]::IsNullOrWhiteSpace($AccountB)
    if ($accountAGiven -ne $accountBGiven) {
        Write-Host 'Pass both -AccountA and -AccountB, or neither.' -ForegroundColor Red
        exit 1
    }
    if (-not $accountAGiven) {
        $found = @(Find-AccountFolders -SessionsRoot $SessionsRoot)
        if ($found.Count -eq 2) {
            $AccountA = $found[0].Relative
            $AccountB = $found[1].Relative
            Write-AccountSummary -Label 'Account A:' -Entry $found[0] -SessionsRoot $SessionsRoot
            Write-AccountSummary -Label 'Account B:' -Entry $found[1] -SessionsRoot $SessionsRoot
        }
        elseif ($found.Count -lt 2) {
            Write-Host ('Found ' + $found.Count + ' account(s) with Code sessions; need 2. Sign in to the other ' +
                'account in Claude Desktop, open the Code tab once, quit Claude, then run this again.') -ForegroundColor Red
            exit 1
        }
        else {
            $pair = Select-AccountPair -Found $found -SessionsRoot $SessionsRoot `
                -ChoiceFile $ChoiceFile -Reselect:$Reselect -NoPrompt:$NoPrompt -WhatIf:$WhatIf
            if ($null -eq $pair) {
                Write-Host ('Found ' + $found.Count + ' accounts with Code sessions:') -ForegroundColor Red
                for ($i = 0; $i -lt $found.Count; $i++) {
                    Write-AccountSummary -Label ('[' + ($i + 1) + ']') -Entry $found[$i] `
                        -SessionsRoot $SessionsRoot
                }
                Write-Host ('Pass the two you want as -AccountA and -AccountB, or run without ' +
                    '-NoPrompt to pick.') -ForegroundColor Red
                exit 1
            }
            $AccountA = $pair[0]
            $AccountB = $pair[1]
            $entryA = @($found | Where-Object { $_.Relative -eq $AccountA })[0]
            $entryB = @($found | Where-Object { $_.Relative -eq $AccountB })[0]
            Write-AccountSummary -Label 'Account A:' -Entry $entryA -SessionsRoot $SessionsRoot
            Write-AccountSummary -Label 'Account B:' -Entry $entryB -SessionsRoot $SessionsRoot
        }
    }

    $dirA = Join-Path $SessionsRoot $AccountA
    $dirB = Join-Path $SessionsRoot $AccountB
    $missingPaths = @()
    if (-not (Test-Path -LiteralPath $dirA -PathType Container)) { $missingPaths += $dirA }
    if (-not (Test-Path -LiteralPath $dirB -PathType Container)) { $missingPaths += $dirB }
    if ($missingPaths.Count -gt 0) {
        foreach ($missingPath in $missingPaths) {
            Write-Host ("Missing account folder: '" + $missingPath + "'.") -ForegroundColor Red
        }
        exit 1
    }

    if ($accountAGiven) {
        foreach ($relative in @($AccountA, $AccountB)) {
            $dir = Join-Path $SessionsRoot $relative
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
            $label = 'Account B:'
            if ($relative -eq $AccountA) { $label = 'Account A:' }
            $sessions = @(Get-ChildItem -LiteralPath $dir -File -Filter 'local_*.json' `
                -ErrorAction SilentlyContinue)
            $entry = [pscustomobject]@{
                Relative  = $relative
                Sessions  = $sessions.Count
                LastWrite = (Get-Item -LiteralPath $dir).LastWriteTime
            }
            Write-AccountSummary -Label $label -Entry $entry -SessionsRoot $SessionsRoot
        }
    }

    $syncFailed = $false
    try {
        $result = Invoke-SessionSync -DirA $dirA -DirB $dirB -WhatIf:$WhatIf

        Write-SyncDirection -Header 'Account A -> B' -Items @($result.AtoB)
        Write-SyncDirection -Header 'Account B -> A' -Items @($result.BtoA)

        Write-Host ('Archived IDs added A -> B: ' + $result.ArchivedAddedToB)
        Write-Host ('Archived IDs added B -> A: ' + $result.ArchivedAddedToA)

        if ($Refresh) {
            $refreshed = Invoke-SessionRefresh -DirA $dirA -DirB $dirB -WhatIf:$WhatIf
            if ($refreshed.Count -eq 0) {
                Write-Host 'No sessions needed a refresh.'
            }
            else {
                $prefix = 'Refreshed'
                if ($WhatIf) { $prefix = 'Would refresh' }
                foreach ($item in $refreshed) {
                    Write-Host ($prefix + ' ' + $item.Name + ': ' + $item.TargetTurns + ' -> ' +
                        $item.SourceTurns + ' turns')
                }
            }
        }

        if ($WhatIf) {
            Write-Host 'Dry run: nothing was changed.'
        }
        else {
            Write-Host 'Done. Start Claude Desktop again.' -ForegroundColor Green
        }
    }
    catch {
        Write-Host ('Sync failed: ' + $_.Exception.Message) -ForegroundColor Red
        $syncFailed = $true
    }

    if ($syncFailed) { exit 2 }
    exit 0
}
