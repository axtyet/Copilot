import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { PluginPanel } from "@/plugins/PluginPanel";
import { fetchEntryComments } from "./comments-api";
import type {
  CommentError,
  CommentItem,
  CommentProviderMeta,
  CommentsResult,
} from "./comments.types";
import { CommentHeader } from "./CommentHeader";
import { CommentList } from "./CommentList";
import { CommentSkeleton } from "./CommentSkeleton";
import { CommentEmptyState } from "./CommentEmptyState";
import { CommentErrorState } from "./CommentErrorState";

type Status = "loading" | "ready" | "empty" | "error" | "unavailable";

/** 挂载点传给评论区的条目身份，与 `PluginPanelEntry` 结构一致。 */
export interface CommentSlotEntry {
  id: string;
  title?: string;
  url?: string;
  feedId?: string;
  contentType?: string;
}

interface EntryCommentsProps {
  entry: CommentSlotEntry;
  scrollNode?: HTMLElement | null;
  /** 宿主评论 provider 未命中 / 接口不可用时回落的旧 iframe 兼容通道 */
  legacyFallback?: ReactNode;
}

export function EntryComments({
  entry,
  scrollNode,
  legacyFallback,
}: EntryCommentsProps) {
  const [status, setStatus] = useState<Status>("loading");
  const [provider, setProvider] = useState<CommentProviderMeta | undefined>();
  const [sorts, setSorts] = useState<string[]>([]);
  const [activeSort, setActiveSort] = useState<string>("hot");
  const [total, setTotal] = useState<number | undefined>();
  const [items, setItems] = useState<CommentItem[]>([]);
  const [nextCursor, setNextCursor] = useState<string | undefined>();
  const [hasMore, setHasMore] = useState(false);
  const [error, setError] = useState<CommentError | undefined>();
  const [loadingMore, setLoadingMore] = useState(false);
  const [loadMoreError, setLoadMoreError] = useState<CommentError | null>(null);
  const [reloading, setReloading] = useState(false);

  const seqRef = useRef(0);
  const controllerRef = useRef<AbortController | null>(null);

  const applyResult = useCallback((res: CommentsResult, append: boolean) => {
    if (!res.available) {
      setStatus("unavailable");
      setReloading(false);
      return;
    }
    setProvider(res.provider);
    setSorts(res.sorts ?? []);
    setTotal(res.total);
    if (res.error) {
      setError(res.error);
      setItems([]);
      setHasMore(false);
      setStatus("error");
      setReloading(false);
      return;
    }
    setError(undefined);
    setItems((prev) => (append ? [...prev, ...res.items] : res.items));
    setNextCursor(res.nextCursor);
    setHasMore(res.hasMore);
    setStatus(res.items.length === 0 ? "empty" : "ready");
    setReloading(false);
  }, []);

  const loadFirstPage = useCallback(
    async (sort?: string) => {
      const seq = ++seqRef.current;
      controllerRef.current?.abort();
      const controller = new AbortController();
      controllerRef.current = controller;
      setReloading(true);
      setLoadMoreError(null);
      try {
        const res = await fetchEntryComments(entry.id, {
          sort,
          signal: controller.signal,
        });
        if (seq !== seqRef.current) return;
        applyResult(res, false);
      } catch {
        if (seq !== seqRef.current || controller.signal.aborted) return;
        // 宿主接口不可用（网络 / 5xx）→ 回落旧 iframe 兼容通道
        setStatus("unavailable");
        setReloading(false);
      }
    },
    [entry.id, applyResult],
  );

  // 切条目：重置全部状态、丢弃旧响应；卸载 / 切条目时 abort 在途请求。
  useEffect(() => {
    setStatus("loading");
    setItems([]);
    setError(undefined);
    setLoadMoreError(null);
    setHasMore(false);
    setNextCursor(undefined);
    setActiveSort("hot");
    setReloading(false);
    void loadFirstPage();
    return () => controllerRef.current?.abort();
  }, [loadFirstPage]);

  const handleSortChange = (sort: string) => {
    setActiveSort(sort);
    void loadFirstPage(sort);
  };

  const loadMore = useCallback(async (retrying = false) => {
    // 自动分页在失败后暂停（等用户点重试），重试时允许越过 loadMoreError 闸门。
    if (loadingMore || !hasMore) return;
    if (loadMoreError && !retrying) return;
    const seq = ++seqRef.current;
    controllerRef.current?.abort();
    const controller = new AbortController();
    controllerRef.current = controller;
    setLoadingMore(true);
    setLoadMoreError(null);
    try {
      const res = await fetchEntryComments(entry.id, {
        sort: activeSort,
        cursor: nextCursor,
        signal: controller.signal,
      });
      if (seq !== seqRef.current) return;
      if (res.error) {
        // 分页失败只记错误，保留已加载列表与游标 / hasMore，重试从原游标继续。
        setLoadMoreError(res.error);
        return;
      }
      setItems((prev) => [...prev, ...res.items]);
      setNextCursor(res.nextCursor);
      setHasMore(res.hasMore);
    } catch {
      if (seq !== seqRef.current || controller.signal.aborted) return;
      setLoadMoreError({ kind: "network", message: "", retryable: true });
    } finally {
      if (seq === seqRef.current) setLoadingMore(false);
    }
  }, [entry.id, activeSort, nextCursor, hasMore, loadingMore, loadMoreError]);

  if (status === "unavailable") {
    return <>{legacyFallback}</>;
  }

  return (
    <section
      data-slot="entry.comments"
      className="mt-6 rounded-xl border border-border/60 bg-card/50 p-4"
    >
      {status === "loading" && items.length === 0 && <CommentSkeleton />}
      {status === "error" && (
        <CommentErrorState error={error} onRetry={() => void loadFirstPage(activeSort)} />
      )}
      {status === "empty" && <CommentEmptyState />}
      {status === "ready" && (
        <>
          <CommentHeader
            total={total}
            providerLabel={provider?.label}
            sorts={sorts}
            activeSort={activeSort}
            onSortChange={handleSortChange}
          />
          <CommentList
            scrollNode={scrollNode}
            entryId={entry.id}
            items={items}
            sort={activeSort}
            loadingMore={loadingMore}
            loadMoreError={loadMoreError}
            onLoadMore={() => void loadMore()}
            onRetryLoadMore={() => void loadMore(true)}
          />
        </>
      )}
      {reloading && items.length > 0 && (
        <div aria-hidden="true" className="mt-3 space-y-2.5 border-t border-border/60 pt-3">
          <div className="h-3 w-2/3 rounded-md bg-secondary/60" />
        </div>
      )}
    </section>
  );
}

/**
 * 挂载槽位：优先渲染宿主内置评论区；provider 未命中 / 接口不可用时由
 * `EntryComments` 回落旧 `PluginPanel` iframe 通道；两者都无则整块不渲染。
 */
export function EntryCommentSlot({
  entry,
  scrollNode,
}: {
  entry: CommentSlotEntry;
  scrollNode?: HTMLElement | null;
}) {
  return (
    <EntryComments
      entry={entry}
      scrollNode={scrollNode ?? null}
      legacyFallback={<PluginPanel surface="entry.detail.footer" entry={entry} />}
    />
  );
}
