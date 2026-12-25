import { useState } from "react";
import { useTranslation } from "react-i18next";
import {
  Filter,
  Globe,
  Layers,
  UserRound,
} from "lucide-react";
import { cn } from "@/lib/utils";
import { useCategoryState } from "@/hooks/useCategoryState";
import { BookmarkIcon, ChevronIcon } from "@/components/ui/icons";
import { feedItemStyles, sidebarItemIconStyles } from "@/components/sidebar/styles";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import type {
  FavoriteAccountInfo,
  FavoriteKind,
  FavoriteSource,
} from "@/types/favorites";
import {
  FAVORITE_KIND_ORDER,
  FAVORITE_SOURCE_ORDER,
  favoriteKindIcons,
  favoriteSourceMeta,
} from "./favorites-meta";

interface FavoritesSidebarFiltersProps {
  /** 计数还没回来时先用侧栏已有的收藏总数兜底 */
  fallbackTotal?: number;
  /** 移动端选完筛选后收起侧栏 Sheet */
  onSelectDone?: () => void;
}

/** 账号头像：优先平台头像，失败/没有时用昵称首字或通用用户图标（对齐来源弹窗）。 */
function FavoriteAccountAvatar({ account }: { account: FavoriteAccountInfo }) {
  const [failed, setFailed] = useState(false);
  const showImage = Boolean(account.avatar) && !failed;
  return (
    <span
      className="relative flex size-4 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary text-[9px] font-semibold text-muted-foreground"
      aria-hidden="true"
    >
      {account.kind === "public" ? (
        <Globe className="size-3" />
      ) : account.name.trim() ? (
        account.name.trim().slice(0, 1).toUpperCase()
      ) : (
        <UserRound className="size-3" />
      )}
      {showImage && (
        <img
          src={account.avatar}
          alt=""
          referrerPolicy="no-referrer"
          loading="lazy"
          className="absolute inset-0 size-full object-cover"
          onError={() => setFailed(true)}
        />
      )}
    </span>
  );
}

interface SourceRowProps {
  filter: { key: FavoriteSource | null; label: string; count: number };
  accounts: FavoriteAccountInfo[];
  activeSource: FavoriteSource | null;
  activeAccount: string | null;
  onSelectSource: (source: FavoriteSource | null) => void;
  onSelectAccount: (source: FavoriteSource, account: string) => void;
}

function FavoriteSourceRow({
  filter,
  accounts,
  activeSource,
  activeAccount,
  onSelectSource,
  onSelectAccount,
}: SourceRowProps) {
  const multiAccount = filter.key !== null && accounts.length > 1;
  const [open, , toggle] = useCategoryState(
    `favorites-source-${filter.key ?? "all"}`,
    false,
  );
  const active = activeSource === filter.key && activeAccount === null;

  return (
    <div>
      <div
        data-testid="favorites-sidebar-source"
        data-source={filter.key ?? "all"}
        data-active={active}
        aria-pressed={active}
        role="button"
        tabIndex={0}
        onClick={() => onSelectSource(filter.key)}
        onKeyDown={(event) => {
          if (event.key === "Enter" || event.key === " ") {
            event.preventDefault();
            onSelectSource(filter.key);
          }
        }}
        className={cn(feedItemStyles, "pl-2.5 text-left")}
      >
        {multiAccount ? (
          <button
            type="button"
            data-testid="favorites-sidebar-source-toggle"
            aria-expanded={open}
            aria-label={filter.label}
            tabIndex={-1}
            onClick={(event) => {
              event.stopPropagation();
              toggle();
            }}
            className={cn(
              "flex size-4 shrink-0 items-center justify-center rounded text-muted-foreground transition-colors hover:text-foreground",
            )}
          >
            <ChevronIcon
              className={cn(
                "size-3.5 transition-transform duration-200",
                open && "rotate-90",
              )}
            />
          </button>
        ) : (
          <span className={sidebarItemIconStyles}>
            {filter.key === null ? (
              <BookmarkIcon className="size-4" />
            ) : (
              <span
                className={cn(
                  "size-2 rounded-full",
                  favoriteSourceMeta[filter.key].dotClass,
                )}
              />
            )}
          </span>
        )}
        <span
          className={cn(
            "min-w-0 grow truncate",
            multiAccount && "font-semibold",
          )}
        >
          {filter.label}
        </span>
        <span className="shrink-0 text-[0.6875rem] tabular-nums text-muted-foreground">
          {filter.count}
        </span>
      </div>

      {multiAccount && open && (
        <div
          className="ml-4 border-l border-border/50 pl-1"
          data-testid="favorites-sidebar-accounts"
        >
          {accounts.map((account) => {
            const accountActive =
              activeSource === filter.key && activeAccount === account.id;
            return (
              <button
                key={account.id}
                type="button"
                data-testid="favorites-sidebar-account"
                data-account={account.id}
                data-source={filter.key ?? undefined}
                data-active={accountActive}
                aria-pressed={accountActive}
                title={account.name}
                onClick={() => onSelectAccount(filter.key!, account.id)}
                className={cn(feedItemStyles, "text-left")}
              >
                <span className={sidebarItemIconStyles}>
                  <FavoriteAccountAvatar account={account} />
                </span>
                <span className="min-w-0 grow truncate text-[0.8125rem]">
                  {account.name}
                </span>
                <span className="shrink-0 text-[0.6875rem] tabular-nums text-muted-foreground">
                  {account.count}
                </span>
              </button>
            );
          })}
        </div>
      )}
    </div>
  );
}

