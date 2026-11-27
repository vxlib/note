# ops-collect — 操作系统变更前置配置采集

> 把《操作系统变更前置信息收集清单》从**人工勾选**变成**脚本可执行、平台可编排、结果可核对**。

## 背景

系统重装、迁移、升级、换主机前，最容易丢的不是数据，是**配置**：
静态路由、免密密钥、sudoers 放权、自定义 systemd 服务、SELinux 自定义策略、
基线临时豁免、NTP、代理 no-proxy、hosts 硬编码……这些往往只存在于目标机器上，
没有文档、没有版本管理，重装后默认策略直接覆盖，基线扫描当场不合规。

`docs/Readme.md` 是这份清单。本项目把它做成**只读采集工具**：
一键跑完，产出一个带台账和校验和的归档包，变更后按恢复清单逐项核对。

## 特性

| 特性 | 说明 |
|---|---|
| **只读** | 不改系统状态、不装软件、不停服务、不改权限。全部是读取与导出 |
| **完备** | 清单每一项要么采到，要么在 `MANIFEST.tsv` 里标明确切原因（missing/denied/error/timeout） |
| **可核对** | 产出 `MANIFEST.tsv`（逐项来源）、`CHECKSUMS.sha256`（完整性）、`01-RESTORE-CHECKLIST.md`（恢复核对表） |
| **不泄密** | 私钥、shadow 口令、BitLocker 恢复密钥默认脱敏或跳过，需显式开关才导出 |
| **可编排** | 自带 Ansible 角色，一台 Semaphore UI 上批量调度 Linux + Windows |
| **易分发** | `curl \| bash` / `irm \| iex` 一键安装，也可离线 `--from` 本地文件安装 |

## 快速开始

### Linux

```bash
curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash
sudo ops-collect --output /var/tmp/ops-collect --label CHG-2026-1101
```

### Windows

```powershell
irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\ops-collect\ops-collect.ps1" -OutputPath C:\ops-collect -Label CHG-2026-1101
```

> `irm | iex` 管道执行时无法传参，需要自定义参数请用环境变量：
> `$env:OPS_COLLECT_PREFIX = 'D:\ops'`；卸载：`$env:OPS_COLLECT_UNINSTALL = '1'`。

### 查看采集项

```bash
ops-collect --list
```

## 产出物

```
ops-collect/
├── 00-META.md              采集元信息（主机、时间、版本、是否含敏感项）
├── 01-RESTORE-CHECKLIST.md ★ 变更后逐项恢复核对表（必须恢复 / 仅备查 / 异常项）
├── 02-SUMMARY.json         机器可读摘要
├── MANIFEST.tsv            逐项台账：分类/项目/来源/路径/状态/敏感/恢复级别/耗时
├── CHECKSUMS.sha256        归档内文件校验和
├── ERRORS.txt              采集异常明细
├── 01-host/                主机标识、版本、时区、NTP、虚拟化
├── 02-accounts/            用户、用户组、域对接、sudo、SSH 密钥关系、口令策略
├── 03-network/             网卡、路由、防火墙、代理、白名单
├── 04-storage/             分区、挂载、LVM、加密、快照备份
├── 05-services/            自启服务、端口矩阵、第三方 Agent
├── 06-cron/                crontab、cron.d、systemd timer
├── 07-logging/             日志采集、审计策略、轮转
├── 08-env/                 环境变量、profile、alias
├── 09-certs/               CA、SSL 证书、API 密钥清单
├── 10-baseline/            SELinux、PAM、包管理、基线豁免、sysctl、limits
└── 11-fstab/               fstab、hosts、resolv.conf、内核模块
```

Windows 侧目录结构对应清单的 Windows 专项：
`01-host` / `02-accounts` / `03-network` / `04-storage` / `05-services` /
`06-tasks` / `07-registry` / `08-certs` / `09-audit` / `10-share` / `11-gpo`。

## 采集项覆盖

对齐 `docs/Readme.md` 的清单：

- **通用项（Linux & Windows）**：主机标识、账号权限、网络配置、磁盘存储、
  运行服务、计划任务、日志审计、环境变量、证书密钥、变更回滚资料
