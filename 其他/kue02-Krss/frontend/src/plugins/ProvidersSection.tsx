import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { Select } from "@/components/ui/select";
import { showToast } from "@/stores/toast-store";
import { fetchProviders, selectProvider } from "./api";
import type { PluginProvider } from "./types";

/**
 * Provider 选择区（P4-4，已安装插件页全局区）。
 *
 * 按 kind 分组列出当前可用 Provider，用户切换后落库；插件停用 / 卸载导致 Provider 消失后，
 * 后端解析选中项时回落空，这里的下拉随之显示「未选择」。无可用 Provider 时给空态提示。
 */
const REF_SEP = "::";

export function ProvidersSection() {
  const { t } = useTranslation();
  const [providers, setProviders] = useState<PluginProvider[]>([]);
  const [loaded, setLoaded] = useState(false);
  const [failed, setFailed] = useState(false);
  const [savingKind, setSavingKind] = useState<string | null>(null);

  const refresh = async () => {
    try {
      setProviders(await fetchProviders());
      setFailed(false);
    } catch {
      setFailed(true);
    } finally {
      setLoaded(true);
    }
  };

  useEffect(() => {
    void refresh();
  }, []);

  const groups = useMemo(() => {
    const map = new Map<string, PluginProvider[]>();
    for (const provider of providers) {
      const list = map.get(provider.kind) ?? [];
      list.push(provider);
      map.set(provider.kind, list);
    }
    return [...map.entries()];
  }, [providers]);

  if (failed || !loaded) return null;

  if (providers.length === 0) {
    return (
      <p data-slot="providers-empty" className="px-1.5 py-2 text-xs text-muted-foreground">
        {t("plugins.providers_empty")}
      </p>
    );
  }

  const choose = async (kind: string, raw: string) => {
    if (!raw) return;
    const sep = raw.indexOf(REF_SEP);
    if (sep < 0) return;
    const pluginId = raw.slice(0, sep);
    const id = raw.slice(sep + REF_SEP.length);
    setSavingKind(kind);
    try {
      await selectProvider(kind, pluginId, id);
      await refresh();
    } catch (error) {
      showToast(
        `${t("plugins.providers_save_failed")}：${error instanceof Error ? error.message : ""}`,
      );
    } finally {
      setSavingKind(null);
    }
  };

  return (
    <div data-slot="providers" className="space-y-3 px-1.5 py-2">
      {groups.map(([kind, list]) => {
        const selected = list.find((item) => item.selected);
        const value = selected ? `${selected.pluginId}${REF_SEP}${selected.id}` : "";
        const options = list.map((item) => ({
          value: `${item.pluginId}${REF_SEP}${item.id}`,
          label: item.label || item.id,
        }));
        return (
          <div key={kind} className="flex items-center gap-3">
            <span className="w-28 shrink-0 text-xs text-foreground">{kind}</span>
            <Select
              ariaLabel={kind}
              className="max-w-sm"
              value={value}
              options={options}
              placeholder={t("plugins.providers_none")}
              disabled={savingKind === kind}
              onChange={(next) => void choose(kind, next)}
            />
          </div>
        );
      })}
    </div>
  );
}
