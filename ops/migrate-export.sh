#!/usr/bin/env bash
# MOVO 迁移包导出
# 停库 -> 打包数据卷 / 配置 / 源码 -> 生成 SHA256 -> 自动起库并等待就绪
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${MOVO_DATA_ROOT:-$(sed -n 's/^MOVO_DATA_ROOT=//p' "$ROOT/.env" 2>/dev/null | head -1)}"
DATA="${DATA:-/data/movo}"
DEST="${1:-$DATA/export}"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
NAME="movo-migration-$STAMP"
OUT="$DEST/$NAME.tar.gz"

docker info >/dev/null 2>&1 || { echo "无法访问 Docker" >&2; exit 1; }
[[ -w "$DATA" ]] || { echo "当前用户对 $DATA 无写权限" >&2; exit 1; }
[[ -f "$ROOT/.env" ]] || { echo "缺少 $ROOT/.env" >&2; exit 1; }
mkdir -p "$DEST"

VERSION="$(sed -n 's/^MOVO_VERSION=//p' "$ROOT/.env" | head -1)"
BIND_IP="$(sed -n 's/^MOVO_BIND_IP=//p' "$ROOT/.env" | head -1)"
PORT="$(sed -n 's/^MOVO_PORT=//p' "$ROOT/.env" | head -1)"
: "${VERSION:?}"; : "${PORT:=3000}"

start_all() {
  cd "$ROOT"
  docker compose -p movo up -d >/dev/null 2>&1 || true
  for _ in $(seq 1 90); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://${BIND_IP:-127.0.0.1}:$PORT/admin-api/api/setup/status" || true)"
    [[ "$code" == "200" ]] && return 0
    sleep 2
  done
}
trap start_all EXIT

echo "== 1/5 停止容器（保证 WiredTiger 与 Redis AOF 一致）"
docker compose -p movo stop

MAN="$(mktemp -d /tmp/movo-manifest.XXXXXX)"
{
  echo "# MOVO 迁移包"
  echo
  echo "| 项 | 值 |"
  echo "|---|---|"
  echo "| 导出时间（UTC） | $(date -u +%Y-%m-%dT%H:%M:%SZ) |"
  echo "| MOVO 版本 | \`$VERSION\` |"
  echo "| git 分支 | \`$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)\` |"
  echo "| git 提交 | \`$(git -C "$ROOT" rev-parse HEAD)\` |"
  echo "| git 描述 | \`$(git -C "$ROOT" describe --tags 2>/dev/null || echo n/a)\` |"
  echo "| 源主机 | $(hostname) / ${BIND_IP:-?} |"
  echo "| Docker | $(docker version --format '{{.Server.Version}}') |"
  echo "| Compose | $(docker compose version --short 2>/dev/null || echo n/a) |"
  echo
  echo "## 卷体积"
  echo '```'
  du -sh "$DATA"/volumes/* 2>/dev/null | sed 's#^#  #'
  echo '```'
  echo
  echo "## 镜像"
  echo '```'
  docker compose -p movo config --images | sort -u
  echo '```'
  echo
  echo "> 恢复前先读 bundle 内的 \`docs/VM2-MOVO-迁移说明.md\`。"
} > "$MAN/MANIFEST.md"
docker compose -p movo config --images | sort -u > "$MAN/images.txt"
git -C "$ROOT" rev-parse HEAD > "$MAN/git-commit.txt"

echo "== 2/5 打包"
tar -czf "$OUT" \
  -C "$DATA" volumes \
  -C "$ROOT" . \
  -C "$MAN" .

echo "== 3/5 生成校验和"
( cd "$DEST" && sha256sum "$NAME.tar.gz" > "$NAME.tar.gz.sha256" )

echo "== 4/5 校验"
( cd "$DEST" && sha256sum -c "$NAME.tar.gz.sha256" )

rm -rf "$MAN"

echo "== 5/5 完成"
ls -lh "$OUT" "$OUT.sha256"
echo
echo "包内包含：volumes/（全部数据卷）、仓库（含 .env 与 override）、MANIFEST.md"
echo "包内不含：镜像（另用 docker save 或目标机 docker compose pull）、Ollama 权重"
