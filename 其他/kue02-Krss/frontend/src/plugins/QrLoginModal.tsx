import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Modal } from "@heroui/react";
import { invokePluginAction, savePluginCredential } from "./api";
import { isSafeHref, isSafeImageSrc } from "./areas";
import type { QrPoll, QrPollResult, QrStatusMap } from "./types";
import { isQrPollingTerminal, normalizeQrStatus } from "./qr-status";

/**
 * 通用扫码登录弹窗（契约 v2 §4.4「qr + 插件动作，零站点适配」）。
 *
 * 宿主**不认识任何站点**：二维码图片、过期时间、轮询描述、状态文案映射全部由插件动作给出。
 * 宿主只做三件事：展示二维码、按 `poll` 轮询插件自己的动作、按状态渲染文案 / 落库凭证。
 *
 * - 轮询：`poll.intervalMs ?? 1500` 调 `invokePluginAction(pluginId, poll.actionId, {surface:"settings.section",selection:{},params})`；
 * - 解析：外层有 `payload` 用它，否则用 result 本身，当成 `QrPollResult`；
 * - 成功：`credentials.site/values` 齐全时 `savePluginCredential` 落库，然后 `onSuccess()`；
 * - 终态（expired/error）：停止轮询并显示重试按钮 `onRetry()`；风控（risk_control）继续轮询，
 *   同时渲染插件给的「打开安全验证」链接，用户完成验证后同一二维码仍可继续扫码登录并回填凭证；
 * - 单次轮询失败不终止，连续 5 次才判 `error`；关闭即停止轮询。
 */
export interface QrLoginModalProps {
  pluginId: string;
  image: string;
  poll: QrPoll;
  statusMap?: QrStatusMap;
  expiresAt?: number;
  onClose: () => void;
  onSuccess: () => void;
  onRetry: () => void;
}

/** 失败次数达到该阈值就判 error（单次抖动不报错） */
const MAX_POLL_FAILURES = 5;

