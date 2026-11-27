# Linux 专项配置采集

> 本目录汇总 Linux 主机变更（重装/迁移/升级）时**最容易丢失**的配置。
> 完整清单见 [../docs/Readme.md](../docs/Readme.md)，已由 `scripts/collect-linux.sh` 自动采集。

## 一键采集

```bash
curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash
sudo ops-collect --output /var/tmp/ops-collect --label CHG-2026-1101
```

产出归档内的 `01-RESTORE-CHECKLIST.md` 即本目录的核对表。

## 高频丢失项速查

| 项 | 位置 | 丢了会怎样 |
|---|---|---|
| sudoers.d 放权 | `/etc/sudoers.d/` | 业务账号失去 sudo 权限，发布流程中断 |
| 自定义 systemd 服务 | `/etc/systemd/system/` | 自建服务开机不启动 |
| systemd drop-in | `*.service.d/*.conf` | 服务被改回默认参数（如内存限制失效） |
| SELinux 自定义策略 | `semanage export` / `semodule -l` | 业务无法启动、基线判高危 |
| SELinux 布尔值 | `setsebool` 列表 | 服务行为异常 |
| sysctl.d 调优 | `/etc/sysctl.d/` | 网络/内存参数回默认，性能劣化 |
| 单用户 crontab | `/var/spool/cron/` | 备份/巡检脚本不再执行 |
| cron.d | `/etc/cron.d/` | 同上 |
| limits.d | `/etc/security/limits.d/` | 中间件文件句柄不足 |
| 静态路由 | `ip route` | 跨网段不通 |
| /etc/hosts | `/etc/hosts` | 硬编码域名解析失效 |
| 免密密钥 | `~/.ssh/authorized_keys` | 应用间调用失败 |
| NTP 配置 | `chrony.conf` | 时钟漂移 → 证书/日志/数据库异常 |
| 代理 no-proxy | `/etc/profile` 等 | 内网接口被错误走代理 |
| 基线临时豁免 | 豁免工单 | 重装后基线扫描不通过 |
| Agent 注册信息 | 基线/监控 Agent 配置 | 基线不合规、告警断报 |

## 手动单项采集

```bash
# 包与源
rpm -qa --qf "%{NAME}-%{VERSION}-%{RELEASE}\n" | sort
cat /etc/os-release

# 内核参数
sysctl -a
cat /etc/sysctl.conf /etc/sysctl.d/*.conf

# 防火墙
iptables-save
nft list ruleset
firewall-cmd --list-all

# systemd
systemctl list-unit-files --state=enabled
systemctl cat <服务名>
ls -la /etc/systemd/system/

# SELinux
getenforce
sestatus
semanage boolean -l
semodule -lfull
semanage export

# 网络
ip route show
ip rule show
cat /etc/resolv.conf
cat /etc/hosts
cat /etc/sysconfig/network-scripts/ifcfg-*

# 存储
lsblk -f
cat /etc/fstab
pvs; vgs; lvs
lsblk -o NAME,TYPE,FSTYPE | grep crypto_LUKS
cat /etc/crypttab

# 账号
cat /etc/passwd /etc/group
cat /etc/sudoers; ls -la /etc/sudoers.d/
cat /etc/ssh/sshd_config; ls -la /etc/ssh/sshd_config.d/

# 计划任务
crontab -l
cat /etc/crontab; ls -la /etc/cron.d/
systemctl list-timers --all

# 日志与审计
cat /etc/rsyslog.conf; ls /etc/rsyslog.d/
cat /etc/logrotate.d/*
cat /etc/audit/auditd.conf; ls /etc/audit/rules.d/
auditctl -l

# 资源限制
cat /etc/security/limits.conf; ls /etc/security/limits.d/
```

## 变更后核对

按归档内 `01-RESTORE-CHECKLIST.md` 的 A 表逐项核对，重点确认：

- [ ] 自定义 systemd 服务已 enable 且运行中
- [ ] sudoers.d 放权已恢复
- [ ] SELinux 策略与布尔值已还原
- [ ] 静态路由、hosts、NTP 已恢复
- [ ] 计划任务（含用户 crontab）已恢复
- [ ] 代理 no-proxy 列表已恢复
- [ ] 基线豁免工单仍有效
- [ ] 各类 Agent 已安装并重新注册
- [ ] 端口与进程已正常监听

## 相关

- 完整清单：[../docs/Readme.md](../docs/Readme.md)
- 使用与排障：[../docs/usage.md](../docs/usage.md)
- 批量执行：[../docs/semaphore.md](../docs/semaphore.md)
