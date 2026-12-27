/**
 * K0 · 插件模态框的 Esc 分层（审查 P2-2）。
 *
 * 宿主设置模态框用 Radix `Dialog`，插件模态框用 HeroUI / react-aria-components
 * `Modal`，两套 overlay 栈互不知情：插件模态框开着按一次 Esc，两层全关
 * （更乱的是先点行内「详情」再按 Esc —— 设置关了、插件模态框又回来）。
 *
 * 这里不迁设置模态框（它带可拖拽、Tab 出窗、脏设置守卫、规则编辑器子浮层），
 * 只在插件侧保证「一次 Esc 只关最上层」：
 *
 *   - 每个打开着的插件模态框在 `window` 的**捕获阶段**挂一个 keydown 监听。
 *     捕获阶段从 window 往下走，早于 `document` 上的 Radix 监听
 *     （`@radix-ui/react-use-escape-keydown` 用
 *     `ownerDocument.addEventListener("keydown", …, { capture: true })`）
 *     和 react-aria 的 Esc 处理，所以命中后 `stopPropagation()` 就能把这次 Esc 独吞。
 *   - 插件模态框自己叠插件模态框（「详情」）时，只有栈顶那个响应。
 *   - 插件模态框上面还压着非插件浮层时不抢 Esc —— 那一层才是视觉上的最上层。
 *
 * 已知边界（K0 范围内可接受）：插件模态框正文是声明式组件树，K0 没有「从插件正文里
 * 再弹一个非插件浮层」的形态；真出现时 Esc 会关掉插件模态框而不是那层浮层。
 */

/** 当前打开着的插件模态框，按打开顺序（后开的在后面 = 更上层）。 */
const openModals: string[] = [];

/** 登记一个打开着的插件模态框，返回注销函数。 */
export function registerOpenModal(id: string): () => void {
  openModals.push(id);
  return () => {
    const index = openModals.indexOf(id);
    if (index >= 0) openModals.splice(index, 1);
  };
}

/** 这个插件模态框是不是当前插件侧的最上层。 */
export function isTopmostModal(id: string): boolean {
  return openModals[openModals.length - 1] === id;
}

/** 插件模态框上面是不是还压着别的浮层（别的插件模态框，或非插件的 dialog）。 */
export function hasOverlayAbove(id: string): boolean {
  if (typeof document === "undefined") return false;
  const dialogs = document.querySelectorAll('[role="dialog"]');
  for (let index = dialogs.length - 1; index >= 0; index -= 1) {
    const last = dialogs.item(index);
    if (!last) continue;
    const ownerId = last
      .closest("[data-plugin-modal-dialog]")
      ?.getAttribute("data-plugin-modal-dialog");
    // 就是我自己（或我里面的浮层）：没有东西压在我上面
    if (ownerId === id) return false;
    // 正在退场的插件模态框（DOM 还在、已经不在栈里）：不算
    if (ownerId && !openModals.includes(ownerId)) continue;
    return true;
  }
  return false;
}

/**
 * 监听 Esc：只有最上层的插件模态框会拿到，且这次按键不会往下传
 * （Radix 设置模态框与 react-aria 都收不到）。
 */
export function listenEscape(id: string, onEscape: () => void): () => void {
  const onKeyDown = (event: KeyboardEvent) => {
    if (event.key !== "Escape") return;
    if (!isTopmostModal(id) || hasOverlayAbove(id)) return;
    event.stopPropagation();
    event.preventDefault();
    onEscape();
  };
  window.addEventListener("keydown", onKeyDown, true);
  return () => window.removeEventListener("keydown", onKeyDown, true);
}
