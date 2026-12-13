# MOVO · VM2 迁移说明

> 适用：把 VM2 上的 MOVO 完整搬到另一台机器（生产/灾备/重建）
> 前提：目标机可以安装 Docker，并能获得镜像
> 当前数据量：307 MB（迁移包 23 MB），停服务约 1–2 分钟
> **目标环境不给 root？先读 `VM2-MOVO-无root迁移说明.md`。**

---

## 一、迁移包里有什么

`ops/migrate-export.sh` 产出的 `movo-migration-<UTC>.tar.gz`：

| 内容 | 说明 |
|---|---|
| `volumes/` | 10 个数据卷的全部文件（Mongo、Redis AOF、Weaviate、文档、上传、密钥） |
| `.env` | 版本、端口、绑定 IP、沙箱并发等部署参数 |
| `docker-compose.override.yml` | 端口绑定、内存上限、卷落盘位置 |
| `docker-compose.yml` + 全部源码 | 官方 v0.2.10 的完整仓库，**不依赖 GitHub** |
| `.git` | 含 `main` / `custom/main` 历史，便于后续升级 |
| `ops/` | 备份、导出、还原、演练、验收脚本 |
| `CUSTOM.md` | 差异与决策记录 |
| `MANIFEST.md` | 版本、commit、镜像清单、卷体积、导出时间 |

**包内不含：**

| 缺失项 | 原因 | 怎么办 |
|---|---|---|
| 容器镜像（约 13 GB） | 体积大且可重建 | 目标机能出网就 `docker compose pull`；否则 `docker save` 带走 |
| Ollama 权重（6.4 GB） | 在 VM1，不在 MOVO | 目标机重新 `ollama pull`，或从 VM1 拷贝 |
| LiteLLM / 模型网关 | 独立服务 | 单独迁移，见 VM1 文档 |
| 监控数据 | Prometheus 在 VM1 | 不在本次范围 |
| TLS 证书 | 目前没有 | 生产接入时新建 |

---

## 二、目标机前置条件

| 项 | 要求 |
|---|---|
| 系统 | Ubuntu 24.04（或同族） |
| CPU/内存 | 8 vCPU / 16 GiB 起 |
| 磁盘 | 系统盘 ≥ 50 G；数据盘挂到 `/data`（XFS/ext4） |
| Docker | Engine 27+，建议与本机同为 29.x；Compose v2 |
| 网络 | 能与模型网关互通（默认 `192.168.111.121:4000`） |
| 端口 | 3000、3100 可用 |
| 账号 | root |

**镜像**：14 个，约 13 GiB。三选一：

```bash
# A. 目标机能访问 GHCR
docker compose -p movo pull

# B. 源机导出、目标机导入（离线）
# 源机：
docker save $(docker compose -p movo config --images | sort -u) | gzip > movo-images.tar.gz
# 目标机：
gunzip -c movo-images.tar.gz | docker load

# C. 内网 registry：改 .env 的 MOVO_IMAGE_PREFIX
```

---

## 三、迁移步骤

### 1. 源机导出

```bash
cd /opt/movo
bash ops/migrate-export.sh
# 产物：/data/movo/export/movo-migration-<UTC>.tar.gz（约 23 MB）
```

脚本会先停全部容器（保证 WiredTiger 与 Redis AOF 一致），打包完成后自动拉起并等待就绪。

### 2. 传输

```bash
scp /data/movo/export/movo-migration-*.tar.gz* root@新机:/data/
```

**`.sha256` 一起传**，还原脚本要靠它校验。

### 3. 目标机验包（强烈建议）

```bash
# 需要先把脚本放到目标机；没有仓库时可直接从包里取
tar -xzf movo-migration-*.tar.gz -C /tmp/movo-boot ops/verify-bundle.sh --strip-components=0
bash /tmp/movo-boot/ops/verify-bundle.sh /data/movo-migration-*.tar.gz
```

会做 29 项检查：SHA256、必需文件、compose 解析、14 个密钥键、Mongo 用还原数据启动并统计组织/账号、Redis AOF、Weaviate schema、镜像齐全。

### 4. 目标机还原

```bash
# 建议：把包内 ops 先解出来
mkdir -p /opt/movo && tar -xzf /data/movo-migration-*.tar.gz -C /opt/movo ops

bash /opt/movo/ops/migrate-restore.sh /data/movo-migration-*.tar.gz
```

脚本会：

1. 校验 SHA256；
2. 拒绝覆盖正在运行的实例（除非 `--force`）；
3. **检查 `MOVO_BIND_IP` 是否在本机存在**，不存在直接拒绝，避免“起不来还不知道为什么”；
4. 目标机没有仓库时，从包里完整恢复（含 `.env` 与 override）；
5. 恢复 10 个卷，并把 mongo/redis 目录 `chown 999:999`；
6. 检查镜像，缺则尝试拉取；
7. 启动并等待 `/admin-api/api/setup/status` 返回 200。

### 5. 还原后验证

```bash
bash /opt/movo/ops/verify.sh
```

