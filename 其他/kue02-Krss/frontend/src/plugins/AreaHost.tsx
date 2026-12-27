import { useCallback, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { Alert, Button, EmptyState, Input, SearchField, Skeleton, Spinner } from "@heroui/react";
import { ArrowRight } from "lucide-react";
import { ContextMenuItem } from "@/components/ui/context-menu";
import { showToast } from "@/stores/toast-store";
import { cn } from "@/lib/utils";
import { invokePluginAction } from "./api";
import {
  ComponentTree,
  ListItemView,
  pickRowText,
  type ResolvedRowAction,
} from "./ComponentTree";
import { PluginFieldControl } from "./fields";
import { PluginIcon } from "./icons";
import { PluginModal } from "./PluginModal";
import { PluginRadixModal } from "./PluginRadixModal";
import { ActionResultView } from "./action-result";
import { fitsAreaSelection } from "./area-selection";
import {
  areaEntryKind,
  asString,
  pluginLang,
  stateRows,
  type AreaContribution,
  type ChipTone,
  type DataItem,
  type DataSource,
  type ModalContainer,
  type ModalSize,
  type RowStateSpec,
  type StateSpec,
  type TextContext,
} from "./areas";
import {
  classifyAreaResult,
  describeInvokeError,
  type AreaOutcome,
  type HostErrorState,
} from "./areaResult";
import {
  applyHostEffectSelections,
  getHostEffect,
  hostEffectMessages,
  resolvePluginMessage,
  runHostEffects,
  subscribeHostEffectChanges,
  type HostEffect,
} from "./host-effects";
import {
  openAreaView,
  useAreaHostStore,
  type AreaView,
} from "./areaHostStore";
import {
  REFRESH_QUERY_KEYS,
  writeOrDownload,
} from "./useInvokePluginAction";
import { useAreaContributions, usePluginText } from "./useAreas";
import type {
  PluginField,
  PluginInvokeResult,
  PluginSelection,
} from "./types";

/**
 * K0 · F1 统一贡献（`areas`）的宿主渲染。
 *
 * 三条规矩在这里落地：
 *   1. **零残留**：某个 area 没有贡献 ⇒ 这里什么都不渲染（连包裹元素都没有），
 *      所以挂点可以无脑挂 `<AreaEntryList area="sidebar" />`。
 *   2. **插件不传 HTML**：结果行只给 `{key, props}`，宿主按组件白名单画（见 ComponentTree）。
 *   3. **宿主画容器**：模态框（滚动锁 / 移动端贴底 / 禁止点外面关闭 / 触屏不自动聚焦）
 *      一律走 `PluginModal`，插件只给内容。
 *
 * 触发器只负责往 `areaHostStore` 压一层 —— 右键菜单一点就卸载子树，模态框不能挂在触发器里。
 */

/* ------------------------------------------------------------------ 触发器 */

export type AreaEntryVariant =
  /** 条目右键菜单里的一项 */
  | "menu"
  /** 列表行内的图标按钮 */
  | "row"
  /** 独立按钮（侧栏 / 详情页脚） */
  | "button"
  /** 设置页里的一行：标题 + 说明 + 右侧按钮 */
  | "settings"
  /** 详情页脚的一块：标题 + 说明 + 按钮 */
  | "block";

export interface AreaEntryProps {
  contribution: AreaContribution;
  /** 宿主按挂点填的上下文（条目 id / 订阅 id…） */
  selection: PluginSelection;
  variant: AreaEntryVariant;
  className?: string;
}

const EMPTY_SELECTION: PluginSelection = {};

interface AreaInvokeInput {
  action: string;
  config?: Record<string, string>;
  params?: Record<string, unknown>;
  query?: string;
  payload?: unknown;
}

interface AreaRunner {
  invoke: (input: AreaInvokeInput) => Promise<{ result: PluginInvokeResult; outcome: AreaOutcome }>;
  /**
   * 分派一次结果。`hostEffects` 分支返回执行宿主效果的 Promise：行内动作要等它跑完才收 pending
   * （否则写库还没完成按钮就恢复可点，连点会重复打外网）；其余分支同步返回 `undefined`。
   */
  present: (outcome: AreaOutcome) => void | Promise<void>;
  /** 执行一批宿主效果（结果 kind = `hostEffects`）：注册表 → 授权门 → 执行器 → toast → 写后偏好 */
  runEffects: (effects: readonly HostEffect[]) => Promise<void>;
}

/**
 * 一条贡献背后的动作调用 + 结果分派。
 *
 * 刷新 / 导出文件这些「副作用」与旧轨 `useInvokePluginAction` 同口径（同一个
 * `REFRESH_QUERY_KEYS` 白名单、同一个 `writeOrDownload`）；区别只在结果怎么画：
 * 旧轨一律 toast + `ActionResultView`，这里按 `classifyAreaResult` 分派。
 */
function useAreaRunner(contribution: AreaContribution, selection: PluginSelection): AreaRunner {
  const { t, i18n } = useTranslation();
  const queryClient = useQueryClient();
  const lang = pluginLang(i18n.language);
  const { ctx } = usePluginText(contribution.plugin);

  const invoke = useCallback(
    async (input: AreaInvokeInput) => {
      const result = await invokePluginAction(contribution.plugin, input.action, {
        surface: contribution.area,
        selection,
        config: input.config,
        params: input.params,
        query: input.query,
        payload: input.payload,
        lang,
      });

      // 副作用（与结果怎么画无关）：文件落盘 / 失效缓存
      if (result.files && result.files.length > 0) void writeOrDownload(result.files);
      const refresh = result.refresh ?? contribution.refresh ?? [];
      for (const name of refresh) {
        const queryKey = REFRESH_QUERY_KEYS[name];
        if (queryKey) void queryClient.invalidateQueries({ queryKey });
      }

      return { result, outcome: classifyAreaResult(result) };
    },
    [contribution.area, contribution.plugin, contribution.refresh, lang, queryClient, selection],
  );

  const runEffects = useCallback(
    async (effects: readonly HostEffect[]) => {
      const outcomes = await runHostEffects(effects, { pluginId: contribution.plugin });
      for (const outcome of outcomes) {
        if (outcome.type === "applied") {
          applyHostEffectSelections(outcome.result.selections ?? []);
          for (const message of hostEffectMessages(outcome.result)) {
            showToast(resolvePluginMessage(ctx, message));
          }
          continue;
        }
        if (outcome.type === "unknown") {
          openAreaView({
            kind: "notice",
            tone: "danger",
            title: t("plugin_area.effect.unknown", { effect: outcome.effect }),
          });
          continue;
        }
        if (outcome.type === "forbidden") {
          openAreaView({
            kind: "notice",
            tone: "danger",
            title: t("plugin_area.effect.forbidden", { effect: outcome.effect }),
          });
          continue;
        }
        openAreaView({
          kind: "notice",
          tone: "danger",
          title: t("plugin_area.effect.failed", { effect: outcome.effect }),
          description: outcome.error instanceof Error ? outcome.error.message : undefined,
        });
      }
    },
    [contribution.plugin, ctx, t],
  );

  const present = useCallback(
    (outcome: AreaOutcome) => {
      switch (outcome.type) {
        case "none":
          return;
        case "toast":
          showToast(outcome.message);
          return;
        case "modal":
          openAreaView({ kind: "modal", plugin: contribution.plugin, spec: outcome.spec });
          return;
        case "render":
          openAreaView({ kind: "result", plugin: contribution.plugin, response: outcome.response });
          return;
        case "data":
          openAreaView({ kind: "data", plugin: contribution.plugin, payload: outcome.payload });
          return;
        case "hostEffects":
          return runEffects(outcome.effects);
        case "unknown":
          openAreaView({
            kind: "notice",
            tone: "danger",
            title: t("plugin_area.unknown_kind", { kind: outcome.kind }),
          });
          return;
        case "invalid":
          openAreaView({
            kind: "notice",
            tone: "danger",
            title: t("plugin_area.invalid_payload", { kind: outcome.kind }),
          });
          return;
      }
    },
    [contribution.plugin, runEffects, t],
  );

  return { invoke, present, runEffects };
}

/** 一次失败的调用：把错误态压成一层宿主提示（403 / 422 / 502 各说各的）。 */
function reportInvokeError(error: unknown, t: (key: string) => string) {
  const state = describeInvokeError(error, t);
  openAreaView({
    kind: "notice",
    tone: "danger",
    title: state.title,
    description: state.description,
  });
}

/**
 * 失败态标题里的 `{{message}}` 换成原因。
 *
 * 两条失败分支（`keepResultsOnError` 的单行红条 / 整页失败态）共用同一口径，
 * 免得插件写了 `{{message}}` 却只在其中一条分支里生效。
 */
function interpolateMessage(title: string, reason: string): string {
  return title.includes("{{message}}") ? title.replaceAll("{{message}}", reason) : title;
}

/**
 * 一条贡献的入口。入口类型三选一（`areaEntryKind`）：
 *   - `query` / `modal`：点开宿主模态框；
 *   - `action`：带 `fields` 先画表单、带 `confirm` 先确认、否则直接调。
 */
export function AreaEntry({ contribution, selection, variant, className }: AreaEntryProps) {
  const { t } = useTranslation();
  const { text } = usePluginText(contribution.plugin);
  const { invoke, present } = useAreaRunner(contribution, selection);
  const [busy, setBusy] = useState(false);

  const kind = areaEntryKind(contribution);
  const title = text(contribution.title);
  const description = text(contribution.description);

  const runAction = useCallback(
    async (config?: Record<string, string>) => {
      const action = contribution.action;
      if (!action) return;
      setBusy(true);
      try {
        const { outcome } = await invoke({ action, config });
        void present(outcome);
      } catch (error) {
        reportInvokeError(error, t);
      } finally {
        setBusy(false);
      }
    },
    [contribution.action, invoke, present, t],
  );

  const open = useCallback(() => {
    if (kind === "query") {
      openAreaView({ kind: "query", plugin: contribution.plugin, contribution, selection });
      return;
    }
    if (kind === "modal" && contribution.modal) {
      openAreaView({ kind: "modal", plugin: contribution.plugin, spec: contribution.modal });
      return;
    }
    if (kind !== "action") return;
    if (contribution.fields && contribution.fields.length > 0) {
      openAreaView({ kind: "form", plugin: contribution.plugin, contribution, selection });
      return;
    }
    const confirm = text(contribution.confirm);
    if (confirm) {
      openAreaView({ kind: "confirm", message: confirm, onConfirm: () => void runAction() });
      return;
    }
    void runAction();
  }, [contribution, kind, runAction, selection, text]);

  // 入口不合法 / 选区不满足：宿主零残留
  if (!kind || contribution.visible === false) return null;
  if (!fitsAreaSelection(contribution, selection)) return null;

  const label = kind === "action" ? t("plugin_area.run") : t("plugin_area.open");
  const icon = <PluginIcon name={contribution.icon} className="size-4 shrink-0 text-muted-foreground" />;

  // 贡献自报「整行入口」（`variant: "entry"`）：虚线整行按钮 = 图标块 + 两行文案 + 右箭头
  if (contribution.variant === "entry" && variant !== "menu" && variant !== "row") {
    return (
      <Button
        variant="outline"
        onPress={open}
        isDisabled={busy}
        isPending={busy}
        className={cn(
          "h-auto w-full justify-start gap-3 rounded-xl border-dashed border-border/70 px-3 py-2.5 text-left",
          className,
        )}
        data-slot="plugin-area-entry"
      >
        <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
          <PluginIcon name={contribution.icon} className="size-5" strokeWidth={1.75} />
        </span>
        <span className="flex min-w-0 flex-1 flex-col">
          <span className="text-sm font-medium text-foreground">{title}</span>
          {description && (
            <span className="truncate text-xs text-muted-foreground">{description}</span>
          )}
        </span>
        <ArrowRight className="size-4 shrink-0 text-muted-foreground" />
      </Button>
    );
  }

  if (variant === "menu") {
    return (
      <ContextMenuItem onSelect={open} disabled={busy} className={className}>
        {icon}
        {title}
      </ContextMenuItem>
    );
  }

  if (variant === "row") {
    return (
      <Button
        size="sm"
        variant="ghost"
        isIconOnly
        aria-label={title}
        onPress={open}
        isDisabled={busy}
        isPending={busy}
        className={className}
        data-slot="plugin-area-row-action"
      >
        {icon}
      </Button>
    );
  }

  if (variant === "button") {
    return (
      <Button
        size="sm"
        variant="ghost"
        onPress={open}
        isDisabled={busy}
        isPending={busy}
        className={className}
        data-slot="plugin-area-button"
      >
        {icon}
        {title}
      </Button>
    );
  }

  if (variant === "block") {
    return (
      <div className={cn("space-y-1.5", className)} data-slot="plugin-area-block">
        <div className="flex items-center gap-2">
          {icon}
          <p className="text-sm font-medium text-foreground">{title}</p>
        </div>
        {description && <p className="text-xs text-muted-foreground">{description}</p>}
        <Button size="sm" variant="secondary" onPress={open} isDisabled={busy} isPending={busy}>
          {label}
        </Button>
      </div>
    );
  }

  // settings：一行 = 标题 + 说明 + 右侧按钮（与设置页其它行同构）
  return (
    <div
      className={cn("flex items-start justify-between gap-3", className)}
      data-slot="plugin-area-settings"
    >
      <div className="min-w-0">
        <div className="flex items-center gap-2">
          {icon}
          <p className="text-sm font-medium text-foreground">{title}</p>
        </div>
        {description && <p className="mt-0.5 text-xs text-muted-foreground">{description}</p>}
      </div>
      <Button
        size="sm"
        variant="ghost"
        onPress={open}
        isDisabled={busy}
        isPending={busy}
        className="shrink-0"
      >
        {label}
      </Button>
    </div>
  );
}

export interface AreaEntryListProps {
  area: AreaContribution["area"];
  contributions: AreaContribution[];
  selection?: PluginSelection;
  variant: AreaEntryVariant;
  className?: string;
  /** 列表容器（行内动作 / 菜单项通常不需要容器） */
  wrapperClassName?: string;
}

/** 一个挂点上的全部贡献；没有贡献就什么都不渲染（零残留）。 */
export function AreaEntryList({
  area,
  contributions,
  selection = EMPTY_SELECTION,
  variant,
  className,
  wrapperClassName,
}: AreaEntryListProps) {
  const visible = useMemo(
    () => contributions.filter((item) => item.area === area && areaEntryKind(item) !== null),
    [area, contributions],
  );
  if (visible.length === 0) return null;

  const entries = visible.map((contribution) => (
    <AreaEntry
      key={contribution.id}
      contribution={contribution}
      selection={selection}
      variant={variant}
      className={className}
    />
  ));

  if (!wrapperClassName) return <>{entries}</>;
  return (
    <div className={wrapperClassName} data-slot="plugin-area-list" data-area={area}>
      {entries}
    </div>
  );
}

export type AreaMountProps = Omit<AreaEntryListProps, "contributions">;

/**
 * 挂点用的最简写法：宿主页面只说「这个 area 挂在哪」，数据自己去取。
 * 没有贡献时返回 null（零残留），所以宿主页面可以无脑插。
 */
export function AreaMount(props: AreaMountProps) {
  const contributions = useAreaContributions(props.area);
  return <AreaEntryList {...props} contributions={contributions} />;
}

/* ------------------------------------------------------------------ 数据源面板 */

type QueryStatus = "idle" | "loading" | "ready" | "empty" | "error";

const BADGE_TONES: readonly ChipTone[] = ["neutral", "info", "success", "warning", "danger"];

/* ------------------------------------------------------------------ 数据源面板快照 */

/**
 * 宿主只画栈顶那一层：数据源面板上面压了别的层（详情 / 确认框）时它会卸载，
 * 关掉上面那层又重新挂载 —— 打开即查的 `autoRanRef` 跟着重置，于是**多打一次探测请求**。
 * 这里只在「这一层还在栈里、只是被盖住」时把面板状态留一份，回来时原样接上；
 * 这一层真被关掉（不在栈里了）就把快照丢掉，不做跨会话缓存。
 */
interface QuerySnapshot {
  input: string;
  status: QueryStatus;
  items: DataItem[];
  total: number;
  error: HostErrorState | null;
  searched: boolean;
  queried: string;
}

const querySnapshots = new Map<string, QuerySnapshot>();

function querySnapshotKey(contribution: AreaContribution, selection: unknown): string {
  return `${contribution.id}\u0000${JSON.stringify(selection ?? null)}`;
}

function isAreaViewOpen(view: AreaView): boolean {
  return useAreaHostStore.getState().stack.includes(view);
}

function badgeTone(value: unknown): ChipTone | undefined {
  const raw = asString(value);
  return raw && (BADGE_TONES as readonly string[]).includes(raw) ? (raw as ChipTone) : undefined;
}

/** 行态：这一行交给哪个宿主效果判「是否已完成」（执行器没注册就当没完成）。 */
function isRowApplied(rowState: RowStateSpec, item: DataItem): boolean {
  const executor = getHostEffect(rowState.effect);
  if (!executor) return false;
  return executor.isApplied(item.props?.[rowState.keyProp]);
}

function StateBlock({
  fallbackTitle,
  fallbackDescription,
  icon,
  slot,
  children,
}: {
  fallbackTitle: string;
  fallbackDescription?: string;
  icon?: string;
  slot: string;
  children?: ReactNode;
}) {
  return (
    <div className="flex flex-col items-center gap-1 py-6 text-center" data-slot={slot}>
      {icon && <PluginIcon name={icon} className="size-6 text-muted-foreground" />}
      <p className="text-sm font-medium text-foreground">{fallbackTitle}</p>
      {fallbackDescription && <p className="text-xs text-muted-foreground">{fallbackDescription}</p>}
      {children}
    </div>
  );
}

/** 一行结果：`item.props` 与默认 props 合并（行覆盖默认），按 `item.component` 画。 */
function AreaRow({
  component,
  props,
  ctx,
  actions,
  onAction,
}: {
  component: string;
  props: Record<string, unknown>;
  ctx: TextContext;
  actions?: ResolvedRowAction[];
  onAction?: (action: ResolvedRowAction) => void;
}) {
  if (component === "list-item") {
    return (
      <ListItemView
        title={pickRowText(props, "title", ctx)}
        subtitle={pickRowText(props, "subtitle", ctx) || undefined}
        description={pickRowText(props, "description", ctx) || undefined}
        avatar={asString(props.avatar)}
        avatarText={props.avatarText === true}
        badge={pickRowText(props, "badge", ctx) || undefined}
        badgeTone={badgeTone(props.badgeTone)}
        badgeVariant={props.badgeVariant === "default" ? "default" : undefined}
        variant={props.variant === "card" ? "card" : undefined}
        actions={actions}
        onAction={onAction}
      />
    );
  }
  // 其它白名单组件（chip / alert / image…）也照画，不限定 list-item
  return <ComponentTree nodes={[{ type: component, props }]} ctx={ctx} />;
}

export interface AreaQueryPanelProps {
  contribution: AreaContribution;
  selection: PluginSelection;
}

/** 贡献带 `query` 时的宿主数据源面板（输入框 → 动作 → 三态 → 结果行）。 */
export function AreaQueryPanel({ contribution, selection }: AreaQueryPanelProps) {
  const source = contribution.query;
  if (!source) return null;
  return <AreaQueryPanelBody contribution={contribution} selection={selection} source={source} />;
}

function AreaQueryPanelBody({
  contribution,
  selection,
  source,
  layout = "stack",
  view,
}: AreaQueryPanelProps & {
  source: DataSource;
  layout?: "stack" | "modal";
  /** 这一层在栈里的那一份（只有关掉上面那层还要回来时才给） */
  view?: AreaView;
}) {
  const { t } = useTranslation();
  const { ctx, text } = usePluginText(contribution.plugin);
  const { invoke, present } = useAreaRunner(contribution, selection);

  const snapshotKey = view ? querySnapshotKey(contribution, selection) : null;
  // 只在挂载时取一次：取走即删，免得下一轮挂载拿到上一轮的旧结果
  const [restored] = useState<QuerySnapshot | null>(() => {
    if (!snapshotKey) return null;
    const snapshot = querySnapshots.get(snapshotKey) ?? null;
    querySnapshots.delete(snapshotKey);
    return snapshot;
  });

  const [input, setInput] = useState(() => restored?.input ?? "");
  const [status, setStatus] = useState<QueryStatus>(() => restored?.status ?? "idle");
  const [items, setItems] = useState<DataItem[]>(() => restored?.items ?? []);
  const [total, setTotal] = useState(() => restored?.total ?? 0);
  const [error, setError] = useState<HostErrorState | null>(() => restored?.error ?? null);
  const [rowError, setRowError] = useState<HostErrorState | null>(null);
  const [pendingRow, setPendingRow] = useState<string | null>(null);
  const [typed, setTyped] = useState(false);
  /** 至少成功查过一轮（失败不算）：keep 模式下据此决定画不画空态 */
  const [searched, setSearched] = useState(() => restored?.searched ?? false);

  const itemsRef = useRef<DataItem[]>(restored?.items ?? []);
  const queriedRef = useRef(restored?.queried ?? "");
  // 接过快照 = 这一轮已经查过了，别再自动探一次
  const autoRanRef = useRef(restored !== null);

  const latestRef = useRef<QuerySnapshot>({
    input,
    status,
    items,
    total,
    error,
    searched,
    queried: queriedRef.current,
  });
  latestRef.current = { input, status, items, total, error, searched, queried: queriedRef.current };

  useEffect(() => {
    if (!snapshotKey || !view) return;
    return () => {
      if (isAreaViewOpen(view)) querySnapshots.set(snapshotKey, latestRef.current);
      else querySnapshots.delete(snapshotKey);
    };
  }, [snapshotKey, view]);

  const debounceMs = source.debounceMs ?? 0;
  const placeholder = text(source.placeholder) || t("plugin_area.query.placeholder");
  const states = source.states;

  const runQuery = useCallback(
    async (query: string) => {
      queriedRef.current = query;
      setStatus("loading");
      setError(null);
      setRowError(null);
      try {
        const { outcome } = await invoke({ action: source.action, params: source.params, query });
        if (outcome.type === "data") {
          setItems(outcome.payload.items);
          itemsRef.current = outcome.payload.items;
          setTotal(outcome.payload.total);
          setSearched(true);
          setStatus(outcome.payload.items.length > 0 ? "ready" : "empty");
          return;
        }
        if (outcome.type === "none") {
          setItems([]);
          itemsRef.current = [];
          setTotal(0);
          setSearched(true);
          setStatus("empty");
          return;
        }
        // 插件没按数据源该有的样子回答：照常分派（toast / 模态框 / 错误态），列表保持原样
        void present(outcome);
        setStatus(itemsRef.current.length > 0 ? "ready" : "empty");
      } catch (caught) {
        setStatus("error");
        setError(describeInvokeError(caught, t));
      }
    },
    [invoke, present, source.action, source.params, t],
  );

  // 打开即查（缺省 true）
  useEffect(() => {
    if (autoRanRef.current || source.auto === false) return;
    autoRanRef.current = true;
    void runQuery("");
  }, [runQuery, source.auto]);

  // 输入即查（debounceMs > 0）：用户开始输入后才防抖
  useEffect(() => {
    if (debounceMs <= 0 || !typed) return;
    const timer = window.setTimeout(() => void runQuery(input), debounceMs);
    return () => window.clearTimeout(timer);
  }, [debounceMs, input, runQuery, typed]);

  // 宿主效果状态变了（执行器写过 / 宿主库被别处改动）就重算「已完成」行态
  const [libraryVersion, setLibraryVersion] = useState(0);
  useEffect(() => subscribeHostEffectChanges(() => setLibraryVersion((value) => value + 1)), []);

  /** 已经「生效」的行 key（`rowState` 指向的宿主效果 `isApplied`）；没声明 `rowState` 就是 null。 */
  const appliedKeys = useMemo(() => {
    void libraryVersion; // 宿主库变了就重算
    const rowState = source.rowState;
    if (!rowState) return null;
    return new Set(items.filter((item) => isRowApplied(rowState, item)).map((item) => item.key));
  }, [items, libraryVersion, source.rowState]);

  /** 这一行的行内动作（含进行中 / 已完成两态）；「已完成」由宿主自己的状态推导（`rowState`）。 */
  const rowActionsFor = useCallback(
    (item: DataItem): ResolvedRowAction[] => {
      const applied = appliedKeys?.has(item.key) ?? false;
      return (source.actions ?? []).map((action) => {
        const base: ResolvedRowAction = {
          id: action.id,
          label: text(action.label),
          icon: action.icon,
          style: action.style ?? "default",
          confirm: action.confirm ? text(action.confirm) : undefined,
        };
        if (pendingRow === `${item.key}\u0000${action.id}`) {
          const pending = action.states?.pending;
          return {
            ...base,
            label: (pending && text(pending.label)) || base.label,
            icon: pending?.icon ?? base.icon,
            pending: true,
            disabled: true,
          };
        }
        if (applied && action.states?.done) {
          const done = action.states.done;
          return {
            ...base,
            label: text(done.label) || base.label,
            icon: done.icon ?? base.icon,
            disabled: done.disabled === true,
          };
        }
        return { ...base, disabled: pendingRow !== null };
      });
    },
    [appliedKeys, pendingRow, source.actions, text],
  );

  const runRowAction = useCallback(
    async (action: ResolvedRowAction, item: DataItem) => {
      setPendingRow(`${item.key}\u0000${action.id}`);
      setRowError(null);
      try {
        const { outcome } = await invoke({
          action: action.id,
          params: source.params,
          query: input,
          payload: item.props ? { key: item.key, props: item.props } : { key: item.key },
        });
        if (outcome.type === "data") {
          // 动作带回了新数据：刷新当前列表
          await runQuery(queriedRef.current);
          return;
        }
        if (outcome.type === "none") return;
        // 宿主效果要等执行完：写库没完成前这一行保持 pending，避免连点重复下载
        await present(outcome);
      } catch (caught) {
        setRowError(describeInvokeError(caught, t));
      } finally {
        setPendingRow(null);
      }
    },
    [input, invoke, present, runQuery, source.params, t],
  );

  const onRowAction = useCallback(
    (item: DataItem, action: ResolvedRowAction) => {
      if (action.confirm) {
        openAreaView({
          kind: "confirm",
          message: action.confirm,
          onConfirm: () => void runRowAction(action, item),
        });
        return;
      }
      void runRowAction(action, item);
    },
    [runRowAction],
  );

  const rows = useMemo(
    () =>
      items.map((item) => ({
        key: item.key,
        props: { ...(source.item.props ?? {}), ...(item.props ?? {}) },
      })),
    [items, source.item.props],
  );

  const stateTitle = (spec: StateSpec | undefined, fallbackKey: string) =>
    text(spec?.title) || t(fallbackKey);
  const stateDescription = (spec: StateSpec | undefined, fallbackKey: string) =>
    text(spec?.description) || t(fallbackKey);

  const keepResults = source.keepResultsOnError === true;
  const cardRows = source.item.props?.variant === "card";

  const idleTitle = stateTitle(states?.idle, "plugin_area.state.idle.title");
  const idleDescription = stateDescription(states?.idle, "plugin_area.state.idle.description");
  const idleOwnDescription = text(states?.idle?.description);
  const loadingTitle = stateTitle(states?.loading, "plugin_area.state.loading.title");
  const emptyTitle = stateTitle(states?.empty, "plugin_area.state.empty.title");
  const emptyDescription = stateDescription(states?.empty, "plugin_area.state.empty.description");
  const emptyOwnDescription = text(states?.empty?.description);

  // 失败时的单行红条文案：403 固定说「没授权」；其余用插件自己的文案，`{{message}}` 换成原因
  const errorLine = useMemo(() => {
    if (!error) return "";
    if (error.status === 403) return t("plugin_area.error.forbidden");
    const title = text(states?.error?.title);
    const reason = error.description ?? "";
    if (!title) return reason ? `${error.title} · ${reason}` : error.title;
    return interpolateMessage(title, reason);
  }, [error, states?.error?.title, t, text]);

  const searchRow = source.search ? (
    <div className="flex items-center gap-2">
      <Input
        aria-label={placeholder}
        placeholder={placeholder}
        value={input}
        onChange={(event) => {
          setInput(event.target.value);
          setTyped(true);
        }}
        onKeyDown={(event) => {
          if (event.key === "Enter" && source.search?.submitOnEnter === true) {
            event.preventDefault();
            void runQuery(input.trim());
          }
        }}
        enterKeyHint="search"
        inputMode="search"
        className="flex-1"
      />
      <Button
        variant="primary"
        isDisabled={status === "loading"}
        onPress={() => void runQuery(input.trim())}
        className="shrink-0"
      >
        {status === "loading" ? (
          <Spinner size="sm" />
        ) : (
          <PluginIcon name="search" className="size-4" />
        )}
        {text(source.search.button) || t("plugin_area.query.search")}
      </Button>
    </div>
  ) : (
    <div className="flex items-center gap-2">
        <SearchField
          value={input}
          onChange={(value) => {
            setInput(value);
            setTyped(true);
          }}
          onSubmit={(value) => void runQuery(value)}
          className="min-w-0 flex-1"
          aria-label={placeholder}
        >
          <SearchField.Group>
            <SearchField.SearchIcon />
            <SearchField.Input placeholder={placeholder} />
            <SearchField.ClearButton />
          </SearchField.Group>
        </SearchField>
        {debounceMs <= 0 && (
          <Button
            size="sm"
            variant="secondary"
            onPress={() => void runQuery(input)}
            isDisabled={status === "loading"}
            isPending={status === "loading"}
          >
            {t("plugin_area.query.search")}
          </Button>
        )}
    </div>
  );

  const idleBlock =
    states?.idle?.variant === "dashed" ? (
      <div
        className="flex flex-col items-center justify-center gap-2 rounded-xl border border-dashed border-border/70 py-10 text-center"
        data-slot="plugin-area-idle"
      >
        {states.idle.icon && (
          <PluginIcon name={states.idle.icon} className="size-6 text-muted-foreground/60" />
        )}
        <p className="text-xs text-muted-foreground">{idleTitle}</p>
        {idleOwnDescription && <p className="text-xs text-muted-foreground">{idleOwnDescription}</p>}
      </div>
    ) : (
      <StateBlock
        slot="plugin-area-idle"
        icon={states?.idle?.icon}
        fallbackTitle={idleTitle}
        fallbackDescription={idleDescription}
      />
    );

  const loadingBlock =
    states?.loading?.shape === "row-card" ? (
      <div data-slot="plugin-area-loading" role="status" aria-live="polite">
        <div className="space-y-2">
          {Array.from({ length: stateRows(states?.loading) }, (_, index) => (
            <div key={index} className="flex items-center gap-3 rounded-xl border border-border/60 p-3">
              <Skeleton className="size-9 rounded-lg" />
              <div className="flex-1 space-y-1.5">
                <Skeleton className="h-3.5 w-1/3 rounded" />
                <Skeleton className="h-3 w-2/3 rounded" />
              </div>
              <Skeleton className="h-8 w-16 rounded-lg" />
            </div>
          ))}
        </div>
      </div>
    ) : (
      <div data-slot="plugin-area-loading" role="status" aria-live="polite">
        <span className="sr-only">{loadingTitle}</span>
        <div className="space-y-2">
          {Array.from({ length: stateRows(states?.loading) }, (_, index) => (
            <Skeleton key={index} className="h-10 w-full rounded-lg" />
          ))}
        </div>
      </div>
    );

  const emptyBlock =
    states?.empty?.variant === "inline" ? (
      <div className="flex flex-col items-center gap-2 py-10 text-center" data-slot="plugin-area-empty">
        {states.empty.icon && (
          <PluginIcon name={states.empty.icon} className="size-6 text-muted-foreground/60" />
        )}
        <p className="text-xs text-muted-foreground">{emptyTitle}</p>
        {emptyOwnDescription && <p className="text-xs text-muted-foreground">{emptyOwnDescription}</p>}
      </div>
    ) : (
      <EmptyState data-slot="plugin-area-empty">
        <StateBlock
          slot="plugin-area-empty-state"
          icon={states?.empty?.icon}
          fallbackTitle={emptyTitle}
          fallbackDescription={emptyDescription}
        />
      </EmptyState>
    );

  const errorBlock = !error ? null : keepResults ? (
    <div
      role="alert"
      className="rounded-xl border border-danger/40 bg-danger/10 px-3 py-2 text-xs leading-relaxed text-danger"
      data-slot="plugin-area-error"
    >
      {errorLine}
    </div>
  ) : (
    <Alert status="danger" data-slot="plugin-area-error">
      <Alert.Indicator />
      <Alert.Content>
        <Alert.Title>
          {interpolateMessage(
            stateTitle(states?.error, "plugin_area.state.error.title"),
            error.description ?? "",
          )}
        </Alert.Title>
        <Alert.Description>
          {text(states?.error?.description) || error.title}
          {error.description ? ` · ${error.description}` : ""}
        </Alert.Description>
      </Alert.Content>
    </Alert>
  );

  const totalNote =
    total > rows.length ? (
      <p className="text-xs text-muted-foreground">
        {t("plugin_area.query.total", { shown: rows.length, total })}
      </p>
    ) : null;

  const rowNodes = rows.map((row) => {
    const item = items.find((candidate) => candidate.key === row.key);
    return (
      <AreaRow
        key={row.key}
        component={source.item.component}
        props={row.props}
        ctx={ctx}
        actions={item ? rowActionsFor(item) : undefined}
        onAction={(action) => {
          if (item) onRowAction(item, action);
        }}
      />
    );
  });

  // 卡片行 = 结果容器的直接子元素（靠容器 space-y-2 拉开），不套 ul/li、不画分隔线
  const rowsBlock = cardRows ? (
    <>
      {rowNodes}
      {totalNote}
    </>
  ) : (
    <div className="space-y-2">
      <ul className="divide-y divide-border/50" data-slot="plugin-area-list-rows">
        {rowNodes.map((node) => (
          <li key={node.key}>{node}</li>
        ))}
      </ul>
      {totalNote}
    </div>
  );

  const rowErrorBlock = rowError ? (
    <Alert status="danger" data-slot="plugin-area-row-error">
      <Alert.Indicator />
      <Alert.Content>
        <Alert.Title>{rowError.title}</Alert.Title>
        {rowError.description && <Alert.Description>{rowError.description}</Alert.Description>}
      </Alert.Content>
    </Alert>
  ) : null;

  // K0 口径：三态互斥，失败时列表不画
  const stackBody = (
    <>
      {status === "idle" && idleBlock}
      {status === "loading" && loadingBlock}
      {status === "empty" && emptyBlock}
      {status === "error" && errorBlock}
      {status === "ready" && rowsBlock}
    </>
  );

  // keepResultsOnError：失败保留上一轮结果，红条压在旧结果上方
  const keepBody = (
    <>
      {errorBlock}
      {status === "loading" && items.length === 0 && loadingBlock}
      {status !== "loading" && !searched && items.length === 0 && idleBlock}
      {items.length > 0 && rowsBlock}
      {searched && items.length === 0 && status !== "loading" && emptyBlock}
    </>
  );

  const body = keepResults ? keepBody : stackBody;

  if (layout === "modal") {
    return (
      <>
        <div className="shrink-0 px-5 pb-3 pt-4">{searchRow}</div>
        <div
          className="min-h-0 flex-1 space-y-2 overflow-y-auto px-5 py-3"
          data-slot="plugin-query-results"
        >
          {body}
          {rowErrorBlock}
        </div>
      </>
    );
  }

  return (
    <div className="space-y-3" data-slot="plugin-area-query">
      {searchRow}
      {body}
      {rowErrorBlock}
    </div>
  );
}

/* ------------------------------------------------------------------ 顶层弹层 */

type ModalView = Extract<AreaView, { kind: "modal" }>;
type QueryView = Extract<AreaView, { kind: "query" }>;
type ResultView = Extract<AreaView, { kind: "result" }>;
type DataView = Extract<AreaView, { kind: "data" }>;
type NoticeView = Extract<AreaView, { kind: "notice" }>;
type ConfirmView = Extract<AreaView, { kind: "confirm" }>;
type FormView = Extract<AreaView, { kind: "form" }>;

/** 模态框容器：插件只给内容，容器规则全在 `PluginModal` 里。 */
function AreaModalShell({
  title,
  description,
  icon,
  size,
  container = "heroui",
  testId,
  children,
  footer,
}: {
  title: string;
  description?: string;
  icon?: string;
  size?: ModalSize;
  container?: ModalContainer;
  testId: string;
  children: ReactNode;
  footer?: ReactNode;
}) {
  const close = useAreaHostStore((state) => state.pop);
  if (container === "radix") {
    return (
      <PluginRadixModal
        isOpen
        onClose={close}
        title={title}
        description={description}
        icon={icon}
        size={size}
        footer={footer}
        data-testid={testId}
      >
        {children}
      </PluginRadixModal>
    );
  }
  return (
    <PluginModal
      isOpen
      onClose={close}
      title={title}
      icon={icon}
      size={size}
      footer={footer}
      data-testid={testId}
    >
      {children}
    </PluginModal>
  );
}

function AreaModalView({ view }: { view: ModalView }) {
  const { ctx, text } = usePluginText(view.plugin);
  const [values, setValues] = useState<Record<string, string>>({});
  const description = text(view.spec.description);
  const container = view.spec.container ?? "heroui";
  const onFieldChange = useCallback((key: string, value: string) => {
    setValues((previous) => ({ ...previous, [key]: value }));
  }, []);
  return (
    <AreaModalShell
      title={text(view.spec.title)}
      description={description}
      icon={view.spec.icon}
      size={view.spec.size}
      container={container}
      testId="plugin-area-modal"
      footer={
        view.spec.footer && view.spec.footer.length > 0 ? (
          <ComponentTree nodes={view.spec.footer} ctx={ctx} values={values} onFieldChange={onFieldChange} />
        ) : undefined
      }
    >
      {container === "radix" ? null : description && <p className="text-xs text-muted-foreground">{description}</p>}
      <ComponentTree nodes={view.spec.body} ctx={ctx} values={values} onFieldChange={onFieldChange} />
    </AreaModalShell>
  );
}

/** 数据源面板页脚：备注（窄屏不画）+ 关闭按钮。 */
function AreaQueryFooter({ plugin, source }: { plugin: string; source: DataSource }) {
  const { t } = useTranslation();
  const { text } = usePluginText(plugin);
  const close = useAreaHostStore((state) => state.pop);
  const footer = source.footer;
  if (!footer) return null;
  const note = text(footer.note);
  return (
    <>
      {note && <span className="hidden text-[11px] text-muted-foreground sm:block">{note}</span>}
      <Button variant="ghost" onPress={close}>
        {text(footer.close) || t("plugin_area.close")}
      </Button>
    </>
  );
}

function AreaQueryView({ view }: { view: QueryView }) {
  const { text } = usePluginText(view.plugin);
  const source = view.contribution.query;
  if (!source) return null;
  const modal = view.contribution.modal;
  const container = modal?.container ?? source.container ?? "heroui";
  return (
    <AreaModalShell
      title={text(modal?.title) || text(view.contribution.title)}
      description={text(modal?.description) || undefined}
      icon={modal?.icon ?? view.contribution.icon}
      size={modal?.size}
      container={container}
      testId="plugin-area-query-modal"
      footer={source.footer ? <AreaQueryFooter plugin={view.plugin} source={source} /> : undefined}
    >
      <AreaQueryPanelBody
        contribution={view.contribution}
        selection={view.selection}
        source={source}
        layout="modal"
        view={view}
      />
    </AreaModalShell>
  );
}

function AreaResultHost({ view }: { view: ResultView }) {
  const { t } = useTranslation();
  return (
    <AreaModalShell title={t("plugin_area.result.title")} testId="plugin-area-result">
      <ActionResultView plugin={view.plugin} response={view.response} />
    </AreaModalShell>
  );
}

function AreaDataView({ view }: { view: DataView }) {
  const { t } = useTranslation();
  const { ctx } = usePluginText(view.plugin);
  const items = view.payload.items;
  return (
    <AreaModalShell title={t("plugin_area.data.title")} testId="plugin-area-data">
      <ul className="divide-y divide-border/50" data-slot="plugin-area-data-list">
        {items.map((item) => (
          <li key={item.key}>
            <AreaRow component="list-item" props={item.props ?? {}} ctx={ctx} />
          </li>
        ))}
      </ul>
      {view.payload.total > items.length && (
        <p className="mt-2 text-xs text-muted-foreground">
          {t("plugin_area.query.total", { shown: items.length, total: view.payload.total })}
        </p>
      )}
    </AreaModalShell>
  );
}

function AreaNoticeView({ view }: { view: NoticeView }) {
  const { t } = useTranslation();
  const close = useAreaHostStore((state) => state.pop);
  return (
    <AreaModalShell
      title={view.title}
      testId="plugin-area-notice"
      footer={
        <Button size="sm" variant="secondary" onPress={close}>
          {t("plugin_area.close")}
        </Button>
      }
    >
      {view.description ? (
        <Alert status={view.tone === "danger" ? "danger" : "default"} data-slot="plugin-area-notice-body">
          <Alert.Indicator />
          <Alert.Content>
            <Alert.Description>{view.description}</Alert.Description>
          </Alert.Content>
        </Alert>
      ) : null}
    </AreaModalShell>
  );
}

function AreaConfirmView({ view }: { view: ConfirmView }) {
  const { t } = useTranslation();
  const close = useAreaHostStore((state) => state.pop);
  return (
    <AreaModalShell
      title={t("plugin_area.confirm.title")}
      testId="plugin-area-confirm"
      footer={
        <>
          <Button size="sm" variant="ghost" onPress={close}>
            {t("plugin_area.confirm.cancel")}
          </Button>
          <Button
            size="sm"
            variant="primary"
            onPress={() => {
              close();
              view.onConfirm();
            }}
          >
            {t("plugin_area.confirm.ok")}
          </Button>
        </>
      }
    >
      <p className="text-sm text-foreground">{view.message}</p>
    </AreaModalShell>
  );
}

/** 贡献带 `fields`：先收参数，再调动作（`config` 原样透传）。 */
function AreaFormView({ view }: { view: FormView }) {
  const { t } = useTranslation();
  const { text } = usePluginText(view.plugin);
  const { invoke, present } = useAreaRunner(view.contribution, view.selection);
  const close = useAreaHostStore((state) => state.pop);
  const [values, setValues] = useState<Record<string, string>>({});
  const [invalid, setInvalid] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);

  const fields = useMemo<PluginField[]>(
    () =>
      (view.contribution.fields ?? []).map((field) => ({
        ...field,
        label: text(field.label),
        placeholder: field.placeholder ? text(field.placeholder) : undefined,
        help: field.help ? text(field.help) : undefined,
        options: field.options?.map((option) => ({ ...option, label: text(option.label) })),
      })),
    [text, view.contribution.fields],
  );

  const submit = useCallback(async () => {
    const action = view.contribution.action;
    if (!action) return;
    const missing = fields
      .filter((field) => field.required && !(values[field.key] ?? "").trim())
      .map((field) => field.key);
    if (missing.length > 0) {
      setInvalid(missing);
      return;
    }
    setBusy(true);
    try {
      const { outcome } = await invoke({ action, config: values });
      close();
      void present(outcome);
    } catch (error) {
      close();
      reportInvokeError(error, t);
    } finally {
      setBusy(false);
    }
  }, [close, fields, invoke, present, t, values, view.contribution.action]);

  return (
    <AreaModalShell
      title={text(view.contribution.title)}
      icon={view.contribution.icon}
      testId="plugin-area-form"
      footer={
        <>
          <Button size="sm" variant="ghost" onPress={close}>
            {t("plugin_area.confirm.cancel")}
          </Button>
          <Button
            size="sm"
            variant="primary"
            onPress={() => void submit()}
            isDisabled={busy}
            isPending={busy}
          >
            {t("plugin_area.form.submit")}
          </Button>
        </>
      }
    >
      <div className="space-y-3">
        {fields.map((field) => (
          <PluginFieldControl
            key={field.key}
            field={field}
            value={values[field.key] ?? ""}
            invalid={invalid.includes(field.key)}
            onChange={(key, value) => {
              setValues((previous) => ({ ...previous, [key]: value }));
              setInvalid((previous) => previous.filter((item) => item !== key));
            }}
          />
        ))}
        {invalid.length > 0 && (
          <p className="text-xs text-destructive">{t("plugin_area.form.required")}</p>
        )}
      </div>
    </AreaModalShell>
  );
}

/**
 * 顶层弹层宿主：挂在 App 顶层（与 `PluginActionDialog` 同级），画栈顶那一层。
 *
 * 用栈而不是单值：数据源面板里的行内动作还可能再弹一层，关掉上面那层要回到数据源面板。
 */
export function AreaHostDialog() {
  const stack = useAreaHostStore((state) => state.stack);
  const top = stack[stack.length - 1];
  if (!top) return null;
  // 换一层就换一个实例：上一层的表单值 / 查询结果不会串到下一层
  const key = `${stack.length}:${top.kind}`;
  switch (top.kind) {
    case "modal":
      return <AreaModalView key={key} view={top} />;
    case "query":
      return <AreaQueryView key={key} view={top} />;
    case "result":
      return <AreaResultHost key={key} view={top} />;
    case "data":
      return <AreaDataView key={key} view={top} />;
    case "notice":
      return <AreaNoticeView key={key} view={top} />;
    case "confirm":
      return <AreaConfirmView key={key} view={top} />;
    case "form":
      return <AreaFormView key={key} view={top} />;
  }
}
