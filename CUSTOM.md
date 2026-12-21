# MOVO 部署定制记录（CUSTOM）

本文件记录**故意**与官方不同的地方。判断标准只有一条：三个月后遇到升级冲突时，
能不能一眼分清“这是我改的”还是“误碰的”。

原则：
- 官方 `docker-compose.yml` **一字不改**；
- 差异只进 `docker-compose.override.yml` 和 `.env`；
- `main` 只用于跟随 upstream，所有部署提交在 `custom/main`。

## 基线

| 项 | 值 |
|---|---|
| 官方仓库 | `https://github.com/himovo/movo` |
| 部署版本 | **v0.3.0**（2026-12-18 发布；GHCR 镜像标签为 `v3.0.0`） |
| 分支 | `custom/main`，基于 tag `v0.3.0`（2026-12-21 升级） |
| 主机 | VM2 `movo` · 192.168.111.122 · Ubuntu 24.04.4 · 8 vCPU / 16 GiB |
| 数据盘 | `/dev/sdb` 500 GiB XFS → `/data`（UUID `d71061c5-0f16-47a5-b103-59d4d1fcb99c`） |
| Compose 项目名 | `movo`（官方 `name:`；沙箱管理器依赖这个值拼容器名） |

## 与官方默认的差异

| # | 差异 | 官方默认 | 本部署 | 原因 |
|---|---|---|---|---|
| 1 | 版本 | `latest` | `v0.3.0`（镜像 tag `v3.0.0`） | 生产必须可回滚；`latest` 升级不可控 |
| 2 | 数据位置 | named volume（在 `/var/lib/docker`） | bind 到 `/data/movo/volumes/*` | 迁移 = rsync 一个目录，不碰 Docker 存储 |
| 3 | 端口绑定 | `0.0.0.0:3000` / `0.0.0.0:3100` | `192.168.111.122:3000` / `:3100` | 以后加公网网卡不会裸奔 |
| 4 | 内存上限 | 无 | worker 4G、runtime 2G、chat 2G、mongo 1.5G、weaviate 1.5G、其余 ≤1G | 16 GiB 上跑 12+ 容器，防单点拖垮整机 |
| 5 | Mongo 缓存 | 宿主内存 50% | `--wiredTigerCacheSizeGB 0.5` | 否则会撑爆 1.5G 的 mem_limit |
| 6 | 日志 | 无上限 | json-file 50m × 3 | 防系统盘被日志吃满 |
| 7 | 沙箱并发 | 2 / 8 排队 / 10 常驻 | 1 / 4 / 6 | 16 GiB 内存 + 文档解析同时跑 |
| 8 | 依赖源 | 官方源 | 阿里云 pip / npmmirror / 阿里云 apt | 沙箱内 Skill 装依赖的国内加速 |
| 9 | `ALLOWED_ORIGINS` | `http://localhost:3000` | `PUBLIC_BASE_URL` | 员工从内网 IP 访问 |
| 10 | Neo4j 内存 | 无上限 | `mem_limit 1536m`；JVM 堆 256m–512m、pagecache 256m | 16 GiB 主机多服务共享，防 Neo4j 默认吃满内存 |
| 11 | Neo4j 数据卷 | named volume | 新增 `neo4j-data` bind 到 `/data/movo/volumes/neo4j-data` | 11 个卷统一落 `/data`，整目录可迁移/备份 |

## 关键操作约定：不要用 `./movo` 做生命周期操作

`deploy/cli/images.sh:30` 的 `movo_compose()` **显式**使用 `-f docker-compose.yml`。
Compose 一旦收到 `-f`，就不再自动加载 `docker-compose.override.yml`。后果：

- `./movo up` / `restart` / `backup` / `restore` 会用**官方原始配置**重建容器；
- 端口会回到 `0.0.0.0`，内存上限和日志轮转全部丢失。

因此本机约定：

| 操作 | 命令 |
|---|---|
| 启停 / 重建 | `docker compose -p movo up -d` / `stop` / `restart` |
| 看状态 | `docker compose -p movo ps`（或 `./movo status`，只读安全） |
| 看日志 | `docker compose -p movo logs -f <service>` |
| 升级 | 见下文“升级” |
| 备份 | `ops/backup.sh`（不走 `./movo backup`） |

`./movo status`、`./movo logs` 只读，可以放心用。

## 密钥（第一次启动前生成，之后不可重建）

`bootstrap` 容器会在 `deployment-secrets` 卷里生成 `runtime.env`：

