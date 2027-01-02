import { useEffect, useRef, useState } from "react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { Alert, Button } from "@heroui/react";
import { invokePluginAction, savePluginCredential } from "./api";
import { copyToClipboard, showToast } from "@/stores/toast-store";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import { writeOrDownload } from "./useInvokePluginAction";
import { dispatchPluginResultNavigate } from "./plugin-navigate-host";
import { normalizePluginErrorCode, type PluginErrorCode } from "./action-error-codes";
import { isSafeHref, isSafeImageSrc, parsePageModalSpec } from "./areas";
import type {
  ActionResponse,
  DiffBlock,
  HostOp,
  PluginInvokeResult,
  PreviewRow,
  QrPoll,
  QrPollResult,
  ReviewRow,
} from "./types";
import { isQrPollingTerminal, isQrStatusMap, normalizeQrStatus } from "./qr-status";

/**
 * 契约 v2 §4.2 动作结果渲染。
 *
 * 后端把插件的 InvokeResult 原样透传（kind + payload）。这里按 kind 分派到对应视图：
 *   toast   → 仅弹一条提示（不占版面）
 *   inline  → 一行文字（成功/失败/信息）
 *   dialog  → 弹窗（danger 用红标题）
 *   qr      → 二维码图片 + 轮询状态
 *   preview → 表格（label/before/after）+ 可选 diff 块
 *   review  → 逐行 merge/skip，收集 decisions 后带 `params:{decisions}` 回调 submitAction
 *   hostOps → 展示宿主执行回执 {ok,applied,errors}
 *   files   → 文件清单 + 写入导出目录/浏览器下载
 *
 * 安全铁律：**不执行插件返回的 HTML/JS**。所有字符串都当纯文本渲染（React 默认转义），
 * 不 dangerouslySetInnerHTML、不 eval。
 *
 * 未知 kind（K0 · F1 第 7 条）：**不再降级成 JSON 文本** —— 那等于把插件的内部结构
 * 原样摊给用户。现在宿主只渲染自己的错误态：「插件返回了宿主不认识的结果类型 <kind>」，
 * 插件的 payload 一个字都不画。
 */

/** 把一次 invoke 的返回归一成 ActionResponse（含旧动作兜底与未知 kind 回退）。 */
export function parseActionResult(result: PluginInvokeResult): ActionResponse {
  const kind = result.kind ?? "";
  const payload = (result.payload ?? {}) as Record<string, unknown>;
  const message = result.message ?? "";
  // 结构化错误码：认不出的码归一为 undefined，结果里不带引导条。
  const errorCode = normalizePluginErrorCode(result.errorCode);
  const codeField = errorCode ? { errorCode } : {};

  switch (kind) {
    case "toast":
      return { kind: "toast", message: strOr(payload.message, message), level: levelOf(payload.level), ...codeField };
    case "inline":
      return { kind: "inline", message: strOr(payload.message, message), level: levelOf(payload.level), ...codeField };
    case "dialog":
      return {
        kind: "dialog",
        title: strOr(payload.title, ""),
        body: strOr(payload.body, message),
        danger: payload.danger === true,
        copy: optStr(payload.copy),
        ...codeField,
      };
    case "pageModal": {
      const spec = parsePageModalSpec(payload);
      if (!spec) return { kind: "unknown", kindName: kind };
      return { kind: "pageModal", ...spec, ...codeField };
    }
    case "qr":
      return {
        kind: "qr",
        // 契约 v2 §4.4 用 image；旧动作可能仍给 url，回退兼容。
        image: strOr(payload.image, strOr(payload.url, "")),
        expiresAt: typeof payload.expiresAt === "number" ? payload.expiresAt : undefined,
        poll: (payload.poll as QrPoll) ?? { actionId: "" },
        statusMap: isQrStatusMap(payload.statusMap) ? payload.statusMap : undefined,
        message: optStr(payload.message),
        redirect: optStr(payload.redirect),
        ...codeField,
      };
    case "preview":
      return {
        kind: "preview",
        title: optStr(payload.title),
        rows: Array.isArray(payload.rows) ? (payload.rows as PreviewRow[]) : [],
        diff: Array.isArray(payload.diff) ? (payload.diff as DiffBlock[]) : undefined,
        ...codeField,
      };
    case "review":
      return {
        kind: "review",
        title: optStr(payload.title),
        rows: Array.isArray(payload.rows) ? (payload.rows as ReviewRow[]) : [],
        submitAction: payload.submitAction as Extract<ActionResponse, { kind: "review" }>["submitAction"],
        ...codeField,
      };
    case "hostOps":
      return {
        kind: "hostOps",
        ops: Array.isArray(payload.ops) ? (payload.ops as HostOp[]) : undefined,
        ok: typeof payload.ok === "boolean" ? payload.ok : undefined,
        applied: typeof payload.applied === "number" ? payload.applied : undefined,
        errors: Array.isArray(payload.errors) ? payload.errors.map((item) => String(item)) : undefined,
        ...codeField,
      };
    case "files":
      return {
        kind: "files",
        files: Array.isArray(payload.files)
          ? (payload.files as { filename: string; content: string }[])
          : (result.files ?? []),
        ...codeField,
      };
    default:
      // 空 kind = 旧动作：inline + message 兜底。
      if (!kind) return { kind: "inline", message, ...codeField };
      // 未知 kind：宿主自己的错误态（不画插件内容）。K0 的 `data` / `modal` 由 area 宿主处理，
      // 走到这里的都是旧挂点 —— 对它们来说这两个 kind 确实「不认识」。
      return { kind: "unknown", kindName: kind };
  }
}

