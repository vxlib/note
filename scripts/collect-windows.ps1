<#
.SYNOPSIS
    操作系统变更（重装/迁移/升级）前置配置只读采集器 (Windows)。

.DESCRIPTION
    把 docs/Readme.md 的《变更前置信息收集清单》从"人工勾选"变成"脚本可执行"。

    设计原则：
      1) 只读   —— 不修改系统状态、不安装软件、不停服务、不改注册表；全部为读取或导出。
      2) 完备   —— 清单里的每一项要么采到，要么在 MANIFEST.tsv 里标记明确原因。
      3) 可核对 —— 产出 MANIFEST.tsv、CHECKSUMS.sha256、RESTORE-CHECKLIST.md。
      4) 不泄密 —— 证书私钥、凭据默认不导出，需显式 -IncludeSecrets。

.EXAMPLE
    .\collect-windows.ps1
    .\collect-windows.ps1 -OutputPath D:\ops-collect -Label CHG-2026-1101
    .\collect-windows.ps1 -IncludeSecrets
#>
[CmdletBinding()]
param(
    # 输出目录
    [string]$OutputPath = "$env:ProgramData\ops-collect",

    # 归档标签，便于对应变更单号
    [string]$Label = "",

    # 导出敏感项（证书私钥、疑似凭据）
    [switch]$IncludeSecrets,

    # 保留中间目录，便于排查
    [switch]$KeepStage,

    # 只打印将要采集的项目清单
    [switch]$List
)

$ErrorActionPreference = 'Continue'
$Version = "1.0.0"
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# ============================================================== 采集框架
$script:Manifest = New-Object System.Collections.Generic.List[string]
$script:Errors   = New-Object System.Collections.Generic.List[string]
$script:Stage    = $null
$script:Total    = 0

function Test-Admin { return $IsAdmin }

function Write-Meta {
    param($Category, $Item, $Source, $File, $Status, $Sensitive, $Tier, $ElapsedMs = 0)
    $rel = $File
    if ($rel -and $rel.StartsWith($script:Stage)) { $rel = $rel.Substring($script:Stage.Length).TrimStart('\','/') }
    $script:Manifest.Add(("{0}`t{1}`t{2}`t{3}`t{4}`t{5}`t{6}`t{7}" -f $Category, $Item, $Source, $rel, $Status, $Sensitive, $Tier, [int]$ElapsedMs))
}

# 执行命令并落盘（argv 形式）
function Invoke-Collect {
    param(
        [string]$Category, [string]$Item, [string]$Tier, [string]$Dest,
        [scriptblock]$Action
    )
    $file = Join-Path $script:Stage $Dest
    $dir  = Split-Path $file -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $status = 'ok'
    try {
        # cmdlet 不会重置 $LASTEXITCODE，必须显式清零，
        # 否则前一项外部命令的失败码会污染后续所有 cmdlet 的判定。
        $global:LASTEXITCODE = 0
        # 合并错误流后按类型分离：ErrorRecord 是真错误，其余是正常输出。
        # 不分离会把错误文本写进采集文件，污染后续人工核对。
        $merged = @(& $Action 2>&1)
        $errRecords = @($merged | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        $okRecords  = @($merged | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })

        if ($null -ne $LASTEXITCODE -and $LASTEXITCODE -ne 0) { $status = 'error' }
        if ($errRecords.Count -gt 0) { $status = 'error' }

        $out = ($okRecords | ForEach-Object { if ($_ -is [string]) { $_ } else { $_ | Out-String } }) -join "`r`n"
        Set-Content -LiteralPath $file -Value $out -Encoding UTF8 -NoNewline -ErrorAction Stop

        foreach ($e in $errRecords) {
            $script:Errors.Add("$Item -> $($e.Exception.Message)")
        }
    } catch {
        $status = 'error'
        Set-Content -LiteralPath $file -Value $_.Exception.Message -Encoding UTF8 -ErrorAction SilentlyContinue
        $script:Errors.Add("失败: $Item -> $($_.Exception.Message)")
    }
    $sw.Stop()
    Write-Meta $Category $Item "$Item" $file $status 'no' $Tier $sw.ElapsedMilliseconds
}

# 执行命令并落盘（外部程序形式，自动捕获 stderr）
function Invoke-Exec {
    param(
        [string]$Category, [string]$Item, [string]$Tier, [string]$Dest,
        [string]$Exe, [string[]]$ExeArgs = @()
    )
    $file = Join-Path $script:Stage $Dest
    $dir  = Split-Path $file -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $status = 'ok'
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $global:LASTEXITCODE = 0
        $out = & $Exe @ExeArgs 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { $status = 'error' }
        Set-Content -LiteralPath $file -Value $out -Encoding UTF8 -NoNewline -ErrorAction Stop
    } catch {
        $status = 'error'
        Set-Content -LiteralPath $file -Value $_.Exception.Message -Encoding UTF8 -ErrorAction SilentlyContinue
        $script:Errors.Add("失败: $Item -> $($_.Exception.Message)")
    }
    $sw.Stop()
    Write-Meta $Category $Item "$Exe $($ExeArgs -join ' ')" $file $status 'no' $Tier $sw.ElapsedMilliseconds
}

# 复制文件
function Copy-Collect {
    param([string]$Category, [string]$Item, [string]$Tier, [string]$Dest, [string]$Source)
    $file = Join-Path $script:Stage $Dest
    $dir  = Split-Path $file -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $Source)) {
        Write-Meta $Category $Item $Source $file 'missing' 'no' $Tier
        return
    }
    try {
        Copy-Item -LiteralPath $Source -Destination $file -Force -Recurse -ErrorAction Stop
        Write-Meta $Category $Item $Source $file 'ok' 'no' $Tier
    } catch {
        Write-Meta $Category $Item $Source $file 'denied' 'no' $Tier
        $script:Errors.Add("无权限读取: $Source")
    }
}