- `MODEL_CONFIG_SECRET` —— **加密后台保存的模型 API Key**
- `ASKAI_ADMIN_JWT_SECRET`、`ADMIN_BACKEND_SERVICE_TOKEN`
- `DSH_RUNTIME_HOST_TOKEN`、`MOVO_SANDBOX_MANAGER_TOKEN`
- `DOCUMENT_PROCESSING_*` 服务间令牌

**`MODEL_CONFIG_SECRET` 丢失 = 后台所有模型凭证解不开，只能重新录入。**
首启后立刻导出到 `/data/movo/backup/secrets/`（权限 600），并异地保存。

## 暴露面

| 组件 | 宿主端口 |
|---|---|
| gateway（用户端 / 管理端 / 初始化） | `192.168.111.122:3000` |
| gateway 插件页 | `192.168.111.122:3100` |
| mongo / redis / weaviate / chat-api / admin-api / document-api / document-worker / dsh-runtime / sandbox | **无** |

`backend` 网络为 `internal: true`，容器不能借它出网；只有 `public` 网络可出网。

## 已知风险

1. **`sandbox-manager` 与 `deployment-observer` 挂载 `/var/run/docker.sock`。**
   这是官方设计（沙箱需要起容器执行 Skill），但等价于“能控制宿主机 Docker”。
   生产上应把沙箱拆到独立主机（compose 已支持 `MOVO_SANDBOX_MANAGER_URL` 外指），
   并限制谁有发布 Skill 的权限。
2. **`sandbox-egress` 是沙箱容器的出网代理。** 它自身在 `public` 网络，按官方策略放行。
3. **镜像在系统盘。** 镜像是可重建的缓存；升级后执行 `docker image prune -f` 清理悬空镜像。

## 升级流程

1. `ops/backup.sh`，确认备份 SHA256 通过；
2. `git fetch upstream --tags`，确认目标 tag 存在；
3. 在 `custom/main` 上 `git merge <新tag>`，解决 override 冲突；
4. 改 `.env` 的 `MOVO_VERSION`；
5. `docker compose -p movo pull && docker compose -p movo up -d`；
6. 按“验收”一节逐项取证；
7. 在 `CUSTOM.md` 记录版本与变更，提交。

> ⚠ 镜像标签注意（v0.3.0 实测）：upstream release/tag 是 `v0.3.0`，但 GHCR 实际发布的镜像标签是
> **`v3.0.0`**（没有 `v0.3.0` tag），所以 `.env` 要写 `MOVO_VERSION=v3.0.0`。
> 另外 `sandbox-script` 服务属于 `sandbox-image` profile，`docker compose pull` 不会拉它，
> 需手工 `docker pull ghcr.io/himovo/movo-sandbox-script:v3.0.0`。

## 迁移到生产

> 完整步骤、换 IP 检查表、镜像搬运方式见 `docs/VM2-MOVO-迁移说明.md`。

1. 新机装 Docker Engine + Compose v2，挂载同结构的数据盘到 `/data`；
2. 把本仓库放到 `/opt/movo`（含 `.env`，不要提交 `.env`）；
3. `rsync -a /data/movo/ /data/movo/` 到新机；
4. `docker compose -p movo up -d`；
5. 用 `ops/verify.sh` 逐项验证。

因为卷名、路径、项目名都固定，迁移不需要改任何 compose 内容。

## 部署记录

### 2026-12-13 首次部署

| 项 | 结果 |
|---|---|
| 版本 | `v0.2.10`，14 个镜像，约 13 GiB |
| 容器 | 13 个 healthy；`document-worker` 无健康检查，处于 running |
| 宿主监听 | `192.168.111.122:3000`、`:3100`，无其他端口 |
| 网络 | `movo_backend` `internal=true`，10 个容器在内 |
| 卷 | 10 个全部指向 `/data/movo/volumes/*` |
| 初始化状态 | `ready:false`，6 项部署检测全部 `ok:true` |
| 密钥 | 已导出 `/data/movo/backup/secrets/runtime.env`（600，带 sha256） |

### 2026-12-13 初始化完成

- 组织：`测试企业`；初始化时间 `2026-12-13T15:52+08:00`
- `ready=true`、`completed=true`，6 项部署检测全部通过
- 对话模型 `qwen3-8b`、向量模型 `bge-m3`，均经 VM1 LiteLLM
- 初始化后备份：`/data/movo/backup/post-init-20261213T155406`，`sha256sum -c` 通过

### 初始化入口与前置条件

- 初始化向导：`http://192.168.111.122:3000/admin/setup`
- 员工端：`http://192.168.111.122:3000/`
- 管理后台：`http://192.168.111.122:3000/admin/`

