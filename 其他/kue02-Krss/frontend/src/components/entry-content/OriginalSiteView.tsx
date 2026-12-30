import { useState } from "react";
import { useTranslation } from "react-i18next";
import { isSafeUrl } from "@/lib/url";

interface OriginalSiteViewProps {
  url: string;
  /** iframe 实际加载的地址；需同源接管的站点由插件走后端代理。缺省等于 url。 */
  frameSrc?: string | null;
  /** 宿主顶栏是 absolute 覆盖时才需要让出 48px；视频详情顶栏在文档流里，传 false。 */
  reserveHeaderSpace?: boolean;
  /** 原文匹配查询尚未 settle：先显示加载占位，不挂载指向原 URL 的 iframe。 */
  pending?: boolean;
}

/**
 * 在阅读栏里直接加载原站。
 *
 * 说明：浏览器里只能用 iframe 内嵌，很多站点会发 X-Frame-Options / CSP frame-ancestors 拒绝，
 * 那种情况 iframe 会是一片空白且前端无法可靠探测，所以解析完成前给状态、完成后留一个出口。
 *
 * 修过的坑：
 * 1. 正文头部（EntryContentHeader）是 absolute 覆盖在内容之上的，这里必须自己让出 48px，
 *    否则提示条会被头部工具条压住（「新标签页打开」也被盖）。
 * 2. 之前那行提示是常驻的整宽栏（py-2），加载完了还白占一行高度（用户：「占了太大空间」）。
 *    现在只在加载中显示细条（py-1 + 转圈），加载完成后整条不再占版面，
 *    出口收成右上角悬浮小胶囊 —— 空白原因（站点拒绝内嵌）写在它的 title 里。
 */
export function OriginalSiteView({ url, frameSrc, reserveHeaderSpace = true, pending = false }: OriginalSiteViewProps) {
  const { t } = useTranslation();
  const [isLoading, setIsLoading] = useState(true);
  // 只允许 http/https 原站地址挂 iframe（历史数据里可能残留 javascript: 等危险 scheme）
  const safeUrl = isSafeUrl(url) ? url : null;
  if (!safeUrl) return null;

  return (
    <div className={reserveHeaderSpace ? "flex h-full min-h-0 w-full flex-col pt-12" : "flex h-full min-h-0 w-full flex-col"}>
      {(pending || isLoading) && (
        <div className="flex items-center gap-2 border-b border-border px-4 py-1 text-xs text-muted-foreground">
          <span className="size-3 shrink-0 animate-spin rounded-full border-2 border-muted-foreground/40 border-t-transparent" />
          <span className="min-w-0 truncate">{t("entry.original_site_loading")}</span>
        </div>
      )}
      <div className="relative min-h-0 flex-1">
        {pending ? (
          // 匹配查询尚未回包：先留空占位，不抢挂原 URL 的 iframe；回包后再挂同源代理或原 URL。
          <div className="size-full bg-surface" />
        ) : (
          <>
            <iframe
              src={frameSrc || url}
              title={t("entry.original_site")}
              onLoad={() => setIsLoading(false)}
              className="size-full bg-surface"
              // 插件代理回来的同源 HTML（frameSrc）保留 allow-same-origin（否则 iframe 内
              // 带鉴权的 /api/proxy/image 子资源请求不发 cookie，图片 401），但去掉
              // allow-scripts：脚本由服务端净化 + CSP script-src 'none' + 此处三层禁止，
              // 不能读宿主 localStorage / 调 /api。直接内嵌的原站 URL 保留交互能力。
              // 直接内嵌原站时不带 allow-same-origin：iframe 以唯一源隔离，读不到宿主 cookie/localStorage，
              // 去掉 allow-forms 与 allow-popups-to-escape-sandbox，弹窗也不能逃逸沙箱。
              sandbox={
                frameSrc
                  ? "allow-same-origin allow-popups allow-popups-to-escape-sandbox"
                  : "allow-scripts allow-popups"
              }
              referrerPolicy="no-referrer"
            />
            {!isLoading && (
              <a
                href={safeUrl}
                target="_blank"
                rel="noopener noreferrer"
                title={t("entry.original_site_hint")}
                className="absolute right-3 top-3 rounded-full border border-border bg-overlay/90 px-2.5 py-1 text-xs text-muted-foreground shadow-nf-md backdrop-blur-md transition-colors duration-200 hover:text-foreground"
              >
                {t("entry.open_in_new_tab")}
              </a>
            )}
          </>
        )}
      </div>
    </div>
  );
}
