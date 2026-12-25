import { useContext, useEffect } from "react";
import { QueryClientContext } from "@tanstack/react-query";
import { rescoreDecisions } from "@/api";
import type { EntryListParams, RecommendationMeta } from "@/types/api";

/** 每次会话只自动触发一次后台重判（模块级去重 + sessionStorage 双保险）。 */
const RESCORE_SESSION_KEY = "krss:recommended-rescore-triggered";
const rescoreTriggered = new Set<string>();

function hasTriggeredRescore() {
  if (rescoreTriggered.has("once")) return true;
  try {
    return sessionStorage.getItem(RESCORE_SESSION_KEY) === "1";
  } catch {
    return false;
  }
}

function markRescoreTriggered() {
  rescoreTriggered.add("once");
  try {
    sessionStorage.setItem(RESCORE_SESSION_KEY, "1");
  } catch {
    // sessionStorage 不可用（隐私模式等）时只靠模块级去重。
  }
}

/** 画像有进展（已判定 / 已清空）后复位去重，让自动重学后的新画像能再次触发一次重判。 */
function clearRescoreTriggered() {
  rescoreTriggered.delete("once");
  try {
    sessionStorage.removeItem(RESCORE_SESSION_KEY);
  } catch {
    // ignore
  }
}

/** 测试用：清掉模块级去重状态（sessionStorage 由测试自行清理）。 */
export function resetRecommendationAutoForTests() {
  rescoreTriggered.clear();
}

/**
 * 推荐视图自动判定 / 自动学习补拉（原顶部提示条拆出的纯行为，无 UI）：
 * - 画像已配但一条都未判定（含自动重学后旧 hash 过期）：本次会话自动补一次后台重判；
 *   已判定或空画像时复位去重，保证重新生成 / 自动重学后还能再次触发；
 * - 冷启动进入推荐视图时后端已后台触发自动学习，3 秒后补拉一次推荐列表，
 *   让新画像（或随后的自动重判）不用手动刷新就出现。
 */
export function useRecommendationAuto(
  recommendation: RecommendationMeta | undefined,
  enabled: boolean,
): void {
  const queryClient = useContext(QueryClientContext);
  const profileEmpty = recommendation?.profileEmpty ?? true;
  const decided = recommendation?.decided ?? 0;

  useEffect(() => {
    if (!enabled) return;
    if (profileEmpty || decided > 0) {
      clearRescoreTriggered();
      return;
    }
    if (hasTriggeredRescore()) return;
    markRescoreTriggered();
    void rescoreDecisions().catch(() => {
      // 失败静默：列表稍后刷新即可，不打断阅读。
    });
  }, [enabled, profileEmpty, decided]);

  useEffect(() => {
    if (!enabled || !profileEmpty || !queryClient) return;
    const timer = window.setTimeout(() => {
      void queryClient.invalidateQueries({
        predicate: (query) => {
          if (query.queryKey[0] !== "entries") return false;
          const params = query.queryKey[1];
          return (
            typeof params === "object" &&
            params !== null &&
            (params as EntryListParams).contentType === "recommended"
          );
        },
      });
    }, 3000);
    return () => window.clearTimeout(timer);
  }, [enabled, profileEmpty, queryClient]);
}
