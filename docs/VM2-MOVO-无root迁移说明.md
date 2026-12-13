# MOVO · VM2 无 root 迁移说明

> 背景：当前 VM2 的 MOVO 是用 root 部署的（Docker、`/data`、`chown 999`）。
> 生产环境不一定给 root。本文说明：**不给 root 时，哪些能做、哪些做不了、具体怎么搬。**
> 对应部署记录：`MOVO-VM2-部署记录.md`；有 root 的迁移：`VM2-MOVO-迁移说明.md`。

---

## 结论先看

| 目标环境给你什么 | MOVO 能否完整运行 | 要做的事 | 工作量 |
|---|---|---|---|
| sudo（需审批） | 能 | 与现有迁移完全一样 | 小 |
| 普通用户 + docker 组 | 能 | 改数据目录；其余不变 | 小 |
| rootless Docker / Podman | 能（沙箱可用） | 改数据目录 + socket 路径 | 中 |
| 只给 k8s namespace | **不能完整运行** | 关沙箱、重写编排 | 大 |
| 完全不给容器 | 不能 | 只能源码模式 + 外部数据库 | 不建议 |

**一个容易误判的点**：对方说“不给 root，但把你加进 docker 组”，其实等于给了 root——docker 组能挂宿主目录、能起 privileged 容器。真正的“无 root”是 rootless 或 k8s namespace。

---

## 一、MOVO 到底哪里依赖 root

| 操作 | 是否必须 root | 无 root 时的影响 | 替代做法 |
|---|---|---|---|
| 安装 Docker | 是（一次性） | 装不了 | 平台预装，或 rootless 安装也需一次 sudo |
| 绑定 3000 / 3100 | **否**（都 >1024） | 无 | — |
| 绑定 80 / 443 | 是 | MOVO 不需要 | 反代或平台 LB 终结 |
| 写 `/data` | 是（系统目录） | 不能 | `MOVO_DATA_ROOT` 改到用户目录 |
| `chown 999` 卷目录 | 是 | 不能 | rootless 下不需要；rootful 下用容器 chown |
| 挂 `/var/run/docker.sock` | 是（读 socket） | 沙箱不可用 | 改挂 rootless socket，或关沙箱 |
| 设 `mem_limit` | 否（但需 cgroup 委派） | rootless 下可能不生效 | 平台开启 cgroup v2 delegation |
| 写 `/etc/cron.d` | 是 | 不能 | `crontab -e` |
| 读 `/data/movo/volumes` | 是（属主 root） | 普通用户读不了 | 用容器打包（有 docker 权限时） |

**MOVO 比 VM1 简单的地方**：它不绑 80/443，没有 privileged 服务，唯一的高权限点是那两个挂 `docker.sock` 的容器。

---

## 二、路径 A：普通用户 + docker 组

这是最常见的“不给 root”。操作最简单，但要清楚它仍然是 root 等价权限。

### 步骤

1. 数据目录改到用户可写位置（`.env`）：

```env
MOVO_DATA_ROOT=/home/movo/data
```

2. 预建 10 个卷目录：

```bash
for v in deployment-secrets mongo-data redis-data weaviate-data dsh-runtime-data \
         sandbox-workspaces offline-packages askai-storage knowledge-storage admin-static; do
  mkdir -p /home/movo/data/volumes/$v
done
```

3. 启动：

```bash
cd /opt/movo
docker compose -p movo up -d
```

4. 验证：`bash ops/verify.sh`。

### 这个场景的两个坑

**坑 1：卷属主。**
容器仍以 root 运行，写出来的文件属主是 root。普通用户 `ls` 可能进不去，备份也不能直接 `tar`。用容器打包：

```bash
docker run --rm -v /home/movo/data/volumes:/src:ro -v "$PWD":/out alpine:3.21 \
  tar -czf /out/volumes.tar.gz -C /src .
```

**坑 2：从 rootful 机器恢复过来的属主。**
迁移包里的文件是 `999:999`（mongo/redis）。非 root 用户 `cp -a` 无法保留 999，会变成自己；容器里的 mongo 是 999，反而写不了。
解决：恢复时用一次性 root 容器执行拷贝，或让平台先 `chown -R 999:999`。

---

## 三、路径 B：rootless Docker（推荐的真无 root）

### 平台侧一次性准备（你做不了）

```bash
grep "$USER" /etc/subuid /etc/subgid      # 必须有映射，例如 user:100000:65536
loginctl enable-linger "$USER"            # 退出登录后容器继续跑
dockerd-rootless-setuptool.sh install      # 需要一次 sudo
```

要求：cgroup v2 + systemd delegation（否则 `mem_limit` 不生效）。

### 你的环境

