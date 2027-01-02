import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button, Modal } from "@heroui/react";
import { cn } from "@/lib/utils";
import { createPluginBridge } from "./bridge";
import type {
  PluginBridgeEntry,
  PluginBridgeFeed,
  PluginBridgeView,
} from "./bridge";
import type { PluginCredentialAccount } from "./api";
import {
  credentialAccountMeta,
  credentialSiteName,
} from "./credential-display";
import { CredentialAccountRadioList } from "./CredentialAccountRadioList";

/**
 * 插件自带界面的沙箱容器（56-25）。
 *
 * 插件的 HTML/JS 由 `GET /api/plugins/:id/ui/*` 发（56-24），这里只做三件事：
 *   1. 用 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"` 把页面装进
 *      opaque origin —— **不给** `allow-same-origin`（那才是能掀桌的那个），
 *      于是插件脚本碰不到宿主的 DOM / localStorage / 登录态（`window.parent.document` 直接抛
 *      SecurityError），也不能读宿主的 cookie。`referrerPolicy="no-referrer"` 免得把宿主地址带出去。
 *   2. 载入完成（onLoad）发一条 `host:init`：协议版本、插件 id、权限、语言、主题变量、
 *      当前条目（只给身份）/当前视图。主题是现读的 CSS 变量，插件照这套值画就跟宿主同一个配色。
 *   3. 把宿主的「确认框」接上：沙箱里没有 UI 组件，`plugin:ui.confirm` 必须由宿主用 HeroUI
 *      Modal 画出来 —— 这里就是那个 Modal 的宿主。
 *
 * 协议细节与消息校验在 `./bridge.ts`；这里只管「窗口从哪来」「弹窗怎么画」。
 */
export type SandboxFrameProps = {
  pluginId: string;
  /** 插件包内的 HTML 入口（相对 `/api/plugins/:id/ui/`），默认 `index.html` */
  page?: string;
  /** iframe 的可访问名（也是给屏幕阅读器的一句话） */
  title: string;
  /**
   * 插件申请到的权限（后端 `Meta.Permissions`）。缺省 = 什么都没有：
   * 拿不到数据、读不到条目，只能画自己带的东西。
   */
  permissions?: readonly string[];
  /** 当前条目（可选）：只给身份，正文要插件自己按权限走 bridge 拿 */
  entry?: PluginBridgeEntry;
  /** 当前订阅（可选，feed.edit 弹窗面板上下文）：只给身份，按权限再走 bridge 拉细节 */
  feed?: PluginBridgeFeed;
  /** 当前插件视图（可选） */
  view?: PluginBridgeView;
  /** 页面模态框交给页面的通用上下文（可选）：原样经 host:init.context 注入 */
  context?: Record<string, unknown>;
  /** 插件请求关闭承载本页的模态框（`plugin:ui.close`） */
  onRequestClose?: () => void;
  /** 语言，缺省 `zh`（与 i18n 一致时由调用方传 `i18n.language`） */
  locale?: string;
  /** 插件请求切视图 / 打开条目 / 打开宿主设置时回调；不传 = 忽略这类请求 */
  onNavigate?: (target: {
    viewId?: string;
    entryId?: string;
    settings?: boolean;
  }) => void;
  className?: string;
};

/**
 * 把插件包里的路径逐段转义。
 *
 * 整串 `encodeURIComponent` 会把 `/` 也吃掉（`a/b.html` → `a%2Fb.html`），后端按段匹配就找不到文件；
 * 一段一段转义既能挡住 `..`（变成 `..` 仍在段内，由后端做穿越校验）也不破坏目录结构。
 */
function encodePluginPath(entry: string): string {
  return entry
    .split("/")
    .filter((segment) => segment.length > 0)
    .map((segment) => encodeURIComponent(segment))
    .join("/");
}

