#!/usr/bin/env bash
# deploy.sh／migrate.sh 共用：決定 compose 檔、提供等待健康與工具容器的函式。
# 使用前先設定 ENV_NAME（dev 或 prod）。

# Synology 的 docker 在 /usr/local/bin，但 sudo 的 secure_path 不含它（實測：sudo: docker: command not found）
export PATH="/usr/local/bin:$PATH"

DEPLOY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REPO_DIR="$(cd "$DEPLOY_DIR/.." && pwd)"

# Windows 的 Git Bash（install.ps1 呼叫）：Git Bash 會把以 / 開頭的參數自動改寫成 Windows 路徑
# （容器裡的 /work/scripts/smoke.sh 會變成 C:/Program Files/Git/work/...），所以關掉改寫；
# 關掉之後 docker.exe 看不懂 /e/... 這種路徑，部署目錄改用 Windows 形式（E:/...）
case "$(uname -s)" in
  MINGW*|MSYS*|CYGWIN*)
    export MSYS_NO_PATHCONV=1 MSYS2_ARG_CONV_EXCL='*'
    DEPLOY_DIR="$(cd "$DEPLOY_DIR" && pwd -W)"
    REPO_DIR="$(cd "$REPO_DIR" && pwd -W)" ;;
esac

case "${ENV_NAME:-}" in
  dev)  COMPOSE_ARGS=(-f "$DEPLOY_DIR/compose.yaml" -f "$DEPLOY_DIR/compose.dev.yaml") ;;
  prod) COMPOSE_ARGS=(-f "$DEPLOY_DIR/compose.yaml") ;;
  *)    echo "環境必須是 dev 或 prod（收到：'${ENV_NAME:-}'）" >&2; exit 2 ;;
esac

dc() { docker compose --project-directory "$DEPLOY_DIR" "${COMPOSE_ARGS[@]}" "$@"; }

log()  { printf '\n==> %s\n' "$*"; }
fail() { printf '\n[失敗] %s\n' "$*" >&2; exit 1; }

# 以擁有者身分在 postgis 容器裡執行 psql；帳密取自容器自己的環境變數，不經過這支腳本
psql_owner() {
  dc exec -T postgis sh -c 'exec psql -X -v ON_ERROR_STOP=1 -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$@"' psql "$@"
}

# 等容器的 healthcheck 變成 healthy
wait_healthy() {
  local svc="$1" timeout="${2:-180}" waited=0 cid status
  cid="$(dc ps -q "$svc")"
  [ -n "$cid" ] || fail "$svc 沒有在執行"
  while :; do
    status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}no-healthcheck{{end}}' "$cid")"
    case "$status" in
      healthy) echo "$svc：healthy（${waited}s）"; return 0 ;;
      no-healthcheck) fail "$svc 沒有定義 healthcheck" ;;
    esac
    [ "$waited" -ge "$timeout" ] && fail "$svc 在 ${timeout}s 內沒有變成 healthy（目前：$status），用 'docker compose logs $svc' 查原因"
    sleep 5; waited=$((waited + 5))
  done
}

# 在 compose 內部網路跑一次性的工具容器（curl + sh）
tools_run() { dc run --rm -T --no-deps tools "$@"; }
