#!/usr/bin/env bash
# 依檔名順序套用 db/migrations/*.sql，每個檔一個交易；已套用的記在 public.schema_migrations。
# 用法：migrate.sh dev|prod [--dry-run]
#   --dry-run：只列出待套用的檔，不執行（也不假設它們已經生效）
#
# 規則：
#   - 檔名格式 NNNN_說明.sql（英數與底線），例如 0002_feature_tables.sql
#   - 已套用的檔不可再修改（會比對 sha256，不一致就中止）；要改就新增下一號
#   - 含 CREATE INDEX CONCURRENTLY 等不能放在交易裡的語法，目前不支援，要另外處理
set -euo pipefail

ENV_NAME="${1:-}"; DRY_RUN="${2:-}"
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

MIG_DIR="$REPO_DIR/db/migrations"

psql_owner -c "CREATE TABLE IF NOT EXISTS public.schema_migrations (
  version    text PRIMARY KEY,
  checksum   text NOT NULL,
  applied_at timestamptz NOT NULL DEFAULT now()
);"

applied="$(psql_owner -At -c "SELECT version || ' ' || checksum FROM public.schema_migrations")"

pending=0; applied_count=0
for f in $(ls "$MIG_DIR"/*.sql 2>/dev/null | sort); do
  v="$(basename "$f")"
  [[ "$v" =~ ^[0-9]{4}_[A-Za-z0-9_]+\.sql$ ]] || fail "檔名不符格式：$v"
  sum="$(sha256sum "$f" | cut -d' ' -f1)"
  rec="$(printf '%s\n' "$applied" | awk -v v="$v" '$1 == v { print $2 }')"

  if [ -n "$rec" ]; then
    [ "$rec" = "$sum" ] || fail "$v 已套用過，但檔案內容被修改（sha256 不一致）。不要改已套用的 migration，請新增下一號。"
    continue
  fi

  # 檔案自帶交易控制會讓 --single-transaction 失效（中途 COMMIT 就提交一半；2026-11-19 0098；踩過的坑第五節）
  ! grep -qiE '^[[:space:]]*(BEGIN|COMMIT|ROLLBACK|START[[:space:]]+TRANSACTION)[[:space:]]*;' "$f" \
    || fail "$v 裡有 BEGIN／COMMIT／ROLLBACK：交易由這支腳本包（--single-transaction），請拿掉"
  pending=$((pending + 1))
  if [ "$DRY_RUN" = "--dry-run" ]; then
    echo "待套用：$v"
    continue
  fi

  echo "套用：$v"
  if ! { cat "$f"; printf "\nINSERT INTO public.schema_migrations (version, checksum) VALUES ('%s', '%s');\n" "$v" "$sum"; } \
    | psql_owner --single-transaction -f -; then
    # 不能直接說「已回復」：Ctrl-C 中斷時結束的是 docker compose exec 的用戶端，容器裡的 psql 可能已讀完整個檔，
    # 繼續執行到 COMMIT 與上面那行 INSERT（2026-10-17 0033 就這樣在「已回復」之後提交了；踩過的坑第五節）。以資料庫為準
    st="$(psql_owner -At -c "SELECT count(*) FROM public.schema_migrations WHERE version = '$v'" 2>/dev/null || echo '查不到')"
    run="$(psql_owner -At -c "SELECT count(*) FROM pg_stat_activity WHERE datname = current_database() AND pid <> pg_backend_pid() AND state <> 'idle'" 2>/dev/null || echo '查不到')"
    fail "$v 執行失敗或被中斷。schema_migrations 有這一號：$st 筆；資料庫還在執行的連線：$run 個。還有連線在執行時先等它結束（pg_stat_activity），再查 schema_migrations：有記錄＝已套用（已提交），沒有＝已回復"
  fi
  applied_count=$((applied_count + 1))
done

if [ "$DRY_RUN" = "--dry-run" ]; then
  echo "共 $pending 個待套用（dry run，未執行）"
else
  echo "migration 完成：本次套用 $applied_count 個"
fi
