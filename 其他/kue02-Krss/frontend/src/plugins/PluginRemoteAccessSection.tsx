import { lazy, Suspense, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQuery } from "@tanstack/react-query";
import { Button, Chip, Modal } from "@heroui/react";
import {
  Copy,
  ExternalLink,
  QrCode as QrCodeIcon,
  TriangleAlert,
} from "lucide-react";
import { copyToClipboard } from "@/stores/toast-store";
import {
  fetchRemoteAccess,
  type RemoteAccessEndpoint,
  type RemoteAccessItem,
} from "@/plugins/remote-access";
import { isSafeHref } from "@/plugins/areas";
import type { PluginMeta } from "@/plugins/types";

// 二维码库只在打开二维码弹窗时用到，按需加载避免撑大主入口包。
const QrCodeSvg = lazy(async () => {
  const mod = await import("@/plugins/QrCode");
  return { default: mod.QrCodeSvg };
});

/** 声明该权限的插件会在卡片内挂远程访问区块（manifest permissions 通用匹配，不按 id 硬编码）。 */
export const REMOTE_ACCESS_PERMISSION = "remote.access";

/** 远程访问清单轮询间隔（3–5s 区间内取中值）。 */
const POLL_INTERVAL_MS = 4000;

interface StateBadge {
  badgeClass: string;
  labelKey: string;
}

/** 8 种状态的语义色与文案键；颜色全部取项目 design token，不硬编码色值。 */
const STATE_BADGES: Record<string, StateBadge> = {
  running: { badgeClass: "bg-success/10 text-success", labelKey: "remote_access.state_running" },
  starting: { badgeClass: "bg-warning/15 text-foreground", labelKey: "remote_access.state_starting" },
  needs_login: { badgeClass: "bg-warning/15 text-foreground", labelKey: "remote_access.state_needs_login" },
  unconfigured: { badgeClass: "bg-secondary text-muted-foreground", labelKey: "remote_access.state_unconfigured" },
  stopped: { badgeClass: "bg-secondary text-muted-foreground", labelKey: "remote_access.state_stopped" },
  disabled: { badgeClass: "bg-secondary text-muted-foreground", labelKey: "remote_access.state_disabled" },
  unauthorized: { badgeClass: "bg-warning/15 text-foreground", labelKey: "remote_access.state_unauthorized" },
  error: { badgeClass: "bg-destructive/10 text-destructive", labelKey: "remote_access.state_error" },
};

const FALLBACK_BADGE: StateBadge = {
  badgeClass: "bg-secondary text-muted-foreground",
  labelKey: "remote_access.state_unknown",
};

/**
 * 挂在声明了 `remote.access` 权限的插件卡片内部的通用远程访问区块。
 *
 * 不写死任何具体插件：区块内容由 `GET /api/remote-access` 下发的条目决定。
 * - 清单按 4s 轮询刷新；区块卸载后查询 observer 销毁，轮询自动停止；
 * - 只展示状态徽章、说明、错误、登录外链与访问地址（复制 / 二维码）；
 *   启停开关、授权面板、settings.schema 表单沿用插件卡片既有能力，这里不重复。
 * - 加载中 / 拉取失败 / 清单里没有本插件条目时不崩，按空态兜底。
 */
