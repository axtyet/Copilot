/**
 * 21 批（2026-09-18）：界面设置的「本地 ↔ 服务端」同步。
 *
 * 背景：界面设置原先只存在浏览器 localStorage 里 —— 清缓存 / 换浏览器 / 换设备就全没了。
 * 这批把它们搬到服务端（`settings` 表的 `ui` / `ui.theme` / `ui.lang` / `ui.sidebar_state` 四个键），
 * localStorage 退化成**本地缓存**。
 *
 * 四条约定（用户拍板）：
 *   1. **尺寸类按设备分套**：列宽 / 整体缩放 / 侧栏显隐存 desktop / mobile 两档，
 *      不然桌面 256px 的列宽同步到手机上没法用；
 *   2. **写前先取再合并**：PUT 之前先 GET 当前包，只把自己改过的那几组盖上去，
 *      另一台设备的尺寸档原样保留（服务端不加乐观锁，靠这一步降低互相覆盖的面）；
 *   3. **本地缓存留着**：首屏照旧同步读 localStorage（不闪），服务端值拉回来再对账覆盖；
 *   4. **未登录/离线**：照写本地并打「脏标记」，登录后（或下次改动）一次性推上去；
 *      服务端一条都没存过（首次迁移）时以本地为准推上去。
 *
 * 谁负责什么：这个模块**不知道**任何具体设置项 —— 各组自己注册 `read` / `apply`
 * （见 useUISettings / useTheme / useCategoryState / lib/ui-lang.ts），
 * 免得同步逻辑与 25+ 个设置字段纠缠在一起。
 */
import { getAuthToken, getUISettings, putUISettings } from "@/api";
import type {
  UISettingsPackage,
  UISettingsPayload,
  UISettingsResponse,
  UISettingsTheme,
  UISettingsThemeLibrary,
} from "@/types/settings";
import { LS_KEYS, readLocalValue, removeLocalValue, writeLocalValue } from "./settings-storage";
import { notifySettingsSyncFailed } from "./settings-saved";

/** 设备档：与 useIsMobile 同一条断点（768px），两处必须一致，不然会出现「设置已按手机走、布局还是桌面」 */
export const SETTINGS_MOBILE_BREAKPOINT = 768;

export type SettingsDeviceClass = "desktop" | "mobile";

/** 写服务端的防抖：拖列宽 / 连续拨滑杆时只在停手后合成一次 PUT */
export const SETTINGS_FLUSH_DEBOUNCE_MS = 700;

export function currentDeviceClass(): SettingsDeviceClass {
  if (typeof window === "undefined") return "desktop";
  return window.innerWidth < SETTINGS_MOBILE_BREAKPOINT ? "mobile" : "desktop";
}

export interface SettingsGroupValues {
  ui: UISettingsPackage;
  "ui.theme": UISettingsTheme;
  "ui.lang": string;
  "ui.sidebar_state": Record<string, boolean>;
  /** 导入主题库（VS Code 商店导入的配色 token），跨端同步共享 */
  "ui.theme_library": UISettingsThemeLibrary;
}

export type SettingsGroupKey = keyof SettingsGroupValues;

export interface SettingsGroup<K extends SettingsGroupKey = SettingsGroupKey> {
  key: K;
  /** 当前本地值（就是要推给服务端的整组值） */
  read: () => SettingsGroupValues[K];
  /** 用服务端值覆盖本地（实现方只落本地，不要反过来再触发一次同步） */
  apply: (value: SettingsGroupValues[K]) => void;
}

/**
 * 内部存的是「抹掉泛型」的形态：各组的值类型不同（包 / 主题 / 字符串 / 映射），
 * 注册时抹一次类型，取用时靠上面的取值校验函数把类型收回来。
 */
interface RegisteredSettingsGroup {
  read: () => unknown;
  apply: (value: unknown) => void;
}

const ALL_GROUP_KEYS: SettingsGroupKey[] = [
  "ui",
  "ui.theme",
  "ui.lang",
  "ui.sidebar_state",
  "ui.theme_library",
];

const groups = new Map<SettingsGroupKey, RegisteredSettingsGroup>();

