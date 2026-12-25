import { useTranslation } from "react-i18next";
import { SandboxFrame } from "./SandboxFrame";
import { useContributions } from "./useContributions";
import type { Surface } from "./surfaces";

/**
 * 富面板挂点（`entry.detail.footer`）的前端容器。
 *
 * 插件可以在贡献里声明 `page`（插件包内的 HTML 入口）+ 可选的 `match`（主机后缀）。
 * 这里把「声明了 page、且当前条目 URL 命中 match（或没写 match）」的贡献挑出来，
 * 每条渲染成一个沙箱 iframe 面板；**一条都没有时不渲染任何东西**（连容器和占位都不出），
 * 这样停用评论插件后，视频详情页不会残留「评论」空壳或「即将上线」。
 *
 * 后端已经做完安全校验：只有声明了 `ui:custom` 权限的插件、且 surface 是
 * `entry.detail.footer` 的贡献才会带上 `page`（见 registry.go 的 sanitizeContributions），
 * 所以这里可以放心把 page 塞进沙箱。
 */
export type PluginPanelEntry = {
  id: string;
  title?: string;
  url?: string;
  /** 条目所属订阅：插件代抓按它解析代理（订阅 → 文件夹 → 全局，含智能档） */
  feedId?: string;
};

export type PluginPanelProps = {
  /** 面板挂点，目前只有 `entry.detail.footer` */
  surface: Surface;
  /** 当前条目：只给身份，插件正文自己按权限走 bridge 拿 */
  entry: PluginPanelEntry;
};

/**
 * 主机后缀匹配：`hostMatches("https://www.bilibili.com/video/x", "bilibili.com")` → true。
 *
 * `match` 支持用逗号分隔多个后缀（如 `youtube.com,youtu.be`），命中任意一个即可。
 * 取 `new URL(url).hostname` 小写后比较：等于后缀，或以 `.`+后缀 结尾。
 * 这么比避免 `evil-bilibili.com` 命中 `bilibili.com`；url 非法（空 / 相对 / 非 http）返回 false。
 */
export function hostMatches(url: string | undefined, match: string): boolean {
  if (!url || !match) return false;
  let hostname: string;
  try {
    hostname = new URL(url).hostname.toLowerCase();
  } catch {
    return false;
  }
  return match.split(",").some((raw) => {
    const target = raw.trim().toLowerCase().replace(/^\.+/, "");
    if (!target) return false;
    return hostname === target || hostname.endsWith(`.${target}`);
  });
}

export function PluginPanel({ surface, entry }: PluginPanelProps) {
  const { i18n } = useTranslation();
  const items = useContributions(surface).filter(
    (it) => Boolean(it.page) && (!it.match || hostMatches(entry.url, it.match)),
  );

  if (items.length === 0) {
    // 没有启用的评论插件：整块不渲染（用户要求：停用插件后不显示任何评论相关内容）。
    return null;
  }

  return (
    <>
      {items.map((it) => (
        <section
          key={`${it.plugin}/${it.id}`}
          data-slot="entry.video.comments"
          className="mt-6 rounded-xl border border-border/60 bg-card/50 p-4"
        >
          {/* 标题由插件面板自己渲染（如「评论 · 242,569」），宿主不再重复画一层 */}
          <div className="h-[70vh] max-h-[640px] min-h-[360px] w-full overflow-hidden rounded-lg sm:h-[480px] sm:max-h-none sm:min-h-0">
            <SandboxFrame
              pluginId={it.plugin}
              page={it.page}
              title={it.label || "plugin panel"}
              permissions={it.permissions}
              entry={entry}
              locale={i18n.language}
              className="h-full w-full"
            />
          </div>
        </section>
      ))}
    </>
  );
}
