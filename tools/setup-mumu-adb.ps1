<#
.SYNOPSIS
    Auto-detect and configure MuMu Player 12 (v4/v5, CN/Global) + Native ADB + MaaFramework EmulatorExtras for MDA.

.DESCRIPTION
    1. Locates MuMu Player 12 installation (MuMuManager.exe & adb.exe).
    2. Configures VM index (default 0) to 1920x1080 (16:9), landscape, ADB enabled, background keep-alive.
    3. Boots the VM, waits for Android boot + ADB connection, and checks whether NIKKE Android is installed.
    4. Safely updates E:\Macro\MDA\config\mxu-MDA.json (with timestamped backup) so the "MuMu12 (ADB)"
       instance uses the "ADB" controller and the detected MuMu ADB address.
    5. Runs a live MaaFramework MaaAdbControllerCreate (EmulatorExtras) screencap verification test.
#>
[CmdletBinding()]
param(
    [string]$MdaDir = "E:\Macro\MDA",
    [int]$VmIndex = 0,
    [string]$MuMuRoot = "",
    [string]$ApkPath = "",
    [switch]$SkipBoot,
    [switch]$SkipMaaTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

function Write-Log {
    param([string]$Msg, [string]$Level = "INFO")
    $ts = Get-Date -Format "HH:mm:ss"
    $color = switch ($Level) {
        "OK"    { "Green" }
        "WARN"  { "Yellow" }
        "ERROR" { "Red" }
        default { "White" }
    }
    Write-Host "[$ts] [$Level] $Msg" -ForegroundColor $color
}

function Find-MuMuInstallation {
    param([string]$HintRoot)

    $candidates = New-Object System.Collections.Generic.List[string]
    if ($HintRoot -and (Test-Path $HintRoot)) { $candidates.Add($HintRoot) }

    # 1. Check Uninstall registry keys
    $regPaths = @(
        "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*",
        "HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*"
    )
    foreach ($rp in $regPaths) {
        Get-ItemProperty $rp -ErrorAction SilentlyContinue | ForEach-Object {
            $dnProp  = $_.PSObject.Properties["DisplayName"]
            $locProp = $_.PSObject.Properties["InstallLocation"]
            $icoProp = $_.PSObject.Properties["DisplayIcon"]
            if ($dnProp -and ("$($dnProp.Value)" -match "MuMu")) {
                if ($locProp -and $locProp.Value -and (Test-Path "$($locProp.Value)")) {
                    $candidates.Add("$($locProp.Value)")
                }
                if ($icoProp -and $icoProp.Value) {
                    $icoPath = ("$($icoProp.Value)" -split ",")[0].Trim('"')
                    if ($icoPath -and (Test-Path $icoPath)) {
                        $dir = Split-Path (Split-Path $icoPath -Parent) -Parent
                        if ($dir -and (Test-Path $dir)) { $candidates.Add($dir) }
                    }
                }
            }
        }
    }

    # 2. Scan common Netease / MuMu directories on E:, D:, C:
    $scanBases = @(
        "E:\Program Files\Netease",
        "D:\Program Files\Netease",
        "C:\Program Files\Netease",
        "E:\Netease",
        "D:\Netease",
        "E:\MuMu",
        "D:\MuMu"
    )
    foreach ($base in $scanBases) {
        if (Test-Path $base) {
            $candidates.Add($base)
            Get-ChildItem $base -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $candidates.Add($_.FullName)
            }
        }
    }

    $checked = @{}
    foreach ($root in $candidates) {
        $norm = $root.TrimEnd('\')
        if ($checked.ContainsKey($norm)) { continue }
        $checked[$norm] = $true

        # MuMu v5 (nx_main) and v4 (shell) layouts
        $mgrRelPaths = @(
            "nx_main\MuMuManager.exe",
            "shell\MuMuManager.exe",
            "MuMuManager.exe"
        )
        $mgrPath = $null
        foreach ($rel in $mgrRelPaths) {
            $p = Join-Path $norm $rel
            if (Test-Path $p) { $mgrPath = $p; break }
        }
        if (-not $mgrPath) { continue }

        $adbRelPaths = @(
            "nx_main\adb.exe",
            "shell\adb.exe",
            "vmonitor\bin\adb_server.exe",
            "adb.exe"
        )
        $adbPath = $null
        foreach ($rel in $adbRelPaths) {
            $p = Join-Path $norm $rel
            if (Test-Path $p) { $adbPath = $p; break }
        }
        if (-not $adbPath) {
            $foundAdb = Get-ChildItem $norm -Recurse -Filter "adb.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($foundAdb) { $adbPath = $foundAdb.FullName }
        }

        return [pscustomobject]@{
            RootDir     = $norm
            ManagerExe  = $mgrPath
            AdbExe      = $adbPath
            IsV5        = ($mgrPath -like "*\nx_main\*")
        }
    }
    return $null
}

function Invoke-NativeCapture {
    param([string]$Exe, [string[]]$ArgumentList)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = (& $Exe @ArgumentList 2>&1) | ForEach-Object { "$_" }
        return ($out -join "`n")
    } finally {
        $ErrorActionPreference = $prev
    }
}

