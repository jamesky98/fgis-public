#!/usr/bin/env bash
# 第一次安裝（從零部署；開發期程第 20 項）：檢查環境 → 必要時安裝 Docker → 產生 deploy/.env → 執行 deploy.sh。
# 之後的更新直接跑 deploy.sh，不用再跑這支（再跑也無害：.env 已存在就不動）。
#
# 用法（Linux 主機，在專案根目錄或任何地方）：
#   bash deploy/scripts/install.sh [--origin <對外網址>] [--port <埠>] [--project <compose 專案名稱>] [--env dev|prod] [--yes]
#     --origin   對外網址，例 https://map.example.com 或 http://192.168.1.20:8080（不給就問，預設 http://<主機 IP>:<埠>）
#     --port     nginx 對外的埠（不給就問，預設 80）
#     --project  compose 專案名稱（預設 fgis；同一台主機另開一套時一定要換，否則會接管既有那一套）
#     --env      傳給 deploy.sh（預設 prod：只有 nginx 對外）
#     --yes      不問問題，全部用預設值或參數（Docker 沒裝時不會自動安裝，只印說明）
#
# 會做的事：
#   1. 檢查：x86_64（PostGIS、GeoServer 的映像只有 amd64）、記憶體、磁碟、Docker、Compose v2、Docker 權限、埠有沒有被佔用。
#   2. 沒有 Docker：Ubuntu、Debian 經你同意後照 Docker 官方文件加官方套件來源安裝（要 root）；其他系統印出官方說明。
#   3. 產生 deploy/.env：密碼全部隨機產生（hex），只問對外網址與埠；已存在就不覆蓋。密碼不顯示在畫面上。
#   4. 執行 deploy.sh（系統裡還沒有帳號時，它會問要不要建立第一個系統管理者）。
set -euo pipefail
# Synology 的 docker 在 /usr/local/bin，但 sudo 的 secure_path 不含它（2026-12-01 NAS 實測：sudo bash install.sh 判斷成沒有 Docker；common.sh 同樣處理）
export PATH="/usr/local/bin:$PATH"

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
DEPLOY_DIR=$(cd "$here/.." && pwd)
ENV_FILE="$DEPLOY_DIR/.env"

origin=""; port=""; project=""; env_name="prod"; yes=0
while [ $# -gt 0 ]; do
  case "$1" in
    --origin) origin=${2:?}; shift 2 ;;
    --port) port=${2:?}; shift 2 ;;
    --project) project=${2:?}; shift 2 ;;
    --env) env_name=${2:?}; shift 2 ;;
    --yes) yes=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "不認得的參數：$1（--help 看用法）" >&2; exit 2 ;;
  esac
done
case "$env_name" in dev|prod) ;; *) echo "--env 只能是 dev 或 prod" >&2; exit 2 ;; esac
[ "$yes" = 1 ] || [ -t 0 ] || yes=1   # 沒有終端機（例如由別的程式呼叫）就不問

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '[注意] %s\n' "$*"; }
die()  { printf '[停止] %s\n' "$*" >&2; exit 1; }
ask()  { # ask <提示> <預設值>：回答放在 REPLY
  if [ "$yes" = 1 ]; then REPLY=$2; return; fi
  read -r -p "$1 [$2]：" REPLY || REPLY=""
  REPLY=${REPLY:-$2}
}

# root 或 sudo（裝 Docker、docker 指令沒有權限時用）
SUDO=""
if [ "$(id -u)" != 0 ]; then
  command -v sudo >/dev/null 2>&1 && SUDO="sudo"
fi

# ---------------------------------------------------------------- 1. 環境檢查
log "檢查環境"
arch=$(uname -m)
case "$arch" in
  x86_64|amd64) echo "CPU 架構：$arch" ;;
  *) die "CPU 架構是 $arch：PostGIS 與 GeoServer 的官方映像只有 x86_64（amd64），這台主機跑不起來（ARM 的機器如樹莓派、部分 NAS 不行）" ;;