export function QrLoginModal({
  pluginId,
  image,
  poll,
  statusMap,
  expiresAt,
  onClose,
  onSuccess,
  onRetry,
}: QrLoginModalProps) {
  const { t } = useTranslation();
  const [result, setResult] = useState<QrPollResult | null>(null);
  const [savingCredential, setSavingCredential] = useState(false);

  // 回调放进 ref，避免父层每次渲染传新函数导致轮询 effect 反复重启。
  const onSuccessRef = useRef(onSuccess);
  onSuccessRef.current = onSuccess;
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;

  const paramsKey = JSON.stringify(poll.params ?? {});

  useEffect(() => {
    if (!poll.actionId) return;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let failCount = 0;
    const interval = Math.max(1000, poll.intervalMs ?? 1500);

    const tick = async () => {
      if (stopped) return;
      try {
        const res = await invokePluginAction(pluginId, poll.actionId, {
          surface: "settings.section",
          selection: {},
          params: poll.params ?? {},
        });
        if (stopped) return;
        failCount = 0;
        // 外层没有 payload 时用 result 本身（插件动作直接回 { status, message?, credentials? }）。
        const raw = (res.payload ?? res) as Record<string, unknown>;
        const rawStatus = typeof raw.status === "string" ? raw.status : "";
        if (!rawStatus) {
          if (!stopped) timer = setTimeout(tick, interval);
          return;
        }
        const status = normalizeQrStatus(rawStatus, statusMap);
        const next: QrPollResult = {
          status,
          message: typeof raw.message === "string" ? raw.message : undefined,
          redirect: typeof raw.redirect === "string" ? raw.redirect : undefined,
          credentials: raw.credentials as QrPollResult["credentials"],
        };
        setResult(next);

        if (status === "success") {
          const creds = next.credentials;
          if (creds && creds.site && creds.values) {
            setSavingCredential(true);
            try {
              await savePluginCredential(pluginId, creds.site, creds.values);
            } catch (error) {
              if (!stopped) {
                setResult({
                  status: "error",
                  message: t("plugins.schema_qr_save_failed", {
                    reason: error instanceof Error ? error.message : String(error),
                  }),
                });
              }
              return;
            } finally {
              if (!stopped) setSavingCredential(false);
            }
          }
          if (!stopped) onSuccessRef.current();
          return;
        }

        if (isQrPollingTerminal(status)) return; // expired / error 停轮询；risk_control 继续等验证完成
      } catch {
        failCount += 1;
        if (!stopped && failCount >= MAX_POLL_FAILURES) {
          setResult({ status: "error", message: t("plugins.schema_qr_error") });
          return;
        }
      }
      if (!stopped) timer = setTimeout(tick, interval);
    };

    timer = setTimeout(tick, interval);
    return () => {
      stopped = true;
      if (timer) clearTimeout(timer);
    };
    // poll.params 用 paramsKey 比较，避免对象每次新引用重启轮询
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pluginId, poll.actionId, poll.intervalMs, paramsKey, statusMap, t]);

  // 过期时间到了也停止轮询（交给终态 / 重试按钮兜底），这里仅作辅助判断。
  // expiresAt 单位容错：大于 1e12 视为 epoch 毫秒，否则按秒。
  const expiresAtMs =
    typeof expiresAt === "number" && expiresAt > 0
      ? expiresAt > 1e12
        ? expiresAt
        : expiresAt * 1000
      : 0;
  const expiredByTime = expiresAtMs > 0 && expiresAtMs < Date.now();

  const statusText = (() => {
    if (savingCredential) return t("plugins.schema_qr_saving_credential");
    if (!result) return t("plugins.schema_qr_loading");
    if (result.message) return result.message;
    return t(`plugins.schema_qr_${result.status}`, { defaultValue: t("plugins.schema_qr_hint") });
  })();

  const terminal = result ? isQrPollingTerminal(result.status) : false;
  const canRetry = terminal || expiredByTime;
  const retryStatus = result?.status;

  return (
    <Modal>
      <Modal.Backdrop isOpen onOpenChange={(open) => !open && onCloseRef.current()}>
        <Modal.Container>
          <Modal.Dialog className="max-w-md">
            <Modal.CloseTrigger />
            <div className="text-sm font-medium">{t("plugins.schema_qr_title")}</div>
            <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
              {t("plugins.schema_qr_hint")}
            </div>
            <div className="mt-4 flex flex-col items-center gap-3">
              {isSafeImageSrc(image) ? (
                <img
                  src={image}
                  alt={t("plugins.schema_qr_title")}
                  className="size-56 rounded-lg bg-white p-2"
                />
              ) : (
                <div className="flex size-56 items-center justify-center rounded-lg bg-muted text-xs text-muted-foreground">
                  {t("plugins.schema_qr_loading")}
                </div>
              )}
              <div className="text-center text-xs text-muted-foreground">{statusText}</div>
              {result?.status === "risk_control" && isSafeHref(result.redirect) && (
                <a
                  href={result.redirect}
                  target="_blank"
                  rel="noopener noreferrer"
                  className="text-xs text-primary underline underline-offset-2"
                >
                  {t("plugins.schema_qr_open_verify")}
                </a>
              )}
              <div className="text-center text-[11px] leading-relaxed text-muted-foreground">
                {t("plugins.schema_qr_mobile_hint")}
              </div>
              {canRetry && (
                <Button
                  size="sm"
                  variant="secondary"
                  onPress={() => {
                    setResult(null);
                    setSavingCredential(false);
                    onRetry();
                  }}
                >
                  {retryStatus === "expired" || retryStatus === "error" || expiredByTime
                    ? t("plugins.schema_qr_refresh")
                    : t("plugins.schema_qr_retry")}
                </Button>
              )}
            </div>
          </Modal.Dialog>
        </Modal.Container>
      </Modal.Backdrop>
    </Modal>
  );
}
