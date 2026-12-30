import { existsSync, readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { ApiError } from "@/api";
import { KNOWN_RESULT_KINDS } from "./action-result-kinds";
import {
  AREA_KINDS,
  classifyAreaResult,
  describeInvokeError,
  parseHostEffects,
} from "./areaResult";

describe("classifyAreaResult（area 宿主的结果分派）", () => {
  it("空结果 / 只有一句话：toast", () => {
    expect(classifyAreaResult(null)).toEqual({ type: "none" });
    expect(classifyAreaResult({ kind: "", message: "" })).toEqual({ type: "none" });
    expect(classifyAreaResult({ kind: "", message: "好了" })).toEqual({
      type: "toast",
      message: "好了",
    });
    expect(classifyAreaResult({ kind: "toast", message: "完成" })).toEqual({
      type: "toast",
      message: "完成",
    });
    expect(classifyAreaResult({ kind: "toast", payload: { message: "从 payload 来" } })).toEqual({
      type: "toast",
      message: "从 payload 来",
    });
  });

  it("modal：payload 是 ModalSpec", () => {
    const outcome = classifyAreaResult({
      kind: "modal",
      payload: { title: "详情", body: [{ type: "text", props: { content: "正文" } }] },
    });
    expect(outcome.type).toBe("modal");
    expect(outcome.type === "modal" && outcome.spec.title).toBe("详情");
  });

  it("pageModal：payload 是 PageModalSpec；非法 page 路径 = invalid", () => {
    const outcome = classifyAreaResult({
      kind: "pageModal",
      payload: {
        title: "分享文件夹",
        page: "dialog.html",
        size: "md",
        context: { targetType: "folder", targetId: 12 },
      },
    });
    expect(outcome).toEqual({
      type: "pageModal",
      spec: {
        title: "分享文件夹",
        page: "dialog.html",
        size: "md",
        context: { targetType: "folder", targetId: 12 },
      },
    });
    expect(
      classifyAreaResult({ kind: "pageModal", payload: { title: "x", page: "../x.html" } }),
    ).toEqual({ type: "invalid", kind: "pageModal" });
  });

  it("data：payload 是 DataPayload", () => {
    const outcome = classifyAreaResult({
      kind: "data",
      payload: { items: [{ key: "a", props: { title: "A" } }], total: 1 },
    });
    expect(outcome).toEqual({
      type: "data",
      payload: { items: [{ key: "a", props: { title: "A" } }], total: 1 },
    });
  });

  it("modal / data 的 payload 形状不对 = invalid（宿主不替插件猜）", () => {
    expect(classifyAreaResult({ kind: "modal", payload: { title: "没有 body" } })).toEqual({
      type: "invalid",
      kind: "modal",
    });
    expect(classifyAreaResult({ kind: "data", payload: { total: 3 } })).toEqual({
      type: "invalid",
      kind: "data",
    });
    expect(classifyAreaResult({ kind: "data" })).toEqual({ type: "invalid", kind: "data" });
  });

  it("旧轨认识的 kind 交给 ActionResultView 画", () => {
    expect(classifyAreaResult({ kind: "qr", payload: { status: "ready", image: "x" } }).type).toBe(
      "render",
    );
    expect(classifyAreaResult({ kind: "files", payload: { files: [] } }).type).toBe("render");
  });

  it("宿主不认识的结果类型 = unknown（不降级成 JSON 文本）", () => {
    expect(classifyAreaResult({ kind: "hologram", payload: { anything: 1 } })).toEqual({
      type: "unknown",
      kind: "hologram",
    });
    expect(classifyAreaResult({ kind: "carousel" }).type).toBe("unknown");
  });
});

describe("hostEffects（K1：插件只交数据，宿主自己执行）", () => {
  it("payload 是效果列表 → hostEffects（这里只分派，不执行）", () => {
    const outcome = classifyAreaResult({
      kind: "hostEffects",
      payload: {
        effects: [
          { effect: "theme.write", input: { extensionId: "sdras.night-owl", themes: [] } },
        ],
      },
    });
    expect(outcome).toEqual({
      type: "hostEffects",
      effects: [
        { effect: "theme.write", input: { extensionId: "sdras.night-owl", themes: [] } },
      ],
    });
  });

  it("effects 不是数组 / 整个 payload 缺失 → invalid", () => {
    expect(classifyAreaResult({ kind: "hostEffects", payload: { effects: {} } })).toEqual({
      type: "invalid",
      kind: "hostEffects",
    });
    expect(classifyAreaResult({ kind: "hostEffects" })).toEqual({
      type: "invalid",
      kind: "hostEffects",
    });
  });

  it("有一条没有 effect 词（或空串）→ 整份 invalid（宿主不替插件猜哪条算数）", () => {
    expect(
      classifyAreaResult({
        kind: "hostEffects",
        payload: { effects: [{ effect: "theme.write" }, { input: {} }] },
      }),
    ).toEqual({ type: "invalid", kind: "hostEffects" });
    expect(
      classifyAreaResult({ kind: "hostEffects", payload: { effects: [{ effect: "" }] } }),
    ).toEqual({ type: "invalid", kind: "hostEffects" });
  });

  it("空数组也算合法形状：零条效果，宿主什么都不做", () => {
    expect(classifyAreaResult({ kind: "hostEffects", payload: { effects: [] } })).toEqual({
      type: "hostEffects",
      effects: [],
    });
  });

  it("parseHostEffects 直接吃 unknown：input 缺省就留 undefined", () => {
    expect(parseHostEffects({ effects: [{ effect: "x" }] })).toEqual([
      { effect: "x", input: undefined },
    ]);
    expect(parseHostEffects(null)).toBeNull();
    expect(parseHostEffects({ effects: [{ effect: 1 }] })).toBeNull();
  });
});

/**
 * 跨语言同源：前端认识的结果 kind 必须与 SDK 的 `ResultKinds` 对齐。
 *
 * 两个方向都要查——只查一个方向，漏的那一侧会静默降级：
 *   - SDK 有、前端没有 → 前端把插件的结果当 `unknown`，用户什么都看不到；
 *   - 前端有、SDK 没有 → 名单漂移：宿主运行时并不按 SDK 名单拒结果（`IsResultKind` 没有运行时
 *     调用点），插件仍能发出这种 kind、前端照常解析；这条断言只用来提醒两边同步。
 */
describe("跨语言同源：前端结果 kind ↔ SDK ResultKinds", () => {
  /** 从当前工作目录往上找仓库根里的 SDK 文件（不依赖 vitest 的 import.meta.url）。 */
  function findSdkContribution(): string {
    let dir = process.cwd();
    for (let depth = 0; depth < 6; depth += 1) {
      const candidate = resolve(dir, "sdk/plugin/contribution.go");
      if (existsSync(candidate)) return candidate;
      const parent = dirname(dir);
      if (parent === dir) break;
      dir = parent;
    }
    throw new Error("找不到 sdk/plugin/contribution.go");
  }

  const SDK_CONTRIBUTION_GO = findSdkContribution();

  function readSdkResultKinds(): string[] {
    const source = readFileSync(SDK_CONTRIBUTION_GO, "utf8");
    const constants = new Map<string, string>();
    for (const match of source.matchAll(/\b(ResultKind\w+)\s*=\s*"([^"]+)"/g)) {
      constants.set(match[1] ?? "", match[2] ?? "");
    }
    const block = source.match(/var\s+ResultKinds\s*=\s*\[\]string\{([\s\S]*?)\n\}/);
    if (!block?.[1]) {
      throw new Error("sdk/plugin/contribution.go 里找不到 var ResultKinds");
    }
    return block[1]
      .replace(/\/\/[^\n]*/g, "")
      .split(",")
      .map((item) => item.trim())
      .filter((item) => item !== "")
      .map((name) => {
        const value = constants.get(name);
        if (value === undefined) {
          throw new Error(`ResultKinds 里的 ${name} 在 contribution.go 里没有对应常量`);
        }
        return value;
      });
  }

  const sdkKinds = readSdkResultKinds();
  const frontendKinds = new Set<string>([...KNOWN_RESULT_KINDS, ...AREA_KINDS]);

  it("SDK 声明的每个结果 kind 前端都认识", () => {
    expect(sdkKinds.filter((kind) => !frontendKinds.has(kind))).toEqual([]);
  });

  it("前端 area 专属的 kind 都在 SDK ResultKinds 里", () => {
    expect([...AREA_KINDS].filter((kind) => !sdkKinds.includes(kind))).toEqual([]);
  });
});

describe("describeInvokeError（失败的人话）", () => {
  const t = (key: string) => key;

  it("403 = 未授权 / 权限不足，带后端文案", () => {
    const state = describeInvokeError(new ApiError("缺少 feeds:read 授权", 403), t);
    expect(state.title).toBe("plugin_area.error.forbidden");
    expect(state.description).toBe("缺少 feeds:read 授权");
    expect(state.status).toBe(403);
  });

  it("422 = 插件自己报错；502 = 插件没响应；其余 = 通用", () => {
    expect(describeInvokeError(new ApiError("插件说不行", 422), t).title).toBe(
      "plugin_area.error.plugin_reported",
    );
    expect(describeInvokeError(new ApiError("插件没应答", 502), t).title).toBe(
      "plugin_area.error.unreachable",
    );
    expect(describeInvokeError(new Error("网络断了"), t).title).toBe("plugin_area.error.generic");
    expect(describeInvokeError(new Error("网络断了"), t).description).toBe("网络断了");
    expect(describeInvokeError(new ApiError("", 500), t).description).toBeUndefined();
  });
});
