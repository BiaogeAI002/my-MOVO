#!/usr/bin/env bash
# MOVO 迁移包还原（在目标机执行）
# 用法: migrate-restore.sh <bundle.tar.gz> [--yes] [--force]
set -euo pipefail

BUNDLE="${1:-}"
shift || true
ASSUME_YES=false
FORCE=false
for a in "$@"; do
  case "$a" in
    --yes) ASSUME_YES=true ;;
    --force) FORCE=true ;;
    *) echo "未知参数: $a" >&2; exit 2 ;;
  esac
done

ROOT="${MOVO_TARGET_ROOT:-/opt/movo}"
PORT="${MOVO_PORT:-3000}"

die() { echo "错误: $*" >&2; exit 1; }

[[ -n "$BUNDLE" && -f "$BUNDLE" ]] || die "用法: $0 <bundle.tar.gz> [--yes] [--force]"
command -v docker >/dev/null || die "未安装 Docker"
docker compose version >/dev/null 2>&1 || die "未安装 Docker Compose v2"
docker info >/dev/null 2>&1 || die "当前用户无法访问 Docker（检查 docker 组或 DOCKER_HOST）"

echo "== 1/8 校验迁移包"
( cd "$(dirname "$BUNDLE")" && sha256sum -c "$(basename "$BUNDLE").sha256" ) || die "校验失败，包可能损坏"

TMP="$(mktemp -d /tmp/movo-restore.XXXXXX)"
cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

echo "== 2/8 解包"
tar -xzf "$BUNDLE" -C "$TMP"
[[ -f "$TMP/docker-compose.yml" ]] || die "包内缺少仓库文件"
[[ -f "$TMP/.env" ]] || die "包内缺少 .env"
DATA="${MOVO_DATA_ROOT:-$(sed -n 's/^MOVO_DATA_ROOT=//p' "$TMP/.env" | head -1)}"
DATA="${DATA:-/data/movo}"
mkdir -p "$DATA"

echo "== 3/8 目标机预检"
if docker compose -p movo ps -q 2>/dev/null | grep -q .; then
  if $FORCE; then
    echo "   --force：停止现有 movo 项目"
    docker compose -p movo down || true
  else
    die "检测到本机已有 movo 容器在运行。确认要覆盖请加 --force"
  fi
fi

if [[ -d "$DATA/volumes/mongo-data" && -n "$(ls -A "$DATA/volumes/mongo-data" 2>/dev/null)" ]] && ! $FORCE; then
  die "目标 $DATA/volumes/mongo-data 已有数据。确认要覆盖请加 --force"
fi

BIND_IP="$(sed -n 's/^MOVO_BIND_IP=//p' "$TMP/.env" | head -1)"
if [[ -n "$BIND_IP" ]] && ! ip -o addr show 2>/dev/null | grep -q " $BIND_IP/"; then
  die "本机没有 $BIND_IP。请先改包内 .env 的 MOVO_BIND_IP 与 PUBLIC_BASE_URL，或在目标机加上该地址。"
fi

AVAIL_GB="$(df -BG "$DATA" 2>/dev/null | awk 'NR==2{gsub("G","",$4); print $4}')"
[[ -n "${AVAIL_GB:-}" && "$AVAIL_GB" -lt 10 ]] && echo "   警告：$DATA 剩余 ${AVAIL_GB}G，建议至少 10G"

echo "== 4/8 恢复仓库与配置"
mkdir -p "$ROOT"
if [[ ! -f "$ROOT/docker-compose.yml" ]]; then
  echo "   目标机无仓库，从包内复制"
  cp -a "$TMP/." "$ROOT"/
else
  echo "   目标机已有仓库，只覆盖配置（保留原 git 历史）"
  cp -a "$TMP/.env" "$ROOT/.env"
  cp -a "$TMP/docker-compose.override.yml" "$ROOT/docker-compose.override.yml"
  cp -a "$TMP/CUSTOM.md" "$ROOT/CUSTOM.md" 2>/dev/null || true
  mkdir -p "$ROOT/ops" && cp -a "$TMP/ops/." "$ROOT/ops/" 2>/dev/null || true
fi
chmod 600 "$ROOT/.env"
mkdir -p "$ROOT/.movo-runtime"

echo "== 5/8 恢复数据卷"
mkdir -p "$DATA/volumes"
for src in "$TMP"/volumes/*; do
  name="$(basename "$src")"
  rm -rf "${DATA:?}/volumes/$name"
  mkdir -p "$DATA/volumes/$name"
  cp -a "$src/." "$DATA/volumes/$name/"
  echo "   $name $(du -sh "$DATA/volumes/$name" | cut -f1)"
done
if [[ $EUID -eq 0 ]]; then chown 999:999 "$DATA/volumes/mongo-data" "$DATA/volumes/redis-data" 2>/dev/null || true; fi

echo "== 6/8 检查镜像"
cd "$ROOT"
MISSING=0
while IFS= read -r img; do
  [[ -n "$img" ]] || continue
  if ! docker image inspect "$img" >/dev/null 2>&1; then
    echo "   缺: $img"
    MISSING=1
  fi
done < <(docker compose -p movo config --images | sort -u)

if [[ $MISSING -eq 1 ]]; then
  echo "   尝试拉取缺失镜像（需要能访问 GHCR）"
  docker compose -p movo pull || die "拉取失败。可先在源机 docker save 后拷贝过来 docker load"
fi

if ! $ASSUME_YES; then
  echo
  echo "即将启动 MOVO（$DATA）。确认继续请输入 yes："
  read -r ans
  [[ "$ans" == "yes" ]] || die "已取消"
fi

echo "== 7/8 启动"
docker compose -p movo up -d

echo "== 8/8 等待就绪"
for _ in $(seq 1 120); do
  code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "http://${BIND_IP:-127.0.0.1}:$PORT/admin-api/api/setup/status" || true)"
  [[ "$code" == "200" ]] && break
  sleep 2
done
[[ "$code" == "200" ]] || die "服务未就绪，查看 docker compose -p movo ps / logs"

echo
echo "还原完成：http://${BIND_IP}:$PORT/"
echo "下一步："
echo "  1) 后台核对模型 Base URL（数据库里存的是源机地址）"
echo "  2) 跑 ops/verify.sh"
echo "  3) 若要换域名/IP，见 docs/VM2-MOVO-迁移说明.md"