/** 各组在自己的模块里注册一次（模块导入即注册）。 */
export function registerSettingsGroup<K extends SettingsGroupKey>(
  group: SettingsGroup<K>,
): void {
  groups.set(group.key, {
    read: group.read,
    apply: group.apply as (value: unknown) => void,
  });
}

let active = false;
let applying = false;
let pending = new Set<SettingsGroupKey>();
let timer: ReturnType<typeof setTimeout> | null = null;

function isDirtyFlag(): boolean {
  return readLocalValue(LS_KEYS.settingsDirty) === "1";
}

function markDirtyFlag(): void {
  writeLocalValue(LS_KEYS.settingsDirty, "1");
}

function clearDirtyFlag(): void {
  removeLocalValue(LS_KEYS.settingsDirty);
}

/**
 * 本地某一组改动了 → 攒起来、防抖写服务端。
 *
 * 未登录 / 还没初始化完时只打脏标记：本地改动照样生效，等登录后再推。
 */
export function scheduleSettingsFlush(key: SettingsGroupKey): void {
  // 正在「用服务端值覆盖本地」时不算改动（否则会把刚拉回来的值再写回去）
  if (applying) return;

  pending.add(key);
  // 记住「这一组有未推上去的改动」（落盘），重载后据此只补推这几组，不误盖别的设备
  addChangedGroup(key);
  // 只要本机出现了未落盘的改动，立刻打脏标记 —— 哪怕下一秒防抖窗口或 GET→PUT 往返
  // 被系统冻结（iOS 后台会冻结定时器）乃至进程被杀，下次启动 initSettingsSync 也会
  // 走「以本地为准补推」，而不是被服务端旧值把改动覆盖回去。
  // 这就是「iPad 上按视图改完随手切走/锁屏，回来发现又变回去了」的根因修复。
  markDirtyFlag();

  if (!active || !getAuthToken()) {
    return;
  }

  if (timer !== null) clearTimeout(timer);
  timer = setTimeout(() => {
    void flushSettings();
  }, SETTINGS_FLUSH_DEBOUNCE_MS);
}

/** 立刻把待写入的改动推给服务端（App 卸载/切页前兜底；测试里也用它代替等防抖）。 */
export async function flushSettingsNow(): Promise<void> {
  await flushSettings();
}

let hideFlushInstalled = false;

const onPageHide = (): void => {
  void flushSettingsNow();
};

const onVisibilityChange = (): void => {
  // 只在「转入后台」时推一次（iOS 切走 App / 切标签页都会先转 hidden）
  if (document.visibilityState === "hidden") void flushSettingsNow();
};

/**
 * 页面隐藏 / 卸载前尽力把待写入的改动推一次服务端（iPad 改完随手切走/锁屏的兜底）。
 *
 * 注意：这只是「尽力而为」——真正的兜底是 `scheduleSettingsFlush` 里**改动即置脏标记**：
 * 即便这里没赶上（页面被系统直接回收、网络还没发出去），下次启动 initSettingsSync 也会
 * 以本地为准补推，不会丢。幂等：重复调用只挂一次监听。由 App 初始化时调用一次。
 */
export function installSettingsFlushOnHide(): void {
  if (typeof window === "undefined" || hideFlushInstalled) return;
  hideFlushInstalled = true;
  // pagehide 覆盖真正的卸载/关页；visibilitychange:hidden 覆盖切后台/锁屏（iOS 上更可靠）
  window.addEventListener("pagehide", onPageHide);
  document.addEventListener("visibilitychange", onVisibilityChange);
}

/**
 * 强制以服务端为准拉一次（导入设置文件后调它：导入改的是服务端那份，
 * 本地那四组要立刻跟着变，不然界面还显示旧值）。
 */
export async function pullSettingsFromServer(): Promise<void> {
  const remote = await getUISettings();
  applyRemote(remote);
  clearDirtyFlag();
  clearChangedUiKeys();
  clearChangedGroups();
  active = true;
}

