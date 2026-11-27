#!/usr/bin/env bash
#
# collect-linux.sh — 操作系统变更（重装/迁移/升级/换主机）前置配置只读采集器
#
# 把 docs/Readme.md 的《变更前置信息收集清单》从"人工勾选"变成"脚本可执行"。
#
# 设计原则（与清单一一对应）：
#   1) 只读   —— 不修改系统状态、不安装软件、不停服务、不改权限；所有操作均为读取或导出。
#   2) 完备   —— 清单里的每一项要么采到，要么在 MANIFEST.tsv 里标记明确原因（缺失/无权限/命令不存在）。
#   3) 可核对 —— 产出 MANIFEST.tsv（逐项来源与状态）、CHECKSUMS.sha256、RESTORE-CHECKLIST.md（必须恢复/仅备查）。
#   4) 不泄密 —— 私钥、shadow 口令、AK/SK 默认脱敏或跳过，需显式 --include-secrets 才导出。
#
# 退出码：0 成功；2 参数错误；3 采集归档失败；4 部分项目采集失败（详见 MANIFEST.tsv）。
#
set -uo pipefail

VERSION="1.0.0"

# ---------------------------------------------------------------- 默认参数
OUTPUT_DIR="/var/tmp/ops-collect"
LABEL=""
INCLUDE_SECRETS=0
KEEP_STAGE=0
LIST_ONLY=0
CMD_TIMEOUT=60
STAGE=""

usage() {
    cat <<'EOF'
collect-linux.sh — 变更前置配置只读采集器 (Linux)

用法:
  ./collect-linux.sh [选项]

选项:
  -o, --output DIR      输出目录（默认 /var/tmp/ops-collect）
  -l, --label TEXT      归档标签，拼进文件名，便于对应变更单号
      --include-secrets 导出敏感项（私钥、shadow 口令、疑似 AK/SK）。默认关闭。
      --keep-stage      保留中间目录，便于排查（默认打包后清理）
      --timeout SEC     单条命令超时秒数（默认 60）
      --list            只打印将要采集的项目清单，不实际执行
  -h, --help            显示本帮助

产物:
  <output>/<host>_<label>_<timestamp>.tar.gz   配置归档包
  <output>/<host>_<label>_<timestamp>.tar.gz.sha256   校验文件

退出码: 0 成功 / 2 参数错误 / 3 归档失败 / 4 部分采集失败
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        -o|--output)      OUTPUT_DIR="${2:?--output 需要参数}"; shift 2 ;;
        -l|--label)       LABEL="${2:?--label 需要参数}"; shift 2 ;;
        --include-secrets) INCLUDE_SECRETS=1; shift ;;
        --keep-stage)     KEEP_STAGE=1; shift ;;
        --timeout)        CMD_TIMEOUT="${2:?--timeout 需要参数}"; shift 2 ;;
        --list)           LIST_ONLY=1; shift ;;
        -h|--help)        usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

# ---------------------------------------------------------------- 基础工具
have() { command -v "$1" >/dev/null 2>&1; }

log()  { printf '[collect] %s\n' "$*" >&2; }
die()  { printf '[collect] 错误: %s\n' "$*" >&2; exit "${2:-3}"; }

IS_ROOT=0
[ "$(id -u)" = "0" ] && IS_ROOT=1

# ------------------------------------------------------- 清单登记（台账）
# MANIFEST 列: 分类<TAB>项目<TAB>来源<TAB>文件<TAB>状态<TAB>敏感<TAB>恢复级别<TAB>耗时秒
#   状态     : ok / missing / denied / error / timeout / skipped
#   恢复级别 : required 必须恢复 / check 仅备查
#   耗时     : 该项采集耗时（秒），用于评估变更窗口内的采集成本
MANIFEST=""

record() { # category item source file status sensitive tier elapsed
    local file="$4"
    # 剥离暂存目录前缀，得到归档内的相对路径。
    # $STAGE 与 $file 的分隔符可能不一致（Windows 下 mktemp 返回反斜杠路径），
    # 因此同时处理正反两种分隔符。纯参数展开，无进程开销。
    local rel="$file"
    rel="${rel#"$STAGE"/}"
    rel="${rel#"$STAGE"\\}"
    rel="${rel#"/"}"
    rel="${rel#"\\"}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$1" "$2" "$3" "$rel" "$5" "$6" "$7" "${8:-0}" >> "$MANIFEST"
}

# 计时器：统一以毫秒为单位。
# 优先用 bash 内建 EPOCHREALTIME（bash 5+，微秒精度），回退到内建 SECONDS（秒精度）。
# 全程不调用 date，避免每项一次进程创建开销（147 项可省约 20+ 秒）。
_TICK_UNIT="sec"
if [ -n "${EPOCHREALTIME:-}" ]; then
    _now() { local t="${EPOCHREALTIME/[.,]/}"; echo $(( t / 1000 )); }
    _TICK_UNIT="ms"
else
    _now() { echo $(( SECONDS * 1000 )); }
fi