function strOr(value: unknown, fallback: string): string {
  return typeof value === "string" && value ? value : fallback;
}
function optStr(value: unknown): string | undefined {
  return typeof value === "string" && value ? value : undefined;
}
function levelOf(value: unknown): "success" | "error" | "info" | undefined {
  return value === "success" || value === "error" || value === "info" ? value : undefined;
}

export interface ActionResultViewProps {
  plugin: string;
  response: ActionResponse;
  /** review 提交后拿到新结果时回调（父层可据此刷新缓存 / 收起） */
  onSettled?: () => void;
}

/** 顶层结果视图：自己持有 review 的当前状态，提交后换成后端回执。 */
export function ActionResultView({ plugin, response, onSettled }: ActionResultViewProps) {
  const [current, setCurrent] = useState<ActionResponse>(response);
  useEffect(() => setCurrent(response), [response]);
  return (
    <ActionResultBody
      plugin={plugin}
      response={current}
      onSettled={onSettled}
      onReplace={setCurrent}
    />
  );
}

function ActionResultBody({
  plugin,
  response,
  onSettled,
  onReplace,
}: {
  plugin: string;
  response: ActionResponse;
  onSettled?: () => void;
  onReplace: (next: ActionResponse) => void;
}) {
  const banner = <ActionErrorBanner plugin={plugin} errorCode={response.errorCode} />;
  const body = renderActionBody({ plugin, response, onSettled, onReplace });
  if (!banner && !body) return null;
  return (
    <div className="space-y-2">
      {banner}
      {body}
    </div>
  );
}

function renderActionBody({
  plugin,
  response,
  onSettled,
  onReplace,
}: {
  plugin: string;
  response: ActionResponse;
  onSettled?: () => void;
  onReplace: (next: ActionResponse) => void;
}): ReactNode {
  switch (response.kind) {
    case "toast":
      // toast 由调用方在 invoke 后立刻弹；这里不重复占版面。
      return null;
    case "inline":
      return <InlineResult message={response.message} level={response.level} />;
    case "dialog":
      return (
        <DialogResult
          title={response.title}
          body={response.body}
          danger={response.danger}
          copy={response.copy}
        />
      );
    case "pageModal":
      // 页面模态框由 App 顶层的 AreaHost 渲染（PluginModal + SandboxFrame），这里不占版面。
      return null;
    case "qr":
      return <QrResult plugin={plugin} response={response} />;
    case "preview":
      return <PreviewResult title={response.title} rows={response.rows} diff={response.diff} />;
    case "review":
      return (
        <ReviewResult
          plugin={plugin}
          response={response}
          onSettled={onSettled}
          onReplace={onReplace}
        />
      );
    case "hostOps":
      return <HostOpsResult response={response} />;
    case "files":
      return <FilesResult files={response.files} />;
    case "unknown":
      return <UnknownResult kindName={response.kindName} />;
    default: {
      // 类型上不可达；运行时也不替插件画任何东西。
      return null;
    }
  }
}