async function flushSettings(): Promise<void> {
  if (timer !== null) {
    clearTimeout(timer);
    timer = null;
  }

  if (!active) return;

  if (!getAuthToken()) {
    markDirtyFlag();
    return;
  }

  const sending = pending;
  if (sending.size === 0) return;
  pending = new Set();

  // 这次要推上去的 ui 键：用「快照」而不是「取走」—— 推成功才清，失败/被杀还得留着下次重试。
  // 注意快照可能来自 localStorage（上次会话改的、进程被杀没推完），这正是 iPad 场景的兜底。
  const sentUiKeys = sending.has("ui") ? snapshotChangedUiKeys() : [];

  try {
    // 写前先取：另一台设备的尺寸档、以及别的组的最新值都在这一份里
    const remote = await getUISettings();
    const payload = buildSettingsPayload(
      remote,
      collectLocalValues(),
      sending,
      sentUiKeys,
    );
    if (Object.keys(payload).length === 0) {
      // 没有任何可推的值（理论上不该发生）：把这次排队的组放回去，等下一轮再试，
      // 避免「脏标记还在、changedGroups 却不含该组」这种永久僵持。
      for (const key of sending) pending.add(key);
      return;
    }
    await putUISettings(payload);
    // 推成功才清键表：只清「这次快照里」的键；推送期间新改的键不在快照里，不会被误清。
    if (sentUiKeys.length > 0) clearChangedUiKeys(sentUiKeys);
    // 这几组这次推上去了，从「待推送组」移除；但若推送 await 期间又改了同一组
    // （新 pending 里还有它，addChangedGroup 早返回没重新登记），必须保留，
    // 否则 changedGroups 会空、脏标记被误清，下次启动就漏推或退化成「四组全推」覆盖别设备。
    removeChangedGroups([...sending].filter((key) => !pending.has(key)));
    // 只有「没有新改动在排队」且「所有改动组都已推上去」才算真正对齐、清掉脏标记；
    // 否则留给下一轮 flush 去清（避免刚把新改动的脏标记误清掉，或漏推别的组）。
    if (pending.size === 0 && changedGroups.size === 0) clearDirtyFlag();
  } catch (error) {
    // 失败要让用户看见（不许静默）：把改动放回去、留脏标记，下次改动/下次登录再推
    for (const key of sending) pending.add(key);
    markDirtyFlag();
    notifySettingsSyncFailed(error);
  }
}

/**
 * 启动补推时决定推哪几组，并返回真正 seed 进 pending 的组：
 * - 首次迁移（服务端一条都没存过）→ 四组全推（当基线）；
 * - 否则只推「本机改过还没推上去」的那几组（changedGroups 来自持久化）；
 * - changedGroups 意外为空但还有改过的 ui 键 → 只补 ui（组记录丢了、键还在）；
 * - 两者都空 → 真的没有改动记录（典型：上次启动拉取失败被误标脏）→ 什么都不推，
 *   交给调用方按「服务端为准」处理，**绝不**退回「四组全推」，否则会用本地旧缓存
 *   覆盖另一台设备刚改的主题/语言/侧栏。
 */
function seedPendingForRecovery(seedAll: boolean): SettingsGroupKey[] {
  let keys: SettingsGroupKey[];
  if (seedAll) keys = [...ALL_GROUP_KEYS];
  else if (changedGroups.size > 0) keys = [...changedGroups];
  else if (changedUiKeys.size > 0) keys = ["ui"];
  else keys = [];
  for (const key of keys) pending.add(key);
  return keys;
}

/**
 * 服务端主题库还是空的、而本机已有导入过的主题时，把本地这份补推上去。
 *
 * 场景：v2 之前导入的主题只存在 localStorage，服务端 `themeLibrary` 是 `{}`；
 * 如果只在「导入/删除」时推送，老用户换设备会看不到这些主题。这里在初始化时补一次，
 * 让存量数据也能跨端。服务端非空则以服务端为准（applyRemote 已覆盖本地），不推。
 */
function pushLocalThemeLibraryIfRemoteEmpty(remote: UISettingsResponse): void {
  const group = groups.get("ui.theme_library");
  if (!group) return;
  const remoteEmpty =
    !isThemeLibrary(remote.themeLibrary) || remote.themeLibrary.themes.length === 0;
  if (!remoteEmpty) return;
  const local = group.read();
  if (isThemeLibrary(local) && local.themes.length > 0) {
    scheduleSettingsFlush("ui.theme_library");
  }
}