export function PluginRemoteAccessSection({ plugin }: { plugin: PluginMeta }) {
  const { t } = useTranslation();
  const [qrFor, setQrFor] = useState<RemoteAccessEndpoint | null>(null);

  const { data: items, isPending, isError } = useQuery({
    queryKey: ["remote-access"],
    queryFn: fetchRemoteAccess,
    refetchInterval: POLL_INTERVAL_MS,
    refetchOnWindowFocus: true,
  });

  const item: RemoteAccessItem | undefined = (items ?? []).find(
    (entry) => entry.pluginId === plugin.id,
  );

  if (isPending) return null;
  if (isError || !item) {
    // 读不到清单不阻塞插件卡片；失败给一句轻量提示，无条目则静默。
    if (isError) {
      return (
        <p role="alert" className="px-3.5 py-2 text-xs text-destructive">
          {t("remote_access.load_failed")}
        </p>
      );
    }
    return null;
  }

  const badge = STATE_BADGES[item.state] ?? FALLBACK_BADGE;
  const loginEndpoint = item.endpoints.find(
    (endpoint) => endpoint.kind === "login",
  );
  const publicEndpoints = item.endpoints.filter(
    (endpoint) => endpoint.kind !== "login",
  );
  const qrSafe = qrFor !== null && isSafeHref(qrFor.url);

  return (
    <div className="space-y-2.5 border-t border-border/50 px-3.5 py-3">
      <div className="flex flex-wrap items-center gap-2">
        <span className="text-sm font-medium text-foreground">
          {t("remote_access.title")}
        </span>
        <Chip
          size="sm"
          variant="tertiary"
          className={badge.badgeClass}
          data-testid="remote-access-state"
          data-state={item.state}
        >
          {t(badge.labelKey)}
        </Chip>
        {loginEndpoint && isSafeHref(loginEndpoint.url) && (
          <a
            href={loginEndpoint.url}
            target="_blank"
            rel="noopener noreferrer"
            className="inline-flex items-center gap-1 text-xs text-primary underline underline-offset-2"
          >
            {t("remote_access.login_link")}
            <ExternalLink className="size-3" aria-hidden />
          </a>
        )}
      </div>

      {item.message && (
        <p className="text-xs leading-relaxed text-muted-foreground">
          {item.message}
        </p>
      )}
      {item.state === "error" && item.error && (
        <div className="flex items-start gap-2 rounded-md bg-destructive/10 px-2.5 py-2">
          <TriangleAlert
            className="mt-0.5 size-3.5 shrink-0 text-destructive"
            aria-hidden
          />
          <p className="min-w-0 break-all text-xs leading-relaxed text-destructive">
            {item.error}
          </p>
        </div>
      )}

      {publicEndpoints.length > 0 && (
        <div className="space-y-2 pt-1">
          {publicEndpoints.map((endpoint, index) => (
            <EndpointRow
              key={`${endpoint.url}:${index}`}
              endpoint={endpoint}
              onCopy={() =>
                void copyToClipboard(
                  endpoint.url,
                  t("remote_access.copied"),
                  t("remote_access.copy_failed"),
                )
              }
              onShowQr={() => {
                if (isSafeHref(endpoint.url)) setQrFor(endpoint);
              }}
            />
          ))}
        </div>
      )}

      <Modal>
        <Button className="hidden" aria-hidden />
        <Modal.Backdrop
          isOpen={qrSafe}
          onOpenChange={(open) => {
            if (!open) setQrFor(null);
          }}
        >
          <Modal.Container>
            <Modal.Dialog className="max-w-md">
              <Modal.CloseTrigger />
              <div className="text-sm font-medium">
                {t("remote_access.qr_title")}
              </div>
              {qrFor && qrSafe && (
                <div className="mt-4 flex flex-col items-center gap-3">
                  <Suspense
                    fallback={
                      <div
                        className="h-48 w-full animate-pulse rounded-lg bg-secondary"
                        aria-hidden
                      />
                    }
                  >
                    <QrCodeSvg url={qrFor.url} />
                  </Suspense>
                  <div className="w-full min-w-0 text-center">
                    {qrFor.label && (
                      <div className="text-xs text-muted-foreground">
                        {qrFor.label}
                      </div>
                    )}
                    <a
                      href={qrFor.url}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="break-all text-xs text-primary underline underline-offset-2"
                    >
                      {qrFor.url}
                    </a>
                  </div>
                  <p className="text-center text-[11px] leading-relaxed text-muted-foreground">
                    {t("remote_access.qr_hint")}
                  </p>
                </div>
              )}
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>
    </div>
  );
}

function EndpointRow({
  endpoint,
  onCopy,
  onShowQr,
}: {
  endpoint: RemoteAccessEndpoint;
  onCopy: () => void;
  onShowQr: () => void;
}) {
  const { t } = useTranslation();
  const safeUrl = isSafeHref(endpoint.url);

  return (
    <div
      data-testid="remote-access-endpoint"
      data-url={endpoint.url}
      className="flex flex-wrap items-center gap-x-2 gap-y-1.5 rounded-md border border-border/60 px-3 py-2"
    >
      <div className="min-w-0 flex-1 basis-40">
        {endpoint.label && (
          <div className="text-[11px] text-muted-foreground">{endpoint.label}</div>
        )}
        {safeUrl ? (
          <a
            href={endpoint.url}
            target="_blank"
            rel="noopener noreferrer"
            className="block break-all text-xs text-foreground underline-offset-2 hover:underline"
          >
            {endpoint.url}
          </a>
        ) : (
          <span className="block break-all text-xs text-muted-foreground">
            {endpoint.url}
          </span>
        )}
      </div>
      <div className="flex shrink-0 items-center gap-1.5">
        <Button
          size="sm"
          variant="tertiary"
          isIconOnly
          aria-label={t("remote_access.copy")}
          onPress={onCopy}
        >
          <Copy className="size-3.5" aria-hidden />
        </Button>
        {safeUrl && (
          <Button
            size="sm"
            variant="tertiary"
            isIconOnly
            aria-label={t("remote_access.qr_title")}
            onPress={onShowQr}
          >
            <QrCodeIcon className="size-3.5" aria-hidden />
          </Button>
        )}
      </div>
    </div>
  );
}
