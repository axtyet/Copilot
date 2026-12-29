import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button } from "@heroui/react";
import { useQueryClient } from "@tanstack/react-query";
import { create } from "zustand";
import { showToast } from "@/stores/toast-store";
import { convertFeedToLocal } from "./api";
import { notifySyncSourceManagedChanged } from "./syncSourceEvents";
import type { Feed } from "@/types/api";

export type ConvertToLocalMode = "single" | "batch";

interface ConvertToLocalConfirmDialogProps {
  isOpen: boolean;
  onOpenChange: (open: boolean) => void;
  mode: ConvertToLocalMode;
  /** 将被转换的订阅数量（单条固定 1；批量按钮显示的数量） */
  count: number;
  /** 单条 = 订阅标题；批量 = 同步源插件显示名 */
  targetLabel: string;
  onConfirm: () => Promise<void>;
}

/**
 * 宿主通用「转换为本地订阅」确认弹窗（单条右键与插件卡片批量共用）。
 *
 * 插件完全不参与：文案、确认、错误提示全部由宿主 i18n 提供，不读插件 contribution.confirm。
 * 失败时保留已打开弹窗并把错误原文显示在弹窗内（同时弹 toast），由用户决定重试或取消，
 * 不在失败时关闭弹窗，避免用户误以为转换已经完成。
 */
export function ConvertToLocalConfirmDialog({
  isOpen,
  onOpenChange,
  mode,
  count,
  targetLabel,
  onConfirm,
}: ConvertToLocalConfirmDialogProps) {
  const { t } = useTranslation();
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!isOpen) {
      setSubmitting(false);
      setError("");
    }
  }, [isOpen]);

  const confirm = async () => {
    if (submitting) return;
    setSubmitting(true);
    setError("");
    try {
      await onConfirm();
      onOpenChange(false);
    } catch (err) {
      const message =
        err instanceof Error && err.message
          ? err.message
          : t("plugins.convert_to_local_failed");
      setError(message);
      showToast(message);
    } finally {
      setSubmitting(false);
    }
  };

  if (!isOpen) return null;
  const isBatch = mode === "batch";
  const desc = isBatch
    ? t("plugins.convert_to_local_batch_desc", {
        plugin: targetLabel,
        count,
      })
    : t("plugins.convert_to_local_single_desc", { feed: targetLabel });

  return (
    <AlertDialog>
      <Button className="hidden" aria-hidden />
      <AlertDialog.Backdrop
        isOpen={isOpen}
        onOpenChange={(open) => {
          if (!open && !submitting) onOpenChange(false);
        }}
      >
        <AlertDialog.Container>
          <AlertDialog.Dialog className="max-w-md">
            <AlertDialog.Header>
              <AlertDialog.Heading>
                {isBatch
                  ? t("plugins.convert_to_local_batch_title")
                  : t("actions.convert_to_local")}
              </AlertDialog.Heading>
            </AlertDialog.Header>
            <AlertDialog.Body>
              <div className="space-y-3 text-sm text-muted-foreground">
                <p className="text-foreground">{desc}</p>
                <ul className="list-disc space-y-1 pl-5">
                  <li>{t("plugins.convert_to_local_bullet_remote")}</li>
                  <li>{t("plugins.convert_to_local_bullet_keep")}</li>
                  <li>{t("plugins.convert_to_local_bullet_fields")}</li>
                  <li>{t("plugins.convert_to_local_bullet_after")}</li>
                </ul>
                {error ? (
                  <p role="alert" className="text-sm text-destructive">
                    {error}
                  </p>
                ) : null}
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
                isDisabled={submitting}
                isPending={submitting}
                onPress={() => void confirm()}
              >
                {t("plugins.convert_to_local_confirm")}
              </Button>
            </AlertDialog.Footer>
            <AlertDialog.CloseTrigger />
          </AlertDialog.Dialog>
        </AlertDialog.Container>
      </AlertDialog.Backdrop>
    </AlertDialog>
  );
}

interface ConvertToLocalDialogStore {
  feed: Feed | null;
  open: (feed: Feed) => void;
  close: () => void;
}

/**
 * 单条转换（订阅右键菜单）的待确认订阅。
 *
 * 右键菜单一点就关、菜单子树整体卸载，弹窗必须挂在 App 顶层（见 `pendingAction.ts` /
 * App 顶层注释）；store 也与 `PluginActionDialog` 一样与弹窗宿主分离。
 */
export const useConvertToLocalDialogStore = create<ConvertToLocalDialogStore>(
  (set) => ({
    feed: null,
    open: (feed) => set({ feed }),
    close: () => set({ feed: null }),
  }),
);

export function openConvertToLocalDialog(feed: Feed) {
  useConvertToLocalDialogStore.getState().open(feed);
}

/** App 顶层挂载的单条转换确认弹窗宿主。 */
export function ConvertToLocalDialogHost() {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const feed = useConvertToLocalDialogStore((state) => state.feed);
  const close = useConvertToLocalDialogStore((state) => state.close);
  if (!feed) return null;

  return (
    <ConvertToLocalConfirmDialog
      key={feed.id}
      isOpen
      onOpenChange={(open) => {
        if (!open) close();
      }}
      mode="single"
      count={1}
      targetLabel={feed.title || feed.url}
      onConfirm={async () => {
        await convertFeedToLocal(feed.id);
        showToast(t("actions.convert_to_local_success"));
        await queryClient.invalidateQueries({ queryKey: ["feeds"] });
        await queryClient.invalidateQueries({ queryKey: ["entries"] });
        await queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
        await queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
        await queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });
        // 设置页里已挂载的插件卡片同步刷新托管数量（单条转换入口在右键菜单，不在卡片子树内）。
        notifySyncSourceManagedChanged();
      }}
    />
  );
}