- **Linux 专项**：包管理与源、SSHD/PAM/sudo/SELinux、nftables/iptables、
  systemd 单元与 drop-in、资源限制、hosts/resolv.conf、内核模块
- **Windows 专项**：计算机名与域、本地安全策略与 GPO、网卡与静态路由、
  防火墙与 IPSec、本地用户组与账户策略、任务计划、服务与端口、注册表关键项、
  证书存储与 BitLocker、审计策略与事件日志、SMB 共享与 NTFS ACL
- **集团基线专项**：基线核查 Agent 版本与上报地址、**临时豁免工单**、
  防病毒/EDR/HIDS/FIM、登录审计与堡垒机接入、密码策略与登录锁定

## 接入 Semaphore UI

批量调度方案见 **[docs/semaphore.md](docs/semaphore.md)**。

```bash
export SEMAPHORE_URL=https://semaphore.example.com
export SEMAPHORE_TOKEN=<API Token>
bash semaphore/setup-semaphore.sh
```

## 命令行参数

### Linux（`ops-collect`）

| 参数 | 说明 |
|---|---|
| `-o, --output DIR` | 输出目录（默认 `/var/tmp/ops-collect`） |
| `-l, --label TEXT` | 归档标签，建议填变更单号 |
| `--include-secrets` | 导出敏感项（私钥、shadow 口令、AK/SK）。**默认关闭** |
| `--keep-stage` | 保留中间目录便于排查 |
| `--timeout SEC` | 单条命令超时秒数（默认 60） |
| `--list` | 只打印采集项清单 |

退出码：`0` 成功 / `2` 参数错误 / `3` 归档失败 / `4` 部分项目采集失败。

### Windows（`ops-collect.ps1`）

| 参数 | 说明 |
|---|---|
| `-OutputPath DIR` | 输出目录（默认 `%ProgramData%\ops-collect`） |
| `-Label TEXT` | 归档标签 |
| `-IncludeSecrets` | 导出 BitLocker 恢复密钥等敏感项。**默认关闭** |
| `-KeepStage` | 保留中间目录 |
| `-List` | 只打印采集项清单 |

## 项目结构

```
.
├── docs/
│   ├── Readme.md            原始清单（本项目的需求来源）
│   ├── semaphore.md         Semaphore UI 接入指南
│   └── usage.md             详细使用与故障排查
├── scripts/
│   ├── collect-linux.sh     Linux 只读采集器
│   ├── collect-windows.ps1  Windows 只读采集器
│   ├── install.sh           curl | bash 一键安装器
│   └── install.ps1          irm | iex 一键安装器
├── ansible/
│   ├── site.yml             入口 playbook
│   ├── inventory.example    示例清单
│   └── roles/opscollect/    跨平台采集角色
├── semaphore/
│   └── setup-semaphore.sh   Semaphore 一键初始化脚本
└── readme.md
```

## 退出码与故障语义

| 退出码 | 含义 | 该怎么办 |
|---|---|---|
| 0 | 全部采集成功 | 归档可用 |
| 4 | 有项目采集失败 | **不阻断使用**。看 `01-RESTORE-CHECKLIST.md` 的异常项：`denied` 说明权限不足（用 root/管理员重跑），`missing` 说明组件未安装，`timeout` 说明该项耗时超限 |
| 3 | 归档打包失败 | 检查磁盘空间与输出目录权限 |
| 2 | 参数错误 | 查看 `--help` |

> **设计取舍**：`failed > 0` 返回 4 而不是 0，是为了让自动化流水线能发现异常；
> 但**采集失败不等于归档不可用**——已采到的部分依然是有效备份。
> 异常项本身也是"这台机器上缺什么"的信息，不要直接忽略。

## 安全说明

- 脚本**只读**，不修改任何系统状态
- 敏感项默认脱敏或跳过，采集后归档包含配置内容，**请按密级材料管理**
  （加密存储、限定访问、变更后及时清理）
- 归档包内含主机名、账号、网络信息，属于敏感资产
- `--include-secrets` / `-IncludeSecrets` 会导出私钥与口令哈希，
  仅在确有需要且有加密通道时使用

## License

见 [LICENSE](LICENSE)。
