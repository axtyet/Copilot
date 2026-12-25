import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("@/api", () => ({
  getAuthToken: vi.fn(),
  getUISettings: vi.fn(),
  putUISettings: vi.fn(),
}));

import { getAuthToken, getUISettings, putUISettings } from "@/api";
import type {
  UISettingsPackage,
  UISettingsPayload,
  UISettingsResponse,
  UISettingsTheme,
  UISettingsThemeLibrary,
} from "@/types/settings";
import { SETTINGS_SYNC_FAILED_EVENT } from "./settings-saved";
import { LS_KEYS, readLocalValue, removeLocalValue, writeLocalValue } from "./settings-storage";
import {
  SETTINGS_FLUSH_DEBOUNCE_MS,
  buildSettingsPayload,
  currentDeviceClass,
  flushSettingsNow,
  initSettingsSync,
  installSettingsFlushOnHide,
  markUiSettingsChanged,
  mergeUiPackage,
  registerSettingsGroup,
  resetSettingsSyncForTests,
  scheduleSettingsFlush,
  snapshotChangedGroups,
  type SettingsGroupValues,
} from "./settings-sync";

/**
 * 21 批（2026-09-18）：界面设置的「本地 ↔ 服务端」同步引擎。
 *
 * 这里测的是**引擎本身**（合批、合并、首次迁移、失败重试），
 * 具体设置项由各组自己注册 read/apply —— 测试里注册的是替身，不碰真实设置模块。
 */
const mockedGetAuthToken = vi.mocked(getAuthToken);
const mockedGetUISettings = vi.mocked(getUISettings);
const mockedPutUISettings = vi.mocked(putUISettings);

interface FakeGroupValues {
  ui: UISettingsPackage;
  theme: UISettingsTheme;
  lang: string;
  sidebar: Record<string, boolean>;
  themeLibrary: UISettingsThemeLibrary;
}

const local: FakeGroupValues = {
  ui: {
    shared: { cardPreviewLines: 3 },
    device: { desktop: { feedColWidth: 256 }, mobile: { feedColWidth: 120 } },
  },
  theme: { mode: "dark", lightTheme: "stone", darkTheme: "nord-dark" },
  lang: "zh",
  sidebar: { tech: true },
  themeLibrary: { themes: [] },
};

let applied: Partial<FakeGroupValues> = {};

function registerFakeGroups(): void {
  registerSettingsGroup({
    key: "ui",
    read: () => local.ui,
    apply: (value) => {
      applied.ui = value;
      local.ui = value;
    },
  });
  registerSettingsGroup({
    key: "ui.theme",
    read: () => local.theme,
    apply: (value) => {
      applied.theme = value;
      local.theme = value;
    },
  });
  registerSettingsGroup({
    key: "ui.lang",
    read: () => local.lang,
    apply: (value) => {
      applied.lang = value;
      local.lang = value;
    },
  });
  registerSettingsGroup({
    key: "ui.sidebar_state",
    read: () => local.sidebar,
    apply: (value) => {
      applied.sidebar = value;
      local.sidebar = value;
    },
  });
  registerSettingsGroup({
    key: "ui.theme_library",
    read: () => local.themeLibrary,
    apply: (value) => {
      local.themeLibrary = value;
    },
  });
}

/**
 * 取第 n 次 PUT 的 payload。
 * 直接写 `mock.calls[0][0]` 在 noUncheckedIndexedAccess 下是 `T | undefined`，
 * tsc 会报 TS2532 —— 这里收口成一个带断言的取值函数，断言失败也给得出原因。
 */
function sentPayload(index = 0): UISettingsPayload {
  const call = mockedPutUISettings.mock.calls[index];
  if (!call) throw new Error(`期望有第 ${index + 1} 次 PUT，实际没有`);
  return call[0];
}

function emptyRemote(): UISettingsResponse {
  return {
    ui: {},
    theme: {},
    lang: "",
    sidebarState: {},
    empty: true,
  };
}

function serverRemote(): UISettingsResponse {
  return {
    ui: {
      shared: { cardPreviewLines: 9 },
      device: { desktop: { feedColWidth: 300 }, mobile: { feedColWidth: 150 } },
    },
    theme: { mode: "light", lightTheme: "leaf", darkTheme: "nord-dark" },
    lang: "en",
    sidebarState: { news: false },
    empty: false,
  };
}

