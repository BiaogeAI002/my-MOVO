# MOVO · VM2 凭据清单

> 本文件**不包含任何明文密码**，只记录“什么凭据在哪、怎么读、能不能再生”。
> 明文版本只放在 VM2：`/root/CREDENTIALS.md`（600，仅 root）。
> 读取：`ssh root@192.168.111.122 'cat /root/CREDENTIALS.md'`

---

## 一、清单

| # | 凭据 | 位置 | 读取方式 | 可再生 |
|---|---|---|---|---|
| 1 | MOVO 管理员账号 | 初始化时由管理员设置 | 无（系统不存明文） | 否，需按官方方式重置 |
| 2 | MOVO 员工账号 | 同上 | 管理后台可重置 | 是（管理员重置） |
| 3 | 运行密钥 `runtime.env` | 卷 `movo_deployment-secrets` | 见下方命令 | **部分不可再生** |
| 4 | LiteLLM 虚拟密钥 | `/root/movo-litellm.key`（600） | `cat` | 是（LiteLLM 后台撤销重发） |
| 5 | SSH root | 系统账户 | 按服务器规划文档 | 是（`passwd`） |
| 6 | MongoDB | 无认证 | — | — |
| 7 | Redis | 无认证 | — | — |
| 8 | Weaviate | 匿名访问 | — | — |
| 9 | GitHub 部署密钥 | `/root/.ssh/movo_deploy`（600） | `cat /root/.ssh/movo_deploy.pub` | 是（GitHub 重新添加） |
| 10 | 备份/迁移包 | `/data/movo/backup`、`/data/movo/export` | — | 内含 3 的副本，按敏感文件对待 |

---

## 二、运行密钥（最重要）

位置：卷 `movo_deployment-secrets`，文件 `runtime.env`（容器内 `/run/askai-secrets/runtime.env`）。

```bash
docker run --rm -v movo_deployment-secrets:/s:ro alpine:3.21 cat /s/runtime.env
```

共 14 个键：

```
END_USER_AUTH_SECRET
ASKAI_ADMIN_JWT_SECRET
ADMIN_BACKEND_SERVICE_TOKEN
ASKAI_ADMIN_BACKEND_SERVICE_TOKEN
MODEL_CONFIG_SECRET
DSH_MODEL_GATEWAY_SIGNING_SECRET
DSH_RUNTIME_HOST_TOKEN
DOCUMENT_PROCESSING_SERVICE_TOKEN
ASKAI_ADMIN_DOCUMENT_PROCESSING_SERVICE_TOKEN
MOVO_DOC_PROCESSING_SERVICE_TOKEN
ASKAI_ADMIN_DOCUMENT_PROCESSING_CALLBACK_TOKEN
MOVO_DOC_PROCESSING_CALLBACK_TOKEN
MOVO_DOC_PROCESSING_ADMIN_JWT_SECRET
MOVO_SANDBOX_MANAGER_TOKEN
```

**三个不能随便动的：**

| 键 | 作用 | 丢失/更换的后果 |
|---|---|---|
| `MODEL_CONFIG_SECRET` | 加密后台保存的模型 API Key | **已存模型凭证全部解不开，只能重新录入** |
| `ASKAI_ADMIN_JWT_SECRET` | 管理端会话签名 | 所有管理员被强制登出 |
| `MOVO_SANDBOX_MANAGER_TOKEN` | 沙箱管理接口鉴权 | 沙箱起不来，需同步重建 |

> 这个卷已随备份和迁移包一起保存。**恢复时必须原样带回，不能重新生成。**

---

## 三、LiteLLM 虚拟密钥

- 位置：VM2 `/root/movo-litellm.key`（600，26 字节）
- 别名：`movo-platform`
- 权限：只允许 `qwen3-8b`、`bge-m3` 两个模型
- 用途：MOVO 初始化时填在“基础对话模型 / Embedding”里

```bash
cat /root/movo-litellm.key
```

**撤销与重发**：在 VM1 的 LiteLLM 后台（`http://192.168.111.121:4000/ui`）删除该 Key，重新生成后：
1. 更新 `/root/movo-litellm.key`；
2. 管理后台 → 模型配置 → 改 API Key → 重新测试。

> 不要用 LiteLLM 的 **master key** 给业务系统。master key 在 VM1 `/opt/weknora/.env`，权限最高。

---

## 四、MOVO 账号

初始化时设置，系统只存哈希，**无法读出明文**。

| 角色 | 说明 |
|---|---|
| 管理员 | 登录 `/admin/`，管理组织、模型、知识、Skill、审计 |
| 员工 | 登录 `/`，使用对话、研究、知识、文件 |

- 员工密码：管理员在后台重置。
- 管理员密码：若遗失，按官方文档重置（通常需要数据库操作或重新初始化）。**生产前应把管理员密码纳入密码管理器。**

---

## 五、为什么 Mongo/Redis/Weaviate 没有密码

官方 compose 里这三个服务不设认证，靠网络隔离保护：

- 都不发布宿主机端口；
- 都在 `movo_backend`（`internal: true`）；
- 只有 `app`/`gateway` 能访问。

**因此：任何情况下不要给它们加 `ports:` 映射。** 一旦映射到宿主机，等于把无认证数据库暴露给整个内网。

---

## 六、备份与迁移包的安全

`/data/movo/backup/*` 与 `/data/movo/export/*.tar.gz` 里包含：

- `runtime.env` 全部密钥
- MongoDB 全部业务数据
- 管理员/员工的密码哈希

**按“等同于数据库副本”对待**：目录 700、文件 600，传输走 SSH，不要放共享盘或聊天工具。

---

## 七、轮换建议

| 场景 | 动作 |
|---|---|
| 人员离职 | 重置其 MOVO 账号；撤销其 LiteLLM Key |
| 怀疑泄露 | 撤销 LiteLLM 虚拟 Key → 后台更新；`ASKAI_ADMIN_JWT_SECRET` 换新并重启（会踢下线） |
| 迁移到生产 | 重新签发 LiteLLM Key；给管理员设新密码；SSH 改用密钥登录 |
| **不要做** | 删掉 `deployment-secrets` 卷“重新生成”——模型凭证会全部作废 |

---

## 八、明文文档

```
/root/CREDENTIALS.md      600  root:root
```

包含：LiteLLM 虚拟密钥实际值、各凭据读取命令、`runtime.env` 的导出位置。
不包含：MOVO 管理员/员工密码（初始化人自持，系统不可读）。
