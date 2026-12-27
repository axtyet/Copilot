import { useEffect, useMemo, useSyncExternalStore } from "react";
import { fetchPluginLoginActions } from "./api";
import type { PluginLoginAction } from "./types";

/**
 * 插件扫码登录动作的模块级小仓（与 useAreas 同思路）。
 *
 * 收藏页 / 来源管理挂「扫码登录」入口时读这一份只读数据；不挂 react-query —— 挂点散落，
 * 既有单测大多没包 QueryClientProvider。读不到（老后端 / 宿主不可用）就是空数组，不报错。
 *
 * 授权开关保存后可调 `refreshPluginLoginActions()` 重拉：哪些动作该下发取决于已授权状态。
 */

const EMPTY: PluginLoginAction[] = [];

let state: PluginLoginAction[] = EMPTY;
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

function getSnapshot(): PluginLoginAction[] {
  return state;
}

/** 拉一次登录动作清单。同一时刻只发一个请求；读不到保留旧数据、退化成空数组。 */
export function loadPluginLoginActions(force = false): Promise<void> {
  if (!force && (inflight || state !== EMPTY)) return inflight ?? Promise.resolve();

  const id = (requestId += 1);
  const run = Promise.resolve()
    .then(() => fetchPluginLoginActions())
    .then((data) => {
      if (id === requestId) state = data;
    })
    .catch(() => {
      if (id === requestId) state = EMPTY;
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
export function refreshPluginLoginActions(): Promise<void> {
  return loadPluginLoginActions(true);
}

/** 测试用：把仓清回「还没拉过」。 */
export function resetPluginLoginActions(): void {
  requestId += 1;
  inflight = null;
  state = EMPTY;
  emit();
}

/** 全部登录动作（缺省 `[]`）。 */
export function usePluginLoginActions(): PluginLoginAction[] {
  useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  useEffect(() => {
    void loadPluginLoginActions();
  }, []);
  return state;
}

/**
 * 按站点取登录动作；同一站点多条时取第一条。宿主不认识具体站点，只做 `site` 相等匹配。
 */
export function usePluginLoginActionForSite(site: string): PluginLoginAction | undefined {
  const actions = usePluginLoginActions();
  return useMemo(() => actions.find((action) => action.site === site), [actions, site]);
}
