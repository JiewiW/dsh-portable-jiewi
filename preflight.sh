#!/usr/bin/env bash
# =============================================================================
#   preflight.sh — Linux / SteamOS 启动前自检（dsh-portable linux 分支）
#
#   对应 Windows 的 DSH.ps1 preflight $checks 数组。设计原则：
#   Windows 分支里那批 DSH-fix-*.ps1 大多只是「改 lib/*.js 文本 + 调 node 工具」，
#   跨平台逻辑完全一样，只是用 PowerShell 写的。这里不逐个翻译成 bash，
#   而是直接用 bash 做同一批文本补丁 —— 锚点与 Windows 分支保持一致。
#
#   Windows 专属、Linux 不需要的（不在此脚本中）：
#     · DSH-fix-plugin-script-encoding.ps1   —— 修 .ps1 的 UTF-8 BOM（Linux 无 .ps1）
#     · DSH-fix-profile-node-modules.ps1     —— 修 Windows 硬链接断链
#     · DSH-fix-profile-shadowed-deps.ps1    —— 建 junction（Linux 用符号链接）
#     · DSH-fix-profile-local-plugin-junctions.ps1 —— junction
#     · DSH-fix-session-encoding-strays.ps1  —— GBK 乱码残留（Linux 无 GBK 问题）
#
#   已退役（2026-12-07，与 Windows 分支同步）：
#     · liangshen / session-kit-route-guard —— 插件已移除 / 上游已修
#     · derive-watcher 补丁2 terminal-shell-gitbash-path —— 已 UPSTREAM-FIXED，
#       且 shell 路径在 linux 分支的 cordis.patch.yml 里直接写 /bin/bash
#
#   用法：
#     ./preflight.sh            # 应用全部补丁（幂等）
#     ./preflight.sh --status   # 只读体检，不写盘
# =============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DSH_ROOT="${DSH_ROOT:-$REPO_ROOT}"
DSH_HOME="${DSH_HOME:-$HOME/.dsh}"
PROFILE_ROOT="${DSH_PROFILE_ROOT:-$DSH_HOME/profiles/web}"

STATUS_ONLY=0
[ "${1:-}" = "--status" ] && STATUS_ONLY=1

FAILED=0
fixed=() skipped=()

say()  { printf '%s\n' "$1"; }
ok()   { printf '  \033[32m%s\033[0m\n' "$1"; }
warn() { printf '  \033[33m%s\033[0m\n' "$1"; }
bad()  { printf '  \033[31m%s\033[0m\n' "$1"; FAILED=$((FAILED+1)); }
skip() { printf '  \033[90m[skip] %s\033[0m\n' "$1"; skipped+=("$1"); }

# 幂等文本补丁：$1=文件 $2=marker $3=查找 $4=替换 $5=说明
patch_text() {
  local file="$1" marker="$2" find="$3" repl="$4" label="$5"
  if [ ! -f "$file" ]; then bad "$label: 目标不存在 $file"; return; fi
  if grep -qF -- "$marker" "$file" 2>/dev/null; then skip "$label（已打）"; return; fi
  if ! grep -qF -- "$find" "$file" 2>/dev/null; then
    bad "$label: 锚点未命中（上游可能已变更）"
    return
  fi
  if [ "$STATUS_ONLY" -eq 1 ]; then warn "$label: 待打（--status 未写盘）"; return; fi
  local tmp="$file.dshpatch.tmp"
  # 用 awk 做字面量替换，避免 sed 的元字符问题
  FIND="$find" REPL="$repl" awk '
    BEGIN { f=ENVIRON["FIND"]; r=ENVIRON["REPL"]; done=0 }
    !done && index($0, f) { i=index($0,f); $0=substr($0,1,i-1) r substr($0,i+length(f)); done=1 }
    { print }
  ' "$file" > "$tmp" && mv "$tmp" "$file"
  ok "$label: APPLIED"
  fixed+=("$label")
}

