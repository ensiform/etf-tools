#requires -Version 5.1
# Part of etf-tools. GPLv3; see LICENSE.
<#
.SYNOPSIS
    Simple ETF client updater.

.DESCRIPTION
    Downloads the ETF release manifest for the selected channel, verifies the
    bundle and its contents, backs up the current etf files, and installs the
    new bundle. Stable is the default; dev is opt-in.

.PARAMETER Channel
    stable or dev. If omitted, the script prompts.

.PARAMETER InstallPath
    Wolfenstein: Enemy Territory install directory. If omitted, the script
    tries common paths and then prompts.

.PARAMETER Check
    Download and verify only; do not modify the install.

.PARAMETER Yes
    Skip the install confirmation prompt.

.PARAMETER KeepBackups
    Number of recent update backups to retain. Default: 3.

.PARAMETER AllowForeignModules
    Continue even if another pak or loose file could shadow ETF cgame/ui modules.

.PARAMETER Launch
    Launch the game after a successful update.
#>
[CmdletBinding()]
param(
    [ValidateSet('stable', 'dev')]
    [string]$Channel,

    [string]$InstallPath,

    [switch]$Check,

    [switch]$Yes,

    [ValidateRange(1, 50)]
    [int]$KeepBackups = 3,

    [switch]$AllowForeignModules,

    [switch]$Launch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$ReleaseRoot = 'https://github.com/etfdevs/ETF/releases'
$Channels = @{
    stable = "$ReleaseRoot/latest/download"
    dev    = "$ReleaseRoot/download/dev"
}
$GameProcesses = @('et', 'etl', 'ete', 'ete.x64', 'etded', 'eted', 'etlded', 'ete.ded')
$SettingsDir = Join-Path $env:LOCALAPPDATA 'ETF'
$SettingsPath = Join-Path $SettingsDir 'updater.json'
$BackupRoot = Join-Path $SettingsDir 'backups'
$ScriptVersion = '0.0.0'
$VersionFile = Join-Path $PSScriptRoot 'VERSION'
if (Test-Path -LiteralPath $VersionFile) {
    $ScriptVersion = (Get-Content -LiteralPath $VersionFile -Raw).Trim()
}
$UserAgent = "etf-update/$ScriptVersion"
$LegacyPakPatterns = @(
    'zetf-*.pk3',
    'zetf_client.*.pk3',
    'zetf_client_*.pk3',
    'etf_pak6-*.pk3',
    'etf_pak6.*.pk3',
    'etf_pak6_*.pk3',
    'mp_bin.pk3'
)
$ModuleEntryPattern = '(?i)(^|/)(cgame|ui|qagame)(_.*\.(dll|so|dylib)|\.mp\..*\.(so|dylib)|_mac)$'
$LooseModulePattern = '(?i)^(cgame|ui)(_.*\.(dll|so|dylib)|\.mp\..*\.(so|dylib)|_mac)$'

function Write-Step([string]$Message) {
    Write-Host "==> $Message" -ForegroundColor Cyan
}

function Write-Info([string]$Message) {
    Write-Host "    $Message"
}

function Write-Warn([string]$Message) {
    Write-Host "WARNING: $Message" -ForegroundColor Yellow
}

function Fail([string]$Message) {
    throw $Message
}

function Get-Sha256([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Read-Settings {
    if (Test-Path -LiteralPath $SettingsPath) {
        try {
            return Get-Content -LiteralPath $SettingsPath -Raw | ConvertFrom-Json
        } catch {
            return $null
        }
    }
    return $null
}

function Save-Settings([string]$Path) {
    New-Item -ItemType Directory -Force -Path $SettingsDir | Out-Null
    [pscustomobject]@{
        installPath = $Path
        updated     = (Get-Date).ToString('o')
    } | ConvertTo-Json | Set-Content -LiteralPath $SettingsPath -Encoding UTF8
}

function Test-ETInstall([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path)) {
        return $false
    }
    foreach ($pak in @('pak0.pk3', 'pak1.pk3', 'pak2.pk3')) {
        if (-not (Test-Path -LiteralPath (Join-Path $Path "etmain\$pak"))) {
            return $false
        }
    }
    return $true
}

function Add-SteamLibraryCandidates([System.Collections.Generic.List[string]]$Candidates, [string]$SteamRoot) {
    if ([string]::IsNullOrWhiteSpace($SteamRoot)) {
        return
    }

    $roots = @($SteamRoot)
    $libraryFile = Join-Path $SteamRoot 'steamapps\libraryfolders.vdf'
    if (Test-Path -LiteralPath $libraryFile) {
        foreach ($line in Get-Content -LiteralPath $libraryFile) {
            if ($line -match '"path"\s+"(.+)"') {
                $root = $matches[1] -replace '\\\\', '\'
                if ($root -and ($roots -notcontains $root)) {
                    $roots += $root
                }
            }
        }
    }

    foreach ($root in $roots) {
        $common = Join-Path $root 'steamapps\common'
        $Candidates.Add((Join-Path $common 'Wolfenstein Enemy Territory'))
        $Candidates.Add((Join-Path $common 'Wolfenstein - Enemy Territory'))
    }
}

function Get-InstallCandidates {
    $candidates = New-Object System.Collections.Generic.List[string]

    try {
        $steam = Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam' -Name SteamPath -ErrorAction Stop
        Add-SteamLibraryCandidates $candidates $steam.SteamPath
    } catch {
        # Steam registry key not present.
    }

    foreach ($key in @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 1873030',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Steam App 1873030'
    )) {
        try {
            $app = Get-ItemProperty -Path $key -Name InstallLocation -ErrorAction Stop
            if ($app.InstallLocation) {
                $candidates.Add($app.InstallLocation)
            }
        } catch {
            # Steam uninstall key not present.
        }
    }

    foreach ($key in @(
        'HKLM:\SOFTWARE\GOG.com\Games\1126166849',
        'HKLM:\SOFTWARE\WOW6432Node\GOG.com\Games\1126166849'
    )) {
        try {
            $gog = Get-ItemProperty -Path $key -Name path -ErrorAction Stop
            if ($gog.path) {
                $candidates.Add($gog.path)
            }
        } catch {
            # GOG registry key not present.
        }
    }

    foreach ($key in @(
        'HKLM:\SOFTWARE\Activision\Wolfenstein - Enemy Territory',
        'HKLM:\SOFTWARE\WOW6432Node\Activision\Wolfenstein - Enemy Territory'
    )) {
        try {
            $legacy = Get-ItemProperty -Path $key -Name InstallPath -ErrorAction Stop
            if ($legacy.InstallPath) {
                $candidates.Add($legacy.InstallPath)
            }
        } catch {
            # Legacy Activision registry key not present.
        }
    }

    foreach ($root in @(
        'C:\Program Files (x86)\Steam\steamapps\common',
        'C:\Program Files\Steam\steamapps\common'
    )) {
        $candidates.Add((Join-Path $root 'Wolfenstein Enemy Territory'))
        $candidates.Add((Join-Path $root 'Wolfenstein - Enemy Territory'))
    }

    $candidates.Add('C:\Program Files (x86)\Wolfenstein - Enemy Territory')
    $candidates.Add('C:\Program Files\Wolfenstein - Enemy Territory')
    $candidates.Add('C:\GOG Games\Wolfenstein Enemy Territory')
    return $candidates
}

function Resolve-InstallPath([switch]$AllowMissing) {
    if (-not [string]::IsNullOrWhiteSpace($script:InstallPath)) {
        if (Test-ETInstall $script:InstallPath) {
            return $script:InstallPath
        }
        Fail "Install path does not contain etmain\pak0.pk3, pak1.pk3, and pak2.pk3: $script:InstallPath"
    }

    $settings = Read-Settings
    if ($settings -and $settings.installPath -and (Test-ETInstall $settings.installPath)) {
        return $settings.installPath
    }

    foreach ($candidate in Get-InstallCandidates) {
        if (Test-ETInstall $candidate) {
            return $candidate
        }
    }

    if ($AllowMissing) {
        return $null
    }

    Write-Warn 'Could not find a Wolfenstein: Enemy Territory install automatically.'
    while ($true) {
        $answer = Read-Host 'Enter the ET install directory (the folder containing etmain and etf)'
        if (Test-ETInstall $answer) {
            return $answer
        }
        Write-Warn 'That folder does not contain etmain\pak0.pk3, pak1.pk3, and pak2.pk3.'
    }
}

function Get-InstalledVersion([string]$Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $null
    }
    $file = Join-Path $Path 'etf\version.json'
    if (-not (Test-Path -LiteralPath $file)) {
        return $null
    }
    try {
        return Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
    } catch {
        return $null
    }
}

