import { useQuery } from "@tanstack/react-query";
import { getPodcastProgress } from "@/api";

/** 全部播客单集的收听进度（issue #13）；mini 状态由播放器 store 乐观写回同一缓存。 */
export function usePodcastProgress() {
  return useQuery({
    queryKey: ["podcastProgress"],
    queryFn: getPodcastProgress,
    staleTime: 30_000,
  });
}