import type { SyntheticEvent } from "react";
import { useTranslation } from "react-i18next";
import { Chip } from "@heroui/react";
import {
  Tooltip,
  TooltipContent,
  TooltipTrigger,
} from "@/components/ui/tooltip";
import { useQualityStore } from "@/stores/quality-store";
import type { EntryQualityItem } from "@/types/settings";
import { cn } from "@/lib/utils";

/** 质量分 → HeroUI Chip 语义色：≥75 好（绿）/ 40–74 中（黄）/ <40 差（红）。 */
export type QualityTone = "success" | "warning" | "danger";
export function qualityTone(score: number): QualityTone {
  if (score >= 75) return "success";
  if (score >= 40) return "warning";
  return "danger";
}

/** 0–1 概率 / 0–100 百分数 → 一位小数的百分比文本。 */
function percent(value?: number): string | null {
  if (typeof value !== "number" || Number.isNaN(value)) return null;
  const raw = value <= 1 ? value * 100 : value;
  return String(Math.round(raw * 10) / 10);
}

/** 固定六类 → 分类定义 i18n key。 */
const CATEGORY_DEF_KEYS: Record<string, string> = {
  货真价实的干货: "entry.quality_cat_def_value",
  新闻资讯: "entry.quality_cat_def_news",
  教程: "entry.quality_cat_def_tutorial",
  评测: "entry.quality_cat_def_review",
  观点评论: "entry.quality_cat_def_opinion",
  推广软文: "entry.quality_cat_def_promo",
};

/** 悬浮分类标签：为什么归到这一类——定义 + 各选项概率 + 置信度。 */
function CategoryWhy({ item }: { item: EntryQualityItem }) {
  const { t } = useTranslation();
  const category = item.category?.trim() ?? "";
  const evidence = item.details?.categoryEvidence;
  const defKey = CATEGORY_DEF_KEYS[category];
  const probabilities = evidence?.probabilities
    ? Object.entries(evidence.probabilities)
        .filter((entry): entry is [string, number] => typeof entry[1] === "number")
        .sort((a, b) => b[1] - a[1])
    : [];
  const confidence = percent(evidence?.confidence);

  return (
    <div className="space-y-1.5 text-left">
      <div className="text-xs font-semibold">
        {t("entry.quality_cat_why_title", { category })}
      </div>
      {defKey ? (
        <div className="text-[11px] leading-relaxed text-muted-foreground">
          <span className="font-medium text-foreground/80">
            {t("entry.quality_cat_def_label")}
          </span>
          {t(defKey)}
        </div>
      ) : null}
      {probabilities.length > 0 ? (
        <div className="space-y-0.5 border-t border-border/50 pt-1.5">
          <div className="text-[11px] font-medium text-muted-foreground">
            {t("entry.quality_cat_probs")}
          </div>
          {probabilities.map(([name, value]) => (
            <div key={name} className="flex items-baseline justify-between gap-3 text-[11px]">
              <span className="text-muted-foreground">{name}</span>
              <span className="shrink-0 tabular-nums">{percent(value)}%</span>
            </div>
          ))}
        </div>
      ) : null}
      {confidence ? (
        <div className="text-[11px] text-muted-foreground">
          {t("entry.quality_cat_conf", { conf: confidence })}
        </div>
      ) : null}
      {!evidence ? (
        <div className="text-[11px] leading-relaxed text-muted-foreground">
          {t("entry.quality_cat_no_detail")}
        </div>
      ) : null}
    </div>
  );
}