esac
WINDOWS=0
case "$(uname -s)" in
  Linux) ;;
  MINGW*|MSYS*|CYGWIN*) WINDOWS=1 ;;   # Windows 的 Git Bash：由 install.ps1 呼叫（Docker Desktop 已由它檢查）
  *) die "這支腳本給 Linux 主機用（Windows 用 deploy\scripts\install.ps1）。macOS 請裝 Docker Desktop 後照 README 手動部署" ;;
esac

disk_mb=$(df -Pm "$DEPLOY_DIR" | awk 'NR==2 {print $4}')
echo "部署目錄所在磁碟可用：${disk_mb} MB"
[ "${disk_mb:-0}" -ge 10000 ] || warn "可用空間少於 10 GB：映像約需 3 GB，資料庫與圖磚會隨資料成長；Docker 的資料目錄若在別的磁碟，那裡也要有空間"

# ---------------------------------------------------------------- 2. Docker
install_docker_debian() {
  # 照 Docker 官方文件（https://docs.docker.com/engine/install/ubuntu/、/debian/）：加官方套件來源後安裝。
  # 不用 get.docker.com 的便利腳本（官方文件說不適合正式環境）
  local id=$1 codename=$2
  $SUDO apt-get update
  $SUDO apt-get install -y ca-certificates curl
  $SUDO install -m 0755 -d /etc/apt/keyrings
  $SUDO curl -fsSL "https://download.docker.com/linux/$id/gpg" -o /etc/apt/keyrings/docker.asc
  $SUDO chmod a+r /etc/apt/keyrings/docker.asc
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/$id $codename stable" \
    | $SUDO tee /etc/apt/sources.list.d/docker.list >/dev/null
  $SUDO apt-get update
  $SUDO apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  $SUDO systemctl enable --now docker
}

if ! command -v docker >/dev/null 2>&1; then
  [ "$WINDOWS" = 0 ] || die "找不到 docker 指令：請先裝好並啟動 Docker Desktop（install.ps1 會檢查）"
  os_id=""; os_like=""; codename=""
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release; os_id=${ID:-}; os_like=${ID_LIKE:-}; codename=${VERSION_CODENAME:-}
  fi
  case "$os_id" in
    ubuntu|debian)
      [ -n "$codename" ] || die "讀不到系統版本代號（/etc/os-release 的 VERSION_CODENAME），請照 https://docs.docker.com/engine/install/$os_id/ 安裝 Docker"
      [ "$(id -u)" = 0 ] || [ -n "$SUDO" ] || die "安裝 Docker 要 root：請用 root 執行，或先裝好 sudo"
      echo "這台主機沒有 Docker。可以照 Docker 官方文件幫你安裝（$os_id $codename）："
      echo "  1. 加入 Docker 官方的套件來源與簽章金鑰（download.docker.com）"
      echo "  2. 安裝 docker-ce、docker-ce-cli、containerd.io、docker-buildx-plugin、docker-compose-plugin"
      echo "  3. 啟動 Docker 並設成開機自動啟動"
      echo "  需要 root（會用 sudo，可能要你輸入密碼）"
      if [ "$yes" = 1 ]; then
        die "沒有 Docker；--yes（或沒有終端機）時不自動安裝。請照 https://docs.docker.com/engine/install/$os_id/ 安裝後再執行"
      fi
      read -r -p "現在安裝嗎？[y/N]：" a || a=n
      case "$a" in y|Y) install_docker_debian "$os_id" "$codename" ;; *) die "沒有安裝。照 https://docs.docker.com/engine/install/$os_id/ 安裝後再執行" ;; esac
      ;;
    *)
      case " $os_like " in
        *" debian "*|*" ubuntu "*) hint="https://docs.docker.com/engine/install/debian/" ;;
        *" rhel "*|*" fedora "*|*" centos "*) hint="https://docs.docker.com/engine/install/ 裡對應的發行版" ;;
        *) hint="https://docs.docker.com/engine/install/" ;;
      esac
      die "這台主機沒有 Docker（系統：${os_id:-不明}）。自動安裝只支援 Ubuntu、Debian；請照 $hint 安裝（Synology 等 NAS 在套件中心裝 Container Manager）後再執行"
      ;;
  esac
