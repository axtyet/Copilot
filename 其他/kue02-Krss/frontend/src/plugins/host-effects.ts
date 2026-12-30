/**
 * K1 · 宿主效果（结果 kind `hostEffects`）。
 *
 * 插件只交**数据**（`{ effect, input }`），真正写宿主状态的是宿主自己注册的执行器。
 * 这是本批唯一「宿主写自己状态」的通用口子，所以：
 *   - 名字与文案一律中性（不含任何具体功能名）；
 *   - 每个执行器都带 `capability`（与 grants 同一套词），执行前**必须**再查一次授权
 *     （后端 invoke 门只管「插件能不能被调用」，宿主自己的状态它碰不到）；
 *   - 未注册的 `effect` 词 → `unknown`：不执行、只提示「宿主不认识这个效果」。
 *
 * 本文件是纯逻辑 + 注册表，不碰 React（执行点与 UI 在 `AreaHost.tsx`）。
 */
import { fetchPluginGrants } from "./api";
import type { TextContext } from "./areas";

/** 插件交来的一条宿主效果：效果词 + 该效果的入参。 */
export interface HostEffect<I = unknown> {
  effect: string;
  input: I;
}

/** 一条要宿主念给用户听的提示：`key` 查**插件字典**，`args` 做 `{{name}}` 插值。 */
export interface HostEffectMessage {
  key: string;
  args?: Record<string, unknown>;
}

/** 写成功后宿主要落地的偏好（通用键值）：由宿主统一落设置，插件碰不到宿主状态。 */
export interface HostEffectSelection {
  key: string;
  value: string;
}

/** 一个执行器的执行结果：三个计数 + 可选提示 + 可选「写后要选中的项」。 */
export interface HostEffectResult {
  applied: number;
  skipped: number;
  failed: number;
  /** 单条提示（`messages` 的简写） */
  message?: HostEffectMessage;
  /** 多条提示（按顺序出 toast） */
  messages?: HostEffectMessage[];
  /** 写成功后宿主统一落的偏好（键由执行器给，宿主按注册的写入器落） */
  selections?: HostEffectSelection[];
}

export interface HostEffectContext {
  pluginId: string;
}

export interface HostEffectExecutor<I = unknown> {
  /** 宿主设施词，如 `theme.write` */
  effect: string;
  /** 需要的宿主能力词（与 grants 同一套词） */
  capability: string;
  /** 真正写宿主状态 */
  apply(input: I, ctx: HostEffectContext): Promise<HostEffectResult>;
  /** 行态推导（这条入参是否已经生效） */
  isApplied(input: I): boolean;
  /** 可选：返回该效果当前持久化入参的纯 JSON，供 bridge 通道读取；缺省视为无读回能力 */
  read?: () => unknown;
}

const registry = new Map<string, HostEffectExecutor<unknown>>();

/** 注册表（测试里直接读它做断言）。 */
export const hostEffects: ReadonlyMap<string, HostEffectExecutor<unknown>> = registry;

export function registerHostEffect<I>(executor: HostEffectExecutor<I>): void {
  registry.set(executor.effect, executor as HostEffectExecutor<unknown>);
}

export function getHostEffect(effect: string): HostEffectExecutor<unknown> | undefined {
  return registry.get(effect);
}

/** 测试用：清空注册表（只影响本模块的内存注册表）。 */
export function resetHostEffects(): void {
  registry.clear();
}

/* ------------------------------------------------------------------ 门禁 */

/**
 * 前端执行门：这条效果需要的宿主能力，插件是否被授予。
 *
 * 内置插件随二进制分发、后端不做逐条授权（`builtin`）⇒ 视为已授予；
 * 其余一律看 `capabilityEntries` 里那条的 `granted`。读不到授权（请求失败）按**未授予**处理
 * —— 写操作宁可不做。
 */
export async function isEffectPermitted(pluginId: string, capability: string): Promise<boolean> {
  try {
    const grants = await fetchPluginGrants(pluginId);
    if (grants.builtin) return true;
    return grants.capabilityEntries.some((entry) => entry.value === capability && entry.granted);
  } catch {
    return false;
  }
}

/* ------------------------------------------------------------------ 执行 */

