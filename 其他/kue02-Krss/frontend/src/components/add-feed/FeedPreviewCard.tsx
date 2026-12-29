import { useState, useCallback, useRef, useEffect, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { formatRelativeTime } from "@/lib/date-utils";
import { isSafeUrl, getSafeHostname } from "@/lib/url";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { AuthedImage } from "@/components/ui/authed-image";
import { Switch } from "@/components/ui/switch";
import {
  FileTextIcon,
  HeadphonesIcon,
  ImageIcon,
  BellIcon,
  SocialIcon,
  VideoIcon,
} from "@/components/ui/icons";
import { ViewPreviewEntries } from "./ViewPreviewEntries";
import type { FeedPreview, Folder, ContentType, SyncSourceAddPolicy } from "@/types/api";
import type { SubscribeOptions } from "@/hooks/useAddFeed";
import { isNestedFolderName } from "@/hooks/useAddFeed";

interface FeedPreviewCardProps {
  feed: FeedPreview;
  folders: Folder[];
  contentType: ContentType;
  /** 当前新增订阅路由策略（同步源接管 / 嵌套约束）；未加载时为 undefined */
  addPolicy?: SyncSourceAddPolicy;
  /** 切换视图：卡片内部的选择器改的就是它 */
  onContentTypeChange: (type: ContentType) => void;
  onSubscribe: (url: string, options: SubscribeOptions) => void;
  isLoading?: boolean;
}

const VIEW_OPTIONS = [
  { value: "article" as ContentType, icon: FileTextIcon },
  { value: "picture" as ContentType, icon: ImageIcon },
  { value: "notification" as ContentType, icon: BellIcon },
  { value: "social" as ContentType, icon: SocialIcon },
  { value: "video" as ContentType, icon: VideoIcon },
  { value: "podcast" as ContentType, icon: HeadphonesIcon },
];

/** 视图选择：五个胶囊（对齐 Folo 的视图单选） */
function ViewTypeSelector({
  value,
  onChange,
}: {
  value: ContentType;
  onChange: (type: ContentType) => void;
}) {
  const { t } = useTranslation();

  return (
    <div className="flex flex-wrap gap-1.5">
      {VIEW_OPTIONS.map((option) => {
        const Icon = option.icon;
        const isActive = option.value === value;
        return (
          <button
            key={option.value}
            type="button"
            aria-pressed={isActive}
            onClick={() => onChange(option.value)}
            className={cn(
              "flex items-center gap-1.5 rounded-full border px-3 py-1 text-xs transition-colors duration-200",
              isActive
                ? "border-primary bg-item-active text-foreground"
                : "border-border text-muted-foreground hover:bg-item-hover hover:text-foreground",
            )}
          >
            <Icon className="size-3.5" />
            {t(`content_type.${option.value}`)}
          </button>
        );
      })}
    </div>
  );
}

const getTypeIcon = (type: ContentType) => {
  switch (type) {
    case "article":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M9 12h6m-6 4h6m2 5H7a2 2 0 01-2-2V5a2 2 0 012-2h5.586a1 1 0 01.707.293l5.414 5.414a1 1 0 01.293.707V19a2 2 0 01-2 2z"
          />
        </svg>
      );
    case "picture":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M4 16l4.586-4.586a2 2 0 012.828 0L16 16m-2-2l1.586-1.586a2 2 0 012.828 0L20 14m-6-6h.01M6 20h12a2 2 0 002-2V6a2 2 0 00-2-2H6a2 2 0 00-2 2v12a2 2 0 002 2z"
          />
        </svg>
      );
    case "notification":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M15 17h5l-1.405-1.405A2.032 2.032 0 0118 14.158V11a6.002 6.002 0 00-4-5.659V5a2 2 0 10-4 0v.341C7.67 6.165 6 8.388 6 11v3.159c0 .538-.214 1.055-.595 1.436L4 17h5m6 0v1a3 3 0 11-6 0v-1m6 0H9"
          />
        </svg>
      );
    case "social":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M21 11.5a8.38 8.38 0 01-.9 3.8 8.5 8.5 0 01-7.6 4.7 8.38 8.38 0 01-3.8-.9L3 21l1.9-5.7a8.38 8.38 0 01-.9-3.8 8.5 8.5 0 014.7-7.6 8.38 8.38 0 013.8-.9h.5a8.48 8.48 0 018 8z"
          />
        </svg>
      );
    case "video":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M15 10l4.553-2.276A1 1 0 0121 8.618v6.764a1 1 0 01-1.447.894L15 14M5 18h8a2 2 0 002-2V8a2 2 0 00-2-2H5a2 2 0 00-2 2v8a2 2 0 002 2z"
          />
        </svg>
      );
    case "podcast":
      return (
        <svg
          className="size-3 text-muted-foreground"
          fill="none"
          stroke="currentColor"
          viewBox="0 0 24 24"
        >
          <path
            strokeLinecap="round"
            strokeLinejoin="round"
            strokeWidth={2}
            d="M4.5 14.5v-2.2a7.5 7.5 0 0 1 15 0v2.2M4 14h2.5v4.5H4a1 1 0 0 1-1-1v-2.5a1 1 0 0 1 1-1zm16 0h-2.5v4.5H20a1 1 0 0 0 1-1v-2.5a1 1 0 0 0-1-1z"
          />
        </svg>
      );
  }
};

