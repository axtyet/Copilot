import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Inbox, RotateCcw, Radar } from "lucide-react";
import { useFeeds } from "@/hooks/useFeeds";
import { useMarkAsRead } from "@/hooks/useEntries";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { formatRelativeTime } from "@/lib/date-utils";
import { cn } from "@/lib/utils";
import { useSimilarViewStore } from "@/stores/similar-view-store";
import type { ReactNode, RefObject } from "react";
import type { Entry, ListViewType } from "@/types/api";
import type { SelectionType } from "@/hooks/useSelection";

interface SimilarEntriesPaneProps {
  selection: SelectionType;
  selectedEntryId: string | null;
  onSelectEntry: (entryId: string) => void;
  contentType: ListViewType;
  isMobile?: boolean;
  unreadOnly: boolean;
  /** 合列（内嵌正文）布局：点开相似结果后在该行后渲染正文，与普通列表行为一致。 */
  renderInlineContent?: (
    scrollRef: RefObject<HTMLDivElement | null>,
    options: { headerStickyTop: string; paneAtTop: boolean },
  ) => ReactNode;
}

/**
 * 「找相似」整列表替换视图（issue #23）：
 * 顶部锚点横幅（与哪篇相似 + 返回原列表）→ 相似条目列表（带相似度百分比）。
 * 结果可点开继续找相似（链式）；侧栏/搜索切换范围时自动退回普通列表。
 */
