import { useCallback, useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { AlertDialog, Button, Chip } from "@heroui/react";
import { Globe, Plus, Trash2 } from "lucide-react";
import { showToast } from "@/stores/toast-store";
import {
  addPluginNetHost,
  fetchPluginNetHosts,
  removePluginNetHost,
  type PluginNetHosts,
} from "./api";

/** 校验一条用户自定义 origin：仅 http/https、无 userinfo/path/query/fragment、拒绝通配。 */
function isValidOrigin(value: string): boolean {
  const trimmed = value.trim();
  if (!trimmed || trimmed.includes("*")) return false;
  try {
    const u = new URL(trimmed);
    if (u.protocol !== "http:" && u.protocol !== "https:") return false;
    if (u.username || u.password) return false;
    if (u.pathname !== "/" || u.search || u.hash) return false;
    return u.hostname.length > 0;
  } catch {
    return false;
  }
}

/** 归一展示用 origin：去尾斜杠，便于去重与比对。 */
function normalizeOrigin(value: string): string {
  return value.trim().replace(/\/+$/, "");
}

/**
 * 插件出网「自定义主机」区（总计划 §2.5）。
 *
 * 列出 manifest 声明的主机与用户显式授权的精确 origin；用户可添加 / 删除自定义 origin。
 * 确认弹层说明：这是显式允许该插件访问这个精确地址，可能包含局域网 / 私网；
 * 云元数据地址始终禁止（后端兜底拦截）。
 */
export function PluginNetHostsPanel({ pluginId }: { pluginId: string }) {
  const { t } = useTranslation();
  const [hosts, setHosts] = useState<PluginNetHosts | null>(null);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [input, setInput] = useState("");
  const [inputError, setInputError] = useState("");
  const [adding, setAdding] = useState(false);
  const [removing, setRemoving] = useState<string | null>(null);
  const [pendingOrigin, setPendingOrigin] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    try {
      const result = await fetchPluginNetHosts(pluginId);
      setHosts(result);
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      setLoaded(true);
    }
  }, [pluginId]);

  useEffect(() => {
    void refresh();
  }, [refresh]);

  const submitAdd = () => {
    const origin = normalizeOrigin(input);
    if (!isValidOrigin(origin)) {
      setInputError(t("plugin_grants.hosts_invalid_origin"));
      return;
    }
    if (hosts?.userHosts.some((item) => normalizeOrigin(item) === origin)) {
      setInputError(t("plugin_grants.hosts_duplicate"));
      return;
    }
    setInputError("");
    setPendingOrigin(origin);
  };

  const confirmAdd = async () => {
    if (!pendingOrigin || adding) return;
    setAdding(true);
    try {
      const result = await addPluginNetHost(pluginId, pendingOrigin);
      setHosts(result);
      setInput("");
      setPendingOrigin(null);
      showToast(t("plugin_grants.hosts_added"));
    } catch (error) {
      showToast(
        `${t("plugin_grants.hosts_add_failed")}：${
          error instanceof Error ? error.message : ""
        }`,
      );
    } finally {
      setAdding(false);
    }
  };

  const remove = async (origin: string) => {
    if (removing) return;
    setRemoving(origin);
    try {
      const result = await removePluginNetHost(pluginId, origin);
      setHosts(result);
      showToast(t("plugin_grants.hosts_removed"));
    } catch (error) {
      showToast(
        `${t("plugin_grants.hosts_remove_failed")}：${
          error instanceof Error ? error.message : ""
        }`,
      );
    } finally {
      setRemoving(null);
    }
  };

  if (!loaded) {
    return (
      <p
        data-slot="plugin-net-hosts-loading"
        className="text-[11px] text-muted-foreground"
      >
        {t("plugin_grants.loading")}
      </p>
    );
  }

  if (failed) {
    return (
      <div
        data-slot="plugin-net-hosts-failed"
        className="flex items-center gap-2"
      >
        <p className="min-w-0 flex-1 text-[11px] text-destructive">
          {t("plugin_grants.hosts_load_failed")}
        </p>
        <Button size="sm" variant="outline" onPress={() => void refresh()}>
          {t("plugin_grants.hosts_retry")}
        </Button>
      </div>
    );
  }

  const declared = hosts?.declaredHosts ?? [];
  const userHosts = hosts?.userHosts ?? [];

  return (
    <section
      data-slot="plugin-net-hosts"
      className="space-y-2"
    >
      <div className="border-b border-border/45 bg-secondary/35 px-3 py-1.5">
        <h4 className="text-[11px] font-medium text-muted-foreground">
          {t("plugin_grants.custom_hosts")}
        </h4>
      </div>

      {declared.length === 0 && userHosts.length === 0 ? (
        <p className="px-2 py-2 text-[11px] text-muted-foreground">
          {t("plugin_grants.custom_hosts_empty")}
        </p>
      ) : (
        <ul className="space-y-1 px-1.5 py-1">
          {declared.map((origin) => (
            <li
              key={`declared:${origin}`}
              data-host={origin}
              className="flex min-h-9 items-center gap-2.5 rounded-md px-2 py-1.5"
            >
              <Globe className="size-3.5 shrink-0 text-muted-foreground" />
              <span className="min-w-0 flex-1 truncate font-mono text-[11.5px] text-foreground">
                {origin}
              </span>
              <Chip size="sm">
                {t("plugin_grants.hosts_declared")}
              </Chip>
            </li>
          ))}
          {userHosts.map((origin) => (
            <li
              key={`user:${origin}`}
              data-host={origin}
              className="flex min-h-9 items-center gap-2.5 rounded-md px-2 py-1.5 transition-colors hover:bg-secondary/45"
            >
              <Globe className="size-3.5 shrink-0 text-muted-foreground" />
              <span className="min-w-0 flex-1 truncate font-mono text-[11.5px] text-foreground">
                {origin}
              </span>
              <Button
                size="sm"
                variant="ghost"
                isDisabled={removing === origin}
                aria-label={t("plugin_grants.hosts_remove", { origin })}
                onPress={() => void remove(origin)}
              >
                <Trash2 className="size-3.5" />
              </Button>
            </li>
          ))}
        </ul>
      )}

      <div className="space-y-1.5 px-1.5 py-1">
        <div className="flex items-center gap-2">
          <input
            type="text"
            value={input}
            onChange={(e) => {
              setInput(e.target.value);
              if (inputError) setInputError("");
            }}
            placeholder={t("plugin_grants.hosts_input_placeholder")}
            spellCheck={false}
            autoComplete="off"
            autoCapitalize="off"
            autoCorrect="off"
            aria-label={t("plugin_grants.custom_hosts")}
            className="min-w-0 flex-1 rounded-field border border-border bg-background px-3 py-1.5 text-xs focus:outline-none focus:ring-2 focus:ring-primary/50"
          />
          <Button
            size="sm"
            variant="outline"
            isDisabled={adding || input.trim() === ""}
            onPress={submitAdd}
          >
            <Plus className="size-3.5" />
            {t("plugin_grants.hosts_add")}
          </Button>
        </div>
        {inputError && (
          <p className="text-[11px] text-destructive">{inputError}</p>
        )}
        <p className="text-[10.5px] leading-relaxed text-muted-foreground">
          {t("plugin_grants.custom_hosts_hint")}
        </p>
      </div>

      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={pendingOrigin !== null}
          onOpenChange={(open) => {
            if (!open) setPendingOrigin(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-lg">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("plugin_grants.hosts_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="space-y-2 text-sm text-muted-foreground">
                  <p className="break-all font-mono text-xs text-foreground">
                    {pendingOrigin}
                  </p>
                  <p>{t("plugin_grants.hosts_confirm_body")}</p>
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  onPress={() => setPendingOrigin(null)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="primary"
                  isDisabled={adding}
                  onPress={() => void confirmAdd()}
                >
                  {t("plugin_grants.hosts_confirm_add")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </section>
  );
}
