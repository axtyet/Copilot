import { AlertCircle, Check, Circle } from "lucide-react";
import { useTranslation } from "react-i18next";
import type { PluginDependencyStatus } from "./types";
import { cn } from "@/lib/utils";

/** 必选且当前未满足的依赖（头部警示行与 UI 门禁提示共用）。 */
export function unresolvedRequiredDependencies(
  deps?: PluginDependencyStatus[],
): PluginDependencyStatus[] {
  if (!deps || deps.length === 0) return [];
  return deps.filter((dep) => !dep.optional && !dep.satisfied);
}

/**
 * 依赖区块（已安装卡片展开区 / 诊断弹窗口径一致）：
 * 单列紧凑列表，无依赖声明时由调用方决定是否整块不渲染（诊断弹窗里显示「无依赖」）。
 */
export function PluginDependenciesList({
  dependencies,
  className,
}: {
  dependencies?: PluginDependencyStatus[];
  className?: string;
}) {
  const { t } = useTranslation();
  const deps = dependencies ?? [];
  if (deps.length === 0) {
    return (
      <p className={cn("text-xs text-muted-foreground", className)}>
        {t("plugins.dep_none")}
      </p>
    );
  }
  return (
    <ul data-slot="plugin-dependencies" className={cn("space-y-1.5", className)}>
      {deps.map((dep) => {
        const ok = dep.code === "ok";
        const optionalUnsatisfied = Boolean(dep.optional) && !ok;
        const bad = !dep.satisfied && !dep.optional;
        const Icon = ok ? Check : optionalUnsatisfied ? Circle : AlertCircle;
        const label = dep.name || dep.id;
        // 状态文案按真实原因（code）展示：可选依赖缺失/停用也显示「未安装/未启用」+「可选」，
        // 而不是笼统的「已满足」（后端 Satisfied=true 只表示不阻塞启用）。
        const statusText = ok
          ? t("plugins.dep_ok")
          : dep.code === "missing"
            ? t("plugins.dep_missing")
            : dep.code === "disabled"
              ? t("plugins.dep_disabled")
              : dep.code === "version"
                ? t("plugins.dep_version", { version: dep.minVersion ?? "" })
                : t("plugins.dep_missing");
        return (
          <li
            key={dep.id}
            data-testid={`plugin-dependency-${dep.id}`}
            data-dep-code={dep.code}
            className={cn(
              "flex min-w-0 flex-wrap items-center gap-x-1.5 gap-y-0.5 text-xs leading-5",
              optionalUnsatisfied && "text-muted-foreground",
            )}
          >
            <Icon
              className={cn(
                "size-3 shrink-0",
                bad ? "text-destructive" : "text-muted-foreground",
              )}
              aria-hidden
            />
            <span className={cn("min-w-0 break-words", bad ? "text-foreground" : "")}>
              {label}
            </span>
            {dep.minVersion && (
              <span className="text-[11px] tabular-nums text-muted-foreground">
                ≥ v{dep.minVersion}
              </span>
            )}
            {dep.optional && (
              <span className="rounded-full bg-default/50 px-1.5 text-[10.5px] leading-4 text-muted-foreground">
                {t("plugins.dep_optional")}
              </span>
            )}
            <span
              className={cn(
                "text-[11px] leading-4",
                bad ? "text-destructive" : "text-muted-foreground",
              )}
            >
              {statusText}
            </span>
          </li>
        );
      })}
    </ul>
  );
}

/** 头部警示行文案：缺少依赖：{名称1}、{名称2}（优先插件显示名，最多列 2 个，其余「等 N 个」）。 */
export function missingDependenciesSummary(
  missing: PluginDependencyStatus[],
  t: (key: string, options?: Record<string, unknown>) => string,
): string {
  const names = missing.map((dep) => dep.name || dep.id);
  const shown = names.slice(0, 2).join(t("plugins.dep_list_sep"));
  const rest = names.length - 2;
  if (rest > 0) {
    return t("plugins.dep_missing_header_more", { names: shown, count: rest });
  }
  return t("plugins.dep_missing_header", { names: shown });
}
