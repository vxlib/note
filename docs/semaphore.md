# Semaphore UI 接入指南

> 把 ops-collect 接入 Semaphore UI，实现"变更前配置采集"的批量、留痕、可审计执行。

---

## 一、整体链路

```
┌──────────────────────────────────────────────────────────────┐
│  Semaphore UI (runner)                                        │
│                                                              │
│   Task Template (Ansible)  ──►  ansible/site.yml              │
│                                    │                         │
│                                    ▼                         │
│                          roles/opscollect                    │
│                                    │                         │
│          ┌─────────────────────────┼──────────────────┐      │
│          ▼                         ▼                  ▼      │
│    Linux 主机                  Windows 主机        归档回传    │
│    采集脚本                       采集脚本          (runner)   │
│          │                         │                  │      │
│          └──────────┬──────────────┘                  │      │
│                     ▼                                 ▼      │
│              <host>_<label>_<ts>.tar.gz        artifacts/  │
│              + .summary.json                    <host>/    │
│                     │                                 │      │
│                     └────────► 控制机 / CMDB 附件 ◄────┘      │
└──────────────────────────────────────────────────────────────┘
```

**关键点**：采集在**目标主机本地**执行（不经控制机中转），归档通过 Ansible `fetch` 回传到 runner 集中留存。

---

## 二、前置条件

| 项 | 要求 |
|---|---|
| Semaphore 版本 | 2.9+ （需支持 Ansible Playbook 模板与 task_params 覆盖） |
| 仓库 | 本项目已推送到 Git：`https://github.com/vxlib/note.git` |
| Runner | 能 SSH/WinRM 访问目标主机；对目标主机有写权限（用于下发脚本到临时目录） |
| 目标主机 | Linux 需 bash；Windows 需 PowerShell 5.1+ |
| 凭据 | 在 Semaphore Key Store 中配置 SSH 密钥或密码，**不要写进 inventory** |

---

## 三、方式 A：一键脚本初始化（推荐）

脚本会创建项目、仓库、清单、任务模板四样东西。

```bash
export SEMAPHORE_URL=https://semaphore.example.com
export SEMAPHORE_TOKEN=<API Token>      # Semaphore UI → 用户设置 → API Token
export SEMAPHORE_REPO=https://github.com/vxlib/note.git

bash semaphore/setup-semaphore.sh
```

先干跑一遍，确认载荷无误再实际执行：

```bash
bash semaphore/setup-semaphore.sh --dry-run
```

`--dry-run` 只打印将要提交的 API 载荷，不连接 Semaphore、不做任何变更。

可用环境变量：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `SEMAPHORE_URL` | 必填 | Semaphore 地址 |
| `SEMAPHORE_TOKEN` | 必填 | API Token |
| `SEMAPHORE_PROJECT` | `ops-collect` | 项目名 |
| `SEMAPHORE_REPO` | `https://github.com/vxlib/note.git` | 仓库地址 |
| `SEMAPHORE_BRANCH` | `main` | 分支 |
| `SEMAPHORE_INVENTORY` | `ansible/inventory.example` | 清单文件路径 |
| `SEMAPHORE_PLAYBOOK` | `ansible/site.yml` | playbook 路径 |

---

## 四、方式 B：UI 手工配置

### 4.1 创建项目
`Projects → New Project`，名称 `ops-collect`，类型 Ansible。

### 4.2 添加仓库
`Project → Repositories → New Repository`：

| 字段 | 值 |
|---|---|
| Name | `note` |
| Git URL | `https://github.com/vxlib/note.git` |
| Branch | `main` |
| SSH Key | 选一个只读公钥的 Key（用于拉仓库） |

### 4.3 添加清单（Inventory）
`Project → Inventories → New Inventory`：

| 字段 | 值 |
|---|---|
| Name | `ops-collect-inventory` |
| Type | **File** |
| Inventory | `ansible/inventory.example` |
| Description | 变更前置采集目标清单 |

> **File 类型**的清单内容直接取自仓库中的文件，改主机只需改 Git 仓库，无需动 Semaphore 配置——这正是配置即管理的意义。

### 4.4 添加 Variable Group
`Project → Environment → New Environment`：

| 变量名 | 值 | 说明 |
|---|---|---|
| `opscollect_label` | `change` | 归档标签，建议每次填变更单号 |
| `opscollect_fetch_dir` | `/opt/ops-collect/artifacts` | runner 上的回传目录（**必须可写**） |
| `opscollect_include_secrets` | `false` | 是否采集敏感项 |

> `opscollect_fetch_dir` 若指向 runner 容器内路径，容器销毁后归档会丢失。生产建议挂载宿主机目录或对象存储卷。

### 4.5 创建任务模板
`Task Templates → New Template → Ansible Playbook`：

| 字段 | 值 |
|---|---|
| Name | `变更前置配置采集` |
| App | Ansible |
| Repository | `note`（上一步创建的） |
| Playbook | `ansible/site.yml` |
| Inventory | `ops-collect-inventory` |
| Variable Groups | 勾选上一步创建的 Environment |
| Extra CLI arguments | `["--forks", "20"]` |

**Advanced options / Prompts**：

| 选项 | 建议 |
|---|---|
| Allow override arguments in task | ✅ 开启 |
| Ansible prompts: Limit | ✅ 开启（单机试跑必备） |
| Ansible prompts: Tags / Skip Tags | ✅ 开启 |
| Allow parallel tasks | ✅ 开启 |
| Suppress success notifications | ❌ 关闭（采集成功也要留痕） |

**Survey Variables**（新增一条）：

