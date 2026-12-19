<#
  MDA go-service 一鍵同步工具 (Windows PowerShell 5.1) — fork 嵌入版
  用途：偵測已安裝 MDA 版本 -> 對應 Git tag -> 重編 Version="dev" 的 go-service.exe
        -> 備份官方檔 -> 替換 -> membership 測試 + 啟動驗證
  特性：不常駐、不建立排程、不強制結束 MDA；go-service.exe 運行中會中止操作。
        若安裝目錄內的 go-service.exe 已是 fork CI 產出的 dev 版本（不含官方版本字串），
        只做啟動驗證並記錄狀態，不重新編譯。
  由 MDA-fork release 一併打包，sync-fork-release.ps1 更新後會自動呼叫。
#>
[CmdletBinding()]
param(
    [string]$InstallRoot = 'E:\Macro\MDA',
    [string]$SourceRoot = 'E:\Macro\MDA-src',
    [string]$RepoUrl = 'https://github.com/1204244136/MDA.git',
    [string]$GoExe = 'E:\Go\bin\go.exe',
    [string]$Gopath = 'E:\Go\path',
    [string]$GoProxy = 'https://goproxy.cn,https://proxy.golang.org,direct',
    [string]$StatePath = '',
    [int]$SmokeWaitMs = 6000,
    [switch]$CheckOnly
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

# ===================== 設定 =====================
$Config = @{
    InstallRoot = $InstallRoot
    SourceRoot  = $SourceRoot
    RepoUrl     = $RepoUrl
    GoExe       = $GoExe
    Gopath      = $Gopath
    GoProxy     = $GoProxy
    StatePath   = $StatePath
    SmokeWaitMs = $SmokeWaitMs
}

# ===================== 工具函式 =====================
function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERROR')][string]$Level = 'INFO'
    )
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'OK'    { Write-Host $line -ForegroundColor Green }
        'WARN'  { Write-Host $line -ForegroundColor Yellow }
        'ERROR' { Write-Host $line -ForegroundColor Red }
        default { Write-Host $line }
    }
}

function Invoke-External {
    param(
        [string]$FilePath,
        [string[]]$Arguments,
        [string]$WorkingDirectory
    )
    Write-Log ("執行: {0} {1}" -f $FilePath, ($Arguments -join ' '))
    $p = Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -Wait -PassThru -NoNewWindow
    if ($p.ExitCode -ne 0) {
        throw ("指令失敗 (exit {0}): {1} {2}" -f $p.ExitCode, $FilePath, ($Arguments -join ' '))
    }
    return $p.ExitCode
}

function Invoke-GitCapture {
    param([string[]]$Arguments)
    $out = & $script:GitExe @Arguments 2>$null
    if ($LASTEXITCODE -ne 0) { return @() }
    return @($out)
}

function Get-MdaVersion {
    param([string]$InterfacePath)
    $text = [System.IO.File]::ReadAllText($InterfacePath)
    $m = [regex]::Match($text, '"version"\s*:\s*"(v\d+\.\d+\.\d+)"')
    if (-not $m.Success) { throw "無法從 interface.json 解析版本：$InterfacePath" }
    return $m.Groups[1].Value
}

function Resolve-InstallRoot {
    param([string]$Preferred)
    if (Test-Path (Join-Path $Preferred 'interface.json')) { return $Preferred }
    $parent = Split-Path $Preferred -Parent
    $candidates = @(Get-ChildItem -Path $parent -Directory -Filter 'MDA-win-x86_64-*' -ErrorAction SilentlyContinue |
        Where-Object { Test-Path (Join-Path $_.FullName 'interface.json') } |
        Sort-Object LastWriteTime -Descending)
    if ($candidates.Count -eq 0) { throw "找不到 MDA 安裝目錄（已嘗試 $Preferred）" }
    return $candidates[0].FullName
}

function Resolve-GoExe {
    param([string]$Preferred)
    if (Test-Path $Preferred) { return $Preferred }
    $cmd = Get-Command go -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    throw "找不到 Go 工具鏈（已嘗試 $Preferred）"
}

function Get-FileSha256 {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return '' }
    return (Get-FileHash -Path $Path -Algorithm SHA256).Hash
}

