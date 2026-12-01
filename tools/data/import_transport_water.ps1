<#
.SYNOPSIS
  交通、水系匯入（tools/data/import_transport_water.py load）的包裝：連線設定與密碼輸入。

.DESCRIPTION
  密碼以隱藏輸入取得，只放在這個程序的環境變數 PGPASSWORD，結束時清掉；不寫進檔案、不進指令歷史。
  先在本機跑過 prepare（python tools/data/import_transport_water.py prepare）。

.EXAMPLE
  .\tools\data\import_transport_water.ps1 -Trial 500                    # 試算：寫入 500 個圖徵、量時間，最後 ROLLBACK
  .\tools\data\import_transport_water.ps1                               # 正式匯入（一個交易）
  .\tools\data\import_transport_water.ps1 -Sources T01 -Replace -Trial 99999  # 只換道路：先刪掉 T01 已匯入的圖徵再匯入，試算
  .\tools\data\import_transport_water.ps1 -Sources T01 -Replace         # 只換道路（任何一筆被編輯過就中止）
#>
param(
    [int]$Trial = 0,
    [string]$Sources = '',
    [switch]$Replace,
    [string]$DbHost = $env:FGIS_DB_HOST,   # 資料庫位址：參數或環境變數 FGIS_DB_HOST
    [int]$Port = 5433,
    [string]$Database = 'fgis',
    [string]$User = 'fgis_owner'
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$python = Join-Path $repo '.venv\Scripts\python.exe'
$script = Join-Path $repo 'tools\data\import_transport_water.py'

if ([string]::IsNullOrWhiteSpace($DbHost)) {
    throw '沒有資料庫位址：先設 $env:FGIS_DB_HOST = ''<NAS 位址>''，或加參數 -DbHost <NAS 位址>'
}
$env:PGHOST = $DbHost
$env:PGPORT = "$Port"
$env:PGDATABASE = $Database
$env:PGUSER = $User
$secure = Read-Host "資料庫使用者 $User 的密碼（輸入時不顯示）" -AsSecureString
$bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
try {
    $env:PGPASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
} finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
}

$argsList = @('-X', 'utf8', $script, 'load')
if ($Trial -gt 0) { $argsList += @('--trial', "$Trial") }
if ($Sources) { $argsList += @('--sources', $Sources) }
if ($Replace) { $argsList += '--replace' }
try {
    & $python @argsList
    if ($LASTEXITCODE) { throw "匯入失敗（結束碼 $LASTEXITCODE）" }
} finally {
    Remove-Item Env:PGPASSWORD -ErrorAction SilentlyContinue
}
