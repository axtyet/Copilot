import { useTranslation } from "react-i18next";
import { ChevronDown, ChevronUp, LoaderCircle } from "lucide-react";
import type { Entry, Feed } from "@/types/api";
import { cn } from "@/lib/utils";
import { EntryRuleBadge } from "./EntryRuleBadge";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "./EntryFeedbackButtons";

interface FoldedEntriesFooterProps {
  count: number;
  open: boolean;
  onToggle: () => void;
  entries: Entry[];
  loading?: boolean;
  feeds: Map<string, Feed>;
  selectedEntryId: string | null;
  onSelectEntry: (entryId: string) => void;
}

/**
 * 列表底部「查看折叠 (N)」+ 展开后的折叠条目清单。
 *
 * 折叠条目默认不出现在主列表（和静音同口径），但不像静音是另一个回看视图：
 * 它在当前视图最底部就能点出来，每条直接标出「已折叠 · 规则「XXX」」。
 */
export function FoldedEntriesFooter({
  count,
  open,
  onToggle,
  entries,
  loading = false,
  feeds,
  selectedEntryId,
  onSelectEntry,
}: FoldedEntriesFooterProps) {
  const { t } = useTranslation();

  // 折叠条数为 0 时整段不渲染（不留禁用态按钮）；调用方也在 count>0 时才挂本组件。
  if (count <= 0) return null;

  return (
    <div className="mx-auto mb-3 mt-1 w-full max-w-[clamp(45ch,60vw,65ch)] px-2">
      <button
        type="button"
        data-testid="folded-entries-toggle"
        aria-expanded={open}
        aria-controls="folded-entries-panel"
        disabled={count === 0 && !open}
        onClick={onToggle}
        className="flex h-[35px] w-full items-center justify-center gap-1.5 rounded-[10px] border border-border bg-transparent px-3 text-[13px] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground disabled:cursor-default disabled:opacity-50 disabled:hover:bg-transparent disabled:hover:text-muted-foreground"
      >
        {open ? (
          <ChevronUp className="size-4 shrink-0" />
        ) : (
          <ChevronDown className="size-4 shrink-0" />
        )}
        {open
          ? t("entry.folded_entries_close", { count })
          : t("entry.folded_entries_open", { count })}
      </button>

      {open && (
        <div
          id="folded-entries-panel"
          data-testid="folded-entries-panel"
          className="mt-2 overflow-hidden rounded-[10px] border border-border/70 bg-card"
        >
          {loading ? (
            <div className="flex items-center justify-center gap-2 px-3 py-4 text-xs text-muted-foreground">
              <LoaderCircle className="size-4 animate-spin" />
              {t("entry.loading")}
            </div>
          ) : entries.length === 0 ? (
            <div className="px-3 py-4 text-center text-xs text-muted-foreground">
              {t("entry.folded_entries_empty")}
            </div>
          ) : (
            <ul className="divide-y divide-border/60">
              {entries.map((entry) => {
                const feed = feeds.get(entry.feedId);
                const active = entry.id === selectedEntryId;
                return (
                  <li
                    key={entry.id}
                    className={cn(
                      "group flex items-start gap-1 transition-colors duration-150 hover:bg-item-hover",
                      active && "bg-item-hover",
                    )}
                  >
                    <button
                      type="button"
                      data-testid="folded-entry-row"
                      data-entry-id={entry.id}
                      onClick={() => onSelectEntry(entry.id)}
                      className="flex min-w-0 flex-1 flex-col gap-1 px-3 py-2.5 text-left"
                    >
                      <span
                        className={cn(
                          "line-clamp-2 text-[13px] font-semibold leading-5 wrap-anywhere",
                          active ? "text-foreground" : "text-muted-foreground",
                        )}
                      >
                        {entry.title || t("entry.untitled")}
                      </span>
                      <span className="flex min-w-0 flex-wrap items-center gap-x-2 gap-y-1 text-[11px] text-muted-foreground">
                        <EntryRuleBadge kind="folded" filterId={entry.filterId} />
                        <span className="min-w-0 truncate">
                          {feed?.title || t("entry.unknown_feed")}
                        </span>
                        {entry.publishedAt && (
                          <span className="shrink-0 tabular-nums opacity-80">
                            {new Date(entry.publishedAt).toLocaleDateString()}
                          </span>
                        )}
                      </span>
                    </button>
                    <EntryFeedbackButtons
                      entry={entry}
                      className={cn(
                        "mr-2 mt-2.5 self-start",
                        entryFeedbackHoverClass,
                      )}
                    />
                  </li>
                );
              })}
            </ul>
          )}
        </div>
      )}
    </div>
  );
}