/**
 * 登录后（或页面加载后已登录）调一次。
 *
 * - 服务端一条都没存过 → **首次迁移**：把本地这份当基线推上去；
 * - 本地有没推上去的改动（未登录时改的 / 上次推送失败） → 以本地为准补推；
 * - 其余情况 → **服务端为准**，覆盖本地那四组（这就是「换设备看到的是同一套设置」）。
 */
export async function initSettingsSync(): Promise<void> {
  if (!getAuthToken()) return;

  if (active) {
    if (isDirtyFlag()) {
      const seeded = seedPendingForRecovery(false);
      if (seeded.length > 0) await flushSettings();
      // 假脏（无任何改动记录）：直接清掉，避免空推/全推
      else clearDirtyFlag();
    }
    return;
  }

  try {
    const remote = await getUISettings();

    if (remote.empty) {
      // 首次迁移：服务端一条都没存过，把本地这份当基线推上去
      active = true;
      seedPendingForRecovery(true);
      await flushSettings();
      return;
    }

    if (isDirtyFlag()) {
      active = true;
      const seeded = seedPendingForRecovery(false);
      if (seeded.length === 0) {
        // 假脏（典型：上次启动拉取失败被误标脏，其实没有改动记录）→ 以服务端为准，
        // 不推空、更不推全，避免覆盖别的设备的设置
        applyRemote(remote);
        clearDirtyFlag();
        clearChangedUiKeys();
        clearChangedGroups();
        pushLocalThemeLibraryIfRemoteEmpty(remote);
      } else {
        await flushSettings();
      }
      return;
    }

    applyRemote(remote);
    clearDirtyFlag();
    clearChangedUiKeys();
    clearChangedGroups();
    active = true;
    pushLocalThemeLibraryIfRemoteEmpty(remote);
  } catch (error) {
    // 拉不到就维持「未启用」：本地照旧可用。只有确实有未推的改动时才标脏，
    // 否则「网络失败 → 假脏 → 下次成功启动四组全推」会覆盖别的设备的设置。
    if (changedGroups.size > 0 || changedUiKeys.size > 0) markDirtyFlag();
    notifySettingsSyncFailed(error);
  }
}

function collectLocalValues(): Partial<SettingsGroupValues> {
  const out: Partial<SettingsGroupValues> = {};

  const ui = groups.get("ui")?.read();
  if (isUISettingsPackage(ui)) out.ui = ui;

  const theme = groups.get("ui.theme")?.read();
  if (isTheme(theme)) out["ui.theme"] = theme;

  const lang = groups.get("ui.lang")?.read();
  if (typeof lang === "string" && lang) out["ui.lang"] = lang;

  const sidebar = groups.get("ui.sidebar_state")?.read();
  if (isSidebarState(sidebar)) out["ui.sidebar_state"] = sidebar;

  const library = groups.get("ui.theme_library")?.read();
  if (isThemeLibrary(library)) out["ui.theme_library"] = library;

  return out;
}

/**
 * 28-9：本机这一次真正动过哪几个 UI 键。
 *
 * 为什么需要：`buildSettingsPayload` 的 touched 是**组级**（`ui` / `ui.theme`…），
 * 一个 `ui` 组里到底动过哪几个键它并不知道，于是 `shared` 只能整份拿本地覆盖服务端 ——
 * 后果是 A 设备改了某设置、B 设备此时改了另一个不同设置，B 一推送就把 A 的改动盖掉（多设备丢改动）。
 *
 * 记到键级之后，推送时只盖这几个键，其余以服务端为基线。
 * device 段不需要这么处理：那一档是本机独占的，别人不会改。
 */
/**
 * 本机改动过、但还没成功推给服务端的那几个 ui 键。
 *
 * **必须持久化到 localStorage**：脏标记（settingsDirty）跨进程/重载保留，但若键表只放内存，
 * 重载后 initSettingsSync 走「以本地为准补推」时键表是空的，`mergeUiPackage` 在服务端 shared
 * 非空时一个键都不盖 —— 结果是「改了的值没推上去、却把脏标记清了」，iPad 上「按视图改完切走
 * 又变回旧值」正是这条路径。持久化后重载仍知道改过哪几个键，补推能命中，且不误盖别的设备的键。
 */
