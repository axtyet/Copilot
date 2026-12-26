import { beforeEach, describe, expect, it, vi } from "vitest";
import { sanitizeBag, defaultUISettings } from "./useUISettings";

type UISettingsModule = typeof import("./useUISettings");

async function freshModule(): Promise<UISettingsModule> {
  vi.resetModules();
  return await import("./useUISettings");
}

function setWindowWidth(width: number): void {
  Object.defineProperty(window, "innerWidth", { value: width, configurable: true });
}

beforeEach(() => {
  localStorage.clear();
  setWindowWidth(1024);
});

describe("文章视图展示方式 articleLayout（reader-transition 批）", () => {
  it("默认 list（= 今天的卡片列表，行为零变化）", async () => {
    const mod = await freshModule();
    expect(mod.defaultUISettings.articleLayout).toBe("list");
    expect(mod.getUISettings().articleLayout).toBe("list");
  });

  it("可在 list / rows 间切换，并落进 shared（跨设备一致）", async () => {
    const mod = await freshModule();
    mod.setUISetting("articleLayout", "rows");
    expect(mod.getUISettings().articleLayout).toBe("rows");

    const raw = JSON.parse(localStorage.getItem("krss-ui-settings") ?? "{}");
    expect(raw.shared?.articleLayout).toBe("rows");

    mod.setUISetting("articleLayout", "list");
    expect(mod.getUISettings().articleLayout).toBe("list");
  });

  it("setArticleLayout action 与直接写键等价", async () => {
    const mod = await freshModule();
    const { renderHook, act } = await import("@testing-library/react");
    const { useUISettingActions } = mod;
    const { result } = renderHook(() => useUISettingActions());
    act(() => {
      result.current.setArticleLayout("rows");
    });
    expect(mod.getUISettings().articleLayout).toBe("rows");
  });
});

describe("articleLayout / pictureLayout 旧值回落", () => {
  it("已下线的文章 hover 档 / 照片墙 wall、历史 masonry 档被白名单丢弃并回落默认", async () => {
    const mod = await freshModule();
    for (const badArticle of ["hover", "rows-legacy", "GRID", 1, true, null]) {
      const bag = sanitizeBag({ articleLayout: badArticle });
      expect("articleLayout" in bag).toBe(false);
    }
    for (const badPicture of ["wall", "masonry", "hover-legacy", 1, true, null]) {
      const bag = sanitizeBag({ pictureLayout: badPicture });
      expect("pictureLayout" in bag).toBe(false);
    }
    // 合法值照常保留
    expect(sanitizeBag({ articleLayout: "rows" }).articleLayout).toBe("rows");
    expect(sanitizeBag({ articleLayout: "inoreader" }).articleLayout).toBe(
      "inoreader",
    );
    expect(sanitizeBag({ pictureLayout: "hover" }).pictureLayout).toBe(
      "hover",
    );
    void mod;
  });

  it("旧 localStorage 里存着 articleLayout=hover / pictureLayout=wall 时读取后回落 list / grid", async () => {
    localStorage.setItem(
      "krss-ui-settings",
      JSON.stringify({
        shared: { articleLayout: "hover", pictureLayout: "wall" },
        device: {
          desktop: { pictureLayout: "masonry" },
          mobile: {},
        },
      }),
    );
    const mod = await freshModule();
    expect(mod.getUISettings().articleLayout).toBe("list");
    expect(mod.getUISettings().pictureLayout).toBe("grid");
    expect(defaultUISettings.articleLayout).toBe("list");
    expect(defaultUISettings.pictureLayout).toBe("grid");
  });
});
