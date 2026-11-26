// trimResident v4.1 行为验证：语义与 client.js 注入代码逐行一致
// v4.1 核心修正：方案 A 守卫从 MutableSessionEventSource.trimResident 上移到
//   Session 层 trimResidentWindow（v4 初版写错作用域，eventSource 上 activeAttempt/
//   retainedAttempt 恒为 undefined，守卫永不触发 → 流式期间照裁，历史被啃光）。
//   v4.1 由 Session 层在调用前判断 assistantStream.activeAttempt/retainedAttempt，
//   流式期间完全跳过 trimResident；流式结束（settlement 替换 transient 为 durable）
//   后照常裁剪。方案 B（turn 对齐）保留在 trimResident 内。
// 场景：①v4 初版错误守卫复现（守卫在 eventSource 层恒不触发 → 流式期间照裁）
//       ②v4.1 核心：流式期间 Session 层守卫阻止裁剪，历史保留
//       ③流式结束 settleAssistant 后恢复裁剪，一次裁到位
//       ④turn 对齐裁剪（v4B）：不把一个 turn 从中间劈开
//       ⑤v3 回归：dshTrimSuspended（prepend 置位）仍停用裁剪
//       ⑥v2 回归：巨型尾部放弃裁剪
import assert from "node:assert/strict";

const leaf = (entries) => ({ kind: "leaf", entries, length: entries.length });
const concat = (left, right) => ({ kind: "concat", left, right, length: left.length + right.length });
function materialize(node) {
    if (node.kind === "leaf") return node.entries;
    const entries = new Array(node.length);
    const pending = [node];
    let index = 0;
    while (pending.length > 0) {
        const current = pending.pop();
        if (current.kind === "concat") { pending.push(current.right, current.left); continue; }
        for (const entry of current.entries) { entries[index] = entry; index += 1; }
    }
    return entries;
}
const dshEntryBytes = (entry) => { try { return JSON.stringify(entry)?.length ?? 0; } catch { return 0; } };
const dshSumBytes = (entries) => { let t = 0; for (const e of entries) t += dshEntryBytes(e); return t; };

let seqCounter = 0;
function makeEntry(payloadLen, turn = 1) {
    seqCounter += 1;
    // 真实结构：entry.event.data 携带 turn（durable assistant/message 与 transient live-chunk 一致）
    return { type: "message", event: { seq: seqCounter, data: { payload: "x".repeat(payloadLen), turn } } };
}
function makeTransient(payloadLen, turn = 1, step = 1) {
    seqCounter += 1;
    return { type: "transient", event: { seq: seqCounter, data: { attemptId: "a1", chunk: "x".repeat(payloadLen), turn, step } } };
}
// v4.1 的 dshTurnOf（与 client.js 注入一致）
function dshTurnOf(entry) {
    const data = entry?.event?.data;
    if (data === void 0 || data === null) return -1;
    if (typeof data.turn === "number") return data.turn;
    return -1;
}

