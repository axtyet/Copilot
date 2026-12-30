import { ApiError } from "@/api";
import {
  asRecord,
  asString,
  parseDataPayload,
  parseModalSpec,
  parsePageModalSpec,
  type DataPayload,
  type ModalSpec,
  type PageModalSpec,
} from "./areas";
import { KNOWN_RESULT_KINDS } from "./action-result-kinds";
import {
  parseFormModalSpec,
  parseLinkResultSpec,
  parsePanelSpec,
  type FormSpec,
  type LinkResultSpec,
  type PanelSpec,
} from "./declarative";
import { parseActionResult } from "./action-result";
import type { HostEffect } from "./host-effects";
import type { ActionResponse, PluginInvokeResult } from "./types";

/**
 * K0 · F1 area 宿主对一次 invoke 结果的**分派**（纯函数，不碰 React）。
 *
 * 与旧轨 `parseActionResult` 的分工：
 *   - `parseActionResult` 认识的是契约 v2 §4.2 那八个 kind（toast/inline/dialog/qr/preview/
 *     review/hostOps/files），不认识的一律 `{kind:"unknown"}`；
 *   - 这里在它前面多认三个 **area 专属**的结果：`modal`（payload 是 ModalSpec）、
 *     `data`（payload 是 DataPayload）与 `hostEffects`（payload 是要宿主执行的效果列表）。
 *     这三个 kind 只在 area 宿主里有意义 ——
 *     落到旧挂点上时它们确实是「宿主不认识的结果类型」。
 *
 * 形状不对（这三个 kind 的 payload 解析不出来）走 `invalid`：宿主只说「形状不对」，
 * 不替插件猜、也不把它的原始结构摊给用户。
 */
export type AreaOutcome =
  /** 插件什么都没说（空 kind 且没有 message） */
  | { type: "none" }
  /** 弹一条提示（kind=toast，或空 kind 只带 message 的旧动作） */
  | { type: "toast"; message: string }
  /** 宿主模态框（kind=modal） */
  | { type: "modal"; spec: ModalSpec }
  /** 页面模态框（kind=pageModal）：App 顶层用 PluginModal + 沙箱页面渲染 */
  | { type: "pageModal"; spec: PageModalSpec }
  /** 宿主渲染的动态表单模态框（kind=formModal）：插件只交 FormSpec，控件/校验/提交全在宿主 */
  | { type: "formModal"; spec: FormSpec }
  /** 宿主渲染的链接结果模态框（kind=linkResult）：多条 label+URL 的复制与安全打开 */
  | { type: "linkResult"; spec: LinkResultSpec }
  /** 宿主渲染的内嵌面板（kind=panel）：表单 + 链接列表 + 行内动作 */
  | { type: "panel"; spec: PanelSpec }
  /** 数据源结果（kind=data）：由调用方决定是「刷新当前列表」还是「渲染这份结果」 */
  | { type: "data"; payload: DataPayload }
  /**
   * 宿主效果（kind=hostEffects）：插件只交「要宿主做什么」的数据，
   * 执行由宿主自己注册的执行器完成（见 `./host-effects`）。这里**只分派不执行**。
   */
  | { type: "hostEffects"; effects: HostEffect[] }
  /** 旧轨认识的结果：交给 `ActionResultView` 画 */
  | { type: "render"; response: ActionResponse }
  /** 宿主不认识的结果类型 */
  | { type: "unknown"; kind: string }
  /** 认识这个 kind，但 payload 形状不对 */
  | { type: "invalid"; kind: string };

export const AREA_KINDS = new Set<string>([
  "modal",
  "data",
  "hostEffects",
  "formModal",
  "linkResult",
  "panel",
]);

/**
 * 解析 `hostEffects` 的 payload：`{ effects: [{ effect, input }] }`。
 * 只要有一条没有字符串 `effect` 词，就算整份形状不对（宿主不替插件猜哪条算数）。
 */
export function parseHostEffects(payload: unknown): HostEffect[] | null {
  const record = asRecord(payload);
  if (!record || !Array.isArray(record.effects)) return null;
  const effects: HostEffect[] = [];
  for (const raw of record.effects) {
    const item = asRecord(raw);
    if (!item || typeof item.effect !== "string" || item.effect === "") return null;
    effects.push({ effect: item.effect, input: item.input });
  }
  return effects;
}

export function classifyAreaResult(
  result: PluginInvokeResult | undefined | null,
): AreaOutcome {
  if (!result) return { type: "none" };
  const kind = result.kind ?? "";
  const payload = asRecord(result.payload);
  const message = result.message ?? "";

  if (kind === "") {
    // 旧动作：只有一句话可说
    return message ? { type: "toast", message } : { type: "none" };
  }

  if (kind === "toast") {
    const text = asString(payload?.message) ?? message;
    return text ? { type: "toast", message: text } : { type: "none" };
  }

  if (kind === "modal") {
    const spec = parseModalSpec(result.payload);
    return spec ? { type: "modal", spec } : { type: "invalid", kind };
  }

  if (kind === "pageModal") {
    const spec = parsePageModalSpec(result.payload);
    return spec ? { type: "pageModal", spec } : { type: "invalid", kind };
  }

  if (kind === "formModal") {
    const spec = parseFormModalSpec(result.payload);
    return spec ? { type: "formModal", spec } : { type: "invalid", kind };
  }

  if (kind === "linkResult") {
    const spec = parseLinkResultSpec(result.payload);
    return spec ? { type: "linkResult", spec } : { type: "invalid", kind };
  }

  if (kind === "panel") {
    const spec = parsePanelSpec(result.payload);
    return spec ? { type: "panel", spec } : { type: "invalid", kind };
  }

  if (kind === "data") {
    const data = parseDataPayload(result.payload);
    return data ? { type: "data", payload: data } : { type: "invalid", kind };
  }

  if (kind === "hostEffects") {
    const effects = parseHostEffects(result.payload);
    return effects ? { type: "hostEffects", effects } : { type: "invalid", kind };
  }

  if ((KNOWN_RESULT_KINDS as readonly string[]).includes(kind)) {
    return { type: "render", response: parseActionResult(result) };
  }

  // area 专属 kind 之外的一切：不画插件内容
  return AREA_KINDS.has(kind) ? { type: "invalid", kind } : { type: "unknown", kind };
}

/* ------------------------------------------------------------------ 错误态 */

export interface HostErrorState {
  title: string;
  description?: string;
  status?: number;
}

/** 只取翻译函数（测试里直接传 `(key) => key`）。 */
export type HostTranslate = (key: string, options?: Record<string, unknown>) => string;

/**
 * 一次失败的 invoke 该怎么跟用户说（K0 · F1 第 7/8 条：403/422/502 各有各的人话）。
 *
 * 403 = 未授权 / 权限不足（贡献上 `requirePermissions` 声明了但用户没在插件页打开开关）；
 * 422 = 插件答话了但它自己报错（文案用后端带回的插件原话）；
 * 502 = 插件没响应（它可能没在运行）。
 * 具体原因一律用后端返回的 `error` 文案（`ApiError.message`），宿主不自己编。
 */
export function describeInvokeError(error: unknown, t: HostTranslate): HostErrorState {
  const status = error instanceof ApiError ? error.status : undefined;
  const raw = error instanceof Error ? error.message : String(error ?? "");
  const title =
    status === 403
      ? t("plugin_area.error.forbidden")
      : status === 422
        ? t("plugin_area.error.plugin_reported")
        : status === 502
          ? t("plugin_area.error.unreachable")
          : t("plugin_area.error.generic");
  return { title, description: raw || undefined, status };
}
