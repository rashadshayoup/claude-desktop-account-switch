<#
.SYNOPSIS
  Two-way sync of Claude Desktop Code-session sidebar entries between two accounts.
.DESCRIPTION
  Copies local session files and deletion markers between two account folders under the
  Claude Desktop data directory, in both directions.

  Rules (see also README.md):
  1. Nothing in either folder is overwritten or deleted; each account keeps its own title,
     archive state and ordering.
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
  than two accounts, pass the two you want as -AccountA and -AccountB.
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
    [switch]$WhatIf,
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
    param([string]$Name = 'claude')
    return [bool](Get-Process -Name $Name -ErrorAction SilentlyContinue)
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
            Write-Host ('Account A: ' + $found[0].Relative + ' (' + $found[0].Sessions + ' sessions)')
            Write-Host ('Account B: ' + $found[1].Relative + ' (' + $found[1].Sessions + ' sessions)')
        }
        elseif ($found.Count -lt 2) {
            Write-Host ('Found ' + $found.Count + ' account(s) with Code sessions; need 2. Sign in to the other ' +
                'account in Claude Desktop, open the Code tab once, quit Claude, then run this again.') -ForegroundColor Red
            exit 1
        }
        else {
            Write-Host ('Found ' + $found.Count + ' accounts with Code sessions:') -ForegroundColor Red
            foreach ($entry in $found) {
                Write-Host ('  ' + $entry.Relative + '  ' + $entry.Sessions + ' sessions, last used ' +
                    $entry.LastWrite.ToString('yyyy-MM-dd'))
            }
            Write-Host 'Pass the two you want as -AccountA and -AccountB.' -ForegroundColor Red
            exit 1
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

    $syncFailed = $false
    try {
        $result = Invoke-SessionSync -DirA $dirA -DirB $dirB -WhatIf:$WhatIf

        Write-SyncDirection -Header 'Account A -> B' -Items @($result.AtoB)
        Write-SyncDirection -Header 'Account B -> A' -Items @($result.BtoA)

        Write-Host ('Archived IDs added A -> B: ' + $result.ArchivedAddedToB)
        Write-Host ('Archived IDs added B -> A: ' + $result.ArchivedAddedToA)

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
