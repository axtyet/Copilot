import { useMutation, useQueryClient, type QueryClient } from "@tanstack/react-query";
import { showToast } from "@/stores/toast-store";
import { invalidateEntryCardDecorations } from "./entry-card-decorations";
import { exportPluginFiles, invokePluginAction } from "./api";
import { openAreaView } from "./areaHostStore";
import { dispatchPluginResultNavigate } from "./plugin-navigate-host";
import type { PageModalSpec } from "./areas";
import { parseFormModalSpec, parseLinkResultSpec } from "./declarative";
import { parseActionResult } from "./action-result";
import type {
  PluginContribution,
  PluginInvokeResult,
  PluginSelection,
} from "./types";

/**
 * 插件动作的「刷新意图」→ 前端已有 query key（56-8）。
 *
 * 插件只会声明它希望刷新的**语义**名字（`refresh: ["entries"]`），拼具体 queryKey 是宿主的
 * 事：插件的 query key 一改，插件不该跟着改。这里只认 `REFRESH_QUERY_KEYS` 登记的五类
 * （entries / feeds / filters / views / decorations）；插件写了别的一律忽略 ——
 * 宁可少刷一次，也不能让一条 `refresh: ["../../secret"]` 之类的手滑把整个缓存树打翻。
 */
export const REFRESH_QUERY_KEYS: Record<string, readonly string[]> = {
  entries: ["entries"],
  feeds: ["feeds"],
  filters: ["filters"],
  views: ["views"],
  // 56-32：正文装饰（标注插件高亮后要立刻重画，否则得手动刷新才看得到）
  decorations: ["decorations"],
};

/**
 * 按插件返回的 refresh 语义名失效宿主缓存；完整动作链与声明式面板共用。
 * queryClient 允许缺省（如面板在无 QueryClient 的单元测试里）：装饰仓仍会失效。
 */
export function applyPluginRefresh(
  names: readonly string[] | undefined,
  queryClient?: Pick<QueryClient, "invalidateQueries">,
): void {
  for (const name of names ?? []) {
    const queryKey = REFRESH_QUERY_KEYS[name];
    if (queryKey && queryClient) {
      void queryClient.invalidateQueries({ queryKey });
    }
    // 条目卡片装饰（整卡模糊等）是独立模块级仓，不在 react-query 树里；
    // 插件动作回 refresh:["decorations"]（如标记 / 取消隐藏内容）时一并失效重取。
    if (name === "decorations") {
      invalidateEntryCardDecorations();
    }
  }
}

export type InvokePluginActionInput = {
  selection: PluginSelection;
  config?: Record<string, string>;
  /** settings.schema 动作的字段当前值（v2 §4.1）；宿主原样透传给插件 InvokeRequest.Params */
  params?: Record<string, unknown>;
  /** K0 · F1 数据源输入框的内容；宿主原样透传给插件 InvokeRequest.Query */
  query?: string;
  /**
   * K0 · F1 行内动作被点的那一行 `{key, props}`。
   *
   * 宿主**原样**透传给插件 `InvokeRequest.Payload`（不做任何改写 / 过滤）；
   * 插件回答里的 `payload` 也**原样**回到调用方手里（`PluginInvokeResult.payload`）。
   */
  payload?: unknown;
};

/**
 * 执行一条界面贡献背后的插件动作（56-8）。
 *
 * 归还的是 `useMutation` 的结果，调用方按需用 `mutate` / `isPending` 挂按钮状态。
 * 三件事都收在这一处，避免每个挂点各写一遍：
 * 1. body 里的 `surface` 来自贡献项本身（插件据此知道自己在哪个挂点被点）；
 * 2. 插件回的 `message` 直接弹提示 —— 文案由插件决定（它才知道自己刚做了什么），
 *    空串/缺省不弹（插件可以不说话）；
 * 3. `refresh` 决定失效哪些缓存：优先用本次返回值（可能按实际结果收窄），没给才退回
 *    贡献项上声明的静态 `refresh`。
 *
 * 关于 level：仓库的 toast store 只有 `showToast(message)`、没有等级参数（成功/失败同一形态，
 * 见 stores/toast-store.ts），所以这里不伪造一个不存在的 error 样式，成功与失败都走同一个
 * `showToast`；错误文案本身就是「失败原因」，用户看文案即可分辨。
 */