# 采集命令输出（argv 形式）
collect_cmd() { # category item tier dest -- cmd args...
    local cat="$1" item="$2" tier="$3" dest="$4"; shift 4
    [ "$1" = "--" ] && shift
    local src="$*"
    local f="$STAGE/$dest"
    mkdir -p "$(dirname "$f")"

    local rc=0
    local t0 t1
    t0=$(_now)
    if have timeout; then
        timeout "$CMD_TIMEOUT" "$@" >"$f" 2>"$f.err"; rc=$?
    else
        "$@" >"$f" 2>"$f.err"; rc=$?
    fi
    t1=$(_now)

    case $rc in
        0) record "$cat" "$item" "$src" "$f" ok no "$tier" "$((t1-t0))" ;;
        124) record "$cat" "$item" "$src" "$f" timeout no "$tier" "$((t1-t0))"
             printf '  超时(%ss): %s\n' "$CMD_TIMEOUT" "$src" >> "$STAGE/ERRORS.txt" ;;
        127) record "$cat" "$item" "$src" "$f" missing no "$tier" "$((t1-t0))" ;;
        126) record "$cat" "$item" "$src" "$f" error no "$tier" "$((t1-t0))" ;;
        *)  record "$cat" "$item" "$src" "$f" error no "$tier" "$((t1-t0))"
            printf '  失败(rc=%s): %s\n' "$rc" "$src" >> "$STAGE/ERRORS.txt" ;;
    esac
    [ -s "$f.err" ] && cat "$f.err" >> "$STAGE/ERRORS.txt" 2>/dev/null
    rm -f "$f.err"
    return 0
}

# 采集命令输出（shell 字符串形式，支持管道/重定向）
collect_sh() { # category item tier dest shell_cmd
    local cat="$1" item="$2" tier="$3" dest="$4" src="$5"
    local f="$STAGE/$dest"
    mkdir -p "$(dirname "$f")"
    local rc=0
    local t0 t1
    t0=$(_now)
    if have timeout; then
        timeout "$CMD_TIMEOUT" bash -c "$src" >"$f" 2>"$f.err"; rc=$?
    else
        bash -c "$src" >"$f" 2>"$f.err"; rc=$?
    fi
    t1=$(_now)
    case $rc in
        0)   record "$cat" "$item" "$src" "$f" ok no "$tier" "$((t1-t0))" ;;
        124) record "$cat" "$item" "$src" "$f" timeout no "$tier" "$((t1-t0))" ;;
        127) record "$cat" "$item" "$src" "$f" missing no "$tier" "$((t1-t0))" ;;
        *)   record "$cat" "$item" "$src" "$f" error no "$tier" "$((t1-t0))" ;;
    esac
    [ -s "$f.err" ] && cat "$f.err" >> "$STAGE/ERRORS.txt" 2>/dev/null
    rm -f "$f.err"
    return 0
}

# 复制文件（保持属性）
collect_file() { # category item tier dest src
    local cat="$1" item="$2" tier="$3" dest="$4" src="$5"
    local f="$STAGE/$dest"
    local t0 t1
    t0=$(_now)
    if [ ! -e "$src" ]; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" missing no "$tier" "$((t1-t0))"
        return 0
    fi
    mkdir -p "$(dirname "$f")"
    local t0 t1
    t0=$(_now)
    if cp -a "$src" "$f" 2>/dev/null; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" ok no "$tier" "$((t1-t0))"
    else
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" denied no "$tier" "$((t1-t0))"
        printf '  无权限读取: %s\n' "$src" >> "$STAGE/ERRORS.txt"
    fi
    return 0
}

# 复制目录内容
collect_dir() { # category item tier dest srcdir
    local cat="$1" item="$2" tier="$3" dest="$4" src="$5"
    local f="$STAGE/$dest"
    local t0 t1
    t0=$(_now)
    if [ ! -d "$src" ]; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" missing no "$tier" "$((t1-t0))"
        return 0
    fi
    mkdir -p "$f"
    if cp -a "$src/." "$f/" 2>/dev/null; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" ok no "$tier" "$((t1-t0))"
    else
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" denied no "$tier" "$((t1-t0))"
    fi
    return 0
}

# 采集目录内的文件列表（只列不取）
collect_ls() { # category item tier dest srcdir
    local cat="$1" item="$2" tier="$3" dest="$4" src="$5"
    local f="$STAGE/$dest"
    local t0 t1
    t0=$(_now)
    if [ ! -d "$src" ]; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" missing no "$tier" "$((t1-t0))"
        return 0
    fi
    mkdir -p "$(dirname "$f")"
    ls -la "$src" >"$f" 2>/dev/null
    t1=$(_now)
    record "$cat" "$item" "ls -la $src" "$f" ok no "$tier" "$((t1-t0))"
    return 0
}

# --------------------------------------------------------------- 敏感项处理
# 脱敏：把可能含密钥的值替换成 ***REDACTED***
redact() { # src dest
    sed -E \
        -e 's/([A-Za-z_]*(SECRET|SECRET_KEY|ACCESS_KEY|SECRET_KEY_ID|ACCESS_KEY_ID|TOKEN|PASSWORD|PASSWD|PRIVATE_KEY|APIKEY|API_KEY)[A-Za-z_]*[=:][[:space:]]*)[^[:space:]"'"'"']+/\1***REDACTED***/Ig' \
        -e 's/-----BEGIN [A-Z ]*PRIVATE KEY-----.*/***REDACTED-PRIVATE-KEY***/g' \
        "$1" > "$2" 2>/dev/null
}

collect_secret_file() { # category item tier dest src
    local cat="$1" item="$2" tier="$3" dest="$4" src="$5"
    local f="$STAGE/$dest"
    local t0 t1
    t0=$(_now)
    if [ ! -e "$src" ]; then
        t1=$(_now)
        record "$cat" "$item" "$src" "$f" missing yes "$tier" "$((t1-t0))"
        return 0
    fi
    mkdir -p "$(dirname "$f")"
    if [ "$INCLUDE_SECRETS" = "1" ]; then
        if cp -a "$src" "$f" 2>/dev/null; then
            t1=$(_now)
            record "$cat" "$item" "$src" "$f" ok yes "$tier" "$((t1-t0))"
        else
            t1=$(_now)
            record "$cat" "$item" "$src" "$f" denied yes "$tier" "$((t1-t0))"
        fi
    else
        redact "$src" "$f"
        t1=$(_now)
        record "$cat" "$item" "$src(脱敏)" "$f" ok yes "$tier" "$((t1-t0))"
    fi
    return 0
}

