import { createElement, useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { ComponentProps, ComponentType } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Chip, Dropdown, Label, Modal, Tabs } from "@heroui/react";
import type { Components } from "hast-util-to-jsx-runtime";
import {
  Compass,
  Download,
  ExternalLink,
  MonitorPlay,
  MoreHorizontal,
  Package,
  Puzzle,
  Rss,
  Search,
  Upload,
} from "lucide-react";
import {
  fetchPluginGrants,
  fetchPluginMarket,
  fetchPluginSettings,
  fetchPlugins,
  installFromMarket,
  rescanPlugins,
  savePluginGrants,
  savePluginSettings,
  searchPluginMarket,
  fetchPluginReadme,
  fetchPluginCredentials,
  savePluginCredential,
  fetchPluginMirrors,
  savePluginMirrors,
  setPluginEnabled,
  uninstallPlugin,
  uploadPlugin,
} from "@/plugins/api";
import type { MarketPlugin } from "@/plugins/api";
import {
  describePluginPermission,
  emptyGrants,
  type PluginGrants,
} from "@/plugins/grants";
import type { PluginMeta, PluginSection } from "@/plugins/types";
import { PLUGIN_ICONS, isPluginIconName } from "@/plugins/icon-names";
import { PluginFieldControl } from "@/plugins/fields";
import { SettingsSchemaForm } from "@/plugins/SettingsSchemaForm";
import { PluginTasksPanel } from "@/plugins/PluginTasksPanel";
import {
  SyncSourcePluginSection,
  SYNC_SOURCE_KIND,
} from "@/plugins/SyncSourcePluginSection";
import { PluginSlot } from "@/plugins/PluginSlot";
import { PluginGrantsPanel } from "@/plugins/PluginGrantsPanel";
import { refreshPluginAreas, usePluginAreas } from "@/plugins/useAreas";
import { SandboxFrame } from "@/plugins/SandboxFrame";
import { isSafeHref, pluginLang, resolveText } from "@/plugins/areas";
import {
  PLUGIN_CONTRIBUTIONS_QUERY_KEY,
  useContributions,
} from "@/plugins/useContributions";
import { PLUGIN_VIEWS_QUERY_KEY } from "@/plugins/usePluginViews";
import { SYNC_ADD_POLICY_QUERY_KEY } from "@/plugins/syncSourceKeys";
import { PLUGIN_CATALOG_QUERY_KEY } from "@/plugins/usePluginCatalog";
import { queryClient } from "@/lib/queryClient";
import { parseHtml } from "@/lib/parse-html";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { ApiError } from "@/api";

/**
 * 插件图标按 manifest 声明的 icon **名字**映射（不再按插件 id 硬编码）：
 * 名字命中宿主白名单 `PLUGIN_ICONS` 就用对应图标；认不出的（含社区/第三方插件）
 * 统一回落 Puzzle。`rss-icon` / `youtube` 是老清单写过的历史别名，单独兼容。
 */
const LEGACY_ICON_ALIASES: Record<string, ComponentType<{ className?: string }>> = {
  "rss-icon": Rss,
  youtube: MonitorPlay,
};

function pluginIcon(icon?: string): ComponentType<{ className?: string }> {
  if (icon) {
    if (isPluginIconName(icon)) return PLUGIN_ICONS[icon];
    const alias = LEGACY_ICON_ALIASES[icon];
    if (alias) return alias;
  }
  return Puzzle;
}

/**
 * 来源徽章（契约 v2 §3）：official → 官方、community → 社区、thirdparty → 第三方。
 *
 * 来源是**宿主按下载来源赋值**的 `tier`（安装时持久化），不是插件自报，也与 `transport`
 * （打包方式）无关。后端缺省时按 official 兜底（当前只有官方市场在发插件，上传包由后端标
 * thirdparty）。旧的「transport=http 显示外部」逻辑已删除。
 */
const TIER_LABEL_KEY: Record<string, string> = {
  official: "plugins.tier_official",
  community: "plugins.tier_community",
  thirdparty: "plugins.tier_thirdparty",
  local: "plugins.tier_local",
};

function PluginTierChip({ tier }: { tier?: string }) {
  const { t } = useTranslation();
  // 未知来源（后端未给 tier/source）不显示徽章，避免把来历不明的插件误标成「官方」。
  const key = tier ? TIER_LABEL_KEY[tier] : undefined;
  if (!key) return null;
  return (
    <Chip
      size="sm"
      variant="tertiary"
      className="border border-border text-muted-foreground"
    >
      {t(key)}
    </Chip>
  );
}

/**
 * manifest `sections` 的通用字段表单（契约 v2 §1.4）：每个 section 一组字段，
 * 用 `PluginFieldControl` 渲染 text/secret/select/bool；值走 fetchPluginSettings，
 * 保存走 savePluginSettings。secret 回填掩码 `PLUGIN_MASKED_VALUE` 表示「保持不变」，
 * 因此保存时整份原样提交即可（后端认掩码 = 不动原值）。
 */
function PluginSectionForm({ plugin }: { plugin: PluginMeta }) {
  const { t } = useTranslation();
  const [values, setValues] = useState<Record<string, string>>({});
  const [initial, setInitial] = useState<Record<string, string>>({});
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState<{
    kind: "ok" | "error";
    text: string;
  } | null>(null);

  useEffect(() => {
    let alive = true;
    setLoading(true);
    fetchPluginSettings(plugin.id)
      .then((loaded) => {
        if (!alive) return;
        setValues({ ...loaded });
        setInitial({ ...loaded });
      })
      .catch(() => {
        // 读不出来就给空表单，至少还能填、能存
      })
      .finally(() => {
        if (alive) setLoading(false);
      });
    return () => {
      alive = false;
    };
  }, [plugin.id]);

  const fields = useMemo(
    () => plugin.sections.flatMap((section) => section.fields),
    [plugin.sections],
  );
  const dirty = fields.some(
    (field) => (values[field.key] ?? "") !== (initial[field.key] ?? ""),
  );

  const onChange = useCallback((key: string, value: string) => {
    setValues((prev) => ({ ...prev, [key]: value }));
  }, []);

  const handleSave = useCallback(async () => {
    setSaving(true);
    setMessage(null);
    try {
      const next = await savePluginSettings(plugin.id, values);
      setValues({ ...next });
      setInitial({ ...next });
      setMessage({ kind: "ok", text: t("plugins.settings_saved") });
    } catch (error) {
      setMessage({
        kind: "error",
        text: error instanceof Error ? error.message : t("plugins.settings_save_failed"),
      });
    } finally {
      setSaving(false);
    }
  }, [plugin.id, values, t]);

  if (loading) {
    return (
      <p className="text-xs text-muted-foreground">{t("common.loading")}</p>
    );
  }

  return (
    <div className="space-y-4">
      {plugin.sections.map((section: PluginSection) => (
        <div key={section.id} className="space-y-2.5">
          {section.title && (
            <div className="text-sm font-medium">{section.title}</div>
          )}
          <div className="grid gap-2.5 sm:grid-cols-2">
            {section.fields.map((field) => (
              <div
                key={field.key}
                className={field.type === "secret" ? "sm:col-span-2" : undefined}
              >
                <PluginFieldControl
                  field={field}
                  value={values[field.key] ?? ""}
                  onChange={onChange}
                />
              </div>
            ))}
          </div>
        </div>
      ))}
      <div className="flex flex-wrap items-center gap-2">
        <Button
          size="sm"
          variant="primary"
          isDisabled={saving || !dirty}
          onPress={() => void handleSave()}
        >
          {t("actions.save")}
        </Button>
        {message && (
          <span
            className={
              message.kind === "ok"
                ? "text-xs text-muted-foreground"
                : "text-xs text-destructive"
            }
          >
            {message.text}
          </span>
        )}
      </div>
    </div>
  );
}

