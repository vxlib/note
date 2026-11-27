# 使用指南与故障排查

> 面向日常使用：装、跑、看、归档，以及出问题时怎么定位。

---

## 一、安装

### 1.1 Linux

```bash
# 标准安装（有 root 装到 /usr/local，无 root 装到 ~/.local）
curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash

# 指定前缀
curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash -s -- --prefix /opt/ops

# 卸载
curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash -s -- --uninstall
```

管道执行时可用环境变量传参：

| 变量 | 说明 |
|---|---|
| `OPS_COLLECT_PREFIX` | 安装前缀 |
| `OPS_COLLECT_VERSION` | 版本号 |
| `OPS_COLLECT_REPO` | 仓库地址（换内网镜像时用） |
| `OPS_COLLECT_BRANCH` | 分支或 tag |
| `OPS_COLLECT_UNINSTALL` | 设为 `1` 执行卸载 |
| `OPS_COLLECT_FORCE` | 设为 `1` 覆盖已有安装 |

### 1.2 内网 / 离线环境

内网机器通常连不上 GitHub。用 `--from` 从本地文件安装：

```bash
# 把 collect-linux.sh 拷到跳板机后
bash install.sh --prefix /opt/ops --from ./collect-linux.sh --force
```

Windows 同理：

```powershell
.\install.ps1 -Prefix 'D:\ops' -FromFile '.\collect-windows.ps1' -Force
```

### 1.3 Windows

```powershell
# 标准安装
irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex

# 卸载
irm https://raw.githubusercontent.com/vxlib/note/main/scripts/install.ps1 | iex -Arg @{ Uninstall = $true }
```

> **管道执行的限制**：`irm | iex` 无法传 `param()` 参数。
> 需要自定义就用环境变量：`$env:OPS_COLLECT_PREFIX = 'D:\ops'`。

**执行策略**：若报 `无法加载文件...因为在此系统上禁止运行脚本`：

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

---

## 二、执行

### 2.1 单机

```bash
# Linux
sudo ops-collect --output /var/tmp/ops-collect --label CHG-2026-1101

# Windows（管理员 PowerShell）
powershell -ExecutionPolicy Bypass -File "$env:ProgramData\ops-collect\ops-collect.ps1" `
  -OutputPath C:\ops-collect -Label CHG-2026-1101
```

### 2.2 批量（Ansible）

```bash
ansible-playbook -i ansible/inventory.example ansible/site.yml \
  --limit web-01.example.com \
  -e "opscollect_label=CHG-2026-1101"
```

**先单机试跑，再全量。** 批量采集虽只读，但仍会占用目标机 IO 和 SSH 连接数。

### 2.3 批量（Semaphore UI）

见 [semaphore.md](semaphore.md)。

---

## 三、看结果

### 3.1 采集摘要

```bash
cat /var/tmp/ops-collect/<host>_<label>_<ts>.summary.json
```

```json
{"host":"web-01","version":"1.0.0","time":"2026-11-27T18:00:00+08:00",
 "total":147,"failed":0,"elapsed_ms":12345,"include_secrets":0}
```

`failed` 是**需要关注但不阻断使用**的项数，看下面的状态语义。

### 3.2 状态语义

| 状态 | 含义 | 处理 |
|---|---|---|
| `ok` | 采集成功 | 无需处理 |
| `missing` | 目标文件/命令不存在 | 确认该组件是否本就不该装（如无 IIS 的机器）；若应当存在，说明环境异常 |
| `denied` | 无权限读取 | **用 root/管理员重跑**，这是最常见的"采不全"原因 |
| `error` | 命令执行失败 | 看 `ERRORS.txt` 里的原文 |
| `timeout` | 超过 `--timeout`（默认 60s） | 该项耗时超限，通常是存储或网络 IO 异常，值得单独查 |
| `skipped` | 按设计跳过 | 如未开启 `--include-secrets` 时的敏感项 |

### 3.3 恢复核对表

归档内 `01-RESTORE-CHECKLIST.md` 是变更后逐项打勾用的：

- **A. 必须恢复配置清单** —— 变更后按此逐项核对
- **B. 仅备查清单** —— 变更后确认是否需要保留
- **C. 采集异常项** —— 没采到的项，变更前需人工补
- **D. 采集耗时 TOP10** —— 评估下次采集的时间成本

### 3.4 台账查询

```bash
# 查所有非 ok 项
awk -F'\t' '$5!="ok" {print $1"\t"$2"\t"$5}' MANIFEST.tsv

# 查某一项的来源与路径
awk -F'\t' '$2 ~ /静态路由/ {print}' MANIFEST.tsv