# ================================================================== 开始
HOST="$(hostname 2>/dev/null || cat /etc/hostname 2>/dev/null || echo unknown)"
HOST="${HOST//[^A-Za-z0-9._-]/_}"
TS="$(date +%Y%m%d_%H%M%S)"
BASE="${HOST}"
[ -n "$LABEL" ] && BASE="${HOST}_${LABEL}"
BASEDIR="${BASE}_${TS}"

if [ "$LIST_ONLY" = "1" ]; then
    echo "采集项目清单（来源 docs/Readme.md）："
    echo "  01-host        主机标识/版本/时区/NTP/虚拟化"
    echo "  02-accounts    本地用户、用户组、域对接、sudo、SSH 密钥关系、口令策略"
    echo "  03-network     网卡、路由、防火墙、代理、白名单"
    echo "  04-storage     分区、挂载、LVM、加密、快照备份"
    echo "  05-services    自启服务、端口、第三方 Agent"
    echo "  06-cron        crontab、cron.d、systemd timer"
    echo "  07-logging     日志采集、审计策略、轮转"
    echo "  08-env         系统与用户环境变量、profile、alias"
    echo "  09-certs       CA、SSL 证书、API 密钥清单"
    echo "  10-baseline    SELinux、PAM、包管理、基线豁免、sysctl、limits"
    echo "  11-fstab       /etc/fstab、hosts、resolv.conf、模块"
    exit 0
fi

mkdir -p "$OUTPUT_DIR" || die "无法创建输出目录 $OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/ops-collect.XXXXXX")" || die "无法创建临时目录"
MANIFEST="$STAGE/MANIFEST.tsv"
: > "$MANIFEST"
: > "$STAGE/ERRORS.txt"

cleanup() {
    # 逐项清理暂存目录；不整体递归删除，避免误删
    [ "$KEEP_STAGE" = "0" ] || return 0
    [ -d "$STAGE" ] || return 0
    find "$STAGE" -type f -delete 2>/dev/null || true
    find "$STAGE" -depth -type d -exec rmdir {} + 2>/dev/null || true
    return 0
}
trap cleanup EXIT

log "主机: $HOST   输出: $OUTPUT_DIR"
[ "$IS_ROOT" = "1" ] || log "警告: 非 root 运行，部分配置将标记为 denied（建议用 sudo 或在 Semaphore 中配置提权）"

# --------------------------------------------- 01 主机基础标识（CMDB 必填）
C="01-host"; T="required"
collect_cmd "$C" "主机名" "$T" "$C/hostname.txt"      -- hostname
collect_cmd "$C" "FQDN" "$T" "$C/fqdn.txt"            -- hostname -f
collect_cmd "$C" "系统版本" "$T" "$C/os-release.txt"   -- cat /etc/os-release
collect_sh  "$C" "发行版补充" "$T" "$C/redhat-release.txt" 'cat /etc/redhat-release 2>/dev/null || cat /etc/debian_version 2>/dev/null || echo n/a'
collect_cmd "$C" "内核版本" "$T" "$C/uname.txt"        -- uname -a
collect_cmd "$C" "运行时长与负载" "$T" "$C/uptime.txt"  -- uptime
collect_cmd "$C" "虚拟化类型" "$T" "$C/virt.txt"       -- systemd-detect-virt
collect_cmd "$C" "系统时区" "$T" "$C/timezone.txt"     -- timedatectl
collect_cmd "$C" "NTP 同步状态" "$T" "$C/chronyc.txt"  -- chronyc sources
collect_cmd "$C" "NTP 配置" "$T" "$C/ntp.conf"        -- cat /etc/chrony.conf
collect_file "$C" "NTP 配置(rhel)" "$T" "$C/ntp.conf.rhel" /etc/ntp.conf
collect_cmd "$C" "CPU 信息" "$T" "$C/cpu.txt"          -- lscpu
collect_sh  "$C" "内存概要" "$T" "$C/mem.txt"          'free -m; echo; grep -E "MemTotal|MemAvailable|SwapTotal|SwapFree" /proc/meminfo'
collect_cmd "$C" "块设备" "$T" "$C/lsblk.txt"          -- lsblk -f
collect_sh  "$C" "网卡与 MAC" "$T" "$C/ip-addr.txt"    'ip -brief addr 2>/dev/null || ip addr'
collect_sh  "$C" "IP 地址(详细)" "$T" "$C/ip-addr-full.txt" 'ip addr'
collect_cmd "$C" "硬件型号" "$T" "$C/dmi.txt"          -- dmidecode -t system
collect_cmd "$C" "块设备映射" "$T" "$C/lsblk-tree.txt" -- lsblk -t
collect_file "$C" "资产信息" "$T" "$C/asset-info.txt" /etc/vxlib/asset-info.txt

