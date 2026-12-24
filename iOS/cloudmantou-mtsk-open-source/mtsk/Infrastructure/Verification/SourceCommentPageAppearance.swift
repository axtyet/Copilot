import Foundation

/// Presentation adapter for known source comment pages.
/// Data, reply pagination, images and audio remain owned by that page.
enum SourceCommentPageAppearance {
    static func isAggregateComment(url: String, sourceKey: String?) -> Bool {
        let key = sourceKey ?? ""
        let isShushan = ShushanLoginProfile.matches(sourceKey: key)
        let isQingtianFamily = DahuilangLoginProfile.matches(sourceKey: key)
            || QingtianLoginProfile.matchesCommentSourceKey(key)
        guard isShushan || isQingtianFamily,
              let parts = URLComponents(string: url),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              !(parts.host ?? "").isEmpty else { return false }
        let items = parts.queryItems ?? []
        let keys = Set(items.filter { !($0.value ?? "").isEmpty }.map(\.name))
        let tab = items.first(where: { $0.name == "tab" })?.value?.lowercased() ?? ""
        if isShushan {
            guard parts.path == "/comment", keys.contains("book_id") else { return false }
            return keys.contains("item_id") || tab == "book"
        }
        if parts.path == "/book_info" {
            return keys.contains("book_id")
        }
        guard ["/fanqie_comment", "/qimao_comment", "/get_para_review", "/get_review", "/comment"].contains(parts.path),
              keys.contains("book_id") else { return false }
        return keys.contains("item_id") || tab == "book"
    }

    static func defaultTitle(for url: String, providedTitle: String) -> String {
        let trimmed = providedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != url,
           !trimmed.lowercased().hasPrefix("http://"),
           !trimmed.lowercased().hasPrefix("https://") {
            return trimmed
        }
        guard let parts = URLComponents(string: url) else { return "评论" }
        let items = parts.queryItems ?? []
        let tab = items.first(where: { $0.name == "tab" })?.value?.lowercased() ?? ""
        let hasPara = items.contains { $0.name == "para" && !($0.value ?? "").isEmpty }
        if parts.path == "/book_info" { return "书籍讨论" }
        if tab == "book" { return "书评" }
        if tab == "chapter" || parts.path == "/fanqie_comment" || parts.path == "/qimao_comment" || parts.path == "/get_review" {
            return "本章说"
        }
        if hasPara || parts.path == "/get_para_review" { return "段评" }
        return "评论"
    }

    static func supports(url: String, sourceKey: String? = nil) -> Bool {
        if isAggregateComment(url: url, sourceKey: sourceKey) { return true }
        guard let parts = URLComponents(string: url),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              !(parts.host ?? "").isEmpty,
              parts.path == "/comments" else { return false }
        let keys = Set(parts.queryItems?.filter { !($0.value ?? "").isEmpty }.map(\.name) ?? [])
        return keys.contains("bookId") && keys.contains("chapterId")
    }

