import { useSyncExternalStore } from "react";
import { useQuery } from "@tanstack/react-query";
import { getPodcastProgress } from "@/api";
import { queryClient } from "@/lib/queryClient";
import type { PodcastProgressResponse } from "@/types/api";

const EMPTY_PROGRESS: Record<string, { position: number; duration: number }> = {};

/** 不依赖 QueryClientProvider 的只读快照：给不便挂 provider 的列表读取已缓存收听进度。 */
export function usePodcastProgressSnapshot() {
  return useSyncExternalStore(
    (onStoreChange) => queryClient.getQueryCache().subscribe(onStoreChange),
    () =>
      queryClient.getQueryData<PodcastProgressResponse>(["podcastProgress"])
        ?.progress ?? EMPTY_PROGRESS,
  );
}

/** 全部播客单集的收听进度（issue #13）；mini 状态由播放器 store 乐观写回同一缓存。 */
export function usePodcastProgress() {
  return useQuery({
    queryKey: ["podcastProgress"],
    queryFn: getPodcastProgress,
    staleTime: 30_000,
  });
}