# --------------------------------------------- 02 账号与权限
C="02-accounts"; T="required"
collect_file "$C" "本地用户清单" "$T" "$C/passwd" /etc/passwd
collect_file "$C" "本地用户组清单" "$T" "$C/group" /etc/group
collect_file "$C" "sudoers" "$T" "$C/sudoers" /etc/sudoers
collect_dir  "$C" "sudoers.d 放权" "$T" "$C/sudoers.d" /etc/sudoers.d
collect_sh   "$C" "域对接状态" "$T" "$C/domain.txt" \
    'if command -v realm >/dev/null 2>&1; then realm list; elif command -v adcli >/dev/null 2>&1; then adcli info; elif [ -f /etc/krb5.keytab ]; then echo "存在 /etc/krb5.keytab (Kerberos)"; klist -k 2>/dev/null; else echo "未检测到域/SSO 客户端"; fi'
collect_sh   "$C" "SSSD/AD 域配置" "$T" "$C/sssd.conf" 'cat /etc/sssd/sssd.conf 2>/dev/null || echo n/a'
collect_sh   "$C" "LDAP 配置" "$T" "$C/ldap.conf" 'cat /etc/openldap/ldap.conf 2>/dev/null; cat /etc/nslapd.conf 2>/dev/null || true'
collect_sh   "$C" "SSH 主机互信关系" "$T" "$C/ssh-trust.txt" \
    'for d in /root /home/*; do [ -f "$d/.ssh/authorized_keys" ] && { echo "== $d/.ssh/authorized_keys"; grep -v "^#" "$d/.ssh/authorized_keys" 2>/dev/null | cut -c1-40; }; done; true'
collect_sh   "$C" "SSH 私钥清单(仅文件名)" "$T" "$C/ssh-keys.txt" \
    'find /root /home -maxdepth 3 -name "id_*" -not -name "*.pub" -printf "%p %m\n" 2>/dev/null; find /etc/ssh -maxdepth 1 -name "ssh_host_*_key" -not -name "*.pub" -printf "%p %m\n" 2>/dev/null'
collect_file "$C" "SSH 客户端配置" "$T" "$C/ssh_config" /etc/ssh/ssh_config
collect_file "$C" "SSH 服务端配置" "$T" "$C/sshd_config" /etc/ssh/sshd_config
collect_dir  "$C" "sshd_config.d" "$T" "$C/sshd_config.d" /etc/ssh/sshd_config.d
collect_sh   "$C" "口令策略" "$T" "$C/password-policy.txt" \
    'if command -v chage >/dev/null 2>&1; then for u in $(cut -d: -f1 /etc/passwd); do echo "== $u"; chage -l "$u" 2>/dev/null; done; else echo "chage 不存在"; fi'
collect_secret_file "$C" "shadow 口令哈希" "$T" "$C/shadow" /etc/shadow
collect_sh   "$C" "登录失败锁定" "$T" "$C/faillock.txt" \
    'if command -v faillock >/dev/null 2>&1; then faillock; fi; grep -R "^[^#].*pam_faillock" /etc/pam.d 2>/dev/null; true'
collect_sh   "$C" "特殊权限账号" "$T" "$C/special-accounts.txt" \
    'awk -F: "\$3==0 || \$7 !~ /(nologin|false|sync|shutdown|halt)\$/" /etc/passwd 2>/dev/null; true'

# --------------------------------------------- 03 网络配置
C="03-network"; T="required"
collect_sh "$C" "路由表(含默认路由)" "$T" "$C/route.txt" 'ip route show; echo; echo "== 策略路由"; ip rule show; echo; echo "== IPv6"; ip -6 route show'
collect_file "$C" "网卡配置(network-scripts)" "$T" "$C/ifcfg" /etc/sysconfig/network-scripts
collect_file "$C" "网卡配置(netplan)" "$T" "$C/netplan" /etc/netplan
collect_file "$C" "网卡配置(networkd)" "$T" "$C/systemd-network" /etc/systemd/network
collect_file "$C" "网卡配置(debian interfaces)" "$T" "$C/interfaces" /etc/network/interfaces
collect_sh  "$C" "NetworkManager 连接" "$T" "$C/nmcli.txt" 'nmcli -f all connection show 2>/dev/null || echo n/a'
collect_sh  "$C" "bond/team 状态" "$T" "$C/bond.txt" 'cat /proc/net/bonding/* 2>/dev/null || echo n/a; ip -d link show type bond 2>/dev/null; ip -d link show type team 2>/dev/null'
collect_sh  "$C" "ARP 邻居表" "$T" "$C/neigh.txt" 'ip neigh'
collect_sh  "$C" "DNS 配置" "$T" "$C/resolv.conf" 'cat /etc/resolv.conf'
collect_sh  "$C" "hosts 静态解析" "$T" "$C/hosts" 'cat /etc/hosts'
collect_sh  "$C" "全局代理环境变量" "$T" "$C/proxy-env.txt" 'env | grep -iE "proxy|no_proxy" || echo "无代理环境变量"'
collect_sh  "$C" "yum/dnf 代理" "$T" "$C/yum-proxy.txt" 'grep -R "proxy" /etc/dnf /etc/yum* 2>/dev/null || echo n/a'
collect_sh  "$C" "apt 代理" "$T" "$C/apt-proxy.txt" 'grep -R "Proxy" /etc/apt/apt.conf.d 2>/dev/null || echo n/a'
collect_sh  "$C" "iptables 规则" "$T" "$C/iptables.txt" 'iptables-save 2>/dev/null || echo "无权限或未安装"'
collect_sh  "$C" "nftables 规则" "$T" "$C/nftables.txt" 'nft list ruleset 2>/dev/null || echo "无权限或未安装"'
collect_sh  "$C" "firewalld 配置" "$T" "$C/firewalld.txt" 'firewall-cmd --list-all 2>/dev/null; firewall-cmd --list-all-zones 2>/dev/null || echo n/a'
collect_sh  "$C" "ufw 配置" "$T" "$C/ufw.txt" 'ufw status verbose 2>/dev/null || echo n/a'
collect_sh  "$C" "TCP Wrappers" "$T" "$C/hosts-allow-deny.txt" 'cat /etc/hosts.allow /etc/hosts.deny 2>/dev/null || echo n/a'

