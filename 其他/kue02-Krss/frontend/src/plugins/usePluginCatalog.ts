import { useQuery } from "@tanstack/react-query";
import { fetchPlugins } from "./api";
import type { PluginMeta } from "./types";

/** 插件目录查询键（与地址改写 hook 各自的子键分开，目录本体共享一份缓存） */
export const PLUGIN_CATALOG_QUERY_KEY = ["plugins"] as const;

const PLUGIN_CATALOG_STALE_MS = 5 * 60 * 1000;

/**
 * 插件目录（GET /api/plugins）。
 *
 * 编辑弹层等需要按 pluginId 查能力声明（`sync` 段）的界面共用这份缓存；
 * 目录拉取失败 / 老后端缺省返回空数组，调用方据此不渲染额外区块。
 */
export function usePluginCatalog() {
  return useQuery<PluginMeta[]>({
    queryKey: PLUGIN_CATALOG_QUERY_KEY,
    queryFn: fetchPlugins,
    staleTime: PLUGIN_CATALOG_STALE_MS,
  });
}

/** 按 id 从目录里找插件；找不到返回 undefined。 */
export function findPluginById(
  plugins: PluginMeta[] | undefined,
  pluginId: string | undefined,
): PluginMeta | undefined {
  if (!pluginId) return undefined;
  return plugins?.find((item) => item.id === pluginId);
}
