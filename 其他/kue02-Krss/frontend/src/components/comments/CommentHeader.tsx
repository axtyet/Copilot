import { useTranslation } from "react-i18next";
import { SegmentedControl } from "@/components/ui/segmented-control";

const SORT_LABEL_KEY: Record<string, string> = {
  hot: "comments.sort_hot",
  new: "comments.sort_new",
};

interface CommentHeaderProps {
  total?: number;
  providerLabel?: string;
  sorts: string[];
  activeSort: string;
  onSortChange: (sort: string) => void;
}

export function CommentHeader({
  total,
  providerLabel,
  sorts,
  activeSort,
  onSortChange,
}: CommentHeaderProps) {
  const { t, i18n } = useTranslation();
  const visibleSorts = sorts.filter((sort) => sort === "hot" || sort === "new");
  const countLabel =
    typeof total === "number" && total > 0
      ? new Intl.NumberFormat(i18n?.language || "zh-CN").format(total)
      : undefined;
  return (
    <div className="flex flex-wrap items-center gap-x-3 gap-y-2">
      <h2 className="text-base font-semibold text-foreground">
        {countLabel ? t("comments.title_with_count", { count: countLabel }) : t("comments.title")}
        {providerLabel ? (
          <span className="ml-2 text-xs font-normal text-muted-foreground">
            {providerLabel}
          </span>
        ) : null}
      </h2>
      <div className="ml-auto flex flex-wrap items-center gap-2">
        {visibleSorts.length > 1 && (
          <SegmentedControl
            value={activeSort}
            onValueChange={onSortChange}
            ariaLabel={t("comments.title")}
            options={visibleSorts.map((sort) => ({
              value: sort,
              label: t(SORT_LABEL_KEY[sort] ?? "comments.sort_hot"),
            }))}
          />
        )}
      </div>
    </div>
  );
}
