import { useTranslation } from "react-i18next";
import { ThumbsDown, ThumbsUp } from "lucide-react";
import { useSetInterested, useSetNotInterested } from "@/hooks/useEntries";
import { showToast } from "@/stores/toast-store";
import { cn } from "@/lib/utils";
import type { Entry } from "@/types/api";

/**
 * 条目行 / 卡片上的「感兴趣 / 不感兴趣」图标按钮。
 * 桌面端默认收起、悬停 / 聚焦卡片时浮现；移动端（< sm）常显可用。
 */
export const entryFeedbackHoverClass =
  "sm:pointer-events-none sm:opacity-0 sm:transition-opacity sm:group-hover:pointer-events-auto sm:group-hover:opacity-100 sm:group-focus-within:pointer-events-auto sm:group-focus-within:opacity-100";

const buttonClass =
  "flex size-7 items-center justify-center rounded-full text-muted-foreground transition-colors duration-150 hover:bg-item-hover hover:text-foreground active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40";

/** 推荐流统一顶行（20px 行高）用的紧凑档：按钮 20px、图标 14px，与订阅图标 / 时间同一行不撑高 */
const compactButtonClass =
  "flex size-5 items-center justify-center rounded-full text-muted-foreground transition-colors duration-150 hover:bg-item-hover hover:text-foreground active:scale-95 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40";

interface EntryFeedbackButtonsProps {
  entry: Entry;
  className?: string;
  /** "sm"：紧凑档（20px 按钮 / 14px 图标），推荐流统一顶行用；默认 "md" 保持各视图原样 */
  size?: "md" | "sm";
  /** 乐观更新回调：给本地状态列表（如搜索结果）就地同步；失败时回滚为原状态。 */
  onOptimisticUpdate?: (id: string, patch: Partial<Entry>) => void;
}

export function EntryFeedbackButtons({
  entry,
  className,
  size = "md",
  onOptimisticUpdate,
}: EntryFeedbackButtonsProps) {
  const compact = size === "sm";
  const btnClass = compact ? compactButtonClass : buttonClass;
  const iconClass = compact ? "size-3.5" : "size-4";
  const { t } = useTranslation();
  const setInterested = useSetInterested();
  const setNotInterested = useSetNotInterested();

  return (
    <span
      data-testid="entry-feedback-actions"
      className={cn("flex shrink-0 items-center gap-0.5", className)}
      onClick={(event) => event.stopPropagation()}
    >
      <button
        type="button"
        data-testid="entry-interested-button"
        aria-label={
          entry.interested ? t("entry.interested_off") : t("entry.interested")
        }
        aria-pressed={Boolean(entry.interested)}
        title={entry.interested ? t("entry.interested_off") : t("entry.interested")}
        onClick={(event) => {
          event.stopPropagation();
          const value = !entry.interested;
          onOptimisticUpdate?.(
            entry.id,
            value
              ? { interested: true, notInterested: false, read: true }
              : { interested: false },
          );
          setInterested.mutate(
            { id: entry.id, value },
            {
              onError: () => {
                onOptimisticUpdate?.(entry.id, {
                  read: Boolean(entry.read),
                  interested: Boolean(entry.interested),
                  notInterested: Boolean(entry.notInterested),
                });
                showToast(t("entry.interested_failed"));
              },
            },
          );
        }}
        className={cn(
          btnClass,
          entry.interested && "text-emerald-600 dark:text-emerald-400",
        )}
      >
        <ThumbsUp
          className={cn(iconClass, entry.interested && "fill-current")}
        />
      </button>
      <button
        type="button"
        data-testid="entry-not-interested-button"
        aria-label={
          entry.notInterested
            ? t("entry.not_interested_off")
            : t("entry.not_interested")
        }
        aria-pressed={Boolean(entry.notInterested)}
        title={
          entry.notInterested
            ? t("entry.not_interested_off")
            : t("entry.not_interested")
        }
        onClick={(event) => {
          event.stopPropagation();
          const value = !entry.notInterested;
          onOptimisticUpdate?.(
            entry.id,
            value
              ? { notInterested: true, interested: false, read: true }
              : { notInterested: false },
          );
          setNotInterested.mutate(
            { id: entry.id, value },
            {
              onError: () => {
                onOptimisticUpdate?.(entry.id, {
                  read: Boolean(entry.read),
                  interested: Boolean(entry.interested),
                  notInterested: Boolean(entry.notInterested),
                });
                showToast(t("entry.not_interested_failed"));
              },
            },
          );
        }}
        className={cn(
          btnClass,
          entry.notInterested && "text-destructive",
        )}
      >
        <ThumbsDown
          className={cn(iconClass, entry.notInterested && "fill-current")}
        />
      </button>
    </span>
  );
}
