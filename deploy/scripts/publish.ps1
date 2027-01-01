<#
.SYNOPSIS
  在 Windows 開發機執行：把指定 commit 打包送到部署主機，並在主機上執行 deploy.sh。

.DESCRIPTION
  1. 用 git archive 打包（只含已提交的檔案；.env 不在 git 裡，主機上的 deploy/.env 不受影響）
  2. 在同一份打包內容的乾淨副本裡建置前端（npm ci、npm run build），打包 frontend/dist
  3. scp 到主機，解壓到 RemoteDir；前端在 deploy/web/html 原目錄裡換成新版（rsync）；寫入 REVISION
  4. ssh 到主機執行 deploy/scripts/deploy.sh <Target>

  需要 Node.js（npm）。

  需要先設好 SSH 金鑰登入（見 docs/教學_服務建置.md）。
  注意：解壓只會新增／覆寫檔案，git 裡刪掉的檔案在主機上不會被刪。

.EXAMPLE
  .\deploy\scripts\publish.ps1 -HostName nas -RemoteDir /volume1/docker/fgis -Target dev -Sudo
#>
param(
    [Parameter(Mandatory)][string]$HostName,
    [Parameter(Mandatory)][string]$RemoteDir,
    [Parameter(Mandatory)][ValidateSet('dev', 'prod')][string]$Target,
    [string]$Ref = 'HEAD',
    # 主機上的 docker 需要 sudo 時加上（Synology 等 NAS 常見）
    [switch]$Sudo,
    [switch]$Backup
)
$ErrorActionPreference = 'Stop'

