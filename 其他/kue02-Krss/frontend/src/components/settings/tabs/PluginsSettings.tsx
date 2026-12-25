import { useCallback, useEffect, useRef, useState } from "react";
import type { ComponentType } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Chip } from "@heroui/react";
import {
  AtSign,
  Bell,
  MessagesSquare,
  Puzzle,
  Rss,
  Upload,
} from "lucide-react";
import {
  fetchPlugins,
  rescanPlugins,
  setPluginEnabled,
  uninstallPlugin,
  uploadPlugin,
} from "@/plugins/api";
import type { PluginMeta } from "@/plugins/types";
import { PLUGIN_SETTINGS_SECTIONS } from "@/plugins/registry";
import { PLUGIN_CONTRIBUTIONS_QUERY_KEY } from "@/plugins/useContributions";
import { PLUGIN_VIEWS_QUERY_KEY } from "@/plugins/usePluginViews";
import { queryClient } from "@/lib/queryClient";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { SectionCard } from "@/components/settings/settings-primitives";

/** 内置插件的图标；只影响观感，未登记的（含所有外部插件）统一回落 Puzzle。 */
const PLUGIN_ICONS: Record<string, ComponentType<{ className?: string }>> = {
  bark: Bell,
  rsshub: Rss,
  bilicomments: MessagesSquare,
  githubavatar: AtSign,
};

/**
 * 设置 → 插件（55-8）。
 *
 * 这一页只做三件事：把清单列出来、能启停、给各插件的设置段留挂点。
 * - 清单 / 启停 / 崩溃原因全走 API（外挂插件与内置插件同一份出参）；
 * - 设置段是**代码**，随前端包发，按插件 id 在 `plugins/registry.tsx` 登记，
 *   没登记的插件只显示卡片（不报错，只是这段还没做）；
 * - 停用后设置段与自动化动作一并消失 —— 这里只管界面，动作失效由后端 dispatch 保证。
 *
 * 视觉上与「AI 设置 / 数据控制」同一套外壳：整页一张 SectionCard（图标 + 标题 +
 * 说明 + 右上角操作）。插件区每个插件是一个**细边框分组**（图标/名称/徽标/说明 +
 * 右侧开关与卸载）；启用且有设置段的插件，在分组内用一条分隔线直接接设置段
 * （段自身的标题/说明就是这组选项的标签），不再另套底色面板或「选项」小标题，
 * 整页只保留「页卡 + 插件分组」两层。
 */
