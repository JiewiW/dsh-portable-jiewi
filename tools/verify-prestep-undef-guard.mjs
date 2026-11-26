/**
 * verify-guard.mjs —— pre-step-undef-guard 确定性验证（不依赖浏览器/LLM/服务器）。
 *
 * 验证链：
 *  A. 真实 @deepseek-ai/cordis waterfall：最外层监听器漏 return 时，结果确为
 *     undefined（事故机制成立）。
 *  B. 内核补丁的守卫表达式（decision===null||void 0 → 重建默认 enter 决策）
 *     能把 undefined 转成合法对象，随后的 decision.kind 访问不再抛错。
 *  C. 正常监听器透传时守卫不误伤。
 */

import { createRequire } from "node:module";
import assert from "node:assert/strict";
import test from "node:test";

const require = createRequire("D:\\dsh\\node_modules\\@deepseek-ai\\dsh\\lib\\bin.js");
const { Context } = require("@deepseek-ai/cordis");

/** 复刻开发副本 index.js:1021-1043 的 waterfall + 守卫（fail-open 分支）。 */
async function runPreStep(ctx, { claimed, context }) {
	let decision = await ctx.waterfall(
		"agent/pre-step",
		{ messages: claimed },
		() =>
			Promise.resolve({
				kind: "enter",
				messages: context === void 0 ? claimed : [...claimed, context]
			})
	);
	if (decision === null || decision === void 0) {
		decision = {
			kind: "enter",
			messages: context === void 0 ? claimed : [...claimed, context]
		};
	}
	if (decision.kind === "reject") return decision;
	return { ...decision, assembly: "ASM" };
}

test("A. cordis waterfall 最外层监听器漏 return => 裸结果确为 undefined", async () => {
	const ctx = new Context();
	const warnings = [];
	ctx.on("agent/pre-step", async (_p, next) => {
		await next(); // 精确复刻事故：漏 return
	}, { prepend: true });
	const raw = await ctx.waterfall(
		"agent/pre-step",
		{ messages: ["m"] },
		() => Promise.resolve({ kind: "enter", messages: ["m"] })
	);
	assert.equal(raw, undefined, "waterfall 必须 resolve 成 undefined，事故机制才成立");
});

test("B. 守卫把 undefined fail-open 成 enter，decision.kind 不再抛错", async () => {
	const ctx = new Context();
	ctx.on("agent/pre-step", async (_p, next) => {
		await next();
	}, { prepend: true });
	const result = await runPreStep(ctx, { claimed: ["m"], context: "CTX" });
	assert.equal(result.kind, "enter");
	assert.deepEqual(result.messages, ["m", "CTX"]);
	assert.equal(result.assembly, "ASM");
});

test("B2. context 缺省时回退为 claimed", async () => {
	const ctx = new Context();
	ctx.on("agent/pre-step", async (_p, next) => {
		await next();
	}, { prepend: true });
	const result = await runPreStep(ctx, { claimed: ["m"], context: undefined });
	assert.deepEqual(result.messages, ["m"]);
});

test("C. 正常监听器透传 enter 决策，守卫不误伤", async () => {
	const ctx = new Context();
	ctx.on("agent/pre-step", async (p, next) => next(), { prepend: true });
	const result = await runPreStep(ctx, { claimed: ["m"], context: "CTX" });
	assert.equal(result.kind, "enter");
});

test("C2. reject 决策照常短路", async () => {
	const ctx = new Context();
	ctx.on(
		"agent/pre-step",
		async (_p, _next) => ({ kind: "reject", reason: "blocked" }),
		{ prepend: true }
	);
	const result = await runPreStep(ctx, { claimed: ["m"], context: "CTX" });
	assert.equal(result.kind, "reject");
	assert.equal(result.reason, "blocked");
});
