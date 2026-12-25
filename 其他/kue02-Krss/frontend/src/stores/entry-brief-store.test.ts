import { beforeEach, describe, expect, it } from "vitest";
import { useEntryBriefStore } from "@/stores/entry-brief-store";

beforeEach(() => {
  useEntryBriefStore.setState({
    language: "",
    featureEnabled: false,
    items: {},
    pending: {},
  });
});

describe("entry-brief-store", () => {
  it("applyBatch 写入就绪与失败，并清掉对应 pending", () => {
    const store = useEntryBriefStore.getState();
    store.markPending(["1", "2"]);
    store.applyBatch("zh-CN", {
      "1": { brief: " 推荐 Foo：用途 + 功能。 ", status: "ready", provider: "p", model: "m" },
      "2": { status: "failed", error: "boom" },
    });
    const state = useEntryBriefStore.getState();
    expect(state.items["1"]?.brief).toBe("推荐 Foo：用途 + 功能。");
    expect(state.items["1"]?.status).toBe("ready");
    expect(state.items["2"]?.status).toBe("failed");
    expect(state.pending).toEqual({});
  });

  it("切换语言清空旧语言的一句话摘要", () => {
    const store = useEntryBriefStore.getState();
    store.applyBatch("zh-CN", { "1": { brief: "中文", status: "ready" } });
    expect(useEntryBriefStore.getState().items["1"]?.brief).toBe("中文");
    store.resetForLanguage("en-US");
    expect(useEntryBriefStore.getState().language).toBe("en-US");
    expect(useEntryBriefStore.getState().items).toEqual({});
  });

  it("applyBatch 发现响应语言变了也清空旧条目", () => {
    useEntryBriefStore.getState().applyBatch("zh-CN", {
      "1": { brief: "中文", status: "ready" },
    });
    useEntryBriefStore.getState().applyBatch("en-US", {
      "2": { brief: "English", status: "ready" },
    });
    const state = useEntryBriefStore.getState();
    expect(state.language).toBe("en-US");
    expect(state.items["1"]).toBeUndefined();
    expect(state.items["2"]?.brief).toBe("English");
  });

  it("pending 增删与 clearItem", () => {
    const store = useEntryBriefStore.getState();
    store.markPending(["a", "b"]);
    expect(useEntryBriefStore.getState().pending).toEqual({ a: true, b: true });
    store.clearPending(["a"]);
    expect(useEntryBriefStore.getState().pending).toEqual({ b: true });
    store.applyBatch("zh-CN", { b: { brief: "x", status: "ready" } });
    store.clearItem("b");
    expect(useEntryBriefStore.getState().items).toEqual({});
  });
});
