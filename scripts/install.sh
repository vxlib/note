#!/usr/bin/env bash
#
# install.sh — ops-collect 一键安装器 (Linux / macOS)
#
# 用法:
#   curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash
#   curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash -s -- --prefix /opt/ops
#   curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash -s -- --uninstall
#
# 环境变量:
#   OPS_COLLECT_REPO    仓库地址（默认 vxlib/note）
#   OPS_COLLECT_BRANCH  分支或 tag（默认 main）
#   OPS_COLLECT_PREFIX  安装前缀（默认 /usr/local；有 root 用它，无 root 用 ~/.local）
#   OPS_COLLECT_VERSION 安装版本
#   OPS_COLLECT_UNINSTALL 设为 1 则执行卸载
#   OPS_COLLECT_FORCE    设为 1 则覆盖已有安装
#
# 安装内容:
#   <prefix>/bin/ops-collect          采集脚本（可执行）
#   <prefix>/lib/ops-collect/         版本化目录（便于回滚与多版本共存）
#   <prefix>/var/version              当前版本号
#
set -euo pipefail

REPO="${OPS_COLLECT_REPO:-vxlib/note}"
BRANCH="${OPS_COLLECT_BRANCH:-main}"
RAW_BASE="https://raw.githubusercontent.com/${REPO}/${BRANCH}/scripts"

VERSION="${OPS_COLLECT_VERSION:-1.0.0}"
PREFIX="${OPS_COLLECT_PREFIX:-}"
ACTION="install"
UNINSTALL=0
FORCE=0

if [ "${OPS_COLLECT_UNINSTALL:-0}" = "1" ]; then UNINSTALL=1; fi
if [ "${OPS_COLLECT_FORCE:-0}" = "1" ]; then FORCE=1; fi

usage() {
    cat <<'EOF'
ops-collect 安装器 (Linux / macOS)

用法:
  curl -fsSL https://raw.githubusercontent.com/vxlib/note/main/scripts/install.sh | bash
  curl -fsSL .../install.sh | bash -s -- [选项]

选项:
  -p, --prefix DIR   安装前缀（默认: 有 root 用 /usr/local，否则 ~/.local）
      --from FILE    从本地文件安装（离线/内网环境，不联网下载）
      --uninstall    卸载已安装的采集脚本
      --version VER  安装指定版本（默认 1.0.0）
      --force        覆盖已存在的安装
  -h, --help         显示本帮助
EOF
}

FROM_FILE=""
while [ $# -gt 0 ]; do
    case "$1" in
        -p|--prefix)   PREFIX="${2:?--prefix 需要参数}"; shift 2 ;;
        --from)        FROM_FILE="${2:?--from 需要参数}"; shift 2 ;;
        --uninstall)   UNINSTALL=1; shift ;;
        --version)     VERSION="${2:?--version 需要参数}"; shift 2 ;;
        --force)       FORCE=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "未知参数: $1" >&2; usage >&2; exit 2 ;;
    esac
done

log()  { printf '[install] %s\n' "$*" >&2; }
die()  { printf '[install] 错误: %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------- 定位默认前缀
if [ -z "$PREFIX" ]; then
    if [ "$(id -u)" = "0" ]; then
        PREFIX="/usr/local"
    else
        PREFIX="$HOME/.local"
        log "非 root 运行，安装到用户目录 $PREFIX（需要时用 sudo 重跑可装到系统目录）"
    fi
fi

BIN_DIR="$PREFIX/bin"
LIB_DIR="$PREFIX/lib/ops-collect"
CMD="$BIN_DIR/ops-collect"

# ------------------------------------------------- 卸载
if [ "$UNINSTALL" = "1" ]; then
    log "卸载 ops-collect ($PREFIX)"
    rm -f "$CMD"
    rm -rf "$LIB_DIR"
    rm -f "$PREFIX/var/version"
    log "已卸载"
    exit 0
fi

# ------------------------------------------------- 安装
have curl || die "需要 curl，请先安装：yum install -y curl / apt-get install -y curl"

mkdir -p "$BIN_DIR" "$LIB_DIR" "$PREFIX/var" || die "无法创建目录 $BIN_DIR"

if [ -e "$CMD" ] && [ "$FORCE" != "1" ]; then
    log "检测到已安装: $CMD"
    log "如需覆盖请加 --force，或先执行 --uninstall"
    "$CMD" --version 2>/dev/null || true
    exit 0
fi

TMP=""
URL="${RAW_BASE}/collect-linux.sh"
if [ -n "$FROM_FILE" ]; then
    [ -f "$FROM_FILE" ] || die "本地文件不存在: $FROM_FILE"
    SRC="$FROM_FILE"
    log "使用本地文件: $SRC"
else
    have curl || die "需要 curl，请先安装：yum install -y curl / apt-get install -y curl"

    TMP="$(mktemp -d)" || die "无法创建临时目录"
    cleanup_tmp() {
        [ -d "$TMP" ] || return 0
        rm -f "$TMP"/collect-linux.sh 2>/dev/null || true
        rmdir "$TMP" 2>/dev/null || true
    }
    trap cleanup_tmp EXIT

    URL="${RAW_BASE}/collect-linux.sh"
    log "下载: $URL"
    if ! curl -fsSL --retry 3 --retry-delay 2 "$URL" -o "$TMP/collect-linux.sh"; then
        die "下载失败: $URL
请检查网络；内网/离线环境请用 --from <本地文件> 安装"
    fi
    [ -s "$TMP/collect-linux.sh" ] || die "下载内容为空"
    SRC="$TMP/collect-linux.sh"
fi

# 落盘并赋权
cp "$SRC" "$LIB_DIR/collect-linux.sh"
chmod 0755 "$LIB_DIR/collect-linux.sh"

# 生成入口脚本（软链在部分容器/只读文件系统下不可用，改为包装脚本更稳）
cat > "$CMD" <<EOF
#!/usr/bin/env bash
# ops-collect 入口 — 由 install.sh 生成（版本 $VERSION）
exec "$LIB_DIR/collect-linux.sh" "\$@"
EOF
chmod 0755 "$CMD"

echo "$VERSION" > "$PREFIX/var/version"

log "安装完成"
log "  版本   : $VERSION"
log "  脚本   : $CMD"
log "  来源   : $URL"
echo
echo "用法:"
echo "  sudo $CMD --output /var/tmp/ops-collect --label CHG-2026-1101"
echo "  sudo $CMD --include-secrets      # 含私钥等敏感项（谨慎使用）"
echo "  $CMD --list                      # 查看采集项清单"
echo
echo "接入 Semaphore：见 docs/semaphore.md"