/**
 * 站点凭证表单（契约 v2）：插件用 manifest.credentialSites 声明站点，
 * 这里按站点渲染一个 Cookie 输入框，值存在后端 `site.<site>.cookie`。
 *
 * 为什么不再按插件 id 挂组件：B 站/知乎的「贴 Cookie」原本是写死的设置组件，
 * 现在所有插件（含第三方）只要声明 credentialSites 就有同样输入框；
 * 同一站点登录一次，声明了同站点的其它插件直接复用。
 */
function CredentialSitesForm({ plugin }: { plugin: PluginMeta }) {
  const { t } = useTranslation();
  const sites = plugin.credentialSites ?? [];
  const [values, setValues] = useState<Record<string, string>>({});
  const [initial, setInitial] = useState<Record<string, string>>({});
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState<{
    kind: "ok" | "error";
    text: string;
  } | null>(null);

  useEffect(() => {
    let alive = true;
    setLoading(true);
    fetchPluginCredentials(plugin.id)
      .then((loaded) => {
        if (!alive) return;
        const next: Record<string, string> = {};
        for (const site of sites) next[site] = loaded[site]?.cookie ?? "";
        setValues(next);
        setInitial(next);
      })
      .catch(() => {
        // 读不出来就给空表单
      })
      .finally(() => {
        if (alive) setLoading(false);
      });
    return () => {
      alive = false;
    };
  }, [plugin.id, sites.join(",")]);

  const dirty = sites.some((site) => (values[site] ?? "") !== (initial[site] ?? ""));

  const handleSave = useCallback(async () => {
    setSaving(true);
    setMessage(null);
    try {
      let latest;
      for (const site of sites) {
        latest = await savePluginCredential(plugin.id, site, {
          cookie: values[site] ?? "",
        });
      }
      const next: Record<string, string> = {};
      for (const site of sites) next[site] = latest?.[site]?.cookie ?? values[site] ?? "";
      setValues(next);
      setInitial(next);
      setMessage({ kind: "ok", text: t("plugins.settings_saved") });
    } catch (error) {
      setMessage({
        kind: "error",
        text: error instanceof Error ? error.message : t("plugins.settings_save_failed"),
      });
    } finally {
      setSaving(false);
    }
  }, [plugin.id, sites, values, t]);

  if (sites.length === 0) return null;
  if (loading) {
    return <p className="text-xs text-muted-foreground">{t("common.loading")}</p>;
  }

  return (
    <div className="space-y-2.5">
      <div className="text-sm font-medium">{t("plugins.credential_title")}</div>
      <p className="text-[11px] leading-relaxed text-muted-foreground">
        {t("plugins.credential_hint")}
      </p>
      <div className="grid gap-2.5">
        {sites.map((site) => (
          <PluginFieldControl
            key={site}
            field={{
              key: site,
              label: t("plugins.credential_cookie_label", { site }),
              type: "secret",
              required: false,
            }}
            value={values[site] ?? ""}
            onChange={(key, value) => setValues((prev) => ({ ...prev, [key]: value }))}
          />
        ))}
      </div>
      <div className="flex flex-wrap items-center gap-2">
        <Button
          size="sm"
          variant="primary"
          isDisabled={saving || !dirty}
          onPress={() => void handleSave()}
        >
          {t("actions.save")}
        </Button>
        {message && (
          <span
            className={
              message.kind === "ok"
                ? "text-xs text-muted-foreground"
                : "text-xs text-destructive"
            }
          >
            {message.text}
          </span>
        )}
      </div>
    </div>
  );
}

/**
 * GitHub 镜像开关（设置页可见，写在服务端设置里，重启仍生效）：
 * 默认开启并带内置 gh-proxy.com；用户可换/加前缀，关掉则完全直连。
 */
function MirrorSettingsBar() {
  const { t } = useTranslation();
  const [enabled, setEnabled] = useState(true);
  const [prefixes, setPrefixes] = useState("");
  const [saving, setSaving] = useState(false);
  const [message, setMessage] = useState<{ kind: "ok" | "error"; text: string } | null>(
    null,
  );

  useEffect(() => {
    let alive = true;
    fetchPluginMirrors()
      .then((cfg) => {
        if (!alive) return;
        setEnabled(cfg.enabled);
        setPrefixes(cfg.prefixes.join(", "));
      })
      .catch(() => {});
    return () => {
      alive = false;
    };
  }, []);

  const persist = useCallback(
    async (nextEnabled: boolean, nextPrefixes: string) => {
      setSaving(true);
      setMessage(null);
      try {
        const list = nextPrefixes
          .split(",")
          .map((p) => p.trim())
          .filter(Boolean);
        const cfg = await savePluginMirrors({ enabled: nextEnabled, prefixes: list });
        setEnabled(cfg.enabled);
        setPrefixes(cfg.prefixes.join(", "));
        setMessage({ kind: "ok", text: t("plugins.settings_saved") });
      } catch (error) {
        setMessage({
          kind: "error",
          text: error instanceof Error ? error.message : t("plugins.settings_save_failed"),
        });
      } finally {
        setSaving(false);
      }
    },
    [t],
  );

  return (
    <div className="mb-3 rounded-lg border border-border/60 p-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <div className="text-xs font-medium">{t("plugins.mirror_title")}</div>
          <p className="mt-0.5 text-[11px] text-muted-foreground">
            {t("plugins.mirror_hint")}
          </p>
        </div>
        <HeroSwitch
          isSelected={enabled}
          isDisabled={saving}
          onChange={(next: boolean) => {
            // 打开时若输入框为空，用内置默认前缀，避免后端把「空前缀 + 开启」当成关闭。
            const value = next && !prefixes.trim() ? "https://gh-proxy.com" : prefixes;
            if (next && !prefixes.trim()) setPrefixes(value);
            void persist(next, value);
          }}
          aria-label={t("plugins.mirror_title")}
        />
      </div>
      {enabled && (
        <div className="mt-2 flex flex-wrap items-center gap-2">
          <input
            value={prefixes}
            onChange={(event) => setPrefixes(event.target.value)}
            placeholder="https://gh-proxy.com"
            className="min-w-0 flex-1 rounded-md border border-border/60 bg-background px-2.5 py-1.5 text-xs outline-none focus:border-primary"
            aria-label={t("plugins.mirror_prefixes")}
          />
          <Button
            size="sm"
            variant="outline"
            isDisabled={saving}
            onPress={() => void persist(enabled, prefixes)}
          >
            {t("actions.save")}
          </Button>
        </div>
      )}
      {message && (
        <p
          className={
            message.kind === "ok"
              ? "mt-1 text-[11px] text-muted-foreground"
              : "mt-1 text-[11px] text-destructive"
          }
        >
          {message.text}
        </p>
      )}
    </div>
  );
}