/* ------------------------------------------------------- 结构化错误码引导条 */

/** 各错误码的引导文案与可选跳转入口（rate_limited / upstream_error 不带按钮）。 */
const ERROR_CODE_META: Record<
  PluginErrorCode,
  { messageKey: string; actionLabelKey?: string }
> = {
  not_configured: {
    messageKey: "plugins.err_code_not_configured",
    actionLabelKey: "plugins.err_code_action_settings",
  },
  auth_expired: {
    messageKey: "plugins.err_code_auth_expired",
    actionLabelKey: "plugins.err_code_action_auth",
  },
  rate_limited: { messageKey: "plugins.err_code_rate_limited" },
  upstream_error: { messageKey: "plugins.err_code_upstream_error" },
};

/**
 * 结构化错误码引导条：识别已知码才渲染；未知码 / 缺省一律返回 null，
 * 原 message 由对应 kind 的视图正常展示，行为与旧插件一致。
 */
function ActionErrorBanner({
  plugin,
  errorCode,
}: {
  plugin: string;
  errorCode?: string;
}) {
  const { t } = useTranslation();
  const code = normalizePluginErrorCode(errorCode);
  if (!code) return null;
  const meta = ERROR_CODE_META[code];
  // 入口统一落到「设置 → 插件」该插件卡片（设置区 / 凭证区都在卡片内）；
  // 由 settings-modal-store 的 focusPluginId 把卡片展开并滚动到可视位置。
  const openPluginSettings = () => useSettingsModalStore.getState().openWithPlugin(plugin);

  return (
    <div
      className="space-y-1.5 rounded-lg border border-border/60 bg-surface p-3"
      data-slot="plugin-action-error"
      data-error-code={code}
    >
      <p className="text-xs text-foreground">{t(meta.messageKey)}</p>
      {meta.actionLabelKey && (
        <Button
          size="sm"
          variant="secondary"
          onPress={openPluginSettings}
          className="min-h-11 rounded-lg px-2.5 text-xs sm:h-7 sm:min-h-0"
        >
          {t(meta.actionLabelKey)}
        </Button>
      )}
    </div>
  );
}

/* --------------------------------------------------------------- unknown */

/** 宿主不认识的结果类型：只说人话，不渲染插件的 payload。 */
export function UnknownResult({ kindName }: { kindName: string }) {
  const { t } = useTranslation();
  return (
    <Alert status="warning" data-slot="plugin-unknown-result">
      <Alert.Indicator />
      <Alert.Content>
        <Alert.Title>{t("plugin_area.unknown_kind", { kind: kindName || "?" })}</Alert.Title>
      </Alert.Content>
    </Alert>
  );
}

/* ---------------------------------------------------------------- inline */

function InlineResult({
  message,
  level,
}: {
  message: string;
  level?: "success" | "error" | "info";
}) {
  if (!message) return null;
  const tone =
    level === "error"
      ? "text-destructive"
      : level === "success"
        ? "text-success-foreground"
        : "text-muted-foreground";
  return <p className={`text-xs ${tone}`}>{message}</p>;
}

/* ---------------------------------------------------------------- dialog */

function DialogResult({
  title,
  body,
  danger,
  copy,
}: {
  title: string;
  body: string;
  danger?: boolean;
  copy?: string;
}) {
  const { t } = useTranslation();

  const handleCopy = () => {
    if (!copy) return;
    void copyToClipboard(copy, t("actions.copy"), t("actions.copy_failed"));
  };

  return (
    <div
      className={`space-y-1 rounded-lg border p-3 ${danger ? "border-destructive/50 bg-destructive/5" : "border-border bg-surface"}`}
    >
      {title && (
        <div className={`text-sm font-medium ${danger ? "text-destructive" : "text-foreground"}`}>
          {title}
        </div>
      )}
      {body && <p className="whitespace-pre-wrap text-xs text-muted-foreground">{body}</p>}
      {copy && (
        <div className="flex justify-end pt-1">
          <Button
            size="sm"
            variant="ghost"
            aria-label={t("actions.copy")}
            onPress={handleCopy}
          >
            {t("actions.copy")}
          </Button>
        </div>
      )}
    </div>
  );
}

/* ---------------------------------------------------------------- qr */