/** 悬浮警示标签：为什么判疑似推广 / 标题党——判定标准 + 概率。 */
function FlagWhy({
  labelKey,
  defKey,
  evidence,
}: {
  labelKey: string;
  defKey: string;
  evidence?: { noul?: number; confidence?: number };
}) {
  const { t } = useTranslation();
  const prob = percent(evidence?.noul);
  const confidence = percent(evidence?.confidence);
  return (
    <div className="space-y-1.5 text-left">
      <div className="text-xs font-semibold">
        {t("entry.quality_flag_why_title", { label: t(labelKey) })}
      </div>
      <div className="text-[11px] leading-relaxed text-muted-foreground">
        <span className="font-medium text-foreground/80">
          {t("entry.quality_flag_def_label")}
        </span>
        {t(defKey)}
      </div>
      {prob ? (
        <div className="text-[11px] text-muted-foreground">
          {t("entry.quality_flag_prob", { prob })}
        </div>
      ) : null}
      {confidence ? (
        <div className="text-[11px] text-muted-foreground">
          {t("entry.quality_flag_conf", { conf: confidence })}
        </div>
      ) : null}
      {!evidence ? (
        <div className="text-[11px] leading-relaxed text-muted-foreground">
          {t("entry.quality_flag_no_detail")}
        </div>
      ) : null}
    </div>
  );
}

/** rubric 五个维度：key 与后端 qualityRubricDimensions 一致，labelKey 走 i18n。 */
const QUALITY_DIMENSIONS: { key: string; labelKey: string }[] = [
  { key: "value", labelKey: "entry.quality_dim_value" },
  { key: "originality", labelKey: "entry.quality_dim_originality" },
  { key: "relevance", labelKey: "entry.quality_dim_relevance" },
  { key: "readability", labelKey: "entry.quality_dim_readability" },
  { key: "promotion", labelKey: "entry.quality_dim_promotion" },
];

/**
 * 徽章嵌在可点卡片里：这一下既不能开详情，也不能触发卡片长按菜单 / 选中。
 * Chip 渲染成 <span>（默认），不会造成 <button> 嵌套。
 */
function stopCardInteraction(event: SyntheticEvent) {
  event.stopPropagation();
}

function WarningChip({
  labelKey,
  defKey,
  evidence,
}: {
  labelKey: string;
  defKey: string;
  evidence?: { noul?: number; confidence?: number };
}) {
  const { t } = useTranslation();
  return (
    <Tooltip>
      <TooltipTrigger asChild>
        <span className="inline-flex">
          <Chip size="sm" variant="soft" color="warning" className="h-5 px-2">
            <Chip.Label className="text-[11px] leading-[14px] font-medium">
              {t(labelKey)}
            </Chip.Label>
          </Chip>
        </span>
      </TooltipTrigger>
      <TooltipContent
        side="top"
        align="start"
        className="max-w-[320px] whitespace-normal rounded-xl px-3 py-2.5 text-left"
      >
        <FlagWhy labelKey={labelKey} defKey={defKey} evidence={evidence} />
      </TooltipContent>
    </Tooltip>
  );
}

/** 悬浮面板：逐维分 + 权重 + 合成公式 + 证据。 */
function QualityWhy({ item }: { item: EntryQualityItem }) {
  const { t } = useTranslation();
  const details = item.details;
  const dimensions = details?.dimensions ?? {};
  const weights = details?.weights ?? {};
  const max = details?.dimensionsMax ?? 4;
  const rows = QUALITY_DIMENSIONS.filter(
    (dim) => typeof dimensions[dim.key] === "number",
  );

  return (
    <div className="space-y-1.5 text-left">
      <div className="flex items-baseline justify-between gap-3">
        <span className="text-xs font-semibold">{t("entry.quality_why_title")}</span>
        <span className="text-sm font-semibold tabular-nums">
          {t("entry.quality_score", { score: item.quality })}
        </span>
      </div>
      {rows.length > 0 ? (
        <>
          <div className="space-y-0.5">
            {rows.map((dim) => (
              <div key={dim.key} className="flex items-baseline justify-between gap-3 text-[11px]">
                <span className="text-muted-foreground">{t(dim.labelKey)}</span>
                <span className="shrink-0 tabular-nums">
                  {dimensions[dim.key]}/{max}
                  {typeof weights[dim.key] === "number"
                    ? ` · ${t("entry.quality_why_weight", {
                        weight: Math.round((weights[dim.key] ?? 0) * 100),
                      })}`
                    : ""}
                </span>
              </div>
            ))}
          </div>
          <div className="border-t border-border/50 pt-1.5 text-[11px] leading-relaxed text-muted-foreground">
            {typeof details?.weighted === "number" ? (
              <div>{t("entry.quality_why_weighted", { score: details.weighted })}</div>
            ) : null}
            {typeof details?.overall === "number" ? (
              <div>{t("entry.quality_why_overall", { score: details.overall })}</div>
            ) : null}
            {details?.source === "overall-only" ? (
              <div>{t("entry.quality_why_overall_only")}</div>
            ) : typeof details?.final === "number" ? (
              <div>{t("entry.quality_why_final", { score: details.final })}</div>
            ) : null}
            {details?.reason ? <div className="mt-1">{details.reason}</div> : null}
          </div>
          {details?.evidence?.length ? (
            <div className="space-y-0.5 border-t border-border/50 pt-1.5">
              <div className="text-[11px] font-medium text-muted-foreground">
                {t("entry.quality_why_evidence")}
              </div>
              {details.evidence.slice(0, 3).map((quote, index) => (
                <div key={index} className="text-[11px] leading-snug text-foreground/80">
                  “{quote}”
                </div>
              ))}
            </div>
          ) : null}
        </>
      ) : (
        <div className="text-[11px] leading-relaxed text-muted-foreground">
          {t("entry.quality_why_none")}
        </div>
      )}
    </div>
  );
}