/**
 * settings.section 挂点里「带 page」的贡献（契约 v2 §1.4 的富设置 / 自定义 UI 覆盖）：
 * 渲染成指向 `/api/plugins/:id/ui/<page>` 的沙箱 iframe，按 `order` 排序。
 * 不带 page 的贡献由动作机制处理（此处不渲染），不再按插件 id 硬编码任何组件。
 */
function PluginSettingsPages({ plugin }: { plugin: PluginMeta }) {
  const { t } = useTranslation();
  const contributions = useContributions("settings.section");
  const pages = useMemo(
    () =>
      contributions
        .filter((item) => item.plugin === plugin.id && item.page && !item.op)
        .slice()
        .sort((a, b) => (a.order ?? 0) - (b.order ?? 0)),
    [contributions, plugin.id],
  );

  if (pages.length === 0) return null;

  return (
    <div className="space-y-3">
      {pages.map((item) => (
        <div key={item.id} className="space-y-2">
          {item.label && (
            <div className="text-sm font-medium">{item.label}</div>
          )}
          <div className="h-[420px] w-full overflow-hidden rounded-lg border border-border/60">
            <SandboxFrame
              pluginId={plugin.id}
              page={item.page}
              title={item.label || plugin.name}
              permissions={item.permissions}
              className="h-full w-full"
            />
          </div>
        </div>
      ))}
      <p className="text-[11px] text-muted-foreground/70">
        {t("plugins.settings_page_hint")}
      </p>
    </div>
  );
}

/**
 * 已安装插件的设置区：manifest sections 表单 + settings.section 富页面。
 * 两段都为空则不占位（插件只有清单卡片，符合「没声明就没有」）。
 */
function PluginSettingsPanel({ plugin }: { plugin: PluginMeta }) {
  // Hook 必须无条件调用：schema 会在插件重载 / 清单刷新后变化，若放在早 return 之后，
  // 同一个已挂载实例的 Hook 顺序会变，React 抛 "Rendered fewer/more hooks than expected"。
  const contributions = useContributions("settings.section");

  // 契约 v2 §3：插件声明了 settings.schema 时，由通用渲染器统一出表单 + 结果；
  // 旧的 sections / credentialSites / 自定义 page 全部隐藏，避免同一条设置出现两遍。
  if (plugin.schema && plugin.schema.groups.length > 0) {
    return (
      <div className="border-t border-border/50 px-3.5 py-3">
        <SettingsSchemaForm plugin={plugin} />
      </div>
    );
  }

  const hasManifestSections = plugin.sections.some(
    (section) => section.fields.length > 0,
  );
  // P6 待删：这条「旧 manifest sections / 自绘 settings.section 页」兜底路径，只为尚未声明
  // settings.schema 的插件保留。已声明 schema 的插件（含 bili/zhihu）在函数开头就 return 了，
  // 不会落到这里，因此旧的 page 不会挡住通用表单；等全部插件迁到 schema 后整段删除。
  const hasPages = contributions.some(
    (item) => item.plugin === plugin.id && item.page && !item.op,
  );
  const hasCredentialSites = (plugin.credentialSites ?? []).length > 0;
  if (!hasManifestSections && !hasPages && !hasCredentialSites) return null;

  return (
    <div className="space-y-4 border-t border-border/50 px-3.5 py-3">
      {hasManifestSections && <PluginSectionForm plugin={plugin} />}
      {hasCredentialSites && <CredentialSitesForm plugin={plugin} />}
      <PluginSettingsPages plugin={plugin} />
    </div>
  );
}

/**
 * app.command 挂点（契约 v2 §2）：应用级命令区。渲染所有启用插件的应用级命令，
 * 点下去走现有 bridge 动作协议（PluginSlot 统一处理 fields / confirm / refresh）。
 * 没有贡献时整块不出现。
 */
function AppCommandsBlock() {
  const { t } = useTranslation();
  const contributions = useContributions("app.command");
  const count = contributions.filter((item) => !item.op).length;
  if (count === 0) return null;

  return (
    <div className="mb-3 rounded-lg border border-border/60 p-3.5">
      <div className="text-xs font-medium text-muted-foreground">
        {t("plugins.commands_title")}
      </div>
      <div className="mt-2 flex flex-wrap items-center gap-2">
        <PluginSlot surface="app.command" variant="toolbar" selection={{}} />
      </div>
    </div>
  );
}

type PluginTabKey = "installed" | "discover";

/**
 * README 里的链接一律开新标签：详情是应用内弹窗，直接导航走用户就回不到应用了。
 * `components` 只喂给 toJsxRuntime，不进 unified 管线（见 lib/parse-html.ts 注释）。
 */
const README_COMPONENTS: Components = {
  // node 是 hast 的元信息，DOM 属性里不能出现，丢掉
  a: ({ node: _node, ...props }) =>
    createElement("a", {
      ...(props as ComponentProps<"a">),
      target: "_blank",
      rel: "noopener noreferrer",
    }),
};

/** 插件详情里的 README：后端已用 goldmark 转成 HTML，这里只消毒后渲染。 */
function PluginReadme({ html }: { html: string }) {
  const { t } = useTranslation();

  const content = useMemo(() => {
    if (!html) return null;
    try {
      return parseHtml(html, { components: README_COMPONENTS }).toContent();
    } catch {
      return null;
    }
  }, [html]);

  if (!content) {
    return (
      <p className="text-sm text-muted-foreground">{t("plugins.detail_empty")}</p>
    );
  }
  return (
    <div className="prose prose-sm max-w-none text-foreground dark:prose-invert">
      {content}
    </div>
  );
}

/** 行尾「⋯」菜单：把卸载这类破坏性操作收起来，卡片上只留开关。 */
function PluginRowMenu({
  label,
  onUninstall,
}: {
  label: string;
  onUninstall: () => void;
}) {
  const { t } = useTranslation();
  return (
    <Dropdown>
      <Dropdown.Trigger
        aria-label={label}
        className="inline-flex size-7 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors hover:bg-secondary hover:text-foreground data-[pressed]:bg-secondary"
      >
        <MoreHorizontal className="size-4" />
      </Dropdown.Trigger>
      <Dropdown.Popover placement="bottom end">
        <Dropdown.Menu aria-label={label} onAction={() => onUninstall()}>
          <Dropdown.Item
            key="uninstall"
            id="uninstall"
            textValue={t("plugins.uninstall")}
            variant="danger"
          >
            <Label>{t("plugins.uninstall")}</Label>
          </Dropdown.Item>
        </Dropdown.Menu>
      </Dropdown.Popover>
    </Dropdown>
  );
}