function Test-DebugBinary {
    param([string]$Path, [string]$OfficialVersion)
    $ascii = [System.Text.Encoding]::ASCII.GetString([System.IO.File]::ReadAllBytes($Path))
    $res = [pscustomobject]@{
        HasDev            = ($ascii.IndexOf('dev') -ge 0)
        HasOfficialString = ($ascii.IndexOf($OfficialVersion) -ge 0)
    }
    return $res
}

function Assert-NoGoServiceRunning {
    $running = @(Get-Process -Name 'go-service' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        $ids = ($running | ForEach-Object { $_.Id }) -join ', '
        throw "偵測到 go-service.exe 正在運行 (PID: $ids)。請先結束 MDA 任務再執行同步。"
    }
}

function Read-State {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    try { return (Get-Content -Path $Path -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null }
}

function Write-State {
    param([string]$Path, [string]$Version, [string]$Hash)
    $obj = [ordered]@{
        version        = $Version
        installed_hash = $Hash
        synced_at      = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
    }
    $json = $obj | ConvertTo-Json
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-SmokeTest {
    param([string]$InstallRoot, [string]$Version, [int]$WaitMs)
    $exe = Join-Path $InstallRoot 'agent\go-service.exe'
    $log = Join-Path $InstallRoot 'debug\go-service.log'

    $proc = Start-Process -FilePath $exe -ArgumentList ("smoke-sync-" + $Version) -WorkingDirectory $InstallRoot -PassThru -NoNewWindow
    $earlyExit = $null
    try {
        Start-Sleep -Milliseconds $WaitMs
        if ($proc.HasExited) { $earlyExit = $proc.ExitCode }
    } finally {
        try { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue } catch { }
    }
    if ($null -ne $earlyExit) { throw ("go-service 啟動後立即結束 (exit {0})" -f $earlyExit) }

    Start-Sleep -Milliseconds 800
    if (-not (Test-Path $log)) { throw "找不到啟動驗證日誌：$log" }
    $tail = (Get-Content -Path $log -Tail 20) -join "`n"
    if ($tail -notmatch '"version":"dev"') { throw '日誌未顯示 version=dev，debug 後門未生效' }
    if ($tail -notmatch 'Agent server started') { throw '日誌未顯示 agent server 啟動成功' }
    return $true
}

# ===================== 主流程 =====================
function Invoke-Sync {
    param([hashtable]$Config, [switch]$CheckOnly)

    $install   = Resolve-InstallRoot $Config.InstallRoot
    $interface = Join-Path $install 'interface.json'
    $target    = Join-Path $install 'agent\go-service.exe'
    $version   = Get-MdaVersion $interface

    if ([string]::IsNullOrWhiteSpace($Config.StatePath)) {
        $Config.StatePath = Join-Path $install 'sync-mda-go-service.state.json'
    }

    Write-Log ("已安裝 MDA 版本：{0}" -f $version) 'OK'
    Write-Log ("安裝目錄：{0}" -f $install)

    if (-not (Test-Path $target)) { throw "找不到 go-service.exe：$target" }

    $currentHash = Get-FileSha256 $target
    $state       = Read-State $Config.StatePath
    $binary      = Test-DebugBinary $target $version

    $inSync = $false
    if ($null -ne $state -and $state.version -eq $version -and $state.installed_hash -eq $currentHash -and $currentHash -ne '') {
        $inSync = $true
    }
    if ($binary.HasOfficialString) { $inSync = $false }

    if ($inSync) {
        Write-Log ("已是同步版本（{0}），無需更新。" -f $version) 'OK'
        return [pscustomobject]@{ Status = 'up-to-date'; Version = $version; InstalledHash = $currentHash }
    }

    # fork CI 直接以不帶 ldflags 的方式建置 go-service（Version 保持 dev），
    # 二進位不含官方版本字串；此時只需啟動驗證，不必重編，也不需要本機 Go 工具鏈。
    if (-not $binary.HasOfficialString) {
        if ($CheckOnly) {
            Write-Log ("偵測到 dev 版本 go-service（{0}），無需重建。" -f $version) 'OK'
            return [pscustomobject]@{ Status = 'up-to-date'; Version = $version; InstalledHash = $currentHash }
        }
        Assert-NoGoServiceRunning
        try {
            Invoke-SmokeTest -InstallRoot $install -Version $version -WaitMs $Config.SmokeWaitMs
            $verifiedHash = Get-FileSha256 $target
            Write-State -Path $Config.StatePath -Version $version -Hash $verifiedHash
            Write-Log ("dev 版本 go-service 啟動驗證通過（{0}），無需重建。" -f $version) 'OK'
            return [pscustomobject]@{ Status = 'verified'; Version = $version; InstalledHash = $verifiedHash }
        } catch {
            Write-Log ("dev 版本啟動驗證失敗，改為從源碼重建：{0}" -f $_.Exception.Message) 'WARN'
        }
    }

    if ($CheckOnly) {
        Write-Log ("偵測到需要同步（{0}），目前為僅檢查模式。" -f $version) 'WARN'
        return [pscustomobject]@{ Status = 'needs-sync'; Version = $version; InstalledHash = $currentHash }
    }

    Assert-NoGoServiceRunning

    # ---- 源碼 ----
    if (-not (Test-Path (Join-Path $Config.SourceRoot '.git'))) {
        Write-Log ("源碼倉庫不存在，開始 clone 至 {0}" -f $Config.SourceRoot) 'WARN'
        Invoke-External $script:GitExe @('-c', 'http.sslBackend=openssl', 'clone', $Config.RepoUrl, $Config.SourceRoot) (Split-Path $Config.SourceRoot -Parent)
    }

    Write-Log '更新遠端 tags...'
    Invoke-External $script:GitExe @('-c', 'http.sslBackend=openssl', '-C', $Config.SourceRoot, 'fetch', '--tags', '--depth=400', 'origin') $Config.SourceRoot

    $tags = Invoke-GitCapture @('-C', $Config.SourceRoot, 'tag', '--list', $version)
    if ($tags.Count -eq 0) {
        Write-Log ("本地缺少 tag {0}，嘗試單獨抓取" -f $version) 'WARN'
        Invoke-External $script:GitExe @('-c', 'http.sslBackend=openssl', '-C', $Config.SourceRoot, 'fetch', '--depth=1', 'origin', ("refs/tags/{0}:refs/tags/{0}" -f $version)) $Config.SourceRoot
        $tags = Invoke-GitCapture @('-C', $Config.SourceRoot, 'tag', '--list', $version)
        if ($tags.Count -eq 0) { throw ("遠端找不到對應 tag：{0}" -f $version) }
    }

    try {
        Invoke-External $script:GitExe @('-C', $Config.SourceRoot, 'checkout', $version) $Config.SourceRoot
    } catch {
        throw ("切換源碼版本失敗。若源碼目錄有本機修改，請先處理再重試：{0}`n原始訊息：{1}" -f $Config.SourceRoot, $_.Exception.Message)
    }

    $head = (Invoke-GitCapture @('-C', $Config.SourceRoot, 'rev-parse', 'HEAD') | Select-Object -First 1)
    $tagCommit = (Invoke-GitCapture @('-C', $Config.SourceRoot, 'rev-parse', ("{0}^{{commit}}" -f $version)) | Select-Object -First 1)
    if ($head -ne $tagCommit) { throw ("checkout 後 HEAD 與 tag {0} 不一致" -f $version) }
    Write-Log ("源碼已切換：{0} ({1})" -f $version, $head.Substring(0, 7)) 'OK'

    # ---- 編譯（不帶 ldflags，Version 保持 dev）----
    $buildDir = Join-Path $Config.SourceRoot 'agent\go-service'
    if (-not (Test-Path (Join-Path $buildDir 'go.mod'))) { throw "找不到 go-service 源碼目錄：$buildDir" }

    $goExe = Resolve-GoExe $Config.GoExe
    Write-Log ("使用 Go：{0}" -f $goExe)

    $oldGopath = $env:GOPATH
    $oldGoproxy = $env:GOPROXY
    $oldGomodcache = $env:GOMODCACHE
    $oldGoflags = $env:GOFLAGS
    $oldPath = $env:PATH
    try {
        $env:GOPATH = $Config.Gopath
        $env:GOMODCACHE = Join-Path $Config.Gopath 'pkg\mod'
        # GOPROXY=off 會讓新 tag 升級 maa-framework-go 版本時直接失敗；這裡保留可回退的代理鏈，
        # 模組已在本地快取時不會產生任何網路請求。
        $env:GOPROXY = $Config.GoProxy
        $env:GOFLAGS = $null
        $env:PATH = (Split-Path $goExe -Parent) + ';' + $env:PATH
        Invoke-External $goExe @('build', '-o', 'go-service.exe', '.') $buildDir
        Write-Log '編譯完成，執行 membership 測試...'
        Invoke-External $goExe @('test', './taskersink/membership/...') $buildDir
    } finally {
        $env:GOPATH = $oldGopath
        $env:GOPROXY = $oldGoproxy
        $env:GOMODCACHE = $oldGomodcache
        $env:GOFLAGS = $oldGoflags
        $env:PATH = $oldPath
    }

    $built = Join-Path $buildDir 'go-service.exe'
    if (-not (Test-Path $built)) { throw '編譯未產生 go-service.exe' }
    $builtInfo = Test-DebugBinary $built $version
    if ($builtInfo.HasOfficialString) { throw ("編譯產物含官方版本字串 {0}，可能誤用 ldflags" -f $version) }
    Write-Log ("編譯產物：{0:N0} bytes" -f (Get-Item $built).Length) 'OK'

    # ---- 備份 + 替換 ----
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $backup = Join-Path $env:TEMP ("go-service-official-{0}-{1}.exe" -f $version, $stamp)
    Copy-Item $target $backup -Force
    Write-Log ("官方檔已備份：{0}" -f $backup) 'OK'

    Copy-Item $built $target -Force
    Write-Log '已替換安裝目錄 go-service.exe，開始啟動驗證...'

    try {
        Invoke-SmokeTest -InstallRoot $install -Version $version -WaitMs $Config.SmokeWaitMs
    } catch {
        Copy-Item $backup $target -Force
        Write-Log '啟動驗證失敗，已還原官方檔。' 'ERROR'
        throw
    }

    $newHash = Get-FileSha256 $target
    Write-State -Path $Config.StatePath -Version $version -Hash $newHash

    $left = @(Get-Process -Name 'go-service' -ErrorAction SilentlyContinue)
    if ($left.Count -gt 0) {
        Write-Log ("警告：仍有 go-service 進程 (PID {0})" -f (($left | ForEach-Object { $_.Id }) -join ', ')) 'WARN'
    }

    Write-Log ("同步完成：{0}" -f $version) 'OK'
    return [pscustomobject]@{ Status = 'updated'; Version = $version; BackupPath = $backup; InstalledHash = $newHash }
}

# ===================== 進入點 =====================
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
if (-not $gitCmd) { Write-Log '找不到 git，請先安裝 Git 並加入 PATH' 'ERROR'; exit 1 }
$script:GitExe = $gitCmd.Source

Write-Host ''
Write-Log '===== MDA go-service 一鍵同步 ====='

try {
    $result = Invoke-Sync -Config $Config -CheckOnly:$CheckOnly
    Write-Host ''
    switch ($result.Status) {
        'up-to-date' {
            Write-Log ("結果：已是最新同步版本 {0}" -f $result.Version) 'OK'
        }
        'verified' {
            Write-Log ("結果：已驗證 dev 版本 go-service {0}" -f $result.Version) 'OK'
            Write-Log ("SHA256：{0}" -f $result.InstalledHash)
        }
        'needs-sync' {
            Write-Log ("結果：需要同步 {0}（僅檢查，未變更檔案）" -f $result.Version) 'WARN'
        }
        'updated' {
            Write-Log ("結果：已同步 {0}" -f $result.Version) 'OK'
            Write-Log ("官方檔備份：{0}" -f $result.BackupPath)
            Write-Log ("SHA256：{0}" -f $result.InstalledHash)
            Write-Log '請重新啟動 MDA 後再開始任務。' 'WARN'
        }
    }
    exit 0
} catch {
    Write-Host ''
    Write-Log ("同步失敗：{0}" -f $_.Exception.Message) 'ERROR'
    exit 1
}
