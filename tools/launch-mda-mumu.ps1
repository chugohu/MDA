<#
.SYNOPSIS
    One-click true-background launcher: MuMu Player 12 (ADB) + NIKKE Android + MDA.
#>
[CmdletBinding()]
param(
    [string]$MdaDir = $PSScriptRoot,
    [int]$VmIndex = 0,
    [string]$Instance = "MuMu12 (ADB)",
    [switch]$LaunchNikke,
    [switch]$AutoRun,
    [switch]$QuitAfterRun,
    [switch]$StopMuMuAfterRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Write-Step {
    param([string]$Msg, [string]$Level = "INFO")
    Write-Host ("[{0}] [{1}] {2}" -f (Get-Date -Format "HH:mm:ss"), $Level, $Msg)
}

$setupScript = Join-Path $MdaDir "setup-mumu-adb.ps1"
$stopScript  = Join-Path $MdaDir "stop-mumu-for-apex.ps1"
$mdaExe      = Join-Path $MdaDir "MDA.exe"

if (-not (Test-Path $mdaExe)) { throw "找不到 MDA.exe：$mdaExe" }

# 1. Boot MuMu 12 and verify ADB ready (skip Maa test to keep launch fast)
Write-Step "啟動並檢查 MuMu 12 (VM #$VmIndex) 與 ADB 狀態..."
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $setupScript -MdaDir $MdaDir -VmIndex $VmIndex -SkipMaaTest
if ($LASTEXITCODE -ne 0) { throw "MuMu 12 初始化失敗 (exit $LASTEXITCODE)" }

# 2. Optionally launch NIKKE Android app inside MuMu
if ($LaunchNikke) {
    $adbExe = @(
        "E:\Program Files\Netease\MuMuPlayer\nx_main\adb.exe",
        "E:\Program Files\Netease\MuMu Player 12\nx_main\adb.exe",
        "E:\Program Files\Netease\MuMu Player 12\shell\adb.exe",
        "E:\Program Files\Netease\MuMuPlayer-12.0\shell\adb.exe",
        "E:\Program Files\Netease\MuMuPlayerGlobal-12.0\shell\adb.exe",
        "D:\Program Files\Netease\MuMuPlayer\nx_main\adb.exe",
        "D:\Program Files\Netease\MuMu Player 12\shell\adb.exe",
        "C:\Program Files\Netease\MuMuPlayer\nx_main\adb.exe",
        "C:\Program Files\Netease\MuMu Player 12\shell\adb.exe"
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1

    if ($adbExe) {
        $addr = "127.0.0.1:" + (16384 + ($VmIndex * 32))
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & $adbExe connect $addr 2>&1 | Out-Null
            $pkgs = (& $adbExe -s $addr shell pm list packages 2>&1) -join "`n"
            $pkg = @("com.gamamobi.nikke", "com.proximabeta.nikke", "com.tencent.nikke") | Where-Object { $pkgs -match [regex]::Escape($_) } | Select-Object -First 1
            if ($pkg) {
                Write-Step "在 MuMu 內啟動 NIKKE ($pkg)..."
                & $adbExe -s $addr shell monkey -p $pkg -c android.intent.category.LAUNCHER 1 2>&1 | Out-Null
                Start-Sleep -Seconds 5
            } else {
                Write-Step "MuMu 內尚未安裝 NIKKE，請先於模擬器內安裝。" "WARN"
            }
        } finally {
            $ErrorActionPreference = $prevEap
        }
    }
}

# 3. Launch MDA targeting MuMu12 (ADB)
$mdaArgs = @()
if ($AutoRun) {
    $mdaArgs += @("--autostart", "--instance", $Instance)
    if ($QuitAfterRun -or $StopMuMuAfterRun) { $mdaArgs += "--quit-after-run" }
}

Write-Step ("啟動 MDA：{0} {1}" -f $mdaExe, ($mdaArgs -join " "))
if ($StopMuMuAfterRun) {
    $p = if ($mdaArgs.Count -gt 0) {
        Start-Process -FilePath $mdaExe -ArgumentList $mdaArgs -WorkingDirectory $MdaDir -Wait -PassThru
    } else {
        Start-Process -FilePath $mdaExe -WorkingDirectory $MdaDir -Wait -PassThru
    }
    Write-Step ("MDA 已結束 (exit {0})，自動關閉 MuMu 以避免影響 Apex..." -f $p.ExitCode)
    if (Test-Path $stopScript) {
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $stopScript
    }
    exit $p.ExitCode
} else {
    if ($mdaArgs.Count -gt 0) {
        Start-Process -FilePath $mdaExe -ArgumentList $mdaArgs -WorkingDirectory $MdaDir | Out-Null
    } else {
        Start-Process -FilePath $mdaExe -WorkingDirectory $MdaDir | Out-Null
    }
}