# 统计各分类采集项数
awk -F'\t' '{print $1}' MANIFEST.tsv | sort | uniq -c
```

MANIFEST 列定义：

```
1 分类 | 2 项目 | 3 来源 | 4 归档内路径 | 5 状态 | 6 敏感(yes/no) | 7 恢复级别(required/check) | 8 耗时(毫秒)
```

---

## 四、归档与留存

对应清单第五节"归档要求"：

```bash
cd /var/tmp/ops-collect
tar czf ops-collect-all_$(date +%F).tar.gz .
sha256sum ops-collect-all_$(date +%F).tar.gz > ops-collect-all_$(date +%F).tar.gz.sha256
```

命名约定：`<主机名>_变更前配置备份_<日期>.zip`（清单里约定的格式）。

留存位置：CMDB 附件 / 变更工单附件 / 对象存储。

**清理**：变更完成并确认恢复无误后，删除目标主机上的临时归档。
Ansible 角色已自动清理远端暂存文件；手工执行的请自行删除。

---

## 五、故障排查

### 5.1 采不全，大量 `denied`

**原因**：没用 root / 管理员运行。

```bash
sudo ops-collect ...                    # Linux
# Windows 用管理员 PowerShell
```

### 5.2 `01-RESTORE-CHECKLIST.md` 里某项是 `missing`

先确认这台机器**应该**有该项。比如 IIS 机器才有 `05-services/iis.txt`，
非域控机器的 `11-gpo/domain-controllers.txt` 必然为空——这类 missing 是正常的。

真需要该配置时，说明环境异常或该主机原本就没有，变更后需要单独补。

### 5.3 归档里文件是空的

对应项在 `MANIFEST.tsv` 里查状态。空文件 + `ok` 说明命令本身输出就为空
（比如该服务未监听任何端口）；空文件 + `error` 看 `ERRORS.txt`。

### 5.4 采集很慢

看 `01-RESTORE-CHECKLIST.md` 的 **D. 采集耗时 TOP10**。常见慢点：

| 慢项 | 原因 | 处理 |
|---|---|---|
| `find` 类扫描项 | 磁盘慢或目录巨大 | 已限制扫描范围；仍慢则该机 IO 异常 |
| `systemctl` 类 | systemd 状态异常 | 检查是否有服务卡在 activating |
| `journalctl` | 日志量大 | 已用 `--disk-usage` 代替全量读取 |

Linux 上正常单主机采集通常在 **10 秒内**完成（147 项）。

### 5.5 Windows 报"不允许使用与号(&)"

说明脚本文件不是 UTF-8 BOM 编码，Windows PowerShell 5.1 按 GBK 解析中文时乱码破坏了引号配对。

修复：确保 `.ps1` 文件带 UTF-8 BOM。安装器已自动处理（下载后重写为 BOM），
手工拷贝脚本时需自行确认。

### 5.6 Windows 采集项大量 `error`

常见原因（本机实测验证过）：

- `reg.exe` 被安全策略拦截 → 注册表类项全部 error
- 非域控机器 → AD/GPO 类项 error（正常）
- 未装 IIS/Hyper-V/BitLocker → 对应项 error（正常）
- 非管理员运行 → 防火墙规则、安全策略类项 error

### 5.7 Ansible 任务报"未找到采集摘要文件"

采集脚本没成功跑完。按顺序查：

1. 目标主机上 `/tmp`（Windows 为 `C:\Windows\Temp\ops-collect`）是否可写
2. 目标主机是否能执行 `bash` / `powershell`
3. 任务日志里的 `stdout` / `stderr` 段

### 5.8 归档没回传到 runner

`opscollect_fetch_dir` 必须可写。runner 若是容器，该路径要是挂载卷，
否则容器销毁后归档丢失。

---

## 六、性能与容量

| 场景 | 建议 |
|---|---|
| 采集耗时 | Linux 单机 ~10s，Windows 单机 ~30-60s |
| 并发 | `--forks 20` 起步，观察失败率再调。过高会打垮目标机 SSH |
| runner 磁盘 | 单机归档约 200KB-2MB（取决于配置量）。1000 台约 0.5-2GB，**注意预留** |
| 目标机磁盘 | 临时目录占用同归档大小，回传后自动清理 |
| 采集窗口 | 建议避开业务高峰；只读但仍占 IO |

---

## 七、扩展采集项

清单要加东西时，改采集脚本即可，Semaphore 侧无需改动。

**Linux**（`scripts/collect-linux.sh`）加一项：

```bash
collect_cmd "$C" "新项目名" "$T" "$C/new-file.txt" -- 某命令 参数
```

**Windows**（`scripts/collect-windows.ps1`）加一项：

```powershell
Invoke-Collect $C '新项目名' $T "$C/new-file.txt" { 某 cmdlet }
```

约定：
- 分类目录用两位数字前缀（`12-` `13-` …），保持顺序可读
- 恢复级别：`required`（必须恢复）或 `check`（仅备查）
- 涉及敏感内容用 `collect_secret_file` / `Protect-Secret` 思路处理，
  **不要**直接复制明文口令

改完务必在本机跑一遍，确认 `MANIFEST.tsv` 状态符合预期。
