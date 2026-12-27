import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, renderHook } from "@testing-library/react";
import { LS_KEYS } from "@/lib/settings-storage";
import { THEME_COLORS } from "@/styles/theme-colors";
import type { ImportedTheme } from "@/themes/imported-themes";
import { spyOnStorageWrites } from "@/test/storage-write-spy";

/**
 * 「当前选中的导入主题被**别处**删掉」时本窗口必须自愈。
 *
 * 缺陷形态：A 页删掉 B 页当前选中的导入主题 → B 页 `cached.lightTheme / darkTheme` 仍指向
 * 已删 id，`document.documentElement.dataset.theme` 指向一条**没有任何 CSS 规则**的主题，
 * 页面静默掉回默认配色直到刷新（外观页里那段回退只覆盖**本窗口**删除）。
 *
 * 覆盖两条得知「库变了」的路径：
 * - 别的标签页改库 → `storage` 事件 → imported-themes 补发 IMPORTED_THEMES_CHANGED_EVENT；
 * - 远端覆盖整库 / 别的模块手动广播 → 直接派发 IMPORTED_THEMES_CHANGED_EVENT。
 *
 * 每个用例各自 `vi.resetModules()` 重新导入模块；模块级监听**可注销**（重新注册前先摘掉上一份
 * handler），所以重评后只剩当前实例这一份监听。即便如此，被删的主题 id 每个用例仍各不相同、
 * `vsc-keep` 在**每个**用例的库里都在 —— 旧实例万一还挂着，也必然「无变化、什么都不做」。
 */
function mountMetas(): void {
  document.head.innerHTML = [
    '<meta name="theme-color" media="(prefers-color-scheme: light)" content="#000000" />',
    '<meta name="theme-color" media="(prefers-color-scheme: dark)" content="#000000" />',
  ].join("");
}

function metaContents(): (string | null)[] {
  return Array.from(
    document.querySelectorAll<HTMLMetaElement>('meta[name="theme-color"]'),
  ).map((meta) => meta.getAttribute("content"));
}

function imported(id: string): ImportedTheme {
  return {
    id,
    name: id,
    mode: "dark",
    source: `acme.${id}`,
    tokens: { "--background": "#101010", "--foreground": "#eeeeee" },
    importedAt: 1,
  };
}

/** 模拟「库内容被别处换掉」：库键还在、内容直接落盘（浏览器语义）。 */
function seedLibrary(themes: readonly ImportedTheme[]): void {
  window.localStorage.setItem(
    LS_KEYS.importedThemes.key,
    JSON.stringify(themes),
  );
}

function seedSelection(
  mode: string,
  lightTheme: string,
  darkTheme: string,
): void {
  window.localStorage.setItem(LS_KEYS.theme.key, mode);
  window.localStorage.setItem(LS_KEYS.lightTheme.key, lightTheme);
  window.localStorage.setItem(LS_KEYS.darkTheme.key, darkTheme);
}

/**
 * 重新导入 useTheme，并拿到**同一个**模块注册表里的 imported-themes 实例 ——
 * 必须同实例，否则第二个 imported-themes 会重复注册监听、把一次改动广播成多次。
 */
async function freshModules(): Promise<{
  theme: typeof import("./useTheme");
  library: typeof import("@/themes/imported-themes");
}> {
  vi.resetModules();
  const theme = await import("./useTheme");
  const library = await import("@/themes/imported-themes");
  return { theme, library };
}

beforeEach(() => {
  window.localStorage.clear();
  mountMetas();
  document.documentElement.dataset.theme = "";
  document.documentElement.className = "";
});

afterEach(() => {
  // 让 applyThemeColor 里挂起的 requestAnimationFrame 因主题不再匹配而直接返回
  document.documentElement.dataset.theme = "";
  document.documentElement.className = "";
  vi.restoreAllMocks();
});