export type HostEffectOutcome =
  | { type: "applied"; effect: string; result: HostEffectResult }
  /** 宿主不认识这个效果词：不执行 */
  | { type: "unknown"; effect: string }
  /** 能力未授予：不执行 */
  | { type: "forbidden"; effect: string; capability: string }
  /** 执行器自己抛了 */
  | { type: "failed"; effect: string; error: unknown };

/**
 * 逐条执行插件交来的宿主效果：先查注册表，再过门禁，最后才 `apply`。
 * 同一次调用里同一个插件只查一次授权。
 *
 * `options.isPermitted` 可选：调用方（如 bridge 实例）自带授权判定 / 缓存，缺省走
 * `isEffectPermitted` 现查 grants；传入后默认语义不变。
 */
export async function runHostEffects(
  effects: readonly HostEffect[],
  ctx: HostEffectContext,
  options?: { isPermitted?: (capability: string) => Promise<boolean> },
): Promise<HostEffectOutcome[]> {
  const outcomes: HostEffectOutcome[] = [];
  let grantsChecked: { capability: string; permitted: boolean } | null = null;

  for (const item of effects) {
    const executor = registry.get(item.effect);
    if (!executor) {
      outcomes.push({ type: "unknown", effect: item.effect });
      continue;
    }
    if (!grantsChecked || grantsChecked.capability !== executor.capability) {
      const permitted = options?.isPermitted
        ? await options.isPermitted(executor.capability)
        : await isEffectPermitted(ctx.pluginId, executor.capability);
      grantsChecked = {
        capability: executor.capability,
        permitted,
      };
    }
    if (!grantsChecked.permitted) {
      outcomes.push({ type: "forbidden", effect: item.effect, capability: executor.capability });
      continue;
    }
    try {
      const result = await executor.apply(item.input, ctx);
      outcomes.push({ type: "applied", effect: item.effect, result });
    } catch (error) {
      outcomes.push({ type: "failed", effect: item.effect, error });
    }
    // 执行器可能已经动过宿主自己的库（成功或写了一半），通知订阅者重算行态
    notifyHostEffectChanged();
  }
  return outcomes;
}

/* ------------------------------------------------------------------ 写后偏好 */

type HostEffectListener = () => void;
const listeners = new Set<HostEffectListener>();

/**
 * 订阅「宿主效果状态变了」：执行器写过宿主状态，或宿主自己的库被别处改动。
 *
 * 行态（`isApplied`）是渲染时现查的，所以宿主库变了得通知订阅者重算；
 * 返回值就是退订函数。
 */
export function subscribeHostEffectChanges(listener: HostEffectListener): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** 通知所有订阅者；单个订阅者抛错不影响其它订阅者。 */
export function notifyHostEffectChanged(): void {
  for (const listener of [...listeners]) {
    try {
      listener();
    } catch {
      /* 订阅者自己的问题，不影响其它订阅者 */
    }
  }
}

/** 宿主偏好写入器：`key` → 怎么落（由宿主自己的模块注册，插件给不了）。 */
const preferenceWriters = new Map<string, (value: string) => void>();

export function registerHostEffectPreference(key: string, write: (value: string) => void): void {
  preferenceWriters.set(key, write);
}

/** 宿主统一落「写后要选中的项」；不认识的键忽略（不猜）。 */
export function applyHostEffectSelections(selections: readonly HostEffectSelection[]): void {
  for (const selection of selections) {
    preferenceWriters.get(selection.key)?.(selection.value);
  }
}

/* ------------------------------------------------------------------ 提示文案 */

/**
 * 按插件字典取一条提示并做 `{{name}}` 插值；缺键回落 key 本身（与 `resolveText` 同口径）。
 */
export function resolvePluginMessage(
  ctx: TextContext,
  message: HostEffectMessage,
): string {
  const dict = ctx.dictionaries[ctx.plugin]?.[ctx.lang];
  const template = dict?.[message.key];
  const raw = typeof template === "string" && template !== "" ? template : message.key;
  if (!message.args) return raw;
  return raw.replace(/\{\{\s*([\w.]+)\s*\}\}/g, (whole, name: string) => {
    const value = message.args?.[name];
    return value === undefined || value === null ? whole : String(value);
  });
}

/** 一个执行结果要念给用户听的全部提示（`message` + `messages`，按顺序）。 */
export function hostEffectMessages(result: HostEffectResult): HostEffectMessage[] {
  const out: HostEffectMessage[] = [];
  if (result.message) out.push(result.message);
  if (result.messages) out.push(...result.messages);
  return out;
}
