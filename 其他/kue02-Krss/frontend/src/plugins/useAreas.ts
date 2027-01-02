import { invalidateHostEffectGrants } from "./bridge";
import { useEffect, useMemo, useSyncExternalStore } from "react";
import { useTranslation } from "react-i18next";
import { fetchPluginAreas, type PluginAreasResult } from "./api";
import {
  pluginLang,
  resolveText,
  type AreaContribution,
  type AreaName,
  type PluginDictionaries,
  type TextContext,
} from "./areas";

/**
 * K0 · F1 统一形状的贡献（`areas`）与插件字典。
 *
 * 与旧轨 `useContributions` 是两套东西，互不影响：`areas` 只含**已启用、且贡献级
 * `requirePermissions` 已授权**的贡献，插件停用 ⇒ 一条都没有（宿主零残留）。
 * 全量拉一次、按 area 切片 —— 挂点很多（设置三区 / 右键菜单 / 详情页脚 / 列表行 / 侧栏），
 * 每个挂点各自请求会打成一堆重复请求，而且停用插件后还得逐个失效。
 *
 * **为什么不用 react-query**：挂点散在宿主各个角落（右键菜单、列表行、详情页脚、侧栏…），
 * 这些组件的既有单测大多**没有包 `QueryClientProvider`**。挂点只是「读一份全局只读数据」，
 * 不需要缓存失效那一套；用模块级小仓 + `useSyncExternalStore` 让挂点对宿主零要求：
 * 没数据就是空数组，谁也不会因为少个 Provider 而崩。
 * 授权开关保存后调 `refreshPluginAreas()` 重新拉（贡献级 `requirePermissions` 变了 ⇒ 哪些贡献该下发也变了）。
 */

type AreasStatus = "idle" | "loading" | "ready" | "error";

interface AreasState {
  status: AreasStatus;
  data: PluginAreasResult;
}

const EMPTY_DATA: PluginAreasResult = { areas: [], dictionaries: {}, capabilities: [] };

let state: AreasState = { status: "idle", data: EMPTY_DATA };
let inflight: Promise<void> | null = null;
let requestId = 0;
const listeners = new Set<() => void>();

function emit() {
  for (const listener of listeners) listener();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

function getSnapshot(): AreasState {
  return state;
}

/**
 * 拉一次贡献表。同一时刻只发一个请求；`force` = 重新拉（授权开关保存后用）。
 * 读不到（宿主没起 / 老后端没这个接口）就整份退回空 —— 挂点本来就是「没有贡献就不渲染」。
 */
export function loadPluginAreas(force = false): Promise<void> {
  if (!force && (inflight || state.status === "ready")) return inflight ?? Promise.resolve();

  const id = (requestId += 1);
  // 刷新时保留旧数据，界面不闪一下空
  state = { status: "loading", data: state.data };
  emit();

  const run = Promise.resolve()
    .then(() => fetchPluginAreas())
    .then((data) => {
      if (id !== requestId) return;
      state = { status: "ready", data };
    })
    .catch(() => {
      if (id !== requestId) return;
      state = { status: "error", data: EMPTY_DATA };
    })
    .finally(() => {
      if (id !== requestId) return;
      inflight = null;
      emit();
    });
  inflight = run;
  return run;
}

/** 重新拉（授权变了 / 想确认一次）。 */
export function refreshPluginAreas(): Promise<void> {
  invalidateHostEffectGrants();
  return loadPluginAreas(true);
}

/** 测试用：把仓清回「还没拉过」。 */
export function resetPluginAreas(): void {
  requestId += 1;
  inflight = null;
  state = { status: "idle", data: EMPTY_DATA };
  emit();
}

/** 测试用：直接灌入贡献表（绕过 fetch），便于卡片挂点断言。 */
export function __setPluginAreas(data: PluginAreasResult): void {
  requestId += 1;
  inflight = null;
  state = { status: "ready", data };
  emit();
}

/** 全量贡献表 + 字典（一次拉完，挂点共享同一份） */
export function usePluginAreas(): PluginAreasResult {
  const snapshot = useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  useEffect(() => {
    void loadPluginAreas();
  }, []);
  return snapshot.data;
}

/**
 * 某个 area 上的贡献项。缺省 `[]`（不是 undefined）：挂点上直接 map 不会踩空，
 * 「这个 area 没人贡献」和「还在加载」在界面上都是空，不用各处再判一次。
 */
export function useAreaContributions(area: AreaName): AreaContribution[] {
  const { areas } = usePluginAreas();
  return useMemo(() => areas.filter((item) => item.area === area), [areas, area]);
}

export interface PluginTextResolver {
  ctx: TextContext;
  /** 把贡献里的文案（纯字符串或 `{"$t":"key"}`）解析成当前语言的字符串 */
  text: (value: unknown) => string;
}

const EMPTY_DICTIONARIES: PluginDictionaries = {};

/**
 * 某个插件的文案解析器：按**当前界面语言**取字典，缺键回落 key 本身。
 *
 * 字典一次拿全语种（后端 `i18n` 字段），所以切语言不需要重新请求；
 * 缺键不抛错、不显示空串 —— 显示 key 本身，插件作者一眼能看出自己漏了哪条。
 */
export function usePluginText(plugin: string): PluginTextResolver {
  const { dictionaries } = usePluginAreas();
  const { i18n } = useTranslation();
  const lang = pluginLang(i18n.language);
  return useMemo(() => {
    const ctx: TextContext = { dictionaries: dictionaries ?? EMPTY_DICTIONARIES, plugin, lang };
    return { ctx, text: (value: unknown) => resolveText(value, ctx) };
  }, [dictionaries, plugin, lang]);
}