function Get-Manifest([string]$SelectedChannel, [switch]$AllowMissing) {
    $base = $Channels[$SelectedChannel]
    $url = "$base/manifest.json"
    Write-Step "Fetching $SelectedChannel manifest"

    try {
        $manifest = Invoke-RestMethod -Uri $url -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 60
    } catch {
        $status = $null
        if ($_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
        }
        if ($status -eq 404) {
            if ($AllowMissing) {
                return $null
            }
            Fail "No $SelectedChannel ETF release manifest was found."
        }
        Fail "Could not fetch $url`: $($_.Exception.Message)"
    }

    if (-not $manifest.release -or -not $manifest.build) {
        Fail "Manifest from $url is missing release/build metadata."
    }

    $files = @($manifest.files)
    if ($files.Count -eq 0 -or -not $files[0].name -or -not $files[0].sha256) {
        Fail "Manifest from $url does not list a bundle."
    }

    $bundle = $files | Where-Object { $_.role -eq 'bundle' } | Select-Object -First 1
    if (-not $bundle) {
        $bundle = $files[0]
    }

    return [pscustomobject]@{
        BaseUrl  = $base
        Manifest = $manifest
        Bundle   = $bundle
    }
}

function Save-VerifiedDownload([string]$Url, [string]$Path, [string]$ExpectedSha256) {
    Write-Step "Downloading $(Split-Path -Leaf $Url)"
    Invoke-WebRequest -Uri $Url -OutFile $Path -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 300

    $actual = Get-Sha256 $Path
    if ($actual -ne $ExpectedSha256.ToLowerInvariant()) {
        Fail "SHA-256 mismatch for $(Split-Path -Leaf $Url). Expected $ExpectedSha256, got $actual."
    }
}