function Invoke-MuMuManagerJson {
    param([string]$ManagerExe, [string[]]$ArgumentList)
    $raw = Invoke-NativeCapture -Exe $ManagerExe -ArgumentList $ArgumentList
    try {
        return ($raw | ConvertFrom-Json)
    } catch {
        return [pscustomobject]@{ raw = $raw }
    }
}

function Update-MxuAdbConfig {
    param(
        [string]$MdaRoot,
        [string]$AdbAddress,
        [string]$DeviceName
    )
    $running = Get-Process -Name "MDA", "go-service" -ErrorAction SilentlyContinue
    if ($running) {
        throw "偵測到 MDA.exe 或 go-service.exe 正在運行，請先關閉 MDA 再更新設定檔。"
    }
    $cfgPath = Join-Path $MdaRoot "config\mxu-MDA.json"
    if (-not (Test-Path $cfgPath)) {
        Write-Log "找不到 $cfgPath，略過自動寫入 MXU 設定。" "WARN"
        return
    }

    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $bakPath = "$cfgPath.$stamp.bak"
    Copy-Item -Path $cfgPath -Destination $bakPath -Force
    Write-Log "已備份原設定檔：$bakPath" "OK"

    $py = @'
import json, pathlib, sys
cfg_path = pathlib.Path(sys.argv[1])
adb_addr = sys.argv[2]
dev_name = sys.argv[3]

data = json.loads(cfg_path.read_text(encoding="utf-8"))
instances = data.setdefault("instances", [])
target = None
for inst in instances:
    if inst.get("id") == "mumu12a" or inst.get("name") == "MuMu12 (ADB)":
        target = inst
        break

if target is None:
    target = {
        "id": "mumu12a",
        "name": "MuMu12 (ADB)",
        "controllerName": "ADB",
        "resourceName": "国际服",
        "savedDevice": {},
        "tasks": [],
    }
    instances.append(target)

target["controllerName"] = "ADB"
target["savedDevice"] = {
    "adbDeviceAddress": adb_addr,
    "adbDeviceName": dev_name,
}

cfg_path.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
print(f"UPDATED mumu12a -> controllerName=ADB, address={adb_addr}, device={dev_name}")
'@
    $py | python - $cfgPath $AdbAddress $DeviceName
    if ($LASTEXITCODE -ne 0) {
        Copy-Item -Path $bakPath -Destination $cfgPath -Force
        throw "更新 mxu-MDA.json 失敗，已自動還原備份。"
    }
}

