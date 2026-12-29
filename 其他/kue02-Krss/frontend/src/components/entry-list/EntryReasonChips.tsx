import { cn } from "@/lib/utils";
import type { RecommendationReason } from "@/types/api";

interface EntryReasonChipsProps {
  reasons?: RecommendationReason[];
  /** 容器追加类：推荐流统一顶行里用来放开宽度约束（min-w-0 max-w-full），让长理由在行内换行不溢出 */
  className?: string;
}

/** 理由最多 3 条；impact 只做克制的正/负/中性区分，不显示数字分数。 */
const MAX_REASONS = 3;

const impactTextClass: Record<
  RecommendationReason["impact"],
  string
> = {
  positive: "text-primary",
  negative: "text-muted-foreground",
  neutral: "text-muted-foreground",
};

/**
 * 推荐理由标签行（仅推荐视图由后端下发 `reasons`，普通视图为空、不渲染）。
 * 复用列表既有的次级底色与小号字，不新增配色体系。
 */
export function EntryReasonChips({ reasons, className }: EntryReasonChipsProps) {
  if (!reasons || reasons.length === 0) return null;
  const shown = reasons.slice(0, MAX_REASONS);
  return (
    <div
      data-testid="entry-reason-chips"
      className={cn(
        "flex select-none flex-wrap items-center gap-1 leading-5",
        className,
      )}
    >
      {shown.map((reason, index) => (
        <span
          key={`${reason.type}-${index}`}
          className={cn(
            "inline-flex items-center gap-1 rounded-full bg-secondary/60 px-1.5 py-0.5 text-[0.625rem] font-medium leading-none",
            impactTextClass[reason.impact] ?? "text-muted-foreground",
          )}
        >
          <span
            aria-hidden="true"
            className={cn(
              "size-1 rounded-full",
              reason.impact === "positive"
                ? "bg-primary"
                : reason.impact === "negative"
                  ? "bg-muted-foreground/60"
                  : "bg-muted-foreground/40",
            )}
          />
          {reason.label}
        </span>
      ))}
    </div>
  );
}