const LS_CHANGED_UI_KEYS = "krss-settings-changed-ui-keys";

function readStoredChangedUiKeys(): Set<string> {
  try {
    if (typeof localStorage === "undefined") return new Set();
    const raw = localStorage.getItem(LS_CHANGED_UI_KEYS);
    if (!raw) return new Set();
    const parsed: unknown = JSON.parse(raw);
    if (Array.isArray(parsed)) {
      return new Set(parsed.filter((k): k is string => typeof k === "string"));
    }
  } catch {
    /* 存储不可用 / 内容坏掉：当作没记录 */
  }
  return new Set();
}

function persistChangedUiKeys(): void {
  try {
    if (typeof localStorage === "undefined") return;
    if (changedUiKeys.size === 0) localStorage.removeItem(LS_CHANGED_UI_KEYS);
    else localStorage.setItem(LS_CHANGED_UI_KEYS, JSON.stringify([...changedUiKeys]));
  } catch {
    /* 写不进去也没关系：内存里这份本次会话仍生效 */
  }
}

let changedUiKeys = readStoredChangedUiKeys();

/**
 * 本机改动过、但还没成功推给服务端的那几组（ui / ui.theme / ui.lang / ui.sidebar_state）。
 *
 * 和 changedUiKeys 一样必须落盘：进程被杀/切走后重载，initSettingsSync 走「以本地为准补推」
 * 时**只补推这几组**，而不是把四组全用本地旧缓存覆盖一遍 —— 否则 iPad 改个滑动设置顺手把
 * 手机上刚改的主题/语言/侧栏一起按旧值盖回去（多设备互相覆盖）。
 */
const LS_CHANGED_GROUPS = "krss-settings-changed-groups";

function readStoredChangedGroups(): Set<SettingsGroupKey> {
  const out = new Set<SettingsGroupKey>();
  try {
    if (typeof localStorage === "undefined") return out;
    const raw = localStorage.getItem(LS_CHANGED_GROUPS);
    if (!raw) return out;
    const parsed: unknown = JSON.parse(raw);
    if (Array.isArray(parsed)) {
      for (const item of parsed) {
        if (
          typeof item === "string" &&
          (ALL_GROUP_KEYS as readonly string[]).includes(item)
        ) {
          out.add(item as SettingsGroupKey);
        }
      }
    }
  } catch {
    /* 存储不可用 / 内容坏掉：当作没记录 */
  }
  return out;
}

function persistChangedGroups(): void {
  try {
    if (typeof localStorage === "undefined") return;
    if (changedGroups.size === 0) localStorage.removeItem(LS_CHANGED_GROUPS);
    else localStorage.setItem(LS_CHANGED_GROUPS, JSON.stringify([...changedGroups]));
  } catch {
    /* 写不进去也没关系：内存里这份本次会话仍生效 */
  }
}

let changedGroups = readStoredChangedGroups();

function addChangedGroup(key: SettingsGroupKey): void {
  if (changedGroups.has(key)) return;
  changedGroups.add(key);
  persistChangedGroups();
}

function removeChangedGroups(keys: Iterable<SettingsGroupKey>): void {
  let changed = false;
  for (const key of keys) {
    if (changedGroups.delete(key)) changed = true;
  }
  if (changed) persistChangedGroups();
}

function clearChangedGroups(): void {
  if (changedGroups.size === 0) return;
  changedGroups.clear();
  persistChangedGroups();
}

/** 仅供测试：当前还没推上去的组。 */
export function snapshotChangedGroups(): SettingsGroupKey[] {
  return [...changedGroups];
}

/** 记录一个被本机改动过的 UI 键（`setUISetting` 调用），并落盘（跨重载保留）。 */
export function markUiSettingsChanged(key: string): void {
  if (changedUiKeys.has(key)) return;
  changedUiKeys.add(key);
  persistChangedUiKeys();
}