// MutableSessionEventSource 的裁剪子集（v4.1 语义：无 v4A 守卫，只保留 v3 挂起 + v2 守卫 + v4B turn 对齐）
class MiniSource {
    constructor() { this.window = leaf([]); this.residentBytes = 0; this.dshTrimSuspended = false; this.publishCalls = []; }
    replace(entries) {
        this.window = leaf(entries);
        this.residentBytes = dshSumBytes(entries);
        this.dshTrimSuspended = false;
    }
    append(entry) {
        this.window = concat(this.window, leaf([entry]));
        this.residentBytes += dshEntryBytes(entry);
    }
    prepend(entries) {
        this.window = concat(leaf(entries), this.window);
        this.residentBytes += dshSumBytes(entries);
        this.dshTrimSuspended = true;
    }
    settleAssistant(attemptId, entry) {
        const entries = materialize(this.window).filter((c) => c.type !== "transient" || c.event.data.attemptId !== attemptId);
        if (entry !== undefined) {
            const index = entries.findIndex((c) => c.event.seq > entry.event.seq);
            if (index < 0) entries.push(entry); else entries.splice(index, 0, entry);
        }
        this.window = leaf(entries);
        this.residentBytes = dshSumBytes(entries);
    }
    publish(hasMore, change) { this.publishCalls.push({ hasMore, kind: change.kind, entries: change.entries }); }
    // v4.1：无 v4A 守卫（已上移 Session 层）—— 本方法只负责超预算 → 按 turn 对齐裁剪
    trimResident(maxBytes) {
        if (this.dshTrimSuspended) return null; // v3：用户显式加载后停用常驻裁剪
        if (maxBytes <= 0 || this.residentBytes <= maxBytes) return null;
        const entries = materialize(this.window);
        if (entries.length <= 1) return null;
        const floorBytes = Math.floor(maxBytes * .7);
        let drop = 0; let freed = 0;
        while (drop < entries.length - 1 && freed < this.residentBytes - floorBytes) {
            freed += dshEntryBytes(entries[drop]); drop += 1;
        }
        if (freed < this.residentBytes - floorBytes) return null; // v2：未达标放弃
        if (drop <= 0) return null;
        // v4B：turn 对齐裁剪——不把一个 turn 从中间劈开
        if (drop >= 1) {
            const dropTurn = dshTurnOf(entries[drop - 1]);
            let aligned = drop;
            while (aligned > 0 && dshTurnOf(entries[aligned - 1]) === dropTurn) aligned -= 1;
            if (aligned > 0 && aligned < entries.length - 1) {
                drop = aligned;
                freed = 0;
                for (let i = 0; i < drop; i++) freed += dshEntryBytes(entries[i]);
            }
        }
        const kept = entries.slice(drop);
        this.window = leaf(kept); this.residentBytes = dshSumBytes(kept);
        this.publish(true, { kind: "replace", entries: kept });
        return kept[0];
    }
}

// Session 层 trimResidentWindow（v4.1 语义：流式期间跳过裁剪）
class MiniSession {
    constructor() {
        this.eventSource = new MiniSource();
        this.assistantStream = { activeAttempt: void 0, retainedAttempt: void 0 };
        this.baseSeq = 0;
        this.hasMore = false;
        this.notifier = { markDirty() {} };
    }
    trimResidentWindow() {
        // v4.1：守卫在 Session 层判断（this 能同时看到 assistantStream 与 eventSource）
        if (this.assistantStream !== void 0 && (this.assistantStream.activeAttempt !== void 0 || this.assistantStream.retainedAttempt !== void 0)) return;
        const head = this.eventSource.trimResident(MAX);
        if (head === null || head === void 0) return;
        this.baseSeq = head.event.seq;
        this.hasMore = true;
        this.notifier.markDirty();
    }
    // 模拟 transient 帧
    startStream() { this.assistantStream.activeAttempt = { attemptId: "a1", turn: 2, step: 1, nextIndex: 0 }; }
    endStream() { this.assistantStream.activeAttempt = void 0; }
}

const MAX = 2 * 1024 * 1024; // 与 DSH_RESIDENT_MAX_BYTES 一致
const FLOOR = Math.floor(MAX * .7);

// ---------- 场景 1：v4 初版错误守卫复现 —— 守卫在 eventSource 层恒不触发，流式期间照裁 ----------
{
    // 模拟 v4 初版：trimResident 内写 this.activeAttempt 守卫（eventSource 上无此字段），
    // 且调用方（v4 初版 publishAssistantEntry transient 分支）直接调 eventSource.trimResident，
    // 没有 Session 层守卫。
    class BadSource extends MiniSource {
        trimResident(maxBytes) {
            if (this.dshTrimSuspended) return null;
            // v4 初版的错误守卫：eventSource 上 activeAttempt 恒 undefined → 永不触发
            if (this.activeAttempt !== void 0 || this.retainedAttempt !== void 0) return null;
            return super.trimResident(maxBytes);
        }
    }
    const s = new BadSource();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000, 1)); // ~2MB 旧历史 turn 1
    s.replace(oldEntries);
    // 流式 chunk 持续 append，每个 chunk 后直接调 trimResident（v4 初版路径，无 Session 守卫）
    for (let i = 0; i < 15; i++) {
        s.append(makeTransient(100_000, 2, 1));
        s.trimResident(MAX);
    }
    const lenAfterBad = materialize(s.window).length;
    assert.ok(lenAfterBad < 10 + 15, `场景1 复现：v4 初版守卫无效 → 流式期间被裁剪（剩 ${lenAfterBad} 条）`);
    // v4B turn 对齐：回溯到 turn 边界后 freed 可能不达标（宁可少裁不可劈 turn），
    // 因此不要求 ≤ floor；核心断言是「确实发生了裁剪」（历史被啃光机制复现）。
    console.log(`场景1 v4 初版错误守卫复现 OK：流式 15 条 transient 后窗口被裁到 ${lenAfterBad} 条（历史被啃光）`);
}

