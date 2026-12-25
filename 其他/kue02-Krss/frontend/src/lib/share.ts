/**
 * 分享（56 批 · 分享 MVP）。
 *
 * 只做「前端能直接完成」的分享：复制链接 / 复制 Markdown / 跳到各平台
 * 的 Web 分享 Intent / 系统分享（`navigator.share`）。不依赖后端。
 */

export type ShareTargetId =
  | "copy_link"
  | "copy_markdown"
  | "x"
  | "weibo"
  | "telegram"
  | "email"
  | "wechat"
  | "copy_deeplink";

export interface ShareTarget {
  id: ShareTargetId;
  /** i18n key（`entry.share_*`）。 */
  labelKey: string;
}

function isHttpUrl(url: string | undefined): url is string {
  if (!url) return false;
  return /^https?:\/\//i.test(url);
}

/** 复制 Markdown 链接的文本：`[title](url)`。 */
export function buildShareMarkdown(url: string, title?: string): string {
  return `[${title ?? url}](${url})`;
}

/**
 * 根据条目生成可用的分享目标。没有可分享链接时只保留「复制链接」（禁用态由 UI 处理）。
 */
export function buildShareTargets(entry: {
  url?: string;
  id?: string | number;
}): ShareTarget[] {
  const targets: ShareTarget[] = [
    { id: "copy_link", labelKey: "entry.share_copy_link" },
  ];
  if (!isHttpUrl(entry.url)) return targets;

  targets.push(
    { id: "x", labelKey: "entry.share_x" },
    { id: "weibo", labelKey: "entry.share_weibo" },
    { id: "telegram", labelKey: "entry.share_telegram" },
    { id: "email", labelKey: "entry.share_email" },
    { id: "wechat", labelKey: "entry.share_wechat" },
    { id: "copy_markdown", labelKey: "entry.share_copy_markdown" },
  );
  if (entry.id !== undefined && entry.id !== "") {
    targets.push({ id: "copy_deeplink", labelKey: "entry.share_copy_deeplink" });
  }
  return targets;
}

/** App 深链：与 MCP 资源 URI 一致，`krss://entry/<id>`。 */
export function buildEntryDeepLink(id: string | number): string {
  return `krss://entry/${id}`;
}

/** 复制给微信的纯文本：`标题 链接`（微信不支持 Web 分享 Intent）。 */
export function buildWechatShareText(url: string, title?: string): string {
  return `${title ?? url} ${url}`;
}

/** 生成各平台 Web 分享 Intent 的地址（`url` 与 `title` 都会做编码）。 */
export function shareHref(id: ShareTargetId, url: string, title?: string): string {
  const u = encodeURIComponent(url);
  const t = encodeURIComponent(title ?? "");
  switch (id) {
    case "x":
      return `https://twitter.com/intent/tweet?url=${u}&text=${t}`;
    case "weibo":
      return `https://service.weibo.com/share/share.php?url=${u}&title=${t}`;
    case "telegram":
      return `https://t.me/share/url?url=${u}&text=${t}`;
    case "email":
      return `mailto:?subject=${t}&body=${encodeURIComponent(`${title ?? ""} ${url}`)}`;
    case "copy_link":
    case "copy_markdown":
    case "wechat":
    case "copy_deeplink":
    default:
      return url;
  }
}

/**
 * 系统分享（移动端原生分享面板）。不可用或用户取消时返回 false。
 */
export async function shareNative(data: {
  url: string;
  title?: string;
  text?: string;
}): Promise<boolean> {
  if (typeof navigator === "undefined" || typeof navigator.share !== "function") {
    return false;
  }
  try {
    await navigator.share({
      url: data.url,
      title: data.title,
      text: data.text,
    });
    return true;
  } catch {
    return false;
  }
}