/** 整包替换（恢复默认等）时标记一批键都动过。 */
export function markManyUiSettingsChanged(keys: Iterable<string>): void {
  let changed = false;
  for (const key of keys) {
    if (!changedUiKeys.has(key)) {
      changedUiKeys.add(key);
      changed = true;
    }
  }
  if (changed) persistChangedUiKeys();
}

/** 当前累积的键（只读快照，不清空——成功后才清，失败要留给重试）。 */
export function snapshotChangedUiKeys(): string[] {
  return [...changedUiKeys];
}

/** 成功推送后清掉「已经推上去的那几个键」；不传则清空全部。 */
export function clearChangedUiKeys(keys?: Iterable<string>): void {
  if (keys === undefined) {
    if (changedUiKeys.size === 0) return;
    changedUiKeys.clear();
    persistChangedUiKeys();
    return;
  }
  let changed = false;
  for (const key of keys) {
    if (changedUiKeys.delete(key)) changed = true;
  }
  if (changed) persistChangedUiKeys();
}

/** 取走并清空本次累积的键（旧接口，保留给外部/测试；内部 flush 已改用快照+成功后清）。 */
export function takeChangedUiKeys(): string[] {
  const keys = [...changedUiKeys];
  clearChangedUiKeys();
  return keys;
}

/** 仅供测试：清掉累积状态。 */
export function resetChangedUiKeys(): void {
  clearChangedUiKeys();
}

/**
 * 合并出真正要 PUT 的整包：以服务端那份为基线，只盖本地改过的组。
 *
 * 「ui」这一组要特别处理：**当前设备那一档用本地的，另一档保留服务端的** ——
 * 否则桌面端一改设置就会把手机上存的列宽/缩放抹掉。
 */
export function buildSettingsPayload(
  remote: UISettingsResponse,
  local: Partial<SettingsGroupValues>,
  keys: Iterable<SettingsGroupKey>,
  /** 28-9：`ui` 组里本机真正动过的键（见 markUiSettingsChanged）。缺省则不盖任何键。 */
  changedUiKeys: readonly string[] = [],
): UISettingsPayload {
  const payload: UISettingsPayload = {};
  const touched = new Set(keys);

  if (touched.has("ui") && local.ui) {
    payload.ui = mergeUiPackage(remote.ui, local.ui, currentDeviceClass(), changedUiKeys);
  }
  if (touched.has("ui.theme") && local["ui.theme"]) {
    payload.theme = local["ui.theme"];
  }
  if (touched.has("ui.lang") && local["ui.lang"]) {
    payload.lang = local["ui.lang"];
  }
  if (touched.has("ui.sidebar_state") && local["ui.sidebar_state"]) {
    payload.sidebarState = local["ui.sidebar_state"];
  }
  if (touched.has("ui.theme_library") && local["ui.theme_library"]) {
    payload.themeLibrary = local["ui.theme_library"];
  }

  return payload;
}

/** 当前设备那一档取本地的，另一档取服务端的（服务端没有才回落到本地）。 */
export function mergeUiPackage(
  remote: UISettingsPackage | undefined,
  local: UISettingsPackage,
  device: SettingsDeviceClass = currentDeviceClass(),
  /**
   * 28-9：本机这次真正动过的键。**只盖这些键**，其余以服务端为基线 ——
   * 默认空数组（不盖任何键、完全以服务端为基线）是刻意的：忘了传不会造成丢改动，
   * 最多是这一次没把自己改的值推上去。
   */
  changedKeys: readonly string[] = [],
): UISettingsPackage {
  const other: SettingsDeviceClass = device === "desktop" ? "mobile" : "desktop";
  const remoteDevice = remote?.device ?? {};
  const localDevice = local.device ?? {};

  const remoteShared = remote?.shared ?? {};
  const localShared = local.shared ?? {};
  const shared: Record<string, unknown> = { ...remoteShared };
  // 服务端那份 shared 本来就是空的（一条都没存过 / 首次迁移 / 恢复过默认）：
  // 没有「别人的值」会被盖掉，这一次就该把本地整份当基线推上去。
  const keysToApply =
    Object.keys(remoteShared).length === 0 ? Object.keys(localShared) : changedKeys;
  for (const key of keysToApply) {
    if (Object.prototype.hasOwnProperty.call(localShared, key)) {
      shared[key] = localShared[key];
    }
  }

  return {
    shared,
    device: {
      [device]: localDevice[device] ?? {},
      [other]: remoteDevice[other] ?? localDevice[other] ?? {},
    },
  };
}