beforeEach(() => {
  vi.useFakeTimers();
  localStorage.clear();
  applied = {};
  resetSettingsSyncForTests();
  registerFakeGroups();
  local.ui = {
    shared: { cardPreviewLines: 3 },
    device: { desktop: { feedColWidth: 256 }, mobile: { feedColWidth: 120 } },
  };
  local.theme = { mode: "dark", lightTheme: "stone", darkTheme: "nord-dark" };
  local.lang = "zh";
  local.sidebar = { tech: true };
  local.themeLibrary = { themes: [] };

  mockedGetAuthToken.mockReturnValue("token");
  mockedGetUISettings.mockResolvedValue(emptyRemote());
  mockedPutUISettings.mockResolvedValue(emptyRemote());
});

afterEach(() => {
  vi.useRealTimers();
  vi.clearAllMocks();
});

describe("设备档（尺寸类按设备分套）", () => {
  it("按 768px 断点分 desktop / mobile（与 useIsMobile 同一条）", () => {
    expect(currentDeviceClass()).toBe("desktop");

    const original = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      value: 500,
      configurable: true,
    });
    expect(currentDeviceClass()).toBe("mobile");
    Object.defineProperty(window, "innerWidth", {
      value: original,
      configurable: true,
    });
  });

  it("推给服务端时：当前设备那一档用本地的，另一档保留服务端的", () => {
    const merged = mergeUiPackage(serverRemote().ui, local.ui, "desktop", [
      "cardPreviewLines",
    ]);

    expect(merged.shared).toEqual({ cardPreviewLines: 3 });
    expect(merged.device?.desktop?.feedColWidth).toBe(256);
    // 手机上那档没被桌面端覆盖掉 —— 这条就是「别把桌面列宽同步到手机」的判据
    expect(merged.device?.mobile?.feedColWidth).toBe(150);
  });

  /**
   * 28-9：`shared` 里的键**只有本机声明「动过」的才盖**，其余保留服务端的。
   *
   * 反例就是修复前的行为：整份拿本地盖上去，于是另一台设备刚改的别的设置被一起盖掉
   * （单设备永远碰不到，多设备就是丢改动）。
   */
  it("shared：只盖本机动过的键，别的键保留服务端的（28-9）", () => {
    // 服务端有 cardPreviewLines=9（另一台设备改的），本机只动过 pictureMultiStack
    const remote = {
      shared: { cardPreviewLines: 9, pictureMultiStack: false },
      device: {},
    };
    const merged = mergeUiPackage(
      remote,
      { shared: { cardPreviewLines: 3, pictureMultiStack: true }, device: {} },
      "desktop",
      ["pictureMultiStack"],
    );

    // 本机动过的键盖上去
    expect(merged.shared?.pictureMultiStack).toBe(true);
    // 本机没动过的键保留服务端那份 —— 修复前这里会是 3（把对方的值盖掉）
    expect(merged.shared?.cardPreviewLines).toBe(9);
  });

  it("shared：服务端那一份本来就是空的时，整份以本地为基线（首次迁移 / 新账号）", () => {
    const merged = mergeUiPackage(
      { shared: {}, device: {} },
      { shared: { cardPreviewLines: 3 }, device: {} },
      "desktop",
      [],
    );

    expect(merged.shared?.cardPreviewLines).toBe(3);
  });

  it("服务端没有另一档时回落到本地值", () => {
    const merged = mergeUiPackage(
      { shared: {}, device: { desktop: { feedColWidth: 300 } } },
      local.ui,
      "desktop",
    );
    expect(merged.device?.mobile?.feedColWidth).toBe(120);
  });
});

