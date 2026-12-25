import { useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";

interface ZhihuVerifyPanelProps {
  /** 同源代理地址（/account/unhuman?...&zk=<二维码会话 key>） */
  src: string;
  /** 正在重新拉起二维码 */
  busy?: boolean;
  /** 页面提示「验证成功」时自动触发 */
  onVerified: () => void;
  /** 用户手动确认已完成验证 */
  onContinue: () => void;
}

/**
 * 知乎安全验证内嵌面板：在弹窗内加载代理后的 unhuman 页面，完成验证后自动续扫。
 *
 * 验证页的接口由后端代理并复用该二维码会话的 cookie jar；页面脚本检测到「验证成功」
 * 后 postMessage 给宿主，宿主随即用 Session 的 cookie 重新拉起二维码。
 */
export function ZhihuVerifyPanel({
  src,
  busy = false,
  onVerified,
  onContinue,
}: ZhihuVerifyPanelProps) {
  const { t } = useTranslation();
  const frameRef = useRef<HTMLIFrameElement | null>(null);
  const notifiedRef = useRef(false);

  useEffect(() => {
    notifiedRef.current = false;
  }, [src]);

  useEffect(() => {
    const onMessage = (event: MessageEvent) => {
      const frame = frameRef.current?.contentWindow;
      if (!frame || event.source !== frame) return;
      if (typeof event.origin !== "string" || event.origin !== window.location.origin) {
        return;
      }
      const data = event.data as { type?: unknown } | null;
      if (data?.type !== "krss-zhihu-verified" || notifiedRef.current) return;
      notifiedRef.current = true;
      onVerified();
    };
    window.addEventListener("message", onMessage);
    return () => window.removeEventListener("message", onMessage);
  }, [onVerified]);

  return (
    <div className="flex w-full flex-col gap-3">
      <iframe
        ref={frameRef}
        src={src}
        title={t("plugins.zhihu_comments.qr_verify_title")}
        className="h-[440px] max-h-[62vh] min-h-[360px] w-full rounded-xl border border-border/70 bg-white"
      />
      <Button
        size="sm"
        variant="secondary"
        isDisabled={busy}
        onPress={onContinue}
      >
        {busy
          ? t("plugins.zhihu_comments.qr_verify_continuing")
          : t("plugins.zhihu_comments.qr_verify_continue")}
      </Button>
    </div>
  );
}
