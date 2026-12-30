import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Modal } from "@heroui/react";
import { Lock } from "lucide-react";
import {
  createPluginLoginVerifySession,
  invokePluginAction,
  resumePluginLoginVerify,
  savePluginCredential,
} from "./api";
import type { PluginLoginVerifySession } from "./api";
import { isSafeImageSrc } from "./areas";
import type {
  QrPoll,
  QrPollResult,
  QrStatusMap,
  QrVerifyDescriptor,
} from "./types";
import { isQrPollingTerminal, normalizeQrStatus } from "./qr-status";

/**
 * 通用扫码登录弹窗（契约 v2 §4.4「qr + 插件动作，零站点适配」）。
 *
 * 宿主**不认识任何站点**：二维码图片、过期时间、轮询描述、状态文案映射全部由插件动作给出。
 * 宿主只做四件事：展示二维码、按 `poll` 轮询插件自己的动作、按状态渲染文案 / 落库凭证、
 * 遇到风控时用内嵌代理 iframe 完成插件声明的安全验证并自动续扫。
 *
 * - 轮询：`poll.intervalMs ?? 1500` 调 `invokePluginAction(pluginId, poll.actionId, {surface:"settings.section",selection:{},params})`；
 * - 解析：外层有 `payload` 用它，否则用 result 本身，当成 `QrPollResult`；
 * - 成功：`credentials.site/values` 齐全时 `savePluginCredential` 落库（自动加入凭证库并设为该插件账号），然后 `onSuccess()`；
 * - 风控（risk_control）：带 `verify` 描述时暂停轮询，创建短期验证会话并用 sandbox iframe 内嵌加载
 *   （绝不打开新标签页）；验证页检测到成功文案后 postMessage 通知宿主，宿主调续扫动作拿到新二维码继续轮询，
 *   用户直接扫码即可登录，无需刷新。也可点「我已完成验证，继续扫码」手动续扫；
 * - 终态（expired/error）：停止轮询并显示重试按钮 `onRetry()`；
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

interface VerifyState {
  descriptor: QrVerifyDescriptor;
  session: PluginLoginVerifySession | null;
  status: "loading" | "ready" | "resuming" | "error";
  error?: string;
}

/** 只接受形状完整的内嵌验证描述；字段不对当没有，避免宿主拿脏描述去发请求。 */
function parseVerifyDescriptor(raw: unknown): QrVerifyDescriptor | undefined {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return undefined;
  const value = raw as Record<string, unknown>;
  const actionId = typeof value.actionId === "string" ? value.actionId.trim() : "";
  const origin = typeof value.origin === "string" ? value.origin.trim() : "";
  if (!actionId || !origin) return undefined;
  const params =
    value.params && typeof value.params === "object" && !Array.isArray(value.params)
      ? (value.params as Record<string, unknown>)
      : undefined;
  const successTexts = Array.isArray(value.successTexts)
    ? value.successTexts.filter((item): item is string => typeof item === "string")
    : undefined;
  const allowedOrigins = Array.isArray(value.allowedOrigins)
    ? value.allowedOrigins.filter((item): item is string => typeof item === "string")
    : undefined;
  const allowedPathPrefixes = Array.isArray(value.allowedPathPrefixes)
    ? value.allowedPathPrefixes.filter((item): item is string => typeof item === "string")
    : undefined;
  return {
    actionId,
    origin,
    allowedOrigins,
    resumeActionId:
      typeof value.resumeActionId === "string" && value.resumeActionId.trim()
        ? value.resumeActionId.trim()
        : undefined,
    params,
    entryPath:
      typeof value.entryPath === "string" && value.entryPath.trim()
        ? value.entryPath.trim()
        : undefined,
    allowedPathPrefixes,
    successTexts,
    lang: typeof value.lang === "string" ? value.lang : undefined,
  };
}

