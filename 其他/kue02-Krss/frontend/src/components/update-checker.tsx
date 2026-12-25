import { useCallback, useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { Toast, toast } from "@heroui/react";
import { ArrowUpCircle } from "lucide-react";
import { useUpdateCheckStore } from "@/stores/update-check-store";
import { useIsMobile } from "@/hooks/useIsMobile";
import { cn } from "@/lib/utils";

/**
 * 全局检查版本更新：登录后进任何页面都查一次，有更新在右下角给一条提示。
 *
 * 挂在已登录布局里 —— 检查接口在 JWT 组内，未登录调只会拿 401。
 * 网络请求、30 分钟节流与并发去重都在 `useUpdateCheckStore` 里，
 * 所以「进主页」和「打开关于页」共用同一份结果，不会两边各打一次 GitHub。
 *
 * 提示只在**有更新**时出现：已是最新、限流、网络失败都静默 ——
 * 右下角常驻一条红色失败条只会变成骚扰，而用户打开「关于」页能看到具体原因。
 */
export function UpdateChecker() {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const check = useUpdateCheckStore((state) => state.check);
  const result = useUpdateCheckStore((state) => state.result);
  const setDetailOpen = useUpdateCheckStore((state) => state.setDetailOpen);
  const detailOpen = useUpdateCheckStore((state) => state.detailOpen);
  const autoCheckUpdate = useUpdateCheckStore((state) => state.autoCheckUpdate);
  const ignoredVersion = useUpdateCheckStore((state) => state.ignoredVersion);
  const toastKeyRef = useRef<string | null>(null);

  // 登录后进任何页面都检查一次；store 内部节流，切页面/重挂载不会重复出网。
  // 设置里关掉「自动检查更新」后就不再自动出网，手动检查（关于页）不受影响。
  useEffect(() => {
    if (!autoCheckUpdate) return;
    void check();
  }, [check, autoCheckUpdate]);

  // 用户点 X 主动关掉的版本号。常驻提示的唯一退出方式就是点 X，关掉之后
  // 「重新检查」或「开关详情弹窗」都不该把它弄回来（否则等于关不掉）。
  const dismissedVersionRef = useRef<string | null>(null);
  // hideToast 是程序性收起（弹窗挡住了），要和用户主动关掉区分开：
  // toast.close() 会同步触发 onClose，不标记的话收起会被记成「用户关掉了」。
  const programmaticCloseRef = useRef(false);
  // 这条提示是不是被详情弹窗收起来的，只有这种收起才在弹窗关掉后放回。
  const hiddenByDialogRef = useRef(false);

  const hideToast = useCallback(() => {
    if (!toastKeyRef.current) return;
    programmaticCloseRef.current = true;
    toast.close(toastKeyRef.current);
    programmaticCloseRef.current = false;
    toastKeyRef.current = null;
    useUpdateCheckStore.getState().setToastVisible(false);
  }, []);

  const showToast = useCallback(() => {
    if (!result?.hasUpdate) return;
    // 关掉了自动检查就不再自动弹提示：那是「别再提醒我」的承诺，
    // 手动去关于页检查仍然能看到结果。
    if (!autoCheckUpdate) return;
    // 用户点过「忽略本次更新」的这个版本不再弹；换成更新的版本才重新提示。
    if (result.latestVersion === ignoredVersion) return;
    // 已经在屏幕上就不再弹一条（effect 重跑、StrictMode 双调用都会走到这里）。
    if (toastKeyRef.current) return;
    // 用户已经主动关掉的版本不再自动弹回；换成新版本才重新提示。
    if (dismissedVersionRef.current === result.latestVersion) return;
    const shownVersion = result.latestVersion;

    toastKeyRef.current = toast(t("update.available"), {
      description: t("update.banner_desc", { version: result.latestVersion }),
      // 变体用 default 而不是 warning：warning 会把标题压成 --warning-soft-foreground
      // （亮色主题下 14px 只有 3.4:1，达不到 AA），标题可读优先，颜色语义交给指示图标。
      indicator: (
        <ArrowUpCircle
          className="size-4 text-warning-soft-foreground"
          strokeWidth={2}
        />
      ),
      variant: "default",
      // 0 = 不自动消失。提示自己消失的话，用户回来就再也找不到这个入口了。
      timeout: 0,
      actionProps: {
        size: "sm",
        // 同关于页：primary 用的是 --accent（默认 #000000），暗色下黑底黑字
        className:
          "border border-foreground bg-foreground text-background shadow-none hover:bg-foreground/90",
        children: t("update.view_details"),
        onPress: () => {
          // 只开详情弹窗，不进设置：「看更新内容」是读文档，不该顺带把用户
          // 拽进设置页；弹窗挂在 App 已登录层，这里直接可见。
          setDetailOpen(true);
        },
      },
      onClose: () => {
        toastKeyRef.current = null;
        // 只有用户手点关闭才算「关掉了」；程序性收起（弹窗挡住了）不算。
        if (!programmaticCloseRef.current) {
          dismissedVersionRef.current = shownVersion;
        }
        useUpdateCheckStore.getState().setToastVisible(false);
      },
    });
    useUpdateCheckStore.getState().setToastVisible(true);
  }, [result, setDetailOpen, t, autoCheckUpdate, ignoredVersion]);

  useEffect(() => {
    if (!result?.hasUpdate) return;
    // 从 store 现取而不是用闭包里的值：StrictMode 下这个 effect 会跑两次，
    // 读渲染时捕获的 announcedVersion 会让同一条提示弹两遍。
    const state = useUpdateCheckStore.getState();
    if (state.announcedVersion !== result.latestVersion) {
      state.markAnnounced(result.latestVersion);
    }
    showToast();
  }, [result, showToast]);

  // 详情弹窗开着时把提示收起来：toast 的层级（100001）压在弹窗（100000）之上，
  // 手机屏又窄，常驻提示会盖住弹窗底部那排按钮。弹窗里本来就是同一份更新说明，
  // 关掉弹窗再把提示放回来。
  useEffect(() => {
    if (detailOpen) {
      if (toastKeyRef.current) {
        hiddenByDialogRef.current = true;
        hideToast();
      }
      return;
    }
    // 只放回「是弹窗把它收起来的」那条；用户自己关掉的不放回。
    if (hiddenByDialogRef.current) {
      hiddenByDialogRef.current = false;
      showToast();
    }
  }, [detailOpen, hideToast, showToast]);

  // 关掉自动检查、或把当前这版「忽略」掉时，屏幕上已弹出的提示要立刻收起，
  // 不能等它自己消失（timeout=0 永不自动消失）。
  useEffect(() => {
    const matchesIgnored =
      !!result?.hasUpdate && result.latestVersion === ignoredVersion;
    if (!autoCheckUpdate || matchesIgnored) {
      hiddenByDialogRef.current = false;
      hideToast();
    }
  }, [autoCheckUpdate, result, ignoredVersion, hideToast]);

  // 软件内更新完成、切通道后不再有更新（或重新检查发现已是最新）时，
  // 同样把还在屏幕上的「发现新版本」收起：timeout=0 不会自己消失，
  // 留着会让用户以为更新没生效。
  useEffect(() => {
    if (result && !result.hasUpdate && toastKeyRef.current) {
      hiddenByDialogRef.current = false;
      hideToast();
    }
  }, [result, hideToast]);

  // 谁弹谁收：登出、切账号或整个布局卸载时，把队列里这条常驻提示清掉。
  // ToastProvider 卸载不会清队列（只摘监听），留着的话下一位登录者会看到
  // 上一位账号的提示原样复活。
  useEffect(() => {
    return () => {
      if (toastKeyRef.current) {
        toast.close(toastKeyRef.current);
        toastKeyRef.current = null;
      }
      const state = useUpdateCheckStore.getState();
      state.setToastVisible(false);
      state.reset();
    };
  }, []);

  return (
    <Toast.Provider
      placement="bottom end"
      width={380}
      // 自己渲染整条提示，只为把关闭按钮的 aria-label 换成本地化文案：
      // HeroUI 的 CloseButton 把 `aria-label: "Close"` 写死了（close-button.js:21），
      // 而 react-aria 明明已经带了 zh-CN 的「关闭」翻译，只是没被用上。
      // 结构与 HeroUI 默认 children 一致（toast.js getDefaultChildren）。
      children={(renderProps) => {
        const content = renderProps.toast.content;
        const actionProps = content?.actionProps;
        const actionButton =
          actionProps?.children != null ? (
            <Toast.ActionButton
              {...actionProps}
              // 桌面端按钮作为 toast 的兄弟节点，默认继承 items-start 会贴顶；
              // 强制在整条提示里垂直居中对齐。
              className={cn(actionProps.className, !isMobile && "self-center")}
            />
          ) : null;
        return (
          <Toast toast={renderProps.toast} variant={content?.variant}>
            <Toast.Indicator variant={content?.variant}>
              {content?.indicator}
            </Toast.Indicator>
            <Toast.Content>
              {content?.title ? (
                <Toast.Title>{content.title}</Toast.Title>
              ) : null}
              {content?.description ? (
                <Toast.Description>{content.description}</Toast.Description>
              ) : null}
              {isMobile ? actionButton : null}
            </Toast.Content>
            {isMobile ? null : actionButton}
            <Toast.CloseButton aria-label={t("update.dismiss_toast")} />
          </Toast>
        );
      }}
      // 移动端底部有 3.5rem 的 tab bar，默认的 bottom-4 会被压在它下面。
      // region 是 fixed 定位，内联 style 能盖掉 .toast-region--bottom-end 的 bottom-4。
      style={
        isMobile
          ? {
              bottom:
                "calc(3.5rem + env(safe-area-inset-bottom, 0px) + 0.75rem)",
            }
          : undefined
      }
    />
  );
}
