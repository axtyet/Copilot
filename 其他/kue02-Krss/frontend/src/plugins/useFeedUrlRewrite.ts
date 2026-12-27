import { useCallback, useMemo } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { fetchPlugins, invokePluginAction } from "./api";
import type { PluginMeta, PluginSelection } from "./types";

/**
 * 地址改写 hook（通用，零插件 id / 设置键硬编码）。
 *
 * 任何插件都可以在 `settings.schema` 的某个 `groups[].actions[]` 里声明一个
 * `result: "urlRewrite"` 的动作：宿主在「添加订阅」等链路拿到待提交 URL 后，
 * 按目录顺序逐个询问已启用的插件能否改写，第一个返回有效新地址的插件生效；
 * 都不命中 / 失败 / 403 / 超时 / 插件停用一律回落原地址，不抛错、不弹错。
 *
 * 协议（与后端、插件侧对齐，详见 docs/plugins/runtime-extensions.md）：
 *   - invoke 入参：`{ surface: "settings.section", selection: {}, params: { url: rawUrl } }`
 *   - 结果：`kind === "urlRewrite"`，payload `{ url: string, changed?: boolean }`；
 *     `url` 非空且不等于原地址才算改写成功。
 */

/** 该 hook 专用的结果种类标识。 */
export const URL_REWRITE_RESULT = "urlRewrite";

/** 插件目录查询键（staleTime 内复用，rewrite 时若尚未加载则按需补拉，避免首次提交抢跑漏改写）。 */
const PLUGINS_QUERY_KEY = ["plugins", "urlRewrite"] as const;
const PLUGINS_STALE_MS = 5 * 60 * 1000;

/** 一个候选的地址改写动作（哪个插件、哪个动作）。 */
export interface UrlRewriteTarget {
  pluginId: string;
  pluginName: string;
  actionId: string;
}

/** 一次改写成功的结果：`original` 是传入的原地址，`url` 是插件改写后的地址。 */
export interface UrlRewriteOutcome {
  original: string;
  url: string;
  pluginId: string;
  pluginName: string;
}

/**
 * 从插件目录筛出声明了 `urlRewrite` hook 动作的已启用插件。
 * 目录顺序即调用顺序；同一插件声明多个时取组内第一条。
 */
export function findUrlRewriteActions(plugins: PluginMeta[]): UrlRewriteTarget[] {
  const out: UrlRewriteTarget[] = [];
  for (const plugin of plugins) {
    if (!plugin.enabled) continue;
    const groups = plugin.schema?.groups ?? [];
    for (const group of groups) {
      for (const action of group.actions ?? []) {
        if (action.result === URL_REWRITE_RESULT) {
          out.push({
            pluginId: plugin.id,
            pluginName: plugin.name,
            actionId: action.id,
          });
        }
      }
    }
  }
  return out;
}

/** 从 invoke 结果 payload 里取改写后的地址；形状不符时回空串。 */
function extractPayloadUrl(payload: unknown): string {
  if (typeof payload !== "object" || payload === null) return "";
  const url = (payload as Record<string, unknown>).url;
  return typeof url === "string" ? url.trim() : "";
}

/**
 * 通用地址改写 hook：暴露 `rewrite(rawUrl)`，返回改写结果或 `null`（未命中 → 调用方保持原样）。
 */
export function useFeedUrlRewrite() {
  const queryClient = useQueryClient();
  const { data: plugins } = useQuery({
    queryKey: PLUGINS_QUERY_KEY,
    queryFn: fetchPlugins,
    staleTime: PLUGINS_STALE_MS,
  });

  const candidates = useMemo(
    () => findUrlRewriteActions(plugins ?? []),
    [plugins],
  );

  const rewrite = useCallback(
    async (rawUrl: string): Promise<UrlRewriteOutcome | null> => {
      const trimmed = rawUrl.trim();
      if (!trimmed) return null;
      // 目录尚未落地（页面刚开就提交）时按同一查询键补拉一次，避免抢跑漏改写；
      // 目录本来就为空 / 拉取失败则直接回落原地址。
      let list = queryClient.getQueryData<PluginMeta[]>(PLUGINS_QUERY_KEY);
      if (!list) {
        try {
          list = await queryClient.fetchQuery({
            queryKey: PLUGINS_QUERY_KEY,
            queryFn: fetchPlugins,
            staleTime: PLUGINS_STALE_MS,
          });
        } catch {
          list = [];
        }
      }
      const targets = findUrlRewriteActions(list ?? []);
      if (targets.length === 0) return null;

      for (const target of targets) {
        try {
          const result = await invokePluginAction(target.pluginId, target.actionId, {
            surface: "settings.section",
            selection: {} as PluginSelection,
            params: { url: trimmed },
          });
          if (result.kind !== URL_REWRITE_RESULT) continue;
          const next = extractPayloadUrl(result.payload);
          if (!next || next === trimmed) continue;
          return {
            original: trimmed,
            url: next,
            pluginId: target.pluginId,
            pluginName: target.pluginName,
          };
        } catch {
          // 插件停用 / 403 / 超时 / 回话报错：跳过这一家，继续问下一家。
          continue;
        }
      }
      return null;
    },
    [queryClient],
  );

  return { rewrite, candidates };
}
