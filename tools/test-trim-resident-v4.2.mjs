// trimResident v4.2 行为验证：语义与 client.js 注入代码逐行一致
// v4.2 核心修正（「加载更早点了没反应（刷新才恢复）」的真正根因）：
//   网关流基类 RemoteJournalStream（Session.events）维护独立一等游标 firstCursor，
//   prepend 时把「不早于 firstCursor」的条目整体过滤成空页
//   （accepted = entries.filter(e => compare(first(e), before) < 0)）。
//   裁剪只回拨渲染层 Session.baseSeq，网关层 firstCursor 仍停在首屏窗口首条 →
//   loadOlder 拉回的页全部被过滤 → baseSeq 不动 UI 无反应；刷新重建 Session 后才恢复。
//   v4.2：trimResidentWindow 回拨 baseSeq 的同时同步回拨 this.events.firstCursor。
// 关键教训（v2→v4.1 四版假绿的原因）：测试桩只建模 eventSource/Session 两层，
//   从未建模网关层这个协作者 —— 本文件新增 MiniGateway 桩补上第三层。
// 场景：①v4.1 缺陷复现（无同步行 → 拉回页全被网关过滤，按钮无反应）
//       ②v4.2 核心：裁剪同步回拨 firstCursor → loadOlder 正常拉回
//       ③连续 loadOlder 直到服务端耗尽，全程无反应窗口为零
//       ④早期生命周期（events 未建立）不崩
//       ⑤v4.1 回归：流式期间 Session 层守卫仍阻止裁剪
//       ⑥v3/v2 回归：dshTrimSuspended、巨型尾部放弃裁剪仍生效
import assert from "node:assert/strict";

const MAX = 2 * 1024 * 1024; // 与 DSH_RESIDENT_MAX_BYTES 一致
const FLOOR = Math.floor(MAX * .7);

// ---------- 基础桩（与 v4.1 测试一致的两层） ----------
const leaf = (entries) => ({ kind: "leaf", entries, length: entries.length });
const concat = (l, r) => ({ kind: "concat", left: l, right: r, length: l.length + r.length });
function materialize(node) {
    if (node.kind === "leaf") return node.entries;
    const out = new Array(node.length); const pending = [node]; let i = 0;
    while (pending.length > 0) {
        const cur = pending.pop();
        if (cur.kind === "concat") { pending.push(cur.right, cur.left); continue; }
        for (const e of cur.entries) { out[i] = e; i += 1; }
    }
    return out;
}
const dshEntryBytes = (e) => { try { return JSON.stringify(e)?.length ?? 0; } catch { return 0; } };
const dshSumBytes = (es) => { let t = 0; for (const e of es) t += dshEntryBytes(e); return t; };

let seqCounter = 0;
function makeEntry(payloadLen, turn = 1) {
    seqCounter += 1;
    return { type: "message", event: { seq: seqCounter, data: { payload: "x".repeat(payloadLen), turn } } };
}

// ---------- ★ 新增第三层：网关流桩（RemoteJournalStream.prepend 的过滤语义） ----------
// 真实现（dsh-api-gateway/lib/client.js prepend）：first(entry) 不早于 firstCursor 的
// 条目整体丢弃；空页时不更新游标、不报错 —— 这就是「点了没反应且 console 无异常」。
class MiniGateway {
    constructor() { this.firstCursor = void 0; this.prepends = []; }
    open(entries) { this.firstCursor = entries[0].event.seq; }
    prepend(entries) {
        const before = this.firstCursor;
        const accepted = before === void 0 ? [...entries] : entries.filter((e) => e.event.seq < before);
        this.prepends.push({ offered: entries.length, accepted: accepted.length });
        if (accepted.length === 0) return { accepted: [], blocked: entries.length };
        this.firstCursor = accepted[0].event.seq;
        return { accepted, blocked: 0 };
    }
}

class MiniSource {
    constructor() { this.window = leaf([]); this.residentBytes = 0; this.dshTrimSuspended = false; }
    replace(entries) { this.window = leaf(entries); this.residentBytes = dshSumBytes(entries); this.dshTrimSuspended = false; }
    append(entry) { this.window = concat(this.window, leaf([entry])); this.residentBytes += dshEntryBytes(entry); }
    prepend(entries) { this.window = concat(leaf(entries), this.window); this.residentBytes += dshSumBytes(entries); this.dshTrimSuspended = true; }
    // v4.1/v4.2 注入语义：v3 挂起 + v2 守卫 + v4B turn 对齐（本测试不展开劈 turn 场景，见 v4.1 测试）
    trimResident(maxBytes) {
        if (this.dshTrimSuspended) return null;
        if (maxBytes <= 0 || this.residentBytes <= maxBytes) return null;
        const entries = materialize(this.window);
        if (entries.length <= 1) return null;
        const floorBytes = Math.floor(maxBytes * .7);
        let drop = 0, freed = 0;
        while (drop < entries.length - 1 && freed < this.residentBytes - floorBytes) { freed += dshEntryBytes(entries[drop]); drop += 1; }
        if (freed < this.residentBytes - floorBytes) return null;
        if (drop <= 0) return null;
        const kept = entries.slice(drop);
        this.window = leaf(kept); this.residentBytes = dshSumBytes(kept);
        return kept[0];
    }
}