```bash
export XDG_RUNTIME_DIR=/run/user/$(id -u)
export DOCKER_HOST=unix://$XDG_RUNTIME_DIR/docker.sock
docker info
```

### 改动一：数据目录

```env
MOVO_DATA_ROOT=/home/movo/data
```

目录由你自己创建，**不要 chown 999**——rootless 下容器 uid 会自动映射到你的 subuid 范围。

### 改动二：docker.sock 路径

官方 compose 写死了 `/var/run/docker.sock`，rootless 的 socket 在 `$XDG_RUNTIME_DIR/docker.sock`。
新增 `docker-compose.rootless.yml`（`!override` 需要 Compose ≥ 2.24）：

```yaml
services:
  sandbox-manager:
    volumes: !override
      - deployment-secrets:/run/askai-secrets:ro
      - sandbox-workspaces:/workspaces
      - offline-packages:/offline-packages
      - dsh-runtime-data:/runtime-data
      - ${XDG_RUNTIME_DIR}/docker.sock:/var/run/docker.sock

  deployment-observer:
    volumes: !override
      - deployment-secrets:/run/askai-secrets:ro
      - ${XDG_RUNTIME_DIR}/docker.sock:/var/run/docker.sock
      - ./.movo-runtime:/deployment:ro
      - sandbox-workspaces:/workspaces:ro
```

启动时必须把三个文件都列出来（指定 `-f` 后不再自动加载 override）：

```bash
docker compose -p movo \
  -f docker-compose.yml \
  -f docker-compose.override.yml \
  -f docker-compose.rootless.yml \
  up -d
```

### 改动三：端口绑定

rootless 的端口转发对“指定宿主 IP”支持不稳定。若 `MOVO_BIND_IP` 绑不上：

- 推荐：改 `MOVO_BIND_IP=127.0.0.1`，前面放 nginx/Caddy，由它监听内网 IP；
- 不推荐：`0.0.0.0` 再靠防火墙限制来源。

### 会丢什么

| 能力 | 影响 |
|---|---|
| privileged 容器 | 不可用。MOVO 本身不需要，但 `mon-agent` 的 cadvisor 用不了 |
| 低端口 80/443 | 不可用。MOVO 用 3000/3100，无影响 |
| 存储性能 | 通常用 fuse-overlayfs，镜像解压慢 20–40%；新内核可用 native overlay |
| 网络吞吐 | 走 slirp4netns，略降，内部服务间通信不受影响 |

### 沙箱在 rootless 下能不能用

能用。`sandbox-manager` 通过你用户空间的 Docker socket 起兄弟容器，权限仍被限制在你的用户命名空间里。
**这比 rootful 下挂 socket 安全得多**：即使沙箱被攻破，拿到的也是你的普通用户权限，不是宿主 root。

---

## 四、路径 C：只给 k8s namespace

先说结论：**这是重写，不是迁移。**

### 三个硬事实

1. **MOVO 没有官方 Helm chart**（截至 `v0.2.10`，仓库只有 Compose）。
2. 沙箱模型是“用 Docker API 起兄弟容器”，k8s 里没有对应物。
3. 因此必须**关掉沙箱 profile**，核心功能才跑得起来。

### 能做的映射

| Compose | k8s |
|---|---|
| gateway / user-web / admin-web | Deployment + Service |
| chat-api / admin-api / document-api | Deployment + Service |
| document-worker | Deployment（无 Service） |
| dsh-runtime-host | Deployment + Service |
| mongo / redis / weaviate | StatefulSet + PVC，或用外部托管 |
| 10 个 named volume | PVC（RWX 需要 NFS/CephFS） |
| `ports: 3000` | Ingress + TLS |
| `deployment-secrets` | Secret（**必须原样导入**） |

### 做不到的

- Skill / 脚本执行（沙箱）
- 依赖沙箱状态的运行治理能力
- `deployment-observer` 的容器状态探测（没有 Docker API）

### 数据怎么进

- Mongo：`mongodump` 导出后用 `kubectl exec` 导入，或直接恢复到外部 MongoDB；
- 文件（askai-storage / knowledge-storage）：`kubectl cp` 或对象存储；
- 密钥：`kubectl create secret generic`，**`MODEL_CONFIG_SECRET` 不能换**，否则模型凭证解不开。

> 建议：先在普通 VM 上跑通“无沙箱 Compose”版本，确认业务能接受，再决定是否上 k8s。

---

## 五、完全禁止 docker.sock：降级模式

如果平台不允许挂 socket，可以关掉沙箱：

```env
# .env
COMPOSE_PROFILES=
# 注释掉下面这行
# MOVO_SANDBOX_MANAGER_URL=http://sandbox-manager:8300
```

结果：