find_in_pnpm() {
  # $1=包名前缀（如 @deepseek-ai+dsh-agent-loop）→ 打印最新一份 lib/index.js
  local pat="$1" base
  for base in "$DSH_ROOT/node_modules/.pnpm" "$PROFILE_ROOT/node_modules/.pnpm"; do
    [ -d "$base" ] || continue
    local hit
    hit="$(ls -dt "$base/$pat"* 2>/dev/null | head -1)"
    [ -n "$hit" ] && { printf '%s\n' "$hit"; return 0; }
  done
  return 1
}

say ''
say '==================== DSH preflight (linux) ===================='

# ---------------------------------------------------------------- 1) 环境 ---
say ''
say '[1] 环境检查'
command -v node >/dev/null 2>&1 && ok "node $(node --version)" || bad 'node 不在 PATH'
command -v pnpm >/dev/null 2>&1 && ok "pnpm $(pnpm --version)" || warn 'pnpm 不在 PATH（仅部署时需要）'
[ -d "$PROFILE_ROOT" ] && ok "profile: $PROFILE_ROOT" || bad "profile 不存在: $PROFILE_ROOT"

# ------------------------------------------------------ 2) session-kit memory ---
# Windows 侧靠 DSH_SESSION_KIT_MEMORY_TOOLS=0 让插件自己跳过；脚本再把引导段停掉。
# pnpm install 会整包覆盖并抹掉补丁，故每次启动重打。
say ''
say '[2] session-kit memory 工具停用（避免与 auto-memory 冲突）'
MEM_JS="$PROFILE_ROOT/node_modules/dsh-session-kit/lib/memory.js"
MEM_MARKER='DSH-PATCH:session-kit-memory-off'
if [ -f "$MEM_JS" ]; then
  if grep -qF -- "$MEM_MARKER" "$MEM_JS" 2>/dev/null; then
    ok 'memory 补丁已在位'
  elif [ "$STATUS_ONLY" -eq 1 ]; then
    warn 'memory 补丁缺失（--status 未写盘）'
  else
    # 与 Windows 脚本同一处改动：让 registerMemoryTools 的 effect 不注册
    if grep -qF 'ctx.effect(() => registerMemoryTools(ctx, store, tools)' "$MEM_JS" 2>/dev/null; then
      tmp="$MEM_JS.dshpatch.tmp"
      awk '
        BEGIN { done=0 }
        !done && index($0, "ctx.effect(() => registerMemoryTools(ctx, store, tools)") {
          print "  // " $0 "  // DSH-PATCH:session-kit-memory-off"
          done=1; next
        }
        { print }
      ' "$MEM_JS" > "$tmp" && mv "$tmp" "$MEM_JS"
      ok 'memory 工具注册已停用: APPLIED'
      fixed+=('session-kit-memory')
    else
      bad 'session-kit-memory: 锚点未命中'
    fi
  fi
else
  skip 'session-kit 未安装'
fi

# --------------------------------------------------------- 3) 内核补丁（node 工具） ---
say ''
say '[3] 内核补丁（tools/patch-*.mjs，Linux 直接可跑）'
run_patch() {
  local tool="$1" label="$2"; shift 2
  local p="$DSH_ROOT/tools/$tool"
  if [ ! -f "$p" ]; then skip "$label（工具缺失 $tool）"; return; fi
  if [ "$STATUS_ONLY" -eq 1 ]; then skip "$label（--status 不执行）"; return; fi
  if node "$p" "$@" >/dev/null 2>&1; then ok "$label"
  else warn "$label: 非零退出（可能无锚点，属正常）"; fi
}
run_patch patch-agent-loop.mjs                 'kernel P6 blocked-reason + compaction breaker' apply --yes
run_patch patch-softcut-port-022.mjs           'softcut port 022' apply --yes