export function PluginsSettings() {
  const { t } = useTranslation();
  const [plugins, setPlugins] = useState<PluginMeta[] | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [busyId, setBusyId] = useState<string | null>(null);
  const [rescanning, setRescanning] = useState(false);
  const [uploading, setUploading] = useState(false);
  const fileInputRef = useRef<HTMLInputElement>(null);
  // 卸载二次确认：点「卸载」先落到这里，确认后才真调 DELETE
  const [pendingUninstall, setPendingUninstall] = useState<PluginMeta | null>(
    null,
  );

  useEffect(() => {
    let alive = true;
    fetchPlugins()
      .then((list) => {
        if (alive) setPlugins(list);
      })
      .catch((e: unknown) => {
        if (alive) setError(e instanceof Error ? e.message : String(e));
      });
    return () => {
      alive = false;
    };
  }, []);

  const rescan = useCallback(async () => {
    setRescanning(true);
    setError(null);
    try {
      setPlugins(await rescanPlugins());
      // 56-4：新扫进来的外部插件会带进自己的界面贡献（右键菜单 / 工具栏…），
      // 停用也一样要它立刻从各挂点上消失 —— 这里让贡献表失效，挂点自己重拉一次。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      // 56-28：视图清单同理 —— 新插件带来自己的视图，停用的要从切换器上消失。
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setRescanning(false);
    }
  }, []);

  const installPackage = useCallback(async (file: File) => {
    setUploading(true);
    setError(null);
    try {
      setPlugins(await uploadPlugin(file));
      // 新插件可能带界面贡献与视图；与启停/重扫同一套失效口径。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
    } catch (e: unknown) {
      setError(
        t("plugins.install_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    } finally {
      setUploading(false);
    }
  }, [t]);

  const toggle = useCallback(async (plugin: PluginMeta, next: boolean) => {
    setBusyId(plugin.id);
    setError(null);
    try {
      // PATCH 直接回整份清单：启停后不用再补一次 GET，也不会出现「勾了但卡片还是旧的」
      setPlugins(await setPluginEnabled(plugin.id, next));
      // 56-4：启停改的正是「哪些插件在生效」，所以界面贡献跟着变 —— 不失效的话
      // 停用插件后它的右键菜单项会挂在那儿，点了才发现后端已经拒绝。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      // 56-28：停用插件的视图立刻从切换器消失；若正开着它的视图，路由钩子会把
      // `?view=` 摘掉并回落内置视图（不会白屏）。
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
    } catch (e: unknown) {
      setError(e instanceof Error ? e.message : String(e));
    } finally {
      setBusyId(null);
    }
  }, []);

  // 确认卸载：DELETE 回整份清单，页面直接用它刷新；贡献表 / 视图清单跟着失效。
  const confirmUninstall = useCallback(async () => {
    if (!pendingUninstall) return;
    const plugin = pendingUninstall;
    setBusyId(plugin.id);
    setError(null);
    try {
      setPlugins(await uninstallPlugin(plugin.id));
      // 插件卸掉后它的界面贡献与视图都要从各挂点消失 —— 与启停同一套失效口径。
      void queryClient.invalidateQueries({
        queryKey: PLUGIN_CONTRIBUTIONS_QUERY_KEY,
      });
      void queryClient.invalidateQueries({ queryKey: PLUGIN_VIEWS_QUERY_KEY });
      setPendingUninstall(null);
    } catch (e: unknown) {
      setError(
        t("plugins.uninstall_failed", {
          reason: e instanceof Error ? e.message : String(e),
        }),
      );
    } finally {
      setBusyId(null);
    }
  }, [pendingUninstall, t]);

  return (
    <div className="space-y-5">
      <SectionCard
        icon={<Puzzle className="size-4" />}
        title={t("plugins.settings")}
        description={t("plugins.install_hint")}
        action={
          <div className="flex flex-wrap items-center justify-end gap-2">
            <input
              ref={fileInputRef}
              type="file"
              accept=".zip,application/zip"
              className="hidden"
              onChange={(event) => {
                const file = event.target.files?.[0];
                // 清空 value：同一个包重选一次也要能触发 onChange
                event.target.value = "";
                if (file) void installPackage(file);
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
          </div>
        }
      >
        {error && pendingUninstall === null && (
          <p role="alert" className="px-1 pb-1 text-xs text-destructive">
            {error}
          </p>
        )}

        {!plugins ? (
          <p className="px-1 py-2 text-xs text-muted-foreground">
            {t("common.loading")}
          </p>
        ) : (
          <div className="space-y-3">
            {plugins.map((plugin) => {
              const Section = PLUGIN_SETTINGS_SECTIONS[plugin.id];
              const Icon = PLUGIN_ICONS[plugin.id] ?? Puzzle;
              return (
                <div
                  key={plugin.id}
                  data-testid={`plugin-item-${plugin.id}`}
                  className="rounded-lg border border-border/60"
                >
                  {/* 卡头：图标 + 名称/徽标/版本/说明/错误 + 右侧开关与卸载 */}
                  <div className="flex flex-wrap items-start justify-between gap-3 p-3.5">
                    <div className="flex min-w-0 flex-1 items-start gap-2.5">
                      <span className="mt-0.5 flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
                        <Icon className="size-4" aria-hidden />
                      </span>
                      <div className="min-w-0 flex-1">
                        <div className="flex flex-wrap items-center gap-x-2 gap-y-1">
                          <h3 className="text-sm font-medium text-foreground">
                            {plugin.name}
                          </h3>
                          {plugin.builtin && (
                            <Chip
                              size="sm"
                              variant="tertiary"
                              className="border border-border text-muted-foreground"
                            >
                              {t("plugins.builtin")}
                            </Chip>
                          )}
                          {plugin.transport === "http" && (
                            <Chip
                              size="sm"
                              variant="tertiary"
                              className="border border-border text-muted-foreground"
                            >
                              {t("plugins.external")}
                            </Chip>
                          )}
                          {plugin.version && (
                            <span className="text-[11px] text-muted-foreground/70">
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

                    <div className="flex shrink-0 flex-col items-end gap-2">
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

                      {/* 只有外部插件能卸载：内置插件编译进二进制，不给入口 */}
                      {plugin.transport === "http" && (
                        <Button
                          size="sm"
                          variant="danger-soft"
                          isDisabled={busyId === plugin.id}
                          onPress={() => {
                            setError(null);
                            setPendingUninstall(plugin);
                          }}
                        >
                          {t("plugins.uninstall")}
                        </Button>
                      )}
                    </div>
                  </div>

                  {/* 选项：启用且有设置段时直接接在分组内，用一条分隔线与卡头分开；
                      段自身的标题/说明就是这组选项的标签，不再另加小标题或底色面板 */}
                  {plugin.enabled && Section && (
                    <div className="border-t border-border/50 px-3.5 py-3">
                      <Section />
                    </div>
                  )}
                </div>
              );
            })}
          </div>
        )}
      </SectionCard>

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
                {error && (
                  <div className="mt-2 break-all rounded-md bg-destructive/10 px-3 py-2 text-xs text-destructive">
                    {error}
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
    </div>
  );
}
