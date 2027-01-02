import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { useUpdateCheckStore } from "@/stores/update-check-store";
import type { UpdateCheckResult } from "@/types/settings";
import {
  SETTINGS_TAB_GROUPS,
  SETTINGS_TAB_LABEL_KEYS,
  type SettingsTab,
} from "./SettingsModal";

interface SettingsSidebarProps {
  activeTab: SettingsTab;
  onTabChange: (tab: SettingsTab) => void;
}

const iconProps = {
  className: "size-[18px]",
  fill: "none",
  stroke: "currentColor",
  viewBox: "0 0 24 24",
} as const;

/** 各标签的内联 SVG 图标；分组与顺序由 SETTINGS_TAB_GROUPS 决定。 */
const TAB_ICONS: Record<SettingsTab, React.ReactNode> = {
  general: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M10.325 4.317c.426-1.756 2.924-1.756 3.35 0a1.724 1.724 0 002.573 1.066c1.543-.94 3.31.826 2.37 2.37a1.724 1.724 0 001.065 2.572c1.756.426 1.756 2.924 0 3.35a1.724 1.724 0 00-1.066 2.573c.94 1.543-.826 3.31-2.37 2.37a1.724 1.724 0 00-2.572 1.065c-.426 1.756-2.924 1.756-3.35 0a1.724 1.724 0 00-2.573-1.066c-1.543.94-3.31-.826-2.37-2.37a1.724 1.724 0 00-1.065-2.572c-1.756-.426-1.756-2.924 0-3.35a1.724 1.724 0 001.066-2.573c-.94-1.543.826-3.31 2.37-2.37.996.608 2.296.07 2.572-1.065z"
      />
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M15 12a3 3 0 11-6 0 3 3 0 016 0z"
      />
    </svg>
  ),
  network: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M12 21a9.004 9.004 0 008.716-6.747M12 21a9.004 9.004 0 01-8.716-6.747M12 21c2.485 0 4.5-4.03 4.5-9S14.485 3 12 3m0 18c-2.485 0-4.5-4.03-4.5-9S9.515 3 12 3m0 0a8.997 8.997 0 017.843 4.582M12 3a8.997 8.997 0 00-7.843 4.582m15.686 0A11.953 11.953 0 0112 10.5c-2.998 0-5.74-1.1-7.843-2.918m15.686 0A8.959 8.959 0 0121 12c0 .778-.099 1.533-.284 2.253m0 0A17.919 17.919 0 0112 16.5c-3.162 0-6.133-.815-8.716-2.247m0 0A9.015 9.015 0 013 12c0-1.605.42-3.113 1.157-4.418"
      />
    </svg>
  ),
  appearance: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M4.098 19.902a3.75 3.75 0 005.304 0l6.401-6.402M6.75 21A3.75 3.75 0 013 17.25V4.125C3 3.504 3.504 3 4.125 3h5.25c.621 0 1.125.504 1.125 1.125v4.072M6.75 21a3.75 3.75 0 003.75-3.75V8.197M6.75 21h13.125c.621 0 1.125-.504 1.125-1.125v-5.25c0-.621-.504-1.125-1.125-1.125h-4.072M10.5 8.197l2.88-2.88c.438-.439 1.15-.439 1.59 0l3.712 3.713c.44.44.44 1.152 0 1.59l-2.879 2.88M6.75 17.25h.008v.008H6.75v-.008z"
      />
    </svg>
  ),
  ai: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M9.813 15.904L9 18.75l-.813-2.846a4.5 4.5 0 00-3.09-3.09L2.25 12l2.846-.813a4.5 4.5 0 003.09-3.09L9 5.25l.813 2.846a4.5 4.5 0 003.09 3.09L15.75 12l-2.846.813a4.5 4.5 0 00-3.09 3.09zM18.259 8.715L18 9.75l-.259-1.035a3.375 3.375 0 00-2.455-2.456L14.25 6l1.036-.259a3.375 3.375 0 002.455-2.456L18 2.25l.259 1.035a3.375 3.375 0 002.456 2.456L21.75 6l-1.035.259a3.375 3.375 0 00-2.456 2.456zM16.894 20.567L16.5 21.75l-.394-1.183a2.25 2.25 0 00-1.423-1.423L13.5 18.75l1.183-.394a2.25 2.25 0 001.423-1.423l.394-1.183.394 1.183a2.25 2.25 0 001.423 1.423l1.183.394-1.183.394a2.25 2.25 0 00-1.423 1.423z"
      />
    </svg>
  ),
  plugins: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M14.25 6.087c0-.355.186-.676.401-.959.221-.29.349-.634.349-1.003 0-1.036-1.007-1.875-2.25-1.875s-2.25.84-2.25 1.875c0 .369.128.713.349 1.003.215.283.401.604.401.959a.64.64 0 01-.657.643 48.39 48.39 0 01-4.163-.3c.186 1.613.293 3.25.315 4.907a.656.656 0 01-.658.663c-.355 0-.676-.186-.959-.401a1.647 1.647 0 00-1.003-.349c-1.036 0-1.875 1.007-1.875 2.25s.84 2.25 1.875 2.25c.369 0 .713-.128 1.003-.349.283-.215.604-.401.959-.401.31 0 .555.26.532.57a48.039 48.039 0 01-.642 5.056c1.518.19 3.058.309 4.616.354a.64.64 0 00.657-.643c0-.355-.186-.676-.401-.959a1.647 1.647 0 01-.349-1.003c0-1.035 1.008-1.875 2.25-1.875 1.243 0 2.25.84 2.25 1.875 0 .369-.128.713-.349 1.003-.215.283-.4.604-.4.959 0 .333.277.599.61.599.078 0 .156-.005.232-.015a48.25 48.25 0 005.057-.642c-.19-1.518-.309-3.058-.354-4.616a.64.64 0 00-.643-.657c-.355 0-.676.186-.959.401a1.647 1.647 0 01-1.003.349c-1.036 0-1.875-1.007-1.875-2.25s.84-2.25 1.875-2.25c.369 0 .713.128 1.003.349.283.215.604.401.959.401a.65.65 0 00.658-.663 47.99 47.99 0 00-.315-4.907 48.39 48.39 0 01-4.163.3.64.64 0 01-.657-.643z"
      />
    </svg>
  ),
  automation: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M12 3c-1.5 3-5 4.5-5 9a5 5 0 0010 0c0-1.5-.5-3-1.5-4M9.5 17.5l1.5 3.5h2l1.5-3.5"
      />
    </svg>
  ),
  credentials: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M12 15a4 4 0 100-8 4 4 0 000 8z"
      />
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M5.6 18.4A9 9 0 0112 3a9 9 0 016.4 15.4M9 19h6"
      />
    </svg>
  ),
  "about-data": (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M4 7v10c0 2.21 3.582 4 8 4s8-1.79 8-4V7M4 7c0 2.21 3.582 4 8 4s8-1.79 8-4M4 7c0-2.21 3.582-4 8-4s8 1.79 8 4m0 5c0 2.21-3.582 4-8 4s-8-1.79-8-4"
      />
    </svg>
  ),
  "feeds-folders": (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M6 5c7.18 0 13 5.82 13 13M6 11a7 7 0 017 7m-6 0a1 1 0 11-2 0 1 1 0 012 0z"
      />
    </svg>
  ),
  "recommend-tags": (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M9.568 3H5.25A2.25 2.25 0 003 5.25v4.318c0 .597.237 1.17.659 1.591l9.581 9.581c.699.699 1.78.872 2.607.33a18.095 18.095 0 005.223-5.223c.542-.827.369-1.908-.33-2.607L11.16 3.66A2.25 2.25 0 009.568 3z"
      />
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M6 6h.008v.008H6V6z"
      />
    </svg>
  ),
  advanced: (
    <svg {...iconProps}>
      <path
        strokeLinecap="round"
        strokeLinejoin="round"
        strokeWidth={1.5}
        d="M12 6V4m0 2a2 2 0 100 4m0-4a2 2 0 110 4m-6 8a2 2 0 100-4m0 4a2 2 0 110-4m0 4v2m0-6V4m6 6v10m6-2a2 2 0 100-4m0 4a2 2 0 110-4m0 4v2m0-6V4"
      />
    </svg>
  ),
};