function Test-MaaAdbEmulatorExtras {
    param(
        [string]$MdaRoot,
        [string]$AdbExe,
        [string]$AdbAddress,
        [string]$MuMuRootDir,
        [int]$Index
    )
    $outPng = Join-Path $MdaRoot "debug\mumu-adb-verify.png"
    New-Item -ItemType Directory -Path (Split-Path $outPng -Parent) -Force | Out-Null

    $py = @'
import ctypes, json, os, sys

maafw_dir, adb_exe, adb_addr, mumu_root, vm_idx, out_png = sys.argv[1:7]
os.add_dll_directory(maafw_dir)
dll = ctypes.CDLL(os.path.join(maafw_dir, "MaaFramework.dll"))

dll.MaaVersion.restype = ctypes.c_char_p
dll.MaaAdbControllerCreate.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint64, ctypes.c_uint64, ctypes.c_char_p, ctypes.c_char_p]
dll.MaaAdbControllerCreate.restype = ctypes.c_void_p
dll.MaaControllerDestroy.argtypes = [ctypes.c_void_p]
dll.MaaControllerPostConnection.argtypes = [ctypes.c_void_p]
dll.MaaControllerPostConnection.restype = ctypes.c_int64
dll.MaaControllerPostScreencap.argtypes = [ctypes.c_void_p]
dll.MaaControllerPostScreencap.restype = ctypes.c_int64
dll.MaaControllerWait.argtypes = [ctypes.c_void_p, ctypes.c_int64]
dll.MaaControllerWait.restype = ctypes.c_int32
dll.MaaControllerConnected.argtypes = [ctypes.c_void_p]
dll.MaaControllerConnected.restype = ctypes.c_bool
dll.MaaControllerCachedImage.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
dll.MaaControllerCachedImage.restype = ctypes.c_bool
dll.MaaImageBufferCreate.restype = ctypes.c_void_p
dll.MaaImageBufferDestroy.argtypes = [ctypes.c_void_p]
dll.MaaImageBufferWidth.argtypes = [ctypes.c_void_p]
dll.MaaImageBufferWidth.restype = ctypes.c_int32
dll.MaaImageBufferHeight.argtypes = [ctypes.c_void_p]
dll.MaaImageBufferHeight.restype = ctypes.c_int32
dll.MaaImageBufferGetEncoded.argtypes = [ctypes.c_void_p]
dll.MaaImageBufferGetEncoded.restype = ctypes.c_void_p
dll.MaaImageBufferGetEncodedSize.argtypes = [ctypes.c_void_p]
dll.MaaImageBufferGetEncodedSize.restype = ctypes.c_uint64

config_obj = {
    "extras": {
        "mumu": {
            "enable": True,
            "path": mumu_root.replace("\\", "/"),
            "index": int(vm_idx),
        }
    }
}
agent_path = os.path.join(maafw_dir, "MaaAgentBinary")
# Default: EmulatorExtras screencap (64) + EmulatorExtras input (8) with auto-fallback mask
SCREENCAP_DEFAULT = 64 | 2 | 4 | 16  # EmulatorExtras | RawByNetcat | RawWithGzip | Encode
INPUT_DEFAULT = 8 | 2 | 1            # EmulatorExtras | MiniTouch | AdbShell

ctrl = dll.MaaAdbControllerCreate(
    adb_exe.encode("utf-8"),
    adb_addr.encode("utf-8"),
    SCREENCAP_DEFAULT,
    INPUT_DEFAULT,
    json.dumps(config_obj).encode("utf-8"),
    agent_path.encode("utf-8"),
)
if not ctrl:
    print("ERROR: MaaAdbControllerCreate returned NULL")
    sys.exit(2)

try:
    cid = dll.MaaControllerPostConnection(ctrl)
    st = dll.MaaControllerWait(ctrl, cid)
    print(f"[maa-adb] version={dll.MaaVersion().decode()} connect_status={st} connected={dll.MaaControllerConnected(ctrl)}")
    if st != 3000:
        sys.exit(3)
    sid = dll.MaaControllerPostScreencap(ctrl)
    sst = dll.MaaControllerWait(ctrl, sid)
    print(f"[maa-adb] screencap_status={sst}")
    if sst != 3000:
        sys.exit(4)
    img = dll.MaaImageBufferCreate()
    try:
        if dll.MaaControllerCachedImage(ctrl, img):
            w = dll.MaaImageBufferWidth(img)
            h = dll.MaaImageBufferHeight(img)
            ptr = dll.MaaImageBufferGetEncoded(img)
            sz = dll.MaaImageBufferGetEncodedSize(img)
            if ptr and sz > 0:
                with open(out_png, "wb") as f:
                    f.write(ctypes.string_at(ptr, sz))
                print(f"[maa-adb] Saved verification screenshot {out_png} ({w}x{h}, {sz} bytes)")
            else:
                print(f"[maa-adb] Captured {w}x{h} (no encoded buffer)")
    finally:
        dll.MaaImageBufferDestroy(img)
