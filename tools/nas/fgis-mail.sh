#!/bin/bash
# NAS（Synology）用的寄信：本體搬到 deploy/scripts/mail.sh（2026-12-01，從零部署第 7 點），這裡只設 NAS 的路徑。
# 用法同本體：source 之後用 fgis_mail；或 bash tools/nas/fgis-mail.sh --dry-run "主旨" "內文"
FGIS_ENV_FILE="${FGIS_ENV_FILE:-/volume1/docker/fgis/deploy/.env}"
FGIS_MAIL_STATUS="${FGIS_MAIL_STATUS:-/volume1/docker/backup/daily/LAST_MAIL}"
_fgis_nas_here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  exec bash "$_fgis_nas_here/../../deploy/scripts/mail.sh" "$@"
fi
# shellcheck source=../../deploy/scripts/mail.sh
source "$_fgis_nas_here/../../deploy/scripts/mail.sh"
