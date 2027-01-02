import { useMemo, type ReactNode } from "react";
import {
  Alert,
  Avatar,
  Button,
  Chip,
  EmptyState,
  Input,
  Radio,
  RadioGroup,
  SearchField,
  Separator,
  Skeleton,
  Spinner,
  TextArea,
} from "@heroui/react";
import { cn } from "@/lib/utils";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { Select } from "@/components/ui/select";
import { PluginIcon } from "./icons";
import {
  asFiniteNumber,
  asRecord,
  asString,
  isSafeImageSrc,
  resolveText,
  type AlertTone,
  type ChipTone,
  type ComponentNode,
  type RowActionStyle,
  type TextContext,
} from "./areas";

/**
 * K0 · F1 组件库（`sdk/plugin/components.go` 的前端实现）。
 *
 * 两条硬规矩在这里落地：
 *   - **不传 HTML**：组件树里所有字符串都当纯文本渲染（React 默认转义），
 *     没有 dangerouslySetInnerHTML、没有 eval、插件传什么都不执行。
 *   - **图片不直连外网**：`image.src` / `list-item.avatar` 只认宿主相对路径
 *     （`/api/plugins/…`）或 `data:image/…;base64`，否则整块不渲染（不画破图）。
 *
 * 白名单之外的组件名一律渲染成 null：后端 `ValidateComponentTree` 已经拦过一遍，
 * 前端再守一次是因为 http 插件是第三方写的，宿主不能指望对方守规矩。
 */

/** 组件树规模上限（与 SDK `maxComponentNodes` / `maxComponentDepth` 同口径）。 */
const MAX_NODES = 200;
const MAX_DEPTH = 8;
const MAX_SKELETON_ROWS = 10;

export interface SelectLikeOption {
  value: string;
  label: string;
}

/** 已解析好文案的行内动作（数据源列表用；文案解析在调用方做）。 */
export interface ResolvedRowAction {
  id: string;
  label: string;
  icon?: string;
  style: RowActionStyle;
  /** 点了要先确认（宿主弹确认框，文案已解析） */
  confirm?: string;
  disabled?: boolean;
  /** 进行中：宿主画 spinner，不画图标（插件声明的 pending 图标不生效）。 */
  pending?: boolean;
}

function chipColor(tone: ChipTone | undefined): "default" | "accent" | "success" | "warning" | "danger" {
  switch (tone) {
    case "info":
      return "accent";
    case "success":
      return "success";
    case "warning":
      return "warning";
    case "danger":
      return "danger";
    default:
      return "default";
  }
}

function alertStatus(tone: AlertTone | undefined): "default" | "accent" | "success" | "warning" | "danger" {
  switch (tone) {
    case "success":
      return "success";
    case "warning":
      return "warning";
    case "danger":
      return "danger";
    case "info":
      return "accent";
    default:
      return "default";
  }
}

function parseTone<T extends string>(value: unknown, allowed: readonly T[]): T | undefined {
  const raw = asString(value);
  return raw && (allowed as readonly string[]).includes(raw) ? (raw as T) : undefined;
}

const CHIP_TONES = ["neutral", "info", "success", "warning", "danger"] as const;
const ALERT_TONES = ["info", "success", "warning", "danger"] as const;

/** `options` 两种写法都认：`["a","b"]` 或 `[{value,label}]`。 */
function parseOptions(raw: unknown, ctx: TextContext): SelectLikeOption[] {
  if (!Array.isArray(raw)) return [];
  const out: SelectLikeOption[] = [];
  for (const item of raw) {
    if (typeof item === "string") {
      if (item) out.push({ value: item, label: item });
      continue;
    }
    const record = asRecord(item);
    if (!record) continue;
    const value = asString(record.value) ?? asString(record.id);
    if (!value) continue;
    out.push({ value, label: resolveText(record.label ?? value, ctx) });
  }
  return out;
}

/** 行内动作风格 → HeroUI Button 变体（`default` 沿用 K0 的 ghost）。 */
function rowActionVariant(style: RowActionStyle): "primary" | "danger" | "secondary" | "ghost" {
  switch (style) {
    case "primary":
      return "primary";
    case "danger":
      return "danger";
    case "secondary":
      return "secondary";
    default:
      return "ghost";
  }
}

/**
 * 行文案取值：`item.props` 可以用 `descriptionProp` / `badgeProp` 间接指定行 props 里的键名
 * （行 props 本身用通用名）；取不到就回落同名直接键。
 */