| 字段 | 值 |
|---|---|
| Name | `opscollect_label` |
| Title | `变更单号/标签` |
| Type | `String` |
| Pass variable as | `Extra variable`（默认） |
| Required | ❌ |

---

## 五、执行

### 5.1 UI 执行
点模板 → `Run` → 填写 `opscollect_label`（变更单号）→ 确认 Limit 范围。

### 5.2 API 触发（对接 CI/CD 或变更系统）

```bash
curl -X POST "$SEMAPHORE_URL/api/project/$PROJECT_ID/tasks" \
  -H "Authorization: Bearer $SEMAPHORE_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
        "template_id": 1,
        "message": "变更前采集 CHG-2026-1101",
        "limit": "web-01.example.com",
        "dry_run": false
      }'
```

> **注意**：用 API 传 `limit` 前，必须在模板上开启 **Ansible prompts: Limit**，否则该参数会被忽略（Semaphore 文档明确说明）。

轮询状态：

```bash
curl -s "$SEMAPHORE_URL/api/project/$PROJECT_ID/tasks/$TASK_ID" \
  -H "Authorization: Bearer $SEMAPHORE_TOKEN"
```

### 5.3 定时执行
`Task Template → Schedule`，cron 例如 `0 2 * * *`（每日 02:00）。适合"每日采集基线快照，变更时直接取最近一份"的用法。

---

## 六、产出物与归档

每次执行产出：

| 文件 | 位置 | 用途 |
|---|---|---|
| `<host>_<label>_<ts>.tar.gz` / `.zip` | runner 的 `opscollect_fetch_dir/<host>/` | 完整配置归档 |
| `<host>_<label>_<ts>.summary.json` | 同上 | 机器可读摘要（供对账） |
| `01-RESTORE-CHECKLIST.md` | 归档内 | **变更后逐项恢复核对表** |
| `MANIFEST.tsv` | 归档内 | 逐项来源与状态台账 |
| `CHECKSUMS.sha256` | 归档内 | 归档完整性校验 |

**归档流程建议**（对应清单第五节"归档要求"）：

```bash
cd /opt/ops-collect/artifacts
tar czf ops-collect-all_$(date +%F).tar.gz .
sha256sum ops-collect-all_$(date +%F).tar.gz > ops-collect-all_$(date +%F).tar.gz.sha256
# 上传到 CMDB 附件 / 对象存储
```

命名建议：`<主机名>_变更前配置备份_<日期>.zip`（清单里约定的格式）。

---

## 七、灰度与回滚（重要）

批量采集虽然只读，但仍会占用目标主机 IO。**按变更四原则走灰度**：

| 批次 | 范围 | 观察点 |
|---|---|---|
| 1 台 | 边缘节点 | 采集项是否齐全、`failed` 数是否合理、耗时 |
| 5 台 | 单业务组 | 并发下 SSH 成功率 |
| 10% → 50% → 100% | 分批 | runner 磁盘空间、目标机 IO |

**回滚**：采集无副作用，无需回滚。若要停掉正在跑的采集：`POST /api/project/{id}/templates/{tid}/stop_all_tasks`。

---

## 八、Terraform 方式管理（可选）

Semaphore 提供官方 Terraform Provider，可把上面所有配置纳入 IaC：

```hcl
terraform {
  required_providers {
    semaphore = {
      source  = "semaphoreui/semaphore"
      version = "~> 0.3"
    }
  }
}

provider "semaphore" {
  host  = var.semaphore_url
  token = var.semaphore_token
}

resource "semaphore_project" "ops_collect" {
  name             = "ops-collect"
  description      = "操作系统变更前置配置采集"
  max_parallel_tasks = 10
}

resource "semaphore_repository" "note" {
  project_id = semaphore_project.ops_collect.id
  name       = "note"
  git_url    = "https://github.com/vxlib/note.git"
  git_branch = "main"
}

resource "semaphore_inventory" "ops_collect" {
  project_id = semaphore_project.ops_collect.id
  name       = "ops-collect-inventory"
  type       = "file"
  inventory  = "ansible/inventory.example"
}

resource "semaphore_task_template" "ops_collect" {
  project_id    = semaphore_project.ops_collect.id
  repository_id = semaphore_repository.note.id
  inventory_id  = semaphore_inventory.ops_collect.id
  name          = "变更前置配置采集"
  app           = "ansible"
  playbook      = "ansible/site.yml"
  arguments     = jsonencode(["--forks", "20"])
}
```

> Provider 字段名以 `semaphoreui/terraform-provider-semaphore` 最新版文档为准，不同版本资源名可能调整。

---

## 九、常见问题

**Q: 任务失败，提示找不到摘要文件？**
A: 采集脚本未成功执行。检查目标主机上 `/tmp`（Windows 为 `C:\Windows\Temp\ops-collect`）是否可写，以及是否以 root/管理员运行——非特权运行会导致大量配置读不到。

**Q: `failed` 数量很高？**
A: 看归档内 `01-RESTORE-CHECKLIST.md` 的「C. 采集异常项」和 `ERRORS.txt`。常见原因：非 root 运行（denied）、组件未安装（missing）、命令超时（timeout）。**这些标记恰恰是"该主机上缺什么"的线索**，不是脚本故障。

**Q: 归档没回传到 runner？**
A: 检查 `opscollect_fetch_dir` 是否可写。runner 若以容器运行，该路径必须是挂载卷。

**Q: 只想采某几项？**
A: 直接用采集脚本：`ops-collect --help` 查看参数。清单的每一项都在 `MANIFEST.tsv` 里按分类编号，可按需裁剪脚本。
