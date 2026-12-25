import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  AlertDialog,
  Button,
  Checkbox,
  Input,
  ToggleButton,
  ToggleButtonGroup,
} from "@heroui/react";
import {
  Eye,
  FolderClosed,
  Layers,
  ListChecks,
  ListFilter,
  LoaderCircle,
  PenLine,
  Plus,
  Rss,
  SlidersHorizontal,
  Sparkles,
  Target,
  Trash2,
  X,
} from "lucide-react";
import {
  GroupLabel,
  SectionCard,
  SettingRow,
} from "@/components/settings/settings-primitives";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { Select } from "@/components/ui/select";
import { ViewIconPicker } from "@/components/automation/ViewIconPicker";
import { ScopeMultiPicker } from "@/components/automation/ScopeMultiPicker";
import { ViewIcon } from "@/components/automation/ViewIcon";
import { PluginActionFields } from "@/components/automation/PluginActionFields";
import { PluginSlot } from "@/plugins/PluginSlot";
import { CONTENT_TYPE_ORDER, contentTypeMeta } from "@/lib/content-type-meta";
import type { ContentType, Entry } from "@/types/api";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { useClearAIJudgements, useFilterPreview } from "@/hooks/useFilters";
import { fetchPluginViews, fetchPlugins } from "@/plugins/api";
import type { PluginActionMeta, PluginMeta, PluginView } from "@/plugins/types";
import {
  FILTER_CONDITION_FIELDS,
  FILTER_CONDITION_OPERATORS,
  FILTER_OPERATORS_WITHOUT_VALUE,
  describeActions,
  describeConditions,
  hasAnyAction,
  type FilterActions,
  type FilterCondition,
  type FilterConditionField,
  type FilterConditionOperator,
  type FilterKind,
  type FilterPreviewResult,
  type FilterScopeType,
  type FilterWritePayload,
} from "@/types/filters";
import type { FilterEditorResume } from "@/stores/filter-editor-store";

interface FilterEditorProps {
  initial: FilterWritePayload;
  /**
   * 正在编辑的那条规则的 id（56-14）。新建时为 undefined。
   *
   * 编辑器要靠它决定两件事：底栏插件按钮的 selection 带不带 `filterId`、
   * 以及点击时要不要先保存（没有 id 的草稿直接推 = 推一条没有规则的推送）。
   * 它不在 `FilterWritePayload` 里 —— 那份形状是**原样发给后端**的写请求，多一个 id 就多一个脏字段。
   */
  filterId?: string;
  /** view = 「保存筛选视图」：同一套范围 + 条件，但没有动作区 */
  kind?: FilterKind;
  /** 自然语言建规则给出的解释（刚生成时显示一次） */
  notes?: string | null;
  /** 自然语言建规则被修正/丢弃的东西（必须显示出来） */
  warnings?: string[];
  saving?: boolean;
  saveError?: string | null;
  /**
   * 把「这份表单现在长什么样、有没有被改过」告诉外壳（用户 11-9）：
   * 保存成功只提示「已保存」；**有未保存改动时离开**才弹确认 —— 判断留在表单里，
   * 因为只有它知道 kind/trim/视图清空动作这些规范化规则（buildPayload）。
   */
  onPayloadChange?: (payload: FilterWritePayload, dirty: boolean) => void;
  /**
   * 保存。可以返回**保存后的规则 id**（56-14）：底栏的插件按钮要「先保存再调用」，
   * 新建规则时正是靠这个返回值拿到刚生成 id 去推。同步返回 void / 什么都不返回 = 老行为。
   * 失败请 reject（调用方会把异常收掉，错误照旧由 `saveError` 显示）。
   */
  onSubmit: (
    payload: FilterWritePayload,
  ) => Promise<string | void> | string | void;
  onCancel: () => void;
  /** 点「选择条目…」：进入页面内选择模式，把当前草稿与预览态交给外壳保存 */
  onEnterSelection?: (context: {
    payload: FilterWritePayload;
    previewResult: FilterPreviewResult | null;
    selectedEntries: Entry[];
  }) => void;
  /** 从页面内选择模式回来时的一次性恢复指令（自动预览 / 恢复取消前预览态） */
  resume?: FilterEditorResume | null;
  /** 脏判定基准；不传 = initial（从选择模式回来时 initial 是最新草稿，基准是来源最初草稿） */
  dirtyBase?: FilterWritePayload | null;
}

/** 正反成对的动作（勾了正就禁用反，同一条规则里互斥）；xxxUrl / 插件动作不是开关，排除在外 */
type ActionKey = Exclude<
  keyof FilterActions,
  "webhookUrl" | "pluginActions"
>;

const ACTION_PAIRS: { positive: ActionKey; negative: ActionKey }[] = [
  { positive: "mute", negative: "unmute" },
  { positive: "markRead", negative: "markUnread" },
  { positive: "star", negative: "unstar" },
];

/** 动作 → i18n 键（新增动作只改这里 + 语言文件） */
const ACTION_LABEL_KEYS: Record<string, string> = {
  mute: "action_mute",
  unmute: "action_unmute",
  fold: "action_fold",
  markRead: "action_mark_read",
  markUnread: "action_mark_unread",
  star: "action_star",
  unstar: "action_unstar",
  keepOnly: "action_keep_only",
  translate: "action_translate",
  summarize: "action_summarize",
  webhook: "action_webhook",
};

/** 三态维度（静音 / 已读 / 星标）的行标签 */
const DIMENSION_LABEL_KEYS: Record<string, string> = {
  mute: "dim_mute",
  markRead: "dim_read",
  star: "dim_star",
};

/** 非配对动作（单独开关）：要在打开时花 AI 的 → 出网的 → keepOnly 收尾 */
/** 动作 → 一句说明（放进 tooltip，别铺成一片灰字） */
const ACTION_HINT_KEYS: Record<string, string> = {
  translate: "translate_hint",
  summarize: "summarize_hint",
  webhook: "webhook_hint",
};

function emptyCondition(): FilterCondition {
  // 用户 11-23：自动化规则里的条件默认从「且」改成「或」。
  // 新建条件直接带上 logic:"or"，保存到后端的 payload 一定带 "or"（不靠展示兜底）。
  return { field: "title", operator: "contains", value: "", logic: "or" };
}

/**
 * 规则编辑器（范围 → 条件 → 动作 → 预览）。
 *
 * 紧凑高密度：条件是一行行 field×operator×value，行间是可点击切换的 and/or 胶囊，
 * 每行带「取反」；动作正反成对；底部常驻「预览影响」（干跑，不写库）。
 */
