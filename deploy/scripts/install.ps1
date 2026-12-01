<#
.SYNOPSIS
  Windows 的第一次安裝（從零部署；開發期程第 20 項）：檢查 Docker Desktop 與 Git Bash，再交給 install.sh。

.DESCRIPTION
  Windows 上的服務跑在 Docker Desktop（底層是 WSL 2）。部署腳本是 bash，用 Git for Windows 附的 Git Bash 執行；
  .env 的產生、專案撞名檢查、部署流程都在 install.sh，兩個平台是同一份。

  這支做的事：
    1. 檢查 Windows 是 64 位元（x86_64；PostGIS 與 GeoServer 的映像只有 amd64，ARM 的 Windows 不行）。
    2. 沒有 Docker Desktop：經你同意後用 winget 安裝（Docker.DockerDesktop）。裝完通常要重新開機、讓 Docker Desktop 完成 WSL 2 的設定，
       所以裝完就停下來，請你重開機、打開 Docker Desktop 後再執行一次。
    3. 確認 Docker Desktop 在執行、是 Linux 容器模式、有 Compose v2。
    4. 找 Git Bash（不是 C:\Windows\System32\bash.exe，那是 WSL 的）；沒有就說明怎麼裝（winget install Git.Git）。
    5. 用 Git Bash 執行 deploy/scripts/install.sh，參數原樣傳過去。

  Docker Desktop 的授權：個人、教育、小型企業（員工少於 250 人且年營收低於 1,000 萬美元）免費，更大的組織要付費訂閱。
  Windows 版適合試用、展示、個人使用；長期對外服務建議用 Linux 主機。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\install.ps1
  powershell -ExecutionPolicy Bypass -File .\deploy\scripts\install.ps1 --port 8080 --origin http://localhost:8080
#>
$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

function Stop-Install([string]$msg) { Write-Host "[停止] $msg" -ForegroundColor Red; exit 1 }
function Write-Step([string]$msg) { Write-Host ''; Write-Host "==> $msg" }
function Test-Yes([string]$prompt) {
    $a = Read-Host "$prompt [y/N]"
    return ($a -eq 'y' -or $a -eq 'Y')
}

Write-Step '檢查 Windows'
if (-not [Environment]::Is64BitOperatingSystem) { Stop-Install '需要 64 位元的 Windows' }
$arch = $env:PROCESSOR_ARCHITECTURE
if ($arch -ne 'AMD64') {
    Stop-Install "CPU 架構是 $arch：PostGIS 與 GeoServer 的官方映像只有 x86_64（amd64），這台電腦跑不起來"
}
Write-Host "CPU 架構：$arch"

# ---------------------------------------------------------------- Docker Desktop
Write-Step '檢查 Docker Desktop'
$docker = Get-Command docker -ErrorAction SilentlyContinue
if (-not $docker) {
    Write-Host '這台電腦沒有 Docker（找不到 docker 指令）。'
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $winget) {
        Stop-Install '請從 https://docs.docker.com/desktop/setup/install/windows-install/ 下載安裝 Docker Desktop，重開機並打開它之後再執行這支'
    }
    Write-Host '可以用 winget 幫你安裝 Docker Desktop（winget install --id Docker.DockerDesktop -e）：'
    Write-Host '  - 會下載約 500 MB，安裝時 Windows 可能要你同意系統管理員權限'
    Write-Host '  - 授權：個人、教育、小型企業免費；員工 250 人以上或年營收 1,000 萬美元以上的組織要付費訂閱'
    Write-Host '  - 裝完要重新開機，打開 Docker Desktop 完成第一次設定（WSL 2），再執行一次這支腳本'
    if (-not (Test-Yes '現在安裝嗎？')) {
        Stop-Install '沒有安裝。裝好 Docker Desktop 後再執行'
    }
    & winget install --id Docker.DockerDesktop -e --accept-package-agreements
    if ($LASTEXITCODE) { Stop-Install "winget 安裝失敗（結束碼 $LASTEXITCODE）" }
    Write-Host ''
    Write-Host 'Docker Desktop 已安裝。請重新開機，打開 Docker Desktop 等它顯示「Engine running」，再執行一次這支腳本。' -ForegroundColor Yellow
    exit 0
}

& docker info --format '{{.OSType}}' > $null 2> $null
if ($LASTEXITCODE) {
    Stop-Install 'Docker 沒有在執行：請打開 Docker Desktop，等它顯示「Engine running」後再執行'
}
$osType = (& docker info --format '{{.OSType}}').Trim()
if ($osType -ne 'linux') {
    Stop-Install "Docker Desktop 現在是 $osType 容器模式：在工作列的 Docker 圖示按右鍵，選「Switch to Linux containers」後再執行"
}
& docker compose version > $null 2> $null
if ($LASTEXITCODE) { Stop-Install '找不到 Docker Compose v2（docker compose）：請更新 Docker Desktop' }
Write-Host "Docker：$((& docker version --format '{{.Server.Version}}').Trim())（Linux 容器）"

# ---------------------------------------------------------------- Git Bash
Write-Step '尋找 Git Bash'
$bash = $null
$git = Get-Command git -ErrorAction SilentlyContinue
if ($git) {
    # git.exe 在 <Git>\cmd 或 <Git>\bin；bash.exe 在 <Git>\bin
    $gitRoot = Split-Path -Parent (Split-Path -Parent $git.Source)
    $cand = Join-Path $gitRoot 'bin\bash.exe'
    if (Test-Path $cand) { $bash = $cand }
}
if (-not $bash) {
    foreach ($p in @("$env:ProgramFiles\Git\bin\bash.exe", "${env:ProgramFiles(x86)}\Git\bin\bash.exe", "$env:LOCALAPPDATA\Programs\Git\bin\bash.exe")) {
        if ($p -and (Test-Path $p)) { $bash = $p; break }
    }
}
if (-not $bash) {
    Stop-Install '找不到 Git Bash：部署腳本要用它執行。請安裝 Git for Windows（winget install --id Git.Git -e，或 https://git-scm.com/download/win），再執行這支'
}
Write-Host "Git Bash：$bash"

# ---------------------------------------------------------------- 交給 install.sh
Write-Step '執行 install.sh'
$script = (Join-Path $here 'install.sh') -replace '\\', '/'
& $bash $script @args
exit $LASTEXITCODE
