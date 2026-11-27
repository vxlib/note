# 操作系统变更（重装/迁移/升级/换主机）前置信息收集清单
> 目标：规避**临时配置丢失、业务中断、基线不合规、权限失联、监控断联、备份遗漏**；同时满足集团安全基线、审计、变更审批、回滚需要；分 **Linux、Windows 通用项 + Linux专项 + Windows专项**，按类别整理，适合变更工单、CMDB录入、变更评审自查。
> 适用场景：重装系统、云主机镜像替换、P2V/V2P、版本大升级（如RHEL7→9、Win2016→2022）、主机搬迁、底层虚拟化换宿主机。

> 前置原则：**所有收集内容，变更前落地备份；变更后逐项核对恢复**；临时配置（iptables/nftables、ssh配置、代理、环境变量、systemd服务、计划任务、网卡路由、本地账号）是最高发丢失项，优先采集。

> ℹ️ **本清单已有脚本实现**，无需人工逐项勾选：
> ```bash
> # Linux
> curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash
> sudo ops-collect --output /var/tmp/ops-collect --label CHG-2026-1101
> ```
> ```powershell
> # Windows
> irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex
> ```
> 采集结果含 `01-RESTORE-CHECKLIST.md`（**按本文档分节组织的恢复核对表**）、
> `MANIFEST.tsv`（逐项来源与状态台账）、`CHECKSUMS.sha256`（完整性校验）。
> 批量执行见 [semaphore.md](semaphore.md)，详细用法见 [usage.md](usage.md)。
> 本文档保留为**需求来源与人工复核依据**。

## 一、【通用信息｜Linux & Windows 都要收集】
### 1. 主机基础标识（CMDB/资产基线必填）
- 主机名称（Hostname）、DNS主机名、FQDN
- 资产编号、所属业务域/项目、负责人、维保归属、机房/可用区、网段
- IP信息：主IP、附加IP（多网卡/辅助IP）、网关、DNS服务器、子网掩码
- MAC地址、虚拟化信息：VMware/KVM/ECS、宿主机ID、磁盘映射、PCI直通设备（GPU、HBA卡）
- 操作系统当前版本、内核版本、补丁级别、当前基线版本号、基线扫描报告
- 系统时区、NTP服务器配置（基线强控项，时间不同步直接基线不通过）

### 2. 账号与权限（基线+登录审计重点）
- 本地用户清单：用户名、UID/SID、是否管理员/root、过期策略、密码策略、是否允许远程登录、备注
- 本地用户组清单
- 域对接状态：是否加入AD/LDAP/SSO、域服务器地址、域账号登录权限、sudo/域权限映射
- 特权账号清单、堡垒机托管状态、应急账号（breakglass账号）
- SSH密钥/证书登录、RDP证书、免密登录关系（主机互信、应用之间免密）
> ⚠️ 重点：很多临时免密密钥不会在基线文档里登记，重装直接丢失，导致应用调用失败

### 3. 网络配置（极易丢失）
- 网卡清单：网卡名称、绑定（bond/team）配置、MTU、VLAN、静态路由（静态路由是高频遗漏！）
- 防火墙规则：放行端口、源目的策略、白名单、NAT、端口映射
- 代理配置：全局HTTP/HTTPS代理、yum/apt/choco、应用独立代理、no-proxy不代理地址列表
- 访问控制：允许远程登录的源IP白名单（ssh/rdp）

### 4. 磁盘、存储、挂载（业务数据风险最高）
- 磁盘分区表、分区大小、文件系统类型（ext4/xfs/ntfs）、LVM信息、VG/LV名称
- 所有挂载点清单：/etc/fstab / 磁盘管理器挂载，区分：**系统盘、数据盘、共享存储、NAS、NFS、SMB、iSCSI、FC存储**
- 存储认证：NFS权限、iSCSI目标、CHAP账号密码、SMB共享账号
- 磁盘加密状态：LUKS / BitLocker，密钥、恢复密钥、自动解密配置（换系统后解密配置直接失效）
- 快照/备份策略：自动备份任务、备份脚本、备份服务器地址、保留周期

