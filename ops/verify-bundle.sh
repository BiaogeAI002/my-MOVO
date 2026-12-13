#!/usr/bin/env bash
# MOVO 迁移包还原演练（不碰现有部署）
# 用法: verify-bundle.sh <bundle.tar.gz>
set -uo pipefail

BUNDLE="${1:-}"
die() { echo "错误: $*" >&2; exit 1; }
[[ -n "$BUNDLE" && -f "$BUNDLE" ]] || die "用法: $0 <bundle.tar.gz>"

PASS=0; FAIL=0; FAILED=()
ok()   { PASS=$((PASS+1)); printf '  [PASS] %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); FAILED+=("$1"); printf '  [FAIL] %s\n' "$1"; }

TMP="$(mktemp -d /tmp/movo-verify.XXXXXX)"
C_MONGO="movo-vfy-mongo-$$"
C_REDIS="movo-vfy-redis-$$"
C_WEAV="movo-vfy-weav-$$"
cleanup() {
  docker rm -f "$C_MONGO" "$C_REDIS" "$C_WEAV" >/dev/null 2>&1 || true
  rm -rf "$TMP"
}
trap cleanup EXIT

echo "== 1. 包完整性"
( cd "$(dirname "$BUNDLE")" && sha256sum -c "$(basename "$BUNDLE").sha256" >/dev/null 2>&1 ) \
  && ok "SHA256 校验通过" || { bad "SHA256 校验失败"; echo; echo "包已损坏，终止"; exit 1; }

echo "== 2. 解包"
tar -xzf "$BUNDLE" -C "$TMP" || die "解包失败"
ok "解包成功"

echo "== 3. 必需文件"
for f in volumes/mongo-data volumes/redis-data volumes/weaviate-data \
         volumes/deployment-secrets volumes/askai-storage volumes/knowledge-storage \
         .env docker-compose.yml docker-compose.override.yml CUSTOM.md MANIFEST.md; do
  [[ -e "$TMP/$f" ]] && ok "存在 $f" || bad "缺少 $f"
done

echo "== 4. 配置"
VER="$(sed -n 's/^MOVO_VERSION=//p' "$TMP/.env" | head -1)"
[[ -n "$VER" && "$VER" != "latest" ]] && ok "版本已固定：$VER" || bad "MOVO_VERSION 为空或为 latest"
if docker compose -f "$TMP/docker-compose.yml" -f "$TMP/docker-compose.override.yml" config >/dev/null 2>&1; then
  ok "compose 配置可解析"
else
  bad "compose 配置解析失败"
fi

echo "== 5. 密钥"
SEC="$TMP/volumes/deployment-secrets/runtime.env"
if [[ -f "$SEC" ]]; then
  N="$(grep -c '=' "$SEC")"
  [[ "$N" -ge 10 ]] && ok "runtime.env 含 $N 个键" || bad "runtime.env 键数量异常：$N"
  for k in MODEL_CONFIG_SECRET DSH_RUNTIME_HOST_TOKEN MOVO_SANDBOX_MANAGER_TOKEN ASKAI_ADMIN_JWT_SECRET; do
    grep -q "^$k=" "$SEC" && ok "存在 $k" || bad "缺少 $k"
  done
else
  bad "缺少 runtime.env（模型凭证将无法解密）"
fi

echo "== 6. MongoDB 数据"
if docker run -d --rm --name "$C_MONGO" -v "$TMP/volumes/mongo-data:/data/db" mongo:6.0.20 >/dev/null 2>&1; then
  for _ in $(seq 1 40); do
    docker exec "$C_MONGO" mongosh --quiet --eval 'db.adminCommand({ping:1}).ok' >/dev/null 2>&1 && break
    sleep 1
  done
  if docker exec "$C_MONGO" mongosh --quiet --eval 'db.adminCommand({ping:1}).ok' >/dev/null 2>&1; then
    ok "MongoDB 可用还原数据启动"
    ORG="$(docker exec "$C_MONGO" mongosh --quiet --eval 'db.getSiblingDB("gragentic").organizations.countDocuments()' 2>/dev/null | tr -d '[:space:]')"
    USR="$(docker exec "$C_MONGO" mongosh --quiet --eval 'db.getSiblingDB("gragentic").end_users.countDocuments()' 2>/dev/null | tr -d '[:space:]')"
    COL="$(docker exec "$C_MONGO" mongosh --quiet --eval 'db.getSiblingDB("gragentic").getCollectionNames().length' 2>/dev/null | tr -d '[:space:]')"
    [[ "${ORG:-0}" -ge 1 ]] && ok "组织数 = $ORG" || bad "组织数为 0，初始化状态可能丢失"
    [[ "${USR:-0}" -ge 1 ]] && ok "员工账号数 = $USR" || bad "员工账号数为 0"
    [[ "${COL:-0}" -ge 10 ]] && ok "集合数 = $COL" || bad "集合数异常：${COL:-0}"
  else
    bad "MongoDB 启动失败或连不上"
  fi
else
  bad "MongoDB 容器无法启动"
fi

echo "== 7. Redis 数据"
if docker run -d --rm --name "$C_REDIS" -v "$TMP/volumes/redis-data:/data" redis:7.4.2-alpine redis-server --appendonly yes >/dev/null 2>&1; then
  for _ in $(seq 1 20); do
    docker exec "$C_REDIS" redis-cli ping >/dev/null 2>&1 && break
    sleep 1
  done
  if [[ "$(docker exec "$C_REDIS" redis-cli ping 2>/dev/null | tr -d '\r')" == "PONG" ]]; then
    ok "Redis 可用还原数据启动"
    K="$(docker exec "$C_REDIS" redis-cli DBSIZE 2>/dev/null | tr -d '[:space:]')"
    [[ "${K:-0}" -gt 0 ]] && ok "Redis key 数 = $K" || bad "Redis 启动后无 key（AOF 可能未恢复）"
  else
    bad "Redis 启动失败"
  fi
else
  bad "Redis 容器无法启动"
fi

echo "== 8. Weaviate 数据"
if docker run -d --rm --name "$C_WEAV" -p 127.0.0.1:18081:8080 \
     -e PERSISTENCE_DATA_PATH=/var/lib/weaviate \
     -e AUTHENTICATION_ANONYMOUS_ACCESS_ENABLED=true \
     -e DEFAULT_VECTORIZER_MODULE=none -e CLUSTER_HOSTNAME=node1 -e DISABLE_TELEMETRY=true \
     -v "$TMP/volumes/weaviate-data:/var/lib/weaviate" \
     semitechnologies/weaviate:1.25.7 >/dev/null 2>&1; then
  READY=0
  for _ in $(seq 1 40); do
    if curl -fsS --max-time 2 http://127.0.0.1:18081/v1/.well-known/ready >/dev/null 2>&1; then READY=1; break; fi
    sleep 1
  done
  [[ "$READY" == "1" ]] && ok "Weaviate 可用还原数据启动" || bad "Weaviate 未就绪"
  if curl -fsS --max-time 3 http://127.0.0.1:18081/v1/schema >/dev/null 2>&1; then
    ok "Weaviate schema 可读"
  else
    bad "Weaviate schema 不可读"
  fi
else
  bad "Weaviate 容器无法启动"
fi

echo "== 9. 镜像"
MISS=0
while IFS= read -r img; do
  [[ -n "$img" ]] || continue
  docker image inspect "$img" >/dev/null 2>&1 || { echo "     缺: $img"; MISS=1; }
done < <(docker compose -f "$TMP/docker-compose.yml" -f "$TMP/docker-compose.override.yml" config --images 2>/dev/null | sort -u)
[[ "$MISS" == "0" ]] && ok "包内引用的镜像本机都有" || bad "缺少镜像（目标机需 pull 或 load）"

echo
echo "================ 结果 ================"
echo "PASS: $PASS   FAIL: $FAIL"
if [[ "$FAIL" -gt 0 ]]; then
  printf '失败项:\n'; printf '  - %s\n' "${FAILED[@]}"
  exit 1
fi
echo "全部通过：这份包可以在目标机还原。"