# 导出注册表项
function Export-Reg {
    param([string]$Category, [string]$Item, [string]$Tier, [string]$Dest, [string]$Key)
    $file = Join-Path $script:Stage $Dest
    $dir  = Split-Path $file -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    try {
        $global:LASTEXITCODE = 0
        $out = & reg.exe export $Key $file /y 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) {
            Write-Meta $Category $Item "reg export $Key" $file 'missing' 'no' $Tier
            $script:Errors.Add("注册表导出失败(键不存在或无权限): $Key")
        } else {
            Write-Meta $Category $Item "reg export $Key" $file 'ok' 'no' $Tier
        }
    } catch {
        Write-Meta $Category $Item "reg export $Key" $file 'error' 'no' $Tier
        $script:Errors.Add("注册表导出异常: $Key -> $($_.Exception.Message)")
    }
}

# ============================================================== 采集项定义
if ($List) {
@"
采集项目清单（来源 docs/Readme.md）：
  01-host        计算机名/域成员/系统版本/时区/补丁级别/硬件
  02-accounts    本地用户/组/组成员/本地管理员/账户策略
  03-network     网卡/IP/静态路由/防火墙/IPSec/代理
  04-storage     磁盘/卷/挂载点/BitLocker/磁盘加密状态
  05-services    服务清单/启动类型/监听端口/进程
  06-tasks       计划任务(含隐藏)/任务 XML 导出
  07-registry    关键注册表项导出
  08-certs       证书存储/BitLocker 恢复密钥
  09-audit       本地安全策略/审计策略/事件日志配置
  10-share       SMB 共享/共享权限/NTFS ACL
  11-gpo         域组策略/本地组策略
"@
    exit 0
}

if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath -Force | Out-Null }
$OutputPath = (Resolve-Path $OutputPath).Path

$hostName = $env:COMPUTERNAME
$ts = Get-Date -Format 'yyyyMMdd_HHmmss'
$base = if ($Label) { "${hostName}_${Label}" } else { $hostName }
$baseDir = "${base}_${ts}"

$script:Stage = Join-Path ([IO.Path]::GetTempPath()) ("ops-collect-" + [Guid]::NewGuid().ToString('N').Substring(0,8))
New-Item -ItemType Directory -Path $script:Stage -Force | Out-Null

Write-Host "[collect] 主机: $hostName   输出: $OutputPath"
if (-not (Test-Admin)) { Write-Warning "非管理员运行，部分配置（防火墙规则、注册表 HKLM、安全策略）将标记为 denied。建议以管理员身份执行，或在 Semaphore 中配置提权。" }