describe("别的标签页删掉当前选中的导入主题 → 本窗口自愈", () => {
  it("storage 事件路径：回退内置暗色 + meta 跟齐 + 通知订阅者 + 落盘一次", async () => {
    const keep = imported("vsc-keep");
    const gone = imported("vsc-gone-storage");
    seedLibrary([keep, gone]);
    seedSelection("dark", "light", gone.id);

    const { theme } = await freshModules();
    const { result } = renderHook(() => theme.useTheme());

    expect(result.current.darkTheme).toBe(gone.id);
    expect(document.documentElement.dataset.theme).toBe(gone.id);

    const writes = spyOnStorageWrites();
    try {
      // 别的标签页把这条主题删了（库键还在、内容被换），storage 事件落到本窗口
      seedLibrary([keep]);
      act(() => {
        window.dispatchEvent(
          new StorageEvent("storage", {
            key: LS_KEYS.importedThemes.key,
            newValue: null,
          }),
        );
      });

      expect(result.current.darkTheme).toBe("dark");
      expect(document.documentElement.dataset.theme).toBe("dark");
      expect(metaContents()).toEqual([THEME_COLORS.dark, THEME_COLORS.dark]);
      expect(window.localStorage.getItem(LS_KEYS.darkTheme.key)).toBe("dark");
      // 回退只落本地一次
      expect(writes.countOf(LS_KEYS.theme.key)).toBe(1);
      expect(writes.countOf(LS_KEYS.lightTheme.key)).toBe(1);
      expect(writes.countOf(LS_KEYS.darkTheme.key)).toBe(1);
      // 绝不回推服务端：这是别的标签页删除导致的本地回退、不是用户操作
      expect(writes.countOf(LS_KEYS.settingsDirty.key)).toBe(0);
    } finally {
      writes.restore();
    }
  });

  it("IMPORTED_THEMES_CHANGED_EVENT 路径（远端覆盖整库 / 别的模块广播）：同样自愈", async () => {
    const keep = imported("vsc-keep");
    const gone = imported("vsc-gone-event");
    seedLibrary([keep, gone]);
    seedSelection("dark", "light", gone.id);

    const { theme, library } = await freshModules();
    const { result } = renderHook(() => theme.useTheme());

    expect(result.current.darkTheme).toBe(gone.id);
    expect(document.documentElement.dataset.theme).toBe(gone.id);

    const writes = spyOnStorageWrites();
    try {
      seedLibrary([keep]);
      act(() => {
        window.dispatchEvent(new Event(library.IMPORTED_THEMES_CHANGED_EVENT));
      });

      expect(result.current.darkTheme).toBe("dark");
      expect(document.documentElement.dataset.theme).toBe("dark");
      expect(metaContents()).toEqual([THEME_COLORS.dark, THEME_COLORS.dark]);
      expect(window.localStorage.getItem(LS_KEYS.darkTheme.key)).toBe("dark");
      expect(writes.countOf(LS_KEYS.darkTheme.key)).toBe(1);
      expect(writes.countOf(LS_KEYS.settingsDirty.key)).toBe(0);
    } finally {
      writes.restore();
    }
  });

  it("删掉的是没被选中的导入主题 → 主题与 meta 不变、不写盘、不通知订阅者", async () => {
    const keep = imported("vsc-keep");
    const other = imported("vsc-other");
    seedLibrary([keep, other]);
    seedSelection("dark", "light", keep.id);

    const { theme, library } = await freshModules();
    const { result } = renderHook(() => theme.useTheme());

    const before = metaContents();
    expect(result.current.darkTheme).toBe(keep.id);
    expect(document.documentElement.dataset.theme).toBe(keep.id);

    const writes = spyOnStorageWrites();
    try {
      // 别的标签页删掉的是 vsc-other（当前选中的是 vsc-keep）
      seedLibrary([keep]);
      act(() => {
        window.dispatchEvent(new Event(library.IMPORTED_THEMES_CHANGED_EVENT));
      });

      expect(result.current.darkTheme).toBe(keep.id);
      expect(document.documentElement.dataset.theme).toBe(keep.id);
      expect(metaContents()).toEqual(before);
      // 没有值失效 ⇒ 什么都不做：不写盘、不重绘
      expect(writes.countOf(LS_KEYS.theme.key)).toBe(0);
      expect(writes.countOf(LS_KEYS.lightTheme.key)).toBe(0);
      expect(writes.countOf(LS_KEYS.darkTheme.key)).toBe(0);
    } finally {
      writes.restore();
    }
  });

  it("本窗口删除（removeImportedTheme）路径不回归：回退内置 + 只广播一次（无循环）", async () => {
    const keep = imported("vsc-keep");
    const local = imported("vsc-local");
    seedLibrary([keep, local]);
    seedSelection("dark", "light", local.id);

    const { theme, library } = await freshModules();
    const { result } = renderHook(() => theme.useTheme());

    expect(document.documentElement.dataset.theme).toBe(local.id);

    let broadcasts = 0;
    const bump = () => {
      broadcasts += 1;
    };
    window.addEventListener(library.IMPORTED_THEMES_CHANGED_EVENT, bump);
    try {
      act(() => {
        library.removeImportedTheme(local.id);
      });

      expect(result.current.darkTheme).toBe("dark");
      expect(document.documentElement.dataset.theme).toBe("dark");
      expect(metaContents()).toEqual([THEME_COLORS.dark, THEME_COLORS.dark]);
      // 只有写路径那一次广播：useTheme 的回退不再派发事件 / 写主题库，不存在循环
      expect(broadcasts).toBe(1);
    } finally {
      window.removeEventListener(library.IMPORTED_THEMES_CHANGED_EVENT, bump);
    }
  });

  it("模块被重评（HMR / resetModules）后只剩一份监听：一次库变更只回退、只落盘一次", async () => {
    const keep = imported("vsc-keep");
    const gone = imported("vsc-gone-reload");
    seedLibrary([keep, gone]);
    seedSelection("dark", "light", gone.id);

    // 先导入一次（模拟重评前的旧模块实例：它的 handler 同样指向即将被删的主题）
    await freshModules();
    // 再重评一次：旧实例那份监听必须被摘掉，只剩新实例这一份
    const { theme, library } = await freshModules();
    const { result } = renderHook(() => theme.useTheme());

    expect(result.current.darkTheme).toBe(gone.id);

    const writes = spyOnStorageWrites();
    try {
      seedLibrary([keep]);
      act(() => {
        window.dispatchEvent(new Event(library.IMPORTED_THEMES_CHANGED_EVENT));
      });

      expect(result.current.darkTheme).toBe("dark");
      // 两份监听都在的话，旧实例那份也会回退 + 落盘 ⇒ 这里会数出 2
      expect(writes.countOf(LS_KEYS.theme.key)).toBe(1);
      expect(writes.countOf(LS_KEYS.lightTheme.key)).toBe(1);
      expect(writes.countOf(LS_KEYS.darkTheme.key)).toBe(1);
    } finally {
      writes.restore();
    }
  });
});
