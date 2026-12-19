<#
.SYNOPSIS
    Cleanly shut down MuMu Player 12, ADB, and lingering emulator processes before launching Apex Legends (EAC).
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Continue"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Write-Info {
    param([string]$Msg, [string]$Color = "White")
    Write-Host ("[{0}] {1}" -f (Get-Date -Format "HH:mm:ss"), $Msg) -ForegroundColor $Color
}

Write-Info "===== 清理 MuMu 12 / ADB 背景進程（為 Apex Legends 做好零衝突準備）=====" "Cyan"

# 1. Gracefully shutdown all MuMu VMs via MuMuManager.exe if present
$mgrCandidates = @(
    "E:\Program Files\Netease\MuMuPlayer\nx_main\MuMuManager.exe",
    "E:\Program Files\Netease\MuMu Player 12\nx_main\MuMuManager.exe",
    "E:\Program Files\Netease\MuMu Player 12\shell\MuMuManager.exe",
    "E:\Program Files\Netease\MuMuPlayer-12.0\shell\MuMuManager.exe",
    "E:\Program Files\Netease\MuMuPlayerGlobal-12.0\shell\MuMuManager.exe",
    "D:\Program Files\Netease\MuMuPlayer\nx_main\MuMuManager.exe",
    "D:\Program Files\Netease\MuMu Player 12\shell\MuMuManager.exe",
    "C:\Program Files\Netease\MuMuPlayer\nx_main\MuMuManager.exe",
    "C:\Program Files\Netease\MuMu Player 12\shell\MuMuManager.exe"
)
$mgr = $mgrCandidates | Where-Object { Test-Path $_ } | Select-Object -First 1
if ($mgr) {
    Write-Info "透過 MuMuManager 正常關閉所有模擬器實例..."
    & $mgr control -v all shutdown 2>$null | Out-Null
    Start-Sleep -Seconds 3
}

# 2. Stop ADB server
Get-Process -Name "adb","adb_server" -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Info ("結束進程：{0} (PID {1})" -f $_.Name, $_.Id) "Yellow"
    Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
}

# 3. Stop any lingering MuMu / Nemu processes
$procPatterns = @("MuMu*", "Nemu*", "NemuPlayer*", "NemuHeadless*", "MuMuVMM*", "MuMuNx*")
foreach ($pat in $procPatterns) {
    Get-Process -Name $pat -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Info ("結束模擬器殘留進程：{0} (PID {1})" -f $_.Name, $_.Id) "Yellow"
        Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue
    }
}

# 4. Also check ACE-BASE / ACE-ADVT (if PC NIKKE was previously run)
foreach ($svc in @("ACE-BASE", "ACE-ADVT")) {
    $q = (sc.exe query $svc 2>$null) -join "`n"
    if ($q -match "RUNNING") {
        Write-Info "偵測到殘留的 $svc 服務，嘗試停止（若需管理員權限請以系統管理員執行）..." "Yellow"
        sc.exe stop $svc 2>$null | Out-Null
    }
}

# 5. Verify clean state
$left = @(Get-Process | Where-Object { $_.Name -match '^(MuMu|Nemu|adb)' })
if ($left.Count -eq 0) {
    Write-Info "檢查通過：無任何 MuMu / Nemu / ADB 進程殘留，可安心啟動 Apex Legends！" "Green"
} else {
    Write-Info ("警告：仍有進程運行中：{0}" -f (($left | ForEach-Object { "$($_.Name)($($_.Id))" }) -join ", ")) "Red"
}
