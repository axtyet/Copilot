/* 自绘页示例（沙箱 iframe）。
 *
 * 演示最小自绘视图要用到的 bridge 调用：
 *   - onInit 拿宿主上下文（locale / 已授权权限 / 当前条目·订阅上下文）；
 *   - entries.query 拉一批条目；
 *   - entries.setRead / entries.setStarred 写条目状态（需 entries:write）；
 *   - navigate({ entryId }) 打开条目、navigate({ settings: true }) 打开宿主设置；
 *   - copyText / openExternal / toast 原语。
 *
 * 页面自己不联网（沙箱 CSP connect-src 'none'），数据一律经 bridge 走宿主接口；
 * 不引第三方库，DOM 手写，文本一律 textContent 落值。
 */
(function () {
  "use strict";

  var krss = window.krss || null;

  var listEl = document.getElementById("entry-list");
  var emptyEl = document.getElementById("empty");
  var errorEl = document.getElementById("error");
  var metaLine = document.getElementById("meta-line");
  var btnRefresh = document.getElementById("btn-refresh");
  var btnSettings = document.getElementById("btn-settings");

  var state = {
    locale: "",
    permissions: [],
    // 已读 / 星标态以 query 回执的 read / starred 为初始值，本次会话内的翻转作为乐观覆盖。
    readIds: Object.create(null),
    starredIds: Object.create(null)
  };

  function hasPermission(name) {
    return state.permissions.indexOf(name) >= 0;
  }

  function showError(message) {
    errorEl.hidden = !message;
    errorEl.textContent = message || "";
  }

  function renderMeta() {
    var bits = [];
    if (state.locale) bits.push("语言：" + state.locale);
    bits.push("权限：" + (state.permissions.length ? state.permissions.join(", ") : "无"));
    metaLine.textContent = bits.join(" · ");
  }

  function renderEntries(entries) {
    listEl.textContent = "";
    emptyEl.hidden = entries.length > 0;

    entries.forEach(function (entry) {
      var li = document.createElement("li");
      li.className = "kc-list__item entry-row";

      var main = document.createElement("div");
      main.className = "entry-row__main";

      var titleBtn = document.createElement("button");
      titleBtn.type = "button";
      titleBtn.className = "entry-row__title";
      titleBtn.textContent = entry.title || "(无标题)";
      titleBtn.addEventListener("click", function () {
        krss.navigate({ entryId: entry.id });
      });

      var metaBits = [];
      if (entry.author) metaBits.push(entry.author);
      if (entry.date) metaBits.push(entry.date);
      if (state.readIds[entry.id]) metaBits.push("已读");
      if (state.starredIds[entry.id]) metaBits.push("星标");
      if (metaBits.length) {
        var meta = document.createElement("p");
        meta.className = "entry-row__meta";
        meta.textContent = metaBits.join(" · ");
        main.appendChild(meta);
      }

      main.appendChild(titleBtn);

      var actions = document.createElement("div");
      actions.className = "entry-row__actions";
      var canWrite = hasPermission("entries:write");

      var readBtn = document.createElement("button");
      readBtn.type = "button";
      readBtn.className = "kc-button" + (state.readIds[entry.id] ? " is-active" : "");
      readBtn.disabled = !canWrite;
      readBtn.textContent = state.readIds[entry.id] ? "标未读" : "标已读";
      readBtn.addEventListener("click", function () {
        toggleRead(entry);
      });

      var starBtn = document.createElement("button");
      starBtn.type = "button";
      starBtn.className = "kc-button" + (state.starredIds[entry.id] ? " is-active" : "");
      starBtn.disabled = !canWrite;
      starBtn.textContent = state.starredIds[entry.id] ? "取消星标" : "星标";
      starBtn.addEventListener("click", function () {
        toggleStarred(entry);
      });

      var copyBtn = document.createElement("button");
      copyBtn.type = "button";
      copyBtn.className = "kc-button";
      copyBtn.textContent = "复制链接";
      copyBtn.disabled = !entry.url;
      copyBtn.addEventListener("click", function () {
        krss.copyText(entry.url)
          .then(function () { krss.toast("链接已复制"); })
          .catch(function (err) { showError(err && err.message ? err.message : "复制失败"); });
      });

      var openBtn = document.createElement("button");
      openBtn.type = "button";
      openBtn.className = "kc-button";
      openBtn.textContent = "外部打开";
      openBtn.disabled = !entry.url;
      openBtn.addEventListener("click", function () {
        krss.openExternal(entry.url)
          .catch(function (err) { showError(err && err.message ? err.message : "打开失败"); });
      });

      actions.appendChild(readBtn);
      actions.appendChild(starBtn);
      actions.appendChild(copyBtn);
      actions.appendChild(openBtn);

      li.appendChild(main);
      li.appendChild(actions);
      listEl.appendChild(li);
    });
  }

  function toggleRead(entry) {
    var next = !state.readIds[entry.id];
    krss.entries.setRead(entry.id, next)
      .then(function () {
        state.readIds[entry.id] = next;
        renderEntries(currentEntries());
      })
      .catch(function (err) {
        showError(err && err.message ? err.message : "标记已读失败");
      });
  }

  function toggleStarred(entry) {
    var next = !state.starredIds[entry.id];
    krss.entries.setStarred(entry.id, next)
      .then(function () {
        state.starredIds[entry.id] = next;
        renderEntries(currentEntries());
      })
      .catch(function (err) {
        showError(err && err.message ? err.message : "星标失败");
      });
  }

  var currentEntriesCache = [];
  function currentEntries() {
    return currentEntriesCache;
  }

  function loadAndCache() {
    krss.entries.query({ limit: 30 })
      .then(function (entries) {
        currentEntriesCache = Array.isArray(entries) ? entries : [];
        // 回执已带 read / starred：先用持久态回填本地态，会话内翻转再覆盖。
        state.readIds = Object.create(null);
        state.starredIds = Object.create(null);
        currentEntriesCache.forEach(function (entry) {
          state.readIds[entry.id] = entry.read === true;
          state.starredIds[entry.id] = entry.starred === true;
        });
        showError("");
        renderEntries(currentEntriesCache);
      })
      .catch(function (err) {
        showError(err && err.message ? err.message : "条目加载失败");
      });
  }

  btnRefresh.addEventListener("click", loadAndCache);
  btnSettings.addEventListener("click", function () {
    krss.navigate({ settings: true });
  });

  if (!krss) {
    showError("bridge 不可用：页面需要在 Krss 沙箱里打开");
    return;
  }

  krss.onInit(function (init) {
    state.locale = (init && typeof init.locale === "string") ? init.locale : "";
    state.permissions = (init && Array.isArray(init.permissions)) ? init.permissions : [];
    renderMeta();
    loadAndCache();
  });
})();