export function useInvokePluginAction(contribution: PluginContribution) {
  const queryClient = useQueryClient();
  const { plugin, action, surface } = contribution;

  return useMutation<PluginInvokeResult, Error, InvokePluginActionInput>({
    mutationFn: ({ selection, config, params, query, payload }) =>
      invokePluginAction(plugin, action, { surface, selection, config, params, query, payload }),
    onSuccess: (result, { selection }) => {
      // 声明式动作回执里的宿主跳转：与视觉分派独立，先交给注册的宿主处理器（补 owner / 校验归属）。
      dispatchPluginResultNavigate(result, plugin);
      const hostErrors = hostOpsErrors(result);
      const message = result.message ?? "";
      // hostOps 失败时后端回执里带逐条 errors；优先播报失败原因，避免同时弹插件成功文案。
      if (hostErrors.length > 0) {
        showToast(hostErrors.join("；"));
      } else if (result.kind === "pageModal") {
        // 插件返回富页面模态框（如右键菜单点开配置页）：菜单一点就卸载，模态框必须挂在
        // App 顶层 AreaHost 容器（PluginModal + SandboxFrame），才不会随触发菜单消失。
        const parsed = parseActionResult(result);
        if (parsed.kind === "pageModal") {
          const spec: PageModalSpec = {
            title: parsed.title,
            page: parsed.page,
            ...(parsed.size ? { size: parsed.size } : {}),
            ...(parsed.context ? { context: parsed.context } : {}),
          };
          openAreaView({
            kind: "pageModal",
            plugin,
            spec,
            ...(contribution.permissions ? { permissions: contribution.permissions } : {}),
          });
        } else {
          openAreaView({ kind: "result", plugin, response: parsed });
        }
      } else if (result.kind === "formModal") {
        // 动态表单模态框：插件只交 FormSpec，宿主用原生控件画并挂在 App 顶层。
        const spec = parseFormModalSpec(result.payload);
        if (spec) {
          openAreaView({
            kind: "formModal",
            plugin,
            spec,
            surface,
            selection,
          });
        } else {
          openAreaView({
            kind: "result",
            plugin,
            response: parseActionResult(result),
          });
        }
      } else if (result.kind === "linkResult") {
        // 链接结果模态框：label + 只读 URL + 复制/安全打开，宿主统一渲染。
        const spec = parseLinkResultSpec(result.payload);
        if (spec) {
          openAreaView({ kind: "linkResult", plugin, spec });
        } else {
          openAreaView({
            kind: "result",
            plugin,
            response: parseActionResult(result),
          });
        }
      } else if (result.kind === "dialog") {
        // 旧轨右键 / 工具栏动作返回 dialog：菜单一点就卸载，挂在触发方身上的弹窗会跟着消失。
        // 压进全局结果模态框（App 顶层 AreaHost 容器），结果页不会随菜单一起卸载。
        openAreaView({
          kind: "result",
          plugin,
          response: parseActionResult(result),
        });
      } else if (message) {
        showToast(message);
      }

      // 插件导出的文件：优先写进「设置 → 通用 → 导出目录」（Obsidian vault 之类）；
      // 没配目录（后端 400）就回落浏览器下载 —— 两条路都得让用户拿到文件。
      if (result.files && result.files.length > 0) {
        void writeOrDownload(result.files);
      }

      const refresh = result.refresh ?? contribution.refresh ?? [];
      applyPluginRefresh(refresh, queryClient);
    },
    onError: (error) => {
      showToast(error instanceof Error ? error.message : String(error));
    },
  });
}

/**
 * 导出文件的两条路：写导出目录（首选）/ 浏览器下载（兜底）。
 *
 * 写盘成功就不再下载 —— 用户已经把目录配好了，再弹一次下载反而多一步。
 */
/**
 * hostOps 回执 `{ok, applied, errors}` 的失败原因；非 hostOps / 成功回执返回空数组。
 * 宿主执行失败仍是 HTTP 200（kind="hostOps"），不读取 errors 会让用户误以为转换/更新成功。
 */
function hostOpsErrors(result: PluginInvokeResult): string[] {
  if (result.kind !== "hostOps") return [];
  const payload = result.payload;
  if (!payload || typeof payload !== "object") return [];
  const { ok, errors } = payload as { ok?: unknown; errors?: unknown };
  if (ok !== false || !Array.isArray(errors)) return [];
  return errors.filter(
    (item): item is string => typeof item === "string" && item.trim().length > 0,
  );
}

export async function writeOrDownload(files: { filename: string; content: string }[]) {
  const named = files.map((file) => ({ name: file.filename, content: file.content }));
  try {
    const { paths } = await exportPluginFiles(named);
    const where = paths[0]?.replace(/\/[^/]+$/, "") ?? "";
    showToast(where ? `已写入 ${where}` : "已写入导出目录");
    return;
  } catch {
    // 落盘失败（没配目录 / 目录没了 / 权限）：退回下载，别让用户拿不到文件
  }
  for (const file of named) {
    const url = URL.createObjectURL(new Blob([file.content], { type: "text/markdown;charset=utf-8" }));
    const link = document.createElement("a");
    link.href = url;
    link.download = file.name;
    link.click();
    URL.revokeObjectURL(url);
  }
}