function QrResult({ plugin, response }: { plugin: string; response: Extract<ActionResponse, { kind: "qr" }> }) {
  const { t } = useTranslation();
  const [result, setResult] = useState<QrPollResult | null>(null);
  const pollRef = useRef<QrPoll>(response.poll);
  pollRef.current = response.poll;

  useEffect(() => {
    const poll = pollRef.current;
    if (!poll.actionId) return;
    let stopped = false;
    let timer: ReturnType<typeof setTimeout> | null = null;
    let failCount = 0;
    let navigateDispatched = false;
    const interval = Math.max(1000, poll.intervalMs ?? 2000);
    const tick = async () => {
      if (stopped) return;
      try {
        const res = await invokePluginAction(plugin, poll.actionId, {
          surface: "settings.section",
          selection: {},
          params: poll.params ?? {},
        });
        if (!navigateDispatched && res.navigate) {
          navigateDispatched = true;
          dispatchPluginResultNavigate(res, plugin);
        }
        // 外层没有 payload 时用 result 本身（契约 v2 §4.4：插件动作直接回 { status, message?, credentials? }）。
        const raw = (res.payload ?? res) as Record<string, unknown>;
        const rawStatus = typeof raw.status === "string" ? raw.status : "";
        if (stopped) return;
        failCount = 0;
        if (rawStatus) {
          const status = normalizeQrStatus(rawStatus, response.statusMap);
          const next: QrPollResult = {
            status,
            message: typeof raw.message === "string" ? raw.message : undefined,
            redirect: typeof raw.redirect === "string" ? raw.redirect : undefined,
            credentials: raw.credentials as QrPollResult["credentials"],
          };
          setResult(next);
          if (status === "success") {
            const creds = next.credentials;
            if (creds && creds.site && creds.values) {
              try {
                await savePluginCredential(plugin, creds.site, creds.values);
              } catch {
                // 保存失败由调用方页面提示；这里不阻断成功态展示
              }
            }
            return;
          }
          if (isQrPollingTerminal(status)) return; // expired / error 停轮询；risk_control 继续等验证完成
        }
      } catch {
        // 单次轮询失败不终止；连续 5 次才判 error
        failCount += 1;
        if (!stopped && failCount >= 5) {
          setResult({ status: "error", message: t("plugins.schema_qr_error") });
          return;
        }
      }
      if (!stopped) timer = setTimeout(tick, interval);
    };
    timer = setTimeout(tick, interval);
    return () => {
      stopped = true;
      if (timer) clearTimeout(timer);
    };
  }, [plugin, response.statusMap, t]);

  const statusText = result
    ? result.message ??
      t(`plugins.schema_qr_${result.status}`, { defaultValue: t("plugins.schema_qr_hint") })
    : undefined;

  return (
    <div className="space-y-2 rounded-lg border border-border bg-surface p-3">
      <div className="flex items-center gap-3">
        {isSafeImageSrc(response.image) && (
          <img src={response.image} alt="QR" className="size-32 rounded-md border border-border" />
        )}
        <div className="space-y-1 text-xs text-muted-foreground">
          <p>{response.message ?? t("plugins.schema_qr_hint")}</p>
          {statusText && <p className="text-foreground">{statusText}</p>}
          {result?.status === "risk_control" && isSafeHref(result.redirect) && (
            <a
              href={result.redirect}
              target="_blank"
              rel="noopener noreferrer"
              className="text-primary underline underline-offset-2"
            >
              {t("plugins.schema_qr_open_verify")}
            </a>
          )}
        </div>
      </div>
    </div>
  );
}

/* ---------------------------------------------------------------- preview */

