# MOVO · VM2 部署记录

> 记录时间：2026-12-13
> 主机：VM2 `movo` · 192.168.111.122
> 版本：MOVO Community `v0.2.10`（2026-12-04 发布）

---

## 一、概要

| 项 | 值 |
|---|---|
| 产品 | MOVO 社区版（基于 DeepSeek Harness 的企业 Agent 平台） |
| 部署形态 | Docker Compose，项目名 `movo` |
| 容器 | 14 个（13 个带健康检查，全部 healthy；`document-worker` 无健康检查，running） |
| 镜像 | 14 个，约 13 GiB |
| 系统 | Ubuntu 24.04.4 LTS，8 vCPU / 15 GiB |
| Docker | 29.10.2，Compose v5.8.1，storage driver `overlayfs`（containerd snapshotter） |
| 数据盘 | `/dev/sdb` 500 GiB XFS → `/data` |
| 占用 | `/` 20G/95G；`/data` 10G/500G；数据卷 307 MB |
| 初始化 | 2026-12-13 15:52（CST），组织「测试企业」，`ready=true` |

---

## 二、访问入口

| 入口 | 地址 | 说明 |
|---|---|---|
| 员工端 | `http://192.168.111.122:3000/` | 对话、研究、知识、文件与内容生成 |
| 管理后台 | `http://192.168.111.122:3000/admin/` | 组织、账号、模型、知识、Skill、审计 |
| 初始化 | `http://192.168.111.122:3000/admin/setup` | 一次性，已完成，现会跳转登录 |
| 插件页 | `http://192.168.111.122:3100/` | DSH 插件页面独立源 |
| Desktop 服务地址 | `http://192.168.111.122:3000` | 仅 MOVO Desktop 客户端使用 |

**账号**：初始化时由管理员设置，系统不保存明文；员工密码可在管理后台重置。

---

## 三、容器清单

| 服务 | 镜像 | 容器端口 | 作用 |
|---|---|---|---|
| gateway | `movo-gateway:v0.2.10` | 80 / 81 | 唯一入口，反代与静态资源 |
| user-web | `movo-user-web:v0.2.10` | 80 | 员工端 Vue 应用 |
| admin-web | `movo-admin-web:v0.2.10` | 80 | 管理后台 Vue 应用 |
| chat-api | `movo-chat-api:v0.2.10` | 8000 | 对话、任务、Agent、Skill 网关 |
| admin-api | `movo-admin-api:v0.2.10` | 8100 | 组织、用户、模型与平台管理 |
| document-api | `movo-document-parser:v0.2.10` | 8200 | 文档解析与检索 API |
| document-worker | `movo-document-parser:v0.2.10` | 8200 | 解析/向量化异步任务 |
| dsh-runtime-host | `movo-dsh-runtime-host:v0.2.10` | 8101 | DSH 运行时（规划、工具、子智能体） |
| sandbox-manager | `movo-sandbox-manager:v0.2.10` | 8300 | 沙箱容器生命周期 |
| sandbox-egress | `movo-sandbox-egress:v0.2.10` | 3128 | 沙箱出网代理 |
| deployment-observer | `movo-sandbox-manager:v0.2.10` | 8400 | 部署状态上报 |
| mongo | `mongo:6.0.20` | 27017 | 主数据库 |
| redis | `redis:7.4.2-alpine` | 6379 | 缓存与队列 |
| weaviate | `semitechnologies/weaviate:1.25.7` | 8080 | 向量库 |
| bootstrap | `alpine:3.21` | — | 一次性生成密钥后退出 |

---

## 四、网络与端口

**宿主只开两个端口，且只绑内网网卡：**

```
192.168.111.122:3000 -> gateway:80
192.168.111.122:3100 -> gateway:81
```

其余 12 个服务 **没有任何宿主机映射**（`docker port` 为空）。

| 网络 | 成员 | 属性 |
|---|---|---|
| `movo_public` | gateway、chat-api、dsh-runtime-host、sandbox-egress | 默认 bridge，可出网 |
| `movo_backend` | mongo、redis、weaviate、chat-api、admin-api、document-api、document-worker、dsh-runtime-host、sandbox-manager、deployment-observer | **`internal: true`**，不能出网 |

`sandbox-manager` 与 `deployment-observer` 挂载 `/var/run/docker.sock`（官方设计，用于起沙箱容器）。

---

## 五、存储布局

### 系统盘 `/`

| 路径 | 内容 |
|---|---|
| `/opt/movo` | 官方仓库 + 部署定制（git） |
| `/var/lib/docker` | 镜像与容器层（可重建） |
| `/opt/movo/.movo-runtime` | 部署状态目录（空） |

