import { useEffect, useRef } from "react";
import { CommentRow } from "./CommentItem";
import { CommentReplies } from "./CommentReplies";
import { CommentErrorState } from "./CommentErrorState";
import type { CommentError, CommentItem as CommentItemType } from "./comments.types";

interface CommentListProps {
  entryId: string;
  items: CommentItemType[];
  sort?: string;
  loadingMore: boolean;
  loadMoreError: CommentError | null;
  onLoadMore: () => void;
  onRetryLoadMore: () => void;
  /** 真正的滚动容器；传入后自动加载哨兵以其为 IntersectionObserver root（内嵌阅读模式时不依赖视口）。 */
  scrollNode?: HTMLElement | null;
}

/** 未显式传 scrollNode 时，向上找最近的滚动容器作为哨兵 IO root。 */
function findScrollableAncestor(node: HTMLElement): HTMLElement | null {
  let parent = node.parentElement;
  while (parent) {
    const overflowY = getComputedStyle(parent).overflowY;
    if (overflowY === "auto" || overflowY === "scroll" || overflowY === "overlay") {
      return parent;
    }
    parent = parent.parentElement;
  }
  return null;
}

export function CommentList({
  entryId,
  items,
  sort,
  loadingMore,
  loadMoreError,
  onLoadMore,
  onRetryLoadMore,
  scrollNode,
}: CommentListProps) {
  const sentinelRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const sentinel = sentinelRef.current;
    if (!sentinel || typeof IntersectionObserver === "undefined") return;
    // 内嵌阅读模式下滚动发生在内层滚动容器里，root 必须绑定该容器；
    // 否则仅按视口判断，哨兵可能永远不相交或提前触发。
    const root = scrollNode ?? findScrollableAncestor(sentinel);
    if (root && !root.contains(sentinel)) return;
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries.some((entry) => entry.isIntersecting)) onLoadMore();
      },
      { root, rootMargin: "120px 0px" },
    );
    observer.observe(sentinel);
    return () => observer.disconnect();
  }, [onLoadMore, scrollNode]);

  return (
    <div className="mt-3">
      <ul className="divide-y divide-border/60">
        {items.map((item) => (
          <CommentRow
            key={item.id}
            item={item}
            replies={<CommentReplies entryId={entryId} root={item} sort={sort} />}
          />
        ))}
      </ul>

      <div ref={sentinelRef} aria-hidden="true" className="h-px" />

      {loadingMore && (
        <div aria-hidden="true" className="space-y-2.5 py-3">
          <div className="h-3 w-2/3 rounded-md bg-secondary/60" />
        </div>
      )}
      {loadMoreError && (
        <CommentErrorState compact error={loadMoreError} onRetry={onRetryLoadMore} />
      )}
    </div>
  );
}
