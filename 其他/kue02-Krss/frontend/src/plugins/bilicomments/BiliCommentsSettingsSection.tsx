import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Modal, TextArea } from "@heroui/react";
import { ApiError } from "@/api";
import {
  createBilibiliLoginQRCode,
  fetchPluginSettings,
  pollBilibiliLoginStatus,
  savePluginSettings,
  type BilibiliLoginQRCode,
} from "@/plugins/api";
import { useSettingsDirty } from "@/stores/settings-dirty-store";

/**
 * B 站评论插件设置段。
 *
 * 存的是插件自己的设置（键 plugin.bilicomments.bili_cookie），与视频详情下方评论面板里
 * 那个「登录 B 站」折叠框**共用同一份值**：两边改任一处，另一端下次打开即生效。
 *
 * Cookie 只在评论插件请求 bilibili.com 时使用，宿主自己的请求从不带它。
 */
const PLUGIN_ID = "bilicomments";
const COOKIE_KEY = "bili_cookie";

export function BiliCommentsSettingsSection() {
  const { t } = useTranslation();
  const [cookie, setCookie] = useState("");
  const [savedCookie, setSavedCookie] = useState("");
  const [isSaving, setIsSaving] = useState(false);
  const [status, setStatus] = useState<{
    kind: "ok" | "error";
    text: string;
  } | null>(null);
  const [qrLogin, setQrLogin] = useState<BilibiliLoginQRCode | null>(null);
  const [qrOpen, setQrOpen] = useState(false);
  const [qrLoading, setQrLoading] = useState(false);
  const [qrStatus, setQrStatus] = useState<
    "loading" | "not_scanned" | "scanned" | "expired" | "error"
  >("loading");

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
    setQrLogin(null);
    try {
      const result = await createBilibiliLoginQRCode();
      setQrLogin(result);
      setQrStatus("not_scanned");
    } catch {
      setQrStatus("error");
    } finally {
      setQrLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!qrOpen || !qrLogin) return;
    let alive = true;
    let busy = false;
    let failCount = 0;
    const timer = window.setInterval(async () => {
      if (busy) return;
      busy = true;
      try {
        const result = await pollBilibiliLoginStatus(qrLogin.qrcodeKey);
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
          setStatus({ kind: "ok", text: t("plugins.bili_comments.qr_success") });
          setQrOpen(false);
          setQrLogin(null);
          // 扫码成功后整页刷新一次：播放器只在挂载时用当时的 Cookie 换流，
          // 不刷新就还是旧的 720P 直链（用户 2026-11-30 反馈）。
          window.setTimeout(() => window.location.reload(), 600);
          return;
        }
        if (result.status === "expired") {
          setQrStatus("expired");
          return;
        }
        setQrStatus(result.status === "scanned" ? "scanned" : "not_scanned");
      } catch {
        // 单次轮询失败多为网络抖动，连续失败若干次才判错，避免「扫码后状态获取失败」直接中断。
        failCount += 1;
        if (alive && failCount >= 5) setQrStatus("error");
      } finally {
        busy = false;
      }
    }, 1500);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [qrOpen, qrLogin, t]);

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
      setStatus({ kind: "ok", text: t("plugins.bili_comments.saved") });
    } catch (error) {
      setStatus({
        kind: "error",
        text:
          error instanceof ApiError
            ? error.message
            : t("plugins.bili_comments.save_failed"),
      });
    } finally {
      setIsSaving(false);
    }
  }, [cookie, t]);

  useSettingsDirty(
    "bilicomments",
    isDirty,
    t("plugins.bili_comments.dirty_label"),
    handleSave,
  );

  return (
    <section className="space-y-2.5">
      <div className="min-w-0">
        <div className="text-sm font-medium">
          {t("plugins.bili_comments.label")}
        </div>
        <div className="text-xs leading-relaxed text-muted-foreground">
          {t("plugins.bili_comments.description")}
        </div>
      </div>

      <TextArea
        aria-label={t("plugins.bili_comments.label")}
        value={cookie}
        onChange={(event) => setCookie(event.target.value)}
        rows={2}
        className="w-full font-mono text-xs"
        placeholder="SESSDATA=...; bili_jct=..."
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
          {t("plugins.bili_comments.qr_login")}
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
        <Modal.Backdrop isOpen={qrOpen} onOpenChange={(open) => !open && setQrOpen(false)}>
          <Modal.Container>
            <Modal.Dialog className="max-w-md">
              <Modal.CloseTrigger />
              <div className="text-sm font-medium">
                {t("plugins.bili_comments.qr_title")}
              </div>
              <div className="mt-1 text-xs leading-relaxed text-muted-foreground">
                {t("plugins.bili_comments.qr_hint")}
              </div>
              <div className="mt-4 flex flex-col items-center gap-3">
                {qrLogin ? (
                  <img
                    src={qrLogin.image}
                    alt={t("plugins.bili_comments.qr_title")}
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
                      ? t("plugins.bili_comments.qr_scanned")
                      : qrStatus === "expired"
                        ? t("plugins.bili_comments.qr_expired")
                        : qrStatus === "error"
                          ? t("plugins.bili_comments.qr_failed")
                          : t("plugins.bili_comments.qr_not_scanned")}
                </div>
                <div className="text-center text-[11px] leading-relaxed text-muted-foreground">
                  {t("plugins.bili_comments.qr_mobile_hint")}
                </div>
                {qrStatus === "expired" || qrStatus === "error" ? (
                  <Button size="sm" variant="secondary" onPress={() => void startQrLogin()}>
                    {t("plugins.bili_comments.qr_refresh")}
                  </Button>
                ) : null}
              </div>
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>
    </section>
  );
}
