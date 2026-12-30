import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { ErrorIcon } from "@/components/ui/icons";
import { cn } from "@/lib/utils";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type { CommentError, CommentErrorKind } from "./comments.types";

/** 各错误归类的宿主兜底文案（插件 error.message 非空时优先用插件文案）。 */
const FALLBACK_KEY: Record<CommentErrorKind, string> = {
  auth: "comments.error_auth",
  risk: "comments.error_risk",
  network: "comments.error_network",
  unknown: "comments.error_unknown",
  unavailable: "comments.error_unavailable",
  unsupported: "comments.error_unavailable",
};

/** 缺省可重试口径；后端 `error.retryable` 优先。 */
const DEFAULT_RETRYABLE: Record<CommentErrorKind, boolean> = {
  auth: false,
  risk: true,
  network: true,
  unknown: true,
  unavailable: false,
  unsupported: false,
};

interface CommentErrorStateProps {
  error?: CommentError;
  /** error 缺省时按该归类渲染兜底文案 */
  kind?: CommentErrorKind;
  onRetry?: () => void;
  /** 紧凑版：楼中楼 / 分页失败用，不加纵向大留白 */
  compact?: boolean;
}

export function CommentErrorState({
  error,
  kind,
  onRetry,
  compact = false,
}: CommentErrorStateProps) {
  const { t } = useTranslation();
  const resolvedKind: CommentErrorKind = error?.kind ?? kind ?? "unknown";
  const message = error?.message?.trim() || t(FALLBACK_KEY[resolvedKind]);
  const retryable = error?.retryable ?? DEFAULT_RETRYABLE[resolvedKind];
  const isRisk = resolvedKind === "risk";
  const isAuth = resolvedKind === "auth";

  return (
    <div
      role="alert"
      className={cn("flex items-start gap-3", compact ? "py-3" : "py-4")}
    >
      <ErrorIcon
        className={cn("mt-0.5 size-5 shrink-0", isRisk ? "text-warning" : "text-destructive")}
      />
      <div className="min-w-0 flex-1">
        <p
          className={cn(
            "text-sm leading-6",
            isRisk ? "text-warning-foreground" : "text-destructive/90",
          )}
        >
          {message}
        </p>
        {isAuth && (
          <Button
            size="sm"
            variant="secondary"
            onPress={() => useSettingsModalStore.getState().openWithTab("plugins")}
            className="mt-2 h-7 rounded-lg px-2.5 text-xs"
          >
            {t("comments.open_settings")}
          </Button>
        )}
        {!isAuth && retryable && onRetry && (
          <Button
            size="sm"
            variant="ghost"
            onPress={onRetry}
            className="mt-2 h-7 rounded-lg px-2 text-xs"
          >
            {t("comments.retry")}
          </Button>
        )}
      </div>
    </div>
  );
}