finally:
    dll.MaaControllerDestroy(ctrl)
'@
    $py | python - (Join-Path $MdaRoot "maafw") $AdbExe $AdbAddress $MuMuRootDir $Index $outPng
    return ($LASTEXITCODE -eq 0)
}

Write-Log "===== MDA MuMu 12 + 原生 ADB 自動配置工具 ====="
$mumu = Find-MuMuInstallation -HintRoot $MuMuRoot

if (-not $mumu) {
    Write-Log "尚未偵測到已安裝的 MuMu 模擬器 12。" "WARN"
    Write-Log "建議安裝路徑：E:\Program Files\Netease\MuMu Player 12（C 槽剩餘空間較小，建議裝在 E 槽或 D 槽）" "WARN"
    Write-Log "官方下載頁（國際版，內建 Google Play）：https://www.mumuplayer.com/" "INFO"
    Write-Log "官方下載頁（陸版）：https://mumu.163.com/" "INFO"
    Write-Log "仍會先修正 mxu-MDA.json 的 MuMu12 (ADB) 實例控制器為 ADB..." "INFO"
    Update-MxuAdbConfig -MdaRoot $MdaDir -AdbAddress "127.0.0.1:16384" -DeviceName "MuMu12"
    Write-Log "安裝完 MuMu 12 後，重新執行本腳本即可自動完成 16:9 解析度、背景保活、ADB 連線與 MaaFramework 實測驗證！" "OK"
    exit 0
}

Write-Log ("找到 MuMu 12：{0}" -f $mumu.RootDir) "OK"
Write-Log ("  MuMuManager: {0}" -f $mumu.ManagerExe)
Write-Log ("  ADB        : {0}" -f $mumu.AdbExe)

# Configure VM settings for MDA (1920x1080 16:9, background keep-alive, no quit popup)
Write-Log ("配置 MuMu 實例 #{0}（1920x1080 / 16:9 / 60FPS / 背景保活）..." -f $VmIndex)
$settingPairs = @(
    @("app_keptlive", "true"),
    @("keep_alive", "true"),
    @("background_keepalive", "true"),
    @("dynamic_adjust_frame_rate", "false"),
    @("max_frame_rate", "60"),
    @("quit_confirm", "false"),
    @("force_discrete_graphics", "true"),
    @("resolution_mode", "tablet.1")
)
foreach ($kv in $settingPairs) {
    try {
        $null = Invoke-NativeCapture -Exe $mumu.ManagerExe -ArgumentList @("setting", "-v", "$VmIndex", "-k", $kv[0], "-val", $kv[1])
    } catch { }
}
Write-Log "已套用建議模擬器設定（不支援的鍵名已自動略過）。" "OK"

$adbHost = "127.0.0.1"
$adbPort = 16384 + ($VmIndex * 32)
$devName = "Android Device-MuMuPlayer v5+"

