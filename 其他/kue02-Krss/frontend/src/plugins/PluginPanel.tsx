import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import { SandboxFrame } from "./SandboxFrame";
import type { PluginBridgeFeed } from "./bridge";
import { createPluginNavigate } from "./plugin-navigate";
import { useContributions } from "./useContributions";
import { matchesPanel, normalizeMatch, toPanelSpec } from "./panelSpec";
import type { PluginPanelEntry } from "./panelSpec";
import type { Surface } from "./surfaces";

// 归一 / 匹配逻辑搬到 `./panelSpec.ts`（纯函数，宿主 bridge 也要复用，避免循环依赖）；
// 这里原样再导出，保持既有的对外导入路径不变。
export {
  hostMatches,
  matchesPanel,
  normalizeMatch,
  toPanelSpec,
} from "./panelSpec";
export type { PluginPanelEntry } from "./panelSpec";

/**
 * 富面板挂点（`entry.detail.footer`）的前端容器。
 *
 * 插件可以在贡献里声明 `page`（插件包内的 HTML 入口）+ 可选的匹配谓词：
 *   - 旧形态：`match` 是主机后缀字符串（如 bilibili.com / 逗号分隔多个）；
 *   - 新形态（契约 v2 §5.4）：对象谓词 `{ types?, feedIds?, hosts? }`，三者同时满足才命中，
 *     维度为空 = 该维度不限。对象写在 `matchSpec`（后端 json 键）；或把 JSON 的 `match`
 *     写成对象（后端 UnmarshalJSON 会归一到 matchSpec）。
 * 这里把贡献归一成 {@link PluginPanelSpec}，挑出「有 page、且当前条目命中匹配谓词」的，按
 * `order` 稳定升序渲染，每条一个沙箱 iframe 面板；**一条都没有时不渲染任何东西**
 * （连容器和占位都不出），这样停用评论插件后，视频详情页不会残留「评论」空壳。
 *
 * 后端已经做完安全校验：只有声明了 `ui:custom` 权限的插件、且 surface 是
 * `entry.detail.footer` / `settings.section` / `feed.edit` 的贡献才会带上 `page`
 * （见 registry.go 的 sanitizeContributions），所以这里可以放心把 page 塞进沙箱。
 */
export type PluginPanelProps = {
  /** 面板挂点：`entry.detail.footer` / `settings.section` / `feed.edit` */
  surface: Surface;
  /** 当前条目：只给身份，插件正文自己按权限走 bridge 拿 */
  entry: PluginPanelEntry;
  /** 当前订阅上下文（可选，`feed.edit` 弹窗面板用）：只给身份，未传时不进 host:init */
  feed?: PluginBridgeFeed;
};

export function PluginPanel({ surface, entry, feed }: PluginPanelProps) {
  const { i18n } = useTranslation();
  // 面板挂点在条目详情 / 设置里：没有列表选择上下文，只接 settings 分支。
  const navigate = useMemo(() => createPluginNavigate({}), []);
  const panels = useContributions(surface)
    .map((contribution) => ({ contribution, spec: toPanelSpec(contribution) }))
    .filter(({ spec }) => Boolean(spec.page) && matchesPanel(normalizeMatch(spec.match), entry))
    // 按 order 升序（缺省 0）。Array.prototype.sort 在现代引擎是稳定的，同 order 保持后端顺序。
    .sort((a, b) => (a.spec.order ?? 0) - (b.spec.order ?? 0));

  if (panels.length === 0) {
    // 没有启用的评论插件：整块不渲染（用户要求：停用插件后不显示任何评论相关内容）。
    return null;
  }

  return (
    <>
      {panels.map(({ contribution, spec }) => (
        <section
          key={`${contribution.plugin}/${contribution.id}`}
          data-slot="entry.video.comments"
          className="mt-6 rounded-xl border border-border/60 bg-card/50 p-4"
        >
          {/* 标题由插件面板自己渲染（如「评论 · 242,569」），宿主不再重复画一层。
              旧 iframe 兼容通道：不再锁固定高度 / 内部滚动，宿主容器随内容自然撑开；
              仅给一个最小兜底高度防止沙箱页塌成一条（未升级插件仍在沙箱内自绘滚动）。 */}
          <div className="min-h-[360px] w-full rounded-lg sm:min-h-[420px]">
            <SandboxFrame
              pluginId={contribution.plugin}
              page={spec.page ?? ""}
              title={spec.title || "plugin panel"}
              permissions={contribution.permissions}
              entry={entry}
              feed={feed}
              locale={i18n.language}
              onNavigate={navigate}
              className="h-full w-full min-h-[360px] border-0 sm:min-h-[420px]"
            />
          </div>
        </section>
      ))}
    </>
  );
}
