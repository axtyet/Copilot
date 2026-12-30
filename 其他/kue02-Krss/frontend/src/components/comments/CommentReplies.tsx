import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { fetchEntryCommentReplies } from "./comments-api";
import { ReplyIcon } from "./comments-icons";
import { CommentRow } from "./CommentItem";
import { CommentErrorState } from "./CommentErrorState";
import type { CommentError, CommentItem as CommentItemType } from "./comments.types";

interface CommentRepliesProps {
  entryId: string;
  root: CommentItemType;
  sort?: string;
}

/** 楼中楼：展开按需拉第一页，后续按 nextCursor 加载更多；失败保留已加载回复。 */
export function CommentReplies({ entryId, root, sort }: CommentRepliesProps) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);
  const [loadingFirst, setLoadingFirst] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [items, setItems] = useState<CommentItemType[]>([]);
  const [nextCursor, setNextCursor] = useState<string | undefined>(root.repliesCursor);
  const [hasMore, setHasMore] = useState(false);
  const [error, setError] = useState<CommentError | null>(null);
  const seqRef = useRef(0);
  const controllerRef = useRef<AbortController | null>(null);

  const hasReplyEntry =
    typeof root.replyCount === "number" && root.replyCount > 0
      ? true
      : Boolean(root.repliesCursor);

  useEffect(() => {
    return () => {
      controllerRef.current?.abort();
    };
  }, []);

  const loadReplies = async (cursor?: string) => {
    const seq = ++seqRef.current;
    controllerRef.current?.abort();
    const controller = new AbortController();
    controllerRef.current = controller;
    // 首次展开时 items 为空（首请求可能已带顶层 repliesCursor），按「有没有已加载回复」区分首屏 / 加载更多。
    const isFirst = items.length === 0;
    if (isFirst) setLoadingFirst(true);
    else setLoadingMore(true);
    setError(null);
    try {
      const res = await fetchEntryCommentReplies(entryId, root.id, {
        sort,
        cursor: cursor ?? root.repliesCursor,
        signal: controller.signal,
      });
      if (seq !== seqRef.current) return;
      if (isFirst) setItems(res.items);
      else setItems((prev) => [...prev, ...res.items]);
      setNextCursor(res.nextCursor);
      setHasMore(res.hasMore);
      if (res.error) setError(res.error);
    } catch {
      if (seq !== seqRef.current || controller.signal.aborted) return;
      setError({ kind: "network", message: "", retryable: true });
      if (isFirst) setItems([]);
    } finally {
      if (seq === seqRef.current) {
        setLoadingFirst(false);
        setLoadingMore(false);
      }
    }
  };

  if (!hasReplyEntry) return null;

  const toggleOpen = () => {
    if (open) {
      setOpen(false);
      return;
    }
    setOpen(true);
    if (items.length === 0 && !error) void loadReplies();
  };

  const replyLabel = open
    ? t("comments.hide_replies")
    : typeof root.replyCount === "number" && root.replyCount > 0
      ? t("comments.view_replies", { count: root.replyCount })
      : t("comments.view_replies_plain");

  return (
    <div className="mt-1">
      <Button
        size="sm"
        variant="ghost"
        onPress={toggleOpen}
        isDisabled={loadingFirst}
        className="h-7 gap-1.5 rounded-lg px-2 text-xs text-muted-foreground hover:text-foreground"
      >
        <ReplyIcon className="size-3.5" />
        {loadingFirst ? t("comments.loading_replies") : replyLabel}
      </Button>

      {open && (
        <div className="mt-2 space-y-2.5 border-l border-border/60 pl-3 sm:pl-4">
          {loadingFirst && items.length === 0 ? (
            <div aria-hidden="true" className="space-y-2.5 py-2">
              <div className="h-3 w-2/3 rounded-md bg-secondary/60" />
              <div className="h-3 w-1/2 rounded-md bg-secondary/60" />
            </div>
          ) : (
            items.map((reply) => <CommentRow key={reply.id} item={reply} avatarSize={28} />)
          )}

          {error && (
            <CommentErrorState
              compact
              error={error}
              onRetry={() => void loadReplies(nextCursor)}
            />
          )}

          {!loadingMore && hasMore && !error && (
            <Button
              size="sm"
              variant="ghost"
              onPress={() => void loadReplies(nextCursor)}
              className="h-7 rounded-lg px-2 text-xs"
            >
              {t("comments.load_more_replies")}
            </Button>
          )}
          {loadingMore && (
            <p className="text-xs text-muted-foreground">{t("comments.loading_more")}</p>
          )}
        </div>
      )}
    </div>
  );
}
