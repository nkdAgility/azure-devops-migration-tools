<#
.SYNOPSIS
    Gives each e2e run its own folder, including its own object-model cache, and removes it afterwards (#3418).

.DESCRIPTION
    Every run gets <root>\<item>\<run>, where:
      - <root> is AMTE2E_TEMP_ROOT when set, else D:\temp where a D: drive exists, else the system temp folder.
      - <item> is -Item, else AMTE2E_ITEM, else the number in .specify/items/current.json, else 'no-item'.
    The folder records its owners (the harness and the tool) as process id plus start time in owners.json, so a run
    that was killed is cleaned up by the next run under the same item once every owner has exited, and a reused
    process id never counts as a live owner. Folders of other items, and folders with a live owner, are never touched.
#>

$script:OwnersFile = "owners.json"

function Get-E2ETempRoot {
    if ($env:AMTE2E_TEMP_ROOT) { return $env:AMTE2E_TEMP_ROOT }
    if (Test-Path "D:\") { return "D:\temp" }
    return [IO.Path]::GetTempPath().TrimEnd('\')
}

function Get-E2EItemName {
    param([string]$Item, [string]$RepoRoot)
    if ($Item) { return $Item }
    if ($env:AMTE2E_ITEM) { return $env:AMTE2E_ITEM }
    if ($RepoRoot) {
        $current = Join-Path $RepoRoot ".specify\items\current.json"
        if (Test-Path $current) {
            try {
                $number = (Get-Content $current -Raw | ConvertFrom-Json).number
                if ($number) { return "$number" }
            } catch { }
        }
    }
    return "no-item"
}

function Get-E2EProcessStart {
    param([Parameter(Mandatory)][int]$ProcessId)
    try { return (Get-Process -Id $ProcessId -ErrorAction Stop).StartTime.ToUniversalTime().ToString("o") }
    catch { return $null }
}

function Read-E2ERunOwners {
    <# The recorded owners, one object each. Windows PowerShell 5.1 passes a JSON array on as one object, so flatten it. #>
    param([Parameter(Mandatory)][string]$Path)
    $parsed = Get-Content $Path -Raw | ConvertFrom-Json
    return @($parsed | ForEach-Object { $_ })
}

function Add-E2ERunOwner {
    <# Records a process as an owner of the run folder. #>
    param([Parameter(Mandatory)][string]$RunFolder, [Parameter(Mandatory)][int]$ProcessId)
    $start = Get-E2EProcessStart -ProcessId $ProcessId
    if (-not $start) { return }
    $path = Join-Path $RunFolder $script:OwnersFile
    $owners = @()
    if (Test-Path $path) { $owners = @(Read-E2ERunOwners -Path $path) }
    $owners += [pscustomobject]@{ pid = $ProcessId; start = $start }
    ConvertTo-Json -InputObject @($owners) | Set-Content $path -Encoding utf8
}

function Test-E2ERunOwnerAlive {
    <# True when any recorded owner is still the same process (same id and same start time). #>
    param([Parameter(Mandatory)][string]$RunFolder)
    $path = Join-Path $RunFolder $script:OwnersFile
    if (-not (Test-Path $path)) { return $true }  # Still being created, or not ours: leave it.
    try { $owners = @(Read-E2ERunOwners -Path $path) } catch { return $true }
    foreach ($o in $owners) {
        $start = Get-E2EProcessStart -ProcessId ([int]$o.pid)
        if (-not $start) { continue }
        # PowerShell 7 reads the recorded time back as a DateTime, Windows PowerShell as a string.
        # A start time that cannot be read counts as alive, as in the test assembly's TestRunCacheFolder: never delete on doubt.
        try { $recorded = if ($o.start -is [datetime]) { $o.start } else { [datetime]::Parse("$($o.start)", [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind) } }
        catch { return $true }
        $running = [datetime]::Parse($start, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        if ([Math]::Abs(($recorded.ToUniversalTime() - $running.ToUniversalTime()).TotalSeconds) -lt 1) { return $true }
    }
    return $false
}

function Remove-E2EStaleRunFolders {
    <# Deletes run folders under this item whose owners have all exited. Returns the folders removed. #>
    param([Parameter(Mandatory)][string]$ItemFolder)
    if (-not (Test-Path $ItemFolder)) { return @() }
    $removed = @()
    foreach ($dir in Get-ChildItem $ItemFolder -Directory) {
        if (Test-E2ERunOwnerAlive -RunFolder $dir.FullName) { continue }
        Remove-Item $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
        if (-not (Test-Path $dir.FullName)) { $removed += $dir.FullName }
    }
    return $removed
}

function New-E2ERunFolder {
    <# Sweeps stale run folders of the same item, then creates <root>\<item>\<run>\cache owned by this process. #>
    param([string]$Item, [string]$RepoRoot, [Parameter(Mandatory)][string]$RunId)
    $itemFolder = Join-Path (Get-E2ETempRoot) (Get-E2EItemName -Item $Item -RepoRoot $RepoRoot)
    $swept = Remove-E2EStaleRunFolders -ItemFolder $itemFolder
    $runFolder = Join-Path $itemFolder $RunId
    $cache = Join-Path $runFolder "cache"
    New-Item -ItemType Directory -Force $cache | Out-Null
    Add-E2ERunOwner -RunFolder $runFolder -ProcessId $PID
    [pscustomobject]@{ RunFolder = $runFolder; Cache = $cache; Swept = @($swept) }
}

Export-ModuleMember -Function Read-E2ERunOwners, Get-E2ETempRoot, Get-E2EItemName, Get-E2EProcessStart, Add-E2ERunOwner, Test-E2ERunOwnerAlive, Remove-E2EStaleRunFolders, New-E2ERunFolder