function PreviewResult({
  title,
  rows,
  diff,
}: {
  title?: string;
  rows: Extract<ActionResponse, { kind: "preview" }>["rows"];
  diff?: Extract<ActionResponse, { kind: "preview" }>["diff"];
}) {
  const { t } = useTranslation();
  return (
    <div className="max-h-64 space-y-2 overflow-y-auto rounded-xl border border-border bg-surface/60 p-2">
      {title && (
        <div className="px-2 pt-1 text-xs font-medium text-muted-foreground">{title}</div>
      )}
      {rows.length === 0 && !diff?.length && (
        <p className="px-2 py-1.5 text-xs text-muted-foreground">
          {t("plugins.schema_preview_empty")}
        </p>
      )}
      {rows.length > 0 && (
        <table className="w-full text-xs">
          <tbody>
            {rows.map((row, index) => (
              <tr key={index} className="border-b border-border/40 last:border-0">
                <td className="py-1 pr-2 text-muted-foreground">{row.label}</td>
                <td className="py-1 text-foreground">
                  {row.before !== undefined || row.after !== undefined ? (
                    <span>
                      <span className="text-muted-foreground line-through">{row.before ?? ""}</span>
                      <span className="mx-1">→</span>
                      <span>{row.after ?? ""}</span>
                    </span>
                  ) : row.value !== undefined ? (
                    row.value
                  ) : row.detail !== undefined ? (
                    <span className="text-muted-foreground">{row.detail}</span>
                  ) : (
                    ""
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
      {diff && diff.length > 0 && <DiffBlocks diff={diff} />}
    </div>
  );
}

function DiffBlocks({ diff }: { diff: NonNullable<Extract<ActionResponse, { kind: "preview" }>["diff"]> }) {
  return (
    <div className="space-y-1">
      {diff.map((block, index) => (
        <div key={index} className="overflow-x-auto rounded-md border border-border/60">
          {block.header && (
            <div className="bg-item-hover px-2 py-1 text-[11px] text-muted-foreground">{block.header}</div>
          )}
          <pre className="p-2 text-[11px] leading-relaxed">
            {block.lines.map((line, lineIndex) => (
              <div
                key={lineIndex}
                className={
                  line.kind === "add"
                    ? "text-success-foreground"
                    : line.kind === "del"
                      ? "text-destructive"
                      : "text-muted-foreground"
                }
              >
                {line.kind === "add" ? "+" : line.kind === "del" ? "-" : " "} {line.text}
              </div>
            ))}
          </pre>
        </div>
      ))}
    </div>
  );
}

/* ---------------------------------------------------------------- review */

type Decision = "merge" | "skip";

function ReviewResult({
  plugin,
  response,
  onSettled,
  onReplace,
}: {
  plugin: string;
  response: Extract<ActionResponse, { kind: "review" }>;
  onSettled?: () => void;
  onReplace: (next: ActionResponse) => void;
}) {
  const { t } = useTranslation();
  const [decisions, setDecisions] = useState<Record<string, Decision>>(() => {
    const initial: Record<string, Decision> = {};
    for (const row of response.rows) {
      initial[row.id] = row.apply === false ? "skip" : "merge";
    }
    return initial;
  });
  const [submitting, setSubmitting] = useState(false);

  // rows 变了（父层替换 response）就重置决策
  useEffect(() => {
    const next: Record<string, Decision> = {};
    for (const row of response.rows) next[row.id] = row.apply === false ? "skip" : "merge";
    setDecisions(next);
  }, [response]);

  const set = (id: string, decision: Decision) =>
    setDecisions((prev) => ({ ...prev, [id]: decision }));

  const submit = async () => {
    // submitAction 既可能是动作 id 字符串（"instance.apply"），也可能是对象；
    // 两阶段模型下就是**重新 invoke 同一个动作**，把逐行决策当 params.decisions 传回去。
    const submitAction = response.submitAction;
    if (!submitAction) return;
    const actionId = typeof submitAction === "string" ? submitAction : submitAction.id;
    const decisionList = response.rows.map((row) => ({
      id: row.id,
      action: decisions[row.id] ?? "merge",
    }));
    setSubmitting(true);
    try {
      const result = await invokePluginAction(plugin, actionId, {
        surface: "settings.section",
        selection: {},
        params: { decisions: decisionList },
      });
      dispatchPluginResultNavigate(result, plugin);
      if (result.message) showToast(result.message);
      onSettled?.();
      onReplace(parseActionResult(result));
    } catch (error) {
      showToast(
        t("plugins.schema_action_failed", {
          reason: error instanceof Error ? error.message : String(error),
        }),
      );
    } finally {
      setSubmitting(false);
    }
  };

  if (response.rows.length === 0) {
    return <p className="text-xs text-muted-foreground">{t("plugins.schema_review_empty")}</p>;
  }

  return (
    <div className="space-y-2 rounded-lg border border-border bg-surface p-3">
      <div className="text-xs font-medium text-muted-foreground">
        {response.title ?? t("plugins.schema_review_title")}
      </div>
      <div className="space-y-1">
        {response.rows.map((row) => (
          <ReviewRowView
            key={row.id}
            row={row}
            decision={decisions[row.id] ?? "merge"}
            onChange={(decision) => set(row.id, decision)}
          />
        ))}
      </div>
      {response.submitAction && (
        <div className="flex justify-end pt-1">
          <button
            type="button"
            onClick={submit}
            disabled={submitting}
            className="rounded-full bg-accent px-3.5 py-1.5 text-xs font-medium text-accent-foreground transition-opacity duration-200 disabled:opacity-50"
          >
            {submitting ? t("plugins.schema_action_running") : t("plugins.schema_review_submit")}
          </button>
        </div>
      )}
    </div>
  );
}

function ReviewRowView({
  row,
  decision,
  onChange,
}: {
  row: ReviewRow;
  decision: Decision;
  onChange: (decision: Decision) => void;
}) {
  const { t } = useTranslation();
  return (
    <div className="flex items-start gap-2 rounded-md border border-border/50 px-2 py-1.5">
      <div className="min-w-0 flex-1">
        <div className="truncate text-xs text-foreground">{row.label}</div>
        {row.detail && <div className="text-[11px] text-muted-foreground/80">{row.detail}</div>}
        {(row.before !== undefined || row.after !== undefined) && (
          <div className="text-[11px] text-muted-foreground">
            <span className="line-through">{row.before ?? ""}</span>
            <span className="mx-1">→</span>
            <span className="text-foreground">{row.after ?? ""}</span>
          </div>
        )}
      </div>
      <div className="flex shrink-0 items-center gap-1">
        <button
          type="button"
          onClick={() => onChange("merge")}
          className={`rounded-full px-2.5 py-1 text-[11px] font-medium transition-colors ${
            decision === "merge"
              ? "bg-accent text-accent-foreground"
              : "border border-border text-muted-foreground hover:bg-item-hover"
          }`}
        >
          {t("plugins.schema_review_merge")}
        </button>
        <button
          type="button"
          onClick={() => onChange("skip")}
          className={`rounded-full px-2.5 py-1 text-[11px] font-medium transition-colors ${
            decision === "skip"
              ? "bg-item-hover text-foreground"
              : "border border-border text-muted-foreground hover:bg-item-hover"
          }`}
        >
          {t("plugins.schema_review_skip")}
        </button>
      </div>
    </div>
  );
}

/* ---------------------------------------------------------------- hostOps */

function HostOpsResult({ response }: { response: Extract<ActionResponse, { kind: "hostOps" }> }) {
  const { t } = useTranslation();
  const done = response.ok === true;
  return (
    <div className="space-y-1 rounded-lg border border-border bg-surface p-3">
      <div className="text-xs font-medium text-muted-foreground">{t("plugins.schema_hostops_title")}</div>
      {typeof response.applied === "number" && (
        <p className={`text-xs ${done ? "text-success-foreground" : "text-foreground"}`}>
          {t("plugins.schema_hostops_ok", { applied: response.applied })}
        </p>
      )}
      {response.errors && response.errors.length > 0 && (
        <div className="text-xs text-destructive">
          <div>{t("plugins.schema_hostops_errors")}：</div>
          <ul className="list-disc pl-4">
            {response.errors.map((error, index) => (
              <li key={index}>{error}</li>
            ))}
          </ul>
        </div>
      )}
      {!response.errors && typeof response.applied !== "number" && response.ops && (
        <p className="text-xs text-muted-foreground">{response.ops.length} 项操作</p>
      )}
    </div>
  );
}

/* ---------------------------------------------------------------- files */

function FilesResult({ files }: { files: { filename: string; content: string }[] }) {
  if (files.length === 0) return null;
  return (
    <div className="space-y-1 rounded-lg border border-border bg-surface p-3">
      <div className="text-xs font-medium text-muted-foreground">文件</div>
      <ul className="text-xs text-foreground">
        {files.map((file, index) => (
          <li key={index}>{file.filename}</li>
        ))}
      </ul>
      <button
        type="button"
        onClick={() => void writeOrDownload(files)}
        className="rounded-full border border-border px-3.5 py-1.5 text-xs font-medium transition-colors duration-200 hover:bg-item-hover"
      >
        保存文件
      </button>
    </div>
  );
}