# --------------------------------------------- 04 磁盘、存储、挂载
C="04-storage"; T="required"
collect_file "$C" "fstab 挂载表" "$T" "$C/fstab" /etc/fstab
collect_sh  "$C" "当前挂载" "$T" "$C/mounts.txt" 'findmnt 2>/dev/null || mount'
collect_sh  "$C" "磁盘使用率" "$T" "$C/df.txt" 'df -hT; echo; echo "== inode"; df -i'
collect_sh  "$C" "LVM 物理卷" "$T" "$C/pvs.txt" 'pvs 2>/dev/null || echo n/a'
collect_sh  "$C" "LVM 卷组" "$T" "$C/vgs.txt" 'vgs 2>/dev/null || echo n/a'
collect_sh  "$C" "LVM 逻辑卷" "$T" "$C/lvs.txt" 'lvs 2>/dev/null || echo n/a'
collect_file "$C" "LVM 备份元数据" "$T" "$C/lvm-backup" /etc/lvm/backup
collect_sh  "$C" "软 RAID" "$T" "$C/mdadm.txt" 'cat /proc/mdstat; mdadm --detail --scan 2>/dev/null || true'
collect_file "$C" "multipath 配置" "$T" "$C/multipath.conf" /etc/multipath.conf
collect_sh  "$C" "加密卷(LUKS)" "$T" "$C/luks.txt" 'lsblk -o NAME,TYPE,FSTYPE,SIZE,MOUNTPOINT 2>/dev/null; echo; blkid 2>/dev/null | grep -i crypto_LUKS || echo "无 LUKS"'
collect_file "$C" "crypttab" "$T" "$C/crypttab" /etc/crypttab
collect_sh  "$C" "快照与备份任务" "$T" "$C/backup.txt" \
    'crontab -l 2>/dev/null | grep -iE "backup|snapshot|快照|备份" || echo "crontab 内无备份任务"; systemctl list-timers --all 2>/dev/null | grep -iE "backup|snapshot" || true'
collect_file "$C" "备份脚本目录" "$T" "$C/backup-scripts" /opt/backup
collect_sh  "$C" "NFS/SMB 挂载点" "$T" "$C/nfs-smb.txt" 'grep -E "nfs|cifs|smb|fuse" /etc/fstab 2>/dev/null || echo n/a; findmnt -t nfs,nfs4,cifs,fuse 2>/dev/null || true'
collect_sh  "$C" "iSCSI 目标" "$T" "$C/iscsi.txt" 'iscsiadm -m session 2>/dev/null || echo n/a'

# --------------------------------------------- 05 服务、进程、自启动
C="05-services"; T="required"
collect_sh  "$C" "自启服务清单" "$T" "$C/systemctl-enabled.txt" 'systemctl list-unit-files --state=enabled --no-pager --no-legend 2>/dev/null | awk "{print \$1}"'
collect_sh  "$C" "运行中服务" "$T" "$C/systemctl-running.txt" 'systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | awk "{print \$1}"'
collect_sh  "$C" "失败服务" "$T" "$C/systemctl-failed.txt" 'systemctl list-units --state=failed --no-pager 2>/dev/null'
collect_sh  "$C" "监听端口" "$T" "$C/listen-ports.txt" 'ss -lntup 2>/dev/null || netstat -lntup 2>/dev/null || echo n/a'
collect_sh  "$C" "端口矩阵" "$T" "$C/port-matrix.txt" 'ss -lntup 2>/dev/null | awk "NR>1 {print \$5, \$7}" | sort'
collect_dir  "$C" "自定义 systemd 单元" "$T" "$C/systemd-custom" /etc/systemd/system
collect_sh  "$C" "systemd drop-in" "$T" "$C/systemd-dropin.txt" 'find /etc/systemd /usr/lib/systemd /lib/systemd -name "*.service.d" -o -name "*.conf.d" 2>/dev/null | head -200'
collect_sh  "$C" "第三方 Agent 检测" "$T" "$C/agents.txt" \
    'systemctl list-units --type=service --all --no-pager --no-legend 2>/dev/null | grep -iE "agent|monitor|collect|audit|hids|edr|falcon|osquery|node_exporter|filebeat|fluentd|vector|zscaler|sentinel|qualys|nessus" || echo "未检出常见 Agent"'
collect_sh  "$C" "业务进程" "$T" "$C/processes.txt" 'ps -eo pid,ppid,user,stat,lstart,cmd --sort=-%cpu 2>/dev/null | head -100'
collect_sh  "$C" "容器运行时" "$T" "$C/containers.txt" \
    'if command -v docker >/dev/null 2>&1; then docker ps -a --format "{{.Names}}\t{{.Image}}\t{{.Status}}" 2>/dev/null; elif command -v podman >/dev/null 2>&1; then podman ps -a 2>/dev/null; else echo n/a; fi'
collect_sh  "$C" "运行时依赖版本" "$T" "$C/runtime-versions.txt" \
    'for c in java python3 python go node nginx mysql psql redis-cli docker; do command -v $c >/dev/null 2>&1 && { printf "%s: " "$c"; $c --version 2>&1 | head -1; }; done; true'