export function FilterEditor({
  initial,
  filterId,
  kind = "rule",
  notes = null,
  warnings = [],
  saving = false,
  saveError = null,
  onPayloadChange,
  onSubmit,
  onCancel,
  onEnterSelection,
  resume = null,
  dirtyBase = null,
}: FilterEditorProps) {
  const { t } = useTranslation();
  const { data: feeds } = useFeeds();
  const { data: folders } = useFolders();
  const preview = useFilterPreview();
  const clearJudgements = useClearAIJudgements();

  const isView = kind === "view";

  const [draft, setDraft] = useState<FilterWritePayload>(initial);

  /** 「只保留匹配」与「静音」互斥：前者已把不匹配的静音，再叠静音等于全静音 */
  const keepOnlyBlocksMute = Boolean(draft.actions.keepOnly);
  /** 折叠与静音/取消静音/只保留匹配互斥（隐藏方式二选一，后端同口径校验） */
  const foldSelected = Boolean(draft.actions.fold);
  const hideSelected = Boolean(
    draft.actions.mute || draft.actions.unmute || draft.actions.keepOnly,
  );
  const [previewResult, setPreviewResult] =
    useState<FilterPreviewResult | null>(resume?.previewResult ?? null);
  const [validationError, setValidationError] = useState<string | null>(null);
  /** 编辑区两个页签：「规则」编辑全部字段，「预览」把干跑结果当一等内容展示 */
  const [activeTab, setActiveTab] = useState<"rule" | "preview">(
    resume ? "preview" : "rule",
  );
  /** 页面内选择模式选回来的条目：用于顶部摘要与「清除所选」 */
  const [selectedEntries, setSelectedEntries] = useState<Entry[]>(
    resume?.selectedEntries ?? [],
  );
  /** 清除 AI 判定缓存：确认弹窗 + 清掉后的反馈（成功条数 / 失败原因） */
  const [clearConfirmOpen, setClearConfirmOpen] = useState(false);
  const [cacheFeedback, setCacheFeedback] = useState<{
    kind: "success" | "error";
    text: string;
  } | null>(null);

  /**
   * 55-14：插件贡献的动作。清单来自 `GET /api/plugins` —— 只把**已启用插件里已启用的动作**
   * 拿出来渲染（停用即不在编辑器里出现，这是插件契约，不是这里额外加的守卫）。
   */
  const [plugins, setPlugins] = useState<PluginMeta[]>([]);
  /** 保存时被判为「必填却空着」的字段：键 `${pluginId}/${actionId}` → 字段键数组（标红用） */
  const [invalidPluginFields, setInvalidPluginFields] = useState<
    Record<string, string[]>
  >({});

  useEffect(() => {
    let alive = true;
    fetchPlugins()
      .then((list) => {
        if (alive) setPlugins(list);
      })
      // 清单拿不到不能让整张表单崩：插件动作区就是不出现，规则其余部分照常编辑/保存
      .catch(() => undefined);
    return () => {
      alive = false;
    };
    // 依赖 initial：抽屉关掉后编辑器仍挂在那儿，重新打开（新草稿）必须重拉一次 ——
    // 否则「刚刚停用某个插件」后编辑器还在列出它的动作（真机踩到，只有刷新页面才消失）
  }, [initial]);

  /** 插件注册的视图：只有声明式且 query.types 能映射到内容类型的才可作为「按视图」范围 */
  const [pluginViews, setPluginViews] = useState<PluginView[]>([]);
  useEffect(() => {
    let alive = true;
    // 用 Promise.resolve().then 包一层：测试里若 mock 了插件 api 却没导出 fetchPluginViews，
    // 这里只会变成一次被吞掉的 rejection，不会同步抛错打断整个编辑器渲染。
    Promise.resolve()
      .then(() => fetchPluginViews())
      .then((list) => {
        if (alive) setPluginViews(list ?? []);
      })
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [initial]);

  const pluginActions = useMemo(
    () =>
      plugins.flatMap((plugin) =>
        plugin.enabled ? plugin.actions.filter((action) => action.enabled) : [],
      ),
    [plugins],
  );

  const update = (patch: Partial<FilterWritePayload>) => {
    setDraft((current) => ({ ...current, ...patch }));
    setPreviewResult(null);
  };

  const updateCondition = (index: number, patch: Partial<FilterCondition>) => {
    setDraft((current) => {
      const conditions = current.conditions.map((condition, i) =>
        i === index ? { ...condition, ...patch } : condition,
      );
      return { ...current, conditions };
    });
    setPreviewResult(null);
  };

  const addCondition = () => {
    setDraft((current) => ({
      ...current,
      conditions: [...current.conditions, emptyCondition()],
    }));
    setPreviewResult(null);
  };

  const removeCondition = (index: number) => {
    setDraft((current) => ({
      ...current,
      conditions: current.conditions.filter((_, i) => i !== index),
    }));
    setPreviewResult(null);
  };

  /** 插件动作在界面里的唯一键（同一 (plugin, action) 只允许一条引用） */
  const pluginActionKey = (action: PluginActionMeta) =>
    `${action.pluginId}/${action.actionId}`;

  const findPluginAction = (pluginId: string, actionId: string) =>
    pluginActions.find(
      (action) => action.pluginId === pluginId && action.actionId === actionId,
    );

  /** 勾选 / 取消勾选一个插件动作：勾上建一条空 config 的引用，取消就从数组里摘掉 */
  const togglePluginAction = (action: PluginActionMeta, next: boolean) => {
    setDraft((current) => {
      const rest = (current.actions.pluginActions ?? []).filter(
        (item) =>
          !(item.plugin === action.pluginId && item.action === action.actionId),
      );
      return {
        ...current,
        actions: {
          ...current.actions,
          pluginActions: next
            ? [
                ...rest,
                {
                  plugin: action.pluginId,
                  action: action.actionId,
                  config: {},
                },
              ]
            : rest,
        },
      };
    });
    setInvalidPluginFields({});
    setPreviewResult(null);
  };

  /** 改某个动作的一个字段（不会影响其它动作的同名字段） */
  const setPluginActionField = (
    action: PluginActionMeta,
    key: string,
    value: string,
  ) => {
    setDraft((current) => ({
      ...current,
      actions: {
        ...current.actions,
        pluginActions: (current.actions.pluginActions ?? []).map((item) =>
          item.plugin === action.pluginId && item.action === action.actionId
            ? { ...item, config: { ...item.config, [key]: value } }
            : item,
        ),
      },
    }));
    setInvalidPluginFields({});
    setPreviewResult(null);
  };

  /**
   * 插件动作里「声明必填却空着」的字段。保存与预览共用这一份判定 ——
   * 校验只看插件自己声明的 required，本体不认识任何具体插件字段。
   */
  const pluginFieldIssues = (payload: FilterWritePayload) => {
    const issues: { action: PluginActionMeta; field: string; label: string }[] =
      [];
    for (const ref of payload.actions.pluginActions ?? []) {
      const action = findPluginAction(ref.plugin, ref.action);
      if (!action) continue;
      for (const field of action.fields) {
        if (field.required && !(ref.config?.[field.key] ?? "").trim()) {
          issues.push({ action, field: field.key, label: field.label });
        }
      }
    }
    return issues;
  };

  /** 三维度一律三态：none=不动 / positive=正向 / negative=反向（互斥天然成立） */
  const setActionDimension = (
    positive: ActionKey,
    negative: ActionKey,
    value: "none" | "positive" | "negative",
  ) => {
    setDraft((current) => ({
      ...current,
      actions: {
        ...current.actions,
        [positive]: value === "positive",
        [negative]: value === "negative",
      },
    }));
    setPreviewResult(null);
  };

  const scopeOptions = useMemo(() => {
    const options = [
      {
        value: "all" as FilterScopeType,
        label: (
          <>
            <Layers className="size-4 shrink-0 max-[440px]:hidden" />
            {t("automation.scope_all")}
          </>
        ),
      },
      {
        value: "folder" as FilterScopeType,
        label: (
          <>
            <FolderClosed className="size-4 shrink-0 max-[440px]:hidden" />
            {t("automation.scope_folder")}
          </>
        ),
      },
      {
        value: "feed" as FilterScopeType,
        label: (
          <>
            <Rss className="size-4 shrink-0 max-[440px]:hidden" />
            {t("automation.scope_feed")}
          </>
        ),
      },
    ];
    // 范围 → 视图 = 内容类型视图（文章/图片/通知/社交媒体/视频/播客…），规则与保存筛选视图都可用
    options.push({
      value: "view" as FilterScopeType,
      label: (
        <>
          <Eye className="size-4 shrink-0 max-[440px]:hidden" />
          {t("automation.scope_view")}
        </>
      ),
    });
    return options;
  }, [t]);

  /**
   * 「按视图」范围可选项：内置内容类型视图（与顶部视图切换器同一套图标/文案）
   * + 启用中的、声明式且 query.types 能映射到内容类型的插件视图（key: plugin:<plugin>:<id>）。
   * 不再列保存的筛选视图（智能文件夹）—— 那套语义已移除。
   */
  const scopeViewOptions = useMemo(() => {
    const builtins = CONTENT_TYPE_ORDER.map((type) => {
      const meta = contentTypeMeta[type];
      const Icon = meta.icon;
      return {
        value: type as string,
        label: t(meta.labelKey),
        icon: <Icon className="size-4 shrink-0" />,
      };
    });
    const knownTypes = new Set<string>(CONTENT_TYPE_ORDER);
    const pluginOptions = pluginViews
      .filter(
        (view) =>
          view.kind === "declarative" &&
          Boolean(view.plugin) &&
          Boolean(view.id) &&
          (view.query?.types ?? []).some((type) => knownTypes.has(type)),
      )
      .map((view) => ({
        value: `plugin:${view.plugin}:${view.id}`,
        label: view.label,
        icon: <ViewIcon icon={view.icon} className="size-4 shrink-0" />,
      }));
    return [...builtins, ...pluginOptions];
  }, [pluginViews, t]);

  const fieldOptions = useMemo(
    () =>
      FILTER_CONDITION_FIELDS.map((field) => ({
        value: field,
        label: t(`automation.field_${field}`),
      })),
    [t],
  );

  const operatorOptions = useMemo(
    () =>
      FILTER_CONDITION_OPERATORS.map((operator) => ({
        value: operator,
        label: t(`automation.op_${operator}`),
      })),
    [t],
  );

  /**
   * 52-6（用户第 6 条「创建自动化时，如果没有输入标题，也是可以预览的」）：
   * `requireName` 缺省 true（保存必须有名称），预览传 false —— 名称对 dry-run 没有任何意义，
   * 条件/动作/范围这些「会影响命中结果」的校验一条都不能少。
   */
  const validate = (
    payload: FilterWritePayload,
    options?: { requireName?: boolean },
  ): string | null => {
    if (options?.requireName !== false && !payload.name.trim()) {
      return t("automation.invalid");
    }
    if (isView) {
      // 视图只筛条目：不带任何动作，且必须有一条条件，否则就等于「全部」。
      if (payload.conditions.length === 0) {
        return t("automation.view_needs_condition");
      }
    } else {
      if (!hasAnyAction(payload.actions)) return t("automation.invalid");
      if (
        payload.actions.fold &&
        (payload.actions.mute ||
          payload.actions.unmute ||
          payload.actions.keepOnly)
      ) {
        return t("automation.fold_conflict");
      }
      if (payload.actions.webhook && !(payload.actions.webhookUrl ?? "").trim()) {
        return t("automation.webhook_needs_url");
      }
      // 插件动作的必填字段：文案里带字段名，用户不用猜是哪一栏
      const pluginIssue = pluginFieldIssues(payload)[0];
      if (pluginIssue) {
        return t("automation.plugin_action_field_required", {
          field: pluginIssue.label,
        });
      }
    }
    // 文件夹范围：多选（scopeIds）或单选（scopeId）有一个就够
    if (
      payload.scopeType === "folder" &&
      !payload.scopeId &&
      (payload.scopeIds ?? []).length === 0
    ) {
      return t("automation.invalid");
    }
    // 订阅范围：多选（scopeIds）或单选（scopeId）有一个就够
    if (
      payload.scopeType === "feed" &&
      !payload.scopeId &&
      (payload.scopeIds ?? []).length === 0
    ) {
      return t("automation.invalid");
    }
    // 按视图范围：必须选一个保存的筛选视图
    if (payload.scopeType === "view" && !payload.scopeId) {
      return t("automation.invalid");
    }
    for (const condition of payload.conditions) {
      const needsValue = !FILTER_OPERATORS_WITHOUT_VALUE.includes(
        condition.operator,
      );
      if (needsValue && !(condition.value ?? "").trim()) {
        return t("automation.invalid");
      }
    }
    return null;
  };

  /**
   * 交给服务端的最终 payload —— **预览与保存必须共用这一份**。
   *
   * 曾经的 bug（用户 11-1「新建视图预览还是失败」）：预览直接把 draft 发出去，而 draft 里没有 kind，
   * 后端就按「规则」校验，视图没有动作 → 400 invalid filter；同一份 body 只要带上 kind:"view" 就是 200。
   */
  const buildPayload = (): FilterWritePayload => ({
    ...draft,
    name: draft.name.trim(),
    kind: isView ? "view" : "rule",
    actions: isView ? {} : draft.actions,
  });

  /**
   * 稳定性指纹：只比「会影响保存结果」的字段，且用固定键序。
   * 直接 stringify 原始对象是不行的 —— store 给的 draft 与规范化后的 payload 键序/多寡都不同，
   * 会把「什么都没改」误判成脏（第一次实现就踩了，测试当场抓到）。
   */
  const signature = (input: FilterWritePayload) =>
    JSON.stringify({
      name: input.name.trim(),
      scopeType: input.scopeType,
      // 多选订阅：顺序不参与比较，否则「换个点选顺序」会被当成改过
      scopeId: input.scopeId ?? "",
      scopeIds: [...(input.scopeIds ?? [])].sort(),
      conditions: (input.conditions ?? []).map((condition) => ({
        logic: condition.logic ?? "or",
        negate: Boolean(condition.negate),
        field: condition.field,
        operator: condition.operator,
        value: condition.value ?? "",
      })),
      actions: Object.fromEntries(
        Object.entries(isView ? {} : (input.actions ?? {}))
          .filter(([, value]) => Boolean(value))
          .sort(([a], [b]) => a.localeCompare(b)),
      ),
    });
  const initialSignature = signature(dirtyBase ?? initial);
  const payload = buildPayload();
  const payloadSignature = signature(payload);
  const isDirty = payloadSignature !== initialSignature;
  useEffect(() => {
    onPayloadChange?.(payload, isDirty);
    // payload 每次都是新对象，依赖到它的签名上避免每帧上报
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [payloadSignature, isDirty, onPayloadChange]);

  /**
   * 跑预览。
   * - 不传 entries：扫描订阅最近 200 条（AI 样本上限 40）；
   * - 传入 entries：只评测所选条目（≤50，AI 条件选了就判，不套 40 条扫描上限）。
   */
  const runPreview = (entries?: Entry[]) => {
    // 52-6：预览不要求名称（后端 /filters/preview 同步放开，见 ValidateFilterParamsBody）
    const error = validate(draft, { requireName: false });
    setValidationError(error);
    if (error) {
      setActiveTab("rule");
      return;
    }
    const picked = entries && entries.length > 0 ? entries : null;
    const entryIds = picked ? picked.map((entry) => entry.id) : undefined;
    setSelectedEntries(picked ?? []);
    // 新一轮预览开始：旧的「已清除 N 条」提示让位给新的判定统计
    setCacheFeedback(null);
    // 立刻切到预览页签：用户马上看到「正在判定…」，而不是站在规则页干等
    setActiveTab("preview");
    preview.mutate(
      { payload: buildPayload(), entryIds },
      {
        onSuccess: (result) => setPreviewResult(result),
      },
    );
  };

  /**
   * 从页面内选择模式「用所选预览」回来：自动用所选条目（entryIds）跑一次预览。
   * key 随 resume.token 变化会重挂载编辑器，这里只消费一次；取消模式靠初始状态恢复，无需重跑。
   */
  const consumedResumeRef = useRef<number | null>(null);
  useEffect(() => {
    if (!resume || consumedResumeRef.current === resume.token) return;
    if (resume.mode !== "preview" || resume.entries.length === 0) return;
    // 不能在本 effect 里同步 mutate：StrictMode 会在挂载后立刻执行一轮 effect cleanup，
    // useMutation 的 MutationObserver 会在 unsubscribe 时与正在进行的 mutation 解绑；
    // 随后重订阅也不会重新挂回去，结果就是请求已 200 但 isPending 永远停在 loading。
    // 推迟到下一轮事件循环再触发，确保订阅稳定后再发请求。
    const timer = window.setTimeout(() => {
      consumedResumeRef.current = resume.token;
      runPreview(resume.entries);
    }, 0);
    return () => window.clearTimeout(timer);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [resume]);

  const handlePreview = () => runPreview();
  const hasPerEntryResults = (previewResult?.results?.length ?? 0) > 0;

  const handleClearJudgements = () => {
    clearJudgements.mutate(undefined, {
      onSuccess: (result) => {
        setClearConfirmOpen(false);
        setCacheFeedback({
          kind: "success",
          text: t("automation.preview_cache_cleared", {
            count: result.deleted,
          }),
        });
      },
      onError: () => {
        setClearConfirmOpen(false);
        setCacheFeedback({
          kind: "error",
          text: t("automation.preview_cache_failed"),
        });
      },
    });
  };

  /**
   * 校验 + 标红，返回「有没有问题」。保存按钮与底栏插件按钮（先保存）共用这一份，
   * 两处口径必须一致，否则会出现「保存能过、推送被拦」这种自相矛盾。
   */
  const checkBeforeSave = (): boolean => {
    const error = validate(draft);
    setValidationError(error);
    // 必填却空着的那几栏标红（错误文案在底部，红框指到具体字段）
    const grouped: Record<string, string[]> = {};
    for (const issue of pluginFieldIssues(draft)) {
      const key = pluginActionKey(issue.action);
      grouped[key] = [...(grouped[key] ?? []), issue.field];
    }
    setInvalidPluginFields(grouped);
    return Boolean(error);
  };

  const handleSubmit = () => {
    if (checkBeforeSave()) return;
    // 保存失败由 onSubmit 自己报（saveError）；这里只把 rejection 收掉，
    // 不让一次点击变成未捕获的 Promise 拒绝（56-14 起 onSubmit 可能返回 Promise）
    void Promise.resolve(onSubmit(buildPayload())).catch(() => undefined);
  };

  /**
   * 底栏插件按钮的「先保存」（56-14）：确保这份草稿有一条落库的规则，返回它的 id。
   *
   * - 已经有 id（编辑既有规则）→ 直接用它，**不重复保存**；
   * - 新建 → 校验后保存，id 取自 `onSubmit` 的返回值（外壳用 mutateAsync 拿得到）；
   * - 校验不过 / 保存失败 → 抛错，`PluginSlot` 会因此放弃调用插件动作
   *   （错误已经显示在表单里，不需要第二个提示）。
   */
  const saveDraft = async (): Promise<string | null> => {
    if (filterId) return filterId;
    if (checkBeforeSave()) throw new Error("invalid filter draft");
    const savedId = await onSubmit(buildPayload());
    return typeof savedId === "string" && savedId ? savedId : null;
  };

  /** 插件动作的 selection：id 原样传字符串（int64 走 JS number 会丢精度，后端 Selection 两种都认） */
  const filterSelection = (id: string | null | undefined) => (id ? { filterId: id } : {});

  const valuePlaceholder = (condition: FilterCondition): string => {
    if (condition.field === "ai_relevance") {
      return t("automation.value_hint_ai");
    }
    if (condition.field === "intent") {
      return t("automation.value_hint_intent");
    }
    if (condition.field === "ai_quality_score") {
      return t("automation.value_hint_quality");
    }
    if (condition.field === "published_at") {
      return condition.operator === "older_than"
        ? t("automation.value_hint_duration")
        : t("automation.value_hint_date");
    }
    if (
      condition.field === "is_read" ||
      condition.field === "is_starred" ||
      condition.field === "has_thumbnail" ||
      condition.field === "ai_is_ad" ||
      condition.field === "ai_is_clickbait"
    ) {
      return t("automation.value_hint_bool");
    }
    return t("automation.condition_value_placeholder");
  };

  // 每个字段可用的操作符：AI 相关性只 is_relevant、质量分只数值比较、分类与布尔只 exact，
  // 其余字段用文本/日期类。避免下拉里出现后端会拒的组合（后端白名单见 internal/model/filter.go）。
  const operatorOptionsForField = (field: FilterConditionField) => {
    if (field === "ai_relevance") {
      return operatorOptions.filter((option) => option.value === "is_relevant");
    }
    if (field === "intent") {
      return operatorOptions.filter((option) => option.value === "matches");
    }
    if (field === "ai_quality_score") {
      return operatorOptions.filter((option) =>
        ["gt", "gte", "lt", "lte", "eq"].includes(option.value),
      );
    }
    if (
      field === "ai_category" ||
      field === "ai_is_ad" ||
      field === "ai_is_clickbait"
    ) {
      return operatorOptions.filter((option) => option.value === "exact");
    }
    return operatorOptions.filter(
      (option) =>
        !["is_relevant", "gt", "gte", "lt", "lte", "eq"].includes(option.value),
    );
  };

  const defaultOperatorForField = (
    field: FilterConditionField,
    current: FilterConditionOperator,
  ): FilterConditionOperator => {
    if (field === "ai_relevance") return "is_relevant";
    if (field === "intent") return "matches";
    if (field === "ai_quality_score") return "gte";
    if (
      field === "ai_category" ||
      field === "ai_is_ad" ||
      field === "ai_is_clickbait"
    ) {
      return "exact";
    }
    if (
      current === "is_relevant" ||
      ["gt", "gte", "lt", "lte", "eq"].includes(current)
    ) {
      return "contains";
    }
    return current;
  };

  return (
    <div className="flex h-full min-h-0 flex-col text-foreground">
      <div className="min-h-0 flex-1 space-y-4 overflow-auto px-5 py-5">
        {/* 规则 | 预览：预览是干跑结果，和规则编辑并列成一等页签，不再缩在角落 */}
        <SegmentedControl
          className="w-full [&>button]:min-w-0 [&>button]:flex-1 [&>button]:justify-center"
          value={activeTab}
          onValueChange={(value) => setActiveTab(value as "rule" | "preview")}
          options={[
            {
              value: "rule",
              label: (
                <>
                  <ListFilter className="size-4 shrink-0" />
                  {t("automation.preview_tab_rule")}
                </>
              ),
            },
            {
              value: "preview",
              label: (
                <>
                  <Eye className="size-4 shrink-0" />
                  {t("automation.preview_tab_preview")}
                  {previewResult && (
                    <span className="tabular-nums opacity-70">
                      · {previewResult.matchedCount}
                    </span>
                  )}
                </>
              ),
            },
          ]}
        />

        {activeTab === "rule" ? (
          <>
        {/* 基本信息：名称 + 启用 */}
        <SectionCard
          icon={<PenLine className="size-4" />}
          title={t("automation.section_basic")}
        >
          <div className="divide-y divide-border/50">
            <div className="px-1 py-2.5">
              <div className="mb-2 text-sm text-foreground">
                {t("automation.name")}
              </div>
              <Input
                type="text"
                value={draft.name}
                onChange={(event) => update({ name: event.target.value })}
                placeholder={t("automation.name_placeholder")}
                aria-label={t("automation.name")}
                className="w-full"
              />
            </div>
            <SettingRow
              label={t("automation.enabled")}
              hint={t("automation.enabled_hint")}
            >
              <HeroSwitch
                aria-label={t("automation.enabled")}
                isSelected={draft.enabled ?? true}
                onChange={(checked) => update({ enabled: checked })}
              />
            </SettingRow>
          </div>
        </SectionCard>

        {/* 自然语言建规则：模型的一句话解释 + 被修正/丢弃的东西（绝不悄悄改） */}
        {(notes || warnings.length > 0) && (
          <SectionCard
            icon={<Sparkles className="size-4" />}
            title={t("automation.nl_draft_title")}
          >
            <div className="space-y-1 px-1 py-2.5">
              {notes && (
                <div className="text-xs leading-relaxed text-muted-foreground">
                  {notes}
                </div>
              )}
              {warnings.map((warning, index) => (
                <div key={index} className="text-xs text-destructive">
                  {warning}
                </div>
              ))}
            </div>
          </SectionCard>
        )}

        {/* 范围 */}
        <SectionCard
          icon={<Target className="size-4" />}
          title={t("automation.scope")}
        >
          <div className="space-y-3 px-1 py-3">
            {/* 范围分段：4 项等分排一行、文字不换行；窄屏收窄左右内边距并隐藏图标，避免把「全部订阅」断成两行 */}
            <SegmentedControl
              className="w-full [&>button]:min-w-0 [&>button]:flex-1 [&>button]:justify-center [&>button]:px-2 sm:[&>button]:px-3 [&>button]:text-[13px] sm:[&>button]:text-sm"
              value={draft.scopeType}
              onValueChange={(value) =>
                update({
                  scopeType: value,
                  // 切换范围类型时清空已选（订阅 id 与文件夹 id 不是一套，别串味）
                  scopeId: undefined,
                  scopeIds: [],
                })
              }
              options={scopeOptions}
            />
            {draft.scopeType === "folder" && (
              // 文件夹范围同样可多选：勾几个分类，规则/视图就作用在这几个分类里的全部订阅上。
              // 多选用「备份与恢复」那种整行富字段（12-23 用户要求），不再用 SettingRow 套一颗朴素按钮。
              <ScopeMultiPicker
                ariaLabel={t("automation.scope_folder")}
                title={t("automation.scope_folder")}
                icon={<FolderClosed className="size-4" />}
                hint={t("automation.scope_folder_multi_hint")}
                values={draft.scopeIds ?? (draft.scopeId ? [draft.scopeId] : [])}
                onValuesChange={(values) =>
                  update({
                    scopeIds: values,
                    // 多选后不再写单选字段，免得两个字段各说一套
                    scopeId: undefined,
                  })
                }
                options={(folders ?? []).map((folder) => ({
                  value: folder.id,
                  label: folder.name,
                }))}
                emptyLabel={t("automation.scope_folder_placeholder")}
              />
            )}
            {draft.scopeType === "view" && (
              // 按视图范围：单选一个「内容类型视图」（文章/图片/通知/社交媒体/视频/播客…），
              // 判定语义 = 条目所属订阅的内容类型属于所选视图类型（插件视图按 query.types 映射）。
              // 注意：不是保存的筛选视图（智能文件夹）。
              <ScopeMultiPicker
                single
                ariaLabel={t("automation.scope_view")}
                title={t("automation.scope_view")}
                icon={<Eye className="size-4" />}
                hint={
                  scopeViewOptions.length === 0
                    ? t("automation.scope_view_empty_hint")
                    : t("automation.scope_view_hint")
                }
                values={draft.scopeId ? [draft.scopeId] : []}
                onValuesChange={(values) =>
                  update({
                    scopeId: values[0],
                    scopeIds: [],
                  })
                }
                options={scopeViewOptions}
                emptyLabel={t("automation.scope_view_placeholder")}
              />
            )}
            {draft.scopeType === "feed" && (
              // 订阅范围可多选（用户 11-16）：勾几个源，规则/视图就作用在这几个源上
              <ScopeMultiPicker
                ariaLabel={t("automation.scope_feed")}
                title={t("automation.scope_feed")}
                icon={<Rss className="size-4" />}
                hint={t("automation.scope_feed_multi_hint")}
                values={draft.scopeIds ?? (draft.scopeId ? [draft.scopeId] : [])}
                onValuesChange={(values) =>
                  update({
                    scopeIds: values,
                    // 多选后不再写单选字段，免得两个字段各说一套
                    scopeId: undefined,
                  })
                }
                options={(feeds ?? []).map((feed) => ({
                  value: feed.id,
                  label: feed.title,
                }))}
                emptyLabel={t("automation.scope_feed_placeholder")}
              />
            )}
          </div>
        </SectionCard>

        {/* 视图专属（用户 11-5）：固定只在某些内容类型下显示 + 自定义图标 */}
        {isView && (
          <SectionCard
            icon={<Eye className="size-4" />}
            title={t("automation.view_display")}
            description={t("automation.view_only_in_hint")}
          >
            <div className="divide-y divide-border/50">
              <SettingRow label={t("automation.view_only_in")}>
                <ToggleButtonGroup
                  selectionMode="multiple"
                  size="sm"
                  selectedKeys={draft.contentTypes ?? []}
                  onSelectionChange={(keys) =>
                    update({
                      contentTypes: [...keys].map(String) as ContentType[],
                    })
                  }
                >
                  {CONTENT_TYPE_ORDER.map((type) => (
                    <ToggleButton key={type} id={type}>
                      {t(`content_type.${type}`)}
                    </ToggleButton>
                  ))}
                </ToggleButtonGroup>
              </SettingRow>
              <SettingRow label={t("automation.view_icon")}>
                <ViewIconPicker
                  value={draft.icon ?? ""}
                  onChange={(icon) => update({ icon })}
                />
              </SettingRow>
            </div>
          </SectionCard>
        )}

        {/* 条件 */}
        <SectionCard
          icon={<ListFilter className="size-4" />}
          title={t("automation.conditions")}
          description={isView ? t("automation.view_needs_condition") : undefined}
          action={
            <Button size="sm" variant="outline" onPress={addCondition}>
              <Plus className="size-3.5" />
              {t("automation.add_condition")}
            </Button>
          }
        >
          <div className="px-1 py-2.5">
            {draft.conditions.length === 0 ? (
              <div className="rounded-[var(--radius)] border border-dashed border-border/70 px-3 py-6 text-center text-xs text-muted-foreground">
                {t("automation.conditions_any")}
              </div>
            ) : (
              <div className="space-y-1.5">
                {draft.conditions.map((condition, index) => {
                  const needsValue = !FILTER_OPERATORS_WITHOUT_VALUE.includes(
                    condition.operator,
                  );
                  return (
                    <div key={index} className="space-y-1.5">
                      {index > 0 && (
                        <div className="flex items-center gap-2 pl-1">
                          {/* 连接词用 HeroUI ToggleButton。选中态刻意不用 accent：
                              这套主题的 --accent 是黑白，暗色下会变成黑底黑字；
                              用 foreground 派生色，两套主题都翻得过来 */}
                          <ToggleButton
                            size="sm"
                            variant="ghost"
                            isSelected={(condition.logic ?? "or") === "or"}
                            onChange={() =>
                              updateCondition(index, {
                                logic:
                                  condition.logic === "or" ? "and" : "or",
                              })
                            }
                            // 按下态表示「当前是或」，读屏只会念出「已按下」容易误解，
                            // 所以 aria-label 直接写清当前值和点一下会变成什么
                            aria-label={`${t("automation.condition_logic")} ${index + 1}: ${t(
                              `automation.logic_${condition.logic ?? "or"}`,
                            )} → ${t(
                              `automation.logic_${(condition.logic ?? "or") === "or" ? "and" : "or"}`,
                            )}`}
                            className="h-6 min-h-6 rounded-full border border-border/60 px-2 text-[11px] font-medium text-muted-foreground data-[selected=true]:bg-foreground/10 data-[selected=true]:text-foreground"
                          >
                            {t(`automation.logic_${condition.logic ?? "or"}`)}
                          </ToggleButton>
                          <span className="h-px flex-1 bg-border/50" />
                        </div>
                      )}
                      {/* [&_[role=combobox]]:h-9 —— HeroUI Select 的高度长在它自己的 trigger 上，
                          这里用后代选择器把它和 input/按钮一起抬到同一档，别让一行里三种高度 */}
                      <div className="flex flex-wrap items-center gap-1.5 rounded-[var(--radius)] border border-border/60 bg-card/40 p-1.5 [&_[role=combobox]]:h-9 [&_[role=combobox]]:min-h-9">
                        {/* 取反：HeroUI ToggleButton，选中时走 destructive 的底色，
                            一眼能看出这条条件是「不满足」 */}
                        <ToggleButton
                          isIconOnly
                          size="sm"
                          variant="ghost"
                          isSelected={Boolean(condition.negate)}
                          onChange={() =>
                            updateCondition(index, { negate: !condition.negate })
                          }
                          aria-label={t("automation.negate")}
                          className="size-9 min-w-9 shrink-0 rounded-[var(--radius)] border border-border/70 text-sm font-medium text-muted-foreground data-[selected=true]:border-destructive/40 data-[selected=true]:bg-destructive/10 data-[selected=true]:text-destructive"
                        >
                          !
                        </ToggleButton>
                        <Select
                          ariaLabel={`${t("automation.condition_field")} ${index + 1}`}
                          value={condition.field}
                          onChange={(value) => {
                            const nextField = value as FilterConditionField;
                            // 换字段时把操作符复位成该字段合法的默认值（AI 相关性/质量分/分类/布尔各有专配）
                            updateCondition(index, {
                              field: nextField,
                              operator: defaultOperatorForField(
                                nextField,
                                condition.operator,
                              ),
                            });
                          }}
                          options={fieldOptions}
                          className="w-32 shrink-0"
                        />
                        <Select
                          ariaLabel={`${t("automation.condition_operator")} ${index + 1}`}
                          value={condition.operator}
                          onChange={(value) =>
                            updateCondition(index, {
                              operator: value as FilterConditionOperator,
                            })
                          }
                          options={operatorOptionsForField(condition.field)}
                          className="w-28 shrink-0"
                        />
                        {needsValue ? (
                          <Input
                            type="text"
                            value={condition.value ?? ""}
                            onChange={(event) =>
                              updateCondition(index, {
                                value: event.target.value,
                              })
                            }
                            placeholder={valuePlaceholder(condition)}
                            aria-label={`${t("automation.condition_value")} ${index + 1}`}
                            // 意图句 ≤200 字（与后端校验口径一致）
                            maxLength={condition.field === "intent" ? 200 : undefined}
                            // min-w：窄抽屉里原来会被挤成 22px 一条；
                            // 配合上面行的 flex-wrap，空间不够时它整行落到下一行
                            className="min-w-[10rem] flex-1"
                          />
                        ) : (
                          <div className="flex h-9 flex-1 items-center px-2.5 text-xs text-muted-foreground">
                            {t("automation.condition_value_empty")}
                          </div>
                        )}
                        <Button
                          isIconOnly
                          size="sm"
                          variant="ghost"
                          aria-label={t("automation.remove_condition")}
                          onPress={() => removeCondition(index)}
                          className="size-9 min-w-9 shrink-0 text-muted-foreground hover:text-destructive"
                        >
                          <X className="size-4" />
                        </Button>
                      </div>
                    </div>
                  );
                })}
              </div>
            )}
          </div>
        </SectionCard>

        {/* 动作（视图没有动作区：它只筛条目、不写数据） */}
        {isView ? (
          /* 视图没有动作区：与其空着，不如说清「它是什么、建好之后在哪」——
             这两句都不重复标题下的那句「视图不执行动作」 */
          <SectionCard
            icon={<SlidersHorizontal className="size-4" />}
            title={t("automation.view_kind")}
            description={t("automation.view_actions_hint")}
          >
            <div className="px-1 py-2.5 text-xs leading-relaxed text-muted-foreground">
              {t("automation.views_hint")}
            </div>
          </SectionCard>
        ) : (
          <SectionCard
            icon={<SlidersHorizontal className="size-4" />}
            title={t("automation.actions")}
            description={t("automation.actions_hint")}
          >
            {/*
              12-12：动作区按用途分三组（用户选定方案）——
              ① 条目状态（静音 / 已读 / 加星 三个互斥维度 + 只保留匹配）
              ② 内容加工（打开时自动翻译 / 自动摘要）
              ③ 对外（推送到手机 / Webhook，各自带地址输入）
              成对的动作仍然用 HeroUI 三态组（不变 / 正向 / 反向）—— 一对动作做成两个开关会允许
              「同时又静音又取消静音」这种自相矛盾的组合；单项动作一律 HeroUI Switch。
            */}
            <GroupLabel>{t("automation.action_group_state")}</GroupLabel>
            <div className="divide-y divide-border/50">
              {ACTION_PAIRS.map(({ positive, negative }) => {
                const value = draft.actions[positive]
                  ? "positive"
                  : draft.actions[negative]
                    ? "negative"
                    : "none";
                // 「只保留匹配」本身会把不匹配的静音，再叠「静音」等于全静音 —— 挡掉这个误操作
                const muteBlocked = positive === "mute" && keepOnlyBlocksMute;
                return (
                  <SettingRow
                    key={positive}
                    label={t(`automation.${DIMENSION_LABEL_KEYS[positive]}`)}
                  >
                    <ToggleButtonGroup
                      className="w-60 [&_button]:flex-1"
                      selectionMode="single"
                      size="sm"
                      selectedKeys={[value]}
                      onSelectionChange={(keys) => {
                        const next = [...keys][0];
                        setActionDimension(
                          positive,
                          negative,
                          (next ?? "none") as "none" | "positive" | "negative",
                        );
                      }}
                    >
                      <ToggleButton id="none">
                        {t("automation.action_none")}
                      </ToggleButton>
                      <ToggleButton
                        id="positive"
                        isDisabled={muteBlocked || foldSelected}
                      >
                        {t(`automation.${ACTION_LABEL_KEYS[positive]}`)}
                      </ToggleButton>
                      <ToggleButton id="negative" isDisabled={foldSelected}>
                        {t(`automation.${ACTION_LABEL_KEYS[negative]}`)}
                      </ToggleButton>
                    </ToggleButtonGroup>
                  </SettingRow>
                );
              })}
              <SettingRow
                label={t("automation.action_keep_only")}
                hintMode="inline"
                hint={
                  keepOnlyBlocksMute
                    ? t("automation.mute_blocked_by_keep_only")
                    : t("automation.keep_only_hint")
                }
              >
                <HeroSwitch
                  aria-label={t("automation.action_keep_only")}
                  isSelected={Boolean(draft.actions.keepOnly)}
                  isDisabled={Boolean(draft.actions.mute) || foldSelected}
                  onChange={(checked: boolean) =>
                    update({
                      actions: { ...draft.actions, keepOnly: checked },
                    })
                  }
                />
              </SettingRow>
              <SettingRow
                label={t("automation.action_fold")}
                hintMode="inline"
                hint={
                  hideSelected && !foldSelected
                    ? t("automation.fold_conflict")
                    : t("automation.fold_hint")
                }
              >
                <HeroSwitch
                  aria-label={t("automation.action_fold")}
                  isSelected={foldSelected}
                  isDisabled={hideSelected && !foldSelected}
                  onChange={(checked: boolean) =>
                    update({
                      actions: {
                        ...draft.actions,
                        fold: checked,
                        // 选中折叠时清掉互相冲突的隐藏动作，避免提交被后端校验拦下
                        ...(checked
                          ? { mute: false, unmute: false, keepOnly: false }
                          : {}),
                      },
                    })
                  }
                />
              </SettingRow>
            </div>

            <GroupLabel>{t("automation.action_group_content")}</GroupLabel>
            <div className="divide-y divide-border/50">
              <SettingRow
                label={t("automation.action_translate")}
                hint={t(`automation.${ACTION_HINT_KEYS["translate"]}`)}
              >
                <HeroSwitch
                  aria-label={t("automation.action_translate")}
                  isSelected={Boolean(draft.actions.translate)}
                  onChange={(checked) =>
                    update({ actions: { ...draft.actions, translate: checked } })
                  }
                />
              </SettingRow>
              <SettingRow
                label={t("automation.action_summarize")}
                hint={t(`automation.${ACTION_HINT_KEYS["summarize"]}`)}
              >
                <HeroSwitch
                  aria-label={t("automation.action_summarize")}
                  isSelected={Boolean(draft.actions.summarize)}
                  onChange={(checked) =>
                    update({ actions: { ...draft.actions, summarize: checked } })
                  }
                />
              </SettingRow>
            </div>

            <GroupLabel>{t("automation.action_group_external")}</GroupLabel>
            <div className="divide-y divide-border/50">
              <SettingRow
                label={t("automation.action_webhook")}
                hint={t(`automation.${ACTION_HINT_KEYS["webhook"]}`)}
              >
                <HeroSwitch
                  aria-label={t("automation.action_webhook")}
                  isSelected={Boolean(draft.actions.webhook)}
                  onChange={(checked) =>
                    update({ actions: { ...draft.actions, webhook: checked } })
                  }
                />
              </SettingRow>
              {draft.actions.webhook && (
                <div className="px-1 py-2.5">
                  <Input
                    type="text"
                    value={draft.actions.webhookUrl ?? ""}
                    onChange={(event) =>
                      update({
                        actions: {
                          ...draft.actions,
                          webhookUrl: event.target.value,
                        },
                      })
                    }
                    placeholder={t("automation.webhook_url_placeholder")}
                    aria-label={t("automation.action_webhook")}
                    className="w-full"
                  />
                </div>
              )}
            </div>

            {/* ④ 插件动作（55-14）：字段形状由插件声明，这里只按声明画；
                停用的插件/动作不渲染 —— 想用就去 设置 → 插件 打开它 */}
            {pluginActions.length > 0 && (
              <>
                <GroupLabel>{t("automation.plugin_actions")}</GroupLabel>
                <div className="space-y-2 px-1 pb-2.5 pt-1">
                  {pluginActions.map((action) => {
                    const ref = draft.actions.pluginActions?.find(
                      (item) =>
                        item.plugin === action.pluginId &&
                        item.action === action.actionId,
                    );
                    const checked = Boolean(ref);
                    return (
                      <div key={pluginActionKey(action)} className="space-y-2">
                        <Checkbox
                          isSelected={checked}
                          onChange={(next: boolean) =>
                            togglePluginAction(action, next)
                          }
                          className="flex flex-row items-center gap-2"
                        >
                          <Checkbox.Control className="shrink-0">
                            <Checkbox.Indicator />
                          </Checkbox.Control>
                          <Checkbox.Content className="min-w-0">
                            {/* 标签与来源整体可换行：窄抽屉里来源不会被拆到一半 */}
                            <span className="flex flex-wrap items-baseline gap-x-2">
                              <span className="text-sm text-foreground">
                                {action.label}
                              </span>
                              <span className="text-xs text-muted-foreground">
                                {t("automation.plugin_action_from", {
                                  name: action.pluginName,
                                })}
                              </span>
                            </span>
                          </Checkbox.Content>
                        </Checkbox>
                        {checked && (
                          <div className="pl-6">
                            <PluginActionFields
                              fields={action.fields}
                              config={ref?.config}
                              invalidKeys={
                                invalidPluginFields[pluginActionKey(action)]
                              }
                              onChange={(key, value) =>
                                setPluginActionField(action, key, value)
                              }
                            />
                          </div>
                        )}
                      </div>
                    );
                  })}
                  <div className="text-xs text-muted-foreground">
                    {t("automation.plugin_actions_hint")}
                  </div>
                </div>
              </>
            )}
          </SectionCard>
        )}

          </>
        ) : (
          <>
            <section
              className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-border/60 bg-card/30 px-3 py-2"
              data-testid="filter-preview-select-bar"
            >
              <div className="min-w-0 text-xs leading-relaxed text-muted-foreground">
                {selectedEntries.length > 0
                  ? t("automation.preview_selected_summary", {
                      count: selectedEntries.length,
                    })
                  : t("automation.preview_select_hint")}
              </div>
              <div className="flex shrink-0 items-center gap-1.5">
                {selectedEntries.length > 0 && (
                  <Button
                    size="sm"
                    variant="ghost"
                    isDisabled={preview.isPending}
                    onPress={() => {
                      setSelectedEntries([]);
                      setPreviewResult(null);
                    }}
                  >
                    {t("automation.preview_selected_clear")}
                  </Button>
                )}
                <Button
                  size="sm"
                  variant="secondary"
                  isDisabled={preview.isPending}
                  onPress={() =>
                    onEnterSelection?.({
                      payload: buildPayload(),
                      previewResult,
                      selectedEntries,
                    })
                  }
                >
                  <ListChecks className="size-3.5" />
                  {t("automation.preview_select_entries")}
                </Button>
              </div>
            </section>
            {preview.isPending ? (
          <section
            className="flex flex-col items-center rounded-2xl border border-border/60 bg-card/30 px-4 py-10 text-center shadow-nf-sm"
            data-testid="filter-preview-loading"
          >
            <LoaderCircle className="size-5 animate-spin text-muted-foreground" />
            <h3 className="mt-3 text-sm font-medium text-foreground">
              {t("automation.preview_running")}
            </h3>
            <p className="mt-1 max-w-xs text-xs leading-relaxed text-muted-foreground">
              {t("automation.preview_loading_hint")}
            </p>
          </section>
        ) : previewResult ? (
          <section
            className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
            data-testid="filter-preview-panel"
          >
            <div className="flex items-center gap-2 border-b border-border/50 px-4 py-3.5">
              <Eye className="size-4 shrink-0 text-muted-foreground" />
              <h3 className="min-w-0 flex-1 truncate text-sm font-semibold text-foreground">
                {t("automation.preview_panel_title")}
              </h3>
            </div>

            <div className="grid grid-cols-2 divide-x divide-border/50 border-b border-border/50">
              <div className="px-4 py-3">
                <div className="text-[11px] text-muted-foreground">
                  {hasPerEntryResults
                    ? t("automation.preview_selected_stat_scanned")
                    : t("automation.preview_stat_scanned")}
                </div>
                <div className="mt-0.5 text-2xl font-semibold tabular-nums tracking-tight text-foreground">
                  {previewResult.scanned}
                </div>
              </div>
              <div className="px-4 py-3">
                <div className="text-[11px] text-muted-foreground">
                  {t("automation.preview_stat_matched")}
                </div>
                <div className="mt-0.5 text-2xl font-semibold tabular-nums tracking-tight text-foreground">
                  {previewResult.matchedCount}
                </div>
              </div>
            </div>

            <div className="border-b border-border/50 px-4 py-2.5 text-xs text-muted-foreground">
              {hasPerEntryResults
                ? t("automation.preview_selected_summary_stats", {
                    count: previewResult.scanned,
                    matched: previewResult.matchedCount,
                  })
                : t("automation.preview_summary", {
                    scanned: previewResult.scanned,
                    matched: previewResult.matchedCount,
                  })}
            </div>

            <div className="border-b border-border/50 px-4 py-3">
              {previewResult.matchedCount === 0 ? (
                <p className="text-xs text-muted-foreground">
                  {t("automation.preview_empty", {
                    scanned: previewResult.scanned,
                  })}
                </p>
              ) : (
                <div className="flex flex-wrap items-center gap-1.5 text-[11px]">
                  {previewResult.muteCount > 0 && (
                    <span className="inline-flex items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 tabular-nums text-foreground">
                      {t("automation.preview_mute", {
                        count: previewResult.muteCount,
                      })}
                    </span>
                  )}
                  {(previewResult.foldCount ?? 0) > 0 && (
                    <span className="inline-flex items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 tabular-nums text-foreground">
                      {t("automation.preview_fold", {
                        count: previewResult.foldCount,
                      })}
                    </span>
                  )}
                  {previewResult.markReadCount > 0 && (
                    <span className="inline-flex items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 tabular-nums text-foreground">
                      {t("automation.preview_mark_read", {
                        count: previewResult.markReadCount,
                      })}
                    </span>
                  )}
                  {previewResult.starCount > 0 && (
                    <span className="inline-flex items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 tabular-nums text-foreground">
                      {t("automation.preview_star", {
                        count: previewResult.starCount,
                      })}
                    </span>
                  )}
                  {isView && (
                    <span className="text-muted-foreground">
                      {t("automation.preview_view_only")}
                    </span>
                  )}
                </div>
              )}
            </div>

            {(previewResult.aiSampleTotal ?? 0) > 0 && (
              <div className="border-b border-border/50 px-4 py-3">
                <div className="flex items-center justify-between gap-2">
                  <div className="flex min-w-0 items-center gap-1.5 text-xs font-medium text-foreground">
                    <Sparkles className="size-3.5 shrink-0 text-muted-foreground" />
                    {t("automation.preview_ai_title")}
                  </div>
                  <Button
                    size="sm"
                    variant="ghost"
                    className="shrink-0"
                    isDisabled={clearJudgements.isPending}
                    onPress={() => setClearConfirmOpen(true)}
                    data-testid="filter-preview-clear-judgements"
                  >
                    {clearJudgements.isPending ? (
                      <LoaderCircle className="size-3.5 animate-spin" />
                    ) : (
                      <Trash2 className="size-3.5" />
                    )}
                    {clearJudgements.isPending
                      ? t("automation.preview_cache_clearing")
                      : t("automation.preview_cache_clear")}
                  </Button>
                </div>
                <div className="mt-1 text-xs tabular-nums text-foreground">
                  {t("automation.preview_ai_samples", {
                    judged: previewResult.aiJudged ?? 0,
                    total: previewResult.aiSampleTotal ?? 0,
                    new: previewResult.aiNew ?? 0,
                    cached: previewResult.aiCached ?? 0,
                    unjudged: previewResult.aiUnjudged ?? 0,
                  })}
                </div>
                {cacheFeedback && (
                  <div
                    role="status"
                    data-testid="filter-preview-cache-feedback"
                    className={
                      cacheFeedback.kind === "error"
                        ? "mt-1.5 text-[11px] font-medium text-danger"
                        : "mt-1.5 text-[11px] font-medium text-success"
                    }
                  >
                    {cacheFeedback.text}
                  </div>
                )}
                {(previewResult.aiSkipReasons ?? []).length > 0 && (
                  <div className="mt-2">
                    <div className="text-[11px] text-muted-foreground">
                      {t("automation.preview_ai_reasons")}
                    </div>
                    <ul className="mt-1 list-disc space-y-0.5 pl-4 text-[11px] leading-relaxed text-muted-foreground">
                      {(previewResult.aiSkipReasons ?? []).map((reason, index) => (
                        <li key={index}>{reason}</li>
                      ))}
                    </ul>
                  </div>
                )}
              </div>
            )}

            {hasPerEntryResults ? (
              <div className="px-4 py-3" data-testid="filter-preview-results">
                <div className="flex items-baseline justify-between gap-2">
                  <h4 className="text-xs font-medium text-foreground">
                    {t("automation.preview_selected_title")}
                  </h4>
                  <span className="shrink-0 text-[11px] tabular-nums text-muted-foreground">
                    {t("automation.preview_selected_count", {
                      count: previewResult.results?.length ?? 0,
                    })}
                  </span>
                </div>
                <ul className="mt-2 space-y-2">
                  {(previewResult.results ?? []).map((item) => {
                    const outOfScope = item.inScope === false;
                    const matched = !outOfScope && item.matched !== false;
                    const reasons = outOfScope ? [] : item.matchedConditions ?? [];
                    const actionText = matched
                      ? describeActions(item.actions, t)
                      : "";
                    return (
                      <li
                        key={item.id}
                        className="rounded-[var(--radius)] border border-border/50 bg-background/40 px-3 py-2"
                      >
                        <div className="flex items-start gap-2">
                          <span
                            className={
                              outOfScope
                                ? "mt-px shrink-0 rounded-full border border-dashed border-border/70 px-2 py-0.5 text-[11px] text-muted-foreground"
                                : matched
                                  ? "mt-px shrink-0 rounded-full border border-primary/30 bg-primary/10 px-2 py-0.5 text-[11px] font-medium text-primary"
                                  : "mt-px shrink-0 rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 text-[11px] text-muted-foreground"
                            }
                          >
                            {outOfScope
                              ? t("automation.preview_status_out_of_scope")
                              : matched
                                ? t("automation.preview_status_matched")
                                : t("automation.preview_status_unmatched")}
                          </span>
                          <div className="min-w-0 flex-1">
                            <div className="truncate text-sm font-medium text-foreground">
                              {item.title || t("automation.preview_untitled")}
                            </div>
                            <div className="mt-0.5 truncate text-[11px] text-muted-foreground">
                              {item.feedTitle}
                            </div>
                          </div>
                        </div>
                        {outOfScope ? (
                          <p className="mt-1.5 text-[11px] leading-relaxed text-muted-foreground">
                            {t("automation.preview_out_of_scope_hint")}
                          </p>
                        ) : matched ? (
                          <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
                            {reasons.length > 0 && (
                              <>
                                <span className="text-[11px] text-muted-foreground">
                                  {t("automation.preview_reason_label")}
                                </span>
                                {reasons.map((condition, index) => (
                                  <span
                                    key={index}
                                    className="inline-flex max-w-full items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 text-[11px] text-foreground/80"
                                  >
                                    <span className="truncate">
                                      {describeConditions([condition], t)}
                                    </span>
                                  </span>
                                ))}
                              </>
                            )}
                            <span className="text-[11px] text-muted-foreground">
                              {t("automation.preview_action_label")}
                            </span>
                            <span className="inline-flex max-w-full items-center rounded-full border border-primary/30 bg-primary/10 px-2 py-0.5 text-[11px] font-medium text-primary">
                              <span className="truncate">
                                {actionText ||
                                  (isView
                                    ? t("automation.preview_view_only")
                                    : t("automation.preview_no_actions"))}
                              </span>
                            </span>
                          </div>
                        ) : null}
                      </li>
                    );
                  })}
                </ul>
              </div>
            ) : (
            <div className="px-4 py-3">
              <div className="flex items-baseline justify-between gap-2">
                <h4 className="text-xs font-medium text-foreground">
                  {t("automation.preview_matches_title")}
                </h4>
                <span className="shrink-0 text-[11px] tabular-nums text-muted-foreground">
                  {t("automation.preview_matches_count", {
                    shown: previewResult.matched.length,
                    total: previewResult.matchedCount,
                  })}
                </span>
              </div>
              {previewResult.matched.length === 0 ? (
                <p className="mt-2 text-xs text-muted-foreground">
                  {t("automation.preview_empty", {
                    scanned: previewResult.scanned,
                  })}
                </p>
              ) : (
                <ul className="mt-2 space-y-2">
                  {previewResult.matched.map((item) => {
                    const reasons = item.matchedConditions ?? [];
                    const actionText = describeActions(item.actions, t);
                    const hasActions = actionText.length > 0;
                    return (
                      <li
                        key={item.id}
                        className="rounded-[var(--radius)] border border-border/50 bg-background/40 px-3 py-2"
                      >
                        <div className="truncate text-sm font-medium text-foreground">
                          {item.title || t("automation.preview_untitled")}
                        </div>
                        <div className="mt-0.5 truncate text-[11px] text-muted-foreground">
                          {item.feedTitle}
                        </div>
                        {(reasons.length > 0 || hasActions) && (
                          <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
                            {reasons.length > 0 && (
                              <>
                                <span className="text-[11px] text-muted-foreground">
                                  {t("automation.preview_reason_label")}
                                </span>
                                {reasons.map((condition, index) => (
                                  <span
                                    key={index}
                                    className="inline-flex max-w-full items-center rounded-full border border-border/60 bg-secondary/40 px-2 py-0.5 text-[11px] text-foreground/80"
                                  >
                                    <span className="truncate">
                                      {describeConditions([condition], t)}
                                    </span>
                                  </span>
                                ))}
                              </>
                            )}
                            {hasActions && (
                              <>
                                <span className="text-[11px] text-muted-foreground">
                                  {t("automation.preview_action_label")}
                                </span>
                                <span className="inline-flex max-w-full items-center rounded-full border border-primary/30 bg-primary/10 px-2 py-0.5 text-[11px] font-medium text-primary">
                                  <span className="truncate">{actionText}</span>
                                </span>
                              </>
                            )}
                          </div>
                        )}
                      </li>
                    );
                  })}
                </ul>
              )}
            </div>
            )}
          </section>
        ) : (
          <section className="flex flex-col items-center rounded-2xl border border-dashed border-border/70 bg-card/20 px-4 py-10 text-center">
            <span className="flex size-9 items-center justify-center rounded-full bg-secondary/60 text-muted-foreground">
              <Eye className="size-4" />
            </span>
            <h3 className="mt-3 text-sm font-medium text-foreground">
              {t("automation.preview_tab_empty_title")}
            </h3>
            <p className="mt-1 max-w-xs text-xs leading-relaxed text-muted-foreground">
              {t("automation.preview_tab_empty_desc")}
            </p>
            <div className="mt-4 flex flex-wrap items-center justify-center gap-2">
              <Button
                size="sm"
                variant="secondary"
                isDisabled={preview.isPending}
                onPress={handlePreview}
              >
                <Eye className="size-3.5" />
                {preview.isPending
                  ? t("automation.preview_running")
                  : t("automation.preview")}
              </Button>
              <Button
                size="sm"
                variant="ghost"
                className="rounded-[var(--radius)] border border-border"
                isDisabled={preview.isPending}
                onPress={() =>
                  onEnterSelection?.({
                    payload: buildPayload(),
                    previewResult,
                    selectedEntries,
                  })
                }
              >
                <ListChecks className="size-3.5" />
                {t("automation.preview_select_entries_action")}
              </Button>
            </div>
          </section>
            )}
          </>
        )}

        {(validationError || saveError || preview.isError) && (
          <div className="rounded-[var(--radius)] border border-destructive/30 bg-destructive/10 px-3 py-2 text-xs text-destructive">
            {validationError ??
              saveError ??
              (preview.isError ? t("automation.preview_failed") : null)}
          </div>
        )}
      </div>

      {/* 底部常驻操作区 */}
      <div className="flex flex-wrap items-center gap-2 border-t border-border/60 bg-card/30 px-4 py-3 sm:px-5">
        <Button
          size="sm"
          variant="secondary"
          className="flex-1 justify-center sm:flex-none sm:min-w-[7.5rem]"
          isDisabled={preview.isPending}
          onPress={handlePreview}
        >
          <Eye className="size-3.5" />
          {preview.isPending
            ? t("automation.preview_running")
            : previewResult
              ? t("automation.preview_again")
              : t("automation.preview")}
        </Button>
        <div className="hidden flex-1 sm:block" />
        <div className="flex w-full items-center justify-end gap-2 sm:w-auto">
          {/* 56-14：插件往底栏加的按钮（这个挂点没有贡献就不占位）。
              点击先走 beforeInvoke 保存这份草稿：新建规则时还没 id，直接推就是一条
              「没有规则的推送」；保存成功才继续调用，返回的新 id 补进 selection。 */}
          <PluginSlot
            surface="filter.editor.footer"
            variant="toolbar"
            selection={filterSelection(filterId)}
            beforeInvoke={async () => filterSelection(await saveDraft())}
          />
          <Button size="sm" variant="ghost" onPress={onCancel}>
            {t("automation.cancel")}
          </Button>
          <Button size="sm" variant="primary" isDisabled={saving} onPress={handleSubmit}>
            {saving ? t("automation.saving") : t("automation.save")}
          </Button>
        </div>
      </div>

      {/* 清除 AI 判定缓存：危险操作先确认，成功后在上方 AI 判定块里显示「已清除 N 条」 */}
      <AlertDialog>
        <Button className="hidden" aria-hidden />
        <AlertDialog.Backdrop
          isOpen={clearConfirmOpen}
          onOpenChange={(open) => !open && setClearConfirmOpen(false)}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog className="max-w-md">
              <AlertDialog.Header>
                <AlertDialog.Heading>
                  {t("automation.preview_cache_confirm_title")}
                </AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>
                <div className="text-sm leading-relaxed text-muted-foreground">
                  {t("automation.preview_cache_confirm_desc")}
                </div>
              </AlertDialog.Body>
              <AlertDialog.Footer>
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={clearJudgements.isPending}
                  onPress={() => setClearConfirmOpen(false)}
                >
                  {t("actions.cancel")}
                </Button>
                <Button
                  size="sm"
                  variant="danger"
                  isDisabled={clearJudgements.isPending}
                  onPress={handleClearJudgements}
                  data-testid="filter-preview-clear-judgements-confirm"
                >
                  {clearJudgements.isPending ? (
                    <LoaderCircle className="size-3.5 animate-spin" />
                  ) : (
                    <Trash2 className="size-3.5" />
                  )}
                  {t("automation.preview_cache_confirm_action")}
                </Button>
              </AlertDialog.Footer>
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </div>
  );
}