| 变化 | 说明 |
|---|---|
| 容器 14 → 12 | `sandbox-manager`、`sandbox-egress` 不再启动 |
| Skill / 脚本执行 | 不可用 |
| 对话、知识、文档解析、内容生成 | **不受影响** |
| `deployment-observer` | 仍会尝试挂 socket；完全禁止时需再覆盖它的 volumes 去掉该挂载 |
| 管理后台“部署检测” | 去掉 socket 后返回 503，不影响业务功能 |

> 这比在 k8s 里硬上 DinD 安全，也比给容器 privileged 强。

---

## 六、无 root 时怎么取迁移数据

`ops/migrate-export.sh` 需要两件事：能访问 Docker、对数据目录可写。

| 场景 | 能否直接跑 | 做法 |
|---|---|---|
| rootful + root | 能 | `bash ops/migrate-export.sh` |
| 普通用户 + docker 组 | 不能（`/data` 不可写、文件不可读） | 用容器打包（见下） |
| rootless | 能 | 数据目录本来就是你的 |
| k8s | 不能 | `kubectl exec` + `mongodump` |

**docker 组场景的容器打包方式**（docker 组等价 root，所以能读 root 文件）：

```bash
cd /opt/movo
docker run --rm \
  -v /data/movo/volumes:/src:ro \
  -v "$PWD":/out \
  -v /opt/movo/.env:/src-env/.env:ro \
  alpine:3.21 sh -c 'tar -czf /out/volumes.tar.gz -C /src . && cp /src-env/.env /out/env'
```

然后按 `VM2-MOVO-迁移说明.md` 的步骤，在目标机用 `migrate-restore.sh` 还原。

---

## 七、卷属主对照

| 卷 | 容器内用户 | rootful 宿主属主 | rootless 宿主属主 |
|---|---|---|---|
| `mongo-data` | 999 | 999:999 | 你的 subuid（自动） |
| `redis-data` | 999 | 999:999 | 你的 subuid（自动） |
| `weaviate-data` | root | root:root | 你的 uid |
| 其余 7 个 | root | root:root | 你的 uid |

**规则：**

- rootful：mongo/redis 必须 999，其余 root；恢复脚本在 root 下会自动 chown。
- rootless：全部由你拥有，不要手工 chown。
- 平台开了 `userns-remap`：bind 目录必须落在 remap 范围（如 `100000:65536`），这需要平台配合，用户自己改不了。

---

## 八、开工前要问平台的 10 个问题

1. 给的是 sudo、docker 组，还是 rootless？
2. Docker 版本与存储驱动是什么？
3. 是否允许挂载 `/var/run/docker.sock`？（决定沙箱能不能用）
4. 3000 / 3100 能否绑定内网 IP？
5. 数据目录给多大、在哪个路径、属主是谁？
6. 是否启用 `userns-remap`？
7. 能否访问 `ghcr.io`？不能的话有没有内网 registry？
8. 能否访问模型网关（默认 `192.168.111.121:4000`）？
9. cgroup v2 是否委派？（决定内存上限是否生效）
10. TLS 由谁终结：平台 LB、反代，还是容器内？

---

## 九、有 root 与无 root 的差异对照

| 项 | 有 root | 无 root（docker 组） | 无 root（rootless） |
|---|---|---|---|
| 数据位置 | `/data` | 用户目录 | 用户目录 |
| 卷属主 | 手工 `chown 999` | root（容器写） | 自动映射 |
| docker.sock | `/var/run/docker.sock` | 同左 | `$XDG_RUNTIME_DIR/docker.sock` |
| 端口 | 绑内网 IP | 绑内网 IP | 可能只能 127.0.0.1 |
| 沙箱 | 可用 | 可用 | 可用（更安全） |
| 监控 cadvisor | 可用 | 可用 | 不可用 |
| 迁移脚本 | 直接跑 | 需容器打包 | 直接跑 |
| 安全边界 | 容器 root ≈ 宿主 root（除 socket） | **≈ root** | 用户命名空间 |

---

## 十、结论

- **最省事**：普通用户 + docker 组，改一个 `MOVO_DATA_ROOT` 就能跑。但请把它当 root 对待。
- **真正无 root**：rootless Docker，改两处（数据目录、socket 路径），14 个容器功能基本完整。
- **只给 namespace**：关沙箱、重写编排，**不是无缝迁移**，要按项目排期。
- **数据不用重建**：三种路径都还原同一份迁移包；差异只在“数据放哪、socket 怎么挂、端口怎么绑”。

> 当前 VM2 已把数据根目录参数化为 `MOVO_DATA_ROOT`，`ops/` 脚本也不再强制 root。
> 迁移到无 root 环境时，改 `.env` 一行 + 加一个 rootless override 即可，不用改官方 compose。