### 5. 运行服务、进程、自启动项
- 所有开机自启服务清单、服务依赖、监听端口、监听地址（0.0.0.0/127.0.0.1）
- 业务进程、端口对应关系（端口矩阵，用于变更后核对端口是否正常监听）
- 第三方应用：中间件、数据库、Agent（监控、日志、安全Agent、EDR、堡垒机Agent、基线核查Agent）
> ⚠️ Agent是基线合规核心：重装后没装对应版本Agent，基线扫描直接失败、告警断报

### 6. 计划任务（定时任务，典型临时配置）
- 所有定时任务：执行用户、执行时间、脚本路径、脚本内容、输出日志路径、依赖环境
- 区分：系统内置定时任务、业务自建crontab/任务计划程序（很多业务脚本只写在主机定时任务，无版本管理）

### 7. 日志、审计（集团审计基线要求）
- 日志采集配置：syslog、fluentd/filebeat/winlogbeat、日志服务器地址、上报字段、过滤规则
- 审计策略：系统审计（auditd/安全审计策略）、登录审计、命令审计、文件变更审计规则
- 日志本地保留路径、轮转策略（logrotate）

### 8. 环境变量、全局/用户个性化配置
- 系统全局环境变量、应用专属环境变量
- 用户Shell配置（profile、bashrc、zshrc等）、别名alias、脚本搜索PATH

### 9. 证书、密钥、信任链（SSL/TLS、CA）
- 系统根证书仓库、导入的私有CA证书、业务SSL证书、证书路径、有效期
- API密钥、AK/SK、本地加密密钥、应用之间通信证书
> 很多私有CA只导入在当前系统，基线检查证书链不通过

### 10. 变更与回滚资料
- 当前业务状态：是否在线、依赖上下游主机、端口依赖、调用关系
- 当前基线扫描结果：不合规项清单、已做的**临时豁免项**（非常关键！）
> 集团基线很多临时加固豁免，重装后默认策略会覆盖豁免，直接基线不通过，需要提前导出豁免工单编号、豁免策略
- 回滚方案、最近一次可用备份、业务启停顺序

---