export function SimilarEntriesPane({
  selection,
  selectedEntryId,
  onSelectEntry,
  contentType,
  isMobile,
  unreadOnly,
  renderInlineContent,
}: SimilarEntriesPaneProps) {
  const { t } = useTranslation();
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const { data: feeds } = useFeeds();
  const { mutate: markAsRead } = useMarkAsRead();
  const anchor = useSimilarViewStore((state) => state.anchor);
  const entries = useSimilarViewStore((state) => state.entries);
  const chainDepth = useSimilarViewStore((state) => state.chainDepth);
  const reset = useSimilarViewStore((state) => state.reset);
  // 点击条目后乐观标记已读（列表条目不订阅 entries 列表缓存，等后端 refetch 前先给即时反馈）。
  const [locallyRead, setLocallyRead] = useState<Set<string>>(() => new Set());
  const anchorId = anchor?.id;
  useEffect(() => {
    setLocallyRead(new Set());
  }, [anchorId]);

  const feedById = useMemo(() => {
    const map = new Map<string, { title: string; iconPath?: string }>();
    for (const feed of feeds ?? []) {
      map.set(feed.id, { title: feed.title, iconPath: feed.iconPath });
    }
    return map;
  }, [feeds]);

  /** 进入时的列表范围指纹；侧栏切换订阅/分类/星标/未读/内容类型时退出相似态。 */
  const scopeKey = useMemo(
    () =>
      JSON.stringify([
        selection.type,
        selection.type === "feed"
          ? selection.feedId
          : selection.type === "folder"
            ? selection.folderId
            : "",
        Boolean(selection.starred),
        Boolean(selection.starredAll),
        contentType,
        unreadOnly,
      ]),
    [selection, contentType, unreadOnly],
  );
  const initialScopeRef = useRef(scopeKey);
  useEffect(() => {
    if (scopeKey !== initialScopeRef.current) reset();
  }, [scopeKey, reset]);

  const openEntry = (entry: Entry) => {
    if (!entry.read) {
      setLocallyRead((prev) => {
        if (prev.has(entry.id)) return prev;
        const next = new Set(prev);
        next.add(entry.id);
        return next;
      });
      markAsRead({ id: entry.id, read: true });
    }
    onSelectEntry(entry.id);
  };

  return (
    <div
      className={cn(
        "flex min-h-0 flex-col",
        isMobile ? "min-h-[var(--app-dvh)]" : "h-full",
      )}
    >
      {/* 锚点横幅：一条发丝线分隔，不套卡片 */}
      <div className="sticky top-0 z-20 border-b border-border/60 bg-background/95 px-4 py-3 backdrop-blur-sm">
        <div className="flex items-start gap-2.5">
          <span className="mt-0.5 flex size-7 shrink-0 items-center justify-center rounded-full bg-secondary/70 text-muted-foreground">
            <Radar className="size-4" aria-hidden="true" />
          </span>
          <div className="min-w-0 flex-1">
            <div className="flex items-center gap-1.5 text-[11px] font-medium uppercase tracking-wide text-muted-foreground">
              <span>{t("similar_view.kicker")}</span>
              {chainDepth > 1 ? (
                <span className="rounded-full bg-secondary/70 px-1.5 py-px text-[10px] normal-case tabular-nums text-muted-foreground">
                  {t("similar_view.chain_depth", { depth: chainDepth })}
                </span>
              ) : null}
            </div>
            <div className="mt-0.5 line-clamp-2 text-sm font-semibold leading-snug text-foreground">
              {t("similar_view.anchor_title", {
                title: anchor?.title?.trim() || t("entry.untitled"),
              })}
            </div>
          </div>
          <button
            type="button"
            onClick={reset}
            className={cn(
              "flex shrink-0 items-center gap-1.5 rounded-full border border-border/70 px-3 py-1.5 text-xs font-medium text-foreground transition-colors hover:bg-item-hover focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
              isMobile && "min-h-11 px-4",
            )}
          >
            <RotateCcw className="size-3.5" aria-hidden="true" />
            <span>{t("similar_view.reset")}</span>
          </button>
        </div>
        <div className="mt-2 flex items-center gap-2 pl-[38px] text-xs text-muted-foreground">
          <span className="tabular-nums">
            {t("similar_view.count", { count: entries.length })}
          </span>
          <span aria-hidden="true">·</span>
          <span>{t("similar_view.chain_hint")}</span>
        </div>
      </div>

      {entries.length === 0 ? (
        <div className="flex flex-1 flex-col items-center justify-center gap-2 px-6 py-16 text-center text-muted-foreground">
          <Inbox className="size-12 opacity-50" strokeWidth={1.5} aria-hidden="true" />
          <p className="text-sm font-medium text-foreground/80">
            {t("similar_view.empty_title")}
          </p>
          <p className="max-w-[34ch] text-xs leading-relaxed opacity-80">
            {t("similar_view.empty_hint")}
          </p>
        </div>
      ) : (
        <div ref={scrollRef} className="min-h-0 flex-1 overflow-y-auto px-2 py-2">
          <div className="flex flex-col gap-0.5">
            {entries.map((entry) => {
              const selected = selectedEntryId === entry.id;
              const feed = feedById.get(entry.feedId);
              const similarity =
                typeof entry.similarity === "number"
                  ? Math.max(0, Math.min(1, entry.similarity))
                  : null;
              return (
                <Fragment key={entry.id}>
                  <button
                    type="button"
                    onClick={() => openEntry(entry)}
                    data-entry-id={entry.id}
                    className={cn(
                      "group flex w-full flex-col gap-1 rounded-xl px-3 py-2.5 text-left transition-colors focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
                      isMobile && "min-h-11",
                      selected ? "bg-item-hover" : "hover:bg-item-hover/60",
                    )}
                  >
                    <div className="flex items-center gap-1.5 text-xs text-muted-foreground">
                      <FeedAvatar
                        iconPath={feed?.iconPath}
                        size={18}
                        rounded="circle"
                      />
                      <span className="min-w-0 truncate">{feed?.title ?? ""}</span>
                      {entry.publishedAt ? (
                        <>
                          <span aria-hidden="true">·</span>
                          <span className="shrink-0">
                            {formatRelativeTime(entry.publishedAt, t)}
                          </span>
                        </>
                      ) : null}
                      {similarity !== null ? (
                        <span
                          className="ml-auto shrink-0 rounded-full bg-secondary/70 px-2 py-0.5 text-[11px] font-medium tabular-nums text-foreground/80"
                          title={t("similar_view.similarity_title")}
                        >
                          {t("similar_view.similarity", {
                            percent: Math.round(similarity * 100),
                          })}
                        </span>
                      ) : null}
                    </div>
                    <div
                      className={cn(
                        "line-clamp-2 text-sm leading-snug",
                        entry.read || locallyRead.has(entry.id)
                          ? "text-muted-foreground"
                          : "font-semibold text-foreground",
                      )}
                    >
                      {entry.title?.trim() || entry.url || entry.id}
                    </div>
                    {entry.snippet ? (
                      <div className="line-clamp-2 text-xs leading-relaxed text-muted-foreground">
                        {entry.snippet}
                      </div>
                    ) : null}
                  </button>
                  {selected && renderInlineContent ? (
                    <div data-testid="inline-article-pane" className="w-full bg-card">
                      {renderInlineContent(scrollRef, {
                        headerStickyTop: "top-0",
                        paneAtTop: false,
                      })}
                    </div>
                  ) : null}
                </Fragment>
              );
            })}
          </div>
        </div>
      )}
    </div>
  );
}
