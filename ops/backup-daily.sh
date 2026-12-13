#!/usr/bin/env bash
# MOVO 每日备份：调用 backup.sh，并按保留天数清理旧目录
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${MOVO_DATA_ROOT:-$(sed -n 's/^MOVO_DATA_ROOT=//p' "$ROOT/.env" 2>/dev/null | head -1)}"
DATA="${DATA:-/data/movo}"
RETAIN="${MOVO_BACKUP_RETENTION_DAYS:-14}"
LOG="$DATA/backup/backup.log"

mkdir -p "$DATA/backup"
{
  echo "=== $(date -Is) 开始备份（保留 ${RETAIN} 天）"
  bash "$ROOT/ops/backup.sh"
  echo "--- 清理超过 ${RETAIN} 天的备份"
  find "$DATA/backup" -maxdepth 1 -mindepth 1 -type d -name '20*' -mtime +"$RETAIN" -print -exec rm -rf {} +
  echo "=== $(date -Is) 完成"
} >> "$LOG" 2>&1