应看到：只有 `3000/3100` 监听、`movo_backend` 为 `internal=true`、10 个卷都在 `/data`、就绪接口 200。

---

## 四、换 IP / 域名时必须改的地方

**这是最容易漏的部分。** 分两层：配置文件里的、数据库里的。

### 4.1 配置文件（`.env`）

| 变量 | 改什么 |
|---|---|
| `MOVO_BIND_IP` | 新机实际内网 IP；不改则容器端口绑不上 |
| `PUBLIC_BASE_URL` | `http://新IP:3000`；用于生成员工端、管理端、Desktop 连接地址 |
| `MOVO_PORT` / `MOVO_PLUGIN_UI_PORT` | 端口冲突时才改 |

> `ALLOWED_ORIGINS` 在 override 里引用 `PUBLIC_BASE_URL`，改一处即可，不用改两处。

改完必须重建容器：

```bash
docker compose -p movo up -d
```

### 4.2 数据库里（MongoDB）

| 位置 | 说明 |
|---|---|
| **模型 Base URL** | 初始化时填的 `http://192.168.111.121:4000/v1` 存在 Mongo 里，**不会随 `.env` 变化**。模型网关换地址后，必须进管理后台改模型配置并重新测试 |
| 外部工具 / MCP / Webhook | 如果以后接了业务系统，URL 也存在库里，要逐条核对 |
| 知识库连接器 | 同上 |

> 模型 API Key 是加密存的，密钥在 `deployment-secrets` 卷里。**只要这个卷一起搬，Key 就能解开**；但如果卷丢了，Key 全部作废。

### 4.3 反向代理与证书（生产新增）

现在 3000 直接绑内网。生产建议：

1. `.env` 改 `MOVO_BIND_IP=127.0.0.1`；
2. 前面加 nginx/Caddy，443 终结 TLS；
3. `PUBLIC_BASE_URL=https://movo.example.com`；
4. Desktop 连接地址重新生成（初始化完成页/管理后台可查）。

---

## 五、模型网关的衔接

MOVO 不跑模型，只消费 OpenAI 兼容端点。

| 项 | 当前值 |
|---|---|
| Base URL | `http://192.168.111.121:4000/v1` |
| 对话模型 | `qwen3-8b` |
| 向量模型 | `bge-m3`（1024 维） |
| 虚拟密钥 | alias `movo-platform`，只允许上面两个模型 |

迁移时：

1. 模型网关地址不变 → 无需改库；
2. 地址变了 → 后台改模型配置，重新点“测试”；
3. 网关重建导致容器 IP 变化 → 用服务名或固定 IP，别用临时容器 IP（VM1 踩过：LiteLLM 重建后旧 IP 失效，长任务失败）；
4. `qwen3-8b` 默认思考模式，连通测试约 24 秒。想更快，在 LiteLLM 层对该模型默认 `reasoning_effort: "none"`（实测同一问题 0.75 秒）。

---

## 六、恢复后检查清单

- [ ] `docker compose -p movo ps`：14 个容器，13 healthy + document-worker running
- [ ] `ss -lntp`：只有 `3000/3100`，且绑的是新 IP
- [ ] `docker network inspect movo_backend`：`internal=true`
- [ ] `docker volume inspect movo_mongo-data`：`device` 指向 `/data/movo/volumes/mongo-data`
- [ ] `curl /admin-api/api/setup/status`：`ready=true`，组织名正确
- [ ] 管理员能登录，员工能登录
- [ ] 发起一次对话，模型返回正常
- [ ] 上传一份文档，解析与入库正常（可选）
- [ ] `bash ops/verify.sh` 全绿

---

## 七、回滚

迁移不修改源机数据（导出只是停一下容器）。若目标机失败：

1. 源机 `docker compose -p movo up -d` 即可恢复原状；
2. 目标机 `docker compose -p movo down` 后删掉 `/data/movo` 重来；
3. 迁移包保留不动，可重复还原（`--force`）。

---

## 八、已知限制

1. **停服务窗口**：导出/备份都会停全部容器。当前数据量下 1–2 分钟；数据长大后会变长。要零停机需上副本集或 `mongodump` 增量方案。
2. **迁移包不含镜像**：离线环境要额外搬 13 GB。
3. **沙箱依赖 Docker socket**：目标机 Docker 版本差异过大可能影响沙箱；建议同大版本。
4. **项目名不能改**：沙箱管理器用 `movo` 拼容器名与卷名，改名会导致沙箱失效。
5. **许可证**：社区版允许内部使用，不允许白标或对外多租户 SaaS。

---

## 九、时间预估

| 步骤 | 当前数据量 | 说明 |
|---|---|---|
| 导出 | ~1 分钟 | 停服务 + 压缩 307 MB |
| 传输 | 取决于网络 | 23 MB |
| 验包 | ~40 秒 | 起临时 Mongo/Redis/Weaviate |
| 还原 | ~2 分钟 | 复制卷 + 起栈 + 等就绪 |
| 验证 | ~1 分钟 | 验收脚本 + 登录 |

**合计约 5 分钟**（不含镜像传输）。
