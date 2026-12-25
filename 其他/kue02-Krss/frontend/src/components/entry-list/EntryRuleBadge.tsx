import { useTranslation } from "react-i18next";
import { useFilters } from "@/hooks/useFilters";
import { cn } from "@/lib/utils";

interface EntryRuleBadgeProps {
  /** muted = 已静音；folded = 已折叠（两条动作都由规则写入，filterId 指回触发规则） */
  kind: "muted" | "folded";
  filterId?: string;
  className?: string;
}

/**
 * 规则状态细标签：直接把触发规则的名称写在条目上（不再只藏在 tooltip 里）。
 * 例：已静音 · 规则「静音推广」/ 已折叠 · 规则「折叠广告」；没有归属规则时只显示「已静音 / 已折叠」。
 */
export function EntryRuleBadge({ kind, filterId, className }: EntryRuleBadgeProps) {
  const { t } = useTranslation();
  const { data: filters } = useFilters();
  const rule = filterId
    ? filters?.find((item) => item.id === filterId)
    : undefined;

  const baseKey =
    kind === "muted" ? "automation.muted_badge" : "automation.folded_badge";
  const titleKey = rule
    ? kind === "muted"
      ? "automation.muted_by"
      : "automation.folded_by"
    : filterId
      ? kind === "muted"
        ? "automation.muted_unknown_rule"
        : "automation.folded_unknown_rule"
      : baseKey;

  return (
    <span
      title={
        rule
          ? t(titleKey, { name: rule.name })
          : t(titleKey)
      }
      data-entry-rule-badge={kind}
      className={cn(
        "inline-flex max-w-full shrink-0 items-center rounded-[3px] border border-border/60 bg-secondary/40 px-1 py-px text-[10px] font-medium leading-4 text-muted-foreground",
        className,
      )}
    >
      <span className="shrink-0">{t(baseKey)}</span>
      {rule && (
        <span className="min-w-0 truncate">
          {" · "}
          {t("automation.rule_name", { name: rule.name })}
        </span>
      )}
    </span>
  );
}
