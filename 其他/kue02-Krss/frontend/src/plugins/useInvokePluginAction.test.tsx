import { describe, expect, it, vi, beforeEach } from "vitest";
import { renderHook, waitFor, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useInvokePluginAction } from "./useInvokePluginAction";
import { parseActionResult } from "./action-result";
import type { PluginContribution, PluginInvokeResult } from "./types";

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
  exportPluginFiles: vi.fn(),
  showToast: vi.fn(),
  openAreaView: vi.fn(),
}));

vi.mock("@/plugins/api", () => ({
  invokePluginAction: mocks.invokePluginAction,
  exportPluginFiles: mocks.exportPluginFiles,
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
}));

vi.mock("./areaHostStore", () => ({
  openAreaView: mocks.openAreaView,
}));

vi.mock("./action-result", () => ({
  parseActionResult: vi.fn((result: unknown) => ({ parsed: result })),
}));

const contribution: PluginContribution = {
  plugin: "demo",
  pluginName: "Demo",
  id: "translate",
  surface: "entry.contextmenu",
  action: "translate",
  label: "翻译",
  selection: "multi",
  refresh: ["entries"],
};

const selection = { entryIds: ["1", "2"] };

function setup(item: PluginContribution = contribution) {
  const queryClient = new QueryClient({
    defaultOptions: {
      queries: { retry: false },
      mutations: { retry: false },
    },
  });
  const invalidate = vi.spyOn(queryClient, "invalidateQueries");
  const wrapper = ({ children }: { children: React.ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
  const { result } = renderHook(() => useInvokePluginAction(item), { wrapper });
  return { result, invalidate };
}

/** 最近一次调用传给接口的 body（断言「原样透传」用）。 */
function lastBody(): Record<string, unknown> {
  const call = mocks.invokePluginAction.mock.calls.at(-1);
  if (!call) throw new Error("invokePluginAction 没被调用");
  return call[2] as Record<string, unknown>;
}

describe("useInvokePluginAction", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("成功：把 plugin/action 与 surface+selection+config 传给接口，并弹插件给的提示", async () => {
    mocks.invokePluginAction.mockResolvedValue({ message: "已翻译 2 条" });
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({
        selection,
        config: { target: "zh" },
      });
    });

    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "demo",
      "translate",
      {
        surface: "entry.contextmenu",
        selection,
        config: { target: "zh" },
      },
    );

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("已翻译 2 条"),
    );
  });

  it("dialog 结果压进全局结果模态框（kind=result），无 message 时不弹空 toast", async () => {
    const dialogResult: PluginInvokeResult = {
      kind: "dialog",
      message: "",
      payload: { title: "只读链接", body: "正文", copy: "https://e.x/abc" },
    };
    mocks.invokePluginAction.mockResolvedValue(dialogResult);
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection });
    });

    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "result",
      plugin: "demo",
      response: { parsed: dialogResult },
    });
    expect(mocks.showToast).not.toHaveBeenCalled();
  });

  it("pageModal 结果压进全局 pageModal 视图（带 title/page/size/context），不弹空 toast", async () => {
    const pageModalResult: PluginInvokeResult = {
      kind: "pageModal",
      message: "",
      payload: {
        title: "分享文件夹",
        page: "dialog.html",
        size: "md",
        context: { targetType: "folder", targetId: 12, targetName: "技术" },
      },
    };
    mocks.invokePluginAction.mockResolvedValue(pageModalResult);
    vi.mocked(parseActionResult).mockReturnValueOnce({
      kind: "pageModal",
      title: "分享文件夹",
      page: "dialog.html",
      size: "md",
      context: { targetType: "folder", targetId: 12, targetName: "技术" },
    });
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection });
    });

    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "pageModal",
      plugin: "demo",
      spec: {
        title: "分享文件夹",
        page: "dialog.html",
        size: "md",
        context: { targetType: "folder", targetId: 12, targetName: "技术" },
      },
    });
    expect(mocks.showToast).not.toHaveBeenCalled();
  });

  it("formModal 结果解析 FormSpec 后压进宿主表单模态框（带 surface/selection），非法 payload 回落结果模态框", async () => {
    const payload = {
      title: "分享文件夹「技术」",
      fields: [
        {
          key: "expiryDays",
          type: "select",
          label: "有效期",
          default: "30",
          options: [
            { value: "30", label: "30 天" },
            { value: "0", label: "永久" },
          ],
        },
        { key: "webEnabled", type: "switch", label: "开放网页版", default: true },
      ],
      rules: [{ type: "anyOf", keys: ["expiryDays", "webEnabled"], message: "必选其一" }],
      submit: { action: "createLink", label: "生成链接", surface: "settings.section" },
    };
    mocks.invokePluginAction.mockResolvedValueOnce({
      kind: "formModal",
      message: "",
      payload,
    });
    const { result } = setup();
    await act(async () => {
      await result.current.mutateAsync({ selection });
    });
    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "formModal",
      plugin: "demo",
      surface: "entry.contextmenu",
      selection,
      spec: expect.objectContaining({
        title: "分享文件夹「技术」",
        fields: expect.arrayContaining([
          expect.objectContaining({ key: "expiryDays", defaultValue: "30" }),
          expect.objectContaining({ key: "webEnabled", defaultValue: true }),
        ]),
      }),
    });
    expect(mocks.showToast).not.toHaveBeenCalled();

    mocks.openAreaView.mockClear();
    const invalid = { kind: "formModal", payload: { ...payload, title: "  " } };
    mocks.invokePluginAction.mockResolvedValueOnce(invalid);
    await act(async () => {
      await result.current.mutateAsync({ selection });
    });
    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "result",
      plugin: "demo",
      response: { parsed: invalid },
    });
  });

  it("linkResult 结果解析 LinkResultSpec 后压进宿主链接结果模态框；不安全 URL 整份回落结果模态框", async () => {
    const payload = {
      title: "分享链接已生成",
      items: [
        { label: "网页", url: "https://krss.example/share/abc", open: true },
        { label: "JSON", url: "/share/abc/json" },
      ],
    };
    mocks.invokePluginAction.mockResolvedValueOnce({
      kind: "linkResult",
      message: "",
      payload,
    });
    const { result } = setup();
    await act(async () => {
      await result.current.mutateAsync({ selection });
    });
    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "linkResult",
      plugin: "demo",
      spec: expect.objectContaining({ title: "分享链接已生成" }),
    });

    mocks.openAreaView.mockClear();
    const invalid = {
      kind: "linkResult",
      payload: { title: "x", items: [{ label: "网页", url: "javascript:alert(1)" }] },
    };
    mocks.invokePluginAction.mockResolvedValueOnce(invalid);
    await act(async () => {
      await result.current.mutateAsync({ selection });
    });
    expect(mocks.openAreaView).toHaveBeenCalledWith({
      kind: "result",
      plugin: "demo",
      response: { parsed: invalid },
    });
  });

  it("refresh 里的 feeds → invalidateQueries({queryKey:[\"feeds\"]})", async () => {
    mocks.invokePluginAction.mockResolvedValue({ refresh: ["feeds"] });
    const { result, invalidate } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection });
    });

    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["feeds"] });
  });

  it("refresh 里的 decorations → invalidateQueries({queryKey:[\"decorations\"]})", async () => {
    // 56-32：标注插件高亮后回 refresh:["decorations"]，阅读器要立刻重画标记。
    mocks.invokePluginAction.mockResolvedValue({ refresh: ["decorations"] });
    const { result, invalidate } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection });
    });

    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["decorations"] });
  });

  it("失败：把后端错误消息弹成 error 提示", async () => {
    mocks.invokePluginAction.mockRejectedValue(new Error("插件超时"));
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection }).catch(() => undefined);
    });

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("插件超时"),
    );
  });

  // 插件导出的两条路（56-33）：有导出目录就落盘、没有就回落浏览器下载。
  describe("导出文件", () => {
    let clickSpy: ReturnType<typeof vi.fn<() => void>>;

    beforeEach(() => {
      mocks.exportPluginFiles.mockReset();
      clickSpy = vi.fn<() => void>();
      vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(() => clickSpy());
      // jsdom 没有 createObjectURL
      (URL as unknown as { createObjectURL: unknown }).createObjectURL = vi.fn(() => "blob:x");
      (URL as unknown as { revokeObjectURL: unknown }).revokeObjectURL = vi.fn();
    });

    it("写进导出目录：提示落盘位置，不再弹下载", async () => {
      mocks.invokePluginAction.mockResolvedValue({
        message: "已导出",
        files: [{ filename: "笔记.md", content: "# x" }],
      });
      mocks.exportPluginFiles.mockResolvedValue({ paths: ["/vault/笔记.md"] });
      const { result } = setup();

      await act(async () => {
        await result.current.mutateAsync({ selection: { entryIds: ["1"] } });
      });

      await waitFor(() =>
        expect(mocks.exportPluginFiles).toHaveBeenCalledWith([
          { name: "笔记.md", content: "# x" },
        ]),
      );
      await waitFor(() =>
        expect(mocks.showToast).toHaveBeenCalledWith("已写入 /vault"),
      );
      expect(clickSpy).not.toHaveBeenCalled();
    });

    it("没配导出目录（后端 400）：回落浏览器下载", async () => {
      mocks.invokePluginAction.mockResolvedValue({
        files: [{ filename: "笔记.md", content: "# x" }],
      });
      mocks.exportPluginFiles.mockRejectedValue(new Error("未设置导出目录"));
      const { result } = setup();

      await act(async () => {
        await result.current.mutateAsync({ selection: { entryIds: ["1"] } });
      });

      await waitFor(() => expect(clickSpy).toHaveBeenCalledTimes(1));
    });
  });

  describe("K0 · F1：query / payload 原样透传", () => {
    it("入参：query 与 payload 原样进 body，不改写、不裁剪", async () => {
      mocks.invokePluginAction.mockResolvedValue({});
      const { result } = setup();
      const payload = {
        key: "row-1",
        props: { title: "订阅源 A", nested: { deep: [1, 2, 3] } },
      };

      await act(async () => {
        await result.current.mutateAsync({ selection: { entryIds: [] }, query: "关键词", payload });
      });

      expect(mocks.invokePluginAction).toHaveBeenCalledWith("demo", "translate", {
        surface: "entry.contextmenu",
        selection: { entryIds: [] },
        config: undefined,
        params: undefined,
        query: "关键词",
        payload,
      });
      // 同一份引用：宿主没有在中间复制 / 改写
      expect(lastBody().payload).toBe(payload);
    });

    it("出参：插件回答里的 payload 原样回到调用方手里（以前被丢掉了）", async () => {
      const payload = { items: [{ key: "a", props: { title: "A" } }], total: 1 };
      mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload });
      const { result } = setup();

      let returned: PluginInvokeResult | undefined;
      await act(async () => {
        returned = await result.current.mutateAsync({ selection: { entryIds: [] } });
      });

      expect(returned?.kind).toBe("data");
      expect(returned?.payload).toBe(payload);
    });

    it("空 query 也照样传（宿主不替插件猜「要不要省掉」）", async () => {
      mocks.invokePluginAction.mockResolvedValue({});
      const { result } = setup();

      await act(async () => {
        await result.current.mutateAsync({ selection: { entryIds: [] }, query: "" });
      });

      expect(lastBody().query).toBe("");
    });

    it("payload 缺省时字段为 undefined（后端按 JSON 省略）", async () => {
      mocks.invokePluginAction.mockResolvedValue({});
      const { result } = setup();

      await act(async () => {
        await result.current.mutateAsync({ selection: { entryIds: [] } });
      });

      expect(lastBody().payload).toBeUndefined();
      expect(lastBody().query).toBeUndefined();
    });
  });

  it("hostOps 失败回执：优先弹 errors，不弹插件的成功文案", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      kind: "hostOps",
      message: "已更新订阅地址",
      payload: { ok: false, applied: 0, errors: ["feed.updateUrl(1): 订阅地址已存在"] },
      refresh: ["feeds"],
    });
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection: { feedIds: ["1"] } });
    });

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith(
        "feed.updateUrl(1): 订阅地址已存在",
      ),
    );
    expect(mocks.showToast).not.toHaveBeenCalledWith("已更新订阅地址");
  });

  it("hostOps 成功回执：弹插件提供的成功提示", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      kind: "hostOps",
      message: "已更新订阅地址",
      payload: { ok: true, applied: 1, errors: [] },
      refresh: ["feeds", "entries"],
    });
    const { result } = setup();

    await act(async () => {
      await result.current.mutateAsync({ selection: { feedIds: ["1"] } });
    });

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith("已更新订阅地址"),
    );
  });
});