## 二、Linux 专项收集清单（RHEL/CentOS/Alibaba Cloud Linux/Debian/Ubuntu等）
### 1. 系统包管理 & 源配置
- yum/dnf/apt/pip源配置文件、内部私有源地址、GPG密钥、内部仓库
- 已安装rpm/deb包清单，区分官方包、手动编译包、第三方rpm包
- 内核参数：`sysctl.conf` + 所有sysctl.d/*.conf（内核调优：网络、内存、文件句柄，业务调优高频临时配置）


### 2. 安全与访问
- SSHD配置：`/etc/ssh/sshd_config`、允许用户、密码登录开关、MaxAuthTries、PermitRootLogin、密钥认证策略
- PAM配置：pam.d认证规则、MFA二次认证配置
- sudo配置：`/etc/sudoers`、sudoers.d下放权（很多业务账号sudo权限单独放在sudoers.d，容易漏）
- SELinux状态：Enforcing/Permissive、自定义SELinux模块、布尔值（setsebool）、自定义上下文
> SELinux自定义策略重装丢失，直接业务无法启动、基线高危不合规

### 3. 防火墙
- nftables / iptables 完整规则集、save文件、开机加载脚本

### 4. 服务管理
- systemd单元文件：自定义service、socket、mount单元（/etc/systemd/system/），很多自建服务不在rpm包内
- service启停顺序、systemd drop-in配置（xxx.service.d/*.conf）

### 5. 资源限制
- `/etc/security/limits.conf`、limits.d 资源限制（nofile、nproc，中间件、数据库依赖）

### 6. 特殊文件
- `/etc/hosts` 静态主机解析（业务硬编码hosts，变更后不恢复直接访问异常）
- `/etc/resolv.conf`、host.conf
- modprobe内核模块、开机加载模块列表

## 三、Windows 专项收集清单（Server 2016/2019/2022、桌面Windows）
### 1. 系统基础 & 域
- 计算机名、域成员信息、域组策略GPO、本地组策略（gpedit）、本地安全策略（secpol.msc）
> 重点：**本地安全策略的自定义配置，不属于域GPO的部分，重装直接丢失，基线失败**
- 本地安全策略导出（`.inf`安全模板）

### 2. 网络
- 网卡高级设置、静态路由 `route print`
- Windows防火墙高级规则（入站/出站、连接安全规则），导出防火墙策略
- IPSec策略

### 3. 账号权限
- 本地用户、本地组、组成员关系
- 本地管理员组成员（基线重点核查项）
- 账户策略：密码策略、账户锁定策略（本地策略，非域下发）

### 4. 计划任务
- 任务计划程序所有任务（含隐藏任务），导出XML；区分用户任务、系统任务
> 很多备份、巡检脚本放在任务计划，无文档登记

### 5. 服务、端口、注册表
- 服务清单、启动类型、依赖关系 `Get-Service`
- 监听端口 `netstat -ano` / `Get-NetTCPConnection`
- 业务依赖的自定义注册表项（很多应用、代理、调优写在注册表）

### 6. 证书与加密
- 证书存储：计算机证书、用户证书（certlm.msc）
- BitLocker：保护状态、恢复密码、自动解锁、TPM状态

### 7. 代理与环境
- 系统Internet代理（inetcpl.cpl）、WinHTTP代理（netsh winhttp）
- 系统环境变量、用户环境变量

### 8. 审计
- 本地审计策略（审核登录、审核对象访问等）、事件日志保留策略、日志大小限制
- 事件日志订阅、WEF转发配置

### 9. 共享、权限
- 本地SMB共享列表、共享权限+NTFS权限（ACL）
> NTFS自定义ACL重装丢失，文件访问权限异常，基线权限核查不通过

## 四、【集团基线专项单独收集（非常容易踩坑）】
这部分是很多变更只备份业务，忽略基线，导致变更完成后基线不达标、变更关闭不了：
1. 基线核查Agent配置、Agent版本、上报地址、唯一主机标识（Agent注册ID，重装后要重新注册）
2. 基线加固项清单：哪些是标准加固、哪些是**临时豁免（豁免单号、有效期、豁免策略内容）**
3. 安全类配置：防病毒/EDR、HIDS、文件完整性监控FIM、漏洞扫描Agent
4. 登录审计、操作审计、堡垒机接入配置、远程管控白名单
5. 密码策略、登录失败锁定、远程登录控制策略

## 五、【收集完成后的归档要求（变更流程配套）】
1. 所有导出文件打包，命名：`主机名_变更前配置备份_日期.zip`，存入CMDB附件/变更工单附件
2. 做MD5校验，防止备份包损坏
3. 清单分两类：**必须恢复配置清单**、**仅备查清单**；变更实施时按必须恢复清单逐项核对
4. 变更完成后，执行基线扫描、端口核对、业务连通性核对、定时任务校验、日志上报校验

## 六、高频踩坑汇总（给评审备注）
1. Linux：sudoers.d下放权、自定义systemd service、SELinux自定义策略、setsebool、sysctl.d、单独crontab（不是/etc/cron.d）
2. Windows：本地安全策略inf、NTFS ACL、独立任务计划、WinHTTP代理、本地证书库
3. 通用坑：**静态路由、hosts、免密密钥、NTP、代理no-proxy、基线豁免、Agent注册信息**

---

## 七、已实现的一键导出

上述清单已全部实现为**只读采集脚本**，无需人工逐项勾选：

| 平台 | 采集器 | 安装 |
|---|---|---|
| Linux | `scripts/collect-linux.sh`（147 项，11 个分类） | `curl -fsSL .../install.sh \| bash` |
| Windows | `scripts/collect-windows.ps1`（88 项，11 个分类） | `irm .../install.ps1 \| iex` |

产出物对应本文档各节：

- 归档内 **`01-RESTORE-CHECKLIST.md`** —— 按「必须恢复 / 仅备查 / 采集异常」分组的恢复核对表，
  即本文档第五节要求的"必须恢复配置清单、仅备查清单"落地版
- 归档内 **`MANIFEST.tsv`** —— 逐项台账（分类/项目/来源/路径/状态/敏感/恢复级别/耗时），
  对应本文节第六节的踩坑清单可逐项核对
- 归档内 **`CHECKSUMS.sha256`** —— 对应第五节第 2 条"做MD5校验，防止备份包损坏"
- 归档内 **`00-META.md`** —— 对应第五节第 1 条的命名与留存信息

批量执行（Semaphore UI / Ansible）见 [semaphore.md](semaphore.md)，
安装、参数、故障排查见 [usage.md](usage.md)。