describe("buildSettingsPayload（只发改过的组）", () => {
  /** 同步模块按「组键」取值（`ui` / `ui.theme` / …），这里的替身按同一套键名给 */
  function groupValues(): SettingsGroupValues {
    return {
      ui: local.ui,
      "ui.theme": local.theme,
      "ui.lang": local.lang,
      "ui.sidebar_state": local.sidebar,
      "ui.theme_library": { themes: [] },
    };
  }

  it("没碰过的组不进 payload（服务端那几项原样不动）", () => {
    const payload = buildSettingsPayload(serverRemote(), groupValues(), [
      "ui.theme",
    ]);
    expect(payload.theme).toEqual(local.theme);
    expect(payload.ui).toBeUndefined();
    expect(payload.lang).toBeUndefined();
    expect(payload.sidebarState).toBeUndefined();
  });

  it("四组都碰过时四组都在", () => {
    const payload = buildSettingsPayload(serverRemote(), groupValues(), [
      "ui",
      "ui.theme",
      "ui.lang",
      "ui.sidebar_state",
    ]);
    expect(Object.keys(payload).sort()).toEqual([
      "lang",
      "sidebarState",
      "theme",
      "ui",
    ]);
  });
});

describe("未登录 / 未初始化：只写本地 + 打脏标记", () => {
  it("没有 token 时改动不请求服务端，只留脏标记（登录后再推）", async () => {
    mockedGetAuthToken.mockReturnValue(null);

    scheduleSettingsFlush("ui.theme");
    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS * 2);

    expect(mockedPutUISettings).not.toHaveBeenCalled();
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");
  });

  it("initSettingsSync 未登录时直接返回，不发请求", async () => {
    mockedGetAuthToken.mockReturnValue(null);

    await initSettingsSync();

    expect(mockedGetUISettings).not.toHaveBeenCalled();
    expect(mockedPutUISettings).not.toHaveBeenCalled();
  });
});

describe("initSettingsSync：首次迁移 vs 服务端为准", () => {
  it("服务端一条都没存过（empty）→ 把本地这份当基线推上去", async () => {
    await initSettingsSync();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    const payload = sentPayload();
    expect(payload.ui).toEqual(local.ui);
    expect(payload.theme).toEqual(local.theme);
    expect(payload.lang).toBe("zh");
    expect(payload.sidebarState).toEqual({ tech: true });
    // 推上去就算对齐了，脏标记要清掉
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("服务端有值 → 以服务端为准覆盖本地四组，不反向写", async () => {
    mockedGetUISettings.mockResolvedValue(serverRemote());

    await initSettingsSync();

    expect(mockedPutUISettings).not.toHaveBeenCalled();
    expect(applied.ui).toEqual(serverRemote().ui);
    expect(applied.theme).toEqual({
      mode: "light",
      lightTheme: "leaf",
      darkTheme: "nord-dark",
    });
    expect(applied.lang).toBe("en");
    expect(applied.sidebar).toEqual({ news: false });
    expect(local.ui).toEqual(serverRemote().ui);
  });

  it("服务端 themeLibrary 为空、本地已有导入主题 → 初始化时补推到服务端（v2 存量迁移）", async () => {
    local.themeLibrary = {
      themes: [
        {
          id: "vsc-dracula-theme-theme-dracula-dracula-theme-soft",
          name: "Dracula Theme Soft",
          mode: "dark",
          source: "dracula-theme.theme-dracula",
          tokens: { "--background": "#282a36" },
          importedAt: 1,
        },
      ],
    };
    mockedGetUISettings.mockResolvedValue(serverRemote());

    await initSettingsSync();
    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS);

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().themeLibrary?.themes).toHaveLength(1);
  });

  it("服务端 themeLibrary 已有主题 → 以服务端为准，不反向补推", async () => {
    local.themeLibrary = { themes: [] };
    const remote = serverRemote();
    remote.themeLibrary = {
      themes: [
        {
          id: "vsc-one-dark-pro",
          name: "One Dark Pro",
          mode: "dark",
          source: "zhuangtongfa.material-theme",
          tokens: { "--background": "#282c34" },
          importedAt: 2,
        },
      ],
    };
    mockedGetUISettings.mockResolvedValue(remote);

    await initSettingsSync();
    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS);

    expect(mockedPutUISettings).not.toHaveBeenCalled();
    expect(local.themeLibrary.themes).toHaveLength(1);
  });

  it("本地有脏标记（离线时改的 / 上次推失败）→ 以本地为准补推一次（含 shared 子键）", async () => {
    // 先按服务端有值初始化一次（active=true，local.ui 会被服务端值覆盖）
    mockedGetUISettings.mockResolvedValue(serverRemote());
    await initSettingsSync();

    // 模拟「离线时改了一个 shared 子键」：本机把 cardPreviewLines 改回 3（服务端是 9）并记键
    local.ui = {
      shared: { cardPreviewLines: 3 },
      device: { desktop: { feedColWidth: 256 }, mobile: { feedColWidth: 120 } },
    };
    markUiSettingsChanged("cardPreviewLines");
    localStorage.setItem(LS_KEYS.settingsDirty.key, "1");
    mockedPutUISettings.mockClear();

    await initSettingsSync();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    // 关键：脏标记补推必须把本机改过的 shared 子键推上去，而不是拿服务端旧值原样回写
    expect(sentPayload().ui?.shared?.cardPreviewLines).toBe(3);
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("拉不到服务端（网络错）→ 不启用同步、事件可订阅；无真实改动不标脏（B2）", async () => {
    mockedGetUISettings.mockRejectedValue(new Error("network down"));
    const onFailed = vi.fn();
    window.addEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);

    await initSettingsSync();

    // 没有真实改动记录 → 不标脏（否则下次启动会把本地旧缓存四组全推、覆盖别设备）
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
    expect(onFailed).toHaveBeenCalledTimes(1);
    window.removeEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);
  });

  it("拉不到服务端但确有未推改动 → 保留脏标记，等下次重试", async () => {
    // 先造一笔真实改动（离线时 scheduleSettingsFlush 只标脏、不发请求）
    mockedGetAuthToken.mockReturnValue(null);
    local.lang = "zh";
    scheduleSettingsFlush("ui.lang");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");
    // 手动抹掉脏标记但保留改动组记录（区别「确有未推改动」与「假脏」的关键前提，
    // 否则 schedule 已置脏，下面的断言无论 catch 标不标脏都恒真）
    removeLocalValue(LS_KEYS.settingsDirty);
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
    expect(snapshotChangedGroups()).toContain("ui.lang");

    mockedGetAuthToken.mockReturnValue("token");
    mockedGetUISettings.mockRejectedValue(new Error("network down"));
    const onFailed = vi.fn();
    window.addEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);

    await initSettingsSync();

    // 确有未推改动 → catch 必须重新标脏，等下次重试（而非当作假脏清掉）
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");
    expect(onFailed).toHaveBeenCalledTimes(1);
    window.removeEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);
  });
});

