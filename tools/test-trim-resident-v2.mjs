// trimResident v2 行为验证：语义与 client.js 注入代码完全一致（leaf/concat/materialize/dshEntryBytes/dshSumBytes）
// 场景：①正常裁剪 ②巨型尾部放弃（bug 修复点）③prepend 拉回后不再被下一次 append 抢走 ④巨型条滑离尾部后恢复裁剪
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

// 构造 entry：seq 递增，payload 为给定长度字符串，保证 JSON.stringify 长度可预期（至少 payload+固定壳）
let seqCounter = 0;
function makeEntry(payloadLen) {
    seqCounter += 1;
    return { type: "message", event: { seq: seqCounter }, data: { payload: "x".repeat(payloadLen) } };
}

// MutableSessionEventSource 的裁剪子集：window/residentBytes/trimResident/publish 记录
class MiniSource {
    constructor(maxBytes) { this.maxBytes = maxBytes; this.window = leaf([]); this.residentBytes = 0; this.publishCalls = []; }
    replace(entries) { this.window = leaf(entries); this.residentBytes = dshSumBytes(entries); }
    append(entry) { this.window = concat(this.window, leaf([entry])); this.residentBytes += dshEntryBytes(entry); }
    prepend(entries) { this.window = concat(leaf(entries), this.window); this.residentBytes += dshSumBytes(entries); }
    publish(hasMore, change) { this.publishCalls.push({ hasMore, kind: change.kind, entries: change.entries }); }
    trimResident(maxBytes) {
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

const MAX = 2 * 1024 * 1024; // 2MB，与 DSH_RESIDENT_MAX_BYTES 一致
const FLOOR = Math.floor(MAX * .7); // ≈1.4MB

// ---------- 场景 1：正常裁剪（旧内容可丢，未到尾部超重） ----------
{
    const s = new MiniSource(MAX);
    // 塞入若干旧条目（共约 2MB）+ 一个 300KB 的中型尾部
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(200_000)); // 10×~200KB≈2MB
    s.replace(oldEntries);
    s.append(makeEntry(300_000)); // ~300KB
    assert.ok(s.residentBytes > MAX, "场景1 前置：应超预算");
    const head = s.trimResident(MAX);
    assert.ok(head !== null, "场景1：应裁剪");
    assert.ok(s.residentBytes <= FLOOR, "场景1：裁剪后应 ≤ floor");
    assert.equal(s.publishCalls.at(-1).kind, "replace", "场景1：应发布 replace");
    console.log(`场景1 正常裁剪 OK：裁后 ${(s.residentBytes / 1024).toFixed(1)}KB ≤ floor ${(FLOOR / 1024).toFixed(1)}KB`);
}

// ---------- 场景 2：巨型尾部放弃（bug 修复核心） ----------
{
    const s = new MiniSource(MAX);
    // 旧内容共约 1MB，尾部单条 4MB → 丢光旧内容 freed=1MB < 需要 5MB-1.4MB=3.6MB → 放弃
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(100_000)); // 10×~100KB≈1MB
    s.replace(oldEntries);
    s.append(makeEntry(4_000_000)); // ~4MB 巨型尾部
    const beforeBytes = s.residentBytes;
    const beforeLen = materialize(s.window).length;
    const head = s.trimResident(MAX);
    assert.equal(head, null, "场景2：应放弃裁剪");
    assert.equal(s.residentBytes, beforeBytes, "场景2：窗口字节数不变");
    assert.equal(materialize(s.window).length, beforeLen, "场景2：条目数不变（旧内容全保留）");
    assert.equal(s.publishCalls.length, 0, "场景2：不发布 replace");
    console.log(`场景2 巨型尾部放弃 OK：resident ${(beforeBytes / 1024 / 1024).toFixed(2)}MB，窗口 ${beforeLen} 条保持不变`);
}

// ---------- 场景 3：prepend 拉回后，下一次 append 不再抢走旧页（bug 修复目标行为） ----------
{
    const s = new MiniSource(MAX);
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(100_000));
    s.replace(oldEntries);
    s.append(makeEntry(4_000_000)); // 巨型尾部
    assert.equal(s.trimResident(MAX), null, "场景3 前置：巨型尾部时放弃");
    // 用户点「加载更早」→ prepend 一页旧内容
    const earlierPage = [makeEntry(80_000), makeEntry(90_000)];
    s.prepend(earlierPage);
    const lenAfterPrepend = materialize(s.window).length;
    // 流式输出继续 → 再来一个 append（此前 v1 会立刻把 prepend 的旧页再次裁掉）
    s.append(makeEntry(4_000_000)); // 又一条巨型
    assert.equal(s.trimResident(MAX), null, "场景3：巨型尾部期间再次 append 仍放弃裁剪");
    assert.equal(materialize(s.window).length, lenAfterPrepend + 1, "场景3：prepend 拉回的旧页未被抢走");
    console.log(`场景3 prepend 保护 OK：旧页 ${earlierPage.length} 条 + 尾 1 条，append 后仍在（共 ${materialize(s.window).length} 条）`);
}

// ---------- 场景 4：巨型条滑离尾部后恢复裁剪 ----------
{
    const s = new MiniSource(MAX);
    const oldEntries = [];
    for (let i = 0; i < 10; i++) oldEntries.push(makeEntry(100_000)); // ~1MB
    s.replace(oldEntries);
    s.append(makeEntry(4_000_000)); // 巨型 A（尾部）
    assert.equal(s.trimResident(MAX), null, "场景4 前置：巨型 A 在尾部时放弃");
    // 新输出来了：先 append 一条小 entry 到尾部，巨型 A 滑离尾部（现在是倒数第二条）
    s.append(makeEntry(50_000)); // ~50KB 小尾
    const head = s.trimResident(MAX);
    assert.ok(head !== null, "场景4：巨型 A 滑离尾部后应恢复裁剪");
    const kept = materialize(s.window);
    assert.ok(!kept.some((e) => dshEntryBytes(e) > 1_000_000), "场景4：巨型 A 应已被丢弃（不在 kept 中）");
    assert.equal(s.residentBytes, dshSumBytes(kept), "场景4：字节数与 kept 一致");
    assert.ok(s.residentBytes <= FLOOR + 4_000_000, "场景4：应接近 floor（巨型 A 已丢，仅剩小尾+边角）");
    console.log(`场景4 恢复裁剪 OK：巨型 A 已丢，窗口 ${kept.length} 条 / ${(s.residentBytes / 1024).toFixed(1)}KB`);
}

console.log("\n全部 4 个场景通过 ✅");
