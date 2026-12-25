import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { useUpdateFeedsOverrides } from "@/hooks/useFeeds";
import { cn } from "@/lib/utils";

interface FolderOverridesDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
  folderName?: string;
  /** 这个分类下的订阅 id */
  feedIds: string[];
}

/** 通用分段选择行：任意档位，用严格相等高亮。窄屏时换行，按钮不折行 */
function SegmentedRow<T extends string>({
  label,
  value,
  options,
  onChange,
}: {
  label: string;
  value: T;
  options: { value: T; label: string }[];
  onChange: (value: T) => void;
}) {
  return (
    <div className="flex flex-wrap items-center justify-between gap-x-3 gap-y-1.5">
      <span className="text-sm text-foreground">{label}</span>
      <div className="flex shrink-0 gap-1 rounded-full border border-border p-0.5">
        {options.map((option) => (
          <button
            key={option.value}
            type="button"
            onClick={() => onChange(option.value)}
            className={cn(
              "whitespace-nowrap rounded-full px-2.5 py-0.5 text-xs transition-colors duration-200",
              option.value === value
                ? "bg-item-active text-foreground"
                : "text-muted-foreground hover:text-foreground",
            )}
          >
            {option.label}
          </button>
        ))}
      </div>
    </div>
  );
}

/** AI 覆盖行的选择值（keep = 请求里不带该字段，后端保持原值；null = 跟随全局；true/false = 覆盖） */
type AiChoice = "keep" | "global" | "on" | "off";
/** R18 行的选择值（keep = 请求里不带该字段，后端保持原值） */
type R18Choice = "keep" | "on" | "off";
/** 代理行的选择值（keep = 不调用代理接口） */
type ProxyChoice = "keep" | "inherit" | "proxy" | "direct";

/** AI 覆盖行：不修改 / 跟随全局 / 开 / 关（正文打开方式的「开/关」显示成「阅读模式/原文」） */
function AiOverrideRow({
  label,
  value,
  onChange,
  onLabel,
  offLabel,
}: {
  label: string;
  value: AiChoice;
  onChange: (value: AiChoice) => void;
  onLabel: string;
  offLabel: string;
}) {
  const { t } = useTranslation();
  return (
    <SegmentedRow<AiChoice>
      label={label}
      value={value}
      onChange={onChange}
      options={[
        { value: "keep", label: t("feeds.bulk_keep_unchanged") },
        { value: "global", label: t("feeds.follow_global") },
        { value: "on", label: onLabel },
        { value: "off", label: offLabel },
      ]}
    />
  );
}

/** AiChoice → 提交给接口的值：keep=undefined（省略字段），global=null（跟随全局），其余 true/false */
function aiChoiceToValue(choice: AiChoice): boolean | null | undefined {
  if (choice === "keep") return undefined;
  if (choice === "global") return null;
  return choice === "on";
}

/**
 * 分类批量设置：把这一分类下所有订阅的「自动翻译 / 自动摘要 / 自动质量打分 / 正文打开方式 /
 * R18 / 代理」一次设好。注意会覆盖这些订阅各自的单独设置（编辑器里逐条改仍然更细）。
 */