# --------------------------------------------- 06 计划任务
C="06-cron"; T="required"
collect_sh  "$C" "用户 crontab" "$T" "$C/crontab-user.txt" 'crontab -l 2>/dev/null || echo "当前用户无 crontab"'
collect_dir  "$C" "cron.d" "$T" "$C/cron.d" /etc/cron.d
collect_file "$C" "系统 crontab" "$T" "$C/crontab-system" /etc/crontab
collect_dir  "$C" "cron.hourly" "$T" "$C/cron.hourly" /etc/cron.hourly
collect_dir  "$C" "cron.daily" "$T" "$C/cron.daily" /etc/cron.daily
collect_dir  "$C" "cron.weekly" "$T" "$C/cron.weekly" /etc/cron.weekly
collect_dir  "$C" "cron.monthly" "$T" "$C/cron.monthly" /etc/cron.monthly
collect_dir  "$C" "用户 crontab 目录" "$T" "$C/cron-spool" /var/spool/cron
collect_sh  "$C" "systemd timer" "$T" "$C/systemd-timers.txt" 'systemctl list-timers --all --no-pager 2>/dev/null'
collect_dir  "$C" "自定义 timer 单元" "$T" "$C/systemd-timers-custom" /etc/systemd/system

# --------------------------------------------- 07 日志、审计
C="07-logging"; T="required"
collect_file "$C" "rsyslog 配置" "$T" "$C/rsyslog.conf" /etc/rsyslog.conf
collect_dir  "$C" "rsyslog 规则目录" "$T" "$C/rsyslog.d" /etc/rsyslog.d
collect_file "$C" "syslog-ng 配置" "$T" "$C/syslog-ng.conf" /etc/syslog-ng/syslog-ng.conf
collect_sh  "$C" "日志上报字段(fluentd)" "$T" "$C/fluentd.txt" 'systemctl cat fluentd 2>/dev/null || echo n/a; ls -la /etc/fluent /opt/fluent 2>/dev/null || true'
collect_sh  "$C" "filebeat 配置" "$T" "$C/filebeat.txt" 'systemctl cat filebeat 2>/dev/null; ls -la /etc/filebeat 2>/dev/null || true'
collect_sh  "$C" "winlogbeat(类)配置" "$T" "$C/winlogbeat.txt" 'systemctl cat winlogbeat 2>/dev/null || echo n/a'
collect_file "$C" "journald 配置" "$T" "$C/journald.conf" /etc/systemd/journald.conf
collect_sh  "$C" "journald 占用" "$T" "$C/journal-usage.txt" 'journalctl --disk-usage 2>/dev/null || echo n/a'
collect_dir  "$C" "logrotate 配置" "$T" "$C/logrotate.d" /etc/logrotate.d
collect_file "$C" "auditd 配置" "$T" "$C/auditd.conf" /etc/audit/auditd.conf
collect_dir  "$C" "audit 规则" "$T" "$C/audit-rules.d" /etc/audit/rules.d
collect_sh  "$C" "audit 生效规则" "$T" "$C/audit-rules-live.txt" 'auditctl -l 2>/dev/null || echo "无权限"'
collect_file "$C" "audit 规则文件" "$T" "$C/audit.rules" /etc/audit/audit.rules
collect_sh  "$C" "审计日志采集" "$T" "$C/audit-remote.txt" 'grep -E "log_server|log_format" /etc/audit/auditd.conf 2>/dev/null || echo n/a'
collect_sh  "$C" "登录审计" "$T" "$C/lastlog.txt" 'lastlog 2>/dev/null | head -50; echo; last -n 50 2>/dev/null'

# --------------------------------------------- 08 环境变量与个性化配置
C="08-env"; T="required"
collect_file "$C" "系统环境变量" "$T" "$C/environment" /etc/environment
collect_dir  "$C" "profile.d 脚本" "$T" "$C/profile.d" /etc/profile.d
collect_file "$C" "profile" "$T" "$C/profile" /etc/profile
collect_file "$C" "bashrc" "$T" "$C/bashrc" /etc/bashrc
collect_sh  "$C" "当前环境变量" "$T" "$C/env-current.txt" 'env | sort'
collect_sh  "$C" "PATH 与别名" "$T" "$C/path-alias.txt" 'echo "$PATH"; echo; alias 2>/dev/null || echo "(非交互 shell 无 alias)"'
collect_sh  "$C" "用户自定义环境" "$T" "$C/user-profiles.txt" 'for f in /root/.bashrc /root/.bash_profile /root/.profile /root/.zshrc; do [ -f "$f" ] && { echo "== $f"; cat "$f"; }; done; true'
collect_secret_file "$C" "疑似 AK/SK 环境变量" "$T" "$C/env-secrets.txt" /etc/profile

# --------------------------------------------- 09 证书、密钥、信任链
C="09-certs"; T="required"
collect_sh  "$C" "系统根证书库" "$T" "$C/root-ca.txt" 'ls -la /etc/pki/ca-trust/source/anchors/ 2>/dev/null; ls -la /usr/local/share/ca-certificates/ 2>/dev/null; ls -la /etc/ssl/certs 2>/dev/null | head -50'
collect_dir  "$C" "私有 CA 证书" "$T" "$C/private-ca" /etc/pki/ca-trust/source/anchors
collect_dir  "$C" "私有 CA 证书(usr)" "$T" "$C/private-ca-usr" /usr/local/share/ca-certificates
collect_sh  "$C" "业务 SSL 证书清单" "$T" "$C/ssl-certs.txt" \
    'find /etc/nginx /etc/httpd /etc/pki /opt -maxdepth 4 \( -name "*.pem" -o -name "*.crt" -o -name "*.cer" -o -name "*.p12" \) -not -path "*/ca-trust/*" -printf "%p\n" 2>/dev/null | head -200; true'
