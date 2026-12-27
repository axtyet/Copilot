/**
 * 测试用：数「往 localStorage 写了几次」。
 *
 * 为什么不能 `vi.spyOn(window.localStorage, "setItem")`：jsdom 的 `Storage` 是 Proxy 实现，
 * 给它赋一个方法名只会被当成**存了一条数据**（值被 String() 掉），spy 永远不被调用 ——
 * 单文件跑（走 setup-dom 的内存实现）能过、整仓跑就数出 0 次，属于最费时间的那种假绿。
 * 这里改成临时换掉 `window.localStorage` 这个对象本身，写入计数与真实写入同时发生。
 */
export interface StorageWriteSpy {
  /** 每个键被写了几次 */
  counts: Map<string, number>;
  countOf(key: string): number;
  restore(): void;
}

export function spyOnStorageWrites(): StorageWriteSpy {
  const real = window.localStorage;
  const counts = new Map<string, number>();

  const fake: Storage = {
    get length() {
      return real.length;
    },
    clear: () => real.clear(),
    getItem: (key: string) => real.getItem(key),
    key: (index: number) => real.key(index),
    removeItem: (key: string) => real.removeItem(key),
    setItem: (key: string, value: string) => {
      counts.set(key, (counts.get(key) ?? 0) + 1);
      real.setItem(key, value);
    },
  };

  Object.defineProperty(window, "localStorage", {
    value: fake,
    configurable: true,
    writable: true,
  });

  return {
    counts,
    countOf: (key: string) => counts.get(key) ?? 0,
    restore: () => {
      Object.defineProperty(window, "localStorage", {
        value: real,
        configurable: true,
        writable: true,
      });
    },
  };
}

/**
 * 测试用：数「从 localStorage 读了几次」。
 *
 * 与 {@link spyOnStorageWrites} 同一个坑：jsdom 的 `Storage` 是 Proxy，
 * `vi.spyOn(window.localStorage, "getItem")` 永远不被调用；setup-dom 在 jsdom 没提供 localStorage
 * 时装的 MemoryStorage 又不继承 `Storage` 原型，`vi.spyOn(Storage.prototype, "getItem")` 也抓不到
 * 任何调用 —— 「整库一次都没读」这类断言会恒真通过。这里同样换掉 `window.localStorage` 这个
 * 对象本身，读计数与真实读取同时发生。
 */
export interface StorageReadSpy {
  /** 每个键被读了几次 */
  counts: Map<string, number>;
  countOf(key: string): number;
  restore(): void;
}

export function spyOnStorageReads(): StorageReadSpy {
  const real = window.localStorage;
  const counts = new Map<string, number>();

  const fake: Storage = {
    get length() {
      return real.length;
    },
    clear: () => real.clear(),
    getItem: (key: string) => {
      counts.set(key, (counts.get(key) ?? 0) + 1);
      return real.getItem(key);
    },
    key: (index: number) => real.key(index),
    removeItem: (key: string) => real.removeItem(key),
    setItem: (key: string, value: string) => real.setItem(key, value),
  };

  Object.defineProperty(window, "localStorage", {
    value: fake,
    configurable: true,
    writable: true,
  });

  return {
    counts,
    countOf: (key: string) => counts.get(key) ?? 0,
    restore: () => {
      Object.defineProperty(window, "localStorage", {
        value: real,
        configurable: true,
        writable: true,
      });
    },
  };
}
