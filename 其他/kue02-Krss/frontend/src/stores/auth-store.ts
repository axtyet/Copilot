import { create } from "zustand";
import {
  checkAuthStatus,
  login as apiLogin,
  register as apiRegister,
  logout as apiLogout,
  getCurrentUser,
  setAuthToken,
  clearAuthToken,
  getAuthToken,
  setOnUnauthorized,
  type AuthUser,
} from "@/api";
import { isNetworkError } from "@/lib/errors";
import { queryClient } from "@/lib/queryClient";
import { clearSnapshot } from "@/lib/query-persist";
import {
  LS_KEYS,
  readLocalValue,
  removeLocalValue,
  writeLocalValue,
} from "@/lib/settings-storage";
import i18n from "@/i18n";

// 离线首屏兜底：本地缓存最近一次已登录用户信息（仅用于断网时渲染主界面，
// 接口仍靠 token；恢复联网后任何 401 照常走 handleUnauthorized）。
function readCachedUser(): AuthUser | null {
  const raw = readLocalValue(LS_KEYS.authUser);
  if (!raw) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<AuthUser> | null;
    if (!parsed || typeof parsed.username !== "string" || !parsed.username) {
      return null;
    }
    return {
      username: parsed.username,
      nickname: typeof parsed.nickname === "string" ? parsed.nickname : parsed.username,
      email: typeof parsed.email === "string" ? parsed.email : "",
      avatarUrl: typeof parsed.avatarUrl === "string" ? parsed.avatarUrl : "",
    };
  } catch {
    return null;
  }
}

function writeCachedUser(user: AuthUser): void {
  writeLocalValue(LS_KEYS.authUser, JSON.stringify(user));
}

function clearCachedUser(): void {
  removeLocalValue(LS_KEYS.authUser);
}

export type AuthState =
  | "loading"
  | "unauthenticated"
  | "no-user"
  | "authenticated"
  | "network-error";

interface AuthStore {
  // State
  state: AuthState;
  user: AuthUser | null;
  error: string | null;
  shouldRedirectToRoot: boolean;

  // Actions
  initialize: () => Promise<void>;
  login: (identifier: string, password: string) => Promise<void>;
  register: (
    username: string,
    nickname: string,
    email: string,
    password: string,
  ) => Promise<void>;
  logout: () => Promise<void>;
  handleUnauthorized: () => void;
  consumeRootRedirect: () => void;
  retry: () => void;
  clearError: () => void;
  setUser: (user: AuthUser) => void;
}

export const useAuthStore = create<AuthStore>((set, get) => {
  // Set up unauthorized callback
  setOnUnauthorized(() => {
    get().handleUnauthorized();
  });

  return {
    state: "loading",
    user: null,
    error: null,
    shouldRedirectToRoot: false,

    initialize: async () => {
      const cachedUser = readCachedUser();
      const fallbackOffline = () => {
        // 断网 + 本地有 token 与上次用户信息：按已登录渲染主界面，
        // 列表/正文走 Service Worker 缓存（离线阅读）；不缓存任何认证响应。
        if (getAuthToken() && cachedUser) {
          set({ state: "authenticated", user: cachedUser });
          return true;
        }
        return false;
      };
      try {
        // Check if user exists in backend
        const { exists } = await checkAuthStatus();

        if (!exists) {
          // No user registered, show register page
          clearCachedUser();
          set({ state: "no-user", user: null });
          return;
        }

        // User exists, check if we have a valid token
        const token = getAuthToken();
        if (!token) {
          clearCachedUser();
          set({ state: "unauthenticated", user: null });
          return;
        }

        // Try to get current user with existing token
        try {
          const user = await getCurrentUser();
          writeCachedUser(user);
          set({ state: "authenticated", user });
        } catch (innerErr) {
          if (isNetworkError(innerErr)) {
            if (!fallbackOffline()) {
              set({ state: "network-error", user: null });
            }
            return;
          }
          get().handleUnauthorized();
        }
      } catch (err) {
        if (isNetworkError(err)) {
          if (!fallbackOffline()) {
            set({ state: "network-error", user: null });
          }
          return;
        }
        console.error("Failed to initialize auth:", err);
        set({ state: "unauthenticated", user: null });
      }
    },

    login: async (identifier: string, password: string) => {
      set({ error: null });
      try {
        const response = await apiLogin(identifier, password);
        setAuthToken(response.token);
        writeCachedUser(response.user);
        set({ state: "authenticated", user: response.user });
      } catch (err) {
        const message = isNetworkError(err)
          ? i18n.t("auth.network_error")
          : err instanceof Error
            ? err.message
            : "Login failed";
        set({ error: message });
        throw err;
      }
    },

    register: async (
      username: string,
      nickname: string,
      email: string,
      password: string,
    ) => {
      set({ error: null });
      try {
        const response = await apiRegister(username, nickname, email, password);
        setAuthToken(response.token);
        writeCachedUser(response.user);
        set({ state: "authenticated", user: response.user });
      } catch (err) {
        const message = isNetworkError(err)
          ? i18n.t("auth.network_error")
          : err instanceof Error
            ? err.message
            : "Registration failed";
        set({ error: message });
        throw err;
      }
    },

    logout: async () => {
      try {
        await apiLogout();
      } catch {
        // Ignore errors, still clear local state
      }
      // 先清内存缓存与本地快照（此刻令牌仍在，clearSnapshot 才能命中当前账号的键），
      // 再清令牌，避免下一位登录者在同一浏览器看到上一位账号的条目。
      queryClient.clear();
      await clearSnapshot();
      clearAuthToken();
      clearCachedUser();
      set({ state: "unauthenticated", user: null, shouldRedirectToRoot: true });
    },

    handleUnauthorized: () => {
      queryClient.clear();
      void clearSnapshot();
      clearAuthToken();
      clearCachedUser();
      set({
        state: "unauthenticated",
        user: null,
        error: null,
        shouldRedirectToRoot: true,
      });
    },

    consumeRootRedirect: () => {
      set({ shouldRedirectToRoot: false });
    },

    retry: () => {
      set({ state: "loading", error: null });
    },

    clearError: () => {
      set({ error: null });
    },

    setUser: (user: AuthUser) => {
      writeCachedUser(user);
      set({ user });
    },
  };
});

// Actions that can be called from outside React
export const authActions = {
  initialize: () => useAuthStore.getState().initialize(),
  login: (identifier: string, password: string) =>
    useAuthStore.getState().login(identifier, password),
  register: (
    username: string,
    nickname: string,
    email: string,
    password: string,
  ) => useAuthStore.getState().register(username, nickname, email, password),
  logout: () => useAuthStore.getState().logout(),
  retry: () => useAuthStore.getState().retry(),
  setUser: (user: AuthUser) => useAuthStore.getState().setUser(user),
};
