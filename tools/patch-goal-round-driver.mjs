#!/usr/bin/env node
// Idempotent local patch installer for @deepseek-ai/dsh-goal-round-driver.
//
// Two stages:
//   stage1 (no-progress-guard)  — two-stage zero-tool-call guard, whole-file
//                                 template from patches/goal-round-driver.no-progress.rc2.js.
//   stage2 (p4-governor-reject) — P4 任务卡 item 8/9（m00001）：pre-step reject 按 §5.8
//                                 冻结码分派——semantic-stall 直接语义暂停（pause +
//                                 governor/paused + requiresHandoff + agent-notify）；
//                                 g1a-zero-delivery / g1b-fingerprint-repeat /
//                                 g1c-turn-limit 消费 autoResume 载荷限次续跑
//                                 （max 默认 3、clamp [0,10]，0=即暂停；switchAction
//                                 透传到续跑提示词；resumesUsed 计数跨续跑保留，goal
//                                 create|edit|resume 时重置）；每次续跑 turn 真正排队
//                                 打开时发 governor/auto-resume（含首次 0→1）；预算
//                                 耗尽硬暂停（pause + governor/paused + 通知）。其余
//                                 code 保持旧 prompt-rejected block 语义（item 9：
//                                 no-progress / round-limit / queue-failed 原样保留）。
//
// The guard is a local reference implementation only; the upstream repo does not
// accept PRs.
//
// Usage:
//   node tools/patch-goal-round-driver.mjs [apply] [--yes] [--target <lib/index.js|包目录>]...
//   node tools/patch-goal-round-driver.mjs verify [--target ...]
//
// Exit codes: 0 applied/already patched; 2 anchor drift or post-write check
// failure (backup restored); 3 no matching installed copy found; 64 bad usage.
import { spawnSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { dirname, isAbsolute, join, resolve } from 'node:path'
import os from 'node:os'
import { fileURLToPath } from 'node:url'

const PATCH_MARKER = '/* @local-patch no-progress-guard */'
const STAGE2_MARKER = '/* @local-patch p4-governor-reject */'
const TEMPLATE_VERSION = '0.2.2-rc.5'
const HERE = dirname(fileURLToPath(import.meta.url))
const TEMPLATE_PATH = join(HERE, 'patches', 'goal-round-driver.no-progress.rc2.js')
// 2026-12-10 干净 clone 修复（Bug 5）：补丁账本含本机绝对路径，改写到机器本地
// ~/.dsh/storages/patch-ledgers/，避免首次启动改脏仓库 tracked 文件。
const HASH_LOG_DIR = join(os.homedir(), '.dsh', 'storages', 'patch-ledgers')
const HASH_LOG = join(HASH_LOG_DIR, 'goal-round-driver.SHA256.before-after.json')

const SEARCH_ROOTS = [
  'D:\\dsh\\node_modules\\.pnpm',
  join(os.homedir(), '.dsh', 'profiles', 'web', 'node_modules', '.pnpm'),
]

const DRIVER_RELATIVE = join('node_modules', '@deepseek-ai', 'dsh-goal-round-driver', 'lib', 'index.js')

const L = (...lines) => lines.join('\n')

// stage2 锚点式补丁块（作用于 stage1 之后的文件；全部 find 必须恰好命中 1 次）。
const STAGE2_BLOCKS = [
  {
    name: 'p4-resume-prompt-renderer',
    find: L('function resolveJobs(ctx) {'),
    replace: L(
      '/* @local-patch p4-governor-reject */',
      '/** Render the governor-granted resume round prompt (frozen G1 codes only). */',
      'function renderGoalRoundResumePrompt(goal, round, resume) {',
      '\treturn [{',
      '\t\ttype: "text",',
      '\t\ttext: `<goal_round>',
      'Objective: ${JSON.stringify(goal.objective)}\\nRound: ${round}/${goal.maxGoalRounds}\\n\\nThe previous round was rejected by the step governor before delivery (code: ${resume.code}${resume.reason === void 0 ? "" : `; reason: ${resume.reason}`}). This is auto-resume ${resume.resumesUsed}/${resume.max}. Make concrete, verifiable progress toward the objective in this same session.${resume.switchAction ? " The governor requires switching the action category: you MUST attempt a different kind of action than the rejected round (different tool family or different approach), not a repeat of it." : ""} If the same blocking condition has persisted for at least 3 consecutive goal rounds, call update_goal with action blocked and the concrete blocked_reason.',
      '</goal_round>`',
      '\t}];',
      '}',
      '/* @local-patch-end */',
      'function resolveJobs(ctx) {',
    ),
  },
  {
    name: 'p4-statefields',
    find: L(
      '\t\t\tadmittedRound: void 0,',
      '\t\t\troundToolCalls: 0',
      '\t\t\t/* @local-patch-end */',
    ),
    replace: L(
      '\t\t\tadmittedRound: void 0,',
      '\t\t\troundToolCalls: 0,',
      '\t\t\t/* @local-patch p4-governor-reject */',
      '\t\t\tg1ResumesUsed: 0,',
      '\t\t\tpendingResume: void 0',
      '\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-agent-created-reset',
    find: L(
      '\t\t\tstate.admittedRound = void 0;',
      '\t\t\tstate.roundToolCalls = 0;',
      '\t\t\tresetSpinGuard(state);',
    ),
    replace: L(
      '\t\t\tstate.admittedRound = void 0;',
      '\t\t\tstate.roundToolCalls = 0;',
      '\t\t\t/* @local-patch p4-governor-reject */',
      '\t\t\tstate.g1ResumesUsed = 0;',
      '\t\t\tstate.pendingResume = void 0;',
      '\t\t\t/* @local-patch-end */',
      '\t\t\tresetSpinGuard(state);',
    ),
  },
  {
    name: 'p4-goal-changed-reset',
    find: L('\t\t\tif (change.operation === "create" || change.operation === "edit" || change.operation === "resume") resetSpinGuard(state);'),
    replace: L(
      '\t\t\t/* @local-patch p4-governor-reject */',
      '\t\t\tif (change.operation === "create" || change.operation === "edit" || change.operation === "resume") {',
      '\t\t\t\tresetSpinGuard(state);',
      '\t\t\t\tstate.g1ResumesUsed = 0;',
      '\t\t\t\tstate.pendingResume = void 0;',
      '\t\t\t}',
      '\t\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-resume-consume',
    find: L(
      '\t\tconst round = goal.roundsStarted + 1;',
      '\t\tlet remind = false;',
      '\t\tif (state.spinZeroRounds >= NO_TOOL_ROUND_LIMIT) {',
    ),
    replace: L(
      '\t\tconst round = goal.roundsStarted + 1;',
      '\t\tlet remind = false;',
      '\t\t/* @local-patch p4-governor-reject */',
      '\t\tconst pendingResume = state.pendingResume;',
      '\t\tif (pendingResume !== void 0) {',
      '\t\t\tstate.pendingResume = void 0;',
      '\t\t\tresetSpinGuard(state);',
      '\t\t\ttry {',
      '\t\t\t\tstate.agent.session.append("governor/auto-resume", {',
      '\t\t\t\t\tgoalId: goal.id,',
      '\t\t\t\t\trevision: goal.revision,',
      '\t\t\t\t\tcode: pendingResume.code,',
      '\t\t\t\t\tresumesUsed: pendingResume.resumesUsed,',
      '\t\t\t\t\tmax: pendingResume.max,',
      '\t\t\t\t\tswitchAction: pendingResume.switchAction,',
      '\t\t\t\t\tevidenceSeq: pendingResume.evidenceSeq',
      '\t\t\t\t});',
      '\t\t\t} catch (error) {',
      '\t\t\t\tctx.logger.warn(`goal-round-driver: could not record governor/auto-resume for agent "${state.agent.id}": ${renderThrown(error)}`);',
      '\t\t\t}',
      '\t\t} else if (state.spinZeroRounds >= NO_TOOL_ROUND_LIMIT) {',
      '\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-resume-content',
    find: L('\t\tconst content = remind ? renderGoalRoundReminderPrompt(goal, round) : renderGoalRoundPrompt(goal, round);'),
    replace: L(
      '\t\t/* @local-patch p4-governor-reject */',
      '\t\tconst content = pendingResume !== void 0',
      '\t\t\t? renderGoalRoundResumePrompt(goal, round, pendingResume)',
      '\t\t\t: remind ? renderGoalRoundReminderPrompt(goal, round) : renderGoalRoundPrompt(goal, round);',
      '\t\t/* @local-patch-end */',
    ),
  },
  {
    name: 'p4-handle-governor-reject',
    find: L('\t/** Process admitted work at quiescence, then reserve at most one next round. */'),
    replace: L(
      '\t/* @local-patch p4-governor-reject */',
      '\tconst P4_G1_RESUME_CODES = ["g1a-zero-delivery", "g1b-fingerprint-repeat", "g1c-turn-limit"];',
      '\t/** Dispatch one governor reject by frozen code (design §5.8): semantic-stall pauses',
      '\t* outright with a handoff requirement; the three G1 codes consume the autoResume',
      '\t* grant for bounded resumes; anything else keeps the legacy prompt-rejected block. */',
      '\tasync function handleGovernorReject(state, source, decision) {',
      '\t\tconst { agent } = state;',
      '\t\tconst goal = currentGoal(state);',
      '\t\tconst goalLive = goal !== void 0 && goal.id === source.goalId && goal.revision === source.revision && goal.phase === "active" && goal.activation === "armed";',
      '\t\tconst code = decision.code;',
      '\t\tif (!goalLive) {',
      '\t\t\tctx.logger.warn(`goal-round-driver: governor reject (code: ${code === void 0 ? "none" : code}) arrived for a stale goal reservation on agent "${agent.id}"; no goal action`);',
      '\t\t\treturn;',
      '\t\t}',
      '\t\tconst notify = (title, body, severity) => {',
      '\t\t\ttry {',
      '\t\t\t\tconst service = ctx.get("agent-notify", false);',
      '\t\t\t\tservice?.notify?.({ title, body, severity, sessionId: agent.session.id });',
      '\t\t\t} catch (error) {',
      '\t\t\t\tctx.logger.warn(`goal-round-driver: agent-notify failed for agent "${agent.id}": ${renderThrown(error)}`);',
      '\t\t\t}',
      '\t\t};',
      '\t\tif (code === "semantic-stall") {',
      '\t\t\ttry {',
      '\t\t\t\tctx.goals.pause(agent, goalRef(goal));',
      '\t\t\t} catch (error) {',
      '\t\t\t\tctx.logger.warn(`goal-round-driver: could not pause goal for agent "${agent.id}" on semantic-stall: ${renderThrown(error)}`);',
      '\t\t\t\tdisarm(state);',
      '\t\t\t}',
      '\t\t\ttry {',
      '\t\t\t\tagent.session.append("governor/paused", {',
      '\t\t\t\t\tgoalId: goal.id,',
      '\t\t\t\t\trevision: goal.revision,',
      '\t\t\t\t\tcode,',
      '\t\t\t\t\treason: decision.reason,',
      '\t\t\t\t\tevidenceSeq: decision.evidenceSeq,',
      '\t\t\t\t\tresumesUsed: state.g1ResumesUsed ?? 0,',
      '\t\t\t\t\trequiresHandoff: true',
      '\t\t\t\t});',
      '\t\t\t} catch (error) {',
      '\t\t\t\tctx.logger.warn(`goal-round-driver: could not record governor/paused for agent "${agent.id}": ${renderThrown(error)}`);',
      '\t\t\t}',
      '\t\t\tnotify("Goal paused: semantic stall", `Goal "${goal.id}" was paused by the step governor (semantic-stall). A handoff ledger and session seed are required before resuming.`, "warn");',
      '\t\t\treturn;',
      '\t\t}',
      '\t\tif (P4_G1_RESUME_CODES.includes(code)) {',
      '\t\t\tconst rawMax = decision.autoResume?.max;',
      '\t\t\tconst max = typeof rawMax === "number" && Number.isFinite(rawMax) ? Math.max(0, Math.min(10, Math.trunc(rawMax))) : 3;',
      '\t\t\tconst switchAction = decision.autoResume?.switchAction === true;',
      '\t\t\tconst resumesUsed = (state.g1ResumesUsed ?? 0) + 1;',
      '\t\t\tif (max === 0 || resumesUsed > max) {',
      '\t\t\t\tstate.g1ResumesUsed = resumesUsed;',
      '\t\t\t\ttry {',
      '\t\t\t\t\tctx.goals.pause(agent, goalRef(goal));',
      '\t\t\t\t} catch (error) {',
      '\t\t\t\t\tctx.logger.warn(`goal-round-driver: could not pause goal for agent "${agent.id}" after exhausting auto-resume: ${renderThrown(error)}`);',
      '\t\t\t\t\tdisarm(state);',
      '\t\t\t\t}',
      '\t\t\t\ttry {',
      '\t\t\t\t\tagent.session.append("governor/paused", {',
      '\t\t\t\t\t\tgoalId: goal.id,',
      '\t\t\t\t\t\trevision: goal.revision,',
      '\t\t\t\t\t\tcode,',
      '\t\t\t\t\t\treason: decision.reason,',
      '\t\t\t\t\t\tevidenceSeq: decision.evidenceSeq,',
      '\t\t\t\t\t\tresumesUsed: Math.max(resumesUsed - 1, 0),',
      '\t\t\t\t\t\tmax,',
      '\t\t\t\t\t\tswitchAction,',
      '\t\t\t\t\t\texhausted: true',
      '\t\t\t\t\t});',
      '\t\t\t\t} catch (error) {',
      '\t\t\t\t\tctx.logger.warn(`goal-round-driver: could not record governor/paused for agent "${agent.id}": ${renderThrown(error)}`);',
      '\t\t\t\t}',
      '\t\t\t\tnotify("Goal paused: auto-resume exhausted", `Goal "${goal.id}" hit ${code}; auto-resume budget exhausted (used ${Math.max(resumesUsed - 1, 0)}/${max}). Manual resume required.`, "warn");',
      '\t\t\t\treturn;',
      '\t\t\t}',
      '\t\t\tstate.g1ResumesUsed = resumesUsed;',
      '\t\t\tstate.pendingResume = {',
      '\t\t\t\tcode,',
      '\t\t\t\treason: decision.reason,',
      '\t\t\t\tmax,',
      '\t\t\t\tswitchAction,',
      '\t\t\t\tresumesUsed,',
      '\t\t\t\tevidenceSeq: decision.evidenceSeq',
      '\t\t\t};',
      '\t\t\treturn;',
      '\t\t}',
      '\t\tctx.goals.block(agent, goalRef(goal), {',
      '\t\t\tcode: "prompt-rejected",',
      '\t\t\tmessage: "Goal round was rejected before entering its step."',
      '\t\t});',
      '\t}',
      '\t/* @local-patch-end */',
      '\t/** Process admitted work at quiescence, then reserve at most one next round. */',
    ),
  },
  {
    name: 'p4-reject-branch',
    find: L(
      '\t\t\tif (decision.kind === "reject") {',
      '\t\t\t\tstate.attempt = void 0;',
      '\t\t\t\tconst goal = currentGoal(state);',
      '\t\t\t\tif (goal !== void 0 && goal.id === source.goalId && goal.revision === source.revision && goal.phase === "active" && goal.activation === "armed") ctx.goals.block(agent, goalRef(goal), {',
      '\t\t\t\t\tcode: "prompt-rejected",',
      '\t\t\t\t\tmessage: "Goal round was rejected before entering its step."',
      '\t\t\t\t});',
      '\t\t\t\treturn decision;',
      '\t\t\t}',
    ),
    replace: L(
      '\t\t\t/* @local-patch p4-governor-reject */',
      '\t\t\tif (decision.kind === "reject") {',
      '\t\t\t\tstate.attempt = void 0;',
      '\t\t\t\tawait handleGovernorReject(state, source, decision);',
      '\t\t\t\treturn decision;',
      '\t\t\t}',
      '\t\t\t/* @local-patch-end */',
    ),
  },
]

const STAGE2_VERIFY = [
  PATCH_MARKER,
  STAGE2_MARKER,
  'renderGoalRoundResumePrompt',
  'handleGovernorReject',
  'governor/auto-resume',
  'governor/paused',
  'g1a-zero-delivery',
]

function sha256(text) {
  return createHash('sha256').update(text).digest('hex')
}

function countOccurrences(text, needle) {
  let count = 0
  let index = 0
  while ((index = text.indexOf(needle, index)) !== -1) {
    count += 1
    index += needle.length
  }
  return count
}

/** Scan one .pnpm root for <entry>/node_modules/@deepseek-ai/dsh-goal-round-driver/lib/index.js. */
function* candidatesUnder(root) {
  if (!existsSync(root)) return
  let entries
  try { entries = readdirSync(root) } catch { return }
  for (const entry of entries) {
    const candidate = join(root, entry, DRIVER_RELATIVE)
    if (existsSync(candidate)) yield candidate
  }
}

function discover() {
  const byContent = new Map()
  for (const root of SEARCH_ROOTS) {
    for (const candidate of candidatesUnder(root)) {
      const text = readFileSync(candidate, 'utf8')
      const digest = sha256(text)
      const bucket = byContent.get(digest) ?? { targets: [], text }
      bucket.targets.push(candidate)
      byContent.set(digest, bucket)
    }
  }
  return [...byContent.values()]
}

function readVersion(target) {
  try {
    const pkg = JSON.parse(readFileSync(join(dirname(target), '..', 'package.json'), 'utf8'))
    return pkg.version ?? 'unknown'
  } catch {
    return 'unknown'
  }
}

function syntaxCheck(file) {
  const result = spawnSync(process.execPath, ['--check', file], { encoding: 'utf8' })
  if (result.error) return `spawn failed: ${result.error.message}`
  if (result.status !== 0) return (result.stderr ?? '').trim() || `exit ${result.status}`
  return null
}

function appendHashLog(records) {
  mkdirSync(HASH_LOG_DIR, { recursive: true })
  let existing = []
  if (existsSync(HASH_LOG)) {
    try { existing = JSON.parse(readFileSync(HASH_LOG, 'utf8')) } catch { existing = [] }
  }
  existing.push(...records)
  writeFileSync(HASH_LOG, `${JSON.stringify(existing, null, 2)}\n`, 'utf8')
}

function applyStage1(target, text, records, failures) {
  let template
  try {
    template = readFileSync(TEMPLATE_PATH, 'utf8')
  } catch (error) {
    failures.push({ target, problems: [`stage1 template unreadable: ${error instanceof Error ? error.message : String(error)}`] })
    return null
  }
  const backup = `${target}.orig-${TEMPLATE_VERSION}`
  if (!existsSync(backup)) copyFileSync(target, backup)
  writeFileSync(target, template, 'utf8')
  const syntaxError = syntaxCheck(target)
  if (syntaxError !== null) {
    copyFileSync(backup, target)
    failures.push({ target, problems: [`stage1 node --check failed (backup restored): ${syntaxError}`] })
    return null
  }
  records.push({
    target,
    version: readVersion(target),
    backup,
    stage: 'no-progress-guard',
    beforeSha256: sha256(text),
    afterSha256: sha256(template),
    at: new Date().toISOString(),
    result: 'applied',
  })
  console.log(`stage1 applied: ${target}`)
  return readFileSync(target, 'utf8')
}

function applyStage2(target, text, version, records, failures) {
  const problems = []
  for (const block of STAGE2_BLOCKS) {
    const count = countOccurrences(text, block.find)
    if (count !== 1) problems.push(`${block.name}: find matched ${count} time(s)`)
  }
  if (problems.length > 0) {
    failures.push({ target, problems })
    console.error(`ANCHOR DRIFT: ${target}`)
    for (const problem of problems) console.error(`  - ${problem}`)
    return
  }
  let nextText = text
  for (const block of STAGE2_BLOCKS) nextText = nextText.replace(block.find, block.replace)
  const backup = `${target}.orig-${TEMPLATE_VERSION}`
  if (!existsSync(backup)) copyFileSync(target, backup)
  writeFileSync(target, nextText, 'utf8')
  const syntaxError = syntaxCheck(target)
  if (syntaxError !== null) {
    copyFileSync(backup, target)
    failures.push({ target, problems: [`stage2 node --check failed (backup restored): ${syntaxError}`] })
    console.error(`SYNTAX CHECK FAILED (backup restored): ${target}\n  ${syntaxError}`)
    return
  }
  const after = readFileSync(target, 'utf8')
  const missing = STAGE2_VERIFY.filter((marker) => !after.includes(marker))
  if (missing.length > 0) {
    copyFileSync(backup, target)
    failures.push({ target, problems: [`post-write verify missing markers: ${missing.join(', ')} (backup restored)`] })
    console.error(`POST-WRITE VERIFY FAILED (backup restored): ${target}`)
    return
  }
  records.push({
    target,
    version,
    backup,
    stage: 'p4-governor-reject',
    beforeSha256: sha256(text),
    afterSha256: sha256(after),
    at: new Date().toISOString(),
    result: 'applied',
  })
  console.log(`stage2 applied: ${target}\n  backup: ${backup}\n  ${sha256(text)}\n  -> ${sha256(after)}`)
}

function planGroups(groups, mode) {
  let applied = 0
  let already = 0
  const records = []
  const failures = []
  for (const group of groups) {
    for (const target of group.targets) {
      const version = readVersion(target)
      let text = readFileSync(target, 'utf8')
      const hasStage1 = text.includes(PATCH_MARKER)
      const hasStage2 = text.includes(STAGE2_MARKER)
      if (hasStage1 && hasStage2) {
        already += 1
        console.log(`already patched (stage1+stage2): ${target}`)
        continue
      }
      if (mode === 'verify') {
        failures.push({ target, problems: [hasStage1 ? 'verify: stage2 p4-governor-reject markers missing' : 'verify: stage1 no-progress-guard marker missing'] })
        console.error(`VERIFY FAILED (not patched): ${target}`)
        continue
      }
      if (!hasStage1) {
        const nextText = applyStage1(target, text, records, failures)
        if (nextText === null) continue
        text = nextText
        applied += 1
      }
      applyStage2(target, text, version, records, failures)
      applied += 1
    }
  }
  if (records.length > 0) appendHashLog(records)
  return { applied, already, failures }
}

function resolveExplicitTargets(inputs) {
  const resolved = []
  for (const input of inputs) {
    const abs = isAbsolute(input) ? input : resolve(process.cwd(), input)
    const file = statSync(abs).isDirectory() ? join(abs, 'lib', 'index.js') : abs
    if (!existsSync(file)) throw new Error(`--target not found: ${abs}`)
    resolved.push(file)
  }
  return resolved
}

function main() {
  const args = process.argv.slice(2)
  let mode = 'apply'
  const targetInputs = []
  for (const arg of args) {
    if (arg === 'apply' || arg === 'verify') mode = arg
    else if (arg === '--yes') continue
    else if (arg === '--target') targetInputs.push(null)
    else if (targetInputs.length > 0 && targetInputs[targetInputs.length - 1] === null) targetInputs[targetInputs.length - 1] = arg
    else throw new Error(`unknown argument: ${arg} (usage: [apply|verify] [--yes] [--target <path>]...)`)
  }
  if (targetInputs.some((target) => target === null)) throw new Error('--target requires a value')
  const explicitFiles = targetInputs.length > 0 ? resolveExplicitTargets(targetInputs) : []
  const groups = explicitFiles.length > 0
    ? [{ targets: explicitFiles }]
    : discover()
  if (groups.length === 0) {
    console.error('no matching installed copies found under search roots')
    process.exit(3)
  }
  const targetCount = groups.reduce((sum, group) => sum + group.targets.length, 0)
  console.log(`mode=${mode} targets=${targetCount}`)
  const { applied, already, failures } = planGroups(groups, mode)
  console.log(`summary: applied=${applied} already=${already} failures=${failures.length}`)
  if (failures.length > 0) process.exit(2)
  process.exit(0)
}

try {
  main()
} catch (error) {
  console.error(error instanceof Error ? error.message : error)
  process.exit(error instanceof Error && (error.message.startsWith('--target') || error.message.startsWith('unknown argument')) ? 64 : 1)
}