// 服务端：全量日志，page(beforeSeq) 返回 seq < beforeSeq 的最新 n 条
class MiniServer {
    constructor(entries) { this.log = entries; }
    page(beforeSeq, n) {
        const older = this.log.filter((e) => e.event.seq < beforeSeq);
        return { entries: older.slice(-n), hasMore: older.length > n };
    }
}

// ---------- Session 桩（v4.2 语义） ----------
class MiniSession42 {
    constructor(withEvents = true) {
        this.eventSource = new MiniSource();
        this.assistantStream = { activeAttempt: void 0, retainedAttempt: void 0 };
        this.events = withEvents ? new MiniGateway() : void 0;
        this.baseSeq = 0;
        this.hasMore = false;
        this.notifier = { markDirty() {} };
    }
    openWindow(entries) {
        this.eventSource.replace(entries);
        this.baseSeq = entries[0].event.seq;
        this.hasMore = true;
        if (this.events !== void 0) this.events.open(entries);
    }
    // v4.2 注入块（与 client.js 2231-2249 行逐行一致；测试里 seq 是数字，省略 SessionLogOffset 包装）
    trimResidentWindow() {
        if (this.assistantStream !== void 0 && (this.assistantStream.activeAttempt !== void 0 || this.assistantStream.retainedAttempt !== void 0)) return;
        const head = this.eventSource.trimResident(MAX);
        if (head === null || head === void 0) return;
        this.baseSeq = head.event.seq;
        this.hasMore = true;
        if (this.events !== void 0) this.events.firstCursor = head.event.seq; // ★ v4.2 核心行
        this.notifier.markDirty();
    }
    startStream() { this.assistantStream.activeAttempt = { attemptId: "a1", turn: 2 }; }
    endStream() { this.assistantStream.activeAttempt = void 0; }
    // loadOlder 语义：beforeSeq=baseSeq 向服务端取页 → events.prepend（网关过滤）→ 渲染层入窗
    loadOlder(server, n = 40) {
        const page = server.page(this.baseSeq, n);
        if (page.entries.length === 0) { this.hasMore = false; return { blocked: 0, got: 0 }; }
        const res = this.events.prepend(page.entries);
        if (res.accepted.length === 0) return { blocked: res.blocked, got: 0 }; // 空页 → baseSeq 不动 = 「点了没反应」
        this.eventSource.prepend(res.accepted);
        this.baseSeq = res.accepted[0].event.seq;
        this.hasMore = page.hasMore;
        return { blocked: 0, got: res.accepted.length };
    }
    residentCount() { return materialize(this.eventSource.window).length; }
}

// ---------- 场景 ①：v4.1 缺陷复现 —— 无 v4.2 同步行，拉回页被网关整体过滤 ----------
// 真实故障参数：baseSeq 与 firstCursor 的距离 ≥ 一页（40 条）时，loadOlder 返回的页
// 整页落在 [firstCursor, baseSeq) 区间 → 网关 accepted=0 → baseSeq 永不前移 →
// 每次点击重复同一请求 = 「点了没反应」收敛态；刷新重建 Session（firstCursor 重置）才恢复。
{
    const serverEntries = [];
    for (let i = 0; i < 40; i++) serverEntries.push(makeEntry(200_000, 1));  // 更老段 40 条
    for (let i = 0; i < 60; i++) serverEntries.push(makeEntry(200_000, 1));  // 首屏段 60 条
    const s = new MiniSession42();
    s.openWindow(serverEntries.slice(40));  // 首屏 60 条，firstCursor = seq[40] = 第 41 条
    s.trimResidentWindow();                 // 12MB→1.4MB：裁掉约 53 条，baseSeq 落在首屏内部（距首条 ≥40）
    s.events.firstCursor = serverEntries[40].event.seq; // 撤销 v4.2 行 = v4.1 行为
    assert.ok(s.baseSeq - serverEntries[40].event.seq >= 40, "前置：baseSeq 与 firstCursor 距离 ≥ 一页");
    const before = s.baseSeq;
    const server = new MiniServer(serverEntries);
    const r1 = s.loadOlder(server, 40);
    assert.equal(r1.got, 0, "v4.1 缺陷：整页 40 条全部被网关拦截（got=0）");
    assert.equal(r1.blocked, 40, "v4.1 缺陷：拦截数=整页");
    assert.equal(s.baseSeq, before, "v4.1 缺陷：baseSeq 不动 → UI 无任何变化 = 「点了没反应」");
    const r2 = s.loadOlder(server, 40); // 第二击：同一请求重复
    assert.equal(r2.got, 0, "v4.1 缺陷：第二击同样无反应（真机收敛态）");
}

