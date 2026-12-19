<#
.SYNOPSIS
    Safely download and install the latest AnchoredTouch Windows x86_64 release from chugohu/MDA.

.DESCRIPTION
    Downloads MDA-win-x86_64-<tag>.zip (and verifies SHA-256 when provided) from
    https://github.com/chugohu/MDA, backs up interface.json and locales, and updates
    the target MDA installation directory while strictly preserving user data
    directories (config/, history/, debug/).

.PARAMETER InstallDir
    Target MDA installation directory (default: E:\Macro\MDA).

.PARAMETER Tag
    Specific release tag to install (e.g. v1.14.12), or "latest" (default).

.PARAMETER Repo
    GitHub owner/repo hosting the fork releases (default: chugohu/MDA).

.PARAMETER DryRun
    Inspect the latest release and print planned actions without modifying InstallDir.

.PARAMETER SkipMembershipBypass
    Do not run the packaged sync-mda-go-service.ps1 after installing the release.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = "E:\Macro\MDA",
    [string]$Tag = "latest",
    [string]$Repo = "chugohu/MDA",
    [switch]$DryRun,
    [switch]$SkipMembershipBypass
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$PreserveNames = @("config", "history", "debug")

function Get-ReleaseInfo {
    param([string]$RepoName, [string]$ReleaseTag)
    $headers = @{
        "Accept"     = "application/vnd.github+json"
        "User-Agent" = "MDA-AnchoredTouch-Updater"
    }
    if ($ReleaseTag -eq "latest") {
        $uri = "https://api.github.com/repos/$RepoName/releases/latest"
    } else {
        $uri = "https://api.github.com/repos/$RepoName/releases/tags/$ReleaseTag"
    }
    return Invoke-RestMethod -Uri $uri -Headers $headers -Method Get
}

$runningMda = Get-Process -Name "MDA", "go-service" -ErrorAction SilentlyContinue
if ($runningMda -and -not $DryRun) {
    throw "MDA or go-service is currently running (PIDs: $($runningMda.Id -join ', ')). Please close MDA before updating."
}

Write-Host "Checking release '$Tag' from $Repo ..."
$release = Get-ReleaseInfo -RepoName $Repo -ReleaseTag $Tag
$resolvedTag = $release.tag_name
$zipAsset = $release.assets | Where-Object { $_.name -like "MDA-win-x86_64-*.zip" } | Select-Object -First 1
if (-not $zipAsset) {
    throw "No MDA-win-x86_64-*.zip asset found in release $resolvedTag."
}
$shaAsset = $release.assets | Where-Object { $_.name -eq "$($zipAsset.name).sha256" } | Select-Object -First 1

Write-Host "Found release: $resolvedTag"
Write-Host "Asset        : $($zipAsset.name) ($([math]::Round($zipAsset.size / 1MB, 2)) MB)"
Write-Host "Target dir   : $InstallDir"

if ($DryRun) {
    Write-Host "[DryRun] Would download $($zipAsset.browser_download_url) and update $InstallDir preserving: $($PreserveNames -join ', ')."
    exit 0
}

$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("mda-fork-update-" + [Guid]::NewGuid().ToString("N"))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null

try {
    $zipPath = Join-Path $tempRoot $zipAsset.name
    $extractDir = Join-Path $tempRoot "extracted"

    Write-Host "Downloading $($zipAsset.name) ..."
    Invoke-WebRequest -Uri $zipAsset.browser_download_url -OutFile $zipPath -UseBasicParsing

    if ($shaAsset) {
        $shaPath = Join-Path $tempRoot $shaAsset.name
        Invoke-WebRequest -Uri $shaAsset.browser_download_url -OutFile $shaPath -UseBasicParsing
        $expectedHash = ((Get-Content -Path $shaPath -Raw).Trim() -split "\s+")[0].ToLowerInvariant()
        $actualHash = (Get-FileHash -Path $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($expectedHash -ne $actualHash) {
            throw "SHA-256 mismatch! Expected $expectedHash, got $actualHash."
        }
        Write-Host "SHA-256 verified: $actualHash"
    }

    Write-Host "Extracting archive ..."
    Expand-Archive -Path $zipPath -DestinationPath $extractDir -Force

    # Sanity-check AnchoredTouch before touching InstallDir
    $newInterfacePath = Join-Path $extractDir "interface.json"
    if (-not (Test-Path $newInterfacePath)) {
        throw "Downloaded archive does not contain interface.json."
    }
    $iface = Get-Content -Path $newInterfacePath -Raw -Encoding UTF8 | ConvertFrom-Json
    $aaaCtrl = $iface.controller | Where-Object { $_.name -eq "AAA" } | Select-Object -First 1
    if (-not $aaaCtrl -or $aaaCtrl.win32.mouse -ne "AnchoredTouch") {
        throw "Safety check failed: downloaded interface.json AAA controller does not use AnchoredTouch."
    }
    Write-Host "Verified downloaded package uses AAA -> mouse=AnchoredTouch, screencap=$($aaaCtrl.win32.screencap) (version $($iface.version))."

    if (-not (Test-Path $InstallDir)) {
        New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
    } else {
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $backupDir = Join-Path $InstallDir ".update_backup_$stamp"
        New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
        foreach ($rel in @("interface.json", "locales")) {
            $src = Join-Path $InstallDir $rel
            if (Test-Path $src) {
                Copy-Item -Path $src -Destination (Join-Path $backupDir $rel) -Recurse -Force
            }
        }
        Write-Host "Backed up previous interface.json & locales to: $backupDir"
    }

    # Copy extracted files into InstallDir without touching preserved user data folders
    $items = Get-ChildItem -Path $extractDir -Force
    foreach ($item in $items) {
        if ($PreserveNames -contains $item.Name) {
            Write-Host "Skipping preserved user directory: $($item.Name)"
            continue
        }
        $dest = Join-Path $InstallDir $item.Name
        if ($item.PSIsContainer) {
            if (Test-Path $dest) {
                Remove-Item -Path $dest -Recurse -Force
            }
            Copy-Item -Path $item.FullName -Destination $dest -Recurse -Force
        } else {
            Copy-Item -Path $item.FullName -Destination $dest -Force
        }
    }

    Write-Host "Successfully updated $InstallDir to $resolvedTag (AnchoredTouch) while preserving: $($PreserveNames -join ', ')."

    if ($SkipMembershipBypass) {
        Write-Host "Skipping packaged membership-bypass sync script (-SkipMembershipBypass)."
    } else {
        # Release packages ship a dev-version go-service plus the bypass script.
        # Run it so an already-dev binary is smoke-verified (no local Go needed),
        # and a non-dev binary is rebuilt from source.
        $bypassScript = Join-Path $InstallDir "sync-mda-go-service.ps1"
        if (-not (Test-Path -LiteralPath $bypassScript)) {
            $bypassScript = Join-Path $PSScriptRoot "membership\sync-mda-go-service.ps1"
        }
        if (-not (Test-Path -LiteralPath $bypassScript)) {
            throw "Membership-bypass sync script not found in package or fork tools."
        }
        Write-Host "Running membership-bypass sync script: $bypassScript"
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $bypassScript -InstallRoot $InstallDir
        if ($LASTEXITCODE -ne 0) {
            throw "Membership-bypass sync script failed (exit $LASTEXITCODE)."
        }
    }
} finally {
    if (Test-Path $tempRoot) {
        Remove-Item -Path $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