初始化必须通过“基础对话模型”的连接测试，因此需要先有一个可从 VM2 访问的
OpenAI 兼容端点。本部署的约定是接 VM1 的 LiteLLM，不在 VM2 重复跑模型。

| 项 | 值 |
|---|---|
| 供应商 | 「自定义数据接口」（`custom-openai-compatible`） |
| Base URL | `http://192.168.111.121:4000/v1` |
| 对话模型 | `qwen3-8b` |
| 向量模型 | `bge-m3`（1024 维） |
| 虚拟密钥 | alias `movo-platform`，只允许上面两个模型；密钥存在 VM2 `/root/movo-litellm.key`（600），**不进 git** |

**已用 MOVO 自己的 `/api/setup/model/test` 接口预检通过：**

- chat：`{"success":true,"message":"Connection established."}`，24.3 秒
- embedding：`{"success":true,"message":"Embedding connection succeeded (1024 dimensions)."}`，2.7 秒

> 24 秒偏慢，是因为 `qwen3-8b` 默认开启思考模式，会先输出一段推理再回答。
> 实测在 LiteLLM 请求里带 `reasoning_effort: "none"` 可关闭思考（同一问题 0.75 秒返回）。
> 如果希望 MOVO/WeKnora 的对话更快，应在 LiteLLM 层为该模型设默认关闭，而不是改各客户端。

## 验收清单

- [ ] `ss -lntp` 只有 3000 / 3100，且绑 192.168.111.122
- [ ] `docker network inspect movo_backend` → `internal: true`
- [ ] 其余容器 `docker port` 为空
- [ ] `docker volume inspect movo_mongo-data` → `device=/data/movo/volumes/mongo-data`
- [ ] `curl -s http://192.168.111.122:3000/admin-api/api/setup/status` → 200
- [ ] 全部容器 healthy / running
- [ ] `deployment-secrets/runtime.env` 已导出备份

## 监控接入（2026-12-13）

- `weaviate` 开启 `PROMETHEUS_MONITORING_ENABLED=true`、`PROMETHEUS_MONITORING_PORT=2112`（官方默认关闭）
- 指标端口只在 `movo_backend` 内可达，不发布到宿主机
- 采集组件位于 `/opt/mon-agent`（独立 compose 项目 `mon-agent`），只发布 exporter 端口
- VM1 的 Prometheus 抓取：`192.168.111.122` 的 9100 / 8080 / 9121 / 9216 / 8088

## 无 root 部署

- 数据根目录由 `.env` 的 `MOVO_DATA_ROOT` 控制（默认 `/data/movo`），11 个卷（v0.3.0 起新增 `neo4j-data`）的 `device` 都引用它
- 无 root 环境改成用户可写目录即可，例如 `MOVO_DATA_ROOT=/home/movo/data`
- `ops/` 下的脚本不再强制 root；只要当前用户能访问 Docker 且对数据目录可写
- 完整方案（docker 组 / rootless / k8s）见 `docs/VM2-MOVO-无root迁移说明.md`


### 2026-12-21 升级 v0.3.0（镜像标签 v3.0.0）

| 项 | 结果 |
|---|---|
| 来源 | upstream tag `v0.3.0`（2026-12-18 发布，commit 305ec75），已 merge 到 `custom/main` |
| 镜像 | 10 个应用镜像全部 `ghcr.io/himovo/movo-*:v3.0.0`（gateway/sandbox-egress 源码未变，复用旧 digest）；基础设施不变：mongo 6.0.20 / redis 7.4.2 / weaviate 1.25.7；**新增 neo4j 5.26.33-community**、`sandbox-script` 镜像（`sandbox-image` profile，不常驻） |
| 备份 | `/data/movo/backup/pre-v0.3.0-20261221`（volumes.tar.gz 97 MB + env.backup + override + SHA256SUMS） |
| 新卷/新密钥 | `neo4j-data` → `/data/movo/volumes/neo4j-data`（自动 chown 7474）；bootstrap 自动在 `runtime.env` 追加 3 个 Neo4j 密码（17 行）并生成 `neo4j-auth`（0444） |
| 容器 | 15 个运行容器全部 healthy（含 neo4j）；bootstrap Exited(0)；`document-worker` v0.3.0 起带健康检查 |
| 数据 | 108 个组织 Skill 全部保留且 enabled；组织「测试企业」/用户/模型/知识库正常；`setup/status` ready=true 6 项 ok |
| 端口 | 宿主仍仅 `192.168.111.122:3000/3100`；neo4j 的 7473/7474/7687 仅 expose 未发布 |
| 验收 | `ops/verify.sh` 通过（监听/健康/网络/卷/就绪/密钥）；`git merge` 唯一冲突 `.gitignore` 已解 |