### 数据盘 `/data`

| 路径 | 用途 | 属主 |
|---|---|---|
| `/data/movo/volumes/mongo-data` | MongoDB 数据 | 999:999 |
| `/data/movo/volumes/redis-data` | Redis AOF | 999:999 |
| `/data/movo/volumes/weaviate-data` | 向量库 | root |
| `/data/movo/volumes/deployment-secrets` | **运行密钥（命根子）** | root |
| `/data/movo/volumes/dsh-runtime-data` | DSH 运行时状态 | root |
| `/data/movo/volumes/sandbox-workspaces` | 沙箱工作区 | root |
| `/data/movo/volumes/offline-packages` | 离线依赖缓存 | root |
| `/data/movo/volumes/askai-storage` | 用户上传文件 | root |
| `/data/movo/volumes/knowledge-storage` | 知识库原始文档 | root |
| `/data/movo/volumes/admin-static` | 管理端静态资源 | root |
| `/data/movo/backup` | 备份 | root 700 |
| `/data/movo/export` | 迁移包 | root |

> 卷名仍是 `movo_*`（官方命名），但物理落盘在 `/data`，通过 compose `driver_opts` 的 bind 实现。
> 数据根目录由 `.env` 的 `MOVO_DATA_ROOT` 控制（默认 `/data/movo`）；无 root 环境改这一行即可。

---

## 六、关键设计决策

1. **官方 `docker-compose.yml` 一字不改。**
   所有差异在 `docker-compose.override.yml` 和 `.env`，升级时冲突面最小。

2. **版本钉死 `v0.2.10`，不用 `latest`。**
   官方 README 明确要求生产固定版本；`latest` 无法回滚。

3. **数据全部 bind 到 `/data`，不移动 Docker data-root。**
   Docker 29 使用 containerd snapshotter，单改 `data-root` 不生效（VM1 已踩过）。镜像属于可重建缓存，数据才是资产。

4. **只绑内网 IP，不绑 `0.0.0.0`。**
   以后加公网网卡不会因为忘记改配置而裸奔。

5. **给文档解析、DSH Runtime、Mongo、Weaviate 设内存上限。**
   16 GiB 上跑 12+ 容器，宁可单任务失败，不拖垮整机。

6. **Mongo WiredTiger 缓存压到 512 MB。**
   官方默认取宿主内存 50%，会直接撑爆 1.5G 的 `mem_limit`。

7. **沙箱并发从 2 降到 1。**
   `MOVO_SANDBOX_MAX_CONCURRENT=1 / MAX_PENDING=4 / MAX_TASKS=6`。

8. **容器日志轮转 50m × 3。**
   否则 Mongo 与网关日志会把系统盘吃满。

9. **不使用 `./movo` 做生命周期操作。**
   官方启动器在 `deploy/cli/images.sh:30` 硬编码 `-f docker-compose.yml`，Compose 收到 `-f` 后**不再加载 override**。用它 `up/backup/restore` 会把端口退回 `0.0.0.0`、丢掉内存上限。

---

## 七、与官方默认的差异

| # | 项 | 官方 | 本部署 |
|---|---|---|---|
| 1 | 版本 | `latest` | `v0.2.10` |
| 2 | 数据 | named volume（`/var/lib/docker`） | bind 到 `/data/movo/volumes` |
| 3 | 端口 | `0.0.0.0:3000/3100` | `192.168.111.122:3000/3100` |
| 4 | 内存 | 无限制 | worker 4G、runtime 2G、chat 2G、mongo 1.5G、weaviate 1.5G |
| 5 | Mongo 缓存 | 宿主 50% | 512 MB |
| 6 | 日志 | 无上限 | 50m × 3 |
| 7 | 沙箱并发 | 2 / 8 / 10 | 1 / 4 / 6 |
| 8 | 依赖源 | 官方 | 阿里云 pip / npmmirror / 阿里云 apt |
| 9 | `ALLOWED_ORIGINS` | `http://localhost:3000` | 跟随 `PUBLIC_BASE_URL` |

---

## 八、踩坑与处理

| 问题 | 根因 | 处理 |
|---|---|---|
| 用 `./movo up` 会丢配置 | 启动器显式 `-f docker-compose.yml`，override 不参与 | 生命周期改用 `docker compose`，写进 CUSTOM.md |
| Mongo 可能被 OOM | 默认缓存取宿主内存 50% | `--wiredTigerCacheSizeGB 0.5` + `mem_limit 1536m` |
| bind 卷容器起不来 | bind 不复制镜像内目录属主 | 预建目录并 `chown 999:999` mongo/redis |
| `docker compose port` 误报泄漏 | 它会把 `expose` 也列出来 | 验收脚本改用 `docker port` + `ss -lntp` |
| 初始化模型测试 24 秒 | qwen3-8b 默认思考模式 | 属模型网关层问题，见迁移说明 |
| 旧 IP 导致长任务失败（VM1 经验） | 重建容器会换 IP | 本机未出现；迁移到生产时建议给固定 IP |