describe("写服务端的合批（700ms 防抖）", () => {
  it("连续改动合成一次 PUT，且只带改过的那一组", async () => {
    await initSettingsSync(); // empty → 首次推送
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedGetUISettings.mockClear();
    mockedPutUISettings.mockClear();

    scheduleSettingsFlush("ui.theme");
    await vi.advanceTimersByTimeAsync(300);
    scheduleSettingsFlush("ui.theme"); // 300ms 内的第二次改动
    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS);

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    const payload = sentPayload();
    expect(payload.theme).toEqual(local.theme);
    expect(payload.ui).toBeUndefined();
    expect(payload.lang).toBeUndefined();
  });

  it("防抖窗口内没有改动就不发请求", async () => {
    await initSettingsSync();
    mockedPutUISettings.mockClear();

    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS * 3);

    expect(mockedPutUISettings).not.toHaveBeenCalled();
  });
});

describe("写服务端失败：可见提示 + 留着重试", () => {
  it("PUT 失败 → 发失败事件、留脏标记，下次改动重试成功", async () => {
    await initSettingsSync();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    const onFailed = vi.fn();
    window.addEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);

    mockedPutUISettings.mockRejectedValueOnce(new Error("500 internal"));
    scheduleSettingsFlush("ui.lang");
    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS);

    expect(onFailed).toHaveBeenCalledTimes(1);
    const failedEvent = onFailed.mock.calls[0]?.[0] as CustomEvent | undefined;
    expect(failedEvent?.detail).toBe("500 internal");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    // 改动没丢：再推一次就成功（这条是「不许静默失败」的落地）
    mockedPutUISettings.mockClear();
    mockedPutUISettings.mockResolvedValue(emptyRemote());
    await flushSettingsNow();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().lang).toBe("zh");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();

    window.removeEventListener(SETTINGS_SYNC_FAILED_EVENT, onFailed);
  });
});

