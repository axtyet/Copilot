import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { Button } from "@heroui/react";
import { Upload } from "lucide-react";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { cancelImportOPML, startImportOPML, watchImportStatus } from "@/api";
import type { ImportResult, ImportTask } from "@/types/api";

interface OpmlImportDialogProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

/**
 * 侧栏「+ → 导入订阅源」弹窗：选 OPML 文件 → 看进度 → 结果汇总。
 * 复用「设置 → 数据控制」同一套 /api/opml/import 接口与 SSE 状态流，
 * 只是把低频设置项里那套控件搬到加号菜单能直接触达的位置。
 */
export function OpmlImportDialog({ open, onOpenChange }: OpmlImportDialogProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const fileInputRef = useRef<HTMLInputElement>(null);
  const startedRef = useRef(false);
  const [task, setTask] = useState<ImportTask | null>(null);
  const [result, setResult] = useState<ImportResult | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [watchKey, setWatchKey] = useState(0);

  // 每次打开都是一张白纸：上一次的结果不该在重开时闪出来
  useEffect(() => {
    if (!open) return;
    startedRef.current = false;
    /* eslint-disable react-hooks/set-state-in-effect */
    setTask(null);
    setResult(null);
    setError(null);
    setWatchKey((k) => k + 1);
    /* eslint-enable react-hooks/set-state-in-effect */
  }, [open]);

  useEffect(() => {
    if (!open) return;
    const cancel = watchImportStatus((next) => {
      // 刚打开时服务端可能还留着上一轮已完成的任务：只认本弹窗里发起的这一轮
      if (
        !startedRef.current &&
        (next.status === "done" ||
          next.status === "error" ||
          next.status === "cancelled")
      ) {
        return;
      }
      setTask(next);
      if (next.status === "done" && next.result) {
        setResult(next.result);
        void queryClient.invalidateQueries({ queryKey: ["folders"] });
        void queryClient.invalidateQueries({ queryKey: ["feeds"] });
        void queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      } else if (next.status === "error") {
        setError(next.error || t("sidebar.import_failed"));
      }
    });
    return cancel;
  }, [open, watchKey, queryClient, t]);

  const isImporting = task?.status === "running";

  const handlePick = () => {
    if (isImporting) return;
    fileInputRef.current?.click();
  };

  const handleFileChange = async (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    if (!file) return;
    startedRef.current = true;
    setResult(null);
    setError(null);
    setTask(null);
    // 上一轮 done 后 SSE 已断开，重新接一条以接收这一轮的进度
    setWatchKey((k) => k + 1);
    try {
      await startImportOPML(file);
    } catch (err) {
      setError(err instanceof Error ? err.message : t("sidebar.import_failed"));
    } finally {
      if (fileInputRef.current) fileInputRef.current.value = "";
    }
  };

  const handleCancel = async () => {
    try {
      await cancelImportOPML();
    } catch {
      // 取消失败不阻塞弹窗；下一帧 SSE 状态会纠正
    }
  };

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="max-w-md">
        <DialogHeader className="p-4 pb-2">
          <DialogTitle>{t("opml_import.title")}</DialogTitle>
          <DialogDescription className="text-xs text-muted-foreground">
            {t("opml_import.description")}
          </DialogDescription>
        </DialogHeader>

        <div className="space-y-3 px-4 pb-4">
          <input
            ref={fileInputRef}
            type="file"
            accept=".opml,.xml"
            className="hidden"
            onChange={handleFileChange}
          />

          {!isImporting && !result && !error && (
            <button
              type="button"
              onClick={handlePick}
              className="flex w-full flex-col items-center justify-center gap-2 rounded-xl border border-dashed border-border bg-secondary/30 px-4 py-8 text-sm text-muted-foreground transition-colors hover:border-primary/50 hover:bg-secondary/60 hover:text-foreground"
            >
              <Upload className="size-5" />
              <span>{t("opml_import.pick_file")}</span>
              <span className="text-xs text-muted-foreground/70">
                {t("opml_import.accept_hint")}
              </span>
            </button>
          )}

          {isImporting && task && (
            <div className="space-y-2">
              <div className="flex items-center gap-2">
                <div className="h-2 flex-1 overflow-hidden rounded-full bg-secondary">
                  <div
                    className="h-full bg-primary transition-all duration-300"
                    style={{
                      width:
                        task.total > 0
                          ? `${Math.min(100, (task.current / task.total) * 100)}%`
                          : "15%",
                    }}
                  />
                </div>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => void handleCancel()}
                  className="h-6 min-w-0 px-2 text-xs text-muted-foreground"
                >
                  {t("data_control.stop")}
                </Button>
              </div>
              <div className="text-xs text-muted-foreground">
                {task.feed
                  ? `${task.feed} (${task.current}/${task.total})`
                  : task.total > 0
                    ? `${task.current}/${task.total}`
                    : t("data_control.importing")}
              </div>
            </div>
          )}

          {task?.status === "cancelled" && (
            <div className="rounded-lg border border-yellow-200 bg-yellow-50 p-3 text-sm dark:border-yellow-900 dark:bg-yellow-950">
              <div className="font-medium text-yellow-800 dark:text-yellow-200">
                {t("data_control.import_stopped")}
              </div>
              <div className="mt-1 text-yellow-700 dark:text-yellow-300">
                {t("data_control.imported_progress", {
                  current: task.current,
                  total: task.total,
                })}
              </div>
            </div>
          )}

          {result && (
            <div className="rounded-lg border border-green-200 bg-green-50 p-3 text-sm dark:border-green-900 dark:bg-green-950">
              <div className="font-medium text-green-800 dark:text-green-200">
                {t("data_control.import_success")}
              </div>
              <ul className="mt-1 space-y-0.5 text-green-700 dark:text-green-300">
                <li>
                  {t("data_control.folders_created", { count: result.foldersCreated })}
                </li>
                <li>{t("data_control.feeds_created", { count: result.feedsCreated })}</li>
                {(result.foldersSkipped > 0 || result.feedsSkipped > 0) && (
                  <li>
                    {t("data_control.skipped_items", {
                      foldersSkipped: result.foldersSkipped,
                      feedsSkipped: result.feedsSkipped,
                    })}
                  </li>
                )}
              </ul>
            </div>
          )}

          {error && (
            <div className="rounded-lg border border-red-200 bg-red-50 p-3 text-sm text-red-700 dark:border-red-900 dark:bg-red-950 dark:text-red-300">
              {error}
            </div>
          )}

          <div className="flex justify-end gap-2">
            {!isImporting && (result || error || task?.status === "cancelled") && (
              <Button size="sm" variant="outline" onPress={handlePick}>
                {t("opml_import.pick_another")}
              </Button>
            )}
            {isImporting ? (
              <Button size="sm" variant="outline" onPress={handlePick} isDisabled>
                {t("data_control.importing")}
              </Button>
            ) : (
              <Button size="sm" onPress={() => onOpenChange(false)}>
                {t("actions.close")}
              </Button>
            )}
          </div>
        </div>
      </DialogContent>
    </Dialog>
  );
}