import { useState } from "react";
import { useTranslation } from "react-i18next";
import { ThumbsDown, ThumbsUp } from "lucide-react";
import { useSetInterested, useSetNotInterested } from "@/hooks/useEntries";
import { showToast } from "@/stores/toast-store";
import { cn } from "@/lib/utils";
import type { Entry } from "@/types/api";
import { FeedbackAdjustDialog } from "./FeedbackAdjustDialog";

/**
 * 条目行 / 卡片上的「感兴趣 / 不感兴趣」图标按钮。
 * 桌面端默认收起、悬停 / 聚焦卡片时浮现；移动端（< sm）常显可用。
 *
 * 点「不感兴趣」一键生效后出现带「撤销 / 调整」的提示条；「调整」打开反馈弹窗，
 * 把选中的标签 / 作者 / 订阅写成少看约束。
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
  const [bannerOpen, setBannerOpen] = useState(false);
  const [adjustOpen, setAdjustOpen] = useState(false);

  const handleInterested = () => {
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
  };

  const handleNotInterested = () => {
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
        onSuccess: () => setBannerOpen(value),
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
  };

  const handleUndo = () => {
    setNotInterested.mutate(
      { id: entry.id, value: false },
      {
        onSuccess: () => setBannerOpen(false),
        onError: () => showToast(t("entry.not_interested_failed")),
      },
    );
  };

  return (
    <>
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
            handleInterested();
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
            handleNotInterested();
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

      {bannerOpen && (
        <div
          data-testid="entry-feedback-banner"
          className="flex shrink-0 items-center gap-2 rounded-full border border-border/60 bg-secondary/40 px-2.5 py-1 text-xs text-muted-foreground"
          onClick={(event) => event.stopPropagation()}
        >
          <span className="whitespace-nowrap">{t("feedback.negative_banner")}</span>
          <button
            type="button"
            data-testid="feedback-undo"
            onClick={(event) => {
              event.stopPropagation();
              handleUndo();
            }}
            className="cursor-pointer text-primary underline-offset-2 hover:underline"
          >
            {t("feedback.undo")}
          </button>
          <button
            type="button"
            data-testid="feedback-adjust"
            onClick={(event) => {
              event.stopPropagation();
              setAdjustOpen(true);
            }}
            className="cursor-pointer text-primary underline-offset-2 hover:underline"
          >
            {t("feedback.adjust")}
          </button>
        </div>
      )}

      <FeedbackAdjustDialog
        entry={entry}
        open={adjustOpen}
        onOpenChange={setAdjustOpen}
      />
    </>
  );
}
