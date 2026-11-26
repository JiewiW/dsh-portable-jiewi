/**
 * 技能库改名执行脚本（2026-10-10 命名审查整改）
 *
 * 职责：
 *   1. 六项技能目录改名 + frontmatter name 同步（目录名与 name 必须一致，trigger-regression 按目录名扫描）
 *   2. web-jank-forensics-lock-sweep 的 description 补三类触发词（任务/症状/工件）+ 改名溯源条目
 *   3. 同步全部活引用点（跨技能正文、.evolve-usage.json 键名、trigger-cases.json、lint 工具与注释）
 *   4. 残留扫描：六个旧名在活路径下应为 0 命中（历史档案与审计报告除外）
 *
 * 安全性：所有替换按字面量执行并校验命中处数，处数不符即判失败并退出码 2；
 *         已备份于 D:\dsh\backup\skills-20261010-rename\（7 个目录）。
 *
 * 用法：node D:\dsh\tools\apply-skill-renames.mjs
 */

import fs from "node:fs";
import path from "node:path";
import os from "node:os";

const SKILLS_DIR = path.join(os.homedir(), ".dsh", "skills");
const DSH_REPO = "D:/dsh";
const LOG_PATH = "D:/dsh/logs/skill-rename-apply.log";
const SKILL_NAME_PATTERN = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;
const HISTORY_ALLOW_PATTERN =
  /(技能库命名审查|SKILL修改计划细则|find-skill-name-refs\.mjs|verify-skill-names\.mjs|apply-skill-renames\.mjs|\\memory\\|\\evolve-workspace\\|\\storages\\|\\task-board\\|\\node_modules\\)/;

const log_lines = [];
const failures = [];

function log(message) {
  log_lines.push(message);
}

function read_text(file_path) {
  return fs.readFileSync(file_path, "utf8");
}

function write_text(file_path, content) {
  fs.writeFileSync(file_path, content, "utf8");
}

function count_occurrences(haystack, needle) {
  if (needle === "") return 0;
  return haystack.split(needle).length - 1;
}

/** 按字面量替换并校验处数；处数不在 [min,max] 内记为失败（已应用则跳过，保证可重跑） */
function apply_literal_edit(file_path, from_text, to_text, min_count, max_count) {
  const content = read_text(file_path);
  const found = count_occurrences(content, from_text);
  if (found === 0 && count_occurrences(content, to_text) > 0) {
    log(`SKIP(已应用) ${file_path} :: ${from_text.slice(0, 40)}`);
    return;
  }
  if (found < min_count || found > max_count) {
    failures.push(
      `处数不符 ${file_path}: 期望 ${min_count}~${max_count} 实际 ${found} | "${from_text.slice(0, 60)}"`
    );
    log(`FAIL(count=${found}) ${file_path} :: ${from_text.slice(0, 60)}`);
    return;
  }
  write_text(file_path, content.split(from_text).join(to_text));
  log(`OK(${found}) ${file_path} :: ${from_text.slice(0, 40)} -> ${to_text.slice(0, 40)}`);
}

/**
 * 目录改名的兜底：renameSync 被句柄占用（EPERM/EBUSY）时，改为逐文件搬迁。
 * Windows 下运行中的 DSH 对 skills 子目录持有 watcher 句柄会让整目录 rename 失败，
 * 但目录内的单个文件仍可移动；搬空后尽力删除旧目录，删不掉也不影响技能加载
 * （加载器只认含 SKILL.md 的目录）。
 */
function move_directory_with_fallback(old_path, new_path) {
  try {
    fs.renameSync(old_path, new_path);
    return "rename";
  } catch (rename_error) {
    log(`WARN(renameSync 失败: ${rename_error.code}) 改走逐文件搬迁 ${old_path}`);
    fs.mkdirSync(new_path, { recursive: true });
    const move_entry = (source_dir, target_dir) => {
      for (const entry of fs.readdirSync(source_dir, { withFileTypes: true })) {
        const source_path = path.join(source_dir, entry.name);
        const target_path = path.join(target_dir, entry.name);
        if (entry.isDirectory()) {
          fs.mkdirSync(target_path, { recursive: true });
          move_entry(source_path, target_path);
        } else {
          fs.renameSync(source_path, target_path);
        }
      }
    };
    move_entry(old_path, new_path);
    try {
      fs.rmSync(old_path, { recursive: true, force: true });
      return "move+remove";
    } catch (remove_error) {
      log(`WARN(旧目录残留，内容已搬空): ${old_path} (${remove_error.code})`);
      return "move+leftover-empty-dir";
    }
  }
}