export function pickRowText(
  props: Record<string, unknown>,
  key: string,
  ctx: TextContext,
): string {
  const alias = asString(props[`${key}Prop`]);
  const raw = alias !== undefined && props[alias] !== undefined ? props[alias] : props[key];
  return resolveText(raw, ctx);
}

/** 一行 list-item（头像 + 标题 + 副标题 + 徽标 + 行内按钮）。数据源列表与静态列表共用。 */
export function ListItemView({
  title,
  subtitle,
  description,
  avatar,
  avatarText,
  badge,
  badgeTone,
  badgeVariant,
  variant,
  actions,
  onAction,
  pluginId,
  className,
}: {
  title: string;
  subtitle?: string;
  /** 第三行简介（普通行与卡片行都画；K0 插件不传这个键，所以 K0 行不变） */
  description?: string;
  avatar?: string;
  /** 没有头像图时画首字母块（取副标题首字母，没有副标题取标题） */
  avatarText?: boolean;
  badge?: string;
  badgeTone?: ChipTone;
  /** `default` = 不带色调的默认 Chip */
  badgeVariant?: "default";
  /** `card` = 卡片行（首字母块 + 标题/徽标 + 副标题 + 简介 + 行内按钮） */
  variant?: "card";
  actions?: ResolvedRowAction[];
  onAction?: (action: ResolvedRowAction) => void;
  /** 所属插件 id：包内资产图标必需；来自 TextContext.plugin */
  pluginId?: string;
  className?: string;
}) {
  // 头像不合法（外网直连 / 脚本协议）就当没有：宁可少画一个头像，也不让插件借浏览器发请求
  const safeAvatar = isSafeImageSrc(avatar) ? avatar : undefined;
  const card = variant === "card";
  const plainBadge = card || badgeVariant === "default";

  if (card) {
    const initial = (subtitle || title || "?").slice(0, 1);
    return (
      <div
        className={cn(
          "flex items-start gap-3 rounded-xl border border-border/60 bg-card/40 p-3 transition-colors hover:border-primary/40",
          className,
        )}
        data-slot="plugin-list-item"
      >
        {safeAvatar ? (
          <Avatar className="size-9 shrink-0">
            <Avatar.Image src={safeAvatar} alt="" />
            <Avatar.Fallback />
          </Avatar>
        ) : (
          avatarText && (
            <span
              aria-hidden
              className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-sm font-semibold uppercase text-primary"
            >
              {initial}
            </span>
          )
        )}
        <div className="min-w-0 flex-1">
          <div className="flex flex-wrap items-center gap-1.5">
            <span className="truncate text-sm font-medium text-foreground">{title}</span>
            {badge && <Chip size="sm">{badge}</Chip>}
          </div>
          {subtitle && <div className="truncate text-xs text-muted-foreground">{subtitle}</div>}
          {description && (
            <div className="mt-1 line-clamp-2 text-xs leading-relaxed text-muted-foreground">
              {description}
            </div>
          )}
        </div>
        {actions &&
          actions.length > 0 &&
          actions.map((action) => (
            <Button
              key={action.id}
              size="sm"
              variant={rowActionVariant(action.style)}
              isDisabled={action.disabled}
              onPress={() => onAction?.(action)}
              className="shrink-0"
            >
              {action.pending ? (
                <Spinner size="sm" />
              ) : (
                action.icon && (
                  <PluginIcon name={action.icon} pluginId={pluginId} className="size-4" />
                )
              )}
              {action.label}
            </Button>
          ))}
      </div>
    );
  }

  return (
    <div
      className={cn(
        "flex min-w-0 items-center gap-3 px-1 py-2",
        className,
      )}
      data-slot="plugin-list-item"
    >
      {safeAvatar && (
        <Avatar className="size-8 shrink-0">
          <Avatar.Image src={safeAvatar} alt="" />
          <Avatar.Fallback />
        </Avatar>
      )}
      {!safeAvatar && avatarText && (
        <span
          aria-hidden
          className="flex size-8 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-sm font-semibold uppercase text-primary"
        >
          {(subtitle || title || "?").slice(0, 1)}
        </span>
      )}
      <div className="min-w-0 flex-1">
        <div className="flex min-w-0 items-center gap-2">
          <p className="truncate text-sm text-foreground">{title}</p>
          {badge && plainBadge ? (
            <Chip size="sm" className="shrink-0">
              {badge}
            </Chip>
          ) : (
            badge && (
            <Chip color={chipColor(badgeTone)} size="sm" variant="soft" className="shrink-0">
              {badge}
            </Chip>
            )
          )}
        </div>
        {subtitle && (
          <p className="truncate text-xs text-muted-foreground">{subtitle}</p>
        )}
        {description && (
          <p className="mt-1 line-clamp-2 text-xs leading-relaxed text-muted-foreground">
            {description}
          </p>
        )}
      </div>
      {actions && actions.length > 0 && (
        <div className="flex shrink-0 items-center gap-1">
          {actions.map((action) => (
            <Button
              key={action.id}
              size="sm"
              variant={rowActionVariant(action.style)}
              isDisabled={action.disabled}
              onPress={() => onAction?.(action)}
              aria-label={action.label}
            >
              {action.pending ? (
                <Spinner size="sm" />
              ) : (
                action.icon && (
                  <PluginIcon name={action.icon} pluginId={pluginId} className="size-3.5" />
                )
              )}
              {action.label}
            </Button>
          ))}
        </div>
      )}
    </div>
  );
}