collect_sh  "$C" "证书有效期" "$T" "$C/cert-expiry.txt" \
    'for c in $(find /etc/pki/ca-trust/source/anchors /usr/local/share/ca-certificates /etc/nginx /etc/httpd -name "*.pem" -o -name "*.crt" 2>/dev/null | head -50); do printf "%s: " "$c"; openssl x509 -in "$c" -noout -enddate 2>/dev/null || echo "解析失败"; done'
collect_secret_file "$C" "API 密钥/AK-SK 扫描" "$T" "$C/api-keys.txt" /etc/sysconfig
collect_sh  "$C" "本地加密密钥目录" "$T" "$C/encryption-keys.txt" 'ls -la /etc/keystore /etc/encrypt /etc/keys 2>/dev/null || echo n/a'

# --------------------------------------------- 10 基线、安全与包管理
C="10-baseline"; T="required"
collect_sh  "$C" "SELinux 状态" "$T" "$C/selinux.txt" 'getenforce 2>/dev/null; sestatus 2>/dev/null || echo "SELinux 未启用"'
collect_sh  "$C" "SELinux 布尔值" "$T" "$C/selinux-booleans.txt" 'semanage booleans -l 2>/dev/null || getsebool -a 2>/dev/null || echo n/a'
collect_sh  "$C" "SELinux 自定义模块" "$T" "$C/selinux-modules.txt" 'semodule -lfull 2>/dev/null || echo n/a'
collect_sh  "$C" "SELinux 自定义策略" "$T" "$C/selinux-custom.txt" 'semanage export 2>/dev/null || echo n/a'
collect_sh  "$C" "PAM 认证规则" "$T" "$C/pam.txt" 'grep -R -v "^#" /etc/pam.d/ 2>/dev/null | grep -v "^$" | head -100'
collect_dir  "$C" "PAM 认证配置" "$T" "$C/pam.d" /etc/pam.d
collect_sh  "$C" "已安装包清单" "$T" "$C/packages.txt" \
    'if command -v rpm >/dev/null 2>&1; then rpm -qa --qf "%{NAME}-%{VERSION}-%{RELEASE}\n" 2>/dev/null | sort; elif command -v dpkg >/dev/null 2>&1; then dpkg -l 2>/dev/null | awk "\$1 ~ /^(ii|hi)/ {print \$2, \$3}"; else echo n/a; fi'
collect_sh  "$C" "软件源配置" "$T" "$C/repos.txt" \
    'grep -rhE "^(baseurl|deb |name=|gpgcheck|enabled)" /etc/yum.repos.d/ /etc/dnf/ /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | head -100'
collect_sh  "$C" "内核参数(sysctl)" "$T" "$C/sysctl.txt" 'sysctl -a 2>/dev/null | head -400'
collect_dir  "$C" "sysctl.d 调优" "$T" "$C/sysctl.d" /etc/sysctl.d
collect_file "$C" "sysctl.conf" "$T" "$C/sysctl.conf" /etc/sysctl.conf
collect_file "$C" "资源限制 limits.conf" "$T" "$C/limits.conf" /etc/security/limits.conf
collect_dir  "$C" "limits.d 资源限制" "$T" "$C/limits.d" /etc/security/limits.d
collect_sh  "$C" "登录白名单" "$T" "$C/login-whitelist.txt" 'grep -rhE "^[^#].*(AllowUsers|AllowGroups|DenyUsers|AllowGroups)" /etc/ssh/ 2>/dev/null || echo n/a'
collect_sh  "$C" "基线扫描报告" "$T" "$C/baseline-scan.txt" \
    'find /etc /opt /var/lib /usr/local /root -maxdepth 4 \( -iname "*baseline*report*" -o -iname "*基线*报告*" -o -iname "*compliance*.json" \) 2>/dev/null | head -50; true'
collect_sh  "$C" "基线豁免工单" "$T" "$C/baseline-exemption.txt" \
    'grep -rhilE "豁免|exemption|waiver" /etc /opt/ops /var/lib --include="*.txt" --include="*.md" --include="*.json" --include="*.yml" 2>/dev/null | head -50; true'
collect_sh  "$C" "合规策略文件" "$T" "$C/compliance.txt" \
    'find /etc /opt -maxdepth 3 \( -iname "*cis*" -o -iname "*baseline*" -o -iname "*compliance*" \) 2>/dev/null | head -50; true'

# --------------------------------------------- 11 特殊文件与内核模块
C="11-fstab"; T="required"
collect_file "$C" "hosts 文件" "$T" "$C/hosts-file" /etc/hosts
collect_file "$C" "resolv.conf" "$T" "$C/resolv.conf-file" /etc/resolv.conf
collect_file "$C" "host.conf" "$T" "$C/host.conf" /etc/host.conf
collect_file "$C" "nsswitch.conf" "$T" "$C/nsswitch.conf" /etc/nsswitch.conf
collect_file "$C" "modules-load.d" "$T" "$C/modules-load.d" /etc/modules-load.d
collect_file "$C" "modprobe.d" "$T" "$C/modprobe.d" /etc/modprobe.d
collect_sh  "$C" "已加载内核模块" "$T" "$C/lsmod.txt" 'lsmod 2>/dev/null'
collect_sh  "$C" "可加载模块" "$T" "$C/modprobe-list.txt" 'modprobe --show-depends --set-only $(cut -d" " -f1 /proc/modules 2>/dev/null) 2>/dev/null | head -50; echo n/a'
collect_sh  "$C" "SELinux 端口标签" "$T" "$C/semanage-ports.txt" 'semanage port -l 2>/dev/null || echo n/a'
collect_file "$C" "issue/motd" "$T" "$C/issue" /etc/issue
collect_file "$C" "发行版支持期限" "$T" "$C/eos" /etc/redhat-release