    static let css = #"""
    :root {
      --bg: #ffffff !important; --surface: #ffffff !important;
      --surface-alt: #f2f2f7 !important; --border: #e5e5ea !important;
      --text: #1c1c1e !important; --text-sub: #8e8e93 !important;
      --text-muted: #8e8e93 !important; --accent: #db593c !important;
      --accent-soft: rgba(219,89,60,.08) !important; --shadow: none !important;
      --header-bg: #ffffff !important; --zw-bg: #f5f5f7 !important;
    }
    :root[data-theme="dark"] {
      --bg: #1c1c1e !important; --surface: #1c1c1e !important;
      --surface-alt: #2c2c2e !important; --border: #38383a !important;
      --text: #f2f2f7 !important; --text-sub: #aeaeb2 !important;
      --text-muted: #aeaeb2 !important; --accent: #ef795c !important;
      --header-bg: #1c1c1e !important; --zw-bg: #2c2c2e !important;
    }
    body { font-family: -apple-system, BlinkMacSystemFont, sans-serif !important; }
    .top-header { display: none !important; }
    .main-wrapper { max-width: 760px !important; margin: 0 auto !important; padding: 8px 16px 24px !important; }
    .toolbar-panel { top: 0 !important; background: var(--surface) !important; border-bottom: 1px solid var(--border) !important; padding: 8px 16px !important; }
    .segment-block { background: transparent !important; border: 0 !important; box-shadow: none !important; border-radius: 0 !important; margin-bottom: 16px !important; }
    .segment-header { padding: 8px 0 !important; background: transparent !important; }
    .li { position: relative !important; padding: 18px 0 22px !important; border: 0 !important; gap: 12px !important; }
    .txv { width: 32px !important; }
    .tx { width: 32px !important; height: 32px !important; left: 0 !important; top: 0 !important; }
    .txk { width: 44px !important; height: 44px !important; left: -6px !important; top: -6px !important; }
    .p { padding: 0 !important; }
    .p1 { margin: 0 0 8px !important; min-height: 20px !important; }
    .p1 span.user-name { font-size: 14px !important; font-weight: 400 !important; color: var(--text-sub) !important; max-width: 100% !important; }
    .p2 { font-size: 16px !important; line-height: 1.6 !important; margin: 0 0 12px !important; word-break: normal !important; overflow-wrap: anywhere !important; }
    .p2 .reply-target { color: var(--accent) !important; }
    .p3 { font-size: 12px !important; min-height: 24px !important; gap: 12px !important; flex-wrap: wrap !important; }
    .p3-left { flex-wrap: wrap !important; }
    .reply-btn, .expand-more-btn { color: var(--text) !important; font-size: 13px !important; background: transparent !important; border: 0 !important; border-radius: 0 !important; min-height: 32px !important; padding: 4px 0 !important; }
    .dz { position: absolute !important; right: 0 !important; top: 18px !important; width: auto !important; padding: 0 !important; gap: 4px !important; flex-direction: row !important; pointer-events: none !important; }
    .li > .p > .p1 { padding-right: 48px !important; }
    .dz svg { width: 17px !important; height: 17px !important; opacity: .7 !important; }
    .dz span { font-size: 12px !important; margin: 0 !important; }
    .sub-replies-wrap.active { width: 100% !important; margin: 10px 0 0 !important; padding-left: 12px !important; border-left: 1px solid var(--border) !important; }
    .sub-comment-item { padding: 10px 0 14px !important; background: transparent !important; }
    .sub-comment-item > .txv { display: none !important; }
    .tx2 { width: 24px !important; height: 24px !important; margin-right: 6px !important; }
    .zw { margin: 8px 0 12px !important; font-size: 13px !important; color: var(--text-sub) !important; border-radius: 8px !important; }
    .tp { max-width: min(220px, 100%) !important; }
    audio { max-width: 100% !important; }
    @media (prefers-reduced-motion: reduce) { * { scroll-behavior: auto !important; animation: none !important; transition: none !important; } }
    """#

    static let aggregateCSS = #"""
    :root[data-mtsk-comment-layout] {
      --mtsk-bg: #fff; --mtsk-soft: #f2f2f7; --mtsk-text: #1c1c1e;
      --mtsk-sub: #8e8e93; --mtsk-border: #e5e5ea; --mtsk-accent: #db593c;
      --bg-page: var(--mtsk-bg) !important; --bg-main: var(--mtsk-bg) !important;
      --bg-header: var(--mtsk-bg) !important; --bg-secondary: var(--mtsk-soft) !important;
      --bg-tertiary: var(--mtsk-soft) !important; --bg-nested: var(--mtsk-soft) !important;
      --bg-quote: var(--mtsk-soft) !important; --bg-tab: var(--mtsk-soft) !important;
      --bg-subtab: var(--mtsk-soft) !important; --bg-tab-active: var(--mtsk-accent) !important;
      --page: var(--mtsk-bg) !important; --surface: var(--mtsk-bg) !important;
      --surface-soft: var(--mtsk-soft) !important; --border: var(--mtsk-border) !important;
      --border-light: var(--mtsk-border) !important; --line: var(--mtsk-border) !important;
      --text: var(--mtsk-text) !important; --text-primary: var(--mtsk-text) !important;
      --text-secondary: var(--mtsk-sub) !important; --text-tertiary: var(--mtsk-sub) !important;
      --muted: var(--mtsk-sub) !important; --faint: var(--mtsk-sub) !important;
      --accent: var(--mtsk-accent) !important; --text-link: var(--mtsk-accent) !important;
      --accent-soft: var(--mtsk-soft) !important; --shadow: none !important;
    }
    :root[data-mtsk-comment-layout][data-theme="dark"] {
      --mtsk-bg: #1c1c1e; --mtsk-soft: #2c2c2e; --mtsk-text: #f2f2f7;
      --mtsk-sub: #aeaeb2; --mtsk-border: #38383a; --mtsk-accent: #ef795c;
    }
    html[data-mtsk-comment-layout], html[data-mtsk-comment-layout] body {
      background: var(--mtsk-bg) !important; color: var(--mtsk-text) !important;
      font-family: -apple-system, BlinkMacSystemFont, sans-serif !important;
    }
    [data-mtsk-comment-layout] body { max-width: 760px !important; }
    [data-mtsk-comment-layout] img, [data-mtsk-comment-layout] video, [data-mtsk-comment-layout] audio { max-width: 100%; }
    [data-mtsk-comment-layout="community"] .header, [data-mtsk-comment-layout="qimao"] .topbar { display: none !important; }
    [data-mtsk-comment-layout] .main-tabs { top: 0 !important; box-shadow: none !important; }
    [data-mtsk-comment-layout="paragraph"] .header {
      position: sticky !important; top: 0 !important; background: var(--mtsk-bg) !important;
      border-bottom: 1px solid var(--mtsk-border) !important; box-shadow: none !important;
      padding: 8px 16px !important; gap: 8px !important;
    }
    [data-mtsk-comment-layout="paragraph"] .header-left, [data-mtsk-comment-layout="paragraph"] #themeToggle { display: none !important; }
    [data-mtsk-comment-layout="paragraph"] .sort-buttons { margin-left: auto; flex-wrap: wrap; }
    [data-mtsk-comment-layout="paragraph"] .main-container { padding-top: 8px !important; }
    [data-mtsk-comment-layout] .comment-list, [data-mtsk-comment-layout] .list,
    [data-mtsk-comment-layout] .modal-content, [data-mtsk-comment-layout] .bottom-bar,
    [data-mtsk-comment-layout] .emoji-panel { background: var(--mtsk-bg) !important; color: var(--mtsk-text) !important; }
    [data-mtsk-comment-layout] .comment-item, [data-mtsk-comment-layout] .comment { padding: 20px 16px !important; border-bottom: 0 !important; }
    [data-mtsk-comment-layout] .comment-avatar, [data-mtsk-comment-layout] .comment-avatar img, [data-mtsk-comment-layout] .comment-avatar .default-avatar,
    [data-mtsk-comment-layout] .avatar-wrap, [data-mtsk-comment-layout] .avatar, [data-mtsk-comment-layout] .avatar-fallback {
      width: 32px !important; height: 32px !important; flex-basis: 32px !important;
    }
    [data-mtsk-comment-layout] .comment-content, [data-mtsk-comment-layout] .reply-content {
      color: var(--mtsk-text) !important; font-size: 16px !important; line-height: 1.6 !important; overflow-wrap: anywhere;
    }
    [data-mtsk-comment-layout] .comment-username, [data-mtsk-comment-layout] .user-name, [data-mtsk-comment-layout] .reply-username {
      color: var(--mtsk-sub) !important; font-size: 14px !important; font-weight: 400 !important;
    }
    [data-mtsk-comment-layout] .comment-time, [data-mtsk-comment-layout] .comment-meta, [data-mtsk-comment-layout] .comment-likes { color: var(--mtsk-sub) !important; font-size: 12px !important; }
    [data-mtsk-comment-layout] .paragraph-quote, [data-mtsk-comment-layout] .modal-textarea, [data-mtsk-comment-layout] .input-wrapper {
      background: var(--mtsk-soft) !important; color: var(--mtsk-text) !important; border-color: var(--mtsk-border) !important;
    }
    [data-mtsk-comment-layout] .sort-btn { background: var(--mtsk-soft) !important; color: var(--mtsk-sub) !important; }
    [data-mtsk-comment-layout] .sort-btn.active, [data-mtsk-comment-layout] .submit-btn { background: var(--mtsk-accent) !important; color: #fff !important; }
    [data-mtsk-comment-layout] .comment-btn, [data-mtsk-comment-layout] .expand-replies, [data-mtsk-comment-layout] .load-more-replies { color: var(--mtsk-accent) !important; }
    [data-mtsk-comment-layout="qimao"] .comment-content, [data-mtsk-comment-layout="qimao"] .images,
    [data-mtsk-comment-layout="qimao"] .comment-extra, [data-mtsk-comment-layout="qimao"] .actions, [data-mtsk-comment-layout="qimao"] .replies { margin-left: 44px !important; }
    @media (prefers-reduced-motion: reduce) { [data-mtsk-comment-layout] * { scroll-behavior: auto !important; animation: none !important; transition: none !important; } }
    """#

    static func script(isDark: Bool, pageURL: String, sourceKey: String? = nil, title: String = "评论") -> String {
        let encodedCSS = Data(css.utf8).base64EncodedString()
        let encodedAggregateCSS = Data(aggregateCSS.utf8).base64EncodedString()
        var origin = URLComponents(string: pageURL)
        origin?.path = ""; origin?.query = nil; origin?.fragment = nil
        let encodedOrigin = Data((origin?.url?.absoluteString ?? "").utf8).base64EncodedString()
        let encodedPath = Data((URLComponents(string: pageURL)?.path ?? "").utf8).base64EncodedString()
        let aggregate = isAggregateComment(url: pageURL, sourceKey: sourceKey)
        let titleLiteral = (try? JSONEncoder().encode(String(title.prefix(24))))
            .flatMap { String(data: $0, encoding: .utf8) } ?? "\"评论\""
        return """
        (() => {
          if (location.origin !== new URL(atob('\(encodedOrigin)')).origin || location.pathname !== atob('\(encodedPath)')) return;
          const send = (method, args) => window.webkit.messageHandlers.legado.postMessage({method, args});
          const aggregate = \(aggregate ? "true" : "false");
          const subtitle = document.getElementById('headerSubtitle');
          const title = document.getElementById('headerTitle');
          const feed = document.getElementById('feedContainer');
          if (!subtitle || !title || !feed || !document.querySelector('.top-header')) {
            // Aggregate providers use different layouts. Keep their controls
            // and data intact; only the reader's surrounding chrome changes.
            if (aggregate) {
              send('commentAppearanceReady', [true]);
              if (document.getElementById('cf-error-details')) {
                send('commentAppearanceTitle', ['评论加载失败']); return;
              }
              send('commentAppearanceTitle', [\(titleLiteral)]);
              document.documentElement.dataset.theme = '\(isDark ? "dark" : "light")';
              const paragraph = document.getElementById('headerTitle') && document.getElementById('sortButtons') && document.getElementById('commentList');
              const community = document.getElementById('contentArea') && document.getElementById('mainTabs') && document.querySelector('.header');
              const qimao = document.getElementById('pageTitle') && document.getElementById('commentList') && document.querySelector('.topbar');
              const layout = paragraph ? 'paragraph' : community ? 'community' : qimao ? 'qimao' : '';
              if (layout) document.documentElement.dataset.mtskCommentLayout = layout;
              if (!document.getElementById('mtsk-comment-appearance')) {
                const style = document.createElement('style');
                style.id = 'mtsk-comment-appearance';
                style.textContent = layout ? atob('\(encodedAggregateCSS)') : 'body{font-family:-apple-system,BlinkMacSystemFont,sans-serif!important;overflow-wrap:anywhere} img,video,audio{max-width:100%}';
                document.head.appendChild(style);
              }
              if (paragraph) {
                const header = document.getElementById('headerTitle');
                const update = () => {
                  const count = header.textContent.match(/(\\d+)\\s*条/);
                  send('commentAppearanceTitle', [count ? count[1] + '条评论' : \(titleLiteral)]);
                };
                new MutationObserver(update).observe(header, {childList:true, subtree:true, characterData:true});
                update();
                const theme = () => {
                  const dark = document.documentElement.dataset.theme === 'dark';
                  document.documentElement.classList.toggle('dark', dark);
                  document.body.classList.toggle('dark', dark);
                };
                new MutationObserver(theme).observe(document.documentElement, {attributes:true, attributeFilter:['data-theme']});
                document.addEventListener('DOMContentLoaded', theme); theme();
              }
            } else send('commentAppearanceReady', [false]);
            return;
          }
          if (document.getElementById('mtsk-comment-appearance')) {
            window.dispatchEvent(new Event('mtsk-comment-page-shown')); return;
          }
          const style = document.createElement('style');
          style.id = 'mtsk-comment-appearance'; style.textContent = atob('\(encodedCSS)');
          if (aggregate) style.textContent += '\\n.dz { pointer-events: auto !important; }';
          document.head.appendChild(style);
          document.documentElement.dataset.theme = '\(isDark ? "dark" : "light")';
          send('commentAppearanceReady', [true]);
          let last = '';
          function updateTitle(force = false) {
            const count = subtitle.textContent.match(/(?:共\\s*)?(\\d+)\\s*条(?:评论|本章说)/);
            const label = count ? count[1] + '条评论' : '评论';
            if (force === true || label !== last) { last = label; send('commentAppearanceTitle', [label]); }
          }
          function showCommentPage() { send('commentAppearanceReady', [true]); updateTitle(true); }
          window.addEventListener('pageshow', showCommentPage);
          window.addEventListener('mtsk-comment-page-shown', showCommentPage);
          new MutationObserver(updateTitle).observe(subtitle, {subtree:true, childList:true, characterData:true});
          updateTitle();
          function updateControls() {
            feed.querySelectorAll('.dz').forEach(item => {
              item.setAttribute('aria-label', '获赞 ' + item.textContent.trim());
              item.style.cursor = aggregate ? 'pointer' : 'default';
            });
            feed.querySelectorAll('[data-action="toggle-replies"]').forEach(button => {
              const wrap = button.closest('.li')?.querySelector('[data-replies-wrap]');
              if (!wrap) return;
              const expanded = wrap.classList.contains('active');
              const currentCount = button.textContent.match(/(\\d+)/);
              if (currentCount) button.dataset.mtskReplyCount = currentCount[1];
              const count = button.dataset.mtskReplyCount;
              const label = expanded ? '收起回复 ⌃' : (count ? '展开' + count + '条回复 ⌄' : '展开回复 ⌄');
              if (button.textContent !== label) button.textContent = label;
              button.setAttribute('aria-expanded', String(expanded));
            });
          }
          new MutationObserver(updateControls).observe(feed, {subtree:true, childList:true, attributes:true, attributeFilter:['class']});
          updateControls();
          // The provider only increments a local counter for this action.
          // Suppress it until there is a real, authenticated write API.
          if (!aggregate) document.addEventListener('click', event => {
            if (event.target.closest && event.target.closest('[data-action="like"]')) {
              event.preventDefault(); event.stopImmediatePropagation();
            }
          }, true);
        })();
        """
    }
}