/**
 * 收藏模式下的第一栏：不再展示订阅源，改为「来源 + 内容形态」筛选。
 *
 * 与中栏共用 favorite-filter-store：点这里的任一行，中栏列表立即按同一条件
 * 重新请求；计数来自列表接口返回的全局 counts / kindCounts（不随筛选变化）。
 * 同一来源（B站/知乎/X）有多个账号时，来源行变成可展开的下拉（同订阅文件夹），
 * 展开后按账号（昵称 + 头像）筛选；只有一个账号时不显示下拉，直接点来源即可。
 */
export function FavoritesSidebarFilters({
  fallbackTotal = 0,
  onSelectDone,
}: FavoritesSidebarFiltersProps) {
  const { t } = useTranslation();
  const source = useFavoriteFilterStore((state) => state.source);
  const account = useFavoriteFilterStore((state) => state.account);
  const kind = useFavoriteFilterStore((state) => state.kind);
  const counts = useFavoriteFilterStore((state) => state.counts);
  const kindCounts = useFavoriteFilterStore((state) => state.kindCounts);
  const accountsBySource = useFavoriteFilterStore(
    (state) => state.accountsBySource,
  );
  const total = useFavoriteFilterStore((state) => state.total);
  const loaded = useFavoriteFilterStore((state) => state.loaded);
  const setSource = useFavoriteFilterStore((state) => state.setSource);
  const setAccount = useFavoriteFilterStore((state) => state.setAccount);
  const setKind = useFavoriteFilterStore((state) => state.setKind);
  const clearFilters = useFavoriteFilterStore((state) => state.clearFilters);

  const totalAll = loaded ? total : fallbackTotal;
  const hasActiveFilter = source !== null || account !== null || kind !== null;
  const sources: { key: FavoriteSource | null; label: string; count: number }[] = [
    { key: null, label: t("favorites.all"), count: totalAll },
    ...FAVORITE_SOURCE_ORDER.map((key) => ({
      key,
      label: favoriteSourceMeta[key].label,
      count: counts[key] ?? 0,
    })),
  ];
  const kinds: { key: FavoriteKind | null; label: string; count: number }[] = [
    { key: null, label: t("favorites.kind_all"), count: totalAll },
    ...FAVORITE_KIND_ORDER.map((key) => ({
      key,
      label: t(`favorites.kind_${key}`),
      count: kindCounts[key] ?? 0,
    })),
  ];

  const select = (fn: () => void) => {
    fn();
    onSelectDone?.();
  };

  return (
    <div className="space-y-2" data-testid="favorites-sidebar-filters">
      <div className="flex h-7 items-center justify-between px-2.5">
        <span className="flex items-center gap-1.5 text-xs font-medium uppercase tracking-wider text-muted-foreground/70">
          <Filter className="size-3.5" />
          {t("favorites.filters")}
        </span>
        {hasActiveFilter && (
          <button
            type="button"
            data-testid="favorites-sidebar-reset"
            onClick={() => select(clearFilters)}
            className="text-[0.6875rem] font-medium text-muted-foreground transition-colors hover:text-foreground"
          >
            {t("favorites.clear_filter")}
          </button>
        )}
      </div>

      <div>
        <div className="px-2.5 text-[0.6875rem] font-medium uppercase tracking-wider text-muted-foreground/70">
          {t("favorites.source_label")}
        </div>
        <div className="mt-0.5 space-y-px">
          {sources.map((filter) => (
            <FavoriteSourceRow
              key={filter.key ?? "all-sources"}
              filter={filter}
              accounts={filter.key ? accountsBySource[filter.key] ?? [] : []}
              activeSource={source}
              activeAccount={account}
              onSelectSource={(next) => select(() => setSource(next))}
              onSelectAccount={(nextSource, nextAccount) =>
                select(() => {
                  setSource(nextSource);
                  setAccount(nextAccount);
                })
              }
            />
          ))}
        </div>
      </div>

      <div className="border-t border-border/50 pt-2">
        <div className="px-2.5 text-[0.6875rem] font-medium uppercase tracking-wider text-muted-foreground/70">
          {t("favorites.kind_label")}
        </div>
        <div className="mt-0.5 space-y-px" data-testid="favorites-sidebar-kind-group">
          {kinds.map((filter) => {
            const active = kind === filter.key;
            const Icon =
              filter.key === null ? Layers : favoriteKindIcons[filter.key];
            return (
              <button
                key={filter.key ?? "all-kinds"}
                type="button"
                data-testid="favorites-sidebar-kind"
                data-kind={filter.key ?? "all"}
                data-active={active}
                aria-pressed={active}
                onClick={() => select(() => setKind(filter.key))}
                className={cn(feedItemStyles, "pl-2.5 text-left")}
              >
                <span className={sidebarItemIconStyles}>
                  <Icon className="size-4" />
                </span>
                <span className="grow truncate">{filter.label}</span>
                <span className="shrink-0 text-[0.6875rem] tabular-nums text-muted-foreground">
                  {filter.count}
                </span>
              </button>
            );
          })}
        </div>
      </div>
    </div>
  );
}