export function SandboxFrame({
  pluginId,
  page = "index.html",
  title,
  permissions,
  entry,
  feed,
  view,
  context,
  onRequestClose,
  locale = "zh",
  onNavigate,
  className,
}: SandboxFrameProps) {
  const { t } = useTranslation();
  const frameRef = useRef<HTMLIFrameElement | null>(null);
  /** iframe 是否已经 onLoad；主题/语言事件只对已加载的窗口发，避免发进空窗口 */
  const loadedRef = useRef(false);
  /** 现取 iframe 的 window：挂载前是 null，onLoad / 收消息时才一定在 */
  const getFrameWindow = useCallback(
    () => frameRef.current?.contentWindow ?? null,
    [],
  );

  /**
   * bridge 只在「身份类」输入变化时重建：pluginId / 语言 / 权限集合 / 当前条目与视图 / 导航回调。
   *
   * 依赖用**原始值**（权限拼成串、条目与视图拆成 id/title/url）而不是对象本身：调用方经常在
   * 渲染里现造 `permissions={["data"]}` 或 entry 对象，直接进依赖会让 message 监听每帧重挂。
   * 也因此这里不读 ref —— 渲染期读 ref 拿到的可能是上一帧的值（React 19 的 lint 规则也会挡）。
   */
  const permissionsKey = (permissions ?? []).join(" ");
  const entryId = entry?.id ?? "";
  const entryTitle = entry?.title ?? "";
  const entryUrl = entry?.url ?? "";
  const entryFeedId = entry?.feedId;
  const feedId = feed?.id ?? "";
  const feedTitle = feed?.title ?? "";
  const feedUrl = feed?.url ?? "";
  const feedType = feed?.type ?? "";
  const viewId = view?.id ?? "";
  const viewTitle = view?.title ?? "";
  /** context 用 JSON 串做依赖：父组件每帧现造对象也不重建 bridge，内容真变才重建 */
  const contextJson = context ? JSON.stringify(context) : "";

  /** 待确认的请求：`resolve` 是插件那条 `plugin:ui.confirm` 的回执出口 */
  const [confirmRequest, setConfirmRequest] = useState<
    { title: string; body?: string } | null
  >(null);
  /** 当前待确认请求的出口。放 ref 里：卸载时也要能把它兑现（插件不该永远等回执） */
  const pendingConfirmRef = useRef<((ok: boolean) => void) | null>(null);
  /** 插件调用凭证且站点有多个账号时的选账号弹层；出口同样放 ref 里供卸载收尾 */
  const [pickRequest, setPickRequest] = useState<{
    pluginId: string;
    site: string;
    accounts: PluginCredentialAccount[];
  } | null>(null);
  const [pickedAccountId, setPickedAccountId] = useState("");
  const pendingPickRef = useRef<((accountId: string | null) => void) | null>(null);

  /** 把一条「插件想确认」变成宿主弹窗，并等用户点（回调里才碰 ref，渲染期不碰） */
  const requestConfirm = useCallback(
    ({ title, body }: { title: string; body?: string }) =>
      new Promise<boolean>((resolve) => {
        pendingConfirmRef.current = resolve;
        setConfirmRequest({ title, body });
      }),
    [],
  );

  /** 多账号站点上插件首次调用凭证时，弹层让用户选本次使用的账号 */
  const requestPickCredential = useCallback(
    (request: {
      pluginId: string;
      site: string;
      accounts: PluginCredentialAccount[];
    }) =>
      new Promise<string | null>((resolve) => {
        pendingPickRef.current = resolve;
        const preferred =
          request.accounts.find((account) => account.primary)?.id ??
          request.accounts[0]?.id ??
          "";
        setPickedAccountId(preferred);
        setPickRequest(request);
      }),
    [],
  );

  const bridge = useMemo(
    () =>
      // eslint-disable-next-line react-hooks/refs -- frameRef 只在 getFrameWindow 被调用时读（onLoad / 收到消息），渲染期不解引用
      createPluginBridge({
        pluginId,
        permissions: permissionsKey ? permissionsKey.split(" ") : [],
        frameWindow: getFrameWindow,
        entry: entryId
          ? {
              id: entryId,
              ...(entryTitle ? { title: entryTitle } : {}),
              ...(entryUrl ? { url: entryUrl } : {}),
              ...(entryFeedId ? { feedId: entryFeedId } : {}),
            }
          : undefined,
        feed: feedId
          ? {
              id: feedId,
              ...(feedTitle ? { title: feedTitle } : {}),
              ...(feedUrl ? { url: feedUrl } : {}),
              ...(feedType ? { type: feedType } : {}),
            }
          : undefined,
        view: viewId
          ? { id: viewId, ...(viewTitle ? { title: viewTitle } : {}) }
          : undefined,
        context: contextJson
          ? (JSON.parse(contextJson) as Record<string, unknown>)
          : undefined,
        onRequestClose,
        locale,
        confirm: requestConfirm,
        pickCredentialAccount: requestPickCredential,
        navigate: onNavigate ? (target) => onNavigate(target) : undefined,
      }),
    [
      getFrameWindow,
      requestConfirm,
      requestPickCredential,
      pluginId,
      locale,
      permissionsKey,
      entryId,
      entryTitle,
      entryUrl,
      entryFeedId,
      feedId,
      feedTitle,
      feedUrl,
      feedType,
      viewId,
      viewTitle,
      contextJson,
      onRequestClose,
      onNavigate,
    ],
  );

  useEffect(() => {
    const handler = (event: MessageEvent) => bridge.handleMessage(event);
    window.addEventListener("message", handler);
    return () => window.removeEventListener("message", handler);
  }, [bridge]);

  /**
   * 主题变了给沙箱补发一次 `host:event(type=theme)`。
   *
   * iframe 只在 onLoad 时收一次 init；用户切「浅色/深色」、换配色主题、改强调色时，宿主的
   * `--accent-ink` / `--surface` 等变量会变，但沙箱里的页面还拿着旧值（issue #9 的另一个面：
   * 切主题后评论名还是按上一套颜色画）。监听 `<html>` 的 class/style（主题切 class、强调色
   * 写内联 style），合并到同一轮事件循环再发，避免一次切换触发多次 postMessage。
   *
   * 不重发 host:init：init 带 entry/权限，插件会重跑首屏（评论设置行重复渲染过）。
   */
  useEffect(() => {
    if (typeof document === "undefined") return;
    const root = document.documentElement;
    let timer = 0;
    const notify = () => {
      if (!loadedRef.current) return;
      if (timer) window.clearTimeout(timer);
      timer = window.setTimeout(() => {
        timer = 0;
        bridge.sendTheme();
      }, 0);
    };
    const observer = new MutationObserver(notify);
    observer.observe(root, {
      attributes: true,
      attributeFilter: ["class", "style", "data-theme"],
    });
    const media = window.matchMedia?.("(prefers-color-scheme: dark)");
    media?.addEventListener?.("change", notify);
    // bridge 也会因语言变化重建；已加载时补发一次，让插件文案/主题跟上（不重跑首屏）。
    if (loadedRef.current) bridge.sendTheme();
    return () => {
      observer.disconnect();
      media?.removeEventListener?.("change", notify);
      if (timer) window.clearTimeout(timer);
    };
  }, [bridge]);

  /** 卸载（切视图 / 关面板）时按「没确认」收尾还挂着的那个 Promise */
  useEffect(
    () => () => {
      pendingConfirmRef.current?.(false);
      pendingConfirmRef.current = null;
      pendingPickRef.current?.(null);
      pendingPickRef.current = null;
    },
    [],
  );

  const settleConfirm = (ok: boolean) => {
    pendingConfirmRef.current?.(ok);
    pendingConfirmRef.current = null;
    setConfirmRequest(null);
  };

  const settlePick = (accountId: string | null) => {
    pendingPickRef.current?.(accountId);
    pendingPickRef.current = null;
    setPickRequest(null);
  };

  return (
    <>
      <iframe
        ref={frameRef}
        src={`/api/plugins/${encodeURIComponent(pluginId)}/ui/${encodePluginPath(page)}`}
        // 关键：只有 allow-scripts。加了 allow-same-origin 就等于把插件放进宿主源里，
        // 沙箱形同虚设（插件能直接读 localStorage 里的 token）。
        sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"
        referrerPolicy="no-referrer"
        className={cn("h-full w-full border-0", className)}
        title={title}
        // onLoad 之后 contentWindow 才稳定；此时发 init，插件脚本无论监听得多早都能收到
        // （早于 init 的 ready 由 bridge 忽略，不做握手依赖）
        onLoad={() => {
          loadedRef.current = true;
          bridge.sendInit();
        }}
        data-plugin-id={pluginId}
      />
      {pickRequest && (
        <Modal>
          <Modal.Backdrop isOpen onOpenChange={(open) => !open && settlePick(null)}>
            <Modal.Container>
              <Modal.Dialog className="max-w-md">
                <Modal.CloseTrigger />
                <Modal.Header>
                  <Modal.Heading>
                    {t("plugins.credential_pick_title", {
                      site: credentialSiteName(pickRequest.site, t),
                    })}
                  </Modal.Heading>
                </Modal.Header>
                <Modal.Body>
                  <div className="text-xs leading-relaxed text-muted-foreground">
                    {t("plugins.credential_pick_desc", {
                      site: credentialSiteName(pickRequest.site, t),
                    })}
                  </div>
                  <div className="mt-3">
                    <CredentialAccountRadioList
                      accounts={pickRequest.accounts}
                      value={pickedAccountId}
                      onChange={setPickedAccountId}
                      ariaLabel={t("plugins.credential_pick_title", {
                        site: credentialSiteName(pickRequest.site, t),
                      })}
                      unnamedLabel={t("plugins.credential_unnamed_account")}
                      defaultBadgeLabel={t("credentials.default_badge")}
                      renderMeta={(account, displayName) =>
                        credentialAccountMeta(account, displayName, t)
                      }
                    />
                  </div>
                </Modal.Body>
                <Modal.Footer>
                  <span className="mr-auto self-center text-[11px] text-muted-foreground">
                    {t("plugins.credential_pick_scope")}
                  </span>
                  <Button size="sm" variant="ghost" onPress={() => settlePick(null)}>
                    {t("actions.cancel")}
                  </Button>
                  <Button
                    size="sm"
                    variant="primary"
                    isDisabled={!pickedAccountId}
                    onPress={() => settlePick(pickedAccountId)}
                  >
                    {t("plugins.credential_pick_confirm")}
                  </Button>
                </Modal.Footer>
              </Modal.Dialog>
            </Modal.Container>
          </Modal.Backdrop>
        </Modal>
      )}
      {confirmRequest && (
        <Modal>
          <Modal.Backdrop isOpen onOpenChange={(open) => !open && settleConfirm(false)}>
            <Modal.Container>
              <Modal.Dialog className="max-w-md">
                <Modal.CloseTrigger />
                <Modal.Header>
                  <Modal.Heading>{confirmRequest.title}</Modal.Heading>
                </Modal.Header>
                {confirmRequest.body ? (
                  <Modal.Body>
                    <div className="text-sm text-muted-foreground">
                      {confirmRequest.body}
                    </div>
                  </Modal.Body>
                ) : null}
                <Modal.Footer>
                  <Button
                    size="sm"
                    variant="ghost"
                    onPress={() => settleConfirm(false)}
                  >
                    {t("actions.cancel")}
                  </Button>
                  <Button
                    size="sm"
                    variant="primary"
                    onPress={() => settleConfirm(true)}
                  >
                    {t("actions.confirm")}
                  </Button>
                </Modal.Footer>
              </Modal.Dialog>
            </Modal.Container>
          </Modal.Backdrop>
        </Modal>
      )}
    </>
  );
}
