import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, render, waitFor } from "@testing-library/react";
import {
  getEntryCardDecorationState,
  invalidateEntryCardDecorations,
  resetEntryCardDecorations,
  useEntryCardDecoration,
  useEntryCardDecorations,
} from "./entry-card-decorations";

const requestMock = vi.hoisted(() => vi.fn());

vi.mock("@/api", () => ({
  request: requestMock,
}));

function Probe({ id }: { id: string }) {
  useEntryCardDecoration(id);
  return null;
}

function renderProbe(id: string) {
  return render(<Probe id={id} />);
}

function ListProbe({ ids }: { ids: string[] }) {
  const states = useEntryCardDecorations(ids);
  return (
    <div data-testid="list-states">
      {ids.map((id) => `${id}:${states.get(id) ?? "missing"}`).join(",")}
    </div>
  );
}

beforeEach(() => {
  resetEntryCardDecorations();
  requestMock.mockReset();
});

afterEach(() => {
  cleanup();
  resetEntryCardDecorations();
});

function idsOfCall(call: unknown[]): string[] {
  const url = call[0] as string;
  const params = new URLSearchParams(url.slice(url.indexOf("?")));
  return (params.get("ids") ?? "").split(",").filter(Boolean);
}

describe("entry-card-decorations 批量管理器", () => {
  it("同一 tick 内订阅的多个 id 合并成一次请求", async () => {
    requestMock.mockResolvedValue({
      decorations: {
        a: { kind: "blur" },
        b: {},
        c: { kind: "mosaic" },
      },
    });

    renderProbe("a");
    renderProbe("b");
    renderProbe("c");

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(1));
    const ids = idsOfCall(requestMock.mock.calls[0]!);
    expect(ids).toEqual(["a", "b", "c"]);

    expect(getEntryCardDecorationState("a")).toBe("blur");
    expect(getEntryCardDecorationState("b")).toBe("clear");
    expect(getEntryCardDecorationState("c")).toBe("clear");
  });

  it("超过 200 条按 ≤200 分片，拆成多批请求", async () => {
    requestMock.mockResolvedValue({ decorations: {} });
    const ids = Array.from({ length: 201 }, (_, index) => `e${index}`);

    for (const id of ids) renderProbe(id);

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    const first = idsOfCall(requestMock.mock.calls[0]!);
    const second = idsOfCall(requestMock.mock.calls[1]!);
    expect(first).toHaveLength(200);
    expect(second).toHaveLength(1);
    expect(new Set([...first, ...second])).toHaveLength(201);
  });

  it("请求失败会退避重试，重试成功则恢复正常状态", async () => {
    requestMock
      .mockRejectedValueOnce(new Error("boom"))
      .mockResolvedValueOnce({ decorations: { x: { kind: "blur" } } });

    renderProbe("x");

    expect(getEntryCardDecorationState("x")).toBe("unknown");
    await waitFor(
      () => expect(getEntryCardDecorationState("x")).toBe("blur"),
      { timeout: 1500 },
    );
    expect(requestMock).toHaveBeenCalledTimes(2);
  });

  it("连续失败重试耗尽后才降级为 clear，内容不被永久遮住", async () => {
    requestMock.mockRejectedValue(new Error("boom"));

    renderProbe("x");

    await waitFor(
      () => expect(getEntryCardDecorationState("x")).toBe("clear"),
      { timeout: 2000 },
    );
    expect(requestMock).toHaveBeenCalledTimes(3);
  });

  it("invalidate 后刷新失败时，已知 blur 的条目继续保持模糊不泄露", async () => {
    requestMock.mockResolvedValue({ decorations: { k: { kind: "blur" } } });
    renderProbe("k");

    await waitFor(() => expect(getEntryCardDecorationState("k")).toBe("blur"));
    const beforeCalls = requestMock.mock.calls.length;
    requestMock.mockRejectedValue(new Error("boom"));

    act(() => {
      invalidateEntryCardDecorations();
    });

    await waitFor(
      () => expect(requestMock.mock.calls.length).toBeGreaterThan(beforeCalls),
    );
    // 即使刷新失败并耗尽重试，之前已确认的 blur 也不能退回 clear。
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 800));
    });
    expect(getEntryCardDecorationState("k")).toBe("blur");
  });

  it("invalidate 清缓存并重取当前仍在订阅的条目", async () => {
    requestMock.mockResolvedValue({ decorations: { k: { kind: "blur" } } });
    renderProbe("k");

    await waitFor(() => expect(getEntryCardDecorationState("k")).toBe("blur"));
    const beforeCalls = requestMock.mock.calls.length;

    act(() => {
      invalidateEntryCardDecorations();
    });

    await waitFor(() =>
      expect(requestMock).toHaveBeenCalledTimes(beforeCalls + 1),
    );
    expect(getEntryCardDecorationState("k")).toBe("blur");
  });

  it("批量订阅 hook 为整批 id 取回状态并在返回后重渲染", async () => {
    requestMock.mockResolvedValue({
      decorations: { a: { kind: "blur" }, b: {} },
    });

    const { getByTestId } = render(<ListProbe ids={["a", "b"]} />);

    expect(getByTestId("list-states").textContent).toBe("a:unknown,b:unknown");
    await waitFor(() =>
      expect(getByTestId("list-states").textContent).toBe("a:blur,b:clear"),
    );
    expect(idsOfCall(requestMock.mock.calls[0]!)).toEqual(["a", "b"]);
  });

  it("卡片与批量订阅共用同一个 id 时引用计数，单方卸载不会取消订阅", async () => {
    requestMock.mockResolvedValue({ decorations: { k: { kind: "blur" } } });
    const single = render(<Probe id="k" />);
    render(<ListProbe ids={["k"]} />);
    await waitFor(() => expect(getEntryCardDecorationState("k")).toBe("blur"));

    single.unmount();
    const beforeCalls = requestMock.mock.calls.length;
    act(() => {
      invalidateEntryCardDecorations();
    });
    await waitFor(() =>
      expect(requestMock).toHaveBeenCalledTimes(beforeCalls + 1),
    );
    expect(getEntryCardDecorationState("k")).toBe("blur");
  });

  it("缺省 entryId 的同步查询视为无装饰", () => {
    expect(getEntryCardDecorationState(undefined)).toBe("clear");
    expect(getEntryCardDecorationState("missing")).toBe("unknown");
  });
});
