/**
 * 分享菜单（56 批 · 分享 MVP）。
 *
 * 工具栏上的分享入口：HeroUI Popover 弹出分享目标列表。
 * 只做前端能直接完成的分享：复制链接 / 复制 Markdown / 各平台 Web 分享 Intent / 系统分享。
 */
import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Popover } from "@heroui/react";
import {
  Copy,
  Link,
  Link2,
  Mail,
  MessageCircle,
  MessageSquare,
  Send,
  Share2,
  Smartphone,
} from "lucide-react";

import { copyToClipboard } from "@/stores/toast-store";
import {
  buildEntryDeepLink,
  buildShareMarkdown,
  buildShareTargets,
  buildWechatShareText,
  shareHref,
  shareNative,
  type ShareTargetId,
} from "@/lib/share";
import type { Entry } from "@/types/api";

const TARGET_ICON: Record<ShareTargetId, typeof Link2> = {
  copy_link: Link2,
  copy_markdown: Copy,
  x: Share2,
  weibo: MessageCircle,
  telegram: Send,
  email: Mail,
  wechat: MessageSquare,
  copy_deeplink: Link,
};

export function ShareMenu({ entry }: { entry: Entry }) {
  const { t } = useTranslation();
  const [open, setOpen] = useState(false);

  const url = entry.url && /^https?:\/\//i.test(entry.url) ? entry.url : null;
  const title = entry.title ?? t("entry.untitled");
  const targets = buildShareTargets({ url: url ?? undefined, id: entry.id });
  const canNativeShare =
    typeof navigator !== "undefined" && typeof navigator.share === "function";

  const handleSelect = async (id: ShareTargetId) => {
    if (!url) return;
    switch (id) {
      case "copy_link":
        await copyToClipboard(url, t("entry.share_copied"));
        break;
      case "copy_markdown":
        await copyToClipboard(buildShareMarkdown(url, title), t("entry.share_copied"));
        break;
      case "wechat":
        await copyToClipboard(buildWechatShareText(url, title), t("entry.share_copied"));
        break;
      case "copy_deeplink":
        await copyToClipboard(buildEntryDeepLink(entry.id), t("entry.share_copied"));
        break;
      case "x":
      case "weibo":
      case "telegram":
      case "email":
        window.open(shareHref(id, url, title), "_blank", "noopener,noreferrer");
        break;
      default:
        break;
    }
    setOpen(false);
  };

  const handleNative = async () => {
    if (!url) return;
    await shareNative({ url, title });
    setOpen(false);
  };

  return (
    <Popover.Root isOpen={open} onOpenChange={setOpen}>
      <Popover.Trigger>
        <Button
          isIconOnly
          size="sm"
          variant="ghost"
          aria-label={t("entry.toolbar_share")}
          className="no-drag-region flex size-9 min-w-9 items-center justify-center text-muted-foreground hover:text-foreground"
        >
          <Share2 className="size-[18px]" />
        </Button>
      </Popover.Trigger>
      <Popover.Content className="w-56 p-1">
        <div className="flex flex-col">
          {targets.map((target) => {
            const Icon = TARGET_ICON[target.id];
            return (
              <button
                key={target.id}
                type="button"
                onClick={() => handleSelect(target.id)}
                className="flex w-full items-center gap-2.5 rounded-lg px-3 py-2 text-left text-sm text-foreground transition-colors hover:bg-item-hover"
              >
                <Icon className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
                <span className="truncate">{t(target.labelKey)}</span>
              </button>
            );
          })}
          {canNativeShare && url ? (
            <button
              type="button"
              onClick={handleNative}
              className="flex w-full items-center gap-2.5 rounded-lg px-3 py-2 text-left text-sm text-foreground transition-colors hover:bg-item-hover"
            >
              <Smartphone className="size-4 shrink-0 text-muted-foreground" aria-hidden="true" />
              <span className="truncate">{t("entry.share_native")}</span>
            </button>
          ) : null}
        </div>
      </Popover.Content>
    </Popover.Root>
  );
}