/** 改写 frontmatter 的 name / description 单行；保留原有引号风格 */
function rewrite_frontmatter_field(file_path, field_name, new_value) {
  const content = read_text(file_path);
  const pattern = new RegExp(`^(${field_name}:\\s*)(.*)$`, "m");
  const match = content.match(pattern);
  if (!match) {
    failures.push(`frontmatter 缺 ${field_name}: ${file_path}`);
    return;
  }
  const old_raw = match[2].trim();
  const is_quoted = old_raw.startsWith('"') || old_raw.startsWith("'");
  const quote_char = is_quoted ? old_raw[0] : "";
  const next_line = `${match[1]}${quote_char}${new_value}${quote_char}`;
  write_text(file_path, content.replace(pattern, next_line));
  log(`OK(frontmatter ${field_name}) ${file_path} :: ${old_raw} -> ${new_value}`);
}

/** 六项改名定义：目录名与 frontmatter name 同值 */
const RENAME_PLAN = [
  {
    old_dir: "mem-skill-web-e0-ad98872c7a57",
    new_dir: "web-jank-forensics-lock-sweep",
    new_description:
      "排查本地 Web 服务（如 DSH 3080）全局间歇卡顿、并清扫陈旧锁残骸时使用：E0 三板斧端到端取证（curl 计时 → 浏览器 resource timing → netstat 并发池）后按严格判据清扫 *.lock 门文件。" +
      "触发词：任务类=全局卡顿取证、端到端计时、并发池饥饿诊断、锁残骸清扫、只读排障、防复发挂计划任务；" +
      "症状类=全功能间歇排队转圈几十秒、CPU/内存/事件循环/渲染探针全绿、固定 N 秒超时后报错、502、ESTABLISHED 连接堆满、探针 max 上万毫秒、重启才恢复；" +
      "工件类=curl.exe --noproxy 输出、performance.getEntriesByType('resource')、netstat 计数、diag-eventloop-probe.cjs、diag-concurrency-probe.cjs、*.lock/*.lock.acquire、DSH-fix-stale-locks.ps1。" +
      "不含：启动端口占用与孤儿进程（用 dsh-startup-eaddrinuse-orphan）；补丁静默不生效（用 plugin-patch-callsite-diagnosis）；证据归属与时间线核对（用 evidence-attribution-falsification）。",
    provenance_from: "- **导出时间**：2026-10-10T14:56:02.493Z",
    provenance_to:
      "- **导出时间**：2026-10-10T14:56:02.493Z\n" +
      "- **改名记录**：2026-10-10 由机器生成名 `mem-skill-web-e0-ad98872c7a57` 改名为 `web-jank-forensics-lock-sweep`（目录名与 frontmatter name 同步改）。\n" +
      "  **复发提示**：dsh-auto-memory 导出器按 procedureId+title 派生目录名，若该 procedure 再次被 activate，会在 skills 下新建哈希名兄弟目录；届时删除新建目录或将该 procedure 置 deprecated。",
  },
  { old_dir: "dsh-plugin-dev-hotrules", new_dir: "dsh-plugin-dev-hardrules" },
  { old_dir: "powershell", new_dir: "powershell-scripting-standards" },
  { old_dir: "trim-code-diagnosis", new_dir: "trim-solver-diagnosis" },
  { old_dir: "evolve-memory-distillation", new_dir: "auto-memory-distillation" },
  { old_dir: "matlab-code-reading-comprehension", new_dir: "matlab-project-walkthrough" },
];

