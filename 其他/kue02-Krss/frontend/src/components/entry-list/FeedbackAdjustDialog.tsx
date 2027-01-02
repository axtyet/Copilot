import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Checkbox, Spinner } from "@heroui/react";
import { getRecommendFeedbackOptions, createRecommendConstraint } from "@/api";
import type {
  Entry,
  EntryListParams,
  FeedbackOptions,
  RecommendConstraintDimension,
} from "@/types/api";
import { queryClient } from "@/lib/queryClient";
import { showToast } from "@/stores/toast-store";

/**
 * 「调整」负反馈弹窗：加载该篇全部标签 + 少看作者 / 订阅 + 只是这篇；
 * 确认后把勾选的标签 / 作者 / 订阅逐项 POST 成少看约束。
 *
 * 「只是这篇」不写约束：只保留当前这一条的不感兴趣标记（已由点「不感兴趣」生效）。
 */
export function FeedbackAdjustDialog({
  entry,
  open,
  onOpenChange,
}: {
  entry: Entry;
  open: boolean;
  onOpenChange: (open: boolean) => void;
}) {
  const { t } = useTranslation();
  const [options, setOptions] = useState<FeedbackOptions | null>(null);
  const [loading, setLoading] = useState(false);
  const [selectedTagIds, setSelectedTagIds] = useState<string[]>([]);
  const [excludeAuthor, setExcludeAuthor] = useState(false);
  const [excludeFeed, setExcludeFeed] = useState(false);
  const [onlyThis, setOnlyThis] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!open) return;
    setLoading(true);
    setError(null);
    setSelectedTagIds([]);
    setExcludeAuthor(false);
    setExcludeFeed(false);
    setOnlyThis(false);
    void getRecommendFeedbackOptions(entry.id)
      .then((data) => setOptions(data))
      .catch((err) =>
        setError(err instanceof Error ? err.message : t("feedback.options_load_failed")),
      )
      .finally(() => setLoading(false));
  }, [open, entry.id, t]);

  const constraints: {
    dimension: RecommendConstraintDimension;
    value: string;
    label?: string;
  }[] = [];
  for (const tag of options?.tags ?? []) {
    if (selectedTagIds.includes(tag.id)) {
      constraints.push({ dimension: "tag", value: tag.id, label: tag.name });
    }
  }
  if (excludeAuthor && options?.author && options.author.key) {
    constraints.push({
      dimension: "author",
      value: options.author.key,
      label: options.author.label,
    });
  }
  if (excludeFeed && options?.feed) {
    constraints.push({
      dimension: "feed",
      value: options.feed.id,
      label: options.feed.title,
    });
  }
  const canConfirm = !submitting && (constraints.length > 0 || onlyThis);

  const invalidateRecommended = () => {
    void queryClient.invalidateQueries({
      predicate: (query) => {
        if (query.queryKey[0] !== "entries") return false;
        const params = query.queryKey[1];
        return (
          typeof params === "object" &&
          params !== null &&
          (params as EntryListParams).contentType === "recommended"
        );
      },
    });
    void queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
  };

  const confirm = async () => {
    if (!canConfirm || submitting) return;
    setSubmitting(true);
    setError(null);
    try {
      for (const constraint of constraints) {
        await createRecommendConstraint(constraint);
      }
      invalidateRecommended();
      showToast(t("feedback.adjust_applied"));
      onOpenChange(false);
    } catch (err) {
      setError(
        err instanceof Error ? err.message : t("feedback.adjust_failed"),
      );
    } finally {
      setSubmitting(false);
    }
  };

  if (!open) return null;

  return (
    <AlertDialog>
      <Button className="hidden" aria-hidden />
      <AlertDialog.Backdrop
        isOpen={open}
        onOpenChange={(next) => {
          if (!next && !submitting) onOpenChange(false);
        }}
      >
        <AlertDialog.Container>
          <AlertDialog.Dialog className="max-w-md">
            <AlertDialog.Header>
              <AlertDialog.Heading>{t("feedback.adjust_title")}</AlertDialog.Heading>
            </AlertDialog.Header>
            <AlertDialog.Body>
              <div className="space-y-3">
                {loading ? (
                  <div className="flex items-center gap-2 text-xs text-muted-foreground">
                    <Spinner size="sm" />
                    {t("feedback.options_loading")}
                  </div>
                ) : error ? (
                  <p role="alert" className="text-xs text-destructive">
                    {error}
                  </p>
                ) : (
                  <>
                    {(options?.tags ?? []).length > 0 && (
                      <div className="space-y-1.5">
                        <div className="text-xs font-medium text-foreground">
                          {t("feedback.adjust_tags")}
                        </div>
                        <div className="flex flex-wrap gap-1.5">
                          {options!.tags.map((tag) => (
                            <Checkbox
                              key={tag.id}
                              isSelected={selectedTagIds.includes(tag.id)}
                              onChange={(next: boolean) =>
                                setSelectedTagIds((prev) =>
                                  next
                                    ? [...prev, tag.id]
                                    : prev.filter((id) => id !== tag.id),
                                )
                              }
                              className="flex flex-row items-center gap-1.5"
                            >
                              <Checkbox.Control className="shrink-0">
                                <Checkbox.Indicator />
                              </Checkbox.Control>
                              <Checkbox.Content className="min-w-0 text-xs">
                                {tag.name}
                              </Checkbox.Content>
                            </Checkbox>
                          ))}
                        </div>
                      </div>
                    )}

                    {options?.author?.key ? (
                      <Checkbox
                        isSelected={excludeAuthor}
                        onChange={setExcludeAuthor}
                        className="flex flex-row items-center gap-2"
                      >
                        <Checkbox.Control className="shrink-0">
                          <Checkbox.Indicator />
                        </Checkbox.Control>
                        <Checkbox.Content className="min-w-0 text-xs">
                          {t("feedback.adjust_author", { author: options.author.label })}
                        </Checkbox.Content>
                      </Checkbox>
                    ) : null}

                    {options?.feed ? (
                      <Checkbox
                        isSelected={excludeFeed}
                        onChange={setExcludeFeed}
                        className="flex flex-row items-center gap-2"
                      >
                        <Checkbox.Control className="shrink-0">
                          <Checkbox.Indicator />
                        </Checkbox.Control>
                        <Checkbox.Content className="min-w-0 text-xs">
                          {t("feedback.adjust_feed", { feed: options.feed.title })}
                        </Checkbox.Content>
                      </Checkbox>
                    ) : null}

                    <Checkbox
                      isSelected={onlyThis}
                      onChange={setOnlyThis}
                      className="flex flex-row items-center gap-2"
                    >
                      <Checkbox.Control className="shrink-0">
                        <Checkbox.Indicator />
                      </Checkbox.Control>
                      <Checkbox.Content className="min-w-0 text-xs">
                        {t("feedback.adjust_only_this")}
                      </Checkbox.Content>
                    </Checkbox>
                  </>
                )}
              </div>
            </AlertDialog.Body>
            <AlertDialog.Footer>
              <Button
                size="sm"
                variant="ghost"
                isDisabled={submitting}
                onPress={() => onOpenChange(false)}
              >
                {t("actions.cancel")}
              </Button>
              <Button
                size="sm"
                variant="primary"
                isDisabled={!canConfirm}
                isPending={submitting}
                onPress={() => void confirm()}
              >
                {t("feedback.adjust_confirm")}
              </Button>
            </AlertDialog.Footer>
            <AlertDialog.CloseTrigger />
          </AlertDialog.Dialog>
        </AlertDialog.Container>
      </AlertDialog.Backdrop>
    </AlertDialog>
  );
}