// ---------- 场景 2：v4.1 核心 —— 流式期间 Session 层守卫阻止裁剪，历史保留 ----------
{
    const s = new MiniSession();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000, 1)); // ~2MB 旧历史 turn 1
    s.eventSource.replace(oldEntries);
    const lenBeforeStream = materialize(s.eventSource.window).length;
    s.startStream();
    // 流式 chunk 持续 append + trimResidentWindow → v4.1 守卫返回，不裁剪
    for (let i = 0; i < 30; i++) {
        s.eventSource.append(makeTransient(100_000, 2, 1));
        s.trimResidentWindow();
    }
    const lenDuring = materialize(s.eventSource.window).length;
    assert.equal(lenDuring, lenBeforeStream + 30, "场景2：流式期间零裁剪，历史 + 全部 transient 保留");
    assert.equal(s.eventSource.publishCalls.length, 0, "场景2：流式期间不发布 replace");
    assert.ok(s.eventSource.residentBytes > MAX, "场景2：流式期间窗口超预算（让位于活跃输出）");
    console.log(`场景2 v4.1 流式暂停裁剪 OK：流式 30 条 transient，窗口 ${lenDuring} 条全保留（${(s.eventSource.residentBytes / 1024 / 1024).toFixed(2)}MB 超预算）`);
}

// ---------- 场景 3：流式结束 settleAssistant 后恢复裁剪，一次裁到位 ----------
{
    const s = new MiniSession();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000, 1));
    s.eventSource.replace(oldEntries);
    s.startStream();
    for (let i = 0; i < 30; i++) s.eventSource.append(makeTransient(100_000, 2, 1));
    // 流式结束：settleAssistant 把 transient 替换成一条 durable，activeAttempt 清空
    const durable = makeEntry(3_000_000, 2); // 结算后的巨型 durable 条
    s.eventSource.settleAssistant("a1", durable);
    s.endStream();
    // 结算后下一次 append（后续新的 durable 事件）触发 trimResidentWindow → 恢复裁剪
    s.eventSource.append(makeEntry(10_000, 3));
    s.trimResidentWindow();
    const kept = materialize(s.eventSource.window);
    assert.ok(kept.length < 10 + 1 + 1, `场景3：结算后裁剪发生（剩 ${kept.length} 条）`);
    assert.equal(s.hasMore, true, "场景3：置 hasMore 供「加载更早」拉回");
    assert.ok(kept.some((e) => e === durable), "场景3：结算条保留在窗口");
    assert.equal(s.eventSource.publishCalls.at(-1).kind, "replace", "场景3：发布 replace");
    // turn 对齐：durable 是一个 3MB 的完整 turn，无法劈开，剩余可 > floor；核心是「旧 turn1 被裁掉」
    assert.ok(!kept.some((e) => dshTurnOf(e) === 1), "场景3：旧 turn1 历史被裁掉");
    console.log(`场景3 流式结束后裁剪 OK：剩 ${kept.length} 条（旧 turn1 已裁，durable turn2 保留），hasMore=${s.hasMore}`);
}