/** 20-3：文件夹完整路径（`父 / 子`），多层下拉按路径认文件夹 */
function folderPath(folder: Folder, byId: Map<string, Folder>): string {
  const parts = [folder.name];
  let current = folder;
  const seen = new Set<string>([current.id]);
  while (current.parentId) {
    const parent = byId.get(current.parentId);
    if (!parent || seen.has(parent.id)) break;
    seen.add(parent.id);
    parts.unshift(parent.name);
    current = parent;
  }
  return parts.join(" / ");
}

export function FeedPreviewCard({
  feed,
  folders,
  contentType,
  addPolicy,
  onContentTypeChange,
  onSubscribe,
  isLoading = false,
}: FeedPreviewCardProps) {
  const { t } = useTranslation();
  const [customTitle, setCustomTitle] = useState("");
  const [folderInput, setFolderInput] = useState("");
  const [showOptions, setShowOptions] = useState(false);
  const [showFolderDropdown, setShowFolderDropdown] = useState(false);
  // R18 内容：订阅后该源条目在列表/预览里整卡模糊（详情仍清晰）
  const [r18, setR18] = useState(false);
  const folderInputRef = useRef<HTMLInputElement>(null);
  const dropdownRef = useRef<HTMLDivElement>(null);

  // 同步源不允许嵌套文件夹：选中 / 输入的目标是嵌套目录时阻止提交并标注
  const nestedRestricted =
    Boolean(addPolicy?.active) && addPolicy?.allowNestedFolders === false;
  const inputIsNested = isNestedFolderName(folderInput);

  const filteredFolders = useMemo(() => {
    const byId = new Map(folders.map((folder) => [folder.id, folder]));
    const withPath = folders.map((folder) => ({
      folder,
      path: folderPath(folder, byId),
    }));
    if (!folderInput.trim()) {
      return withPath;
    }
    const lowerInput = folderInput.toLowerCase();
    return withPath.filter(
      ({ folder, path }) =>
        folder.name.toLowerCase().includes(lowerInput) ||
        path.toLowerCase().includes(lowerInput),
    );
  }, [folders, folderInput]);

  const selectedFolder = useMemo(() => {
    const input = folderInput.trim().toLowerCase();
    if (!input) return null;
    const byId = new Map(folders.map((folder) => [folder.id, folder]));
    return (
      folders.find(
        (folder) => folderPath(folder, byId).toLowerCase() === input,
      ) ??
      folders.find((folder) => folder.name.toLowerCase() === input) ??
      null
    );
  }, [folders, folderInput]);

  const isNewFolder = useMemo(() => {
    if (!folderInput.trim()) return false;
    return !selectedFolder;
  }, [folderInput, selectedFolder]);

  const selectedFolderIsNested = Boolean(selectedFolder?.parentId);
  const nestedBlocked =
    nestedRestricted && (inputIsNested || selectedFolderIsNested);

  const handleSubscribe = useCallback(() => {
    if (nestedBlocked) return;
    const targetFolderType = selectedFolder
      ? selectedFolder.type
      : folderInput.trim()
        ? contentType
        : undefined;
    onSubscribe(feed.url, {
      title: customTitle || undefined,
      folderName: folderInput.trim() || undefined,
      targetFolderType,
      isR18: r18 || undefined,
    });
  }, [
    feed.url,
    customTitle,
    folderInput,
    selectedFolder,
    contentType,
    nestedBlocked,
    onSubscribe,
    r18,
  ]);

  const handleFolderSelect = useCallback((folderName: string) => {
    setFolderInput(folderName);
    setShowFolderDropdown(false);
  }, []);

  useEffect(() => {
    function handleClickOutside(event: MouseEvent) {
      if (
        dropdownRef.current &&
        !dropdownRef.current.contains(event.target as Node) &&
        folderInputRef.current &&
        !folderInputRef.current.contains(event.target as Node)
      ) {
        setShowFolderDropdown(false);
      }
    }
    document.addEventListener("mousedown", handleClickOutside);
    return () => document.removeEventListener("mousedown", handleClickOutside);
  }, []);

  const displayTitle = customTitle || feed.title;

  return (
    <div className="rounded-xl border border-border bg-card shadow-sm">
      {/* Feed Header */}
      <div className="flex items-start gap-4 p-4">
        {/* Feed Icon */}
        <div className="flex size-12 shrink-0 items-center justify-center rounded-lg bg-secondary">
          {feed.imageUrl && isSafeUrl(feed.imageUrl) ? (
            <AuthedImage
              src={getProxiedImageUrl(feed.imageUrl, feed.siteUrl)}
              alt=""
              className="size-12 rounded-lg object-cover"
            />
          ) : (
            <svg
              className="size-6 text-muted-foreground"
              fill="none"
              stroke="currentColor"
              viewBox="0 0 24 24"
            >
              <path
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeWidth={1.5}
                d="M6 5c7.18 0 13 5.82 13 13M6 11a7 7 0 017 7m-6 0a1 1 0 11-2 0 1 1 0 012 0z"
              />
            </svg>
          )}
        </div>

        {/* Feed Info */}
        <div className="min-w-0 flex-1">
          <h3 className="text-base font-semibold">{displayTitle}</h3>
          {feed.description && (
            <p className="mt-1 text-sm text-muted-foreground line-clamp-2">
              {feed.description}
            </p>
          )}
          <div className="mt-2 flex flex-wrap items-center gap-3 text-xs text-muted-foreground">
            {feed.siteUrl && isSafeUrl(feed.siteUrl) && (
              <a
                href={feed.siteUrl}
                target="_blank"
                rel="noopener noreferrer"
                className="inline-flex items-center gap-1 hover:text-primary transition-colors"
              >
                <svg
                  className="size-3"
                  fill="none"
                  stroke="currentColor"
                  viewBox="0 0 24 24"
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    strokeWidth={2}
                    d="M10 6H6a2 2 0 00-2 2v10a2 2 0 002 2h10a2 2 0 002-2v-4M14 4h6m0 0v6m0-6L10 14"
                  />
                </svg>
                <span className="truncate max-w-[180px]">
                  {getSafeHostname(feed.siteUrl)}
                </span>
              </a>
            )}
            {feed.itemCount !== undefined && (
              <span className="inline-flex items-center gap-1">
                <svg
                  className="size-3"
                  fill="none"
                  stroke="currentColor"
                  viewBox="0 0 24 24"
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    strokeWidth={2}
                    d="M9 12h6m-6 4h6m2 5H7a2 2 0 01-2-2V5a2 2 0 012-2h5.586a1 1 0 01.707.293l5.414 5.414a1 1 0 01.293.707V19a2 2 0 01-2 2z"
                  />
                </svg>
                {feed.itemCount} {t("add_feed.items")}
              </span>
            )}
            {feed.lastUpdated && (
              <span className="inline-flex items-center gap-1">
                <svg
                  className="size-3"
                  fill="none"
                  stroke="currentColor"
                  viewBox="0 0 24 24"
                >
                  <path
                    strokeLinecap="round"
                    strokeLinejoin="round"
                    strokeWidth={2}
                    d="M12 8v4l3 3m6-3a9 9 0 11-18 0 9 9 0 0118 0z"
                  />
                </svg>
                {formatRelativeTime(feed.lastUpdated, t)}
              </span>
            )}
          </div>
        </div>
      </div>

      {/* 视图选择 + 真实内容试看（对齐 Folo：选择器在上、效果在下） */}
      <div className="space-y-3 border-t border-border px-4 py-4">
        <div className="flex items-baseline justify-between gap-2">
          <span className="text-xs font-medium text-muted-foreground">
            {t("add_feed.choose_view")}
          </span>
          <span className="text-[11px] text-muted-foreground/70">
            {t("add_feed.view_preview_hint")}
          </span>
        </div>
        <ViewTypeSelector value={contentType} onChange={onContentTypeChange} />
        <ViewPreviewEntries type={contentType} feed={feed} />
      </div>

      {/* Actions */}
      <div className="flex items-center justify-between border-t border-border px-4 py-3">
        <button
          type="button"
          onClick={() => setShowOptions(!showOptions)}
          className={cn(
            "inline-flex items-center gap-1.5 text-sm",
            "text-muted-foreground hover:text-foreground",
            "transition-colors duration-200",
          )}
        >
          <svg
            className={cn(
              "size-4 transition-transform duration-200",
              showOptions && "rotate-180",
            )}
            fill="none"
            stroke="currentColor"
            viewBox="0 0 24 24"
          >
            <path
              strokeLinecap="round"
              strokeLinejoin="round"
              strokeWidth={2}
              d="M19 9l-7 7-7-7"
            />
          </svg>
          {showOptions
            ? t("add_feed.hide_options")
            : t("add_feed.more_options")}
        </button>

        <button
          type="button"
          onClick={handleSubscribe}
          disabled={isLoading || nestedBlocked}
          className={cn(
            "inline-flex items-center gap-2 rounded-[var(--radius)] px-4 py-2",
            "bg-primary text-primary-foreground text-sm font-medium",
            "transition-all duration-200",
            "hover:bg-primary/90",
            "disabled:cursor-not-allowed disabled:opacity-50",
          )}
        >
          {isLoading ? (
            <>
              <svg
                className="size-4 animate-spin"
                fill="none"
                viewBox="0 0 24 24"
              >
                <circle
                  className="opacity-25"
                  cx="12"
                  cy="12"
                  r="10"
                  stroke="currentColor"
                  strokeWidth="4"
                />
                <path
                  className="opacity-75"
                  fill="currentColor"
                  d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
                />
              </svg>
              <span>{t("add_feed.subscribing")}</span>
            </>
          ) : (
            <>
              <svg
                className="size-4"
                fill="none"
                stroke="currentColor"
                viewBox="0 0 24 24"
              >
                <path
                  strokeLinecap="round"
                  strokeLinejoin="round"
                  strokeWidth={2}
                  d="M12 4v16m8-8H4"
                />
              </svg>
              <span>{t("add_feed.subscribe")}</span>
            </>
          )}
        </button>
      </div>

      {/* 选项面板（52-1）：展开在「更多选项」那颗按钮的**下方** —— 原先这块渲染在按钮行上面，
          点一下是往上长，用户反馈「应该在下面展开」。 */}
      {showOptions && (
        <div className="border-t border-border bg-secondary/30 px-4 py-4 space-y-4">
          {/* Custom Title */}
          <div>
            <label className="block text-xs font-medium text-muted-foreground mb-1.5">
              {t("add_feed.custom_title")}
            </label>
            <input
              type="text"
              value={customTitle}
              onChange={(e) => setCustomTitle(e.target.value)}
              placeholder={feed.title}
              className={cn(
                "w-full rounded-field border border-border bg-background px-3 py-2 text-sm",
                "placeholder:text-muted-foreground/60",
                "focus:border-primary/50 focus:outline-none focus:ring-2 focus:ring-primary/20",
              )}
            />
          </div>

          {/* Folder */}
          <div className="relative">
            <label className="block text-xs font-medium text-muted-foreground mb-1.5">
              {t("add_feed.folder")}
            </label>
            <input
              ref={folderInputRef}
              type="text"
              value={folderInput}
              onChange={(e) => setFolderInput(e.target.value)}
              onFocus={() => setShowFolderDropdown(true)}
              placeholder={t("add_feed.select_or_create_folder")}
              className={cn(
                "w-full rounded-field border border-border bg-background px-3 py-2 text-sm",
                "placeholder:text-muted-foreground/60",
                "focus:border-primary/50 focus:outline-none focus:ring-2 focus:ring-primary/20",
                nestedBlocked && "border-destructive/50",
              )}
            />
            {nestedBlocked && (
              <p className="mt-1 text-[11px] text-destructive">
                {t("add_feed.sync_nested_folder_unsupported", {
                  plugin: addPolicy?.pluginName ?? "",
                })}
              </p>
            )}
            {showFolderDropdown &&
              (filteredFolders.length > 0 || isNewFolder) && (
                <div
                  ref={dropdownRef}
                  className="absolute z-10 mt-1 w-full rounded-lg border border-border bg-background shadow-lg max-h-48 overflow-auto"
                >
                  {isNewFolder && (
                    <button
                      type="button"
                      disabled={nestedRestricted && inputIsNested}
                      onClick={() => handleFolderSelect(folderInput.trim())}
                      className={cn(
                        "w-full px-3 py-2 text-left text-sm hover:bg-secondary",
                        "flex items-center gap-2 text-primary",
                        "disabled:cursor-not-allowed disabled:opacity-40",
                      )}
                    >
                      <svg
                        className="size-4"
                        fill="none"
                        stroke="currentColor"
                        viewBox="0 0 24 24"
                      >
                        <path
                          strokeLinecap="round"
                          strokeLinejoin="round"
                          strokeWidth={2}
                          d="M12 4v16m8-8H4"
                        />
                      </svg>
                      {t("add_feed.create_folder", {
                        name: folderInput.trim(),
                      })}
                    </button>
                  )}
                  {filteredFolders.map(({ folder, path }) => {
                    const folderNested = Boolean(folder.parentId);
                    const optionDisabled = nestedRestricted && folderNested;
                    return (
                      <button
                        key={folder.id}
                        type="button"
                        disabled={optionDisabled}
                        onClick={() => handleFolderSelect(path)}
                        className={cn(
                          "w-full px-3 py-2 text-left text-sm hover:bg-secondary flex items-center gap-2",
                          optionDisabled &&
                            "cursor-not-allowed text-muted-foreground/50 hover:bg-transparent",
                        )}
                      >
                        {getTypeIcon(folder.type)}
                        <span>{path}</span>
                      </button>
                    );
                  })}
                </div>
              )}
          </div>

          {/* R18 内容：开启后该订阅的条目在列表和预览里整卡模糊，点开详情才清晰 */}
          <div className="flex items-center justify-between gap-3">
            <div className="min-w-0">
              <span className="block text-xs font-medium text-muted-foreground">
                {t("add_feed.r18_content")}
              </span>
              <span className="mt-0.5 block text-[11px] text-muted-foreground/70">
                {t("add_feed.r18_content_description")}
              </span>
            </div>
            <Switch checked={r18} onCheckedChange={setR18} className="shrink-0" />
          </div>
        </div>
      )}
    </div>
  );
}
