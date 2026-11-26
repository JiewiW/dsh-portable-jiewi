// trimResident v3 行为验证：语义与 client.js 注入代码逐行一致
// （dshTrimSuspended：prepend 置 true 停用裁剪、replace 置 false 恢复、settleAssistant 不触碰；
//   v2 尾部超重守卫保留）。
// 场景：①被动累积正常裁剪（无 prepend）②巨型尾部放弃（v2 守卫回归）
//       ③v3 核心：多条小 transient 超预算 + prepend → 裁剪挂起、旧页保留
//       ④settleAssistant 后挂起保持 ⑤replace 重建窗口后恢复裁剪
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
function makeEntry(payloadLen) {
    seqCounter += 1;
    return { type: "message", event: { seq: seqCounter }, data: { payload: "x".repeat(payloadLen) } };
}
function makeTransient(payloadLen) {
    seqCounter += 1;
    return { type: "transient", event: { seq: seqCounter, data: { attemptId: "a1", chunk: "x".repeat(payloadLen) } } };
}

// MutableSessionEventSource 的裁剪子集（v3 语义）
class MiniSource {
    constructor() { this.window = leaf([]); this.residentBytes = 0; this.dshTrimSuspended = false; this.publishCalls = []; }
    replace(entries) {
        this.window = leaf(entries);
        this.residentBytes = dshSumBytes(entries);
        this.dshTrimSuspended = false; // v3：整页替换（重开会话/重建历史）恢复裁剪
    }
    append(entry) {
        this.window = concat(this.window, leaf([entry]));
        this.residentBytes += dshEntryBytes(entry);
    }
    prepend(entries) {
        this.window = concat(leaf(entries), this.window);
        this.residentBytes += dshSumBytes(entries);
        this.dshTrimSuspended = true; // v3：显式「加载更早」停用裁剪
    }
    settleAssistant(attemptId, entry) {
        const entries = materialize(this.window).filter((c) => c.type !== "transient" || c.event.data.attemptId !== attemptId);
        if (entry !== undefined) {
            const index = entries.findIndex((c) => c.event.seq > entry.event.seq);
            if (index < 0) entries.push(entry); else entries.splice(index, 0, entry);
        }
        this.window = leaf(entries);
        this.residentBytes = dshSumBytes(entries);
        // 注意：不触碰 dshTrimSuspended（挂起状态跨 settle 保持）
    }
    publish(hasMore, change) { this.publishCalls.push({ hasMore, kind: change.kind, entries: change.entries }); }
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
        const kept = entries.slice(drop);
        this.window = leaf(kept); this.residentBytes = dshSumBytes(kept);
        this.publish(true, { kind: "replace", entries: kept });
        return kept[0];
    }
}

const MAX = 2 * 1024 * 1024; // 与 DSH_RESIDENT_MAX_BYTES 一致
const FLOOR = Math.floor(MAX * .7);

// ---------- 场景 1：被动累积正常裁剪（回归 v2 场景1，未点加载更早时行为不变） ----------
{
    const s = new MiniSource();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000));
    s.replace(oldEntries);
    s.append(makeEntry(300_000));
    assert.ok(s.residentBytes > MAX, "场景1 前置：应超预算");
    const head = s.trimResident(MAX);
    assert.ok(head !== null, "场景1：应裁剪");
    assert.ok(s.residentBytes <= FLOOR, "场景1：裁后应 ≤ floor");
    assert.equal(s.publishCalls.at(-1).kind, "replace", "场景1：应发布 replace");
    console.log(`场景1 被动累积正常裁剪 OK：裁后 ${(s.residentBytes / 1024).toFixed(1)}KB ≤ floor ${(FLOOR / 1024).toFixed(1)}KB`);
}

// ---------- 场景 2：巨型尾部放弃（v2 守卫回归） ----------
{
    const s = new MiniSource();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(100_000));
    s.replace(oldEntries);
    s.append(makeEntry(4_000_000));
    const beforeBytes = s.residentBytes;
    const beforeLen = materialize(s.window).length;
    assert.equal(s.trimResident(MAX), null, "场景2：尾部单条超重应放弃");
    assert.equal(s.residentBytes, beforeBytes, "场景2：字节数不变");
    assert.equal(materialize(s.window).length, beforeLen, "场景2：条目数不变");
    console.log(`场景2 v2 巨型尾部守卫 OK：${(beforeBytes / 1024 / 1024).toFixed(2)}MB，${beforeLen} 条保持`);
}