# ---------------------------------------------------------------- 收尾
log "采集完成，生成清单与校验"

{
    printf '# 采集元信息\n\n'
    printf '| 项 | 值 |\n|---|---|\n'
    printf '| 主机 | %s |\n' "$HOST"
    printf '| 时间 | %s |\n' "$(date -Is)"
    printf '| 采集器版本 | %s |\n' "$VERSION"
    printf '| 是否 root | %s |\n' "$([ "$IS_ROOT" = "1" ] && echo 是 || echo 否)"
    printf '| 含敏感项 | %s |\n' "$([ "$INCLUDE_SECRETS" = "1" ] && echo "是" || echo "否（已脱敏）")"
    printf '| 采集项总数 | %s |\n' "$(wc -l < "$MANIFEST")"
    printf '\n> 本归档为变更前置配置备份，变更后请按 RESTORE-CHECKLIST.md 逐项核对恢复。\n'
} > "$STAGE/00-META.md"

# 恢复清单：required / check 分组
{
    echo "# 变更后恢复核对清单"
    echo
    echo "由 collect-linux.sh v$VERSION 自动生成，采集时间 $(date -Is)，主机 $HOST。"
    echo
    echo "## A. 必须恢复配置清单"
    echo
    echo "| 分类 | 项目 | 来源 | 归档内路径 | 状态 |"
    echo "|---|---|---|---|---|"
    awk -F'\t' '$7=="required" {gsub(/\|/,"\\|",$3); printf "| %s | %s | `%s` | `%s` | %s |\n", $1, $2, $3, $4, $5}' "$MANIFEST"
    echo
    echo "## B. 仅备查清单"
    echo
    echo "| 分类 | 项目 | 来源 | 归档内路径 | 状态 |"
    echo "|---|---|---|---|---|"
    awk -F'\t' '$7=="check" {gsub(/\|/,"\\|",$3); printf "| %s | %s | `%s` | `%s` | %s |\n", $1, $2, $3, $4, $5}' "$MANIFEST"
    echo
    echo "## C. 采集异常项"
    echo
    awk -F'\t' '$5!="ok" {printf "- [%s] %s / %s — `%s` (%s)\n", $5, $1, $2, $3, $4}' "$MANIFEST"
    [ -s "$STAGE/ERRORS.txt" ] && { echo; echo "### 错误详情"; echo; echo '```'; cat "$STAGE/ERRORS.txt"; echo '```'; }
    echo
    echo "## D. 采集耗时 TOP10（评估变更窗口内的采集成本）"
    echo
    echo "| 分类 | 项目 | 耗时(毫秒) | 状态 |"
    echo "|---|---|---|---|"
    sort -t"$(printf '\t')" -k8 -nr "$MANIFEST" | head -10 | \
        awk -F'\t' '{printf "| %s | %s | %s | %s |\n", $1, $2, $8, $5}'
} > "$STAGE/01-RESTORE-CHECKLIST.md"

# 统计（耗时以毫秒记录）
TOTAL=$(wc -l < "$MANIFEST")
FAILED=$(awk -F'\t' '$5!="ok"' "$MANIFEST" | wc -l)
ELAPSED_MS=$(awk -F'\t' '{s+=$8} END{print s+0}' "$MANIFEST")
SUMMARY=$(printf '{"host":"%s","version":"%s","time":"%s","total":%s,"failed":%s,"elapsed_ms":%s,"include_secrets":%s}' \
    "$HOST" "$VERSION" "$(date -Is)" "$TOTAL" "$FAILED" "$ELAPSED_MS" "$INCLUDE_SECRETS")
printf '%s\n' "$SUMMARY" > "$STAGE/02-SUMMARY.json"

cd "$STAGE" || die "无法进入暂存目录"
find . -type f ! -name "CHECKSUMS.sha256" -print0 | sort -z | xargs -0 sha256sum > CHECKSUMS.sha256 2>/dev/null

ARCHIVE="$OUTPUT_DIR/${BASEDIR}.tar.gz"
rm -f "$ARCHIVE"
tar -czf "$ARCHIVE" . || die "打包失败"
[ -f "$ARCHIVE" ] || die "打包失败"
sha256sum "$ARCHIVE" > "$ARCHIVE.sha256"

# 在输出目录额外留一份摘要文件，供 Ansible/Semaphore 直接读取。
# 不依赖解析 stdout —— stdout 可能混入 SSH 告警等噪声。
printf '%s\n' "$SUMMARY" > "${OUTPUT_DIR}/${BASEDIR}.summary.json"

log "归档: $OUTPUT_DIR/${BASEDIR}.tar.gz"
log "校验: $OUTPUT_DIR/${BASEDIR}.tar.gz.sha256"
log "采集项: $TOTAL  异常: $FAILED"
echo "$SUMMARY"

[ "$FAILED" -gt 0 ] && exit 4
exit 0
