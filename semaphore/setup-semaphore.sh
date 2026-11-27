#!/usr/bin/env bash
#
# setup-semaphore.sh — 在 Semaphore UI 上自动创建 ops-collect 所需的项目配置
#
# 创建内容：
#   1. 项目（Project）
#   2. 仓库（Repository）—— 指向本 GitHub 仓库
#   3. 清单（Inventory）—— 指向仓库中的 ansible/inventory.example
#   4. 任务模板（Task Template）—— Ansible 类型，运行 ansible/site.yml
#
# 用法：
#   export SEMAPHORE_URL=https://semaphore.example.com
#   export SEMAPHORE_TOKEN=<API Token>
#   ./setup-semaphore.sh
#
# 环境变量：
#   SEMAPHORE_URL      必填，Semaphore 地址
#   SEMAPHORE_TOKEN    必填，API Token（Semaphore UI → 用户设置 → API Token）
#   SEMAPHORE_PROJECT  项目名（默认 ops-collect）
#   SEMAPHORE_REPO     仓库地址（默认 https://github.com/vxlib/note.git）
#   SEMAPHORE_BRANCH   分支（默认 main）
#   SEMAPHORE_INVENTORY 清单文件路径（默认 ansible/inventory.example）
#   SEMAPHORE_PLAYBOOK playbook 路径（默认 ansible/site.yml）
#
set -euo pipefail

URL="${SEMAPHORE_URL:-}"
TOKEN="${SEMAPHORE_TOKEN:-}"
PROJECT_NAME="${SEMAPHORE_PROJECT:-ops-collect}"
REPO_URL="${SEMAPHORE_REPO:-https://github.com/vxlib/note.git}"
BRANCH="${SEMAPHORE_BRANCH:-main}"
INVENTORY_PATH="${SEMAPHORE_INVENTORY:-ansible/inventory.example}"
PLAYBOOK="${SEMAPHORE_PLAYBOOK:-ansible/site.yml}"

[ -n "$URL" ]  || { echo "错误: 请设置 SEMAPHORE_URL" >&2; exit 2; }
[ -n "$TOKEN" ] || { echo "错误: 请设置 SEMAPHORE_TOKEN" >&2; exit 2; }

URL="${URL%/}"
API="$URL/api"

log() { printf '[setup] %s\n' "$*" >&2; }

DRY_RUN=0
if [ "${1:-}" = "--dry-run" ]; then
    DRY_RUN=1
    log "DRY-RUN 模式：只打印将要提交的 API 载荷，不实际调用 Semaphore"
fi

# 调用 Semaphore API
api() { # method path [json_body]
    local method="$1" path="$2" body="${3:-}"
    if [ "$DRY_RUN" = "1" ]; then
        # 必须输出到 stderr：api 的返回值走 stdout 并被 $(...) 捕获，
        # 载荷若也走 stdout 会被一起吞掉看不到。
        if [ -n "$body" ]; then
            printf '>>> %s %s\n%s\n\n' "$method" "$path" "$body" >&2
        else
            printf '>>> %s %s\n\n' "$method" "$path" >&2
        fi
        printf '{"id":0}'
        return 0
    fi
    if [ -n "$body" ]; then
        curl -fsS -X "$method" "$API$path" \
            -H "Authorization: Bearer $TOKEN" \
            -H "Content-Type: application/json" \
            -H "Accept: application/json" \
            -d "$body"
    else
        curl -fsS -X "$method" "$API$path" \
            -H "Authorization: Bearer $TOKEN" \
            -H "Accept: application/json"
    fi
}

# 从 JSON 中取 id（避免依赖 jq）
json_id() { # json
    if [ "$DRY_RUN" = "1" ]; then echo "0"; return 0; fi
    printf '%s' "$1" | sed -n 's/.*"id"[[:space:]]*:[[:space:]]*\([0-9]\+\).*/\1/p' | head -1
}

log "检查 Semaphore 连接: $URL"
if [ "$DRY_RUN" != "1" ]; then
    if ! api GET "/info" >/dev/null 2>&1; then
        echo "错误: 无法连接 Semaphore 或 Token 无效 ($API/info)" >&2
        exit 1
    fi
fi

# ---------------------------------------------------------- 1. 项目
log "查找或创建项目: $PROJECT_NAME"
PROJECT_ID=""
if [ "$DRY_RUN" != "1" ]; then
    EXISTING=$(api GET "/projects" 2>/dev/null | tr '{' '\n' | grep -o "\"name\"[[:space:]]*:[[:space:]]*\"$PROJECT_NAME\"" || true)
    if [ -n "$EXISTING" ]; then
        PROJECT_ID=$(api GET "/projects" | tr '}' '\n' | grep -B20 "\"name\":\"$PROJECT_NAME\"" | grep -o '"id":[0-9]*' | tail -1 | cut -d: -f2 || true)
    fi
