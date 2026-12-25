import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Modal, TextArea } from "@heroui/react";
import { ApiError } from "@/api";
import {
  createZhihuLoginQRCode,
  fetchPluginSettings,
  pollZhihuLoginStatus,
  resumeZhihuLoginQRCode,
  savePluginSettings,
  type ZhihuLoginQRCode,
} from "@/plugins/api";
import { ZhihuVerifyPanel } from "@/components/zhihu/ZhihuVerifyPanel";
import { buildZhihuVerifyUrl } from "@/components/zhihu/zhihu-verify";
import { useSettingsDirty } from "@/stores/settings-dirty-store";

/**
 * 知乎评论插件设置段。
 *
 * 存的是插件自己的设置（键 plugin.zhihucomments.zhihu_cookie），与文章详情下方
 * 知乎评论面板里的「登录知乎」折叠框共用同一份值：两边改任一处，另一端下次打开即生效。
 *
 * Cookie 只在评论插件请求 zhihu.com 时使用，宿主自己的请求从不带它。
 */
const PLUGIN_ID = "zhihucomments";
const COOKIE_KEY = "zhihu_cookie";

type QrStatus =
  | "loading"
  | "not_scanned"
  | "scanned"
  | "expired"
  | "risk_control"
  | "error";

export function ZhihuCommentsSettingsSection() {
  const { t } = useTranslation();
  const [cookie, setCookie] = useState("");
  const [savedCookie, setSavedCookie] = useState("");
  const [isSaving, setIsSaving] = useState(false);
  const [status, setStatus] = useState<{
    kind: "ok" | "error";
    text: string;
  } | null>(null);
  const [qrLogin, setQrLogin] = useState<ZhihuLoginQRCode | null>(null);
  const [qrOpen, setQrOpen] = useState(false);
  const [qrLoading, setQrLoading] = useState(false);
  const [qrStatus, setQrStatus] = useState<QrStatus>("loading");
  const [qrRisk, setQrRisk] = useState<{
    message: string;
    redirect?: string;
  } | null>(null);
  const [qrPolling, setQrPolling] = useState(false);
  const [qrVerifyOpen, setQrVerifyOpen] = useState(false);
  const [qrResuming, setQrResuming] = useState(false);

  useEffect(() => {
    let alive = true;
    fetchPluginSettings(PLUGIN_ID)
      .then((values) => {
        if (!alive) return;
        const stored = values[COOKIE_KEY] ?? "";
        setCookie(stored);
        setSavedCookie(stored);
      })
      .catch(() => {
        // 读不出来就当没配过：页面还能填、能存
      });
    return () => {
      alive = false;
    };
  }, []);

  const startQrLogin = useCallback(async () => {
    setQrOpen(true);
    setQrLoading(true);
    setQrStatus("loading");
    setQrRisk(null);
    setQrLogin(null);
    setQrPolling(false);
    setQrVerifyOpen(false);
    setQrResuming(false);
    try {
      const result = await createZhihuLoginQRCode();
      setQrLogin(result);
      setQrStatus("not_scanned");
      setQrPolling(true);
    } catch {
      setQrStatus("error");
    } finally {
      setQrLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!qrOpen || !qrLogin || !qrPolling) return;
    let alive = true;
    let busy = false;
    let failCount = 0;
    const timer = window.setInterval(async () => {
      if (busy) return;
      busy = true;
      try {
        const result = await pollZhihuLoginStatus(qrLogin.qrcodeKey);
        if (!alive) return;
        failCount = 0;
        if (result.status === "success" && result.cookie) {
          const values = await savePluginSettings(PLUGIN_ID, {
            [COOKIE_KEY]: result.cookie,
          });
          if (!alive) return;
          const stored = values[COOKIE_KEY] ?? "";
          setCookie(stored);
          setSavedCookie(stored);
          setStatus({ kind: "ok", text: t("plugins.zhihu_comments.qr_success") });
          setQrPolling(false);
          setQrOpen(false);
          setQrLogin(null);
          return;
        }
        if (result.status === "expired") {
          setQrPolling(false);
          setQrStatus("expired");
          return;
        }
        if (result.status === "risk_control" || result.status === "error") {
          setQrRisk({
            message: result.message ?? "",
            redirect: result.redirect,
          });
          setQrStatus(result.status);
          setQrPolling(false);
          if (result.status === "error") setQrVerifyOpen(false);
          return;
        }
        setQrStatus(result.status === "scanned" ? "scanned" : "not_scanned");
      } catch {
        failCount += 1;
        if (alive && failCount >= 5) {
          setQrPolling(false);
          setQrStatus("error");
        }
      } finally {
        busy = false;
      }
    }, 1500);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [qrOpen, qrLogin, qrPolling, t]);

  const handleResumeZhihu = useCallback(async () => {
    if (!qrLogin || qrResuming) return;
    setQrResuming(true);
    try {
      const result = await resumeZhihuLoginQRCode(qrLogin.qrcodeKey);
      setQrLogin(result);
      setQrStatus("not_scanned");
      setQrRisk(null);
      setQrVerifyOpen(false);
      setQrPolling(true);
    } catch {
      setQrStatus("error");
      setQrRisk({ message: t("plugins.zhihu_comments.qr_resume_failed") });
      setQrVerifyOpen(false);
      setQrPolling(false);
    } finally {
      setQrResuming(false);
    }
  }, [qrLogin, qrResuming, t]);

  const qrVerifyUrl = qrLogin
    ? buildZhihuVerifyUrl(qrLogin.qrcodeKey, qrRisk?.redirect)
    : null;

  const isDirty = cookie.trim() !== savedCookie;

  const handleSave = useCallback(async () => {
    setIsSaving(true);
    setStatus(null);
    try {
      const values = await savePluginSettings(PLUGIN_ID, {
        [COOKIE_KEY]: cookie.trim(),
      });
      const stored = values[COOKIE_KEY] ?? "";
      setCookie(stored);
      setSavedCookie(stored);
      setStatus({ kind: "ok", text: t("plugins.zhihu_comments.saved") });
    } catch (error) {
      setStatus({
        kind: "error",
        text:
          error instanceof ApiError
            ? error.message
            : t("plugins.zhihu_comments.save_failed"),
      });
    } finally {
      setIsSaving(false);
    }
  }, [cookie, t]);

  useSettingsDirty(
    "zhihucomments",
    isDirty,
    t("plugins.zhihu_comments.dirty_label"),
    handleSave,
  );

  return (
    <section className="space-y-2.5">
      <div className="min-w-0">
        <div className="text-sm font-medium">
          {t("plugins.zhihu_comments.label")}
        </div>
        <div className="text-xs leading-relaxed text-muted-foreground">
          {t("plugins.zhihu_comments.description")}
        </div>
      </div>

      <TextArea
        aria-label={t("plugins.zhihu_comments.label")}
        value={cookie}
        onChange={(event) => setCookie(event.target.value)}
        rows={2}
        className="w-full font-mono text-xs"
        placeholder="z_c0=...; d_c0=..."
      />

      <div className="flex flex-wrap items-center gap-2">
        <Button
          size="sm"
          variant="primary"
          isDisabled={isSaving || !isDirty}
          onPress={() => void handleSave()}
        >
          {t("actions.save")}
        </Button>
        <Button
          size="sm"
          variant="secondary"
          isDisabled={isSaving}
          onPress={() => void startQrLogin()}
        >
          {t("plugins.zhihu_comments.qr_login")}
        </Button>
        {status && (
          <span
            className={
              status.kind === "ok"
                ? "text-xs text-muted-foreground"
                : "text-xs text-destructive"
            }
          >
            {status.text}
          </span>
        )}
      </div>

      <Modal>
        <Modal.Backdrop
          isOpen={qrOpen}
          onOpenChange={(open) => {
            if (!open) {
              setQrOpen(false);
              setQrPolling(false);
              setQrVerifyOpen(false);
              setQrResuming(false);
            }
          }}
        >
          <Modal.Container>
            <Modal.Dialog className={qrVerifyOpen ? "max-w-lg" : "max-w-md"}>
              <Modal.CloseTrigger />
              <div className="text-sm font-medium">
                {t("plugins.zhihu_comments.qr_title")}
              </div>
              <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
                {qrVerifyOpen
                  ? t("plugins.zhihu_comments.qr_verify_hint")
                  : t("plugins.zhihu_comments.qr_hint")}
              </div>
              <div className="mt-4 flex flex-col items-center gap-3">
                {qrVerifyOpen && qrVerifyUrl ? (
                  <ZhihuVerifyPanel
                    src={qrVerifyUrl}
                    busy={qrResuming}
                    onVerified={() => void handleResumeZhihu()}
                    onContinue={() => void handleResumeZhihu()}
                  />
                ) : (
                  <>
                    {qrLogin ? (
                      <img
                        src={qrLogin.image}
                        alt={t("plugins.zhihu_comments.qr_title")}
                        className="size-56 rounded-lg bg-white p-2"
                      />
                    ) : (
                      <div className="flex size-56 items-center justify-center rounded-lg bg-muted text-xs text-muted-foreground">
                        {t("video.bili_play_loading")}
                      </div>
                    )}
                    <div className="text-xs text-muted-foreground">
                      {qrLoading || qrStatus === "loading"
                        ? t("video.bili_play_loading")
                        : qrStatus === "scanned"
                          ? t("plugins.zhihu_comments.qr_scanned")
                          : qrStatus === "expired"
                            ? t("plugins.zhihu_comments.qr_expired")
                            : qrStatus === "risk_control"
                              ? t("plugins.zhihu_comments.qr_risk_control")
                              : qrStatus === "error"
                                ? (qrRisk?.message ||
                                  t("plugins.zhihu_comments.qr_failed"))
                                : t("plugins.zhihu_comments.qr_not_scanned")}
                    </div>
                    {qrStatus === "risk_control" && qrVerifyUrl ? (
                      <Button
                        size="sm"
                        variant="primary"
                        onPress={() => setQrVerifyOpen(true)}
                      >
                        {t("plugins.zhihu_comments.open_verify")}
                      </Button>
                    ) : null}
                    <div className="text-center text-[11px] leading-relaxed text-muted-foreground">
                      {t("plugins.zhihu_comments.qr_mobile_hint")}
                    </div>
                    {qrStatus === "expired" ||
                    qrStatus === "error" ||
                    qrStatus === "risk_control" ? (
                      <Button
                        size="sm"
                        variant="secondary"
                        onPress={() => void startQrLogin()}
                      >
                        {t("plugins.zhihu_comments.qr_refresh")}
                      </Button>
                    ) : null}
                  </>
                )}
              </div>
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>
    </section>
  );
}