interface FieldRenderProps {
  props: Record<string, unknown>;
  ctx: TextContext;
  values: Record<string, string>;
  onFieldChange?: (key: string, value: string) => void;
  onFieldAction?: (action: string, values: Record<string, string>) => void;
  pending?: boolean;
}

/** 12 类字段（`field` 节点，props.type 选类型）。 */
function ComponentField({
  props,
  ctx,
  values,
  onFieldChange,
  onFieldAction,
  pending = false,
}: FieldRenderProps) {
  const type = asString(props.type) ?? "text";
  const key = asString(props.key) ?? "";
  const label = resolveText(props.label, ctx);
  const help = resolveText(props.help, ctx);
  const placeholder = resolveText(props.placeholder, ctx);
  const value = values[key] ?? resolveText(props.value, ctx);
  const required = props.required === true;
  const readOnly = !onFieldChange || !key;
  const set = (next: string) => {
    if (!readOnly) onFieldChange?.(key, next);
  };

  if (type === "divider") return <Separator className="my-2" />;

  if (type === "label") {
    return (
      <div className="space-y-0.5 py-1">
        <p className="text-sm font-medium text-foreground">{label}</p>
        {help && <p className="text-xs text-muted-foreground">{help}</p>}
      </div>
    );
  }

  if (type === "action") {
    const action = asString(props.action) ?? "";
    return (
      <div className="py-1">
        <Button
          size="sm"
          variant="secondary"
          isDisabled={!action || pending}
          onPress={() => action && onFieldAction?.(action, values)}
        >
          {label || action}
        </Button>
        {help && <p className="mt-1 text-xs text-muted-foreground">{help}</p>}
      </div>
    );
  }

  const labelNode = (
    <span className="text-xs text-muted-foreground">
      {label}
      {required && (
        <span className="ml-0.5 text-destructive" aria-hidden="true">
          *
        </span>
      )}
    </span>
  );

  if (type === "switch") {
    return (
      <div className="flex items-center justify-between gap-3 py-1">
        <div className="min-w-0">
          {labelNode}
          {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
        </div>
        <HeroSwitch
          isSelected={value === "true"}
          isDisabled={readOnly}
          onChange={(next) => set(next ? "true" : "false")}
          aria-label={label || key}
        />
      </div>
    );
  }

  if (type === "select") {
    return (
      <div className="space-y-1 py-1">
        {labelNode}
        <Select
          ariaLabel={label || key}
          value={value}
          onChange={(next) => set(next)}
          options={parseOptions(props.options, ctx)}
          placeholder={placeholder}
          className={cn(readOnly && "pointer-events-none opacity-60")}
        />
        {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
      </div>
    );
  }

  if (type === "radio") {
    const options = parseOptions(props.options, ctx);
    return (
      <div className="space-y-1 py-1">
        {labelNode}
        <RadioGroup
          value={value}
          onChange={(next: string) => set(next)}
          aria-label={label || key}
          isDisabled={readOnly}
          className="flex flex-col gap-1"
        >
          {options.map((option) => (
            <Radio key={option.value} value={option.value}>
              <Radio.Control>
                <Radio.Indicator />
              </Radio.Control>
              <Radio.Content>{option.label}</Radio.Content>
            </Radio>
          ))}
        </RadioGroup>
        {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
      </div>
    );
  }

  if (type === "textarea") {
    return (
      <div className="space-y-1 py-1">
        {labelNode}
        <TextArea
          value={value}
          onChange={(event) => set(event.target.value)}
          placeholder={placeholder}
          aria-label={label || key}
          rows={asFiniteNumber(props.rows) ?? 3}
          className="w-full border border-border bg-background text-sm text-foreground"
        />
        {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
      </div>
    );
  }

  // text / url / number / password / credential：同一个输入框，type 各不相同
  const inputType =
    type === "password" || type === "credential"
      ? "password"
      : type === "number"
        ? "number"
        : type === "url"
          ? "url"
          : "text";
  return (
    <div className="space-y-1 py-1">
      {labelNode}
      <Input
        type={inputType}
        value={value}
        onChange={(event) => set(event.target.value)}
        placeholder={placeholder}
        aria-label={label || key}
        disabled={readOnly}
        className="h-9 w-full border border-border bg-background text-sm text-foreground"
      />
      {help && <p className="text-[11px] text-muted-foreground/70">{help}</p>}
    </div>
  );
}

export interface ComponentTreeProps {
  nodes: ComponentNode[] | undefined;
  ctx: TextContext;
  /** `field` / `search` 节点的值容器（受控）；不传就只读展示 */
  values?: Record<string, string>;
  onFieldChange?: (key: string, value: string) => void;
  /** `field(type=action)` 被按下：带当前值容器交给调用方去 invoke */
  onFieldAction?: (action: string, values: Record<string, string>) => void;
  pending?: boolean;
  className?: string;
}

/** 组件树里第一个 `search` 节点的 key（用来给同一棵树的 `list` 做本地过滤）。 */
function firstSearchKey(nodes: ComponentNode[] | undefined): string | undefined {
  for (const node of nodes ?? []) {
    if (node.type !== "search") continue;
    const key = asString(node.props?.key);
    if (key) return key;
  }
  return undefined;
}

/**
 * 渲染一棵声明式组件树（模态框正文 / 页脚等）。
 *
 * `search` 节点的值收进 `values[key]`；同一棵树里的 `list` 按这个值做**本地**过滤
 * （模态框正文是静态声明的，宿主没有可调的动作；真正的异步搜索走 `DataSource`）。
 */
export function ComponentTree({
  nodes,
  ctx,
  values = {},
  onFieldChange,
  onFieldAction,
  pending = false,
  className,
}: ComponentTreeProps) {
  const filterKey = useMemo(() => firstSearchKey(nodes), [nodes]);
  const filter = filterKey ? (values[filterKey] ?? "").trim().toLowerCase() : "";
  if (!nodes || nodes.length === 0) return null;
  return (
    <div className={cn("space-y-2", className)} data-slot="plugin-component-tree">
      {nodes.map((node, index) => (
        <ComponentNodeView
          key={`${node.type}-${index}`}
          node={node}
          ctx={ctx}
          values={values}
          onFieldChange={onFieldChange}
          onFieldAction={onFieldAction}
          pending={pending}
          filter={filter}
          depth={1}
          budget={{ count: 0 }}
        />
      ))}
    </div>
  );
}

interface NodeViewProps {
  node: ComponentNode;
  ctx: TextContext;
  values: Record<string, string>;
  onFieldChange?: (key: string, value: string) => void;
  onFieldAction?: (action: string, values: Record<string, string>) => void;
  pending: boolean;
  filter: string;
  depth: number;
  budget: { count: number };
}

function ComponentNodeView({
  node,
  ctx,
  values,
  onFieldChange,
  onFieldAction,
  pending,
  filter,
  depth,
  budget,
}: NodeViewProps): ReactNode {
  // 规模上限：插件给再大的树也只画前 MAX_NODES 个节点 / MAX_DEPTH 层
  if (depth > MAX_DEPTH) return null;
  // eslint-disable-next-line react-hooks/immutability -- 渲染预算计数器：根节点每次渲染新建一个、只在渲染期自增，不跨帧、不进 state
  budget.count += 1;
  if (budget.count > MAX_NODES) return null;

  const props = node.props ?? {};
  switch (node.type) {
    case "field":
      return (
        <ComponentField
          props={props}
          ctx={ctx}
          values={values}
          onFieldChange={onFieldChange}
          onFieldAction={onFieldAction}
          pending={pending}
        />
      );

    case "search": {
      const key = asString(props.key) ?? "";
      return (
        <SearchField
          value={values[key] ?? ""}
          onChange={(next: string) => onFieldChange?.(key, next)}
          className="w-full"
          aria-label={resolveText(props.placeholder, ctx) || key}
        >
          <SearchField.Group>
            <SearchField.SearchIcon />
            <SearchField.Input placeholder={resolveText(props.placeholder, ctx)} />
            <SearchField.ClearButton />
          </SearchField.Group>
        </SearchField>
      );
    }

    case "list": {
      const children = (node.children ?? []).filter((child) => child.type === "list-item");
      const items = children.filter((child) => {
        if (!filter) return true;
        const title = resolveText(child.props?.title, ctx).toLowerCase();
        const subtitle = resolveText(child.props?.subtitle, ctx).toLowerCase();
        return title.includes(filter) || subtitle.includes(filter);
      });
      if (items.length === 0) return null;
      return (
        <ul className="divide-y divide-border/50" data-slot="plugin-list">
          {items.map((child, index) => (
            <li key={`list-item-${index}`}>
              <ComponentNodeView
                node={child}
                ctx={ctx}
                values={values}
                onFieldChange={onFieldChange}
                onFieldAction={onFieldAction}
                pending={pending}
                filter=""
                depth={depth + 1}
                budget={budget}
              />
            </li>
          ))}
        </ul>
      );
    }

    case "list-item":
      return (
        <ListItemView
          title={resolveText(props.title, ctx)}
          subtitle={resolveText(props.subtitle, ctx) || undefined}
          description={pickRowText(props, "description", ctx) || undefined}
          avatar={asString(props.avatar)}
          avatarText={props.avatarText === true}
          badge={pickRowText(props, "badge", ctx) || undefined}
          badgeTone={parseTone<ChipTone>(props.badgeTone, CHIP_TONES)}
          badgeVariant={asString(props.badgeVariant) === "default" ? "default" : undefined}
          variant={asString(props.variant) === "card" ? "card" : undefined}
          pluginId={ctx.plugin}
        />
      );

    case "image": {
      const src = props.src;
      if (!isSafeImageSrc(src)) return null;
      return (
        <img
          src={src}
          alt={resolveText(props.alt, ctx)}
          loading="lazy"
          className="max-h-64 w-full rounded-lg object-contain"
          data-slot="plugin-image"
        />
      );
    }

    case "skeleton": {
      const rows = Math.min(
        MAX_SKELETON_ROWS,
        Math.max(1, asFiniteNumber(props.rows) ?? 3),
      );
      return (
        <div className="space-y-2" data-slot="plugin-skeleton">
          {Array.from({ length: rows }, (_, index) => (
            <Skeleton key={index} className="h-4 w-full rounded" />
          ))}
        </div>
      );
    }

    case "empty": {
      const title = resolveText(props.title, ctx);
      const description = resolveText(props.description, ctx);
      const icon = asString(props.icon);
      return (
        <EmptyState data-slot="plugin-empty">
          <div className="flex flex-col items-center gap-1 py-6 text-center">
            {icon && (
              <PluginIcon name={icon} pluginId={ctx.plugin} className="size-6 text-muted-foreground" />
            )}
            {title && <p className="text-sm font-medium text-foreground">{title}</p>}
            {description && (
              <p className="text-xs text-muted-foreground">{description}</p>
            )}
          </div>
        </EmptyState>
      );
    }

    case "alert": {
      const title = resolveText(props.title, ctx);
      const description = resolveText(props.description, ctx);
      return (
        <Alert status={alertStatus(parseTone<AlertTone>(props.tone, ALERT_TONES))}>
          <Alert.Indicator />
          <Alert.Content>
            {title && <Alert.Title>{title}</Alert.Title>}
            {description && <Alert.Description>{description}</Alert.Description>}
          </Alert.Content>
        </Alert>
      );
    }

    case "spinner": {
      const label = resolveText(props.label, ctx);
      return (
        <div className="flex items-center gap-2 py-2" role="status" data-slot="plugin-spinner">
          <Spinner size="sm" color="accent" />
          {label && <span className="text-xs text-muted-foreground">{label}</span>}
        </div>
      );
    }

    case "chip": {
      const text = resolveText(props.text, ctx);
      if (!text) return null;
      return (
        <Chip
          color={chipColor(parseTone<ChipTone>(props.tone, CHIP_TONES))}
          size="sm"
          variant="soft"
        >
          {text}
        </Chip>
      );
    }

    default:
      // 白名单之外：什么都不画（后端已拦一遍，前端不替插件兜底）
      return null;
  }
}