# 依腳本自己的位置決定專案，不看目前所在的資料夾：從別的專案執行時，原本會打包到那個專案（踩過的坑第九節）
$repo = git -C $PSScriptRoot rev-parse --show-toplevel
if ($LASTEXITCODE -or -not $repo) { throw "找不到 fGIS 的 git 專案：$PSScriptRoot" }
$repo = $repo.Trim()
# migration 有未提交的修改就不部署：會套用已提交的舊版，而套用過的檔不能再改（踩過的坑第五節，2026-10-17 0031 就這樣被套用）
$pendingSql = git -C $repo status --porcelain -- db/migrations
if ($pendingSql) {
    throw "db/migrations 有未提交的修改，部署的會是已提交的舊版（套用後不能再改）。先提交，或還原這些修改：`n$($pendingSql -join "`n")"
}
if (git -C $repo status --porcelain) {
    Write-Warning "工作目錄有未提交的修改；部署的是已提交的 $Ref，這些修改不會帶過去。"
}
$rev = (git -C $repo rev-parse --short $Ref).Trim()

if ($Target -eq 'prod') {
    $ans = Read-Host "確定要把 $rev 部署到正式環境 $HostName？輸入 yes 繼續"
    if ($ans -ne 'yes') { Write-Host '已取消'; exit 1 }
}

$archive = "fgis-$rev.tar.gz"
$local = Join-Path $env:TEMP $archive
git -C $repo archive --format=tar.gz -o $local $Ref
if ($LASTEXITCODE) { throw 'git archive 失敗' }

# 前端：在同一個 commit 的乾淨副本裡建置，部署出去的前端一定對應 $rev（不會混進工作目錄未提交的修改）
Write-Host "==> 建置前端（$rev）"
$buildDir = Join-Path $env:TEMP "fgis-build-$rev"
# 清掉暫存建置資料夾。剛建置完時 node_modules 裡的 .node 檔會短暫被佔用（防毒掃描或建置程式還沒結束，推論），
# Remove-Item 失敗會讓整個部署停在上傳之前（2026-11-19，踩過的坑第九節）；清理不是部署的一部分，重試後仍失敗只警告
function Clear-BuildDir([string]$dir) {
    for ($i = 1; $i -le 5; $i++) {
        if (-not (Test-Path $dir)) { return $true }
        try { Remove-Item -Recurse -Force $dir -ErrorAction Stop; return $true } catch { Start-Sleep -Seconds 2 }
    }
    return -not (Test-Path $dir)
}
if (-not (Clear-BuildDir $buildDir)) {
    $buildDir = Join-Path $env:TEMP "fgis-build-$rev-$(Get-Date -Format yyyyMMddHHmmss)"
    Write-Warning "舊的暫存建置資料夾刪不掉，改用 $buildDir"
}
New-Item -ItemType Directory -Force $buildDir | Out-Null
# 只取 frontend/ 來建置：Windows 內建的 tar.exe 以 Big5 讀 git 打包的 UTF-8 檔名，
# 解到中文檔名（docs/designs/決策紀錄.md 等）就失敗「Invalid empty pathname」（踩過的坑第九節）；frontend/ 裡沒有中文檔名
$frontTar = Join-Path $env:TEMP "fgis-frontend-$rev.tar"
git -C $repo archive --format=tar -o $frontTar $Ref frontend
if ($LASTEXITCODE) { throw 'git archive（frontend）失敗' }
tar -xf $frontTar -C $buildDir
if ($LASTEXITCODE) { throw '解開前端打包檔失敗' }
Remove-Item $frontTar
Push-Location (Join-Path $buildDir 'frontend')
try {
    npm ci --no-audit --no-fund
    if ($LASTEXITCODE) { throw 'npm ci 失敗' }
    # 建置的版本寫進入口頁（<meta name="fgis-rev">）與入口的打包檔（vite.config.ts 的 buildRev）
    $env:FGIS_REV = $rev
    npm run build
    if ($LASTEXITCODE) { throw '前端建置失敗（型別檢查或打包）' }
} finally { Remove-Item Env:FGIS_REV -ErrorAction SilentlyContinue; Pop-Location }
$webArchive = "fgis-web-$rev.tar.gz"
$webLocal = Join-Path $env:TEMP $webArchive
tar -czf $webLocal -C (Join-Path $buildDir 'frontend/dist') .
if ($LASTEXITCODE) { throw '打包前端失敗' }
if (-not (Clear-BuildDir $buildDir)) { Write-Warning "暫存建置資料夾 $buildDir 刪不掉（檔案被佔用），部署照常進行；之後可手動刪除" }

Write-Host "==> 上傳 $archive、$webArchive 到 ${HostName}"
# -O：用傳統 scp 協定。新版 OpenSSH 預設走 SFTP，Synology 沒開 SFTP 時會 subsystem request failed
scp -O $local $webLocal "${HostName}:/tmp/"
if ($LASTEXITCODE) { throw 'scp 失敗' }
Remove-Item $local, $webLocal

$sudoPrefix = if ($Sudo) { 'sudo ' } else { '' }
$opt = if ($Backup) { ' --backup' } else { '' }
# 前端換成新版（舊版的檔案不留，避免殘留舊的打包檔）。在原目錄裡換內容，不要整個目錄刪掉再換：
# nginx 以 bind mount 掛這個目錄，目錄換掉後容器看到的是刪掉的舊目錄（空的），網站回 403，要等 deploy.sh 重建 nginx 才恢復；
# 部署停在 sudo 密碼時網站就一直壞著（2026-11-15，踩過的坑第五節）。先放打包檔（檔名帶雜湊），最後才換 index.html、刪舊檔。
# 第二次要 --checksum：index.html 只差雜湊檔名、長度常常相同，rsync 預設只比大小與時間會跳過（NAS 模擬實測）
$web = "$RemoteDir/deploy/web/html"
$remoteCmd = "set -e; mkdir -p '$RemoteDir'; tar -xzf '/tmp/$archive' -C '$RemoteDir'; rm -f '/tmp/$archive'; " +
    "rm -rf '$web.new'; mkdir -p '$web.new' '$web'; tar -xzf '/tmp/$webArchive' -C '$web.new'; rm -f '/tmp/$webArchive'; " +
    "rsync -a --exclude index.html '$web.new/' '$web/'; rsync -a --checksum --delete '$web.new/' '$web/'; rm -rf '$web.new'; " +
    "echo $rev > '$RemoteDir/REVISION'; ${sudoPrefix}bash '$RemoteDir/deploy/scripts/deploy.sh' $Target$opt"

Write-Host "==> 在 $HostName 執行部署（$Target）"
ssh -t $HostName $remoteCmd
if ($LASTEXITCODE) { throw "部署失敗（結束碼 $LASTEXITCODE），詳情見主機上的 deploy/logs/last-deploy.txt" }
Write-Host "==> 完成：$rev 已部署到 $HostName（$Target）"