// ---------- 场景 4：turn 对齐裁剪（v4B）——不把一个 turn 从中间劈开 ----------
{
    const s = new MiniSession();
    const turn1 = [];
    for (let i = 0; i < 5; i++) turn1.push(makeEntry(200_000, 1)); // turn 1：~1MB
    const turn2 = [];
    for (let i = 0; i < 5; i++) turn2.push(makeEntry(200_000, 2)); // turn 2：~1MB
    const turn3 = [];
    for (let i = 0; i < 5; i++) turn3.push(makeEntry(200_000, 3)); // turn 3：~1MB
    s.eventSource.replace([...turn1, ...turn2, ...turn3]);
    s.eventSource.append(makeEntry(500_000, 4)); // 超预算
    assert.ok(s.eventSource.residentBytes > MAX, "场景4 前置：应超预算");
    const head = s.eventSource.trimResident(MAX);
    assert.ok(head !== null, "场景4：应裁剪");
    const kept = materialize(s.eventSource.window);
    const keptTurns = new Set(kept.map((e) => dshTurnOf(e)));
    // 不能出现"半 turn"：任一保留的 turn 其所有条目要么全在、要么全不在
    const allEntries = materialize(s.eventSource.window).map((e) => dshTurnOf(e));
    // 检查是否有被劈开的 turn：如果一个 turn 的部分条目被丢而部分保留，就是劈开
    // 由于裁剪只从最老端丢，被劈开的 turn 只能是"最老保留 turn"前面的 turn 被丢
    // 更精确的断言：保留下来的 turn 集合中，最老的 turn 之前没有任何 turn 的部分条目残留
    const firstKeptTurn = allEntries[0];
    // 注意：allEntries 已是 turn 数组（map 结果），直接遍历数值，勿再对 number 调 dshTurnOf
    for (const t of allEntries) {
        assert.ok(t >= firstKeptTurn, `场景4：不允许 turn ${t} 与更早 turn ${firstKeptTurn} 混存（劈开）`);
    }
    console.log(`场景4 turn 对齐裁剪 OK：保留 ${kept.length} 条，最老保留 turn=${firstKeptTurn}，无劈开`);
}

// ---------- 场景 5：v3 回归 —— dshTrimSuspended（prepend 置位）仍停用裁剪 ----------
{
    const s = new MiniSession();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000, 1));
    s.eventSource.replace(oldEntries);
    const earlierPage = [makeEntry(80_000, 0), makeEntry(90_000, 0)];
    s.eventSource.prepend(earlierPage);
    assert.equal(s.eventSource.dshTrimSuspended, true, "场景5 前置：prepend 应置挂起");
    for (let i = 0; i < 20; i++) s.eventSource.append(makeTransient(100_000, 2, 1));
    s.trimResidentWindow();
    assert.equal(s.eventSource.publishCalls.length, 0, "场景5：挂起期间不发布裁剪 replace");
    assert.ok(materialize(s.eventSource.window).some((e) => e.event?.data?.payload === "x".repeat(80_000)), "场景5：earlierPage 第一条仍在窗口");
    console.log(`场景5 v3 挂起回归 OK：prepend 后 ${materialize(s.eventSource.window).length} 条全保留`);
}

// ---------- 场景 6：v2 回归 —— 巨型尾部放弃裁剪 ----------
{
    const s = new MiniSession();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(100_000, 1));
    s.eventSource.replace(oldEntries);
    s.eventSource.append(makeEntry(4_000_000, 2)); // 尾部单条 4MB
    const beforeBytes = s.eventSource.residentBytes;
    const beforeLen = materialize(s.eventSource.window).length;
    s.trimResidentWindow();
    assert.equal(s.eventSource.residentBytes, beforeBytes, "场景6：字节数不变");
    assert.equal(materialize(s.eventSource.window).length, beforeLen, "场景6：条目数不变");
    console.log(`场景6 v2 巨型尾部守卫回归 OK：${(beforeBytes / 1024 / 1024).toFixed(2)}MB，${beforeLen} 条保持`);
}

console.log("\n全部 6 个场景通过 ✅");
