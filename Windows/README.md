# Windows 专项配置采集

> 本目录汇总 Windows 主机变更（重装/迁移/升级）时**最容易丢失**的配置。
> 完整清单见 [../docs/Readme.md](../docs/Readme.md)，已由 `scripts/collect-windows.ps1` 自动采集。

## 一键采集

```powershell
irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\ops-collect\ops-collect.ps1" `
  -OutputPath C:\ops-collect -Label CHG-2026-1101
```

需以**管理员** PowerShell 运行，否则防火墙规则、安全策略等项会标为 `denied`。

产出归档内的 `01-RESTORE-CHECKLIST.md` 即本目录的核对表。

## 高频丢失项速查

| 项 | 位置 | 丢了会怎样 |
|---|---|---|
| 本地安全策略 | `%SystemRoot%\System32\security`（secedit 导出 .inf） | 密码策略/审计策略回默认，基线不合规 |
| 本地组策略（非域下发部分） | `HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies` | 域 GPO 管不到的部分策略丢失 |
| NTFS 自定义 ACL | 各共享目录 ACL | 文件访问权限异常 |
| 独立任务计划 | 任务计划程序（非 Microsoft 目录） | 备份/巡检脚本不执行 |
| WinHTTP 代理 | `netsh winhttp show proxy` | 依赖外网的调用失败 |
| 本地证书库 | `Cert:\LocalMachine\{My,Root,CA}` | HTTPS 站点启动失败 |
| BitLocker 恢复密钥 | `manage-bde -protectors -get` | 盘无法解锁（**最致命**） |
| 静态路由 | `Get-NetRoute` | 跨网段不通 |
| 本地用户与本地管理员组成员 | `Get-LocalUser` / `Get-LocalGroupMember` | 权限账号丢失 |
| RDP 证书与端口 | `HKLM\...\Terminal Server` | 远程桌面连不上 |
| WEF 事件转发订阅 | `Get-WinEvent -ListPublisher` | 日志不再上报，审计断链 |
| 域信任与域控配置 | `nltest /domain_trusts` | 域加不回去 |

## 手动单项采集

```powershell
# 系统与域
Get-CimInstance Win32_OperatingSystem | Select Caption,Version,BuildNumber
Get-CimInstance Win32_ComputerSystem | Select Name,Domain,PartOfDomain
Get-HotFix | Sort-Object InstalledOn -Descending | Select -First 20

# 本地安全策略（导出为 .inf，可还原）
secedit /export /cfg "$env:TEMP\localsec.inf" /quiet

# 账号与权限
Get-LocalUser | Format-Table
Get-LocalGroupMember -Group 'Administrators'
net accounts

# 网络
Get-NetIPConfiguration | Format-List
Get-NetRoute -AddressFamily IPv4
netsh advfirewall export "$env:TEMP\fw.wfw"
netsh winhttp show proxy

# 服务与端口
Get-CimInstance Win32_Service | Select Name,State,StartMode,PathName
Get-NetTCPConnection -State Listen

# 计划任务
Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' }
Export-ScheduledTask -TaskName <名称> -TaskPath <路径>

# 注册表关键项
reg export "HKLM\SYSTEM\CurrentControlSet\Control\Lsa" "$env:TEMP\lsa.reg" /y
reg export "HKLM\SYSTEM\CurrentControlSet\Services" "$env:TEMP\services.reg" /y

# 证书与加密
Get-ChildItem Cert:\LocalMachine\My | Select Subject,NotAfter,Thumbprint
Get-BitLockerVolume | Format-Table
manage-bde -protectors -get C:

# 审计
auditpol /get /category:*
auditpol /backup /file "$env:TEMP\audit.csv"

# 共享与权限
Get-SmbShare | Format-Table
Get-SmbShareAccess -Name <共享名>
(Get-Acl C:\).Access | Format-Table
```

## 变更后核对

按归档内 `01-RESTORE-CHECKLIST.md` 的 A 表逐项核对，重点确认：

- [ ] 本地安全策略已用 secedit 导入还原
- [ ] 本地组策略已还原（域 GPO 需联系域控重新下发）
- [ ] 本地用户、组、管理员组成员已重建
- [ ] 计划任务已重新创建（含触发器与操作参数）
- [ ] 防火墙规则已导入
- [ ] 静态路由、代理、hosts 已恢复
- [ ] 证书已重新导入并绑定
- [ ] **BitLocker 恢复密钥已妥善保管**（丢失＝数据永久不可恢复）
- [ ] NTFS ACL 已还原
- [ ] WEF 日志转发订阅已恢复
- [ ] 域信任已重建，域账号可正常登录

## 相关

- 完整清单：[../docs/Readme.md](../docs/Readme.md)
- 使用与排障：[../docs/usage.md](../docs/usage.md)
- 批量执行：[../docs/semaphore.md](../docs/semaphore.md)
- 应用商店 Appx 手动安装：[未安装Windows应用商店安装Appx方法.md](未安装Windows应用商店安装Appx方法.md)
