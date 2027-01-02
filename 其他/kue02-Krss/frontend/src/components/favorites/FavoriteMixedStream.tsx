import { useTranslation } from "react-i18next";
import { Play } from "lucide-react";
import { cn } from "@/lib/utils";
import { useFavoriteItemAI } from "@/hooks/useFavorites";
import type { FavoriteItem, FavoriteKind } from "@/types/favorites";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import {
  favoriteKindBadgeClass,
  favoriteKindGradient,
  favoriteKindIcons,
  favoriteSourceGradient,
  formatFavoriteDate,
  getFavoriteSourceMeta,
} from "./favorites-meta";
import { FavoriteStatsMeta, FavoriteStatsTags } from "./FavoriteStatsRow";

interface FavoriteMixedStreamProps {
  items: FavoriteItem[];
  selectedFavoriteId: string | null;
  onSelectFavorite: (id: string) => void;
  /** 全局自动翻译开关：开启后卡片优先显示缓存译文标题 / 摘要，无译文静默回退原文。 */
  autoTranslate?: boolean;
}

/**
 * 收藏视图「混合布局」——与推荐 / 全部视图的混排流同款节奏：
 * 居中列（`max-w-[clamp(45ch,60vw,65ch)]`）、行间留白、`rounded-xl` 卡片与统一的 hover / 选中态。
 *
 * 按 `item.kind` 分形态渲染，颜色 / 图标全部复用 `favorites-meta` 的既有体系（不新建颜色）：
 * - video       16:9 封面 + 居中播放徽标，下方标题 + 作者
 * - picture     大图（rounded-xl、宽满、max-h≈340） + 标题
 * - article     标题 + 摘要 + 右侧可选缩略图
 * - podcast     横向行：方形封面 + 标题 / 作者
 * - social      正文 / 摘要文本块 + 标题
 * - notification / other  meta 行 + 标题 + 摘要
 *
 * 每张卡都是 `data-pull-row` 的下拉刷新行，点击 `onSelectFavorite(item.id)`。
 */
export function FavoriteMixedStream({
  items,
  selectedFavoriteId,
  onSelectFavorite,
  autoTranslate = false,
}: FavoriteMixedStreamProps) {
  return (
    <div
      data-testid="favorite-mixed-stream"
      className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] space-y-2 px-3 py-2"
    >
      {items.map((item) => (
        <FavoriteMixedCard
          key={item.id}
          item={item}
          selected={selectedFavoriteId === item.id}
          onSelect={() => onSelectFavorite(item.id)}
          autoTranslate={autoTranslate}
        />
      ))}
    </div>
  );
}

/** 无封面时的兜底：来源渐变 + 形态渐变 + 形态图标 */
function CoverFallback({
  source,
  kind,
  className,
}: {
  source: string;
  kind: FavoriteKind;
  className?: string;
}) {
  const KindIcon = favoriteKindIcons[kind] ?? favoriteKindIcons.other;
  return (
    <div
      className={cn(
        "flex items-center justify-center bg-gradient-to-br text-muted-foreground",
        favoriteSourceGradient(source),
        favoriteKindGradient[kind],
        className,
      )}
    >
      <KindIcon className="size-5 opacity-60" />
    </div>
  );
}