if (-not $SkipBoot) {
    $info = Invoke-MuMuManagerJson -ManagerExe $mumu.ManagerExe -ArgumentList @("info", "-v", "$VmIndex")
    if ($info.PSObject.Properties["$VmIndex"]) { $info = $info."$VmIndex" }
    $isRunning = ($null -ne $info.PSObject.Properties["is_process_started"] -and $info.is_process_started -eq $true)
    if (-not $isRunning) {
        Write-Log ("啟動 MuMu 實例 #{0}..." -f $VmIndex)
        $null = Invoke-NativeCapture -Exe $mumu.ManagerExe -ArgumentList @("control", "-v", "$VmIndex", "launch")
    } else {
        Write-Log ("MuMu 實例 #{0} 已在運行中。" -f $VmIndex) "OK"
    }

    Write-Log "等待 MuMu 模擬器開機並取得 ADB 連接埠..."
    $deadline = (Get-Date).AddSeconds(90)
    $booted = $false
    while ((Get-Date) -lt $deadline) {
        $info = Invoke-MuMuManagerJson -ManagerExe $mumu.ManagerExe -ArgumentList @("info", "-v", "$VmIndex")
        if ($info.PSObject.Properties["$VmIndex"]) { $info = $info."$VmIndex" }
        if ($info.PSObject.Properties["adb_host_ip"] -and $info.adb_host_ip) { $adbHost = "$($info.adb_host_ip)" }
        if ($info.PSObject.Properties["adb_port"] -and $info.adb_port) { $adbPort = [int]$info.adb_port }
        if ($info.PSObject.Properties["name"] -and $info.name) {
            $suffix = if ($mumu.IsV5) { "MuMuPlayer v5+" } else { "MuMuPlayer v4" }
            $devName = "$($info.name)-$suffix"
        }

        if ($mumu.AdbExe) {
            $addr = "${adbHost}:${adbPort}"
            $null = Invoke-NativeCapture -Exe $mumu.AdbExe -ArgumentList @("connect", $addr)
            $bootProp = Invoke-NativeCapture -Exe $mumu.AdbExe -ArgumentList @("-s", $addr, "shell", "getprop", "sys.boot_completed")
            if ($bootProp.Trim() -eq "1") {
                $booted = $true
                break
            }
        }
        Start-Sleep -Seconds 2
    }

    if (-not $booted) {
        throw "等待 MuMu 模擬器開機或 ADB 連線逾時（${adbHost}:${adbPort}）。請確認 MuMu 設定中已開啟「ADB 調試」。"
    }
    $adbAddr = "${adbHost}:${adbPort}"
    Write-Log "MuMu ADB 已就緒：$adbAddr" "OK"

    # Optional APK install
    if ($ApkPath -and (Test-Path $ApkPath)) {
        Write-Log "安裝 APK：$ApkPath"
        $null = Invoke-NativeCapture -Exe $mumu.AdbExe -ArgumentList @("-s", $adbAddr, "install", "-r", $ApkPath)
    }

    # Check installed NIKKE package
    $pkgs = Invoke-NativeCapture -Exe $mumu.AdbExe -ArgumentList @("-s", $adbAddr, "shell", "pm", "list", "packages")
    $nikkePkg = $null
    foreach ($cand in @("com.gamamobi.nikke", "com.proximabeta.nikke", "com.tencent.nikke")) {
        if ($pkgs -match [regex]::Escape($cand)) { $nikkePkg = $cand; break }
    }
    if ($nikkePkg) {
        Write-Log "已偵測到 NIKKE Android 套件：$nikkePkg" "OK"
    } else {
        Write-Log "模擬器內尚未安裝 NIKKE（請透過模擬器內的 Google Play 安裝「勝利女神：妮姬」，港澳台服為 com.gamamobi.nikke / 國際服為 com.proximabeta.nikke）。" "WARN"
    }

    # Update MXU config
    Update-MxuAdbConfig -MdaRoot $MdaDir -AdbAddress $adbAddr -DeviceName $devName

    # MaaFramework EmulatorExtras verification
    if (-not $SkipMaaTest -and $mumu.AdbExe) {
        Write-Log "驗證 MaaFramework ADB + MuMu EmulatorExtras 背景截圖與控制連線..."
        $ok = Test-MaaAdbEmulatorExtras -MdaRoot $MdaDir -AdbExe $mumu.AdbExe -AdbAddress $adbAddr -MuMuRootDir $mumu.RootDir -Index $VmIndex
        if ($ok) {
            Write-Log "MaaFramework ADB + MuMu EmulatorExtras 實測通過！" "OK"
        } else {
            Write-Log "MaaFramework EmulatorExtras 驗證未通過，請檢查上列錯誤輸出。" "WARN"
        }
    }
} else {
    Update-MxuAdbConfig -MdaRoot $MdaDir -AdbAddress "${adbHost}:${adbPort}" -DeviceName $devName
}

Write-Log "===== MuMu 12 + ADB 配置完成 =====" "OK"