fi
if [ -z "$PROJECT_ID" ]; then
    PROJECT_ID=$(api POST "/projects" "{\"name\":\"$PROJECT_NAME\",\"description\":\"操作系统变更前置配置采集\",\"alert\":false,\"max_parallel_tasks\":10}" | json_id)
    [ -n "$PROJECT_ID" ] || { echo "错误: 创建项目失败" >&2; exit 1; }
    log "  已创建项目 id=$PROJECT_ID"
else
    log "  已存在项目 id=$PROJECT_ID"
fi

# ---------------------------------------------------------- 2. 仓库
log "创建仓库: $REPO_URL"
REPO_BODY=$(printf '{"name":"note","git_url":"%s","git_branch":"%s","ssh_key_id":null,"project_id":%s}' \
    "$REPO_URL" "$BRANCH" "$PROJECT_ID")
REPO_ID=$(api POST "/project/$PROJECT_ID/repositories" "$REPO_BODY" | json_id)
[ -n "$REPO_ID" ] || { echo "错误: 创建仓库失败" >&2; exit 1; }
log "  仓库 id=$REPO_ID"

# ---------------------------------------------------------- 3. 清单
log "创建清单(File): $INVENTORY_PATH"
INV_BODY=$(printf '{"name":"ops-collect-inventory","type":"file","inventory":"%s","project_id":%s,"description":"变更前置采集目标清单"}' \
    "$INVENTORY_PATH" "$PROJECT_ID")
INV_ID=$(api POST "/project/$PROJECT_ID/inventory" "$INV_BODY" | json_id)
[ -n "$INV_ID" ] || { echo "错误: 创建清单失败" >&2; exit 1; }
log "  清单 id=$INV_ID"

# ---------------------------------------------------------- 4. 任务模板
log "创建任务模板(Ansible): $PLAYBOOK"
# arguments 需要的是 JSON 字符串 "[\"--forks\",\"20\"]"，
# 即 JSON 内含转义双引号。heredoc 不做反斜杠转义处理，原样输出，
# 因此这里写 \\" 最终得到 \"；写成 \" 会得到裸 " 而破坏 JSON。
TPL_ARGS='[\"--forks\",\"20\"]'
TPL_BODY=$(cat <<JSON
{
  "project_id": $PROJECT_ID,
  "inventory_id": $INV_ID,
  "repository_id": $REPO_ID,
  "environment_id": null,
  "view_id": null,
  "name": "变更前置配置采集",
  "app": "ansible",
  "playbook": "$PLAYBOOK",
  "arguments": "$TPL_ARGS",
  "description": "采集变更前配置，产出归档包与恢复核对清单",
  "allow_override_args_in_task": true,
  "allow_override_limit": true,
  "allow_override_inventory": true,
  "allow_override_tags": true,
  "allow_override_skip_tags": true,
  "suppress_success_alerts": false,
  "survey_vars": [
    {
      "name": "opscollect_label",
      "title": "变更单号/标签",
      "description": "用于归档文件名，建议填变更单号",
      "type": "",
      "required": false
    }
  ],
  "task_params": {
    "allow_override_limit": true,
    "allow_override_inventory": true,
    "allow_override_tags": true,
    "allow_override_skip_tags": true,
    "limit": [],
    "tags": [],
    "skip_tags": []
  }
}
JSON
)

TPL_ID=$(api POST "/project/$PROJECT_ID/templates" "$TPL_BODY" | json_id)
[ -n "$TPL_ID" ] || { echo "错误: 创建任务模板失败" >&2; exit 1; }
log "  模板 id=$TPL_ID"

cat <<EOF

完成。已在 Semaphore 上创建:
  项目     : $PROJECT_NAME (id=$PROJECT_ID)
  仓库     : $REPO_URL @ $BRANCH (id=$REPO_ID)
  清单     : $INVENTORY_PATH (id=$INV_ID)
  任务模板 : 变更前置配置采集 (id=$TPL_ID)

接下来在 Semaphore UI 中:
  1. 编辑清单 $INVENTORY_PATH，填入真实主机
  2. 在 Key Store 中添加目标主机的 SSH 密钥/密码，并在清单中用 ansible_user 引用
  3. 创建 Variable Group，设置:
       opscollect_label        = 变更单号
       opscollect_fetch_dir    = runner 上可写的绝对路径（如 /opt/ops-collect/artifacts）
  4. 把该 Variable Group 关联到任务模板
  5. 先用 --limit 单机试跑，确认无误后再全量

触发方式（API）:
  curl -X POST "$API/project/$PROJECT_ID/tasks" \\
    -H "Authorization: Bearer $TOKEN" \\
    -H "Content-Type: application/json" \\
    -d '{"template_id": $TPL_ID, "message": "变更前采集"}'

详细说明见 docs/semaphore.md
EOF