# ------------------------------------------------------ 4) governor banner stdout ---
say ''
say '[4] governor 启动横幅改走 stdout'
GOV_JS="$PROFILE_ROOT/node_modules/dsh-step-governor/lib/index.js"
if [ -f "$GOV_JS" ]; then
  patch_text "$GOV_JS" \
    'DSH-PATCH:governor-banner-stdout' \
    'try { console.warn(`[${PLUGIN_ID}] ${JSON.stringify(payload)}`); } catch { /* ignore */ }' \
    'try { console.log(`[${PLUGIN_ID}] ${JSON.stringify(payload)}`); } catch { /* ignore */ } // DSH-PATCH:governor-banner-stdout' \
    'governor-banner-stdout'
else
  skip 'dsh-step-governor 未安装'
fi

# ------------------------------------------------------------ 5) 内核 .kind 守卫 ---
say ''
say '[5] 内核 .kind 安全守卫'
# 工具始终从本仓库取（preflight.sh 与 tools/ 同属 dsh-portable），
# 不依赖 DSH_ROOT —— DSH_ROOT 指向的是内核安装位置，未必带 tools/。
KIND_TOOL="$REPO_ROOT/tools/patch-kernel-kind-guards.mjs"
KERNEL_DIR="$(find_in_pnpm '@deepseek-ai+dsh-agent-loop' || true)"
if [ ! -f "$KIND_TOOL" ]; then
  skip '.kind 守卫（工具缺失 patch-kernel-kind-guards.mjs）'
elif [ -z "$KERNEL_DIR" ] || [ ! -f "$KERNEL_DIR/node_modules/@deepseek-ai/dsh-agent-loop/lib/index.js" ]; then
  skip 'dsh-agent-loop 未找到'
else
  KIND_JS="$KERNEL_DIR/node_modules/@deepseek-ai/dsh-agent-loop/lib/index.js"
  if [ "$STATUS_ONLY" -eq 1 ]; then
    if node "$KIND_TOOL" check --target "$KIND_JS" >/dev/null 2>&1; then
      ok '.kind 守卫已在位'
    else
      warn '.kind 守卫缺失（--status 未写盘）'
    fi
  elif node "$KIND_TOOL" check --target "$KIND_JS" >/dev/null 2>&1; then
    ok '.kind 守卫已在位'
  else
    if node "$KIND_TOOL" apply --target "$KIND_JS" --yes >/dev/null 2>&1; then
      ok '.kind 守卫已打（Bug A 空值守卫 / Bug B preStep 决策守卫 / Bug C catch 落盘）'
    else
      warn '.kind 守卫打补丁失败：锚点漂移或语法校验未过（详见 node tools/patch-kernel-kind-guards.mjs apply）'
    fi
  fi
fi

# ---------------------------------------------------------------- 6) 锁残留 ---
say ''
say '[6] auto-memory 锁残骸清理'
LOCK_COUNT=0
if [ -d "$DSH_HOME" ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    LOCK_COUNT=$((LOCK_COUNT+1))
    [ "$STATUS_ONLY" -eq 0 ] && rm -f "$f"
  done < <(find "$DSH_HOME" -name '*.lock.acquire' -not -path '*/node_modules/*' -type f 2>/dev/null)
fi
if [ "$LOCK_COUNT" -eq 0 ]; then ok '无锁残留'
elif [ "$STATUS_ONLY" -eq 1 ]; then warn "发现 $LOCK_COUNT 个锁残留（--status 未删除）"
else ok "已清理 $LOCK_COUNT 个锁残留"; fi

# ------------------------------------------------------------------- 汇总 ---
say ''
say '==================== 汇总 ===================='
say "  已修复: ${#fixed[@]} 项 $([ ${#fixed[@]} -gt 0 ] && printf '%s' "${fixed[*]}")"
say "  已跳过: ${#skipped[@]} 项"
if [ "$FAILED" -gt 0 ]; then
  bad "失败: $FAILED 项 —— 见上方红色行"
  exit 1
fi
ok '全部通过'
