#!/bin/bash
# NAS（Synology）用的服務監看：本體搬到 deploy/scripts/health-watch.sh（2026-12-01，從零部署第 7 點），這裡只設 NAS 的路徑。
# DSM 任務排程表照舊：root、每 15 分鐘，bash /volume1/docker/fgis/tools/nas/nas-health-watch.sh（加 --dry-run 只檢查）
export FGIS_ENV_FILE="${FGIS_ENV_FILE:-/volume1/docker/fgis/deploy/.env}"
export FGIS_MAIL_STATUS="${FGIS_MAIL_STATUS:-/volume1/docker/backup/daily/LAST_MAIL}"
export FGIS_WATCH_DIR="${FGIS_WATCH_DIR:-/volume1/docker/backup/watch}"
exec bash "$(cd "$(dirname "$0")" && pwd)/../../deploy/scripts/health-watch.sh" "$@"