function Expand-Bundle([string]$BundlePath, [string]$Destination) {
    New-Item -ItemType Directory -Force -Path $Destination | Out-Null
    Expand-Archive -LiteralPath $BundlePath -DestinationPath $Destination -Force
    $etfDir = Join-Path $Destination 'etf'
    if (-not (Test-Path -LiteralPath (Join-Path $etfDir 'zetf_client.pk3'))) {
        Fail 'The downloaded bundle does not contain etf\zetf_client.pk3.'
    }
    if (-not (Test-Path -LiteralPath (Join-Path $etfDir 'version.json'))) {
        Fail 'The downloaded bundle does not contain etf\version.json.'
    }
    return $etfDir
}

function Test-Content([string]$Root, $Content) {
    foreach ($entry in @($Content)) {
        if (-not $entry.path -or -not $entry.sha256) {
            continue
        }
        $relative = ($entry.path -replace '/', '\')
        $file = Join-Path $Root $relative
        if (-not (Test-Path -LiteralPath $file)) {
            return $false
        }
        if ((Get-Sha256 $file) -ne $entry.sha256.ToLowerInvariant()) {
            return $false
        }
    }
    return $true
}

function Test-ContentInStaging([string]$StagingRoot, $Content) {
    foreach ($entry in @($Content)) {
        if (-not $entry.path -or -not $entry.sha256) {
            continue
        }
        $relative = $entry.path -replace '^etf/', ''
        $relative = $relative -replace '/', '\'
        $file = Join-Path $StagingRoot $relative
        if (-not (Test-Path -LiteralPath $file)) {
            return $false
        }
        if ((Get-Sha256 $file) -ne $entry.sha256.ToLowerInvariant()) {
            return $false
        }
    }
    return $true
}

function Assert-NoGameProcess {
    $running = @(Get-Process -ErrorAction SilentlyContinue | Where-Object {
        $GameProcesses -contains $_.ProcessName.ToLowerInvariant()
    })
    if ($running.Count -gt 0) {
        $names = ($running | Select-Object -ExpandProperty ProcessName -Unique) -join ', '
        Fail "Close the game/server before updating. Running: $names"
    }
}

function Backup-And-Clean([string]$EtfDir, [string]$BackupDir, [string]$StagingEtf) {
    $filesDir = Join-Path $BackupDir 'files'
    $legacyDir = Join-Path $BackupDir 'legacy'
    New-Item -ItemType Directory -Force -Path $filesDir, $legacyDir | Out-Null

    $stagedFiles = @(Get-ChildItem -LiteralPath $StagingEtf -Recurse -File)
    foreach ($file in $stagedFiles) {
        $relative = $file.FullName.Substring($StagingEtf.Length).TrimStart('\')
        $destination = Join-Path $EtfDir $relative
        if (Test-Path -LiteralPath $destination) {
            $backupFile = Join-Path $filesDir $relative
            New-Item -ItemType Directory -Force -Path (Split-Path -Parent $backupFile) | Out-Null
            Copy-Item -LiteralPath $destination -Destination $backupFile -Force
        }
    }

    foreach ($pak in @(Get-LegacyPaks $EtfDir)) {
        Move-Item -LiteralPath $pak.FullName -Destination (Join-Path $legacyDir $pak.Name) -Force
    }

    return $filesDir
}

function Restore-Backup([string]$EtfDir, [string]$FilesDir) {
    if (-not (Test-Path -LiteralPath $FilesDir)) {
        return
    }
    foreach ($file in @(Get-ChildItem -LiteralPath $FilesDir -Recurse -File)) {
        $relative = $file.FullName.Substring($FilesDir.Length).TrimStart('\')
        $destination = Join-Path $EtfDir $relative
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $destination) | Out-Null
        Copy-Item -LiteralPath $file.FullName -Destination $destination -Force
    }
}

function Test-StableAvailable {
    $url = "$($Channels.stable)/manifest.json"
    try {
        Invoke-RestMethod -Uri $url -UseBasicParsing -Headers @{ 'User-Agent' = $UserAgent } -TimeoutSec 30 | Out-Null
        return $true
    } catch {
        $status = $null
        if ($_.Exception.Response) {
            $status = [int]$_.Exception.Response.StatusCode
        }
        if ($status -eq 404) {
            return $false
        }
        throw
    }
}

function Remove-OldBackups([int]$Keep) {
    if (-not (Test-Path -LiteralPath $BackupRoot)) {
        return
    }

    $backups = @(Get-ChildItem -LiteralPath $BackupRoot -Directory | Sort-Object Name -Descending)
    if ($backups.Count -le $Keep) {
        return
    }

    foreach ($old in @($backups | Select-Object -Skip $Keep)) {
        try {
            Remove-Item -LiteralPath $old.FullName -Recurse -Force
            Write-Info "Removed old backup: $($old.Name)"
        } catch {
            Write-Warn "Could not remove old backup $($old.FullName): $($_.Exception.Message)"
        }
    }
}

function Get-PakEntryNames([string]$Path) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [System.IO.Compression.ZipFile]::OpenRead($Path)
    try {
        return @($zip.Entries | ForEach-Object { $_.FullName })
    } finally {
        $zip.Dispose()
    }
}

function Test-PakContainsModule([string]$Path) {
    try {
        return @(Get-PakEntryNames $Path | Where-Object { $_ -match $ModuleEntryPattern }).Count -gt 0
    } catch {
        return $false
    }
}

function Test-PakContainsEntry([string]$Path, [string]$Entry) {
    try {
        return @(Get-PakEntryNames $Path | Where-Object { $_ -eq $Entry }).Count -gt 0
    } catch {
        return $false
    }
}

function Test-LegacyCandidate([string]$Name) {
    foreach ($pattern in $LegacyPakPatterns) {
        if ($Name -like $pattern) {
            return $true
        }
    }
    return $false
}

function Test-IsLegacyPak([string]$Path) {
    $name = Split-Path -Leaf $Path
    if (-not (Test-LegacyCandidate $name)) {
        return $false
    }

    if ($name -like 'etf_pak6*') {
        return Test-PakContainsEntry $Path 'pak6.dat'
    }

    return Test-PakContainsModule $Path
}

function Get-LegacyPaks([string]$EtfDir) {
    $results = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $EtfDir)) {
        return $results
    }

    foreach ($pak in @(Get-ChildItem -LiteralPath $EtfDir -Filter '*.pk3' -File -ErrorAction SilentlyContinue)) {
        if (Test-IsLegacyPak $pak.FullName) {
            $results.Add($pak)
        }
    }

    return $results
}

