#!/usr/bin/env bash
# MOVO 部署验收：逐项取证，而不是"我觉得配好了"
set -uo pipefail

BIND_IP="${MOVO_BIND_IP:-192.168.111.122}"
PORT="${MOVO_PORT:-3000}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "===== 1. 宿主监听（应只有 $BIND_IP:3000 / :3100）"
ss -lntp | grep -E ':(3000|3100)' || echo '(没有监听!)'

echo
echo "===== 2. 容器状态"
docker compose -p movo ps --format 'table {{.Service}}\t{{.Status}}\t{{.Ports}}'

echo
echo "===== 3. 未发布的端口（应为空）"
for s in mongo redis weaviate neo4j chat-api admin-api document-api document-worker dsh-runtime-host sandbox-manager; do
  # docker port 只报告真正发布到宿主机的映射；expose 不算
  p="$(docker port "movo-$s-1" 2>/dev/null || true)"
  [[ -n "$p" ]] && echo "LEAK: $s -> $p"
done
echo "(以上无输出即正确)"

echo
echo "===== 3b. 宿主机实际监听"
ss -lntp | grep -E ':(3000|3100)' || echo '(没有监听!)'

echo
echo "===== 4. 网络隔离"
docker network inspect movo_backend --format 'backend internal={{.Internal}} 成员={{range .Containers}}{{.Name}} {{end}}' 2>/dev/null

echo
echo "===== 5. 卷落盘位置"
for v in mongo-data redis-data weaviate-data neo4j-data dsh-runtime-data askai-storage knowledge-storage sandbox-workspaces offline-packages admin-static deployment-secrets; do
  printf '%-22s %s\n' "$v" "$(docker volume inspect "movo_$v" --format '{{index .Options "device"}}' 2>/dev/null || echo '(不存在)')"
done

echo
echo "===== 6. 就绪状态"
code="$(curl -s -o /tmp/movo-status.json -w '%{http_code}' --max-time 5 "http://$BIND_IP:$PORT/admin-api/api/setup/status" || true)"
echo "HTTP $code  $(head -c 200 /tmp/movo-status.json 2>/dev/null)"

echo
echo "===== 7. 密钥卷"
docker run --rm -v movo_deployment-secrets:/s:ro alpine:3.21 sh -c 'ls -l /s; wc -l /s/runtime.env' 2>/dev/null || echo "密钥卷尚未生成（首次启动后才有）"