const APP_VERSION =
  typeof __APP_VERSION__ !== "undefined" ? __APP_VERSION__ : "dev";

const VERSION_SOURCE_KEYS: Record<
  NonNullable<UpdateCheckResult["versionSource"]>,
  string
> = {
  seed: "update.version_source_seed",
  self: "update.version_source_self",
  local: "update.version_source_local",
};

export function SettingsSidebar({
  activeTab,
  onTabChange,
}: SettingsSidebarProps) {
  const { t } = useTranslation();
  const updateStatus = useUpdateCheckStore((state) => state.status);
  const updateResult = useUpdateCheckStore((state) => state.result);
  const version = updateResult?.currentVersion ?? APP_VERSION;
  const sourceLabel = t(
    VERSION_SOURCE_KEYS[updateResult?.versionSource ?? "local"],
  );
  const stateLabel =
    updateStatus === "checking"
      ? t("update.checking")
      : updateStatus === "error"
        ? t("update.check_failed")
        : updateResult
          ? updateResult.hasUpdate
            ? t("update.has_update_short")
            : t("update.up_to_date_short")
          : null;

  return (
    <div className="flex min-w-[180px] max-w-[200px] flex-col border-r border-border bg-sidebar px-2 py-6">
      {/* Logo */}
      <div className="mb-4 flex h-8 items-center gap-2 px-2 font-bold text-foreground">
        {/* 24px 属「仅字母版」区间（brand-spec：32px 以上完整标志、24px 以下仅字母版） */}
        <img src="/logo-compact.svg" alt="Krss" className="size-6 rounded" />
        <span className="text-lg">Krss</span>
      </div>

      {/* Navigation —— 按 SETTINGS_TAB_GROUPS 分三组渲染；组标题只做分组标识，不可点选/聚焦 */}
      <nav className="flex flex-col gap-0.5" aria-label={t("settings.title")}>
        {SETTINGS_TAB_GROUPS.map((group) => {
          const headingId = `settings-nav-group-${group.id}`;
          return (
            <div
              key={group.id}
              role="group"
              aria-labelledby={headingId}
              className="flex flex-col gap-0.5"
            >
              <div
                id={headingId}
                className="select-none px-2.5 pb-1 pt-3 text-[11px] font-medium tracking-wide text-muted-foreground/70"
              >
                {t(group.labelKey)}
              </div>
              {group.tabs.map((id) => (
                <button
                  key={id}
                  type="button"
                  onClick={() => onTabChange(id)}
                  className={cn(
                    "flex w-full items-center gap-2 rounded-[var(--radius)] px-2.5 py-1.5 text-left text-sm font-medium transition-colors",
                    activeTab === id
                      ? "bg-item-active text-foreground"
                      : "text-muted-foreground hover:bg-item-hover hover:text-foreground",
                  )}
                >
                  <span className="shrink-0 text-primary/70">
                    {TAB_ICONS[id]}
                  </span>
                  <span className="truncate">{t(SETTINGS_TAB_LABEL_KEYS[id])}</span>
                </button>
              ))}
            </div>
          );
        })}
      </nav>

      <div
        data-testid="settings-sidebar-version"
        className="mt-auto px-2.5 pt-4"
      >
        <div className="text-[13px] font-medium leading-5 text-foreground/85">
          Krss v{version}
        </div>
        <div className="mt-0.5 text-xs leading-5 text-muted-foreground">
          {sourceLabel}
          {stateLabel ? ` · ${stateLabel}` : ""}
        </div>
      </div>
    </div>
  );
}