describe("改动即置脏 + 卸载兜底（iPad 切走丢失修复）", () => {
  it("改动一进入防抖窗口就置脏标记（不等落盘、不等失败）", async () => {
    await initSettingsSync(); // empty → 首次推送，active=true
    mockedPutUISettings.mockClear();

    scheduleSettingsFlush("ui.lang");
    // 故意不推进定时器：模拟「改完立刻切走，防抖还没触发」
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");
    expect(mockedPutUISettings).not.toHaveBeenCalled();
  });

  it("正常落盘成功后清掉脏标记", async () => {
    await initSettingsSync();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    scheduleSettingsFlush("ui.lang");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    await vi.advanceTimersByTimeAsync(SETTINGS_FLUSH_DEBOUNCE_MS);

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("改动未落盘就「重启」→ 脏标记让下次启动以本地为准补推，不被服务端旧值覆盖", async () => {
    await initSettingsSync(); // 首次 empty 推送，active=true
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    local.lang = "zh"; // 本地改成 zh（服务端是 en）
    scheduleSettingsFlush("ui.lang"); // 进防抖窗口，但「页面被杀」定时器不触发
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    // 模拟重启：清内存态（定时器/pending/active），保留 localStorage（脏标记 + 本地值）
    resetSettingsSyncForTests();
    registerFakeGroups();
    mockedGetUISettings.mockResolvedValue(serverRemote()); // 服务端仍是旧值
    mockedPutUISettings.mockClear();

    await initSettingsSync();

    // 脏标记在 → 走「以本地为准补推」，PUT 带上本地 lang=zh，且推完清脏
    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().lang).toBe("zh");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("shared 子键改动未落盘就「重启」→ 重载后仍能把本地 shared 值补推上去（B1 回归）", async () => {
    await initSettingsSync(); // 首次 empty 推送，active=true
    mockedGetUISettings.mockResolvedValue(serverRemote()); // 服务端 shared.cardPreviewLines=9
    mockedPutUISettings.mockClear();

    // 本机改一个 shared 子键（非设备级，正是 scrollReadByView 这一类）：
    // 模拟 setUISetting 的两步——先记键、再排 flush
    local.ui = {
      shared: { cardPreviewLines: 5 },
      device: { desktop: { feedColWidth: 256 }, mobile: { feedColWidth: 120 } },
    };
    markUiSettingsChanged("cardPreviewLines");
    scheduleSettingsFlush("ui"); // 进防抖窗口，页面瞬间被杀，定时器不触发
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    // 模拟重启：内存态清空（localStorage 保留脏标记 + 改过的键表 + 本地值仍在 local）
    resetSettingsSyncForTests();
    registerFakeGroups();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    await initSettingsSync();

    // 关键：必须把本机 shared.cardPreviewLines=5 推上去，而不是把服务端 9 原样回写（B1）
    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().ui?.shared?.cardPreviewLines).toBe(5);
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("重载补推只推本机改过的组，不覆盖别的设备刚改的主题（S3）", async () => {
    await initSettingsSync();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    // 本机只改了 ui 组的一个 shared 键
    local.ui = {
      shared: { cardPreviewLines: 5 },
      device: { desktop: { feedColWidth: 256 }, mobile: { feedColWidth: 120 } },
    };
    markUiSettingsChanged("cardPreviewLines");
    // 本地主题缓存里是旧的 dark，而服务端此刻是 light（另一台设备改过）；本机没改主题、没记组
    local.theme = { mode: "dark", lightTheme: "stone", darkTheme: "nord-dark" };
    scheduleSettingsFlush("ui");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    resetSettingsSyncForTests();
    registerFakeGroups();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    await initSettingsSync();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    const p = sentPayload();
    expect(p.ui?.shared?.cardPreviewLines).toBe(5); // 改过的 ui 推上去
    expect(p.theme).toBeUndefined(); // 没改过的主题不覆盖服务端
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("上次启动拉取失败被误标脏（没有任何改动记录）→ 下次启动以服务端为准，绝不四组全推（B2 回归）", async () => {
    // 磁盘上只剩脏标记，但没有任何改动键/组记录（旧逻辑 catch 无条件标脏会留下这种状态）
    writeLocalValue(LS_KEYS.settingsDirty, "1");
    expect(snapshotChangedGroups()).toEqual([]);

    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    await initSettingsSync();

    // 不推任何东西 —— 尤其不能四组全推，把本地旧缓存盖到别的设备刚改的主题/语言/侧栏
    expect(mockedPutUISettings).not.toHaveBeenCalled();
    // 以服务端为准：本地被服务端值覆盖
    expect(local.theme).toEqual(serverRemote().theme);
    expect(local.lang).toBe("en");
    // 脏标记清掉，不留僵持
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("启动拉取失败但没有真实改动时不标脏（避免下次误判脏、四组全推，B2 回归）", async () => {
    mockedGetUISettings.mockRejectedValueOnce(new Error("network down"));

    await expect(initSettingsSync()).resolves.toBeUndefined();

    // 没有任何改动记录 → 不该留下脏标记
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBeNull();
  });

  it("推送 await 期间又改了同一组 → 该组保留待推送，重启后只补推它（B2 时序竞态回归）", async () => {
    await initSettingsSync(); // empty → 首次推送，active=true
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear(); // 清掉首次迁移那一次，避免下面计数混淆

    let resolvePut: (value: UISettingsResponse) => void = () => {};
    mockedPutUISettings.mockImplementationOnce(
      () =>
        new Promise<UISettingsResponse>((resolve) => {
          resolvePut = resolve;
        }),
    );

    // 先真正排进 pending，flush 才会走到 GET→PUT，且 PUT 悬在 await 上
    local.lang = "zh";
    scheduleSettingsFlush("ui.lang");
    const flushing = flushSettingsNow();
    for (let i = 0; i < 6; i++) await Promise.resolve();
    expect(mockedPutUISettings).toHaveBeenCalledTimes(1); // 这次是真的在飞

    // PUT 还在飞的时候，用户又改了同一组（lang）—— addChangedGroup 会因该组已在集合里而早返回
    local.lang = "fr";
    scheduleSettingsFlush("ui.lang");
    resolvePut(emptyRemote());
    await flushing;

    // 关键：只有 removeChangedGroups 用「排除仍在 pending 的组」的 filter，这一组才会留下来；
    // 退回旧的 removeChangedGroups(sending) 会把它删掉，下面两条断言即失败（非假绿）。
    expect(snapshotChangedGroups()).toContain("ui.lang");
    expect(readLocalValue(LS_KEYS.settingsDirty)).toBe("1");

    // 模拟重启
    resetSettingsSyncForTests();
    registerFakeGroups();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockReset();
    mockedPutUISettings.mockResolvedValue(emptyRemote());

    await initSettingsSync();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    const p = sentPayload();
    expect(p.lang).toBe("fr"); // 补推最新值
    expect(p.theme).toBeUndefined(); // 只补推改过的组，不四组全推
  });

  it("pagehide 触发兜底 flush，把待写入改动推上去", async () => {
    await initSettingsSync();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    installSettingsFlushOnHide();
    scheduleSettingsFlush("ui.lang"); // 进 pending，未推进定时器
    expect(mockedPutUISettings).not.toHaveBeenCalled();

    window.dispatchEvent(new Event("pagehide"));
    // 等异步 GET→PUT 跑完（fake timers 下用微任务推进）
    for (let i = 0; i < 8; i++) await Promise.resolve();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().lang).toBe("zh");
  });

  it("visibilitychange 转为 hidden 时触发兜底 flush", async () => {
    await initSettingsSync();
    mockedGetUISettings.mockResolvedValue(serverRemote());
    mockedPutUISettings.mockClear();

    installSettingsFlushOnHide();
    scheduleSettingsFlush("ui.lang");
    expect(mockedPutUISettings).not.toHaveBeenCalled();

    // jsdom 里改 visibilityState 需要 defineProperty
    Object.defineProperty(document, "visibilityState", {
      value: "hidden",
      configurable: true,
    });
    document.dispatchEvent(new Event("visibilitychange"));
    for (let i = 0; i < 8; i++) await Promise.resolve();

    expect(mockedPutUISettings).toHaveBeenCalledTimes(1);
    expect(sentPayload().lang).toBe("zh");

    // 还原，免得影响后续
    Object.defineProperty(document, "visibilityState", {
      value: "visible",
      configurable: true,
    });
  });
});
