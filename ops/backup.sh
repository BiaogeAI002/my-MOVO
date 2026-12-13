#!/usr/bin/env bash
# MOVO 备份：停容器 → 打包 /data/movo/volumes → 起容器
# 不用 ./movo backup：它会用官方原始 compose 重建容器，丢掉 override 的端口与内存限制。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${MOVO_DATA_ROOT:-$(sed -n 's/^MOVO_DATA_ROOT=//p' "$ROOT/.env" 2>/dev/null | head -1)}"
DATA="${DATA:-/data/movo}"
STAMP="$(date +%Y%m%dT%H%M%S)"
DEST="${1:-$DATA/backup/$STAMP}"

mkdir -p "$DEST"
chmod 700 "$DEST"

start_all() {
  cd "$ROOT"
  docker compose -p movo up -d
}
trap start_all EXIT

cd "$ROOT"
echo "== 停止容器（保证文件一致）"
docker compose -p movo stop

echo "== 打包卷数据"
tar -C "$DATA/volumes" -czf "$DEST/volumes.tar.gz" .

echo "== 保存部署配置（含密钥的 .env）"
install -m 600 "$ROOT/.env" "$DEST/env.backup"
install -m 600 "$ROOT/docker-compose.override.yml" "$DEST/docker-compose.override.yml"

echo "== 生成校验和"
(cd "$DEST" && sha256sum volumes.tar.gz env.backup docker-compose.override.yml > SHA256SUMS)

echo "== 备份完成：$DEST"
du -sh "$DEST"