function Test-ManagedPak([string]$Path) {
    $name = Split-Path -Leaf $Path
    if ($name -eq 'zetf_client.pk3' -or $name -eq 'etf_pak6.pk3') {
        return $true
    }
    return Test-IsLegacyPak $Path
}

function Get-ForeignModuleOwners([string]$EtfDir) {
    $owners = New-Object System.Collections.Generic.List[object]
    if (-not (Test-Path -LiteralPath $EtfDir)) {
        return $owners
    }

    foreach ($file in @(Get-ChildItem -LiteralPath $EtfDir -File | Where-Object {
        $_.Name -match $LooseModulePattern
    })) {
        $owners.Add([pscustomobject]@{
            Source  = $file.Name
            Entries = @($file.Name)
        })
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    foreach ($pak in @(Get-ChildItem -LiteralPath $EtfDir -Filter '*.pk3' -File | Where-Object {
        -not (Test-ManagedPak $_.FullName)
    })) {
        $zip = $null
        try {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($pak.FullName)
            $entries = @($zip.Entries | Where-Object {
                $_.FullName -match $ModuleEntryPattern
            } | Select-Object -ExpandProperty FullName)
            if ($entries.Count -gt 0) {
                $owners.Add([pscustomobject]@{
                    Source  = $pak.Name
                    Entries = $entries
                })
            }
        } catch {
            Write-Warn "Could not inspect $($pak.Name): $($_.Exception.Message)"
        } finally {
            if ($zip) {
                $zip.Dispose()
            }
        }
    }

    return $owners
}

function Select-ETFChannel([string]$DetectedInstall) {
    if ($script:Channel) {
        return $script:Channel
    }

    if (-not (Test-StableAvailable)) {
        Write-Warn 'No stable ETF release is available yet; using dev.'
        return 'dev'
    }

    $installed = Get-InstalledVersion $DetectedInstall
    $default = 'stable'
    if ($installed -and $installed.release -and $installed.release -like '*-dev') {
        $default = 'dev'
    }

    Write-Host ''
    Write-Host 'Select update channel:'
    Write-Host '  1) Stable (recommended)'
    Write-Host '  2) Dev (latest master build)'

    $defaultChoice = '1'
    if ($default -eq 'dev') {
        $defaultChoice = '2'
    }
    while ($true) {
        $answer = Read-Host "Choice [$defaultChoice]"
        if ([string]::IsNullOrWhiteSpace($answer)) {
            $answer = $defaultChoice
        }
        if ($answer -eq '1') {
            return 'stable'
        }
        if ($answer -eq '2') {
            return 'dev'
        }
        Write-Warn 'Enter 1 or 2.'
    }
}

function Start-ETF([string]$Path) {
    foreach ($name in @('ete.x64.exe', 'ete.exe', 'et.exe')) {
        $candidate = Join-Path $Path $name
        if (Test-Path -LiteralPath $candidate) {
            Start-Process -FilePath $candidate -WorkingDirectory $Path -ArgumentList @('+set', 'fs_game', 'etf')
            return
        }
    }
    Write-Warn 'Could not find et.exe/ete.exe/ete.x64.exe to launch.'
}

function Show-Status($Manifest, $Installed) {
    Write-Info "Available: $($Manifest.release) (build $($Manifest.build), compat $($Manifest.compat))"
    if ($Installed) {
        Write-Info "Installed: $($Installed.release) (build $($Installed.build), compat $($Installed.compat))"
    } else {
        Write-Info 'Installed: not detected'
    }
    if ($Manifest.PSObject.Properties.Name -contains 'assets' -and $Manifest.assets.pak6) {
        Write-Info "pak6: $($Manifest.assets.pak6.release)"
    }
}

function Main {
    Write-Host ''
    Write-Host 'ETF Updater' -ForegroundColor White
    Write-Host ''

    $resolvedInstall = Resolve-InstallPath -AllowMissing:$Check
    $installed = Get-InstalledVersion $resolvedInstall
    $selectedChannel = Select-ETFChannel $resolvedInstall

    $release = Get-Manifest $selectedChannel -AllowMissing
    if (-not $release -and $selectedChannel -eq 'stable') {
        Write-Warn 'No stable ETF release is available yet; using dev.'
        $selectedChannel = 'dev'
        $release = Get-Manifest $selectedChannel
    }
    if (-not $release) {
        Fail "No ETF release manifest is available for channel '$selectedChannel'."
    }

    $manifest = $release.Manifest
    $bundle = $release.Bundle

    Write-Host ''
    Write-Step "Checking $selectedChannel channel"
    if ($resolvedInstall) {
        Write-Info "Install: $resolvedInstall"
    }
    Show-Status $manifest $installed

    if ($resolvedInstall) {
        $foreign = @(Get-ForeignModuleOwners (Join-Path $resolvedInstall 'etf'))
        if ($foreign.Count -gt 0) {
            Write-Warn 'These files may override ETF cgame/ui modules:'
            foreach ($item in $foreign) {
                Write-Warn "  $($item.Source): $($item.Entries -join ', ')"
            }
            if (-not $Check -and -not $AllowForeignModules) {
                Fail 'Remove or rename these files, or pass -AllowForeignModules.'
            }
        }
    }

    $etfDir = $null
    $legacyPaks = @()
    if ($resolvedInstall) {
        $etfDir = Join-Path $resolvedInstall 'etf'
        $legacyPaks = @(Get-LegacyPaks $etfDir)
        if ($legacyPaks.Count -gt 0) {
            Write-Warn 'Legacy ETF paks will be quarantined:'
            foreach ($pak in $legacyPaks) {
                Write-Warn "  $($pak.Name)"
            }
        }
    }

    $tempRoot = Join-Path $env:TEMP ("etf-update-" + [guid]::NewGuid().ToString('N'))
    $bundlePath = Join-Path $tempRoot $bundle.name
    $staging = Join-Path $tempRoot 'staging'

    try {
        New-Item -ItemType Directory -Force -Path $tempRoot | Out-Null
        $bundleUrl = $release.BaseUrl.TrimEnd('/') + '/' + $bundle.name
        Save-VerifiedDownload $bundleUrl $bundlePath $bundle.sha256

        $stagingEtf = Expand-Bundle $bundlePath $staging
        if (-not (Test-ContentInStaging $stagingEtf $manifest.content)) {
            Fail 'The downloaded bundle contents do not match the manifest hashes.'
        }
        Write-Info 'Bundle and content hashes verified.'

        if ($Check) {
            if ($resolvedInstall) {
                if (Test-Content $resolvedInstall $manifest.content) {
                    Write-Info 'Installed files match the manifest.'
                } else {
                    Write-Warn 'Installed files are missing or do not match the manifest.'
                }
            }
            Write-Host ''
            Write-Host 'Check complete; no files changed.' -ForegroundColor Green
            return
        }

        if ($installed -and $installed.release -eq $manifest.release -and $installed.build -eq $manifest.build -and
            $legacyPaks.Count -eq 0 -and (Test-Content $resolvedInstall $manifest.content)) {
            Write-Host ''
            Write-Host 'Already up to date.' -ForegroundColor Green
            Remove-OldBackups $KeepBackups
            return
        }

        if (-not $Yes) {
            $prompt = "Install $($manifest.release) into $resolvedInstall? [Y/n]"
            if ($legacyPaks.Count -gt 0) {
                $prompt = "Quarantine legacy paks and apply $($manifest.release) to $resolvedInstall? [Y/n]"
            }
            $answer = Read-Host $prompt
            if (-not [string]::IsNullOrWhiteSpace($answer) -and $answer -notmatch '^(?i)y') {
                Write-Host 'Cancelled.' -ForegroundColor Yellow
                return
            }
        }

        Assert-NoGameProcess
        Save-Settings $resolvedInstall

        New-Item -ItemType Directory -Force -Path $etfDir | Out-Null
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $backupDir = Join-Path $BackupRoot $stamp
        $filesDir = Backup-And-Clean $etfDir $backupDir $stagingEtf

        Write-Step "Installing $($manifest.release) into $etfDir"
        try {
            Copy-Item -Path (Join-Path $stagingEtf '*') -Destination $etfDir -Recurse -Force
            if (-not (Test-Content $resolvedInstall $manifest.content)) {
                Fail 'Installed file hashes do not match the manifest.'
            }
        } catch {
            Write-Warn "Update failed: $($_.Exception.Message)"
            Write-Step 'Rolling back'
            Restore-Backup $etfDir $filesDir
            throw
        }

        Write-Host ''
        Write-Host "Updated to $($manifest.release) (build $($manifest.build))." -ForegroundColor Green
        Write-Info "Backup: $backupDir"
        Remove-OldBackups $KeepBackups

        if ($Launch) {
            Start-ETF $resolvedInstall
        }
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

try {
    Main
} catch {
    Write-Host ''
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