# ------------------------------------------- 01 主机基础 & 域
$C = '01-host'; $T = 'required'
Invoke-Collect $C '计算机名' $T "$C/computername.txt" { $env:COMPUTERNAME }
Invoke-Collect $C 'FQDN' $T "$C/fqdn.txt" { "$env:COMPUTERNAME.$env:USERDNSDOMAIN" }
Invoke-Collect $C '域成员状态' $T "$C/domain.txt" { (Get-CimInstance Win32_ComputerSystem | Select-Object Name,Domain,PartOfDomain,Workgroup,Manufacturer,Model,TotalPhysicalMemory,NumberOfLogicalProcessors | Format-List | Out-String) }
Invoke-Collect $C '操作系统版本' $T "$C/os.txt" { (Get-CimInstance Win32_OperatingSystem | Select-Object Caption,Version,BuildNumber,OSArchitecture,InstallDate,LastBootUpTime,TotalVisibleMemorySize,FreePhysicalMemory,SystemDirectory,RegistryVersion | Format-List | Out-String) }
Invoke-Collect $C '系统时区' $T "$C/timezone.txt" { (Get-TimeZone | Select-Object Id,DisplayName,BaseUtcOffset | Format-List | Out-String) }
Invoke-Collect $C 'W32 时钟同步' $T "$C/timesync.txt" { (Get-CimInstance Win32_TimeZone | Out-String); (w32tm /query /status 2>&1 | Out-String) }
Invoke-Collect $C 'BIOS 与硬件' $T "$C/bios.txt" { (Get-CimInstance Win32_BIOS | Select-Object Manufacturer,SMBIOSBIOSVersion,SerialNumber,ReleaseDate | Format-List | Out-String) }
Invoke-Collect $C 'CPU 信息' $T "$C/cpu.txt" { (Get-CimInstance Win32_Processor | Select-Object Name,NumberOfCores,NumberOfLogicalProcessors,MaxClockSpeed | Format-List | Out-String) }
Invoke-Collect $C '已安装补丁(Top20)' $T "$C/hotfix.txt" { (Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 20 HotFixID,Description,InstalledOn | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '已安装程序' $T "$C/installed-apps.txt" {
    $paths = @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    Get-ItemProperty $paths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName } |
        Select-Object DisplayName,DisplayVersion,Publisher,InstallDate |
        Sort-Object DisplayName | Format-Table -AutoSize | Out-String
}
Invoke-Collect $C '页面文件' $T "$C/pagefile.txt" { (Get-CimInstance Win32_PageFileUsage | Format-List | Out-String); (Get-CimInstance Win32_ComputerSystem | Select-Object AutomaticManagedPagefile | Format-List | Out-String) }
Invoke-Collect $C '休眠与快速启动' $T "$C/power.txt" { (powercfg /a 2>&1 | Out-String) }

# ------------------------------------------- 02 账号权限
$C = '02-accounts'; $T = 'required'
Invoke-Collect $C '本地用户' $T "$C/local-users.txt" { (Get-LocalUser | Select-Object Name,Enabled,Description,PasswordRequired,PasswordExpires,UserMayChangePassword,LastLogon,PasswordLastSet,SID | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '本地用户组' $T "$C/local-groups.txt" { (Get-LocalGroup | Select-Object Name,Description,SID | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '组成员关系' $T "$C/group-members.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($g in (Get-LocalGroup)) {
        [void]$sb.AppendLine("== $($g.Name)")
        try { Get-LocalGroupMember -Group $g.Name -ErrorAction Stop | ForEach-Object { [void]$sb.AppendLine("   $($_.Name) [$($_.ObjectClass)]") } } catch { [void]$sb.AppendLine("   (读取失败)") }
    }
    $sb.ToString()
}
Invoke-Collect $C '本地管理员组成员' $T "$C/local-admins.txt" {
    (Get-LocalGroupMember -Group 'Administrators' -ErrorAction SilentlyContinue | Select-Object Name,ObjectClass,PrincipalSource | Format-Table -AutoSize | Out-String)
}
Invoke-Collect $C '账户策略' $T "$C/account-policy.txt" { (net accounts 2>&1 | Out-String) }
Invoke-Collect $C '密码策略' $T "$C/password-policy.txt" { (net accounts 2>&1 | Out-String); ([ADSI]"WinNT://$env:COMPUTERNAME,computer").PasswordPolicy | Format-List * | Out-String }
Invoke-Collect $C '域信任与域控' $T "$C/domain-trust.txt" { (Get-CimInstance Win32_ComputerSystem | Select-Object Domain,PartOfDomain | Format-List | Out-String); (nltest /domain_trusts 2>&1 | Out-String) }
Invoke-Collect $C 'RDP 远程桌面配置' $T "$C/rdp.txt" { (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -ErrorAction SilentlyContinue | Select-Object fDenyTSConnections | Format-List | Out-String); (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' -ErrorAction SilentlyContinue | Select-Object PortNumber,UserAuthentication | Format-List | Out-String) }

# ------------------------------------------- 03 网络
$C = '03-network'; $T = 'required'
Invoke-Collect $C '网卡清单' $T "$C/adapters.txt" { (Get-NetAdapter | Select-Object Name,InterfaceDescription,Status,MacAddress,LinkSpeed,MediaType | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'IP 地址' $T "$C/ip-address.txt" { (Get-NetIPAddress -AddressFamily IPv4 | Select-Object InterfaceAlias,IPAddress,PrefixLength,AddressState,PrefixOrigin,SuffixOrigin | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'IP 配置(含网关)' $T "$C/ip-config.txt" { (Get-NetIPConfiguration | Format-List | Out-String) }
Invoke-Collect $C '静态路由' $T "$C/routes.txt" { (Get-NetRoute -AddressFamily IPv4 | Where-Object { $_.DestinationPrefix -ne '255.255.255.255/32' } | Select-Object InterfaceAlias,DestinationPrefix,NextHop,RouteMetric,PolicyStore | Sort-Object InterfaceAlias | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'DNS 配置' $T "$C/dns.txt" { (Get-DnsClientServerAddress | Select-Object InterfaceAlias,ServerAddresses | Format-Table -AutoSize | Out-String); (Get-DnsClientGlobalSetting | Format-List | Out-String) }
Invoke-Collect $C '防火墙规则' $T "$C/firewall.txt" {
    (Get-NetFirewallRule -ErrorAction SilentlyContinue | Select-Object DisplayName,Direction,Action,Enabled,Profile | Format-Table -AutoSize | Out-String)
}
Invoke-Collect $C '防火墙策略导出' $T "$C/firewall-policy.wfw" {
    $p = Join-Path $script:Stage "$C/firewall-policy.wfw"
    netsh advfirewall export "$p" 2>&1 | Out-String
}
Invoke-Collect $C 'IPSec 策略' $T "$C/ipsec.txt" { (Get-NetIPSecurityPolicy -ErrorAction SilentlyContinue | Format-List | Out-String); (Get-NetIPsecRule -ErrorAction SilentlyContinue | Select-Object DisplayName,Direction,Action | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '系统代理(WinHTTP)' $T "$C/proxy-winhttp.txt" { (netsh winhttp show proxy 2>&1 | Out-String) }
Invoke-Collect $C '系统代理(用户)' $T "$C/proxy-user.txt" { (Get-ItemProperty 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue | Select-Object ProxyEnable,ProxyServer,ProxyOverride,AutoConfigURL | Format-List | Out-String) }
Invoke-Collect $C 'hosts 文件' $T "$C/hosts.txt" { (Get-Content "$env:SystemRoot\System32\drivers\etc\hosts" -ErrorAction SilentlyContinue | Out-String) }
Invoke-Collect $C '网络适配器高级设置' $T "$C/adapter-advanced.txt" { (Get-NetAdapterAdvancedProperty -ErrorAction SilentlyContinue | Select-Object Name,DisplayName,DisplayValue,RegistryKeyword,RegistryValue | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'TCP/IP 参数' $T "$C/tcpip.txt" { (Get-NetTCPSetting -ErrorAction SilentlyContinue | Format-List | Out-String) }

# ------------------------------------------- 04 磁盘、卷、加密
$C = '04-storage'; $T = 'required'
Invoke-Collect $C '磁盘清单' $T "$C/disks.txt" { (Get-Disk | Select-Object Number,FriendlyName,SerialNumber,PartitionStyle,OperationalStatus,Size | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '卷清单' $T "$C/volumes.txt" { (Get-Volume | Select-Object DriveLetter,FileSystemLabel,FileSystem,DriveType,HealthStatus,Size,SizeRemaining | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '分区与挂载点' $T "$C/partitions.txt" { (Get-Partition | Select-Object DiskNumber,PartitionNumber,DriveLetter,Type,Size | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '逻辑卷(LVM)' $T "$C/lvm.txt" { (Get-CimInstance Win32_LogicalDisk | Select-Object DeviceID,DriveType,FileSystem,VolumeName,Size,FreeSpace | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'BitLocker 状态' $T "$C/bitlocker.txt" { (Get-BitLockerVolume -ErrorAction SilentlyContinue | Select-Object MountPoint,VolumeStatus,ProtectionStatus,EncryptionPercentage,EncryptionMethod | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '磁盘加密状态' $T "$C/encryption.txt" { (Get-CimInstance Win32_EncryptableVolume -ErrorAction SilentlyContinue | Select-Object DriveLetter,ConversionStatus,ProtectionStatus | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '存储空间' $T "$C/storage-space.txt" { (Get-StoragePool -ErrorAction SilentlyContinue | Format-Table -AutoSize | Out-String); (Get-VirtualDisk -ErrorAction SilentlyContinue | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '卷影副本' $T "$C/vss.txt" { (vssadmin list shadows 2>&1 | Out-String); (vssadmin list writers 2>&1 | Out-String) }
Invoke-Collect $C '自动备份计划' $T "$C/backup.txt" { (Get-ScheduledTask -TaskPath '\Microsoft\Windows\Backup\*' -ErrorAction SilentlyContinue | Select-Object TaskName,State | Format-Table -AutoSize | Out-String); (wbadmin get versions 2>&1 | Out-String) }

# ------------------------------------------- 05 服务、端口、进程
$C = '05-services'; $T = 'required'
Invoke-Collect $C '服务清单' $T "$C/services.txt" { (Get-CimInstance Win32_Service | Select-Object Name,DisplayName,State,StartMode,StartName,PathName,ProcessId | Sort-Object Name | Format-Table -AutoSize -Wrap | Out-String) }
Invoke-Collect $C '非 Running 服务' $T "$C/services-notrunning.txt" { (Get-Service | Where-Object { $_.Status -ne 'Running' } | Select-Object Name,DisplayName,Status,StartType | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '自启动项' $T "$C/startup.txt" { (Get-CimInstance Win32_StartupCommand | Select-Object Name,Command,Location,User | Format-Table -AutoSize -Wrap | Out-String) }
Invoke-Collect $C '监听端口' $T "$C/listen-ports.txt" { (Get-NetTCPConnection -State Listen | Select-Object LocalAddress,LocalPort,OwningProcess | Sort-Object LocalPort | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '端口矩阵(含进程)' $T "$C/port-matrix.txt" {
    $procs = @{}
    Get-Process | ForEach-Object { $procs[[int]$_.Id] = $_.ProcessName }
    Get-NetTCPConnection -State Listen | ForEach-Object {
        [PSCustomObject]@{ Port = $_.LocalPort; Addr = $_.LocalAddress; PID = $_.OwningProcess; Process = $procs[[int]$_.OwningProcess] }
    } | Sort-Object Port | Format-Table -AutoSize | Out-String
}
Invoke-Collect $C 'UDP 端口' $T "$C/udp-ports.txt" { (Get-NetUDPEndpoint | Select-Object LocalAddress,LocalPort,OwningProcess | Sort-Object LocalPort | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '业务进程' $T "$C/processes.txt" { (Get-Process | Sort-Object CPU -Descending | Select-Object -First 60 Name,Id,CPU,WorkingSet64,StartTime | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C 'IIS 站点' $T "$C/iis.txt" { (Get-Website -ErrorAction SilentlyContinue | Select-Object Name,State,PhysicalPath,Bindings | Format-List | Out-String); (Get-WebApplication -ErrorAction SilentlyContinue | Format-List | Out-String) }
Invoke-Collect $C '中间件进程检测' $T "$C/middleware.txt" {
    (Get-Process | Where-Object { $_.Name -match 'java|tomcat|nginx|httpd|mysql|postgres|redis|mongod|sqlservr|oracle' } |
        Select-Object Name,Id,Path | Format-Table -AutoSize | Out-String)
}
Invoke-Collect $C 'Hyper-V / 虚拟化' $T "$C/hyperv.txt" { (Get-VM -ErrorAction SilentlyContinue | Select-Object Name,State,Generation,ProcessorCount,MemoryAssigned | Format-Table -AutoSize | Out-String) }

# ------------------------------------------- 06 计划任务
$C = '06-tasks'; $T = 'required'
Invoke-Collect $C '计划任务清单' $T "$C/scheduled-tasks.txt" { (Get-ScheduledTask | Select-Object TaskPath,TaskName,State,Author | Sort-Object TaskPath,TaskName | Format-Table -AutoSize -Wrap | Out-String) }
Invoke-Collect $C '非微软计划任务' $T "$C/scheduled-tasks-3rd.txt" {
    (Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' } | Select-Object TaskPath,TaskName,State,Author | Format-Table -AutoSize -Wrap | Out-String)
}
Invoke-Collect $C '计划任务 XML 导出' $T "$C/scheduled-tasks-xml.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($t in (Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' })) {
        try {
            [void]$sb.AppendLine("===== $($t.TaskPath)$($t.TaskName)")
            [void]$sb.AppendLine((Export-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath))
        } catch { [void]$sb.AppendLine("(导出失败: $($_.Exception.Message))") }
    }
    $sb.ToString()
}
Invoke-Collect $C '计划任务触发器与动作' $T "$C/scheduled-tasks-detail.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($t in (Get-ScheduledTask | Where-Object { $_.TaskPath -notlike '\Microsoft\*' })) {
        [void]$sb.AppendLine("== $($t.TaskPath)$($t.TaskName) [$($t.State)]")
        foreach ($a in $t.Actions)   { [void]$sb.AppendLine("   Action : $($a.Execute) $($a.Arguments)") }
        foreach ($tr in $t.Triggers) { [void]$sb.AppendLine("   Trigger: $($tr.CimClass.CimClassName) enabled=$($tr.Enabled)") }
    }
    $sb.ToString()
}

# ------------------------------------------- 07 注册表
$C = '07-registry'; $T = 'required'
Export-Reg $C '本地安全策略' $T "$C/registry-local-security-policy.reg" 'HKLM\SYSTEM\CurrentControlSet\Control\Lsa'
Export-Reg $C '终端服务配置' $T "$C/registry-terminal-services.reg" 'HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server'
Export-Reg $C '服务配置' $T "$C/registry-services.reg" 'HKLM\SYSTEM\CurrentControlSet\Services'
Export-Reg $C '网络配置' $T "$C/registry-network.reg" 'HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters'
Export-Reg $C '防火墙策略' $T "$C/registry-firewall.reg" 'HKLM\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy'
Export-Reg $C '系统全局环境变量' $T "$C/registry-environment.reg" 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
Export-Reg $C '本地组策略' $T "$C/registry-local-gpo.reg" 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies'
Export-Reg $C 'Windows 更新策略' $T "$C/registry-wu-policy.reg" 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
Export-Reg $C 'RDP 端口设置' $T "$C/registry-rdp.reg" 'HKLM\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
Invoke-Collect $C '系统环境变量' $T "$C/env-machine.txt" {
    (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -ErrorAction SilentlyContinue | Format-List | Out-String)
}
Invoke-Collect $C '用户环境变量' $T "$C/env-user.txt" {
    (Get-ItemProperty 'HKCU:\Environment' -ErrorAction SilentlyContinue | Format-List | Out-String)
}

# ------------------------------------------- 08 证书与加密
$C = '08-certs'; $T = 'required'
Invoke-Collect $C '计算机证书存储' $T "$C/cert-stores.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($loc in 'LocalMachine\My','LocalMachine\Root','LocalMachine\TrustedPublisher','LocalMachine\CA','My','Root','TrustedPublisher') {
        $p = "Cert:\$loc"
        if (Test-Path $p) {
            [void]$sb.AppendLine("== $loc")
            Get-ChildItem $p -ErrorAction SilentlyContinue | ForEach-Object {
                [void]$sb.AppendLine("   $($_.Subject) | 颁发: $($_.Issuer) | 到期: $($_.NotAfter) | 序列: $($_.Thumbprint)")
            }
        }
    }
    $sb.ToString()
}
Invoke-Collect $C '证书有效期(即将到期)' $T "$C/cert-expiry.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($loc in 'LocalMachine\My','LocalMachine\Root','LocalMachine\CA') {
        $p = "Cert:\$loc"
        if (Test-Path $p) {
            Get-ChildItem $p -ErrorAction SilentlyContinue | ForEach-Object {
                $days = ($_.NotAfter - (Get-Date)).Days
                [void]$sb.AppendLine(("{0,-6} 到期:{1} 剩余:{2}天  {3}" -f $loc, $_.NotAfter.ToString('yyyy-MM-dd'), $days, $_.Subject))
            }
        }
    }
    $sb.ToString()
}
Invoke-Collect $C '证书公钥导出(无私钥)' $T "$C/cert-public.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($loc in 'LocalMachine\My','LocalMachine\CA') {
        $p = "Cert:\$loc"
        if (Test-Path $p) {
            Get-ChildItem $p -ErrorAction SilentlyContinue | ForEach-Object {
                [void]$sb.AppendLine("===== $($_.Subject) [$loc]")
                try { [void]$sb.AppendLine($_.PublicKey.ToString()) } catch { [void]$sb.AppendLine("(公钥读取失败)") }
            }
        }
    }
    $sb.ToString()
}
if ($IncludeSecrets) {
    Invoke-Collect $C 'BitLocker 恢复密钥' $T "$C/bitlocker-recovery.txt" {
        (Get-BitLockerVolume -ErrorAction SilentlyContinue | ForEach-Object {
            try { manage-bde -protectors -get $_.MountPoint 2>&1 | Out-String } catch { "(读取失败)" }
        }) -join "`n"
    }
} else {
    Write-Meta $C 'BitLocker 恢复密钥' 'manage-bde -protectors -get' (Join-Path $script:Stage "$C/bitlocker-recovery.txt") 'skipped' 'yes' $T
    $script:Errors.Add("跳过: BitLocker 恢复密钥（需 -IncludeSecrets）")
}

# ------------------------------------------- 09 审计与事件日志
$C = '09-audit'; $T = 'required'
Invoke-Collect $C '本地安全策略导出' $T "$C/local-security-policy.inf" {
    $p = Join-Path $script:Stage "$C/local-security-policy.inf"
    secedit /export /cfg $p /quiet 2>&1 | Out-String
}
Invoke-Collect $C '审计策略' $T "$C/audit-policy.txt" { (auditpol /get /category:* 2>&1 | Out-String) }
Invoke-Collect $C '审计策略备份' $T "$C/audit-policy-backup.csv" {
    $p = Join-Path $script:Stage "$C/audit-policy-backup.csv"
    auditpol /backup /file $p 2>&1 | Out-String
}
Invoke-Collect $C '事件日志配置' $T "$C/eventlog.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($l in 'System','Application','Security','Microsoft-Windows-Sysmon/Operational','PowerShell') {
        [void]$sb.AppendLine("== $l")
        try { [void]$sb.AppendLine((wevtutil gl $l 2>&1 | Out-String)) } catch { [void]$sb.AppendLine("(读取失败)") }
    }
    $sb.ToString()
}
Invoke-Collect $C '事件日志保留策略' $T "$C/eventlog-retention.txt" {
    Get-WinEvent -ListLog * -ErrorAction SilentlyContinue |
        Where-Object { $_.RecordCount -gt 0 } |
        Select-Object LogName,RecordCount,MaximumSizeInBytes,LogMode,IsEnabled |
        Sort-Object LogName | Format-Table -AutoSize | Out-String
}
Invoke-Collect $C 'WEF 转发订阅' $T "$C/wef.txt" {
    $sb = New-Object Text.StringBuilder
    Get-WinEvent -ListPublisher * -ErrorAction SilentlyContinue | Where-Object { $_.EventSubscriptions } | ForEach-Object {
        [void]$sb.AppendLine("== $($_.Name)"); [void]$sb.AppendLine("   $($_.EventSubscriptions)")
    }
    $sb.ToString()
}
Invoke-Collect $C '高级审计策略配置' $T "$C/advanced-audit.txt" { (auditpol /get /subcategory:* 2>&1 | Out-String) }

# ------------------------------------------- 10 共享与权限
$C = '10-share'; $T = 'required'
Invoke-Collect $C 'SMB 共享' $T "$C/smb-shares.txt" { (Get-SmbShare | Select-Object Name,Path,Description,ShareState,Temporary | Format-Table -AutoSize | Out-String) }
Invoke-Collect $C '共享权限' $T "$C/share-permissions.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($s in (Get-SmbShare)) {
        [void]$sb.AppendLine("== $($s.Name)  ($($s.Path))")
        try { Get-SmbShareAccess -Name $s.Name | ForEach-Object { [void]$sb.AppendLine("   SMB : $($_.AccountName) $($_.AccessControlType) $($_.AccessRight)") } } catch {}
        if ($s.Path -and (Test-Path $s.Path)) {
            try {
                (Get-Acl -LiteralPath $s.Path).Access | ForEach-Object {
                    [void]$sb.AppendLine("   NTFS: $($_.IdentityReference) $($_.FileSystemRights) $($_.AccessControlType) $($_.IsInherited)")
                }
            } catch {}
        }
    }
    $sb.ToString()
}
Invoke-Collect $C 'NTFS ACL(关键目录)' $T "$C/acl-key-dirs.txt" {
    $sb = New-Object Text.StringBuilder
    foreach ($d in 'C:\','C:\Program Files','C:\ProgramData','C:\Windows\Temp','C:\Users') {
        if (Test-Path $d) {
            [void]$sb.AppendLine("== $d")
            try { (Get-Acl -LiteralPath $d).Access | ForEach-Object { [void]$sb.AppendLine("   $($_.IdentityReference) $($_.FileSystemRights) $($_.AccessControlType) inherited=$($_.IsInherited)") } } catch {}
        }
    }
    $sb.ToString()
}
Invoke-Collect $C '本地组策略导出' $T "$C/local-gpo.txt" { (gpresult /scope computer /r 2>&1 | Out-String); (gpresult /scope user /r 2>&1 | Out-String) }
Invoke-Collect $C '域组策略结果' $T "$C/domain-gpo.txt" { (gpresult /scope computer /r 2>&1 | Out-String) }

# ------------------------------------------- 11 域与其它
$C = '11-gpo'; $T = 'check'
Invoke-Collect $C '域控制器与 DNS' $T "$C/domain-controllers.txt" {
    (Get-ADDomain -ErrorAction SilentlyContinue | Format-List | Out-String)
    (Get-ADDomainController -ErrorAction SilentlyContinue | Select-Object Name,IPv4Address,IsGlobalCatalog,OperationMaster | Format-Table -AutoSize | Out-String)
}
Invoke-Collect $C 'AD 计算机对象' $T "$C/ad-computers.txt" {
    (Get-ADComputer -Filter * -Properties Description,OperatingSystem,IPv4Address -ErrorAction SilentlyContinue |
        Select-Object Name,IPv4Address,OperatingSystem,Description | Format-Table -AutoSize | Out-String)
}
Invoke-Collect $C 'WMI 事件订阅' $T "$C/wmi-subscription.txt" {
    $sb = New-Object Text.StringBuilder
    Get-CimInstance -Namespace root/subscription -ClassName __FilterToConsumerBinding -ErrorAction SilentlyContinue | ForEach-Object { [void]$sb.AppendLine($_.ToString()) }
    Get-CimInstance -Namespace root/subscription -ClassName __EventFilter -ErrorAction SilentlyContinue | ForEach-Object { [void]$sb.AppendLine($_.ToString()) }
    $sb.ToString()
}
Invoke-Collect $C 'Defender 状态' $T "$C/defender.txt" { (Get-MpComputerStatus -ErrorAction SilentlyContinue | Format-List | Out-String); (Get-MpPreference -ErrorAction SilentlyContinue | Select-Object ExclusionPath,ExclusionProcess,DisableRealtimeMonitoring | Format-List | Out-String) }
Invoke-Collect $C 'Windows 更新状态' $T "$C/windows-update.txt" {
    (Get-HotFix | Sort-Object InstalledOn -Descending | Select-Object -First 10 HotFixID,InstalledOn | Format-Table -AutoSize | Out-String)
    (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\Auto Update' -ErrorAction SilentlyContinue | Format-List | Out-String)
}

# ============================================================== 收尾
Write-Host "[collect] 采集完成，生成清单与校验"

$manifestFile = Join-Path $script:Stage 'MANIFEST.tsv'
# TSV 用无 BOM 的 UTF-8：BOM 会污染第一列，导致 awk -F'\t' 解析出 "\ufeff01-host" 这类脏值。
# 数组用 -join 显式合并，确保每行一条记录、以 Tab 分隔。
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[IO.File]::WriteAllText($manifestFile, ($script:Manifest -join "`r`n"), $utf8NoBom)

$errorsFile = Join-Path $script:Stage 'ERRORS.txt'
[IO.File]::WriteAllText($errorsFile, ($script:Errors -join "`r`n"), $utf8NoBom)

$total = $script:Manifest.Count
# 按 Tab 切分后取第 5 列（状态列，索引 4）统计异常项
$failed = 0
foreach ($m in $script:Manifest) {
    $cols = $m -split "`t"
    if ($cols.Count -gt 4 -and $cols[4] -ne 'ok') { $failed++ }
}

$meta = @"
# 采集元信息

| 项 | 值 |
|---|---|
| 主机 | $hostName |
| 域 | $env:USERDNSDOMAIN |
| 时间 | $(Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK') |
| 采集器版本 | $Version |
| 管理员 | $(if (Test-Admin) {'是'} else {'否'}) |
| 含敏感项 | $(if ($IncludeSecrets) {'是'} else {'否（已跳过敏感项）'}) |
| 采集项总数 | $total |
| 异常项 | $failed |

> 本归档为变更前置配置备份，变更后请按 RESTORE-CHECKLIST.md 逐项核对恢复。
"@
Set-Content -LiteralPath (Join-Path $script:Stage '00-META.md') -Value $meta -Encoding UTF8

# 恢复清单
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add('# 变更后恢复核对清单')
$lines.Add('')
$lines.Add("由 collect-windows.ps1 v$Version 自动生成，采集时间 $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')，主机 $hostName。")
$lines.Add('')
$lines.Add('## A. 必须恢复配置清单')
$lines.Add('')
$lines.Add('| 分类 | 项目 | 来源 | 归档内路径 | 状态 |')
$lines.Add('|---|---|---|---|---|')
foreach ($m in ($script:Manifest | Where-Object { ($_ -split "`t")[6] -eq 'required' })) {
    $c = $m -split "`t"
    $lines.Add(('| {0} | {1} | `{2}` | `{3}` | {4} |' -f $c[0],$c[1],($c[2] -replace '\|','\|'),$c[3],$c[4]))
}
$lines.Add('')
$lines.Add('## B. 仅备查清单')
$lines.Add('')
$lines.Add('| 分类 | 项目 | 来源 | 归档内路径 | 状态 |')
$lines.Add('|---|---|---|---|---|')
foreach ($m in ($script:Manifest | Where-Object { ($_ -split "`t")[6] -eq 'check' })) {
    $c = $m -split "`t"
    $lines.Add(('| {0} | {1} | `{2}` | `{3}` | {4} |' -f $c[0],$c[1],($c[2] -replace '\|','\|'),$c[3],$c[4]))
}
$lines.Add('')
$lines.Add('## C. 采集异常项')
$lines.Add('')
foreach ($m in ($script:Manifest | Where-Object { ($_ -split "`t")[4] -ne 'ok' })) {
    $c = $m -split "`t"
    $lines.Add(('- [{0}] {1} / {2} — `{3}` ({4})' -f $c[4],$c[0],$c[1],$c[2],$c[3]))
}
if ($script:Errors.Count -gt 0) {
    $lines.Add('')
    $lines.Add('### 错误详情')
    $lines.Add('')
    $lines.Add('```')
    foreach ($e in $script:Errors) { $lines.Add($e) }
    $lines.Add('```')
}
$lines.Add('')
$lines.Add('## D. 采集耗时 TOP10（评估变更窗口内的采集成本）')
$lines.Add('')
$lines.Add('| 分类 | 项目 | 耗时(毫秒) | 状态 |')
$lines.Add('|---|---|---|---|')
$sorted = $script:Manifest |
    Where-Object { ($_ -split "`t").Count -gt 7 } |
    ForEach-Object {
        $c = $_ -split "`t"
        [PSCustomObject]@{ Cat = $c[0]; Item = $c[1]; Ms = [int]$c[7]; Status = $c[4] }
    } |
    Sort-Object Ms -Descending |
    Select-Object -First 10
foreach ($r in $sorted) {
    $lines.Add(('| {0} | {1} | {2} | {3} |' -f $r.Cat, $r.Item, $r.Ms, $r.Status))
}
Set-Content -LiteralPath (Join-Path $script:Stage '01-RESTORE-CHECKLIST.md') -Value $lines -Encoding UTF8

# 汇总 JSON（字段与 Linux 侧保持一致，便于上层统一解析）
$elapsedMs = 0
foreach ($m in $script:Manifest) {
    $c = $m -split "`t"
    if ($c.Count -gt 7) { $elapsedMs += [int]$c[7] }
}
$summary = [ordered]@{
    host            = $hostName
    version         = $Version
    time            = (Get-Date -Format 'yyyy-MM-ddTHH:mm:ssK')
    total           = $total
    failed          = $failed
    elapsed_ms      = $elapsedMs
    include_secrets = [bool]$IncludeSecrets
} | ConvertTo-Json -Compress
# 无 BOM：BOM 会让 Ansible 的 from_json 解析失败
[IO.File]::WriteAllText((Join-Path $script:Stage '02-SUMMARY.json'), $summary, (New-Object System.Text.UTF8Encoding($false)))

# 校验和
$sumFile = Join-Path $script:Stage 'CHECKSUMS.sha256'
$sumLines = Get-ChildItem -Path $script:Stage -Recurse -File |
    Where-Object { $_.Name -ne 'CHECKSUMS.sha256' } |
    ForEach-Object {
        $h = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLower()
        $rel = $_.FullName.Substring($script:Stage.Length).TrimStart('\','/') -replace '\\','/'
        "$h  $rel"
    }
Set-Content -LiteralPath $sumFile -Value $sumLines -Encoding ASCII

# 打包
$archive = Join-Path $OutputPath "${baseDir}.zip"
if (Test-Path $archive) { Remove-Item $archive -Force }
try {
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    [System.IO.Compression.ZipFile]::CreateFromDirectory($script:Stage, $archive)
} catch {
    Write-Error "打包失败: $($_.Exception.Message)"
    exit 3
}

$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLower()
Set-Content -LiteralPath "$archive.sha256" -Value "$hash  $(Split-Path $archive -Leaf)" -Encoding ASCII

# 在输出目录额外留一份摘要文件，供 Ansible/Semaphore 直接读取。
# 不依赖解析 stdout —— stdout 可能混入噪声。
# 无 BOM：BOM 会让 Ansible 的 from_json 解析失败。
[IO.File]::WriteAllText((Join-Path $OutputPath "${baseDir}.summary.json"), $summary, (New-Object System.Text.UTF8Encoding($false)))

Write-Host "[collect] 归档: $archive"
Write-Host "[collect] 校验: $archive.sha256"
Write-Host "[collect] 采集项: $total  异常: $failed"
Write-Output $summary

if (-not $KeepStage) { Remove-Item -LiteralPath $script:Stage -Recurse -Force -ErrorAction SilentlyContinue }

if ($failed -gt 0) { exit 4 }
exit 0