function rename_one_skill(plan_entry) {
  const old_path = path.join(SKILLS_DIR, plan_entry.old_dir);
  const new_path = path.join(SKILLS_DIR, plan_entry.new_dir);
  const skill_file_old = path.join(old_path, "SKILL.md");
  const skill_file_new = path.join(new_path, "SKILL.md");

  if (fs.existsSync(new_path)) {
    log(`SKIP(目标已存在，视为已改) ${plan_entry.new_dir}`);
  } else if (!fs.existsSync(old_path)) {
    failures.push(`源目录不存在: ${old_path}`);
    return;
  } else {
    if (plan_entry.new_description) {
      const current_body = read_text(skill_file_old);
      if (current_body.includes("改名记录")) {
        log(`SKIP(provenance 已写入，避免重复插入) ${plan_entry.new_dir}`);
      } else {
        apply_literal_edit(
          skill_file_old,
          plan_entry.provenance_from,
          plan_entry.provenance_to,
          1,
          1
        );
      }
      rewrite_frontmatter_field(skill_file_old, "description", plan_entry.new_description);
    }
    rewrite_frontmatter_field(skill_file_old, "name", plan_entry.new_dir);
    const move_mode = move_directory_with_fallback(old_path, new_path);
    log(`OK(rename dir, ${move_mode}) ${plan_entry.old_dir} -> ${plan_entry.new_dir}`);
  }

  const name_line = read_text(skill_file_new).match(/^name:\s*(.*)$/m);
  const actual_name = (name_line ? name_line[1] : "").trim().replace(/^["']|["']$/g, "");
  if (actual_name !== plan_entry.new_dir) {
    failures.push(`name 与目录名不一致 ${plan_entry.new_dir}: name=${actual_name}`);
  }
  if (!SKILL_NAME_PATTERN.test(actual_name)) {
    failures.push(`name 违反 SKILL_NAME 正则 ${plan_entry.new_dir}: ${actual_name}`);
  }
}

/** 活引用点同步表：文件 → 字面量替换清单 */
const REFERENCE_PATCHES = [
  {
    file: `${SKILLS_DIR}/test-spiral-guard/SKILL.md`,
    edits: [{ from: "trim-code-diagnosis", to: "trim-solver-diagnosis", min: 1, max: 3 }],
  },
  {
    file: `${SKILLS_DIR}/dsh-plugin-dev-hardrules/SKILL.md`,
    edits: [
      {
        from: "`dsh-plugin-dev-hotrules`（本技能）",
        to: "`dsh-plugin-dev-hardrules`（本技能）",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${SKILLS_DIR}/.evolve-usage.json`,
    edits: [
      { from: '"dsh-plugin-dev-hotrules": {', to: '"dsh-plugin-dev-hardrules": {', min: 1, max: 1 },
    ],
  },
  {
    file: `${DSH_REPO}/tools/trigger-cases.json`,
    edits: [
      {
        from: '"expectSkill": "powershell"',
        to: '"expectSkill": "powershell-scripting-standards"',
        min: 3,
        max: 3,
      },
    ],
  },
  {
    file: `${DSH_REPO}/dsh-skill-quality-gate/data/trigger-cases.json`,
    edits: [
      {
        from: '"expectSkill": "powershell"',
        to: '"expectSkill": "powershell-scripting-standards"',
        min: 3,
        max: 3,
      },
    ],
  },
  {
    file: `${DSH_REPO}/tools/skill-lint-on-save.ps1`,
    edits: [
      {
        from: "skills\\powershell\\SKILL.md",
        to: "skills\\powershell-scripting-standards\\SKILL.md",
        min: 1,
        max: 2,
      },
    ],
  },
  {
    file: `${DSH_REPO}/tools/skill-rule-core.mjs`,
    edits: [
      {
        from: "本仓 powershell 技能用此格式",
        to: "本仓 powershell-scripting-standards 技能用此格式",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${DSH_REPO}/dsh-skill-quality-gate/scripts/skill-rule-core.mjs`,
    edits: [
      {
        from: "本仓 powershell 技能用此格式",
        to: "本仓 powershell-scripting-standards 技能用此格式",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${DSH_REPO}/dsh-skill-quality-gate/docs/CLI-LINTER-CONTRACT.md`,
    edits: [
      {
        from: "格式 B `### PS-R9 标题`（powershell）",
        to: "格式 B `### PS-R9 标题`（powershell-scripting-standards）",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${DSH_REPO}/tools/CLI-LINTER-CONTRACT.md`,
    edits: [
      {
        from: "格式 B `### PS-R9 标题`（powershell）",
        to: "格式 B `### PS-R9 标题`（powershell-scripting-standards）",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${DSH_REPO}/dsh-skill-quality-gate/skills/skill-authoring.md`,
    edits: [
      {
        from: "### 真实样例（powershell 技能补执行入口条款的实测复盘）",
        to: "### 真实样例（powershell-scripting-standards 技能补执行入口条款的实测复盘）",
        min: 1,
        max: 1,
      },
      {
        from: "源材料来源：`powershell` 技能修订期间",
        to: "源材料来源：`powershell-scripting-standards` 技能修订期间",
        min: 1,
        max: 1,
      },
      {
        from: "`~/.dsh/skills/powershell/SKILL.md`",
        to: "`~/.dsh/skills/powershell-scripting-standards/SKILL.md`",
        min: 1,
        max: 1,
      },
    ],
  },
  {
    file: `${DSH_REPO}/docs/doc-review-plugin-taskbook.md`,
    edits: [{ from: "dsh-plugin-dev-hotrules", to: "dsh-plugin-dev-hardrules", min: 2, max: 4 }],
  },
  {
    file: `${DSH_REPO}/tools/verify-skill-names.mjs`,
    edits: [
      { from: "mem-skill-web-e0-ad98872c7a57", to: "web-jank-forensics-lock-sweep", min: 1, max: 2 },
      { from: "dsh-plugin-dev-hotrules", to: "dsh-plugin-dev-hardrules", min: 1, max: 2 },
      { from: "'powershell'", to: "'powershell-scripting-standards'", min: 1, max: 2 },
      { from: "trim-code-diagnosis", to: "trim-solver-diagnosis", min: 1, max: 2 },
      { from: "evolve-memory-distillation", to: "auto-memory-distillation", min: 1, max: 2 },
      {
        from: "matlab-code-reading-comprehension",
        to: "matlab-project-walkthrough",
        min: 1,
        max: 2,
      },
    ],
  },
];

function apply_reference_patches() {
  for (const patch of REFERENCE_PATCHES) {
    if (!fs.existsSync(patch.file)) {
      failures.push(`引用文件不存在: ${patch.file}`);
      continue;
    }
    for (const edit of patch.edits) {
      apply_literal_edit(patch.file, edit.from, edit.to, edit.min, edit.max);
    }
  }
}

/** 收集活路径下的文本文件（跳过 node_modules/备份/日志） */
function collect_scan_files(root_dir, max_depth) {
  const results = [];
  const walk = (current_dir, depth) => {
    if (depth > max_depth) return;
    let entries = [];
    try {
      entries = fs.readdirSync(current_dir, { withFileTypes: true });
    } catch {
      return;
    }
    for (const entry of entries) {
      const full_path = path.join(current_dir, entry.name);
      if (entry.isDirectory()) {
        if (/^(node_modules|\.git|backup|logs|archive|sessions)$/.test(entry.name)) continue;
        walk(full_path, depth + 1);
      } else if (/\.(md|json|mjs|cjs|js|ps1|yml|yaml|txt)$/.test(entry.name)) {
        const stat = fs.statSync(full_path);
        if (stat.size < 4_000_000) results.push(full_path);
      }
    }
  };
  walk(root_dir, 0);
  return results;
}

/** 残留扫描的行级噪声：代码围栏、可执行文件名、平台散文、本次改名溯源记录 */
const NOISE_LINE_PATTERN =
  /(```|Start-Process powershell|powershell -ExecutionPolicy|powershell -NoProfile|powershell\.exe|WindowsPowerShell|PowerShell 5\.1|PS5\.1|在 PowerShell 中运行|bash.{0,6}powershell|改名记录|由机器生成名)/;

/**
 * 词边界匹配旧名：排除已成为新名一部分的情形（如 powershell ⊂ powershell-scripting-standards），
 * 并按行过滤噪声，返回 file:line: 文本 形式的真引用清单。
 */
function scan_residual_old_names(old_names) {
  const scan_roots = [
    [SKILLS_DIR, 3],
    [`${DSH_REPO}/tools`, 2],
    [`${DSH_REPO}/docs`, 2],
    [`${DSH_REPO}/dsh-skill-quality-gate`, 3],
  ];
  const residuals = [];
  for (const [root_dir, max_depth] of scan_roots) {
    for (const file_path of collect_scan_files(root_dir, max_depth)) {
      if (HISTORY_ALLOW_PATTERN.test(file_path)) continue;
      const lines = read_text(file_path).split(/\r?\n/);
      lines.forEach((line_text, index) => {
        if (NOISE_LINE_PATTERN.test(line_text)) return;
        for (const old_name of old_names) {
          const boundary_pattern = new RegExp(`(?<![-\\w])${old_name}(?![-\\w])`);
          if (boundary_pattern.test(line_text)) {
            residuals.push(`${file_path}:${index + 1}: ${line_text.trim().slice(0, 100)}`);
          }
        }
      });
    }
  }
  return residuals;
}

function check_duplicate_names() {
  const seen = new Map();
  for (const entry of fs.readdirSync(SKILLS_DIR, { withFileTypes: true })) {
    if (!entry.isDirectory()) continue;
    const skill_file = path.join(SKILLS_DIR, entry.name, "SKILL.md");
    if (!fs.existsSync(skill_file)) continue;
    const name_line = read_text(skill_file).match(/^name:\s*(.*)$/m);
    const actual_name = (name_line ? name_line[1] : "").trim().replace(/^["']|["']$/g, "");
    if (seen.has(actual_name)) {
      failures.push(`重名 ${actual_name}: ${seen.get(actual_name)} 与 ${entry.name}`);
    }
    seen.set(actual_name, entry.name);
    if (actual_name !== entry.name) {
      failures.push(`name 与目录名不一致: 目录 ${entry.name} / name ${actual_name}`);
    }
  }
  return seen.size;
}

function main() {
  log(`=== apply-skill-renames 开始 ${new Date().toISOString()} ===`);
  let residuals = [];
  let total_names = 0;
  try {
    for (const plan_entry of RENAME_PLAN) {
      try {
        rename_one_skill(plan_entry);
      } catch (step_error) {
        failures.push(`改名步骤异常 ${plan_entry.old_dir}: ${step_error.code ?? ""} ${step_error.message}`);
        log(`FAIL(rename ${plan_entry.old_dir}) ${step_error.message}`);
      }
    }
    apply_reference_patches();
    total_names = check_duplicate_names();
    log(`技能总数（目录名=name 校验通过者）: ${total_names}`);
    const old_names = RENAME_PLAN.map((entry) => entry.old_dir);
    residuals = scan_residual_old_names(old_names);
    log(`--- 残留旧名扫描（已排除历史档案/审计工具）: ${residuals.length} 处 ---`);
    for (const line of residuals) log(`  RESIDUAL ${line}`);
  } catch (fatal_error) {
    failures.push(`主流程异常: ${fatal_error.message}`);
    log(`FATAL ${fatal_error.stack ?? fatal_error.message}`);
  } finally {
    log(`--- 失败项: ${failures.length} ---`);
    for (const line of failures) log(`  ${line}`);
    fs.mkdirSync(path.dirname(LOG_PATH), { recursive: true });
    write_text(LOG_PATH, log_lines.join("\n") + "\n");
    console.log(log_lines.join("\n"));
    console.log(
      `\nfailures=${failures.length} residuals=${residuals.length} skills=${total_names}`
    );
  }
  process.exit(failures.length > 0 ? 2 : 0);
}

main();