fi

# Docker 權限：直接能用就好；不行但 sudo 可以，之後的 docker 指令都加 sudo
DOCKER="docker"
if ! docker info >/dev/null 2>&1; then
  if [ -n "$SUDO" ] && $SUDO docker info >/dev/null 2>&1; then
    DOCKER="$SUDO docker"
    warn "目前的使用者不能直接用 Docker，之後以 sudo 執行（想免 sudo：sudo usermod -aG docker \$USER，重新登入後生效）"
  else
    [ "$WINDOWS" = 0 ] || die "Docker 沒有在執行：請打開 Docker Desktop，等它顯示「Engine running」後再執行"
    die "Docker 沒有在執行，或沒有權限使用。試試：sudo systemctl start docker；或用 root 執行這支腳本"
  fi
fi
echo "Docker：$($DOCKER version --format '{{.Server.Version}}' 2>/dev/null || echo 不明)"
$DOCKER compose version >/dev/null 2>&1 \
  || die "找不到 Docker Compose v2（docker compose 指令）。舊版的 docker-compose 不行；Ubuntu、Debian 裝 docker-compose-plugin"
echo "Compose：$($DOCKER compose version --short 2>/dev/null || echo 有)"
# 記憶體看 Docker 能用多少（Docker Desktop 的上限可能比整台電腦少）
mem_mb=$(( $($DOCKER info --format '{{.MemTotal}}' 2>/dev/null || echo 0) / 1048576 ))
echo "Docker 可用記憶體：${mem_mb} MB"
[ "$mem_mb" -ge 6000 ] || warn "Docker 可用的記憶體少於 6 GB：GeoServer（預設最多 2 GB）、PostGIS 與後端一起跑可能不夠，建議 8 GB 以上（Docker Desktop 在設定的 Resources 調整）"

# ---------------------------------------------------------------- 3. .env
log "設定 deploy/.env"
if [ -f "$ENV_FILE" ]; then
  echo "已經有 deploy/.env，不覆蓋（資料庫已經建好後換密碼，服務會連不上）。要重新產生請先自己把它移走"
  port_now=$(grep -E '^HTTP_PORT=' "$ENV_FILE" | tail -1 | cut -d= -f2)
  port=${port:-${port_now:-80}}
else
  [ -f "$DEPLOY_DIR/env.example" ] || die "找不到 deploy/env.example"
  if [ -z "$port" ]; then ask "nginx 對外的埠" 80; port=$REPLY; fi
  case "$port" in ''|*[!0-9]*) die "埠要是數字：$port" ;; esac
  if [ -z "$origin" ]; then
    ip=$(hostname -I 2>/dev/null | awk '{print $1}'); ip=${ip:-localhost}
    def="http://$ip"; [ "$port" = 80 ] || def="$def:$port"
    ask "對外網址（使用者在瀏覽器打的網址，不含結尾斜線）" "$def"; origin=$REPLY
  fi
  origin=${origin%/}
  case "$origin" in http://*|https://*) ;; *) die "對外網址要以 http:// 或 https:// 開頭：$origin" ;; esac

  gen() { od -An -N16 -tx1 /dev/urandom | tr -d ' \n'; }   # 32 個 hex 字元（Martin 的連線字串、GeoServer 的 JSON 不能有特殊字元）
  umask 077
  tmp_env=$(mktemp "$DEPLOY_DIR/.env.XXXXXX")
  # 範本逐行抄過去，只填必要的值；選填的項目維持範本裡的註解與說明
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    case "$line" in
      PUBLIC_ORIGIN=*)            echo "PUBLIC_ORIGIN=$origin" ;;
      HTTP_PORT=*)                echo "HTTP_PORT=$port" ;;
      POSTGRES_PASSWORD=*)        echo "POSTGRES_PASSWORD=$(gen)" ;;
      GEOSERVER_DB_PASSWORD=*)    echo "GEOSERVER_DB_PASSWORD=$(gen)" ;;
      MARTIN_DB_PASSWORD=*)       echo "MARTIN_DB_PASSWORD=$(gen)" ;;
      FGIS_APP_DB_PASSWORD=*)     echo "FGIS_APP_DB_PASSWORD=$(gen)" ;;
      GEOSERVER_ADMIN_PASSWORD=*) echo "GEOSERVER_ADMIN_PASSWORD=$(gen)" ;;
      *) printf '%s\n' "$line" ;;
    esac
  done < "$DEPLOY_DIR/env.example" > "$tmp_env"
  if [ -n "$project" ]; then
    printf '\n# compose 專案名稱（install.sh --project）：同一台主機另開一套時用，容器、volume 都以它開頭\nCOMPOSE_PROJECT_NAME=%s\n' "$project" >> "$tmp_env"
  fi
  mv "$tmp_env" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  echo "已產生 deploy/.env（權限 600；密碼隨機產生，沒有顯示在畫面上，要看就開那個檔）"
  echo "  對外網址：$origin"
  echo "  埠：$port"
  [ -z "$project" ] || echo "  compose 專案名稱：$project"
  echo "  選填的項目（寄信、關於頁的聯絡資訊、Cloudflare Tunnel）在檔案裡是註解，需要時再打開（說明見檔案裡的註解）"