function hostOfOrigin(origin: string): string {
  try {
    return new URL(origin).host || origin;
  } catch {
    return origin;
  }
}

function parseQrStartPayload(payload: Record<string, unknown>): {
  image: string;
  poll: QrPoll;
  statusMap?: QrStatusMap;
} | null {
  const image = typeof payload.image === "string" ? payload.image : "";
  const pollRaw = payload.poll;
  if (!image || !pollRaw || typeof pollRaw !== "object" || Array.isArray(pollRaw)) return null;
  const pollObj = pollRaw as Record<string, unknown>;
  const actionId = typeof pollObj.actionId === "string" ? pollObj.actionId : "";
  if (!actionId) return null;
  const poll: QrPoll = {
    actionId,
    params:
      pollObj.params && typeof pollObj.params === "object" && !Array.isArray(pollObj.params)
        ? (pollObj.params as Record<string, unknown>)
        : {},
    intervalMs: typeof pollObj.intervalMs === "number" ? pollObj.intervalMs : undefined,
  };
  const statusMap =
    payload.statusMap && typeof payload.statusMap === "object" && !Array.isArray(payload.statusMap)
      ? (payload.statusMap as QrStatusMap)
      : undefined;
  return { image, poll, statusMap };
}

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
  const { t, i18n } = useTranslation();
  const [qrImage, setQrImage] = useState(image);
  const [qrPoll, setQrPoll] = useState<QrPoll>(poll);
  const [activeStatusMap, setActiveStatusMap] = useState<QrStatusMap | undefined>(statusMap);
  const [result, setResult] = useState<QrPollResult | null>(null);
  const [savingCredential, setSavingCredential] = useState(false);
  const [verify, setVerify] = useState<VerifyState | null>(null);
  const [resuming, setResuming] = useState(false);
  const [pollNonce, setPollNonce] = useState(0);
  const iframeRef = useRef<HTMLIFrameElement | null>(null);
  const resumingRef = useRef(false);

  // 回调放进 ref，避免父层每次渲染传新函数导致轮询 effect 反复重启。
  const onSuccessRef = useRef(onSuccess);
  onSuccessRef.current = onSuccess;
  const onCloseRef = useRef(onClose);
  onCloseRef.current = onClose;
  const tRef = useRef(t);
  tRef.current = t;

  const paramsKey = JSON.stringify(qrPoll.params ?? {});
  const hasVerify = verify !== null;

  useEffect(() => {
    if (!qrPoll.actionId || hasVerify) return;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let failCount = 0;
    const interval = Math.max(1000, qrPoll.intervalMs ?? 1500);
    const statusMapForPoll = activeStatusMap;

    const tick = async () => {
      if (stopped) return;
      try {
        const res = await invokePluginAction(pluginId, qrPoll.actionId, {
          surface: "settings.section",
          selection: {},
          params: qrPoll.params ?? {},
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
        const status = normalizeQrStatus(rawStatus, statusMapForPoll);
        const verifyDescriptor = parseVerifyDescriptor(raw.verify);
        const next: QrPollResult = {
          status,
          message: typeof raw.message === "string" ? raw.message : undefined,
          redirect: typeof raw.redirect === "string" ? raw.redirect : undefined,
          verify: verifyDescriptor,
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
                  message: tRef.current("plugins.schema_qr_save_failed", {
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

        if (status === "risk_control") {
          if (verifyDescriptor) {
            // 暂停轮询，改由内嵌安全验证面板接管；验证完成后续扫会拿到新二维码重启轮询。
            resumingRef.current = false;
            setResuming(false);
            setVerify({ descriptor: verifyDescriptor, session: null, status: "loading" });
          }
          // 没有 verify 描述（旧插件）或已进入验证：都不再继续轮询，也不再打开新标签页。
          return;
        }

        if (isQrPollingTerminal(status)) return; // expired / error 停轮询
      } catch {
        failCount += 1;
        if (!stopped && failCount >= MAX_POLL_FAILURES) {
          setResult({ status: "error", message: tRef.current("plugins.schema_qr_error") });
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
  }, [pluginId, qrPoll.actionId, qrPoll.intervalMs, paramsKey, activeStatusMap, pollNonce, hasVerify]);

  // 创建内嵌安全验证会话（一个 verify 描述只创建一次）
  useEffect(() => {
    if (!verify || verify.session || verify.status !== "loading") return;
    let cancelled = false;
    const lang = i18n?.resolvedLanguage === "en" || i18n?.language === "en" ? "en" : "zh";
    createPluginLoginVerifySession(pluginId, {
      ...verify.descriptor,
      lang,
    })
      .then((session) => {
        if (cancelled) return;
        if (!session || !session.url) throw new Error("empty session url");
        setVerify((prev) =>
          prev && !prev.session
            ? { ...prev, session, status: "ready" }
            : prev,
        );
      })
      .catch((error) => {
        if (cancelled) return;
        setVerify((prev) =>
          prev && !prev.session
            ? {
                ...prev,
                status: "error",
                error: error instanceof Error ? error.message : String(error),
              }
            : prev,
        );
      });
    return () => {
      cancelled = true;
    };
  }, [pluginId, verify, i18n?.resolvedLanguage, i18n?.language]);

  const resumeAfterVerify = useCallback(async () => {
    if (!verify || resumingRef.current) return;
    if (!verify.session) return;
    resumingRef.current = true;
    setResuming(true);
    setVerify((prev) =>
      prev ? { ...prev, status: "resuming", error: undefined } : prev,
    );
    try {
      const res = await resumePluginLoginVerify(pluginId, verify.session.token);
      const payload = (res.payload ?? res) as Record<string, unknown>;
      const parsed = parseQrStartPayload(payload);
      if (!parsed) {
        throw new Error(t("plugins.schema_qr_resume_failed"));
      }
      setQrImage(parsed.image);
      setQrPoll(parsed.poll);
      if (parsed.statusMap) setActiveStatusMap(parsed.statusMap);
      setResult(null);
      setSavingCredential(false);
      setVerify(null);
      setPollNonce((n) => n + 1);
    } catch (error) {
      resumingRef.current = false;
      setResuming(false);
      setVerify((prev) =>
        prev
          ? {
              ...prev,
              status: "error",
              error: error instanceof Error ? error.message : String(error),
            }
          : prev,
      );
      return;
    }
    resumingRef.current = false;
    setResuming(false);
  }, [pluginId, t, verify]);

  // 内嵌验证页检测到成功文案后 postMessage 通知宿主；只认自己那个 iframe 发来的消息。
  useEffect(() => {
    const token = verify?.session?.token;
    if (!token) return;
    const onMessage = (event: MessageEvent) => {
      const frame = iframeRef.current;
      if (!frame || event.source !== frame.contentWindow) return;
      const data = event.data as { type?: unknown; token?: unknown } | null;
      if (!data || data.type !== "krss-login-verified") return;
      if (!data.token || String(data.token) !== token) return;
      void resumeAfterVerify();
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [verify?.session?.token, resumeAfterVerify]);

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
    if (result.status === "risk_control" && !result.verify) {
      return t("plugins.schema_qr_verify_unsupported");
    }
    if (result.message) return result.message;
    return t(`plugins.schema_qr_${result.status}`, { defaultValue: t("plugins.schema_qr_hint") });
  })();

  const terminal = result ? isQrPollingTerminal(result.status) : false;
  const canRetry =
    terminal ||
    expiredByTime ||
    (result?.status === "risk_control" && !result.verify);
  const retryStatus = result?.status;

  const verifyStatusText = (() => {
    if (!verify) return "";
    if (verify.status === "loading") return t("plugins.schema_qr_verify_loading");
    if (verify.status === "resuming") return t("plugins.schema_qr_verify_resuming");
    if (verify.status === "error") return verify.error || t("plugins.schema_qr_resume_failed");
    return t("plugins.schema_qr_verify_waiting");
  })();
  const verifyFailed = verify?.status === "error";

  return (
    <Modal>
      <Modal.Backdrop isOpen onOpenChange={(open) => !open && onCloseRef.current()}>
        <Modal.Container>
          <Modal.Dialog className={verify ? "max-w-lg" : "max-w-md"}>
            <Modal.CloseTrigger />
            <div className="text-sm font-medium">{t("plugins.schema_qr_title")}</div>
            <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
              {verify ? t("plugins.schema_qr_verify_hint") : t("plugins.schema_qr_hint")}
            </div>
            {verify ? (
              <div className="mt-4 space-y-3">
                <div className="overflow-hidden rounded-xl border border-border bg-surface">
                  <div className="flex h-8 items-center gap-1.5 border-b border-border bg-card px-3 text-[11px] text-muted-foreground">
                    <Lock className="size-3 shrink-0" aria-hidden="true" />
                    <span className="min-w-0 truncate">
                      {hostOfOrigin(verify.descriptor.origin)} ·{" "}
                      {t("plugins.schema_qr_verify_frame_label")}
                    </span>
                    <span
                      className="ml-auto size-1.5 shrink-0 rounded-full bg-emerald-500"
                      aria-hidden="true"
                    />
                  </div>
                  <div className="relative h-[360px] bg-muted/30">
                    {verify.session ? (
                      <iframe
                        ref={iframeRef}
                        src={verify.session.url}
                        title={t("plugins.schema_qr_verify_frame_label")}
                        // 不给 allow-same-origin：验证页保持 opaque origin，碰不到宿主存储与 cookie
                        sandbox="allow-scripts allow-forms allow-popups"
                        className="size-full border-0 bg-white"
                      />
                    ) : (
                      <div className="flex size-full items-center justify-center text-xs text-muted-foreground">
                        {verify.status === "error" && verify.error
                          ? t("plugins.schema_qr_verify_load_failed", { reason: verify.error })
                          : t("plugins.schema_qr_verify_loading")}
                      </div>
                    )}
                  </div>
                </div>
                <div className="flex flex-wrap items-center gap-2">
                  <span
                    className={
                      verifyFailed
                        ? "flex size-3 shrink-0 text-destructive"
                        : "size-3 shrink-0 animate-spin rounded-full border-[1.5px] border-border border-t-foreground"
                    }
                    aria-hidden="true"
                  />
                  <span
                    className={
                      verifyFailed
                        ? "min-w-0 flex-1 text-xs leading-relaxed text-destructive"
                        : "min-w-0 flex-1 text-xs leading-relaxed text-muted-foreground"
                    }
                  >
                    {verifyStatusText}
                  </span>
                  <Button
                    size="sm"
                    variant="secondary"
                    isDisabled={!verify.session || resuming}
                    onPress={() => void resumeAfterVerify()}
                  >
                    {t("plugins.schema_qr_verify_continue")}
                  </Button>
                </div>
                <div className="text-[11px] leading-relaxed text-muted-foreground">
                  {t("plugins.schema_qr_verify_help")}
                </div>
              </div>
            ) : (
              <div className="mt-4 flex flex-col items-center gap-3">
                {isSafeImageSrc(qrImage) ? (
                  <img
                    src={qrImage}
                    alt={t("plugins.schema_qr_title")}
                    className="size-56 rounded-lg bg-white p-2"
                  />
                ) : (
                  <div className="flex size-56 items-center justify-center rounded-lg bg-muted text-xs text-muted-foreground">
                    {t("plugins.schema_qr_loading")}
                  </div>
                )}
                <div className="text-center text-xs text-muted-foreground">{statusText}</div>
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
            )}
          </Modal.Dialog>
        </Modal.Container>
      </Modal.Backdrop>
    </Modal>
  );
}