/**
 * 设置 → 插件。
 *
 * 一页两个页签：**已安装**（清单、启停、卸载、各自的设置段）与**发现**（插件市场里的
 * 全部插件，可搜索、可安装、可更新）。
 *
 * 「已安装」的清单 / 启停 / 崩溃原因全走 API；设置区**完全由插件声明驱动**，不再按
 * 插件 id 挂组件：manifest 的 `sections` 用通用字段表单渲染（`PluginSectionForm`），
 * `settings.section` 挂点里带 `page` 的贡献用沙箱 iframe 渲染（`PluginSettingsPages`）。
 * 停用后设置区与自动化动作一并消失 —— 这里只管界面，动作失效由后端 dispatch 保证。
 *
 * 来源徽章（契约 v2 §3）：已安装与发现两处都按后端 `tier`（安装时持久化）显示
 * 官方 / 社区 / 第三方；`transport`（打包方式）不再被当成来源。
 *
 * 视觉上沿用设置页那张分区卡：整页一张卡，卡头左侧是页签、右侧是当前页签的操作，
 * 卡内每个插件是一个**细边框分组**（图标/名称/版本/说明 + 右侧开关与卸载）；启用且有
 * 设置声明的插件，在分组内用一条分隔线直接接设置区，不再另套底色面板。
 */
