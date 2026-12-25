import { beforeEach, describe, expect, it } from "vitest";
import { useFavoriteFilterStore } from "./favorite-filter-store";

const folders = [
  { source: "bilibili" as const, folder: "猫猫", count: 2 },
  { source: "zhihu" as const, folder: "赞同的回答", count: 1 },
];

beforeEach(() => {
  useFavoriteFilterStore.setState({
    source: null,
    account: null,
    folder: null,
    scopeAutoLoadKey: null,
    kind: null,
    accountsBySource: {},
    folders: [],
    scopes: [],
    counts: {},
    kindCounts: {},
    total: 0,
    loaded: false,
  });
});

describe("useFavoriteFilterStore 收藏夹筛选", () => {
  it("选择收藏夹会自动对齐来源，切来源/账号会清掉收藏夹", () => {
    const store = useFavoriteFilterStore.getState();
    store.setFolder({ source: "zhihu", folder: "赞同的回答" });
    expect(useFavoriteFilterStore.getState().source).toBe("zhihu");
    expect(useFavoriteFilterStore.getState().folder).toEqual({
      source: "zhihu",
      folder: "赞同的回答",
    });

    useFavoriteFilterStore.getState().setAccount("ck_z1");
    expect(useFavoriteFilterStore.getState().account).toBe("ck_z1");
    expect(useFavoriteFilterStore.getState().folder).toBeNull();

    useFavoriteFilterStore.getState().setFolder({ source: "zhihu", folder: "赞同的回答" });
    useFavoriteFilterStore.getState().setSource("bilibili");
    expect(useFavoriteFilterStore.getState().folder).toBeNull();
    expect(useFavoriteFilterStore.getState().account).toBeNull();
  });

  it("用户主动选中的收藏夹只记录一次自动续拉标记，重选同一收藏夹不会重新触发", () => {
    useFavoriteFilterStore.getState().setFolder({ source: "bilibili", folder: "猫猫" });
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBe("bilibili:猫猫");

    useFavoriteFilterStore.getState().consumeScopeAutoLoad("bilibili:猫猫");
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBeNull();

    // 列表重挂载/重复点击同一收藏夹不会再产生新的自动续拉标记
    useFavoriteFilterStore.getState().setFolder({ source: "bilibili", folder: "猫猫" });
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBeNull();

    useFavoriteFilterStore.getState().setFolder({ source: "bilibili", folder: "三角洲" });
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBe("bilibili:三角洲");
    useFavoriteFilterStore.getState().consumeScopeAutoLoad("bilibili:猫猫");
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBe("bilibili:三角洲");

    useFavoriteFilterStore.getState().setFolder(null);
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBeNull();
  });

  it("列表响应写回收藏夹分组与全局计数", () => {
    useFavoriteFilterStore.getState().setCounts({
      counts: { bilibili: 2, zhihu: 1 },
      kindCounts: { video: 2 },
      folders,
      total: 3,
    });
    const state = useFavoriteFilterStore.getState();
    expect(state.loaded).toBe(true);
    expect(state.total).toBe(3);
    expect(state.folders).toEqual(folders);
    expect(state.kindCounts).toEqual({ video: 2 });
  });

  it("列表响应写回分页抓取进度，进度变化时更新", () => {
    const scopes = [
      {
        id: "1",
        source: "bilibili" as const,
        account: "ck_1",
        kind: "bilibili_folder",
        folder: "猫猫",
        title: "猫猫",
        loaded: 20,
        total: 45,
        hasMore: true,
      },
    ];
    useFavoriteFilterStore.getState().setCounts({
      counts: { bilibili: 20 },
      folders,
      scopes,
      total: 20,
    });
    expect(useFavoriteFilterStore.getState().scopes).toEqual(scopes);

    // 内容相同的轮询不重复写入（保留原 scopes 引用）
    const beforeScopes = useFavoriteFilterStore.getState().scopes;
    useFavoriteFilterStore.getState().setCounts({
      counts: { bilibili: 20 },
      folders,
      scopes: [{ ...scopes[0]! }],
      total: 20,
    });
    expect(useFavoriteFilterStore.getState().scopes).toBe(beforeScopes);

    // 加载下一页后进度变化
    useFavoriteFilterStore.getState().setCounts({
      counts: { bilibili: 40 },
      folders,
      scopes: [{ ...scopes[0]!, loaded: 40, hasMore: false }],
      total: 40,
    });
    expect(useFavoriteFilterStore.getState().scopes[0]!.loaded).toBe(40);
    expect(useFavoriteFilterStore.getState().scopes[0]!.hasMore).toBe(false);
  });
});