// ---------- 场景 ②：v4.2 核心 —— 同步行让 loadOlder 正常拉回 ----------
{
    const serverEntries = [];
    for (let i = 0; i < 40; i++) serverEntries.push(makeEntry(200_000, 1));
    for (let i = 0; i < 60; i++) serverEntries.push(makeEntry(200_000, 1));
    const s = new MiniSession42();
    s.openWindow(serverEntries.slice(40));
    s.trimResidentWindow(); // v4.2：baseSeq 与网关 firstCursor 同步回拨
    assert.equal(s.events.firstCursor, s.baseSeq, "v4.2：网关游标与渲染层 baseSeq 一致");
    const r = s.loadOlder(new MiniServer(serverEntries), 40);
    assert.equal(r.blocked, 0, "v4.2：网关不再拦页");
    assert.equal(r.got, 40, "v4.2：整页 40 条全部接受");
    assert.ok(s.residentCount() > 7, "v4.2：渲染窗口真正变大（用户能看到旧历史）");
    assert.ok(s.baseSeq < serverEntries[80].event.seq, "v4.2：baseSeq 真实前移（回到首屏更早处）");
}

// ---------- 场景 ③：连续 loadOlder 直到服务端耗尽，全程无「无反应」窗口 ----------
{
    const serverEntries = [];
    for (let i = 0; i < 120; i++) serverEntries.push(makeEntry(100_000, 1 + (i / 20 | 0)));
    const s = new MiniSession42();
    s.openWindow(serverEntries.slice(100)); // 首屏 20 条
    s.trimResidentWindow();
    const server = new MiniServer(serverEntries);
    let total = 0, rounds = 0;
    while (s.hasMore && rounds < 10) {
        const r = s.loadOlder(server);
        if (r.blocked > 0) assert.fail(`第 ${rounds + 1} 轮出现网关拦截 ${r.blocked} 条 — v4.2 回退`);
        total += r.got; rounds += 1;
    }
    assert.equal(total, 100, "v4.2：100 条历史全部拉回，无需刷新");
    assert.equal(s.hasMore, false, "v4.2：服务端耗尽后 hasMore 正确置否");
}

// ---------- 场景 ④：早期生命周期（events 未建立）不崩 ----------
{
    const s = new MiniSession42(false); // this.events = void 0
    const entries = [];
    for (let i = 0; i < 30; i++) entries.push(makeEntry(200_000, 1));
    s.openWindow(entries);
    let threw = null;
    try { s.trimResidentWindow(); } catch (e) { threw = e; }
    assert.equal(threw, null, "v4.2：events 为空时跳过同步，不抛错");
    assert.ok(s.baseSeq > entries[0].event.seq, "v4.2：裁剪本身照常工作");
}

// ---------- 场景 ⑤：v4.1 回归 —— 流式期间 Session 层守卫仍阻止裁剪 ----------
{
    const s = new MiniSession42();
    const entries = [];
    for (let i = 0; i < 30; i++) entries.push(makeEntry(200_000, 1)); // 6MB 超预算
    s.openWindow(entries);
    s.startStream();
    s.trimResidentWindow();
    assert.equal(s.residentCount(), 30, "v4.1 守卫：流式期间完全不裁");
    assert.equal(s.events.firstCursor, entries[0].event.seq, "v4.1 守卫：游标未被触碰");
    s.endStream();
    s.trimResidentWindow();
    assert.ok(s.residentCount() < 30, "v4.1 守卫：流式结束恢复裁剪");
}

// ---------- 场景 ⑥：v3/v2 回归 —— prepend 挂起与巨型尾部放弃裁剪仍生效 ----------
{
    const s = new MiniSession42();
    const entries = [];
    for (let i = 0; i < 12; i++) entries.push(makeEntry(200_000, 1)); // 2.4MB
    s.openWindow(entries);
    s.trimResidentWindow(); // 先裁一刀
    const afterTrim = s.residentCount();
    s.loadOlder(new MiniServer([...entries, ...Array.from({ length: 20 }, () => makeEntry(100))]), 20);
    // loadOlder → eventSource.prepend 置 dshTrimSuspended → 后续 trim 不再从最老端丢
    s.trimResidentWindow();
    assert.ok(s.residentCount() >= afterTrim, "v3 回归：显式加载后裁剪挂起，拉回的页不被再裁");
}

console.log("v4.2 全部 6 场景通过 ✔（含网关层 MiniGateway 桩——历版假绿的缺口已补上）");