export function FolderOverridesDialog({
  open,
  onOpenChange,
  folderName,
  feedIds,
}: FolderOverridesDialogProps) {
  const { t } = useTranslation();
  const [autoTranslate, setAutoTranslate] = useState<AiChoice>("keep");
  const [autoSummary, setAutoSummary] = useState<AiChoice>("keep");
  const [qualityAutoScore, setQualityAutoScore] = useState<AiChoice>("keep");
  const [readerMode, setReaderMode] = useState<AiChoice>("keep");
  const [r18, setR18] = useState<boolean | undefined>(undefined);
  const [proxyMode, setProxyMode] = useState<
    "inherit" | "proxy" | "direct" | undefined
  >(undefined);
  const [error, setError] = useState<string | null>(null);
  const updateOverrides = useUpdateFeedsOverrides();

  useEffect(() => {
    if (!open) return;
    /* eslint-disable react-hooks/set-state-in-effect */
    setAutoTranslate("keep");
    setAutoSummary("keep");
    setQualityAutoScore("keep");
    setReaderMode("keep");
    setR18(undefined);
    setProxyMode(undefined);
    setError(null);
    /* eslint-enable react-hooks/set-state-in-effect */
  }, [open]);

  const r18Value: R18Choice =
    r18 === undefined ? "keep" : r18 ? "on" : "off";
  const proxyValue: ProxyChoice = proxyMode ?? "keep";

  const handleSubmit = async (event: React.FormEvent) => {
    event.preventDefault();
    if (feedIds.length === 0 || updateOverrides.isPending) return;

    setError(null);
    try {
      const result = await updateOverrides.mutateAsync({
        feedIds,
        autoTranslate: aiChoiceToValue(autoTranslate),
        autoSummary: aiChoiceToValue(autoSummary),
        qualityAutoScore: aiChoiceToValue(qualityAutoScore),
        readerMode: aiChoiceToValue(readerMode),
        isR18: r18,
        proxyMode,
      });
      if (result.failed > 0) {
        // 部分失败：服务端可能已改了一部分，缓存已由 onSettled 刷新，这里只提示失败条数
        setError(
          t("feeds.bulk_update_partial", {
            failed: result.failed,
            total: result.total,
          }),
        );
        return;
      }
      onOpenChange(false);
    } catch {
      setError(t("feeds.bulk_update_failed"));
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-h-[calc(100dvh-2rem)] max-w-md overflow-y-auto">
        <DialogHeader className="p-4">
          <DialogTitle>
            {t("feeds.folder_overrides_title", { name: folderName ?? "" })}
          </DialogTitle>
        </DialogHeader>
        <form onSubmit={handleSubmit} className="space-y-3 px-4 pb-4">
          <p className="text-xs text-muted-foreground">
            {t("feeds.folder_overrides_hint", { count: feedIds.length })}
          </p>
          <AiOverrideRow
            label={t("feeds.auto_translate")}
            value={autoTranslate}
            onChange={setAutoTranslate}
            onLabel={t("feeds.on")}
            offLabel={t("feeds.off")}
          />
          <AiOverrideRow
            label={t("feeds.auto_summary")}
            value={autoSummary}
            onChange={setAutoSummary}
            onLabel={t("feeds.on")}
            offLabel={t("feeds.off")}
          />
          <AiOverrideRow
            label={t("feeds.quality_auto_score")}
            value={qualityAutoScore}
            onChange={setQualityAutoScore}
            onLabel={t("feeds.on")}
            offLabel={t("feeds.off")}
          />
          <AiOverrideRow
            label={t("feeds.reader_mode")}
            value={readerMode}
            onChange={setReaderMode}
            onLabel={t("feeds.reader_mode_on")}
            offLabel={t("feeds.reader_mode_off")}
          />
          <SegmentedRow<R18Choice>
            label={t("feeds.r18_content")}
            value={r18Value}
            onChange={(choice) =>
              setR18(
                choice === "keep" ? undefined : choice === "on" ? true : false,
              )
            }
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "on", label: t("feeds.on") },
              { value: "off", label: t("feeds.off") },
            ]}
          />
          <SegmentedRow<ProxyChoice>
            label={t("proxy.override_label")}
            value={proxyValue}
            onChange={(choice) =>
              setProxyMode(choice === "keep" ? undefined : choice)
            }
            options={[
              { value: "keep", label: t("feeds.bulk_keep_unchanged") },
              { value: "inherit", label: t("proxy.follow_parent") },
              { value: "proxy", label: t("proxy.use_proxy") },
              { value: "direct", label: t("proxy.direct") },
            ]}
          />
          {error && <p className="text-xs text-destructive">{error}</p>}
          <div className="flex justify-end gap-2">
            <button
              type="button"
              onClick={() => onOpenChange(false)}
              className="rounded-[var(--radius)] border border-border bg-background px-4 py-2 text-sm font-medium hover:bg-secondary"
            >
              {t("actions.cancel")}
            </button>
            <button
              type="submit"
              disabled={feedIds.length === 0 || updateOverrides.isPending}
              className={cn(
                "rounded-[var(--radius)] px-4 py-2 text-sm font-medium transition-colors",
                "bg-primary text-primary-foreground hover:bg-primary/90",
                "disabled:cursor-not-allowed disabled:opacity-50",
              )}
            >
              {updateOverrides.isPending
                ? t("settings.saving")
                : t("actions.save")}
            </button>
          </div>
        </form>
      </DialogContent>
    </Dialog>
  );
}