fi

# 專案名稱撞到既有的一套：只提醒（.env 已存在時可能就是要更新它）
proj=$(grep -E '^COMPOSE_PROJECT_NAME=' "$ENV_FILE" | tail -1 | cut -d= -f2); proj=${proj:-fgis}
if $DOCKER compose ls -a --format json 2>/dev/null | grep -q "\"Name\":\"$proj\""; then
  cfg=$($DOCKER compose ls -a 2>/dev/null | awk -v p="$proj" '$1==p {print $3}')
  # 路徑統一成小寫、斜線（Docker Desktop 回報 E:\...，Git Bash 是 /e/...）
  me=$DEPLOY_DIR; [ "$WINDOWS" = 0 ] || me=$(cd "$DEPLOY_DIR" && pwd -W)
  norm() { printf '%s' "$1" | tr '\\' '/' | tr '[:upper:]' '[:lower:]'; }
  case "$(norm "$cfg")" in
    "$(norm "$me")"/*) ;;   # 就是這個目錄的那一套
    *) die "這台主機已經有一套叫「$proj」的 compose 專案（設定檔：$cfg）。另開一套要在 .env 設不同的 COMPOSE_PROJECT_NAME（或第一次安裝時加 --project），否則會接管它的容器與資料" ;;
  esac
fi

# 埠被佔用（不是自己這一套佔的）：提醒
if command -v ss >/dev/null 2>&1 && ss -ltnH 2>/dev/null | awk '{print $4}' | grep -qE "[:.]$port\$"; then
  if ! $DOCKER ps --filter "label=com.docker.compose.project=$proj" --format '{{.Ports}}' 2>/dev/null | grep -q ":$port->"; then
    warn "埠 $port 已經被別的程式佔用，nginx 會啟動失敗。改 deploy/.env 的 HTTP_PORT 再執行"
  fi
fi

# ---------------------------------------------------------------- 4. 部署
log "部署（deploy.sh $env_name）"
if [ "$DOCKER" = docker ]; then
  bash "$here/deploy.sh" "$env_name"
else
  $SUDO bash "$here/deploy.sh" "$env_name"
fi

log "完成"
echo "用瀏覽器開：$(grep -E '^PUBLIC_ORIGIN=' "$ENV_FILE" | tail -1 | cut -d= -f2)"
echo "之後更新版本：取得新的原始碼後執行 bash deploy/scripts/deploy.sh $env_name"
echo "地圖一開始是空的：登入後到 /edit/ 開始畫，或到 /admin/ 設定分類、樣式與圖層"