// ---------- 场景 3：v3 核心 —— 多条小 transient 超预算（v2 守卫不触发），prepend 后停用裁剪 ----------
{
    const s = new MiniSource();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000)); // ~2MB 被动历史
    s.replace(oldEntries);
    // 流式巨型输出 = 多条小 transient 行（每条远小于预算）：未挂起时裁剪照常执行（v2 的漏网场景）
    for (let i = 0; i < 30; i++) s.append(makeTransient(100_000)); // ~3MB delta 行
    assert.ok(s.residentBytes > MAX, "场景3 前置：应超预算");
    assert.equal(s.dshTrimSuspended, false, "场景3 前置：未点加载更早，裁剪应活跃");
    assert.notEqual(s.trimResident(MAX), null, "场景3：未挂起时超预算应正常裁剪（回归被动语义）");
    // 用户点「加载更早」→ prepend 一页旧内容 → 挂起
    const earlierPage = [makeEntry(80_000), makeEntry(90_000)];
    s.prepend(earlierPage);
    const lenAfterPrepend = materialize(s.window).length;
    const callsAfterPrepend = s.publishCalls.length;
    // 流式继续：再来多条 transient + append —— v3 下 trim 一律返回 null，旧页不被抢
    for (let i = 0; i < 20; i++) s.append(makeTransient(100_000));
    assert.ok(s.residentBytes > MAX, "场景3：挂起期间窗口可超预算（预算让位于用户主动历史）");
    assert.equal(s.trimResident(MAX), null, "场景3：挂起期间 trimResident 应返回 null");
    assert.equal(materialize(s.window).length, lenAfterPrepend + 20, "场景3：prepend 拉回的旧页与全部内容保留");
    assert.equal(s.publishCalls.length, callsAfterPrepend, "场景3：挂起期间不发布裁剪 replace");
    assert.ok(materialize(s.window).some((e) => e.data?.payload === "x".repeat(80_000)), "场景3：earlierPage 第一条仍在窗口");
    console.log(`场景3 v3 显式加载停用裁剪 OK：prepend 后 20 条 transient，窗口 ${materialize(s.window).length} 条全保留（${(s.residentBytes / 1024 / 1024).toFixed(2)}MB）`);
}

// ---------- 场景 4：settleAssistant（巨型条结算回插）不解除挂起 ----------
{
    const s = new MiniSource();
    s.replace([makeEntry(100_000), makeEntry(100_000)]);
    s.prepend([makeEntry(80_000)]); // 用户加载更早 → 挂起
    assert.equal(s.dshTrimSuspended, true, "场景4 前置：prepend 应置挂起");
    for (let i = 0; i < 10; i++) s.append(makeTransient(300_000)); // 3MB 流式
    const durable = makeEntry(3_000_000); // 结算后的巨型 durable 条
    s.settleAssistant("a1", durable);
    assert.equal(s.dshTrimSuspended, true, "场景4：settle 不触碰挂起标志");
    assert.ok(s.residentBytes > MAX, "场景4：结算后窗口超预算");
    assert.equal(s.trimResident(MAX), null, "场景4：挂起期间仍不裁剪");
    assert.ok(materialize(s.window).some((e) => e === durable), "场景4：结算条保留在窗口");
    console.log(`场景4 settle 保持挂起 OK：窗口 ${(s.residentBytes / 1024 / 1024).toFixed(2)}MB，trim 仍 null`);
}

// ---------- 场景 5：replace（重开会话/刷新）解除挂起，恢复裁剪 ----------
{
    const s = new MiniSource();
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000));
    s.replace(oldEntries);
    s.prepend([makeEntry(80_000)]);
    assert.equal(s.dshTrimSuspended, true, "场景5 前置：prepend 挂起");
    // 重开会话 → open/installWindow 走 eventSource.replace → 恢复裁剪
    s.replace([makeEntry(100_000), makeEntry(100_000)]);
    assert.equal(s.dshTrimSuspended, false, "场景5：replace 应解除挂起");
    for (let i = 0; i < 15; i++) s.append(makeEntry(200_000)); // 重新涨破预算
    assert.ok(s.residentBytes > MAX, "场景5：应再次超预算");
    assert.notEqual(s.trimResident(MAX), null, "场景5：恢复裁剪应生效");
    assert.ok(s.residentBytes <= FLOOR, "场景5：裁后应 ≤ floor");
    console.log(`场景5 replace 恢复裁剪 OK：${(s.residentBytes / 1024).toFixed(1)}KB ≤ floor`);
}

console.log("\n全部 5 个场景通过 ✅");