function applyRemote(remote: UISettingsResponse): void {
  applying = true;
  try {
    const ui = groups.get("ui");
    if (ui && isUISettingsPackage(remote.ui) && !isPackageEmpty(remote.ui)) {
      ui.apply(remote.ui);
    }

    const themeGroup = groups.get("ui.theme");
    const theme = remote.theme;
    if (themeGroup && theme && typeof theme.mode === "string" && theme.mode) {
      themeGroup.apply({
        mode: theme.mode,
        lightTheme: theme.lightTheme ?? "",
        darkTheme: theme.darkTheme ?? "",
      });
    }

    const langGroup = groups.get("ui.lang");
    if (langGroup && typeof remote.lang === "string" && remote.lang) {
      langGroup.apply(remote.lang);
    }

    const sidebarGroup = groups.get("ui.sidebar_state");
    if (sidebarGroup && isSidebarState(remote.sidebarState)) {
      sidebarGroup.apply(remote.sidebarState);
    }

    // 导入主题库：服务端为空（还没同步过）时不覆盖本地，避免把本机已导入的主题清掉。
    const libraryGroup = groups.get("ui.theme_library");
    if (
      libraryGroup &&
      isThemeLibrary(remote.themeLibrary) &&
      remote.themeLibrary.themes.length > 0
    ) {
      libraryGroup.apply(remote.themeLibrary);
    }
  } finally {
    applying = false;
  }
}

// ---------- 取值校验（同时也是「服务端/导入回来的脏值」的闸门） ----------

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isUISettingsPackage(value: unknown): value is UISettingsPackage {
  if (!isPlainObject(value)) return false;
  const shared = value.shared;
  const device = value.device;
  if (shared !== undefined && !isPlainObject(shared)) return false;
  if (device !== undefined && !isPlainObject(device)) return false;
  return true;
}

function isPackageEmpty(pkg: UISettingsPackage): boolean {
  const sharedCount = Object.keys(pkg.shared ?? {}).length;
  const deviceCount = Object.keys(pkg.device?.desktop ?? {}).length + Object.keys(pkg.device?.mobile ?? {}).length;
  return sharedCount === 0 && deviceCount === 0;
}

export function isTheme(value: unknown): value is UISettingsTheme {
  if (!isPlainObject(value)) return false;
  return (
    typeof value.mode === "string" &&
    typeof value.lightTheme === "string" &&
    typeof value.darkTheme === "string"
  );
}

export function isSidebarState(value: unknown): value is Record<string, boolean> {
  if (!isPlainObject(value)) return false;
  return Object.values(value).every((item) => typeof item === "boolean");
}

/** 导入主题库的取值校验：themes 必须是数组，空数组也算合法（合法的空库）。 */
export function isThemeLibrary(value: unknown): value is UISettingsThemeLibrary {
  if (!isPlainObject(value)) return false;
  return Array.isArray(value.themes);
}

/** 测试用：清掉模块级状态（每次用例之间互不影响）。 */
export function resetSettingsSyncForTests(): void {
  if (timer !== null) {
    clearTimeout(timer);
    timer = null;
  }
  active = false;
  applying = false;
  pending = new Set();
  groups.clear();
  // 模拟一次「重新加载」：内存态清空后，从 localStorage 重新读回「改过哪些 ui 键」，
  // 与真实进程重启后模块重新初始化的行为保持一致（测试里 localStorage 不被清时即保留键表）。
  changedUiKeys = readStoredChangedUiKeys();
  changedGroups = readStoredChangedGroups();
  if (hideFlushInstalled) {
    window.removeEventListener("pagehide", onPageHide);
    document.removeEventListener("visibilitychange", onVisibilityChange);
    hideFlushInstalled = false;
  }
}

/** 测试用：看某个组当前本地值是否已注册。 */
export function hasSettingsGroup(key: SettingsGroupKey): boolean {
  return groups.has(key);
}