---

## 九、验证结果

**部署验收（`ops/verify.sh`）**

| 检查 | 结果 |
|---|---|
| 宿主监听 | 只有 `192.168.111.122:3000`、`:3100` |
| 其他服务端口 | 全部未发布 |
| 后端网络 | `internal=true`，10 个容器在内 |
| 10 个卷 | 全部指向 `/data/movo/volumes/*` |
| 就绪接口 | HTTP 200，6 项检测 `ok:true` |
| 密钥 | 14 个键，已导出备份 |

**迁移包还原演练（`ops/verify-bundle.sh`）**

```
PASS: 29   FAIL: 0
```

包含：SHA256、11 项必需文件、compose 可解析、14 个密钥键、Mongo 用还原数据启动（组织 4、员工 1、集合 81）、Redis 启动（key 5）、Weaviate 启动（schema 可读）、镜像齐全。

---

## 十、备份与迁移

| 脚本 | 作用 | 产物 |
|---|---|---|
| `ops/backup.sh` | 停库 → 打包卷 + `.env` → 起库 | `backup/<时间>/volumes.tar.gz`（约 1.7 MB） |
| `ops/migrate-export.sh` | 停库 → 打包卷 + 仓库 + 清单 → 校验 → 起库 | `export/movo-migration-<UTC>.tar.gz`（23 MB） |
| `ops/verify-bundle.sh` | 临时容器还原演练，29 项检查 | PASS/FAIL 报告 |
| `ops/migrate-restore.sh` | 目标机还原（拒绝覆盖、检查 IP、等就绪） | 运行中的实例 |
| `ops/verify.sh` | 端口 / 网络 / 卷 / 就绪 | 验收输出 |

**已产出的备份**

- `/data/movo/backup/drill-20261213T132343`（首次演练）
- `/data/movo/backup/post-init-20261213T155406`（初始化后）
- `/data/movo/export/movo-migration-20261213T082636Z.tar.gz`（迁移包，23 MB）

> 尚未配置定时任务。建议生产前加每日 03:00 备份 + 保留 14 天。

---

## 十一、日常运维

```bash
cd /opt/movo

# 状态 / 日志
docker compose -p movo ps
docker compose -p movo logs -f chat-api

# 启停
docker compose -p movo stop
docker compose -p movo up -d

# 验收
bash ops/verify.sh

# 备份 / 迁移包
bash ops/backup.sh
bash ops/migrate-export.sh
bash ops/verify-bundle.sh /data/movo/export/movo-migration-*.tar.gz

# 升级（先备份）
# 1. git fetch upstream --tags
# 2. git merge <新tag>（在 custom/main）
# 3. 改 .env 的 MOVO_VERSION
# 4. docker compose -p movo pull && docker compose -p movo up -d
```

**仓库**

- `upstream` = `https://github.com/himovo/movo`
- `origin` = `git@github.com:BiaogeAI002/my-MOVO.git`
- `main` 跟随 upstream；`custom/main` 放部署差异
- 部署密钥：`/root/.ssh/movo_deploy`（GitHub Deploy Key，write）

---

## 十二、已知限制

1. **无域名、无 TLS**：只有内网 HTTP。生产要加反向代理 + 证书。
2. **CPU 推理约 5 tok/s**，且 qwen3-8b 默认思考模式，对话偏慢。
3. **模型依赖 VM1**：`http://192.168.111.121:4000/v1`。VM1 不可用则 MOVO 无法对话。
4. **沙箱挂 docker.sock**：能发 Skill 的人接近宿主机 root。生产建议拆独立沙箱主机。
5. **备份在本机 `/data`**：没有异地副本。
6. **监控只有采集、没有告警出口**：VM2 有独立 `mon-agent`（node/cadvisor/mongo/redis/weaviate exporter），VM1 Prometheus 已在抓取；但 Alertmanager 没有通知渠道。
7. **管理员密码未记录**：由初始化人保管。
8. **许可证**：MOVO Community License，允许内部使用，不允许白标/对外多租户 SaaS。

---

## 十三、变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-13 | 首次部署 v0.2.10；数据落 `/data`；端口收敛；初始化完成 |
| 2026-12-13 | 增加迁移工具链（export / restore / verify），演练 29/29 通过 |