export function PluginsSettings() {
  const { t, i18n } = useTranslation();
  // 插件字典来自 `GET /api/plugins/areas`（与各挂点共享同一份小仓）：卡片标题的
  // `{"$t":"key"}` 按当前界面语言在这里解析，缺键回落 key、缺 title 回落 name。
  const { dictionaries } = usePluginAreas();
  const [tab, setTab] = useState<PluginTabKey>("installed");
  const [plugins, setPlugins] = useState<PluginMeta[] | null>(null);
  // 两个错误分开存：市场拉取失败不该把「已安装」那一段的错误条也点亮，
  // 反过来也一样 —— 否则用户看到报错却不知道是哪一块坏了。
  const [listError, setListError] = useState<string | null>(null);
  const [marketError, setMarketError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [rescanning, setRescanning] = useState(false);
  const [uploading, setUploading] = useState(false);
  const fileInputRef = useRef<HTMLInputElement>(null);
  // 本地上传未签名确认：选完包先落到这里，用户在确认弹窗里点头才真上传
  const [pendingUpload, setPendingUpload] = useState<File | null>(null);
  // 卸载二次确认：点「卸载」先落到这里，确认后才真调 DELETE
  const [pendingUninstall, setPendingUninstall] = useState<PluginMeta | null>(
    null,
  );
  // 发现页：市场清单、搜索词、正在安装的插件 id
  const [market, setMarket] = useState<MarketPlugin[] | null>(null);
  const [marketQuery, setMarketQuery] = useState("");
  // 发现页默认忽略已安装（留着的只有可更新项）；关掉后市场全量列出，方便用户翻看。
  const [hideInstalled, setHideInstalled] = useState(true);
  const [installingId, setInstallingId] = useState<string | null>(null);
  // 安装前先确认：把插件申请的权限与代抓主机亮出来，用户点头再装（对应契约 v2 §1.1）。
  const [pendingInstall, setPendingInstall] = useState<MarketPlugin | null>(null);
  // 启用前权限确认：需要确认的插件点启用时先落这里，允许后全量授权再启用。
  const [pendingConsent, setPendingConsent] = useState<{
    pluginId: string;
    name: string;
    grants: PluginGrants;
  } | null>(null);
  // 权限确认成功后授权变了：给授权面板换 key 重挂，摘要立刻变全开（面板自己不会收到外部变更）。
  const [grantsEpoch, setGrantsEpoch] = useState(0);
  // 详情弹窗：存整条市场项而不是 id —— 弹窗要读 readmeHtml / homepage，
  // 只存 id 的话市场清单刷新一次（如安装完重拉）弹窗内容就跟着变空了。
  const [detailItem, setDetailItem] = useState<MarketPlugin | null>(null);
  // 详情 README 按需拉：readmeUrl 拉回来的 HTML + 加载/失败态（清单里不再塞全文）。
  const [detailHtml, setDetailHtml] = useState("");
  const [detailLoading, setDetailLoading] = useState(false);
  const [detailFailed, setDetailFailed] = useState(false);

  // 权限词人话说明：优先用后端下发的中英说明，缺省回落 i18n 文案，再回落原始词。
  const describePermission = (
    word: string,
    descriptions?: PluginGrants["descriptions"],
  ): string => {
    const lang = i18n.language?.startsWith("en") ? "en" : "zh";
    return describePluginPermission(word, descriptions?.[word], lang, t);
  };

  const openDetail = (item: MarketPlugin) => {
    setDetailItem(item);
    setDetailHtml(item.readmeHtml ?? "");
    setDetailFailed(false);
    if (!item.readmeUrl) {
      setDetailLoading(false);
      return;
    }
    setDetailLoading(true);
    fetchPluginReadme(item.readmeUrl)
      .then((html) => {
        setDetailHtml(html);
        setDetailFailed(html.trim() === "");
      })
      .catch(() => setDetailFailed(true))
      .finally(() => setDetailLoading(false));
  };

  useEffect(() => {
    let alive = true;
    fetchPlugins()
      .then((list) => {
        if (alive) setPlugins(list);
      })
      .catch((e: unknown) => {
        if (alive) setListError(e instanceof Error ? e.message : String(e));
      });
    return () => {
      alive = false;
    };
  }, []);

  // 市场清单与本地清单并行加载；市场失败不阻塞本页（只在发现页提示）。
  useEffect(() => {
    let alive = true;
    fetchPluginMarket()
      .then((list) => {
        if (alive) setMarket(list);
      })
      .catch((e: unknown) => {
        if (alive) {
          setMarket([]);
          setMarketError(e instanceof Error ? e.message : String(e));
        }
      });
    return () => {
      alive = false;
    };
  }, []);

  const rescan = useCallback(async () => {
    setRescanning(true);
    setListError(null);
    try {
      setPlugins(await rescanPlugins());
      // 56-4：新扫进来的外部插件会带进自己的界面贡献（右键菜单 / 工具栏…），
      // 停用也一样要它立刻从各挂点上消失 —— 这里让贡献表失效，挂点自己重拉一次。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      // 56-28：视图清单同理 —— 新插件带来自己的视图，停用的要从切换器上消失。
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
      // K0：区域贡献（settings.* / entry.* / sidebar / views）走的是独立的区域仓，
      // 不在 react-query 里；重扫后不重拉的话新扫进来的插件入口不会出现在挂点上。
      void refreshPluginAreas();
    } catch (e: unknown) {
      setListError(e instanceof Error ? e.message : String(e));
    } finally {
      setRescanning(false);
    }
  }, []);

  // 重拉一次市场清单（有搜索词就按词搜）。安装、上传、卸载之后都必须重拉：
  // 发现页的「已安装 / 可更新」读的是 market 这份 state，它只在挂载时取过一次，
  // 不重拉的话卸载完发现页还挂着「已安装」，得手动刷新或重搜才对。
  const refreshMarket = useCallback(async () => {
    const q = marketQuery.trim();
    setMarket(q ? await searchPluginMarket(q) : await fetchPluginMarket());
  }, [marketQuery]);

  // 选包后先挂起，等确认弹窗点头（本地上传未经过签名校验，需要显式确认）。
  const requestUpload = useCallback((file: File) => {
    setListError(null);
    setPendingUpload(file);
  }, []);

  const confirmUpload = useCallback(async () => {
    const file = pendingUpload;
    if (!file) return;
    setUploading(true);
    setListError(null);
    try {
      setPlugins(await uploadPlugin(file, true));
      // 新插件可能带界面贡献与视图；与启停/重扫同一套失效口径。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
      // 上传装的包也可能在官方源里：重拉一次，免得发现页还劝你再装一遍。
      await refreshMarket().catch((e: unknown) => {
        setMarketError(e instanceof Error ? e.message : String(e));
      });
    } catch (e: unknown) {
      setListError(
        t("plugins.install_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    } finally {
      setUploading(false);
      setPendingUpload(null);
    }
  }, [pendingUpload, refreshMarket, t]);

  // 安装 / 更新一个市场插件：后端下载→校验→安装；完成后刷新本地清单与市场状态。
  // 新装保持停用；更新若新增了声明权限也保持停用 —— 这里看它是否需要权限确认，需要就弹同一确认弹窗。
  const installFromMarketItem = useCallback(
    async (item: MarketPlugin) => {
      setInstallingId(item.id);
      setMarketError(null);
      try {
        const list = await installFromMarket(item.id, item.version);
        setPlugins(list);
        void queryClient.invalidateQueries({
          queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
        });
        void queryClient.invalidateQueries({
          queryKey: PLUGIN_VIEWS_QUERY_KEY,
        });
        // 重新拉市场，更新「已安装 / 可更新」标记
        await refreshMarket();
        // 更新后若新增了声明权限：插件保持停用，直接弹同一确认弹窗。
        // 新装不弹：下载完保持停用，用户去已安装页点「启用」时再弹权限确认（计划里的目标流程）。
        const installedItem = list.find((p) => p.id === item.id);
        if (item.installed && installedItem && !installedItem.enabled) {
          try {
            const grants = await fetchPluginGrants(item.id);
            if (grants.consentRequired) {
              setPendingConsent({ pluginId: item.id, name: item.name, grants });
            }
          } catch {
            // 读不到授权不阻塞：用户稍后在已安装页手动启用时还会再走确认。
          }
        }
      } catch (e: unknown) {
        setMarketError(
          t("plugins.install_failed", {
            reason: e instanceof Error ? e.message : String(e),
          }),
        );
      } finally {
        setInstallingId(null);
      }
    },
    [refreshMarket, t],
  );

  const runMarketSearch = useCallback(async () => {
    setMarketError(null);
    try {
      await refreshMarket();
    } catch (e: unknown) {
      setMarketError(
        t("plugins.market_load_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    }
  }, [refreshMarket, t]);

  // 启停后统一失效贡献表 / 视图清单 / 区域仓 / 新增订阅路由策略。
  const invalidateAfterChange = useCallback(() => {
    void queryClient.invalidateQueries({
      queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
    });
    void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
    void queryClient.invalidateQueries({ queryKey: SYNC_ADD_POLICY_QUERY_KEY });
    void queryClient.invalidateQueries({ queryKey: PLUGIN_CATALOG_QUERY_KEY });
    void refreshPluginAreas();
  }, []);

  const setEnabled = useCallback(
    async (id: string, enabled: boolean) => {
      setPlugins(await setPluginEnabled(id, enabled));
      invalidateAfterChange();
    },
    [invalidateAfterChange],
  );

  const openConsentFor = useCallback(async (pluginId: string, name: string) => {
    try {
      const grants = await fetchPluginGrants(pluginId);
      setPendingConsent({ pluginId, name, grants });
    } catch (e: unknown) {
      setListError(e instanceof Error ? e.message : String(e));
    }
  }, []);

  const toggle = useCallback(
    async (plugin: PluginMeta, next: boolean) => {
      setBusyId(plugin.id);
      setListError(null);
      try {
        if (next) {
          let grants: PluginGrants;
          try {
            grants = await fetchPluginGrants(plugin.id);
          } catch {
            grants = emptyGrants(plugin.id);
          }
          // 需要先确认当前声明的权限：不直接启用，弹权限确认弹窗。
          if (grants.consentRequired) {
            setPendingConsent({ pluginId: plugin.id, name: plugin.name, grants });
            return;
          }
        }
        await setEnabled(plugin.id, next);
      } catch (e: unknown) {
        // 竞态 / 旧数据：后端仍回 consentRequired（409）→ 同样转入确认弹窗。
        if (e instanceof ApiError && e.code === "plugin_consent_required") {
          await openConsentFor(plugin.id, plugin.name);
          return;
        }
        setListError(e instanceof Error ? e.message : String(e));
      } finally {
        setBusyId(null);
      }
    },
    [openConsentFor, setEnabled],
  );

  // 确认权限：先全量保存当前声明的能力词与域名，成功后再启用；任一步失败保持停用。
  const confirmConsent = useCallback(async () => {
    const pending = pendingConsent;
    if (!pending) return;
    setBusyId(pending.pluginId);
    setListError(null);
    try {
      await savePluginGrants(pending.pluginId, {
        capabilities: pending.grants.capabilityEntries
          .filter((entry) => !entry.unknown)
          .map((entry) => entry.value),
        hosts: pending.grants.hostEntries.map((entry) => entry.value),
        replaces: (pending.grants.replaceEntries ?? [])
          .filter((entry) => !entry.unknown)
          .map((entry) => entry.value),
      });
      await setEnabled(pending.pluginId, true);
      setGrantsEpoch((epoch) => epoch + 1);
      setPendingConsent(null);
    } catch (e: unknown) {
      setListError(
        t("plugins.consent_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    } finally {
      setBusyId(null);
    }
  }, [pendingConsent, setEnabled, t]);

  // 确认卸载：DELETE 回整份清单，页面直接用它刷新；贡献表 / 视图清单跟着失效。
  const confirmUninstall = useCallback(async () => {
    if (!pendingUninstall) return;
    const plugin = pendingUninstall;
    setBusyId(plugin.id);
    setListError(null);
    try {
      setPlugins(await uninstallPlugin(plugin.id));
      // 插件卸掉后它的界面贡献与视图都要从各挂点消失 —— 与启停同一套失效口径。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
      // 与启停同一套口径：卸载后区域贡献也要立刻从各挂点消失。
      void refreshPluginAreas();
      setPendingUninstall(null);
      // 卸载后必须重拉市场：发现页那份清单还带着「已安装」，不重拉得手动搜索才更新。
      await refreshMarket().catch((e: unknown) => {
        setMarketError(e instanceof Error ? e.message : String(e));
      });
    } catch (e: unknown) {
      setListError(
        t("plugins.uninstall_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    } finally {
      setBusyId(null);
    }
  }, [pendingUninstall, refreshMarket, t]);

  // 发现页里「已装 / 可更新」的判断以本机清单为准，后端 marketState 只做兜底：
  // 刚在已安装页卸载或启停过，市场那份缓存还可能是旧的。
  const installed = useMemo(() => {
    const map = new Map<string, PluginMeta>();
    for (const p of plugins ?? []) map.set(p.id, p);
    return map;
  }, [plugins]);

  const installedCount = plugins?.length ?? 0;
  // 发现页只列「还能装或能更新」的（已装且最新的一律不列，避免一屏都是已安装），
  // 搜索时例外：用户主动搜某个名字，已装的也要能搜到、看到版本。
  const discovering = marketQuery.trim() !== "";

  return (
    <div className="space-y-4">
      <section className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm">
        {/* 卡头：左页签、右操作 —— 两个页签共用一张卡，不叠卡片 */}
        <div className="flex flex-wrap items-center justify-between gap-3 border-b border-border/50 px-4 py-3">
          <div className="shrink-0">
            <Tabs.Root
              selectedKey={tab}
              onSelectionChange={(key) => setTab(key as PluginTabKey)}
            >
              <Tabs.List className="whitespace-nowrap">
                <Tabs.Tab id="installed">
                  <span className="inline-flex items-center gap-1.5 whitespace-nowrap">
                    <Package className="size-4" />
                    {t("plugins.tab_installed")}
                    {plugins && (
                      <span className="rounded-full bg-default/50 px-1.5 text-[11px] font-medium tabular-nums text-muted-foreground">
                        {installedCount}
                      </span>
                    )}
                  </span>
                </Tabs.Tab>
                <Tabs.Tab id="discover">
                  <span className="inline-flex items-center gap-1.5 whitespace-nowrap">
                    <Compass className="size-4" />
                    {t("plugins.tab_discover")}
                  </span>
                </Tabs.Tab>
              </Tabs.List>
            </Tabs.Root>
          </div>

          <div className="flex flex-wrap items-center justify-end gap-2">
            {tab === "installed" ? (
              <>
                <input
                  ref={fileInputRef}
                  type="file"
                  accept=".zip,application/zip"
                  className="hidden"
                  onChange={(event) => {
                    const file = event.target.files?.[0];
                    // 清空 value：同一个包重选一次也要能触发 onChange
                    event.target.value = "";
                    if (file) requestUpload(file);
                  }}
                />
                <Button
                  size="sm"
                  variant="outline"
                  className="shrink-0"
                  isDisabled={rescanning || uploading}
                  onPress={() => void rescan()}
                >
                  {rescanning ? t("plugins.rescanning") : t("plugins.rescan")}
                </Button>
                <Button
                  size="sm"
                  variant="primary"
                  className="shrink-0"
                  isDisabled={uploading || rescanning}
                  onPress={() => fileInputRef.current?.click()}
                >
                  <Upload className="size-4" />
                  {uploading ? t("plugins.uploading") : t("plugins.add_plugin")}
                </Button>
              </>
            ) : (
              <>
                <HeroSwitch
                  isSelected={hideInstalled}
                  onChange={setHideInstalled}
                  aria-label={t("plugins.market_hide_installed")}
                  className="text-xs text-muted-foreground"
                >
                  {t("plugins.market_hide_installed")}
                </HeroSwitch>
                <div className="relative">
                  <Search className="pointer-events-none absolute left-2 top-1/2 size-3.5 -translate-y-1/2 text-muted-foreground" />
                  <input
                    type="search"
                    value={marketQuery}
                    placeholder={t("plugins.market_search_placeholder")}
                    aria-label={t("plugins.market_search")}
                    onChange={(event) => setMarketQuery(event.target.value)}
                    onKeyDown={(event) => {
                      if (event.key === "Enter") void runMarketSearch();
                    }}
                    className="h-8 w-44 rounded-md border border-border bg-background pl-7 pr-2 text-xs text-foreground outline-none focus:border-primary"
                  />
                </div>
                <Button
                  size="sm"
                  variant="outline"
                  className="shrink-0"
                  onPress={() => void runMarketSearch()}
                >
                  {t("plugins.market_search")}
                </Button>
              </>
            )}
          </div>
        </div>

        <div className="px-3 py-2">
          {tab === "installed" ? (
            <>
              <AppCommandsBlock />

              {listError && pendingUninstall === null && (
                <p role="alert" className="px-1.5 pb-1 pt-2 text-xs text-destructive">
                  {listError}
                </p>
              )}

              {!plugins ? (
                <p className="px-1.5 py-4 text-xs text-muted-foreground">
                  {t("common.loading")}
                </p>
              ) : plugins.length === 0 ? (
                <div className="flex flex-col items-start gap-3 px-1.5 py-6">
                  <div>
                    <p className="text-sm font-medium text-foreground">
                      {t("plugins.installed_empty_title")}
                    </p>
                    <p className="mt-1 max-w-prose text-xs leading-relaxed text-muted-foreground">
                      {t("plugins.installed_empty_desc")}
                    </p>
                  </div>
                  <Button
                    size="sm"
                    variant="primary"
                    onPress={() => setTab("discover")}
                  >
                    {t("plugins.installed_empty_action")}
                  </Button>
                </div>
              ) : (
                <div className="space-y-3 py-1.5">
                  {plugins.map((plugin) => {
                    const Icon = pluginIcon(plugin.icon);
                    // 卡片标题走插件字典（manifest 的可选 title：`{"$t":"key"}` 或字符串），缺省回落 name。
                    const cardTitle =
                      resolveText(plugin.title, {
                        dictionaries,
                        plugin: plugin.id,
                        lang: pluginLang(i18n?.language),
                      }) || plugin.name;
                    return (
                      <div
                        key={plugin.id}
                        data-testid={`plugin-item-${plugin.id}`}
                        className="rounded-lg border border-border/60"
                      >
                        {/* 卡头：图标 + 名称/版本/说明/错误 + 右侧开关与卸载 */}
                        <div className="flex flex-wrap items-start justify-between gap-3 p-3.5">
                          <div className="flex min-w-0 flex-1 items-start gap-2.5">
                            <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
                              <Icon className="size-4" aria-hidden />
                            </span>
                            <div className="min-w-0 flex-1">
                              <div className="flex flex-wrap items-baseline gap-x-2 gap-y-1">
                                <h3 className="text-sm font-medium text-foreground">
                                  {cardTitle}
                                </h3>
                                <PluginTierChip tier={plugin.tier ?? plugin.source} />
                                {plugin.version && (
                                  <span className="text-[11px] tabular-nums text-muted-foreground/70">
                                    v{plugin.version}
                                  </span>
                                )}
                              </div>

                              {plugin.description && (
                                <p className="mt-1 text-xs leading-relaxed text-muted-foreground">
                                  {plugin.description}
                                </p>
                              )}

                              {/* 崩溃 / 起不来：宿主把原因写在 lastError 里，用户得一眼看见为什么点了没反应 */}
                              {plugin.lastError && (
                                <p className="mt-1 text-xs text-destructive">
                                  {plugin.lastError}
                                </p>
                              )}
                            </div>
                          </div>

                          {/* 开关常驻；卸载是破坏性操作，收进行尾「⋯」菜单，卡片上不再占一行按钮 */}
                          <div className="flex shrink-0 items-start gap-1">
                            <HeroSwitch
                              aria-label={plugin.name}
                              isSelected={plugin.enabled}
                              isDisabled={busyId === plugin.id}
                              onChange={(checked: boolean) =>
                                void toggle(plugin, checked)
                              }
                            >
                              {plugin.enabled
                                ? t("plugins.enabled")
                                : t("plugins.disabled")}
                            </HeroSwitch>

                            {/* 只有外部进程插件能卸载：编译进二进制的内置插件不给入口 */}
                            {plugin.transport === "http" && (
                              <PluginRowMenu
                                label={t("automation.more_actions")}
                                onUninstall={() => {
                                  setListError(null);
                                  setPendingUninstall(plugin);
                                }}
                              />
                            )}
                          </div>
                        </div>

                        {/* 授权开关（K0 · F3）：声明 ≠ 授权，逐条开/关；没声明任何能力就整块不出现 */}
                        {/* key=plugin.id:epoch：换插件时整块重挂；权限确认允许后 epoch+1 重挂，摘要立刻变全开 */}
                        <PluginGrantsPanel key={`${plugin.id}:${grantsEpoch}`} pluginId={plugin.id} />

                        {/* 选项：启用且有设置段时直接接在分组内，用一条分隔线与卡头分开；
                            段自身的标题/说明就是这组选项的标签，不再另加小标题或底色面板 */}
                        {plugin.enabled && (
                          <PluginSettingsPanel plugin={plugin} />
                        )}
                        <PluginTasksPanel pluginId={plugin.id} />
                        {/* 同步源区块收进插件卡片内部：停用插件也按 permissions 渲染并给原因引导 */}
                        {plugin.permissions?.includes(SYNC_SOURCE_KIND) && (
                          <SyncSourcePluginSection plugin={plugin} />
                        )}
                      </div>
                    );
                  })}
                </div>
              )}
            </>
          ) : (
            <>
              <MirrorSettingsBar />
              {marketError && (
                <p role="alert" className="px-1.5 pb-1 pt-2 text-xs text-destructive">
                  {marketError}
                </p>
              )}
              {market === null ? (
                <p className="px-1.5 py-4 text-xs text-muted-foreground">
                  {t("common.loading")}
                </p>
              ) : (
                (() => {
                  const rows = market.filter((item) => {
                    // 搜索时用户主动找名字，已装的也要能搜到；
                    // 否则「忽略已安装」开启时隐藏已装且最新的，可更新项仍保留。
                    if (discovering || item.updateAvailable) return true;
                    const isInstalled = installed.has(item.id) || item.installed;
                    return !(hideInstalled && isInstalled);
                  });
                  if (rows.length === 0) {
                    return (
                      <p className="px-1.5 py-4 text-xs text-muted-foreground">
                        {discovering
                          ? t("plugins.market_empty_search")
                          : t("plugins.market_empty")}
                      </p>
                    );
                  }
                  return (
                    <div className="space-y-3 py-1.5">
                      {rows.map((item) => {
                        // 本机清单优先：卸载 / 启停后立刻正确，不等市场那份缓存
                        const local = installed.get(item.id);
                        const isInstalled = local !== undefined || item.installed;
                        const localVersion = local?.version ?? item.installedVersion;
                        const Icon = pluginIcon(item.icon);
                        return (
                          <div
                            key={item.id}
                            data-testid={`plugin-market-item-${item.id}`}
                            role="button"
                            tabIndex={0}
                            onClick={() => openDetail(item)}
                            onKeyDown={(event) => {
                              if (event.key === "Enter" || event.key === " ") {
                                event.preventDefault();
                                openDetail(item);
                              }
                            }}
                            className="flex cursor-pointer flex-wrap items-start justify-between gap-3 rounded-lg border border-border/60 p-3.5 text-left transition-colors hover:bg-default/40 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/50"
                          >
                            <div className="flex min-w-0 flex-1 items-start gap-2.5">
                              <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
                                <Icon className="size-4" aria-hidden />
                              </span>
                              <div className="min-w-0 flex-1">
                                <div className="flex flex-wrap items-baseline gap-x-2 gap-y-1">
                                  <h3 className="text-sm font-medium text-foreground">
                                    {item.name}
                                  </h3>
                                  <PluginTierChip tier={item.tier} />
                                  {item.version && (
                                    <span className="text-[11px] tabular-nums text-muted-foreground/70">
                                      v{item.version}
                                    </span>
                                  )}
                                  {/* 已装版本单独标出来：只有「可更新」时才有意义 ——
                                      不显示的话用户看不出自己装的是哪一版、更新会从哪跳到哪 */}
                                  {isInstalled && localVersion && (
                                    <span className="text-[11px] tabular-nums text-muted-foreground/70">
                                      {item.updateAvailable
                                        ? t("plugins.market_installed_version_update", {
                                            from: localVersion,
                                            to: item.version,
                                          })
                                        : t("plugins.market_installed_version", {
                                            version: localVersion,
                                          })}
                                    </span>
                                  )}
                                </div>
                                {item.description && (
                                  <p className="mt-1 text-xs leading-relaxed text-muted-foreground">
                                    {item.description}
                                  </p>
                                )}
                              </div>
                            </div>
                            <div
                              className="flex shrink-0 items-center gap-1"
                              onClick={(event) => event.stopPropagation()}
                              onKeyDown={(event) => event.stopPropagation()}
                            >
                              {Object.keys(item.platforms).length === 0 ? (
                                <Button size="sm" variant="ghost" isDisabled>
                                  {t("plugins.market_unavailable")}
                                </Button>
                              ) : isInstalled && !item.updateAvailable ? (
                                <Button size="sm" variant="ghost" isDisabled>
                                  {t("plugins.market_installed")}
                                </Button>
                              ) : (
                                <Button
                                  size="sm"
                                  variant={item.updateAvailable ? "secondary" : "primary"}
                                  isDisabled={installingId !== null}
                                  onPress={() => setPendingInstall(item)}
                                >
                                  <Download className="size-4" />
                                  {installingId === item.id
                                    ? t("plugins.market_updating")
                                    : item.updateAvailable
                                      ? t("plugins.market_update")
                                      : t("plugins.market_install")}
                                </Button>
                              )}
                            </div>
                          </div>
                        );
                      })}
                    </div>
                  );
                })()
              )}
            </>
          )}
        </div>
      </section>

      {/* 卸载确认（照 MCPServersSection / DataControl 那处 AlertDialog 用法） */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingUninstall !== null}
          onOpenChange={(open) => {
            if (!open) setPendingUninstall(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("plugins.uninstall_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("plugins.uninstall_confirm_body", {
                    name: pendingUninstall?.name ?? "",
                  })}
                </div>
                {listError && (
                  <div className="mt-2 break-all rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">
                    {listError}
                  </div>
                )}
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingUninstall(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={
                    pendingUninstall !== null &&
                    busyId === pendingUninstall.id
                  }
                  onPress={() => void confirmUninstall()}
                >
                  {t("plugins.uninstall_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      {/* 本地上传未签名确认：选完包先弹这里，点头才带 acknowledgeUnsigned 上传。 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingUpload !== null}
          onOpenChange={(open) => {
            if (!open) setPendingUpload(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("plugins.upload_unsigned_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm text-muted-foreground">
                  {t("plugins.upload_unsigned_body", {
                    name: pendingUpload?.name ?? "",
                  })}
                </div>
                {listError && (
                  <div className="mt-2 break-all rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">
                    {listError}
                  </div>
                )}
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingUpload(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={uploading}
                  onPress={() => void confirmUpload()}
                >
                  {t("plugins.upload_unsigned_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      {/* 安装确认：安装前亮出插件要申请的权限、要代抓的主机（最终以插件包 manifest 为准）。 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingInstall !== null}
          onOpenChange={(open) => {
            if (!open) setPendingInstall(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("plugins.install_confirm_title", {
                    name: pendingInstall?.name ?? "",
                  })}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="space-y-3 text-sm text-muted-foreground">
                  <div>
                    <div className="mb-1.5 text-xs font-medium text-foreground">
                      {t("plugins.install_permissions")}
                    </div>
                    {pendingInstall && pendingInstall.permissions && pendingInstall.permissions.length > 0 ? (
                      <ul className="space-y-1">
                        {pendingInstall.permissions.map((perm) => (
                          <li
                            key={perm}
                            className="flex items-baseline justify-between gap-2"
                          >
                            <span className="text-foreground">
                              {describePermission(perm)}
                            </span>
                            <code className="text-[11px] text-muted-foreground">
                              {perm}
                            </code>
                          </li>
                        ))}
                      </ul>
                    ) : (
                      <span className="text-xs">{t("plugins.install_none")}</span>
                    )}
                  </div>
                  <div>
                    <div className="mb-1.5 text-xs font-medium text-foreground">
                      {t("plugins.install_hosts")}
                    </div>
                    {pendingInstall && pendingInstall.hosts && pendingInstall.hosts.length > 0 ? (
                      <ul className="space-y-1">
                        {pendingInstall.hosts.map((host) => (
                          <li
                            key={host}
                            className="flex items-baseline justify-between gap-2"
                          >
                            <span className="text-foreground">
                              {host === "*" ? t("plugin_grants.wildcard_host") : host}
                            </span>
                            {host === "*" && (
                              <code className="text-[11px] text-muted-foreground">
                                {host}
                              </code>
                            )}
                          </li>
                        ))}
                      </ul>
                    ) : (
                      <span className="text-xs">{t("plugins.install_none")}</span>
                    )}
                  </div>
                  <p className="text-[11px] text-muted-foreground/70">
                    {t("plugins.install_manifest_hint")}
                  </p>
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingInstall(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="primary"
                  isDisabled={installingId !== null}
                  onPress={() => {
                    const item = pendingInstall;
                    setPendingInstall(null);
                    if (item) void installFromMarketItem(item);
                  }}
                >
                  {t("actions.confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>

      {/* 启用前权限确认：首次启用 / 更新新增声明权限时弹出；允许后按声明全量授权并启用。 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingConsent !== null}
          onOpenChange={(open) => {
            if (!open) setPendingConsent(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("plugins.consent_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                {pendingConsent && (
                  <div className="space-y-3 text-sm text-muted-foreground">
                    <p>
                      {t("plugins.consent_name", { name: pendingConsent.name })}
                    </p>
                    {pendingConsent.grants.capabilityEntries.length > 0 && (
                      <div>
                        <div className="mb-1.5 text-xs font-medium text-foreground">
                          {t("plugins.install_permissions")}
                        </div>
                        <ul className="space-y-1">
                          {pendingConsent.grants.capabilityEntries.map((entry) => (
                            <li
                              key={entry.value}
                              className="flex items-baseline justify-between gap-2"
                            >
                              <span className="text-foreground">
                                {entry.unknown
                                  ? t("plugin_grants.unknown")
                                  : describePermission(
                                      entry.value,
                                      pendingConsent.grants.descriptions,
                                    )}
                              </span>
                              <code className="text-[11px] text-muted-foreground">
                                {entry.value}
                              </code>
                            </li>
                          ))}
                        </ul>
                      </div>
                    )}
                    {pendingConsent.grants.hostEntries.length > 0 && (
                      <div>
                        <div className="mb-1.5 text-xs font-medium text-foreground">
                          {t("plugins.install_hosts")}
                        </div>
                        <ul className="space-y-1">
                          {pendingConsent.grants.hostEntries.map((entry) => (
                            <li
                              key={entry.value}
                              className="flex items-baseline justify-between gap-2"
                            >
                              <span className="text-foreground">
                                {entry.value === "*"
                                  ? t("plugin_grants.wildcard_host")
                                  : entry.value}
                              </span>
                              {entry.value === "*" && (
                                <code className="text-[11px] text-muted-foreground">
                                  {entry.value}
                                </code>
                              )}
                            </li>
                          ))}
                        </ul>
                      </div>
                    )}
                    {(pendingConsent.grants.replaceEntries ?? []).length > 0 && (
                      <div>
                        <div className="mb-1.5 text-xs font-medium text-foreground">
                          {t("plugin_grants.replaces")}
                        </div>
                        <ul className="space-y-1">
                          {(pendingConsent.grants.replaceEntries ?? []).map((entry) => (
                            <li
                              key={entry.value}
                              className="flex items-baseline justify-between gap-2"
                            >
                              <span className="text-foreground">
                                {entry.unknown
                                  ? t("plugin_grants.unknown")
                                  : t(`plugin_grants.replace_${entry.value}`)}
                              </span>
                              <code className="text-[11px] text-muted-foreground">
                                {entry.value}
                              </code>
                            </li>
                          ))}
                        </ul>
                      </div>
                    )}
                    <p className="text-xs leading-relaxed">{t("plugins.consent_body")}</p>
                  </div>
                )}
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingConsent(null)}
                >
                  {t("plugins.consent_cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="primary"
                  isDisabled={busyId !== null}
                  onPress={() => void confirmConsent()}
                >
                  {t("plugins.consent_confirm")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
      {/* 插件详情：装之前先看 README。清单只给 readmeUrl，点开时按需拉取 */}
      <Modal>
        <Button className="hidden" aria-hidden />
        <Modal.Backdrop
          isOpen={detailItem !== null}
          onOpenChange={(open) => {
            if (!open) setDetailItem(null);
          }}
        >
          <Modal.Container>
            <Modal.Dialog className="max-w-2xl">
              <Modal.Header>
                <Modal.Heading>{detailItem?.name}</Modal.Heading>
                <div className="flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
                  {detailItem?.version && (
                    <span className="tabular-nums">v{detailItem.version}</span>
                  )}
                  {detailItem?.author && <span>{detailItem.author}</span>}
                  {detailItem?.minHostVersion && (
                    <span className="tabular-nums">
                      {t("plugins.detail_requires_host", {
                        version: detailItem.minHostVersion,
                      })}
                    </span>
                  )}
                  {isSafeHref(detailItem?.homepage) && (
                    <a
                      href={detailItem.homepage}
                      target="_blank"
                      rel="noopener noreferrer"
                      className="inline-flex items-center gap-1 text-primary hover:underline"
                    >
                      <ExternalLink className="size-3" aria-hidden />
                      {t("plugins.detail_homepage")}
                    </a>
                  )}
                </div>
              </Modal.Header>
              <Modal.Body>
                <div className="max-h-[52vh] overflow-y-auto rounded-xl border border-border/50 bg-card/40 px-3.5 py-3">
                  {detailLoading ? (
                    <p className="text-sm text-muted-foreground">{t("plugins.detail_loading")}</p>
                  ) : detailFailed && !detailHtml ? (
                    <p className="text-sm text-muted-foreground">{t("plugins.detail_read_failed")}</p>
                  ) : (
                    <PluginReadme html={detailHtml} />
                  )}
                </div>
              </Modal.Body>
              <Modal.Footer>
                <Button
                  size="sm"
                  variant="outline"
                  onPress={() => setDetailItem(null)}
                >
                  {t("actions.close")}
                </Button>
              </Modal.Footer>
              <Modal.CloseTrigger />
            </Modal.Dialog>
          </Modal.Container>
        </Modal.Backdrop>
      </Modal>
    </div>
  );
}
