import { beforeEach, describe, expect, it, vi } from "vitest";

type UISettingsModule = typeof import("./useUISettings");

async function freshModule(): Promise<UISettingsModule> {
  vi.resetModules();
  return await import("./useUISettings");
}

beforeEach(() => {
  localStorage.clear();
  Object.defineProperty(window, "innerWidth", {
    value: 1024,
    configurable: true,
  });
});

describe("实验布局批：articleLayout 归一与预设", () => {
  it("articleLayoutPreset：rows → bottom + cover；list/inoreader → right/down + 不 cover", async () => {
    const mod = await freshModule();
    expect(mod.articleLayoutPreset("rows")).toEqual({
      articlePushDirection: "bottom",
      articleCoverList: true,
    });
    expect(mod.articleLayoutPreset("list")).toEqual({
      articlePushDirection: "right",
      articleCoverList: false,
    });
    expect(mod.articleLayoutPreset("inoreader")).toEqual({
      articlePushDirection: "down",
      articleCoverList: false,
    });
  });

  it("setArticleLayout 自动套预设：rows 切到从下+覆盖，list 切到从右+不覆盖", async () => {
    const mod = await freshModule();
    const { renderHook, act } = await import("@testing-library/react");
    const { result } = renderHook(() => mod.useUISettingActions());

    act(() => result.current.setArticleLayout("rows"));
    expect(mod.getUISettings().articleLayout).toBe("rows");
    expect(mod.getUISettings().articlePushDirection).toBe("bottom");
    expect(mod.getUISettings().articleCoverList).toBe(true);

    // 预设后可手改，手改不应被覆盖（除非再次切换布局）
    act(() => mod.setUISetting("articleCoverList", false));
    expect(mod.getUISettings().articleCoverList).toBe(false);

    act(() => result.current.setArticleLayout("list"));
    expect(mod.getUISettings().articleLayout).toBe("list");
    expect(mod.getUISettings().articlePushDirection).toBe("right");
    expect(mod.getUISettings().articleCoverList).toBe(false);
  });
});

describe("实验布局批：门控可见性 resolveExperimentalLayoutVisibility", () => {
  const base = {
    experimentalFeaturesEnabled: false,
    experimentalPictureHover: true,
    experimentalArticleRows: true,
  };

  it("总开关关闭时两项全隐藏（即便单项为 true）", async () => {
    const mod = await freshModule();
    expect(mod.resolveExperimentalLayoutVisibility(base)).toEqual({
      pictureHover: false,
      articleRows: false,
    });
  });

  it("总开关开启时按单项分别可见", async () => {
    const mod = await freshModule();
    expect(
      mod.resolveExperimentalLayoutVisibility({
        ...base,
        experimentalFeaturesEnabled: true,
        experimentalArticleRows: false,
      }),
    ).toEqual({
      pictureHover: true,
      articleRows: false,
    });
  });

  it("默认设置：总开关与两个单开关全为 false（默认关闭）", async () => {
    const mod = await freshModule();
    expect(mod.defaultUISettings.experimentalFeaturesEnabled).toBe(false);
    expect(mod.defaultUISettings.experimentalPictureHover).toBe(false);
    expect(mod.defaultUISettings.experimentalArticleRows).toBe(false);
    expect(mod.defaultUISettings.articlePushDirection).toBe("right");
    expect(mod.defaultUISettings.articleCoverList).toBe(false);
  });
});