/**
 * 文章上的 AI 质量标记（issue #12 阶段二 B）：已打分才显示，未打分返回 null。
 * 质量分徽章（语义分档）+ 分类 Chip + 疑似推广 / 疑似标题党警示 Chip。
 * 悬浮质量分徽章 → 弹出「为什么是这个分」的分项依据。
 */
export function QualityBadges({
  entryId,
  className,
}: {
  entryId: string;
  className?: string;
}) {
  const { t } = useTranslation();
  const label = useQualityStore((state) => state.labels[entryId]);
  if (!label || label.error) return null;

  const category = label.category?.trim();
  return (
    <span
      data-entry-quality=""
      className={cn("inline-flex shrink-0 items-center gap-1", className)}
      onClick={stopCardInteraction}
      onPointerDown={stopCardInteraction}
      onTouchStart={stopCardInteraction}
    >
      <Tooltip>
        <TooltipTrigger asChild>
          <span className="inline-flex">
            <Chip
              size="sm"
              variant="soft"
              color={qualityTone(label.quality)}
              className="h-5 px-2"
            >
              <Chip.Label className="text-[11px] leading-[14px] font-medium tabular-nums">
                {t("entry.quality_score", { score: label.quality })}
              </Chip.Label>
            </Chip>
          </span>
        </TooltipTrigger>
        <TooltipContent
          side="top"
          align="start"
          className="max-w-[340px] whitespace-normal rounded-xl px-3 py-2.5 text-left"
        >
          <QualityWhy item={label} />
        </TooltipContent>
      </Tooltip>
      {category ? (
        <Tooltip>
          <TooltipTrigger asChild>
            <span className="inline-flex">
              <Chip size="sm" variant="soft" color="default" className="h-5 px-2">
                <Chip.Label className="text-[11px] leading-[14px] font-medium">
                  {category}
                </Chip.Label>
              </Chip>
            </span>
          </TooltipTrigger>
          <TooltipContent
            side="top"
            align="start"
            className="max-w-[320px] whitespace-normal rounded-xl px-3 py-2.5 text-left"
          >
            <CategoryWhy item={label} />
          </TooltipContent>
        </Tooltip>
      ) : null}
      {label.isAd ? (
        <WarningChip
          labelKey="entry.quality_ad"
          defKey="entry.quality_ad_def"
          evidence={label.details?.adEvidence}
        />
      ) : null}
      {label.isClickbait ? (
        <WarningChip
          labelKey="entry.quality_clickbait"
          defKey="entry.quality_clickbait_def"
          evidence={label.details?.clickbaitEvidence}
        />
      ) : null}
    </span>
  );
}