function FavoriteMixedCard({
  item,
  selected,
  onSelect,
  autoTranslate = false,
}: {
  item: FavoriteItem;
  selected: boolean;
  onSelect: () => void;
  autoTranslate?: boolean;
}) {
  const { t } = useTranslation();
  const ai = useFavoriteItemAI(item.id, autoTranslate);
  const sourceNames = useFavoriteFilterStore((state) => state.sourceNames);
  const meta = getFavoriteSourceMeta(item.source, sourceNames[item.source]);
  const savedLabel = formatFavoriteDate(item.savedAt);
  const kind = item.kind ?? "other";
  const kindLabel = t(`favorites.kind_${kind}`);
  const KindIcon = favoriteKindIcons[kind] ?? favoriteKindIcons.other;
  const translatedTitle = ai?.translatedTitle?.trim();
  const translatedSummary = ai?.translatedSummary?.trim();
  const title = translatedTitle || item.title || item.url;
  const summary = translatedSummary || item.summary;

  const metaRow = (
    <div className="flex items-center gap-1.5 text-[0.6875rem] text-muted-foreground">
      <span
        className={cn("shrink-0 rounded px-1.5 py-px font-medium", meta.badgeClass)}
      >
        {meta.label}
      </span>
      <span
        className={cn(
          "inline-flex shrink-0 items-center gap-0.5 rounded px-1.5 py-px font-medium",
          favoriteKindBadgeClass[kind],
        )}
      >
        <KindIcon className="size-3 shrink-0" aria-hidden />
        {kindLabel}
      </span>
      {item.folder && <span className="min-w-0 truncate">{item.folder}</span>}
      {savedLabel && (
        <span className="ml-auto shrink-0 tabular-nums">{savedLabel}</span>
      )}
    </div>
  );

  const repoAvatar = item.stats && item.coverUrl?.trim() ? item.coverUrl.trim() : "";
  const titleNode = (
    <div
      className="flex items-start gap-2"
      title={translatedTitle ? item.title : undefined}
    >
      {repoAvatar && (
        <img
          src={repoAvatar}
          alt=""
          loading="lazy"
          referrerPolicy="no-referrer"
          data-repo-icon
          className="mt-0.5 size-5 shrink-0 rounded-[5px] object-cover"
          onError={(event) => {
            event.currentTarget.style.display = "none";
          }}
        />
      )}
      <div className="line-clamp-2 min-w-0 text-[15px] font-semibold leading-snug text-foreground">
        {title}
      </div>
    </div>
  );

  let body: React.ReactNode;
  switch (kind) {
    case "video":
      body = (
        <>
          <div className="relative mt-2 aspect-video w-full overflow-hidden rounded-xl bg-secondary/60">
            {item.coverUrl ? (
              <img
                src={item.coverUrl}
                alt=""
                loading="lazy"
                referrerPolicy="no-referrer"
                className="size-full object-cover"
              />
            ) : (
              <CoverFallback
                source={item.source}
                kind={kind}
                className="size-full"
              />
            )}
            <span className="absolute inset-0 flex items-center justify-center">
              <span className="flex size-11 items-center justify-center rounded-full bg-black/50 text-white backdrop-blur-sm">
                <Play className="size-5 fill-current" />
              </span>
            </span>
          </div>
          <div className="mt-2 space-y-1">
            {titleNode}
            {item.author && (
              <div className="truncate text-[0.75rem] text-muted-foreground">
                {item.author}
              </div>
            )}
          </div>
        </>
      );
      break;
    case "picture":
      body = (
        <>
          <div className="mt-2 w-full overflow-hidden rounded-xl bg-secondary/60">
            {item.coverUrl ? (
              <img
                src={item.coverUrl}
                alt=""
                loading="lazy"
                referrerPolicy="no-referrer"
                className="max-h-[340px] w-full object-cover"
              />
            ) : (
              <CoverFallback
                source={item.source}
                kind={kind}
                className="h-56 w-full"
              />
            )}
          </div>
          <div className="mt-2">{titleNode}</div>
        </>
      );
      break;
    case "podcast":
      body = (
        <div className="mt-2 flex gap-3">
          <div className="relative size-14 shrink-0 overflow-hidden rounded-lg bg-secondary/60">
            {item.coverUrl ? (
              <img
                src={item.coverUrl}
                alt=""
                loading="lazy"
                referrerPolicy="no-referrer"
                className="size-full object-cover"
              />
            ) : (
              <CoverFallback
                source={item.source}
                kind={kind}
                className="size-full"
              />
            )}
          </div>
          <div className="min-w-0 flex-1 space-y-1">
            {titleNode}
            {item.author && (
              <div className="truncate text-[0.75rem] text-muted-foreground">
                {item.author}
              </div>
            )}
          </div>
        </div>
      );
      break;
    case "social":
      body = (
        <div className="mt-2 space-y-1">
          {summary && (
            <p className="line-clamp-4 whitespace-pre-line break-words text-[13px] leading-relaxed text-foreground/90">
              {summary}
            </p>
          )}
          {summary !== title && (
            <div className="line-clamp-2 text-[15px] font-semibold leading-snug text-foreground">
              {title}
            </div>
          )}
          {item.author && (
            <div className="truncate text-[0.75rem] text-muted-foreground">
              {item.author}
            </div>
          )}
        </div>
      );
      break;
    case "article":
      body = (
        <div className="mt-2 flex gap-3">
          <div className="min-w-0 flex-1 space-y-1">
            {titleNode}
            {summary && (
              <p className="line-clamp-2 text-[13px] leading-relaxed text-muted-foreground">
                {summary}
              </p>
            )}
            {item.author && (
              <div className="truncate text-[0.75rem] text-muted-foreground">
                {item.author}
              </div>
            )}
          </div>
          {item.coverUrl && (
            <div className="h-16 w-24 shrink-0 overflow-hidden rounded-lg bg-secondary/60">
              <img
                src={item.coverUrl}
                alt=""
                loading="lazy"
                referrerPolicy="no-referrer"
                className="size-full object-cover"
              />
            </div>
          )}
        </div>
      );
      break;
    case "notification":
    case "other":
    default:
      body = (
        <div className="mt-2 space-y-1">
          {titleNode}
          {summary && (
            <p className="line-clamp-2 text-[13px] leading-relaxed text-muted-foreground">
              {summary}
            </p>
          )}
          {item.author && (
            <div className="truncate text-[0.75rem] text-muted-foreground">
              {item.author}
            </div>
          )}
        </div>
      );
      break;
  }

  return (
    <button
      type="button"
      data-testid="favorite-mixed-card"
      data-pull-row
      data-source={item.source}
      data-kind={kind}
      data-selected={selected ? "true" : undefined}
      onClick={onSelect}
      className={cn(
        "group block w-full rounded-xl px-3 py-3 text-left transition-colors",
        selected
          ? "bg-secondary/70"
          : "hover:bg-item-hover/70 active:bg-item-hover",
      )}
    >
      {metaRow}
      <FavoriteStatsMeta stats={item.stats} className="mt-1" />
      {body}
      <FavoriteStatsTags stats={item.stats} className="mt-2.5" />
    </button>
  );
}
