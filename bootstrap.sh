#!/usr/bin/env bash
# =============================================================================
#   bootstrap.sh — Linux / SteamOS 部署脚本（dsh-portable linux 分支）
#
#   对应 Windows 的 bootstrap.ps1。做四件事：
#     1. 前置检查（node 24 / pnpm / git）
#     2. 在仓库根目录安装 DSH 引擎依赖
#     3. 把 profile/ 的配方文件部署到 ~/.dsh/profiles/web
#     4. 在 profile 目录执行 pnpm install（版本由 pnpm-lock.yaml 锁定）
#     5. 跑一次 preflight.sh 重打内核补丁
#
#   用法：
#     ./bootstrap.sh                      # 完整部署
#     ./bootstrap.sh --skip-skills        # 不复制 skills
#     ./bootstrap.sh --dry-run            # 只打印将要做什么
#     ./bootstrap.sh --profile web-align  # 部署到独立 profile（不影响已有 web）
# =============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROFILE_SOURCE="$REPO_ROOT/profile"
PROFILE_NAME="web"
SKILLS_SOURCE="$REPO_ROOT/skills"
SKILLS_TARGET="${HOME}/.dsh/skills"

SKIP_SKILLS=0
DRY_RUN=0
# 先解析参数（PROFILE_TARGET 依赖 PROFILE_NAME，所以在循环后再拼）
i=0
argv=("$@")
while [ $i -lt ${#argv[@]} ]; do
  arg="${argv[$i]}"
  case "$arg" in
    --skip-skills) SKIP_SKILLS=1 ;;
    --dry-run)     DRY_RUN=1 ;;
    --profile)
      i=$((i + 1))
      if [ $i -ge ${#argv[@]} ]; then echo "--profile 需要一个名字" >&2; exit 2; fi
      PROFILE_NAME="${argv[$i]}"
      ;;
    --profile=*)   PROFILE_NAME="${arg#--profile=}" ;;
    -h|--help)     sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "未知参数: $arg" >&2; exit 2 ;;
  esac
  i=$((i + 1))
done

if [ -z "$PROFILE_NAME" ]; then echo "--profile 名字不能为空" >&2; exit 2; fi
PROFILE_TARGET="${HOME}/.dsh/profiles/${PROFILE_NAME}"

step() { printf '\n\033[36m[bootstrap] %s\033[0m\n' "$1"; }
ok()   { printf '  \033[32m%s\033[0m\n' "$1"; }
warn() { printf '  \033[33m%s\033[0m\n' "$1"; }
die()  { printf '  \033[31m%s\033[0m\n' "$1" >&2; exit 1; }

run() {
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '  [dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

# ------------------------------------------------------------ 0) 前置检查 ---
step '检查前置工具（node / pnpm / git）'
for tool in node pnpm git; do
  command -v "$tool" >/dev/null 2>&1 || die "缺少 $tool，请先安装并加入 PATH。"
done

NODE_VERSION="$(node --version)"
# DSH 要求 node 24.22.3+ 或 26.13.1+；这里只做粗检，具体版本由引擎自己把关。
case "$NODE_VERSION" in
  v24.*|v26.*) ok "node $NODE_VERSION" ;;
  *) warn "检测到 node $NODE_VERSION；DSH 要求 v24.22.3+ 或 v26.13.1+，原生模块按该 ABI 编译，版本不符可能崩溃。" ;;
esac
ok "pnpm $(pnpm --version 2>/dev/null || echo '?')"
ok "git $(git --version | awk '{print $3}')"

# --------------------------------------------------------- 1) 引擎依赖安装 ---
step "在 $REPO_ROOT 安装 DSH 引擎依赖"
cd "$REPO_ROOT"
run pnpm install --frozen-lockfile
if [ "$DRY_RUN" -eq 0 ] && [ ! -x "$REPO_ROOT/node_modules/.bin/dsh" ]; then
  die '引擎依赖安装后未找到 node_modules/.bin/dsh'
fi

# ------------------------------------------------------------- 2) 部署 profile ---
step "部署 profile 到 $PROFILE_TARGET"
run mkdir -p "$(dirname "$PROFILE_TARGET")"
run mkdir -p "$PROFILE_TARGET"
# 只覆盖配方文件，不动 node_modules / 会话 / 用户数据
# compatibility.json 必须一起部署：0.3.0 起内核有声明式兼容闸门（读插件 engines.dsh），
# 缺这个文件时 cot-anchor / derive-watcher / step-governor 等 7 个插件会被整包跳过。
for name in package.json pnpm-lock.yaml pnpm-workspace.yaml .npmrc cordis.patch.yml cordis.yml compatibility.json; do
  src="$PROFILE_SOURCE/$name"
  [ -f "$src" ] || continue
  run cp -f "$src" "$PROFILE_TARGET/$name"
done
ok 'profile 配置已同步（node_modules 与会话数据保持原样）'

# 账号占位符提示：cordis.patch.yml 里的 <ACCOUNT_ID_CN> 等是脱敏占位符，
# 需回填真实账号才能命中私聊/群聊路由。bootstrap 不猜值，只提示。
if [ "$DRY_RUN" -eq 0 ] && grep -q '<ACCOUNT_ID_' "$PROFILE_TARGET/cordis.patch.yml" 2>/dev/null; then
  warn 'cordis.patch.yml 中仍有 <ACCOUNT_ID_*> 占位符，请替换为真实账号 ID。'
fi

# ----------------------------------------------------------------- 3) skills ---
if [ "$SKIP_SKILLS" -eq 0 ] && [ -d "$SKILLS_SOURCE" ]; then
  step "复制 skills 到 $SKILLS_TARGET"
  run mkdir -p "$SKILLS_TARGET"
  run cp -R "$SKILLS_SOURCE/." "$SKILLS_TARGET/"
  ok 'skills 已复制'
fi

# ------------------------------------------------------- 4) profile 插件安装 ---
step '安装 profile 插件（版本由 pnpm-lock.yaml 锁定）'
if [ "$DRY_RUN" -eq 1 ]; then
  # dry-run 下 PROFILE_TARGET 并未真的创建，不能 cd 进去，否则 set -e 直接退出
  printf '  [dry-run] (cd %s && pnpm install)\n' "$PROFILE_TARGET"
else
  cd "$PROFILE_TARGET"
  run pnpm install
fi
ok 'profile 插件安装完成'

# ------------------------------------------------------------- 5) preflight ---
if [ -x "$REPO_ROOT/preflight.sh" ]; then
  step '执行启动前自检（preflight.sh）'
  if [ "$DRY_RUN" -eq 1 ]; then
    printf '  [dry-run] %s --profile %s\n' "$REPO_ROOT/preflight.sh" "$PROFILE_NAME"
  else
    # 必须把 profile 传下去：默认值指向 profiles/web，用 --profile 部署到别处时
    # 不传就会去检查一个空目录，报「profile 不存在」并把插件补丁打到错的地方。
    DSH_PROFILE_ROOT="$PROFILE_TARGET" DSH_PROFILE_NAME="$PROFILE_NAME" \
      "$REPO_ROOT/preflight.sh" --profile "$PROFILE_NAME" || warn 'preflight 有失败项，请查看上面的输出。'
  fi
fi

printf '\n\033[32m[bootstrap] 完成。启动方式：\033[0m\n'
printf '  cd %s && ./node_modules/.bin/dsh --profile %s\n' "$REPO_ROOT" "$PROFILE_NAME"
