// UI smoke test: the built UI (internal/webui/dist) against a real daemon,
// in a real browser. Everything is local: a test home and ports, nodes that
// point at a closed local port, and a local stand-in for the update check.
//
//   make ui-smoke                 (builds bin/linker first)
//   node scripts/ui-smoke/smoke.cjs
//
// Environment:
//   LINKER_BIN    linker binary (default <repo>/bin/linker)
//   UI_SMOKE_DIR  work folder for the daemon home, screenshots and log.json
//                 (default: a new temporary folder; kept after the run)
//   UI_SMOKE_SHOTS=all  also screenshot pages that pass
//   UI_SMOKE_ONLY=<text>  run only the steps whose name contains it, while
//                 working on one (CI runs them all)
//   UI_SMOKE_DIST built UI to test (default <repo>/internal/webui/dist)
//   UI_SMOKE_WEB=1  test the LAN web UI instead (a router: daemon run
//                 --web-addr): sign in on its login page with a test
//                 password, run every check through the daemon's web
//                 address with that session, then sign out
//
// Prints PASS/FAIL per check and "RESULT pass=N fail=M"; exits 1 on any
// failure, 2 when it cannot start.
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const http = require("node:http");
// Fixture lines point at closed local ports, each line its own: Linker
// skips a line that is already there under another name (the same
// server, port and password). base keeps each step's ports apart.
const cred = Buffer.from("aes-128-gcm:ui-smoke").toString("base64url");
const lines = (names, base) => names.map((n, i) => `ss://${cred}@127.0.0.1:${base + i}#${encodeURIComponent(n)}`).join("\n");
const net = require("node:net");
const { spawn } = require("node:child_process");

let chromium;
try {
  ({ chromium } = require("playwright"));
} catch {
  console.error("ui-smoke: playwright not found; run `npm ci` in scripts/ui-smoke (and `npx playwright install chromium`)");
  process.exit(2);
}

const ROOT = path.resolve(__dirname, "../..");
const BIN = process.env.LINKER_BIN || path.join(ROOT, "bin", "linker");
const DIST = path.resolve(process.env.UI_SMOKE_DIST || path.join(ROOT, "internal", "webui", "dist"));
const OUT = process.env.UI_SMOKE_DIR || fs.mkdtempSync(path.join(os.tmpdir(), "linker-ui-smoke-"));
const ALL_SHOTS = process.env.UI_SMOKE_SHOTS === "all";
const WEB = process.env.UI_SMOKE_WEB === "1";
const ONLY = (process.env.UI_SMOKE_ONLY || "").toLowerCase();
const WEB_PASSWORD = "ui-smoke-password"; // a fixture, not a secret

// Pages in sidebar order (web/src/App.tsx).
const PAGES = ["home", "locations", "apps", "devices", "sites", "agents", "settings", "policies", "requests", "stats", "logs", "rules", "subscriptions", "overview", "backups", "profile", "audit"];
const WIDTHS = [1100, 860];
const THEMES = ["light", "dark"];

let pass = 0;
let fail = 0;
const log = { checks: [], console: [] };
const ok = (name) => {
  pass++;
  log.checks.push({ name, ok: true });
  console.log(`PASS ${name}`);
};
const bad = (name, why) => {
  fail++;
  log.checks.push({ name, ok: false, why });
  console.log(`FAIL ${name}${why ? `: ${why}` : ""}`);
};
const die = (msg) => {
  console.error(`ui-smoke: ${msg}`);
  process.exit(2);
};
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const slug = (s) => s.replace(/[^a-z0-9]+/gi, "-").replace(/^-|-$/g, "").toLowerCase();

// freePort finds a port for a program that starts later. Not one the
// system picks (listen(0)): that comes from the range outgoing connections
// use (32768 and up on Linux), so any connection could take it before the
// program does ("address already in use"). And above the fixture lines'
// ports (21000 to 26999, see lines()): a line on the same port as the first
// two is the same line, and importing it would skip it.
const givenPorts = new Set();
async function freePort() {
  for (let i = 0; i < 100; i++) {
    const port = 27000 + Math.floor(Math.random() * 5000);
    if (givenPorts.has(port)) continue;
    givenPorts.add(port);
    const free = await new Promise((resolve) => {
      const s = net.createServer();
      s.unref();
      s.on("error", () => resolve(false));
      s.listen(port, "127.0.0.1", () => s.close(() => resolve(true)));
    });
    if (free) return port;
  }
  throw new Error("no free port between 27000 and 32000");
}

function listen(server) {
  return new Promise((resolve) => server.listen(0, "127.0.0.1", () => resolve(server.address().port)));
}

const TYPES = { ".html": "text/html; charset=utf-8", ".js": "text/javascript", ".css": "text/css", ".svg": "image/svg+xml", ".png": "image/png", ".woff2": "font/woff2", ".json": "application/json" };

async function main() {
  if (!fs.existsSync(BIN)) die(`no linker binary at ${BIN} (run make build)`);
  if (!fs.existsSync(path.join(DIST, "index.html"))) die(`no built UI in ${DIST} (run make web)`);
  const home = path.join(OUT, "home");
  const shots = path.join(OUT, "screenshots");
  fs.mkdirSync(home, { recursive: true });
  fs.mkdirSync(shots, { recursive: true });
  console.log(`ui-smoke: binary ${BIN}, output in ${OUT}`);

  // Local stand-in for the GitHub release API (update check).
  const updates = http.createServer((req, res) => {
    res.writeHead(200, { "Content-Type": "application/json" });
    res.end(JSON.stringify({ tag_name: "v0.0.1", name: "v0.0.1", body: "", html_url: "http://127.0.0.1/", published_at: "2026-01-01T00:00:00Z", assets: [] }));
  });
  const updatesPort = await listen(updates);

  const [apiPort, mixedPort, deadPort, webPort] = await Promise.all([freePort(), freePort(), freePort(), freePort()]);
  // Nodes point at a local port nobody listens on: the core starts, but no
  // traffic leaves the machine. Passwords are fixtures, not secrets.
  fs.writeFileSync(
    path.join(home, "profile.yaml"),
    `mode: rule
listen: 127.0.0.1:${mixedPort}
proxies:
  - {name: Tokyo 01, type: shadowsocks, server: 127.0.0.1, port: ${deadPort}, method: aes-128-gcm, password: ui-smoke}
  - {name: US West, type: shadowsocks, server: 127.0.0.1, port: ${deadPort}, method: aes-128-gcm, password: ui-smoke}
groups:
  - {name: Proxy, type: select, proxies: [Tokyo 01, US West, DIRECT]}
  - {name: AI, type: select, proxies: [US West, Tokyo 01]}
rules:
  - SRC-IP-CIDR,192.0.2.23/32,DIRECT
  - PROCESS-NAME,Telegram,Proxy
  - DOMAIN-SUFFIX,example.com,AI
  - AND,((DOMAIN-SUFFIX,example.net),(NETWORK,udp)),REJECT
  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve
  - MATCH,Proxy
`,
    { mode: 0o600 },
  );

  // Data used so far: two days and three hours, by app, line and LAN
  // device (192.0.2.x stands in for phones on the LAN), with more apps than
  // the ranking shows so "Other" appears.
  {
    const pad = (n) => String(n).padStart(2, "0");
    const date = (d) => `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}`;
    const now = new Date();
    const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1);
    const MB = 1 << 20;
    const bucket = (k) => {
      const apps = { Safari: [k * 3 * MB, k * 90 * MB], Telegram: [k * MB, k * 25 * MB], Slack: [k * MB, k * 8 * MB] };
      for (let i = 1; i <= 12; i++) apps[`helper-${i}`] = [k * 10000, k * (13 - i) * 100000];
      return {
        apps,
        vias: { "Tokyo 01": [k * 4 * MB, k * 100 * MB], DIRECT: [k * MB, k * 24 * MB] },
        devices: { "192.0.2.20": [k * MB, k * 30 * MB], "192.0.2.21": [k * 100000, k * 2 * MB] },
      };
    };
    // Hourly detail for the start day and the day after. The page's
    // "Today" is the daemon's local day when the Data usage step runs, not
    // when this fixture is written: a run that crosses midnight would
    // otherwise find no hours for the new day, show "No data" and no chart.
    const tomorrow = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1);
    const hours = {};
    for (const h of [Math.max(0, now.getHours() - 2), now.getHours()]) hours[`${date(now)}T${pad(h)}`] = bucket(1);
    for (const h of [0, 1]) hours[`${date(tomorrow)}T${pad(h)}`] = bucket(1);
    fs.writeFileSync(path.join(home, "stats.json"), JSON.stringify({ version: 2, days: { [date(yesterday)]: bucket(3), [date(now)]: bucket(2) }, hours }), { mode: 0o600 });
  }

  // Service check results kept from an earlier check (unlock.json), so the
  // Lines page has tags without asking any service: Tokyo 01 works with
  // Netflix in Japan and ChatGPT, Claude refuses it; US West has Netflix's
  // own titles only, YouTube Premium with limits, Claude, and Gemini gave
  // no answer.
  {
    const at = new Date(Date.now() - 60 * 60 * 1000).toISOString();
    const results = {
      "Tokyo 01": { netflix: { status: "available", region: "JP", checked_at: at }, chatgpt: { status: "available", region: "JP", checked_at: at }, claude: { status: "blocked", checked_at: at } },
      "US West": { netflix: { status: "partial", region: "US", checked_at: at }, claude: { status: "available", region: "US", checked_at: at }, "youtube-premium": { status: "partial", checked_at: at }, gemini: { status: "error", error: "timeout", checked_at: at } },
    };
    fs.writeFileSync(path.join(home, "unlock.json"), JSON.stringify({ results }), { mode: 0o600 });
  }

  const daemonLog = fs.openSync(path.join(OUT, "daemon.log"), "w");
  // A foreign application's configuration lives in a separate fake OS home.
  // Only the daemon receives this HOME; Playwright keeps its browser cache.
  const sourceHome = path.join(OUT, "source-home");
  const sourceData = path.join(sourceHome, "AppData", "Roaming");
  const sourceRoot = process.platform === "darwin"
    ? path.join(sourceHome, "Library", "Application Support", "io.github.clash-verge-rev.clash-verge-rev")
    : process.platform === "win32" ? path.join(sourceData, "io.github.clash-verge-rev.clash-verge-rev")
      : path.join(sourceHome, ".local", "share", "io.github.clash-verge-rev.clash-verge-rev");
  fs.mkdirSync(path.join(sourceRoot, "profiles"), { recursive: true });
  fs.writeFileSync(path.join(sourceRoot, "profiles.yaml"), "current: active\nitems:\n  - {uid: active, file: active.yaml, name: Migration fixture, type: local}\n  - {uid: broken, file: broken.yaml, name: Unreadable fixture, type: local}\n", { mode: 0o600 });
  const sourceFile = path.join(sourceRoot, "profiles", "active.yaml");
  const sourceBody = `proxies: [{name: Migration node, type: http, server: 127.0.0.1, port: ${deadPort}, username: fixture, password: migration-secret}]\nproxy-groups: [{name: Imported, type: select, proxies: [Migration node]}]\nrules: ["MATCH,Imported"]\n`;
  fs.writeFileSync(sourceFile, sourceBody, { mode: 0o600 });
  fs.writeFileSync(path.join(sourceRoot, "profiles", "broken.yaml"), "proxies: [", { mode: 0o600 });
  const sourceMTime = fs.statSync(sourceFile).mtimeMs;
  if (WEB) {
    const set = require("node:child_process").spawnSync(BIN, ["--home", home, "web", "password"], { input: `${WEB_PASSWORD}\n` });
    if (set.status !== 0) die(`linker web password failed: ${set.stdout}${set.stderr}`);
  }
  // A stand-in for Claude Code, found on PATH like the real one: the
  // assistant can hand chats to it (Linux and macOS only).
  const fakeBin = path.join(OUT, "fake-bin");
  fs.mkdirSync(fakeBin, { recursive: true });
  fs.writeFileSync(path.join(fakeBin, "claude"), FAKE_CLAUDE.replace("ARGS_FILE", JSON.stringify(path.join(OUT, "fake-claude-args.json"))), { mode: 0o755 });
  const daemonArgs = ["--home", home, "daemon", "run", "--addr", `127.0.0.1:${apiPort}`];
  if (WEB) daemonArgs.push("--web-addr", `127.0.0.1:${webPort}`);
  const daemon = spawn(BIN, daemonArgs, {
    env: { ...process.env, HOME: sourceHome, USERPROFILE: sourceHome, APPDATA: sourceData, XDG_CONFIG_HOME: path.join(sourceHome, ".config"), LINKER_HOME: "", LINKER_SECRETS: "file" /* never a real keychain */, LINKER_UPDATE_API: `http://127.0.0.1:${updatesPort}/latest`, PATH: `${fakeBin}${path.delimiter}${process.env.PATH}` },
    stdio: ["ignore", daemonLog, daemonLog],
  });
  let daemonExit;
  daemon.on("exit", (code) => (daemonExit = code));
  const epFile = path.join(home, "daemon.json");
  for (let i = 0; i < 100 && !fs.existsSync(epFile) && daemonExit === undefined; i++) await sleep(100);
  if (!fs.existsSync(epFile)) die(`daemon did not start (see ${path.join(OUT, "daemon.log")})`);
  const ep = JSON.parse(fs.readFileSync(epFile, "utf8"));

  // The desktop app serves the UI and /v1 from one origin without a token;
  // this server does the same: dist files, and /v1 forwarded with the token.
  const ui = http.createServer((req, res) => {
    if (req.url.startsWith("/v1/")) {
      const up = http.request(
        { host: "127.0.0.1", port: apiPort, path: req.url, method: req.method, headers: { ...req.headers, host: `127.0.0.1:${apiPort}`, authorization: `Bearer ${ep.token}` } },
        (r) => {
          res.writeHead(r.statusCode, r.headers);
          r.pipe(res);
        },
      );
      up.on("error", (e) => {
        res.writeHead(502);
        res.end(String(e));
      });
      req.pipe(up);
      return;
    }
    let file = path.normalize(path.join(DIST, decodeURIComponent(req.url.split("?")[0])));
    if (!file.startsWith(DIST) || !fs.existsSync(file) || fs.statSync(file).isDirectory()) file = path.join(DIST, "index.html");
    res.writeHead(200, { "Content-Type": TYPES[path.extname(file)] || "application/octet-stream" });
    fs.createReadStream(file).pipe(res);
  });
  const uiPort = await listen(ui);
  let base = `http://127.0.0.1:${uiPort}`;
  let cookie = ""; // the web UI's session (UI_SMOKE_WEB)
  const api = async (method, p, body) => {
    const headers = body ? { "Content-Type": "application/json" } : {};
    if (cookie) Object.assign(headers, { Cookie: cookie, Origin: base });
    const r = await fetch(base + p, { method, headers, body: body ? JSON.stringify(body) : undefined });
    const data = await r.json().catch(() => undefined);
    if (!r.ok) throw new Error(`${method} ${p}: ${r.status} ${data?.message ?? ""}`);
    return data;
  };

  // Start the core so pages render in the connected state.
  try {
    await api("POST", "/v1/core/start", {});
    ok("core starts with local-only nodes");
  } catch (e) {
    bad("core starts with local-only nodes", e.message);
  }

  englishCounts();
  const browser = await chromium.launch({ args: ["--no-proxy-server"] });
  tolerateGoneRequests(browser);
  const started = Date.now();
  try {
    if (WEB) {
      base = `http://127.0.0.1:${webPort}`;
      for (let i = 0; i < 50; i++) {
        if (await fetch(base + "/v1/web/state").then(() => true, () => false)) break;
        await sleep(100);
      }
      const session = await webSignIn(browser, base, shots);
      if (!session) throw new Error("web sign-in failed; nothing else to test");
      cookie = `${session.name}=${session.value}`;
      // Every page below runs in a browser signed in with this session.
      const newContext = browser.newContext.bind(browser);
      browser.newContext = async (opts) => {
        const ctx = await newContext(opts);
        await ctx.addCookies([session]);
        return ctx;
      };
    }
    for (const theme of THEMES) for (const width of WIDTHS) await sweep(browser, base, theme, width, shots);
    await accentChecks(browser, base, api, shots);
    await interactions(browser, base, api, shots);
    await languageAndKeys(browser, base, api, shots);
    await ruleSets(browser, base, api, shots);
    await listenersAndSubRules(browser, base, api, shots);
    await desktopGateway(browser, base, api, shots);
    await killSwitch(browser, base, api, shots);
    await assistantChecks(browser, base, api, shots);
    if (fs.readFileSync(sourceFile, "utf8") !== sourceBody || fs.statSync(sourceFile).mtimeMs !== sourceMTime) bad("migration source stays read-only", "source bytes or modification time changed");
    else ok("migration source stays read-only");
    if (ALL_SHOTS) await sidebarShots(browser, base, shots);
    if (WEB) await webSignOut(browser, base, shots);
  } finally {
    await browser.close();
    try {
      await api("POST", "/v1/core/stop", {});
    } catch {
      // the daemon is going away anyway
    }
    daemon.kill("SIGTERM");
    ui.close();
    updates.close();
  }
  fs.writeFileSync(path.join(OUT, "log.json"), JSON.stringify(log, null, 2));
  console.log(`ui-smoke: browser checks took ${((Date.now() - started) / 1000).toFixed(1)}s`);
  console.log(`RESULT pass=${pass} fail=${fail}`);
  process.exit(fail === 0 && pass > 0 ? 0 : 1);
}

// webSignIn: the LAN web UI's sign-in page in both themes and widths, a
// wrong password, then the right one. Returns the session cookie.
async function webSignIn(browser, base, shots) {
  for (const theme of THEMES)
    for (const width of WIDTHS) {
      const ctx = await browser.newContext({ viewport: { width, height: 800 }, colorScheme: theme });
      const page = await ctx.newPage();
      const problems = watch(page, () => `web login ${theme} ${width}`);
      await page.goto(base + "/");
      await page.waitForSelector("#pw", { state: "visible" });
      if (new URL(page.url()).pathname === "/login") ok(`web ${theme} ${width}: signed out, / goes to the sign-in page`);
      else bad(`web ${theme} ${width}: signed out, / goes to the sign-in page`, page.url());
      const wide = await page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth);
      if (wide) bad(`web ${theme} ${width}: sign-in page fits`, "scrolls sideways");
      await page.screenshot({ path: path.join(shots, `web-login-${theme}-${width}.png`) });
      if (problems.length) bad(`web ${theme} ${width}: sign-in page without errors`, problems.join("; "));
      else ok(`web ${theme} ${width}: sign-in page without errors`);
      await ctx.close();
    }
  const ctx = await browser.newContext({ viewport: { width: 1100, height: 800 } });
  const page = await ctx.newPage();
  await page.goto(base + "/login");
  await page.fill("#pw", "not the password");
  await page.click("#go");
  await page.waitForFunction(() => document.getElementById("msg").textContent !== "");
  const msg = await page.textContent("#msg");
  if (/wrong password/i.test(msg)) ok("web: a wrong password is refused and said so");
  else bad("web: a wrong password is refused and said so", msg);
  await page.screenshot({ path: path.join(shots, "web-login-wrong.png") });
  await page.fill("#pw", WEB_PASSWORD);
  await Promise.all([page.waitForURL((u) => u.pathname === "/"), page.click("#go")]);
  await page.waitForSelector("nav, aside", { timeout: 15000 }).catch(() => {});
  const session = (await ctx.cookies()).find((c) => c.name === "linker_session");
  if (session && session.httpOnly && session.sameSite === "Strict") ok("web: signed in, HttpOnly SameSite=Strict session cookie");
  else bad("web: signed in, HttpOnly SameSite=Strict session cookie", JSON.stringify(session));
  const status = await page.evaluate(() => fetch("/v1/status").then((r) => r.status));
  if (status === 200) ok("web: the API answers the signed-in browser");
  else bad("web: the API answers the signed-in browser", String(status));
  await ctx.close();
  return session;
}

// webSignOut: Settings shows the web session; Sign out ends it, and the
// next API call sends the browser back to the sign-in page.
async function webSignOut(browser, base, shots) {
  const ctx = await browser.newContext({ viewport: { width: 1100, height: 800 } });
  const page = await ctx.newPage();
  await page.goto(base + "/#settings");
  const button = page.getByRole("button", { name: "Sign out" });
  try {
    await button.waitFor({ timeout: 15000 });
    ok("web: Settings offers Sign out");
  } catch {
    bad("web: Settings offers Sign out", "no button");
    await ctx.close();
    return;
  }
  await page.screenshot({ path: path.join(shots, "web-settings-signout.png") });
  await Promise.all([page.waitForURL((u) => u.pathname === "/login"), button.click()]);
  ok("web: Sign out goes to the sign-in page");
  const status = await page.evaluate(() => fetch("/v1/status").then((r) => r.status));
  if (status === 401) ok("web: after signing out the API refuses the browser");
  else bad("web: after signing out the API refuses the browser", String(status));
  await ctx.close();
}

// watch collects what a page reports: console errors, uncaught errors,
// failed or 5xx API requests.
function watch(page, where) {
  const problems = [];
  page.on("console", (m) => {
    if (m.type() === "error") problems.push(`console: ${m.text()}`);
    if (m.type() === "error" || m.type() === "warning") log.console.push({ where: where(), type: m.type(), text: m.text() });
  });
  page.on("pageerror", (e) => {
    problems.push(`pageerror: ${e.message}`);
    log.console.push({ where: where(), type: "pageerror", text: String(e.stack || e) });
  });
  page.on("requestfailed", (r) => {
    // Polls cut short by navigation are not failures.
    if (r.failure()?.errorText === "net::ERR_ABORTED") return;
    problems.push(`request failed: ${r.method()} ${new URL(r.url()).pathname} ${r.failure()?.errorText}`);
  });
  page.on("response", (r) => {
    if (r.status() >= 500) problems.push(`HTTP ${r.status()}: ${r.request().method()} ${new URL(r.url()).pathname}`);
  });
  return problems;
}

// tolerateGoneRequests: a stub that first asks the daemon (route.fetch) may
// still wait for it when its page reloads, closes or drops the stub. Its
// request is gone then, and answering it throws outside every step, which
// would end the whole run. Any other error in a stub still does.
const GONE = /Route is already handled|Request context disposed|response has been disposed|has been closed/;
function tolerateGoneRequests(browser) {
  const newContext = browser.newContext.bind(browser);
  browser.newContext = async (options) => {
    const ctx = await newContext(options);
    ctx.on("page", (page) => {
      const wrapped = new WeakMap(); // stub -> what is registered for it
      const route = page.route.bind(page);
      const unroute = page.unroute.bind(page);
      page.route = (url, stub, opts) => {
        const run = async (...args) => {
          try {
            await stub(...args);
          } catch (e) {
            if (!GONE.test(String(e?.message))) throw e;
          }
        };
        wrapped.set(stub, run);
        return route(url, run, opts);
      };
      page.unroute = (url, stub) => unroute(url, stub && (wrapped.get(stub) ?? stub));
    });
    return ctx;
  };
}

async function newPage(browser, base, theme, width, where) {
  const ctx = await browser.newContext({ viewport: { width, height: 800 }, colorScheme: theme });
  await ctx.addInitScript(
    ([th]) => {
      localStorage.setItem("linker.theme", th);
      localStorage.setItem("linker.lang", "en");
      localStorage.setItem("linker.advanced", "1");
    },
    [theme],
  );
  const page = await ctx.newPage();
  const problems = watch(page, where);
  await page.goto(`${base}/#home`);
  await page.waitForSelector("main");
  return { ctx, page, problems };
}

// overflow lists elements that scroll sideways: the page itself, or any
// element whose content is wider than it and may scroll.
function overflow(page) {
  return page.evaluate(() => {
    const out = [];
    const de = document.documentElement;
    if (de.scrollWidth > de.clientWidth + 1) out.push(`page ${de.scrollWidth}px > ${de.clientWidth}px`);
    for (const el of document.querySelectorAll("body *")) {
      const ox = getComputedStyle(el).overflowX;
      if ((ox === "auto" || ox === "scroll") && el.scrollWidth > el.clientWidth + 1) {
        const name = el.tagName.toLowerCase() + (el.className && typeof el.className === "string" ? "." + el.className.trim().split(/\s+/).slice(0, 3).join(".") : "");
        out.push(`${name} ${el.scrollWidth}px > ${el.clientWidth}px`);
      }
    }
    return out;
  });
}

// windowScroll reports when the window itself is taller than the viewport
// or has been scrolled: only the sidebar list and the page content may
// scroll, or the title bar and sidebar slide out of view.
function windowScroll(page) {
  return page.evaluate(() => {
    const out = [];
    const h = window.innerHeight;
    for (const [name, el] of [["page", document.documentElement], ["#root", document.getElementById("root")]]) {
      if (el && el.scrollHeight > h + 1) out.push(`vertical scroll: ${name} ${el.scrollHeight}px > ${h}px`);
    }
    if (window.scrollY || document.documentElement.scrollTop) out.push(`window scrolled by ${window.scrollY}px`);
    return out;
  });
}

// sidebarShots saves the sidebar with Advanced open, in Chinese, light and
// dark, for reviewing its layout by eye.
async function sidebarShots(browser, base, shots) {
  for (const theme of THEMES) {
    const ctx = await browser.newContext({ viewport: { width: 1100, height: 900 }, colorScheme: theme });
    await ctx.addInitScript(([th]) => {
      localStorage.setItem("linker.theme", th);
      localStorage.setItem("linker.lang", "zh");
      localStorage.setItem("linker.advanced", "1");
    }, [theme]);
    const page = await ctx.newPage();
    await page.goto(`${base}/#rules`);
    await page.waitForSelector("main h1");
    await sleep(400);
    await page.screenshot({ path: path.join(shots, `sidebar-zh-${theme}.png`), clip: { x: 0, y: 0, width: 440, height: 900 } });
    await ctx.close();
  }
}

async function sweep(browser, base, theme, width, shots) {
  let current = "home";
  const { ctx, page, problems } = await newPage(browser, base, theme, width, () => `${current} ${theme} ${width}`);
  try {
    for (const id of PAGES) {
      current = id;
      const name = `${id} (${theme}, ${width})`;
      problems.length = 0;
      await page.evaluate((h) => (location.hash = h), id);
      await page.reload();
      await page.waitForSelector("main h1, main [role=alert]", { timeout: 8000 }).catch(() => {});
      await page.waitForLoadState("networkidle", { timeout: 4000 }).catch(() => {});
      await sleep(250);
      const found = [...problems];
      const crashed = await page.locator("text=Something went wrong").count();
      if (crashed) found.push("page shows its error screen");
      const active = await page.locator("nav [aria-current=page], aside [aria-current=page]").count();
      if (!active) found.push("no sidebar item is current");
      found.push(...(await overflow(page)).map((o) => `horizontal scroll: ${o}`));
      found.push(...(await windowScroll(page)));
      if (found.length) {
        bad(name, found.join("; "));
        await page.screenshot({ path: path.join(shots, `${slug(name)}.png`), fullPage: true });
      } else {
        ok(name);
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, `${slug(name)}.png`) });
      }
    }
    current = "Surge import";
    await step(page, problems, shots, `Surge import preview (${theme}, ${width})`, async () => {
      await page.goto(`${base}/#locations`);
      await page.reload(); // The app reads its initial page from the hash on load.
      await page.getByRole("button", { name: "Add", exact: true }).click();
      const dialog = page.getByRole("dialog");
      const conf = [
        "[Proxy] // synthetic example",
        "Demo = http, 127.0.0.1, 18081, tfo=true, test-url=http://127.0.0.1/test",
        "[Proxy Group]",
        "Proxy = select, Demo, DIRECT",
        "[Rule]",
        "DOMAIN-SUFFIX,example.invalid,DIRECT",
        "FINAL,Proxy",
      ].join("\n");
      // Any file can be chosen: a filter greys out, on macOS, a .json
      // configuration or a subscription saved without an extension.
      if ((await dialog.locator("input[type=file]").getAttribute("accept")) !== null) throw new Error("the configuration file button filters files by extension");
      // A Linker backup, whatever its name: said plainly, its content (which
      // can hold credentials) not shown, with the way to its own page.
      const note = dialog.locator("[data-linker-backup]");
      for (const format of ["linker-backup-encrypted", "linker-backup"]) {
        await dialog.locator("input[type=file]").setInputFiles({ name: "my.json", mimeType: "application/json", buffer: Buffer.from(JSON.stringify({ format, version: 1 })) });
        await note.getByText("This is a Linker backup", { exact: true }).waitFor();
        if (await dialog.locator("textarea").inputValue()) throw new Error("a backup's content fills the box");
        if (await dialog.getByRole("button", { name: "Import", exact: true }).isEnabled()) throw new Error("a backup can be imported as lines");
        await dialog.locator("textarea").fill("");
        await dialog.locator("textarea").fill("trojan://secret@127.0.0.1:18443#A");
        await until(async () => !(await note.count()), "the note goes when something else is typed");
      }
      await dialog.locator("textarea").fill('{"format":"linker-backup","version":1}');
      await note.waitFor();
      await page.screenshot({ path: path.join(shots, `import-backup-${theme}-${width}.png`) });
      await note.getByRole("button", { name: "Manage backups", exact: true }).click();
      await page.getByRole("heading", { name: "Backup & restore", exact: true }).first().waitFor();
      if (await dialog.count()) throw new Error("the import dialog stays over the backups page");
      await page.goto(`${base}/#locations`);
      await page.reload();
      await page.getByRole("button", { name: "Add", exact: true }).click();
      await dialog.locator("input[type=file]").setInputFiles({ name: "subscribe", mimeType: "application/octet-stream", buffer: Buffer.from("trojan://secret@127.0.0.1:18443#No Extension") });
      // The file is read asynchronously: wait for the box to fill.
      await until(async () => (await dialog.locator("textarea").inputValue()) === "trojan://secret@127.0.0.1:18443#No Extension", "a file without an extension filled the box");
      await dialog.locator("input[type=file]").setInputFiles({ name: "example.conf", mimeType: "text/plain", buffer: Buffer.from(conf) });
      await dialog.getByRole("status").filter({ hasText: "Detected Surge" }).waitFor();
      const apply = dialog.getByRole("button", { name: "Import", exact: true });
      if (await apply.isEnabled()) throw new Error("configuration import enabled before preview");
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("1 line · 1 group · 2 rules", { exact: true }).waitFor();
      if (!(await apply.isEnabled())) throw new Error("configuration import disabled after preview");
      await dialog.getByText(/tfo is not imported/).waitFor();
      await dialog.getByText(/test-url is not imported/).waitFor();
      const sideways = await overflow(page);
      if (sideways.length) throw new Error(sideways.join("; "));
      // Keep all four required review images even when the test passes.
      await page.screenshot({ path: path.join(shots, `surge-import-${theme}-${width}.png`) });
      await dialog.locator("textarea").fill(conf + "\n# edited");
      if (await apply.isEnabled()) throw new Error("editing retained a stale preview");
      // The first-run subscription shortcut shares this dialog; keep it
      // working when switching from a whole configuration back to a URL.
      await dialog.locator("textarea").fill("http://127.0.0.1:18081/subscription");
      await dialog.getByRole("button", { name: "Add as subscription", exact: true }).click();
      const subscription = page.getByRole("dialog");
      await subscription.locator("input").first().waitFor();
      if (await subscription.locator("input").first().inputValue() !== "http://127.0.0.1:18081/subscription") throw new Error("subscription shortcut lost the pasted URL");
      await subscription.getByRole("button", { name: "Close", exact: true }).click();
    });
    current = "Skipped lines";
    await step(page, problems, shots, `Skipped lines say why (${theme}, ${width})`, async () => {
      await page.goto(`${base}/#locations`);
      await page.reload();
      await page.getByRole("button", { name: "Add", exact: true }).click();
      const dialog = page.getByRole("dialog");
      const uuid = "8d5b1f3e-2c4a-4f1b-9e7d-6a0c3b2e1f00";
      const apply = dialog.getByRole("button", { name: "Import", exact: true });
      // Only lines Linker can't connect with (Trojan over XHTTP; Linker runs
      // XHTTP for VLESS only): the preview names each, in the app's words,
      // and never shows the link (the rest of it is the UUID).
      await dialog.locator("textarea").fill(`trojan://${uuid}@ru.example.com:443?type=xhttp&security=reality#RU XHTTP\ntrojan://${uuid}@nl.example.com:443?type=xhttp`);
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("RU XHTTP uses the XHTTP transport, which Linker can't connect with yet.", { exact: true }).waitFor();
      await dialog.getByText("trojan line to nl.example.com:443 uses the XHTTP transport, which Linker can't connect with yet.", { exact: true }).waitFor();
      // What the dialog shows, the pasted text in the box aside.
      const shown = await dialog.evaluate((d) => { const c = d.cloneNode(true); c.querySelectorAll("textarea").forEach((t) => t.remove()); return c.textContent; });
      if (shown.includes(uuid.slice(0, 8))) throw new Error("the import preview shows a UUID");
      if (await apply.isEnabled()) throw new Error("import enabled with nothing to import");
      await page.screenshot({ path: path.join(shots, `skipped-xhttp-${theme}-${width}.png`) });
      // An AmneziaWG configuration file imports as one line...
      const awg = "[Interface]\nPrivateKey = YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=\nAddress = 10.8.0.2/32\nJc = 4\nJmin = 40\nJmax = 70\nS1 = 15\nS2 = 68\nH1 = 1020\nH2 = 2020\nH3 = 3020\nH4 = 4020\n\n[Peer]\nPublicKey = YWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWFhYWE=\nAllowedIPs = 0.0.0.0/0\nEndpoint = awg.example.com:51820\n";
      await dialog.locator("textarea").fill(awg);
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("1 line (WireGuard configuration)", { exact: true }).waitFor();
      if (!(await apply.isEnabled())) throw new Error("an AmneziaWG configuration cannot be imported");
      // ...but one that uses AmneziaWG 1.5's J1-J3 or Itime is skipped, saying why.
      await dialog.locator("textarea").fill(awg.replace("Jc = 4\n", "Jc = 4\nJ1 = <b 0xabcdef>\n"));
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("awg.example.com:51820 uses AmneziaWG 1.5 settings (J1–J3, Itime) that later versions dropped. Ask for an AmneziaWG 2.0 or newer configuration.", { exact: true }).waitFor();
      if (await apply.isEnabled()) throw new Error("import enabled for an AmneziaWG 1.5 configuration");
      await page.screenshot({ path: path.join(shots, `skipped-awg15-${theme}-${width}.png`) });
      // The same file as plain WireGuard imports as one line.
      await dialog.locator("textarea").fill(awg.replace(/^(Jc|Jmin|Jmax|S1|S2|H1|H2|H3|H4) = .*\n/gm, ""));
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("1 line (WireGuard configuration)", { exact: true }).waitFor();
      if (!(await apply.isEnabled())) throw new Error("a WireGuard configuration cannot be imported");
      await dialog.getByRole("button", { name: "Close", exact: true }).click();
    });
    current = "Migration preview";
    await step(page, problems, shots, `Migration preview (${theme}, ${width})`, async () => {
      await page.goto(`${base}/#backups`);
      await page.reload();
      await page.getByRole("button", { name: "Migrate from Surge / Clash", exact: true }).click();
      const dialog = page.getByRole("dialog");
      await dialog.getByText("Migration fixture", { exact: true }).waitFor();
      await dialog.getByText("The configuration or its index has an invalid format.", { exact: true }).waitFor();
      const radios = dialog.getByRole("radio");
      if ((await radios.first().evaluate((e) => getComputedStyle(e).appearance)) !== "none") throw new Error("a radio button drawn by the system");
      // The app's focus ring for keyboard users (this runs in both themes).
      await radios.first().focus();
      await page.keyboard.press("Tab");
      await page.keyboard.press("Shift+Tab");
      const ring = await radios.first().evaluate((e) => {
        const c = getComputedStyle(e);
        return { focused: e === document.activeElement, style: c.outlineStyle, width: c.outlineWidth };
      });
      if (!ring.focused || ring.style !== "solid" || ring.width !== "2px") throw new Error(`focused radio: ${JSON.stringify(ring)}`);
      if (await radios.count() !== 2 || await radios.nth(1).isEnabled()) throw new Error("unreadable source is selectable or missing");
      const apply = dialog.getByRole("button", { name: "Import", exact: true });
      if (await apply.isEnabled()) throw new Error("migration enabled without preview");
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("1 line · 1 group · 1 rule", { exact: true }).waitFor();
      if (!(await apply.isEnabled())) throw new Error("migration preview cannot be applied");
      if ((await page.content()).includes("migration-secret")) throw new Error("source credentials reached the UI");
      const sideways = await overflow(page);
      if (sideways.length) throw new Error(sideways.join("; "));
      await page.screenshot({ path: path.join(shots, `migration-${theme}-${width}.png`) });
      await dialog.getByRole("button", { name: "Check again", exact: true }).click();
      await dialog.getByText("Migration fixture", { exact: true }).waitFor();
      if (await apply.isEnabled()) throw new Error("checking sources retained a stale preview");
      await dialog.getByRole("button", { name: "Close", exact: true }).click();
    });
    current = "Network policy DNS hosts (#607)";
    await step(page, problems, shots, `Settings › Network policies › DNS hosts (${theme}, ${width})`, async () => {
      // A network and one policy are simulated over the real daemon's
      // answers; what a saved policy does is covered by the Go tests.
      const office = { name: "Office", match: { cidr: ["192.168.68.0/24"] }, mode: "rule", hosts: { "bi.example.com": ["192.168.68.33"] } };
      let sent;
      const network = async (route) => {
        if (route.request().method() === "POST") {
          sent = route.request().postDataJSON();
          await route.fulfill({ json: { changed: true, summary: "network policy saved", summary_code: "settings.changed" } });
          return;
        }
        await route.fulfill({ json: { network: { interface: "en0", type: "ethernet", addrs: ["192.168.68.10/24"], gateway: "192.168.68.1" }, known: true, policy: "Office", hosts: office.hosts, policies: [office] } });
      };
      const query = async (route) =>
        route.fulfill({ json: { name: "bi.example.com", type: "A", step: "hosts", server: "hosts", match: "bi.example.com", reason: 'dns.hosts maps bi.example.com (network policy "Office")', reason_code: "hosts", reason_args: { key: "bi.example.com" }, hosts: ["192.168.68.33"], network_policy: "Office", fake_ip: false, live: false, live_error: "the core is not running; start it to see the answer" } });
      await page.route("**/v1/network", network);
      await page.route("**/v1/network/policies", network);
      await page.route("**/v1/dns/query", query);
      try {
        await page.goto(`${base}/#settings`);
        await page.reload();
        const toggle = page.getByRole("button", { name: "DNS hosts of Office", exact: true });
        await toggle.waitFor();
        await page.getByText("→ Rules, 1 DNS host", { exact: false }).waitFor();
        if ((await toggle.getAttribute("aria-expanded")) !== "false") throw new Error("hosts open at first");
        await toggle.click();
        const row = toggle.locator("xpath=ancestor::div[contains(@class,'border-b')][1]");
        await row.getByText("bi.example.com", { exact: true }).waitFor();
        await row.getByRole("textbox", { name: "DNS host name", exact: true }).fill("+.internal.example.com");
        await row.getByRole("textbox", { name: "DNS host addresses or domain", exact: true }).fill("192.168.68.34, 192.168.68.35");
        await row.getByRole("button", { name: "Add", exact: true }).click();
        await until(async () => !!sent, "the policy sent");
        const want = { "bi.example.com": ["192.168.68.33"], "+.internal.example.com": ["192.168.68.34", "192.168.68.35"] };
        if (JSON.stringify(sent.policy.hosts) !== JSON.stringify(want) || sent.policy.mode !== "rule" || sent.policy.match.cidr[0] !== "192.168.68.0/24" || sent.here) throw new Error(`sent ${JSON.stringify(sent)}`);
        await toggle.scrollIntoViewIfNeeded();
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));
        await page.screenshot({ path: path.join(shots, `netpolicy-hosts-${theme}-${width}.png`) });
        // DNS lookup says the policy's entry answered.
        const lookup = page.getByRole("textbox", { name: "Look up a name", exact: true });
        await lookup.fill("bi.example.com");
        await lookup.press("Enter");
        await page.getByText("Hosts maps bi.example.com · from the network policy Office", { exact: true }).waitFor();
        // A new policy can have only hosts: mode and line unchanged.
        sent = undefined;
        await page.getByRole("button", { name: "Add this network", exact: true }).click();
        const form = page.locator("#np-name").locator("xpath=ancestor::div[contains(@class,'space-y-3')][1]");
        await page.locator("#np-name").fill("Lab");
        await form.getByRole("button", { name: "Unchanged", exact: true }).click();
        const save = form.getByRole("button", { name: "Save", exact: true });
        if (await save.isEnabled()) throw new Error("a policy that changes nothing can be saved");
        await form.getByRole("textbox", { name: "DNS host name", exact: true }).fill("Git.Lab.Example.com");
        await form.getByRole("textbox", { name: "DNS host addresses or domain", exact: true }).fill("10.1.2.3");
        await form.getByRole("button", { name: "Add", exact: true }).click();
        await form.getByText("git.lab.example.com", { exact: true }).waitFor();
        await form.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, `netpolicy-hosts-add-${theme}-${width}.png`) });
        await save.click();
        await until(async () => !!sent, "the new policy sent");
        if (JSON.stringify(sent.policy.hosts) !== JSON.stringify({ "git.lab.example.com": ["10.1.2.3"] }) || sent.policy.mode || sent.policy.select || !sent.here) throw new Error(`sent ${JSON.stringify(sent)}`);
      } finally {
        await page.unroute("**/v1/network", network);
        await page.unroute("**/v1/network/policies", network);
        await page.unroute("**/v1/dns/query", query);
      }
    });
    current = "Dock icon setting (macOS app fixture)";
    await step(page, problems, shots, `Settings › Hide the Dock icon when the window is closed (${theme}, ${width})`, async () => {
      // The daemon here runs on Linux, where the setting is left out: the
      // macOS app's answer is simulated on top of the real one. What the
      // Dock does is checked on a Mac in Linker Preview.
      let dock = false;
      let sent;
      const fixture = async (route) => {
        if (route.request().method() === "PATCH") {
          sent = route.request().postDataJSON();
          if (typeof sent.hide_dock_icon === "boolean") dock = sent.hide_dock_icon;
          await route.fulfill({ json: { changed: true, summary: "settings changed", summary_code: "settings.changed" } });
          return;
        }
        const real = await (await route.fetch()).json();
        await route.fulfill({ json: { ...real, launch_silently: true, lightweight_window: false, hide_dock_icon: dock } });
      };
      await page.route("**/v1/settings", fixture);
      try {
        await page.goto(`${base}/#settings`);
        await page.reload();
        const sw = page.getByRole("switch", { name: "Hide the Dock icon when the window is closed", exact: true });
        await sw.waitFor();
        // Next to the lightweight window option, after it.
        const order = await page.getByRole("switch").evaluateAll((els) => els.map((el) => el.getAttribute("aria-label")));
        if (order.indexOf("Hide the Dock icon when the window is closed") !== order.indexOf("Free the window when closed") + 1) throw new Error(`not next to the lightweight window option: ${order.join(", ")}`);
        if ((await sw.getAttribute("aria-checked")) !== "false") throw new Error("on by default");
        await sw.click();
        await until(async () => sent && sent.hide_dock_icon === true, "the setting sent");
        if ("lightweight_window" in sent || "launch_silently" in sent) throw new Error("other window settings sent along");
        await until(async () => (await sw.getAttribute("aria-checked")) === "true", "switch on");
        await sw.scrollIntoViewIfNeeded();
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));
        await page.screenshot({ path: path.join(shots, `settings-dock-${theme}-${width}.png`) });
      } finally {
        await page.unroute("**/v1/settings", fixture);
      }
      // The real daemon (not macOS): no such row.
      await page.reload();
      await page.getByRole("switch").first().waitFor();
      if (await page.getByRole("switch", { name: "Hide the Dock icon when the window is closed", exact: true }).count()) throw new Error("shown off macOS");
    });
    current = "Menu bar style (macOS app fixture)";
    await step(page, problems, shots, `Settings › Menu bar (${theme}, ${width})`, async () => {
      // Like the Dock icon: the macOS app's answer on top of the real one.
      let app = { menu_bar_speed: true, menu_bar_style: "icon-speed", menu_bar_speed_lines: 2, menu_bar_speed_traffic: "all" };
      let sent;
      const fixture = async (route) => {
        if (route.request().method() === "PATCH") {
          sent = route.request().postDataJSON();
          app = { ...app, ...sent };
          await route.fulfill({ json: { changed: true, summary: "settings changed", summary_code: "settings.changed" } });
          return;
        }
        const real = await (await route.fetch()).json();
        await route.fulfill({ json: { ...real, ...app } });
      };
      const only = async (want) => {
        await until(async () => sent && JSON.stringify(sent) === JSON.stringify(want), `sent ${JSON.stringify(want)} and nothing else`);
      };
      await page.route("**/v1/settings", fixture);
      try {
        await page.goto(`${base}/#settings`);
        await page.reload();
        const one = page.getByRole("button", { name: "One line", exact: true });
        await one.waitFor();
        await one.scrollIntoViewIfNeeded();
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));
        await page.screenshot({ path: path.join(shots, `settings-menubar-${theme}-${width}.png`) });
        // One choice of what is shown: no separate speed switch.
        if (await page.getByRole("switch", { name: "Speed in the menu bar", exact: true }).count()) throw new Error("the speed switch as well as the style");
        await one.click();
        await only({ menu_bar_speed_lines: 1 });
        await page.getByRole("button", { name: "Through lines", exact: true }).click();
        await only({ menu_bar_speed_traffic: "proxied" });
        await page.getByRole("button", { name: "Speed only", exact: true }).click();
        await only({ menu_bar_style: "speed" });
        // Without a speed there is nothing to lay out.
        await page.getByRole("button", { name: "Icon", exact: true }).click();
        await only({ menu_bar_style: "icon" });
        await one.waitFor({ state: "detached" });
        if (await page.getByRole("button", { name: "Through lines", exact: true }).count()) throw new Error("what the speed counts, without a speed");
        // Elsewhere (Windows): the switch, no styles.
        app = { menu_bar_speed: true, menu_bar_speed_traffic: "all" };
        await page.reload();
        await page.getByRole("switch", { name: "Speed in the menu bar", exact: true }).waitFor();
        if (await page.getByRole("button", { name: "Speed only", exact: true }).count()) throw new Error("styles shown off macOS");
        await page.getByRole("button", { name: "Through lines", exact: true }).waitFor();
      } finally {
        await page.unroute("**/v1/settings", fixture);
      }
    });
    current = "Lines: add an automatic group";
    await step(page, problems, shots, `Lines › Automatic (fastest) › Add, for a main group without one (${theme}, ${width})`, async () => {
      // The fixture's Proxy has two lines and no automatic member, as an
      // imported Clash config often has: the card offers one, and adding
      // it puts a url-test group of those lines first, without choosing it.
      // The API through the page, which carries the session (UI_SMOKE_WEB).
      const api = async (method, p, body) => {
        const r = await page.request.fetch(base + p, { method, headers: { Origin: base }, data: body });
        if (!r.ok()) throw new Error(`${method} ${p}: ${r.status()} ${await r.text()}`);
        return r.json();
      };
      const saved = await api("GET", "/v1/profile?secrets=true");
      const proxy = async () => (await api("GET", "/v1/status")).groups.find((x) => x.name === "Proxy");
      try {
        const before = (await proxy()).selected;
        await page.goto(`${base}/#locations`);
        await page.reload();
        const card = page.locator("main [data-auto-add]");
        await card.waitFor();
        if (!(await card.innerText()).includes("Automatic (fastest)")) throw new Error(`card: ${await card.innerText()}`);
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));
        await page.screenshot({ path: path.join(shots, `lines-auto-add-${theme}-${width}.png`) });
        const add = card.getByRole("button", { name: "Add an automatic group (fastest line)", exact: true });
        if ((await add.innerText()).trim() !== "Add") throw new Error(`button: ${await add.innerText()}`);
        await add.click();
        await until(async () => (await proxy())?.members[0] === "Auto", "Auto first in Proxy");
        const cfg = (await api("GET", "/v1/groups/config")).groups.find((g) => g.name === "Auto");
        if (!cfg || cfg.type !== "url-test" || (cfg.proxies || []).join(",") !== "Tokyo 01,US West" || cfg.url || cfg.interval) throw new Error(`Auto: ${JSON.stringify(cfg)}`);
        if ((await proxy()).selected !== before) throw new Error(`the choice moved from ${before} to ${(await proxy()).selected}`);
        // The offer gives way to the usual Automatic card, not chosen.
        await until(async () => (await card.count()) === 0, "the offer gone");
        const auto = page.locator("main button").filter({ hasText: "Automatic (fastest)" });
        await auto.first().waitFor();
        await page.screenshot({ path: path.join(shots, `lines-auto-added-${theme}-${width}.png`) });
        // Chosen, it is a row like the lines below it, with all of its card
        // inside the page: no taller than a line, nothing cut off on top.
        await auto.first().click();
        await until(async () => (await proxy()).selected === "Auto", "Auto chosen");
        await page.locator('main [data-group-choice="Auto"][aria-current="true"]').waitFor();
        const size = await page.evaluate(() => {
          const row = document.querySelector('main [data-group-choice="Auto"]');
          let box = row.parentElement;
          while (box && getComputedStyle(box).overflowY !== "auto") box = box.parentElement;
          const h = (el) => el.getBoundingClientRect().height;
          return {
            row: h(row),
            line: Math.max(...[...document.querySelectorAll("main [data-line]")].map(h)),
            // Whatever comes first on the page needs room for its outline.
            room: box.firstElementChild.getBoundingClientRect().top - box.getBoundingClientRect().top + box.scrollTop,
          };
        });
        if (size.row > size.line || size.room < 1) throw new Error(`the Automatic row: ${JSON.stringify(size)}`);
        const wide = await overflow(page);
        if (wide.length) throw new Error(wide.join("; "));
        for (const lang of ["zh", "en"]) {
          await page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
          await page.reload();
          await page.locator('main [data-group-choice="Auto"][aria-current="true"]').waitFor();
          // The test lines cannot be reached; without the note about that the
          // choices come first, as they usually do.
          await page.addStyleTag({ content: "[data-failed-lines]{display:none!important}[data-failed-lines]+*{margin-top:0!important}" });
          await page.screenshot({ path: path.join(shots, `lines-auto-chosen-${lang}-${theme}-${width}.png`) });
        }
      } finally {
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" }).catch(() => {});
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
      }
    });
    current = "Lines: the filter row stays on top";
    await step(page, problems, shots, `Lines: the filter row stays at the top while the list scrolls (${theme}, ${width})`, async () => {
      const api = async (method, p, body) => {
        const r = await page.request.fetch(base + p, { method, headers: { Origin: base }, data: body });
        if (!r.ok()) throw new Error(`${method} ${p}: ${r.status()} ${await r.text()}`);
        return r.json();
      };
      const saved = await api("GET", "/v1/profile?secrets=true");
      const places = ["Tokyo", "Singapore", "Hong Kong", "London"];
      const names = Array.from({ length: 48 }, (_, i) => `${places[i % 4]} S${String(i + 1).padStart(2, "0")}`);
      const nodes = names.map((n, i) => `{name: ${n}, type: shadowsocks, server: 127.0.0.1, port: ${1100 + i}, method: aes-128-gcm, password: ui-smoke}`);
      const look = () =>
        page.evaluate(() => {
          const bar = document.querySelector("main [data-filters]");
          let box = bar.parentElement;
          while (getComputedStyle(box).overflowY !== "auto") box = box.parentElement;
          const r = bar.getBoundingClientRect();
          const b = box.getBoundingClientRect();
          const css = getComputedStyle(bar);
          // What a click on the row's empty left edge and centre would hit.
          const own = [r.left + 4, r.left + r.width / 2, r.right - 24].every((x) => bar.contains(document.elementFromPoint(x, r.top + 3)));
          return { top: r.top - b.top, height: r.height, wide: r.left <= b.left + 1 && r.right >= b.left + box.clientWidth - 1, own, bg: css.backgroundColor, line: css.borderBottomColor, stuck: "stuck" in bar.dataset, scroll: box.scrollTop };
        });
      const scrollTo = (y) =>
        page.evaluate((to) => {
          let box = document.querySelector("main [data-filters]").parentElement;
          while (getComputedStyle(box).overflowY !== "auto") box = box.parentElement;
          box.scrollTop = to;
        }, y);
      try {
        const yaml = saved.yaml
          .replace(/^proxies:\n( *)- /m, (_, ind) => `proxies:\n${nodes.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `)
          .replace(/(- name: Proxy\n[\s\S]*?proxies:\n)( *)- /, (_, head, ind) => `${head}${names.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `);
        await api("PUT", "/v1/profile", { revision: saved.revision, yaml });
        await page.goto(`${base}/#locations`);
        await page.reload();
        await page.locator('main [data-line="Tokyo S01"]').waitFor();
        await sleep(400); // the page first scrolls to the line in use
        await scrollTo(0);
        await until(async () => (await look()).scroll === 0 && !(await look()).stuck, "the row in its place");
        const rest = await look();
        if (rest.top < 8) throw new Error(`at rest ${JSON.stringify(rest)}`);
        await page.screenshot({ path: path.join(shots, `lines-filters-rest-${theme}-${width}.png`) });
        await scrollTo(900);
        await until(async () => (await look()).stuck, "the row at the top");
        const on = await look();
        if (Math.abs(on.top) > 1 || on.height > 52 || !on.wide || !on.own || /, 0\)$/.test(on.bg) || /, 0\)$/.test(on.line)) throw new Error(`scrolled ${JSON.stringify(on)}`);
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));
        await page.screenshot({ path: path.join(shots, `lines-filters-stuck-${theme}-${width}.png`) });
        // Its popover opens over the lines.
        await page.locator("main [data-filters-button]").click();
        const pop = page.getByRole("dialog", { name: "Filters" });
        await pop.waitFor();
        if (!(await pop.evaluate((d) => { const r = d.getBoundingClientRect(); return d.contains(document.elementFromPoint(r.left + r.width / 2, r.bottom - 6)); }))) throw new Error("the lines cover the Filters popover");
        await page.keyboard.press("Escape");
        // The search key works from here, and shows what it finds from the start.
        await page.keyboard.press("/");
        await until(async () => page.evaluate(() => !!document.activeElement?.closest("main [data-filters]") && document.activeElement.hasAttribute("data-search")), "the search field focused");
        await page.keyboard.type("London");
        await until(async () => (await page.locator("main [data-line]").count()) === 12, "twelve lines found");
        const first = page.locator("main [data-line]").first();
        await until(async () => {
          const [l, b] = [await first.boundingBox(), await page.locator("main [data-filters]").boundingBox()];
          return l && l.y >= b.y + b.height - 1 && l.y < b.y + b.height + 120;
        }, "the first match below the row");
        await page.keyboard.press("Escape");
      } finally {
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
      }
    });
    current = "Toasts stand out over the lines";
    await step(page, problems, shots, `Toasts, popovers, menus: edges, shadow and readable text (${theme}, ${width})`, async () => {
      const api = async (method, p, body) => {
        const r = await page.request.fetch(base + p, { method, headers: { Origin: base }, data: body });
        if (!r.ok()) throw new Error(`${method} ${p}: ${r.status()} ${await r.text()}`);
        return r.json();
      };
      const saved = await api("GET", "/v1/profile?secrets=true");
      const was = (await api("GET", "/v1/status")).groups.find((g) => g.name === "Proxy").selected;
      const places = ["Singapore", "Hong Kong", "Seoul", "Frankfurt", "London", "Paris", "Toronto", "Sydney"];
      const names = Array.from({ length: 24 }, (_, i) => `${i < 12 ? "Tokyo" : places[i % 8]} T${String(i + 1).padStart(2, "0")}`);
      const nodes = names.map((n, i) => `{name: ${n}, type: shadowsocks, server: 127.0.0.1, port: ${1200 + i}, method: aes-128-gcm, password: ui-smoke}`);
      const host = "floats.example";
      const go = async (id) => {
        await page.goto(`${base}/#${id}`);
        await page.reload();
        await page.locator("main h1").first().waitFor();
        await sleep(300);
      };
      // A second source, and a fallback group on its backup.
      const twoSources = async (r) => {
        const res = await r.fetch();
        const st = await res.json();
        st.sources = [{ id: "profile", lines: 4 }, { id: "subscription:Smoke", name: "Smoke", lines: 20 }];
        // Not Proxy: the Lines page shows the first group one can choose in.
        const g = st.groups.find((x) => x.name === "AI");
        Object.assign(g, { type: "fallback", selected: g.members[1], now: g.members[1] });
        await r.fulfill({ response: res, json: st });
      };
      const refuse = (r) => r.fulfill({ status: 503, json: { error: "unavailable", message: "smoke: the speed test did not start", suggestion: "turn Linker on, then test again", retryable: true } });
      try {
        const yaml = saved.yaml
          .replace(/^proxies:\n( *)- /m, (_, ind) => `proxies:\n${nodes.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `)
          .replace(/(- name: Proxy\n[\s\S]*?proxies:\n)( *)- /, (_, head, ind) => `${head}${names.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `);
        await api("PUT", "/v1/profile", { revision: saved.revision, yaml });
        await page.goto(`${base}/#locations`);
        await page.reload();
        await page.route("**/v1/test", refuse);
        // A line chosen: a confirmation with Undo. A test refused: an error.
        await page.locator('main [data-line="Tokyo T03"]').click();
        await page.locator("[data-toast=ok]").first().waitFor();
        await page.getByRole("button", { name: "Test speed", exact: true }).click();
        await page.locator("[data-toast=error]").first().waitFor();
        // From the start of the list, with the pointer away from it.
        await page.mouse.move(5, 5);
        await page.evaluate(() => {
          let box = document.querySelector("main [data-line]");
          while (getComputedStyle(box).overflowY !== "auto") box = box.parentElement;
          box.scrollTop = 0;
        });
        await sleep(250);
        await page.screenshot({ path: path.join(shots, `toasts-${theme}-${width}.png`) });
        const bad = await floats(page, "[data-toast]");
        if ((await page.locator("[data-toast]").evaluateAll((els) => Math.min(...els.map((el) => el.getBoundingClientRect().left - el.parentElement.getBoundingClientRect().left)))) < 16)
          bad.push("the stack cuts the shadow off at the side");
        if (bad.length) throw new Error(bad.join("; "));
        const sideways = await overflow(page);
        if (sideways.length) throw new Error(sideways.join("; "));

        // Popovers, menus and hover notes stand out the same way.
        const weak = [];
        const look = async (name, open, sel) => {
          await open();
          await page.locator(sel).first().waitFor();
          await sleep(250);
          await page.screenshot({ path: path.join(shots, `float-${name}-${theme}-${width}.png`) });
          weak.push(...(await floats(page, sel)).map((x) => `${name}: ${x}`));
          await page.keyboard.press("Escape");
        };
        await page.route("**/v1/status*", twoSources);
        await go("locations");
        await page.locator("main [data-line]").first().waitFor();
        await look("lines-from", () => page.locator("main [data-lines-from-button]").click(), "main [role=dialog]");
        await look("filters", () => page.locator("main [data-filters-button]").click(), "main [role=dialog]");
        await go("policies");
        await look("more", () => page.locator('main [data-group="Proxy"] [data-more]').click(), "main [role=dialog]");
        await look("backup-note", () => page.locator("main [role=tooltip]").first().locator("..").hover(), "main [role=tooltip]");
        await page.unroute("**/v1/status*", twoSources);
        await api("POST", "/v1/sites/route", { domain: host, via: "proxy" });
        await go("sites");
        const row = page.locator("main div.px-5").filter({ has: page.locator(`button[aria-label="Remove ${host}"]`) });
        await look("route-menu", async () => {
          await row.locator("button[aria-haspopup=menu]").click();
          await page.locator("[role=menu] [data-duration] button", { hasText: "Temporary" }).click();
        }, "[role=menu]");
        await row.locator("button[aria-haspopup=menu]").click();
        await page.locator("[role=menu] [data-duration] button", { hasText: "Temporary" }).click();
        await page.locator("[role=menu]").getByRole("menuitem", { name: "Direct" }).click();
        await look("temporary", () => row.locator("[data-temp-tag]").click(), "main [role=dialog]");
        await go("stats");
        await look("chart-note", () => page.locator("main [data-chart] [aria-label]").last().hover({ force: true }), "main [data-chart-note]");
        if (width < 1000) {
          await go("requests");
          await look("request", () => page.locator("main button.flex-1.text-start").first().click(), "main aside");
        }
        if (weak.length) throw new Error(weak.join("; "));
      } finally {
        await page.unroute("**/v1/status*", twoSources);
        const temp = (await api("GET", "/v1/temporary")).rules.find((x) => x.subject === `site:${host}`);
        if (temp) await api("POST", "/v1/temporary/remove", { id: temp.id }).catch(() => {});
        await api("POST", "/v1/sites/route", { domain: host, via: "off" }).catch(() => {});
        await page.unroute("**/v1/test", refuse);
        await api("POST", "/v1/groups/select", { group: "Proxy", member: was }).catch(() => {});
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
        const rest = problems.filter((p) => !/v1\/test|status of 503/.test(p));
        problems.length = 0;
        problems.push(...rest);
      }
    });
    current = "Global shortcut settings (desktop API fixture)";
    await step(page, problems, shots, `Global shortcuts: edit, conflict, clear and unsupported (${theme}, ${width})`, async () => {
      // Only the desktop API is simulated. This verifies UI behavior, not OS
      // registration; native delivery is checked separately in Linker Preview.
      let supported = true;
      let view = { supported: true, ready: true, bindings: {}, active: {}, errors: {} };
      await page.route("**/v1/app", (route) => route.fulfill({ json: { app: true, restart: false, hotkeys: supported } }));
      await page.route("**/v1/app/action", (route) => route.fulfill({ status: 204, body: "" }));
      // Settings now also asks about Clash URL registration. Like Preview,
      // this fixture has no system URL-handler registration to change.
      await page.route("**/v1/app/clash-links", (route) => route.fulfill({ json: { supported: false, on: false } }));
      await page.route("**/v1/app/hotkeys", async (route) => {
        if (route.request().method() === "PATCH") {
          const { action, key } = route.request().postDataJSON();
          if (key && Object.entries(view.bindings).some(([other, value]) => other !== action && value === key)) {
            await route.fulfill({ status: 409, json: { error: "conflict", message: "Shortcut already assigned to another action", retryable: false } });
            return;
          }
          delete view.bindings[action];
          delete view.active[action];
          if (view.action_errors) delete view.action_errors[action];
          if (view.warnings) delete view.warnings[action];
          if (key) view.bindings[action] = view.active[action] = key;
        }
        await route.fulfill({ json: view });
      });
      await page.goto(`${base}/#settings`);
      await page.reload();
      const section = page.getByRole("region", { name: "Global shortcuts", exact: true });
      await section.waitFor();
      if (await section.locator("input").count() !== 6) throw new Error("missing shortcut actions");
      for (const value of await section.locator("input").evaluateAll((els) => els.map((el) => el.value))) {
        if (value) throw new Error("shortcut bound by default");
      }
      const window = section.locator('[data-hotkey="window"]');
      await window.locator("input").fill("Ctrl+Alt+L");
      await window.getByRole("button", { name: "Apply", exact: true }).click();
      await window.getByText("Active", { exact: true }).waitFor();
      const rule = section.locator('[data-hotkey="mode_rule"]');
      await rule.locator("input").fill("Ctrl+Alt+L");
      await rule.getByRole("button", { name: "Apply", exact: true }).click();
      await rule.getByRole("alert").waitFor();
      if (!/already assigned/.test(await rule.innerText()) || view.bindings.mode_rule || view.bindings.window !== "Ctrl+Alt+L") throw new Error("conflict changed a saved binding");
      // Incoming native action feedback must not look like registration failure.
      view.bindings.system_proxy = view.active.system_proxy = "Ctrl+Alt+P";
      view.bindings.tun = view.active.tun = "Ctrl+Alt+T";
      view.warnings = { system_proxy: ["The core is not running; start it first."] };
      view.action_errors = { tun: "Helper unavailable" };
      const proxy = section.locator('[data-hotkey="system_proxy"]');
      const tun = section.locator('[data-hotkey="tun"]');
      await proxy.getByRole("status").waitFor();
      await tun.getByRole("alert").waitFor();
      if (await proxy.getByRole("alert").count() || !/Action notice/.test(await proxy.innerText())) throw new Error("warning shown as an error");
      if (!/The shortcut ran, but the action failed/.test(await tun.innerText()) || /Could not register or save/.test(await tun.innerText())) throw new Error("action failure labeled as registration failure");
      if (await tun.locator("input").getAttribute("aria-invalid") === "true") throw new Error("action failure invalidated the bound key");
      await tun.getByText("Active", { exact: true }).waitFor();
      // The deliberately refused PATCH may produce a browser console line.
      await sleep(200);
      problems.length = 0;
      await section.scrollIntoViewIfNeeded();
      const sideways = await overflow(page);
      if (sideways.length) throw new Error(sideways.join("; "));
      await page.screenshot({ path: path.join(shots, `settings-hotkeys-${theme}-${width}.png`) });
      await window.getByRole("button", { name: "Clear Show / hide window shortcut", exact: true }).click();
      await until(async () => !view.bindings.window && await window.locator("input").inputValue() === "", "shortcut cleared");
      await page.reload();
      await section.waitFor();
      if (await window.locator("input").inputValue() !== "") throw new Error("clear did not survive reload");
      supported = false;
      await page.reload();
      await page.waitForLoadState("networkidle");
      if (await section.count()) throw new Error("unsupported platform exposed shortcut settings");
      // Keep the app fixture until this context closes: QuickLinkConfirm
      // continues polling while the desktop page is mounted.
    });
  } finally {
    await ctx.close();
  }
}

// step runs one interaction; a failure records a screenshot and the
// problems the page reported.
// floats says what keeps the floating things matching sel from standing out
// over the page: no visible edge, no deep shadow, or text hard to read on
// what is really behind it.
function floats(page, sel) {
  return page.evaluate((sel) => {
    const rgba = (c) => { const [r, g, b, a = 1] = (c.match(/[\d.]+/g) || [0, 0, 0, 0]).map(Number); return [r, g, b, a]; };
    const over = (top, base) => base.map((v, i) => (i > 2 ? 1 : top[i] * top[3] + v * (1 - top[3])));
    const lum = (c) => { const [r, g, b] = c.slice(0, 3).map((v) => ((v /= 255) <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)); return 0.2126 * r + 0.7152 * g + 0.0722 * b; };
    const out = [];
    for (const el of document.querySelectorAll(sel)) {
      const kind = el.dataset.toast || el.getAttribute("role") || el.tagName.toLowerCase();
      const css = getComputedStyle(el);
      const ring = css.boxShadow.match(/rgba?\([^)]*\) 0px 0px 0px 1px/);
      if (!ring || rgba(ring[0].split(")")[0])[3] < 0.12) out.push(`${kind}: no edge (${css.boxShadow})`);
      if (!/0px 10px 28px/.test(css.boxShadow)) out.push(`${kind}: no deep shadow`);
      const ground = rgba(css.backgroundColor);
      if (ground[3] < 1) out.push(`${kind}: see-through (${css.backgroundColor})`);
      for (const x of el.querySelectorAll("*")) {
        if (x.closest(":disabled, svg") || !x.getClientRects().length || ![...x.childNodes].some((n) => n.nodeType === 3 && n.textContent.trim())) continue;
        const chain = [];
        for (let p = x; p !== el; p = p.parentElement) chain.unshift(rgba(getComputedStyle(p).backgroundColor));
        const back = chain.reduce((base, c) => over(c, base), ground);
        const [lo, hi] = [lum(over(rgba(getComputedStyle(x).color), back)), lum(back)].sort((p, q) => p - q);
        const c = (hi + 0.05) / (lo + 0.05);
        // The state red is one colour for the whole app: 4.09 on white.
        if (c < (x.closest(".text-bad") ? 4 : 4.5)) out.push(`${kind}: "${x.textContent.trim().slice(0, 30)}" contrast ${c.toFixed(2)}`);
      }
    }
    return out;
  }, sel);
}

async function step(page, problems, shots, name, fn) {
  if (ONLY && !name.toLowerCase().includes(ONLY)) return;
  problems.length = 0;
  try {
    await fn();
    await sleep(200);
    if (problems.length) throw new Error(problems.join("; "));
    ok(name);
  } catch (e) {
    bad(name, String(e.message || e).split("\n")[0]);
    await page.screenshot({ path: path.join(shots, `${slug(name)}.png`), fullPage: true }).catch(() => {});
  }
}

// viaLinker sends one plain HTTP request for site through Linker's proxy
// port (listen, host:port). The lines point at a closed port, so the core
// answers 502 and closes the connection; a fresh connection per request
// (agent: false) keeps a later request from reusing that closing socket and
// being reset before it reaches Linker. A request that fails on the client
// side is logged with its host, so a lost request shows in the output.
function viaLinker(listen, site) {
  const host = listen.slice(0, listen.lastIndexOf(":"));
  const port = Number(listen.slice(listen.lastIndexOf(":") + 1));
  return new Promise((done) => {
    const req = http.request({ host, port, method: "GET", path: `http://${site}/`, headers: { host: site }, agent: false }, (res) => {
      res.resume();
      res.on("end", () => done(res.statusCode));
    });
    req.on("error", (e) => {
      console.log(`  request to ${site} through Linker failed: ${e.code || e.message}`);
      done();
    });
    req.setTimeout(3000, () => req.destroy(new Error("no answer in 3s")));
    req.end();
  });
}

async function until(fn, what, ms = 8000) {
  const end = Date.now() + ms;
  let last;
  while (Date.now() < end) {
    last = await fn();
    if (last) return last;
    await sleep(150);
  }
  throw new Error(`timed out waiting for ${what}`);
}

async function interactions(browser, base, api, shots) {
  let current = "interactions";
  const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => current);
  const go = async (id) => {
    current = id;
    await page.evaluate((h) => (location.hash = h), id);
    await page.reload();
    await page.waitForSelector("main h1");
  };
  try {
    await step(page, problems, shots, "Apps: a route without host names still renders", async () => {
      const endpoint = "**/v1/apps";
      const iconEndpoint = "**/v1/apps/icon?*";
      await page.route(iconEndpoint, (route) => route.fulfill({ status: 204 }));
      await page.route(endpoint, (route) => route.fulfill({
        json: {
          apps: [{
            name: "Hostless Route App",
            path: "/fixtures/Hostless Route App",
            match: "Hostless Route App",
            route: "follow",
            last_seen: new Date().toISOString(),
            routes: [{ via: "DIRECT", count: 1, hosts: null }],
          }],
        },
      }));
      try {
        await go("apps");
        await page.getByText("Hostless Route App", { exact: true }).waitFor({ timeout: 8000 });
      } finally {
        await page.unroute(endpoint);
        await page.unroute(iconEndpoint);
      }
    });

    await step(page, problems, shots, "Apps: direct, except the apps I choose (#314)", async () => {
      // Direct mode sets per-app choices aside; the notice offers Rule
      // mode with everything else direct, and then "Home choice" names the
      // Home line itself instead of following everything else.
      const endpoint = "**/v1/apps";
      const iconEndpoint = "**/v1/apps/icon?*";
      const routeEndpoint = "**/v1/apps/route";
      const sent = [];
      await page.route(iconEndpoint, (route) => route.fulfill({ status: 204 }));
      await page.route(endpoint, (route) => route.fulfill({
        json: { apps: [{ name: "Chosen App", path: "/fixtures/Chosen App", match: "Chosen App", route: "follow", last_seen: new Date().toISOString() }] },
      }));
      await page.route(routeEndpoint, (route) => {
        sent.push(route.request().postDataJSON());
        return route.fulfill({ json: { changed: true, applied: true, revision: "x" } });
      });
      try {
        await api("POST", "/v1/mode", { mode: "direct" });
        await go("apps");
        await page.getByRole("button", { name: "Direct, except the apps I choose" }).click();
        await until(async () => (await api("GET", "/v1/status")).mode === "rule", "rule mode");
        const sites = await api("GET", "/v1/sites");
        if (sites.final.route !== "direct") throw new Error(`everything else goes ${sites.final.route}, want direct`);
        const row = page.locator("main .card > div", { hasText: "Chosen App" });
        await until(async () => (await row.getByRole("button", { name: "Direct", exact: true }).getAttribute("class"))?.includes("bg-panel"), "the app shown as direct");
        await page.getByText("Everything else (Sites page) is set to Direct").waitFor({ timeout: 8000 });
        await page.screenshot({ path: path.join(shots, "apps-direct-except-chosen.png") });
        await row.getByRole("button", { name: "Home choice", exact: true }).click();
        await until(() => sent.length > 0, "the route request");
        if (sent[0].via !== "proxy") throw new Error(`Home choice sent ${sent[0].via}, want proxy`);
      } finally {
        await page.unroute(endpoint);
        await page.unroute(iconEndpoint);
        await page.unroute(routeEndpoint);
        await api("POST", "/v1/sites/route", { final: true, via: "proxy" });
        await api("POST", "/v1/mode", { mode: "rule" });
      }
    });

    await step(page, problems, shots, "Apps: Magpie gets a port of its own in one click, and loses it from the same card", async () => {
      // Only that Magpie runs and the AI tools route are made up (a real
      // route would leave its GeoSite list to download behind); the port is
      // a real listener.
      const sites = async (route) => {
        const res = await route.fetch();
        const j = await res.json();
        await route.fulfill({ response: res, json: { ...j, categories: j.categories.map((c) => (c.id === "ai" ? { ...c, route: "group:AI", policy: "AI" } : c)) } });
      };
      await page.route("**/v1/sites", sites);
      const endpoint = "**/v1/apps";
      const free = await new Promise((resolve, reject) => {
        const srv = net.createServer().once("error", reject);
        srv.listen(0, "127.0.0.1", () => {
          const { port } = srv.address();
          srv.close(() => resolve(`127.0.0.1:${port}`));
        });
      });
      await page.route(endpoint, async (route) => {
        const res = await route.fetch();
        const j = await res.json();
        await route.fulfill({ response: res, json: { ...j, magpie: { free_listen: j.magpie?.listener ? undefined : free, ...j.magpie, running: true } } });
      });
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      const shoot = async (name) => {
        for (const v of ["light", "dark"]) {
          await theme(v);
          await sleep(200);
          await page.screenshot({ path: path.join(shots, `${name}-${v}.png`) });
        }
        await theme(was);
      };
      const own = async () => (await api("GET", "/v1/listeners")).listeners.find((l) => l.name === "magpie");
      try {
        await go("apps");
        const card = page.locator("main [data-magpie]");
        await card.waitFor({ timeout: 8000 });
        const via = card.locator("[data-magpie-via]");
        await until(async () => (await via.inputValue()) === "AI", "the AI tools route is chosen");
        await shoot("apps-magpie-offer");
        if (await own()) throw new Error("a port before the click");
        await card.locator("[data-magpie-add]").click();
        const addr = card.locator("[data-magpie-proxy]");
        await addr.waitFor({ timeout: 8000 });
        const l = await own();
        if (l?.listen !== free || l.policy !== "AI" || l.type !== "mixed") throw new Error(`listener ${JSON.stringify(l)}`);
        const text = (await addr.innerText()).trim();
        if (text !== `http://${free}`) throw new Error(`address ${text}`);
        await page.context().grantPermissions(["clipboard-read", "clipboard-write"]);
        await card.locator("[data-magpie-copy]").click();
        await until(async () => (await page.evaluate(() => navigator.clipboard.readText())) === text, "the address on the clipboard");
        await via.selectOption("Tokyo 01");
        await until(async () => (await own())?.policy === "Tokyo 01", "another line for the port");
        await until(async () => (await via.inputValue()) === "Tokyo 01", "the card shows the line");
        await shoot("apps-magpie-port");
        const found = await overflow(page);
        if (found.length) throw new Error(found.join("; "));
        await card.locator("[data-magpie-remove]").click();
        await until(async () => !(await own()), "the port removed");
        await card.locator("[data-magpie-add]").waitFor({ timeout: 8000 });
        // The offer closes and stays closed after a reload.
        await card.locator("[data-magpie-close]").click();
        await card.waitFor({ state: "detached", timeout: 8000 });
        await page.reload();
        await page.locator("main").waitFor();
        await page.waitForTimeout(1500);
        if (await page.locator("main [data-magpie]").count()) throw new Error("the closed Magpie card came back after a reload");
      } finally {
        await page.evaluate(() => localStorage.removeItem("linker.magpie.hidden"));
        await theme(was);
        await page.unroute(endpoint);
        await page.unroute("**/v1/sites", sites);
        if (await own()) await api("POST", "/v1/listeners/remove", { name: "magpie" });
      }
    });

    await step(page, problems, shots, "Apps: block when Linker is off (Windows, made up): lock button, popover, update notice, Home line", async () => {
      // The daemon here cannot block apps (Linux), so the app list and the
      // block's state are stand-ins; the requests the page sends are checked.
      const now = new Date().toISOString();
      let blocked = ["Discord"];
      let stale = [];
      const sent = [];
      const apps = () => ({
        apps: [
          { name: "Discord", path: "C:\\Users\\me\\AppData\\Local\\Discord\\app-1.0.9\\Discord.exe", match: "Discord.exe", route: "follow", last_seen: now, last_host: "discord.com", via: "DIRECT", blocked: blocked.includes("Discord") },
          { name: "Linker", path: "C:\\Users\\me\\AppData\\Local\\Programs\\Linker\\Linker.exe", match: "Linker.exe", route: "follow", last_seen: now, self: true },
          { name: "Telegram", path: "C:\\Program Files\\Telegram Desktop\\Telegram.exe", match: "Telegram.exe", route: "follow", last_seen: now, last_host: "telegram.org", via: "DIRECT", blocked: blocked.includes("Telegram") },
          { name: "WeChat", path: "C:\\Program Files\\Tencent\\WeChat\\WeChat.exe", match: "WeChat.exe", route: "direct", last_seen: now, last_host: "weixin.qq.com", via: "DIRECT" },
        ],
      });
      const block = () => ({
        supported: true,
        apps: blocked.map((n) => ({ name: n, path: "", folder: n === "Discord" ? "C:\\Users\\me\\AppData\\Local\\Discord" : "C:\\Program Files\\Telegram Desktop", programs: n === "Discord" ? 2 : 1 })),
        programs: blocked.length * 2,
        in_sync: stale.length === 0,
        stale,
        needs_admin: true,
        tun_permit: false,
      });
      const change = (code, app) => ({ dry_run: false, applied: true, changed: true, revision: "x", summary: code, summary_code: code, summary_args: app ? { app } : { programs: "2" }, status: block() });
      await page.route("**/v1/apps/icon?*", (route) => route.fulfill({ status: 204 }));
      await page.route("**/v1/apps", (route) => route.fulfill({ json: apps() }));
      await page.route("**/v1/appblock/sync", (route) => {
        sent.push({ sync: true });
        stale = [];
        return route.fulfill({ json: change("app.block_sync") });
      });
      await page.route("**/v1/appblock", (route) => {
        if (route.request().method() === "GET") return route.fulfill({ json: block() });
        const req = route.request().postDataJSON();
        sent.push(req);
        blocked = req.off ? blocked.filter((n) => n !== req.name) : [...blocked, req.name];
        return route.fulfill({ json: change(req.off ? "app.unblock" : "app.block", req.name) });
      });
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      let width = 1100;
      const shoot = async (name) => {
        // Nothing scrolls sideways, also in the narrowest window.
        const wide = await overflow(page);
        if (wide.length) throw new Error(`${name} at ${width} px: ${wide.join("; ")}`);
        for (const v of ["light", "dark"]) {
          await theme(v);
          await sleep(200);
          await page.screenshot({ path: path.join(shots, `${name}-${v}-${width}.png`) });
        }
        await theme(was);
      };
      const lock = (name) => page.locator(`main [data-app-block="${name}"]`);
      const popover = page.locator("main [role=dialog]");
      try {
        for (const [w, l] of [[1100, "en"], [1100, "zh"], [860, "en"], [860, "zh"]]) {
          width = w;
          await page.setViewportSize({ width: w, height: 800 });
          await page.addInitScript((x) => localStorage.setItem("linker.lang", x), l); // the last one added wins
          blocked = ["Discord"];
          stale = [];
          await go("apps");
          await lock("Discord").waitFor({ timeout: 8000 });
          if (await lock("Linker").count()) throw new Error("a lock button for Linker itself");
          if ((await lock("Discord").getAttribute("class"))?.includes("text-fg/30")) throw new Error("Discord's lock does not show it is on");
          // A blocked app's popover.
          await lock("Discord").click();
          await popover.waitFor();
          if ((await popover.getByRole("switch").getAttribute("aria-checked")) !== "true") throw new Error("Discord's switch is off");
          await shoot(`apps-block-on-${l}`);
          await page.keyboard.press("Escape");
          // Direct can't be combined with the block.
          await lock("WeChat").click();
          await popover.waitFor();
          if (!(await popover.getByRole("switch").isDisabled())) throw new Error("the switch of a Direct app is enabled");
          await shoot(`apps-block-direct-${l}`);
          await page.keyboard.press("Escape");
          // Turning it on asks the daemon.
          await lock("Telegram").click();
          await popover.waitFor();
          await popover.getByRole("switch").click();
          await until(() => sent.some((r) => r.name === "Telegram" && !r.off), "the block request");
          await until(async () => (await popover.getByRole("switch").getAttribute("aria-checked")) === "true", "Telegram's switch on");
          await page.keyboard.press("Escape");
          // An update changed Discord's programs: confirm.
          stale = ["Discord"];
          await go("apps");
          const notice = page.locator("main [data-app-block-notice]");
          await notice.waitFor({ timeout: 8000 });
          if (!(await notice.innerText()).includes(l === "en" ? "Discord was updated" : "Discord 已更新")) throw new Error(`the ${l} notice: ${await notice.innerText()}`);
          await shoot(`apps-block-updated-${l}`);
          await notice.getByRole("button").click();
          await until(() => sent.some((r) => r.sync), "the sync request");
          await notice.waitFor({ state: "detached", timeout: 8000 });
          // Home, Linker off: how many apps have no network.
          const status = async (route) => {
            const res = await route.fetch();
            const st = await res.json();
            await route.fulfill({ response: res, json: { ...st, running: false, apps_blocked: 2 } });
          };
          await page.route("**/v1/status*", status);
          try {
            await go("home");
            await page.locator("main [data-apps-blocked]").waitFor({ timeout: 8000 });
            await shoot(`home-apps-blocked-${l}`);
          } finally {
            await page.unroute("**/v1/status*", status);
          }
          sent.length = 0;
        }
      } finally {
        await page.addInitScript(() => localStorage.setItem("linker.lang", "en"));
        await page.setViewportSize({ width: 1100, height: 800 });
        await theme(was);
        await page.unroute("**/v1/apps");
        await page.unroute("**/v1/appblock/sync");
        await page.unroute("**/v1/appblock");
        // The made-up apps' icons stay stood in for until a page without
        // them is shown: the daemon has none (404).
        await go("apps").catch(() => {});
        await page.unroute("**/v1/apps/icon?*");
      }
    });

    await step(page, problems, shots, "route menu: policy groups first, search by line and subscription (#311)", async () => {
      // The fixture's AI group is the person's own; a site already pointing
      // at it reads as the group, the menu lists it before places and
      // lines, and the search matches a subscription's name.
      const body = lines(["Grp Line A", "Grp Line B", "Other Line"], 26000);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const endpoint = "**/v1/apps";
      const iconEndpoint = "**/v1/apps/icon?*";
      const routeEndpoint = "**/v1/apps/route";
      const sent = [];
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Groups", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        const st = await api("GET", "/v1/status");
        if (JSON.stringify(st.route_groups) !== JSON.stringify(["AI"])) throw new Error(`route_groups ${JSON.stringify(st.route_groups)}`);
        const site = (await api("GET", "/v1/sites")).sites.find((x) => x.domain === "example.com");
        if (site?.route !== "group:AI") throw new Error(`example.com reads ${site?.route}`);
        await go("sites");
        const row = page.locator("main div.flex-wrap", { has: page.getByText("example.com", { exact: true }) }).last();
        const button = row.locator("button[aria-haspopup=menu]");
        await until(async () => (await button.innerText()).trim() === "AI", "the site's button names the group");
        await button.click();
        const menu = page.locator("[role=menu]");
        const texts = async () => (await menu.locator("[role=menuitem], div.text-muted").allInnerTexts()).map((x) => x.trim());
        await until(async () => (await texts()).includes("Through a policy group"), "the group section");
        const all = await texts();
        if (all.indexOf("Through a policy group") > all.indexOf("Or always this line")) throw new Error(`order: ${all.join(" | ")}`);
        const search = menu.getByRole("textbox", { name: "Search groups, places, lines, subscriptions" });
        if (!(await search.evaluate((e) => e === document.activeElement))) throw new Error("the search is not focused");
        await search.fill("smoke groups");
        await until(async () => (await menu.locator("[role=menuitem]").count()) === 3, "only the subscription's lines");
        const sub = await menu.locator("[role=menuitem]").first().innerText();
        if (!sub.includes("Smoke Groups")) throw new Error(`no subscription beside the line: ${sub}`);
        await search.fill("grp line b");
        await until(async () => (await menu.locator("[role=menuitem]").count()) === 1, "one line by name");
        await search.fill("zzz");
        await menu.getByText("Nothing matches").waitFor({ timeout: 4000 });
        await search.fill("ai");
        await page.screenshot({ path: path.join(shots, "route-menu-groups.png") });
        await page.keyboard.press("Escape");

        // An app chosen onto the group: the request names the group.
        await page.route(iconEndpoint, (route) => route.fulfill({ status: 204 }));
        await page.route(endpoint, (route) => route.fulfill({
          json: { apps: [{ name: "Group App", path: "/fixtures/Group App", match: "Group App", route: "follow", last_seen: new Date().toISOString() }] },
        }));
        await page.route(routeEndpoint, (route) => {
          sent.push(route.request().postDataJSON());
          return route.fulfill({ json: { changed: true, applied: true, revision: "x" } });
        });
        await go("apps");
        const appRow = page.locator("main .card > div", { hasText: "Group App" });
        await appRow.locator("button[aria-haspopup=menu]").click();
        await page.locator("[role=menu] [role=menuitem]", { hasText: "AI" }).first().click();
        await until(() => sent.length > 0, "the route request");
        if (sent[0].via !== "group:AI") throw new Error(`sent ${sent[0].via}, want group:AI`);
      } finally {
        await page.unroute(endpoint).catch(() => {});
        await page.unroute(iconEndpoint).catch(() => {});
        await page.unroute(routeEndpoint).catch(() => {});
        srv.close();
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Groups")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Groups"] });
      }
    });

    await step(page, problems, shots, "subscription rules and groups (#552)", async () => {
      // A provider serving a whole Clash config: with rules_and_groups its
      // groups show "from <sub>", an edited one "detached" with Re-attach,
      // and its rules are one module entry that cannot be removed there.
      let srv;
      srv = http.createServer((req, res) => {
        if (req.url === "/ads.txt") return res.end("ads.example\n");
        const p = (n, port) => `  - {name: "${n}", type: ss, server: 127.0.0.1, port: ${port}, cipher: aes-128-gcm, password: smoke}`;
        res.end([
          "proxies:", p("Route HK", 26101), p("Route US", 26102),
          "proxy-groups:",
          "  - {name: Streaming, type: select, proxies: [Route US, Route HK]}",
          "  - {name: Games, type: url-test, proxies: [Route HK, Route US]}",
          "  - {name: Relay, type: relay, proxies: [Route HK, Route US]}",
          "rule-providers:",
          `  ads: {type: http, behavior: domain, url: "http://127.0.0.1:${srv.address().port}/ads.txt"}`,
          "rules:",
          "  - RULE-SET,ads,REJECT",
          "  - DOMAIN-SUFFIX,stream.example,Streaming",
          "  - DOMAIN-SUFFIX,games.example,Games",
          "  - MATCH,Streaming",
          "",
        ].join("\n"));
      });
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const name = "Smoke Routing";
      try {
        await api("POST", "/v1/subscriptions/add", { name, url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true, rules_and_groups: true });
        const info = (await api("GET", "/v1/subscriptions")).find((x) => x.name === name);
        if (!info?.rules_and_groups || info.routing_groups !== 3) throw new Error(`subscription ${JSON.stringify(info)}`);

        await go("policies");
        const card = page.locator('[data-group="Streaming"]');
        await card.locator("[data-group-sub]").waitFor();
        if ((await card.locator("[data-group-sub]").innerText()).trim() !== `from ${name}`) throw new Error("no 'from' badge");
        await card.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "sub-routing-policies.png") });

        // Edited: the person's copy, detached; Re-attach goes back.
        await card.getByRole("button", { name: "Edit group Streaming" }).click();
        await page.locator("[data-group-sub-copy]").waitFor();
        if (!(await page.locator("[data-group-name]").evaluate((e) => e.readOnly))) throw new Error("the name of a subscription's group can be changed");
        await page.screenshot({ path: path.join(shots, "sub-routing-group-edit.png") });
        await page.keyboard.press("Escape");
        await api("POST", "/v1/groups/set", { group: { name: "Streaming", type: "select", proxies: ["Route HK"] } });
        await go("policies");
        await card.locator("[data-group-detached]").waitFor();
        await card.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "sub-routing-detached.png") });
        await card.locator("[data-group-reattach]").click();
        await page.getByRole("button", { name: "Re-attach", exact: true }).click();
        await until(async () => (await card.locator("[data-group-detached]").count()) === 0 && (await card.locator("[data-group-sub]").count()) === 1, "re-attached");

        await go("rules");
        const row = page.locator("[data-mod-sub]", { hasText: name });
        await row.waitFor();
        const entry = page.locator("div.border-b", { has: row }).first();
        if (await entry.getByRole("button", { name: /^Remove/ }).count()) throw new Error("a subscription's module can be removed");
        await entry.locator("button[aria-expanded]").click();
        await entry.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "sub-routing-module.png") });

        await go("subscriptions");
        await page.getByRole("button", { name: `Edit ${name}` }).click();
        const rg = page.locator("[data-sub-rg]");
        await rg.waitFor();
        if (!(await rg.innerText()).includes("3 policy groups")) throw new Error(`editor: ${await rg.innerText()}`);
        await rg.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "sub-routing-editor.png") });
        await page.keyboard.press("Escape");
      } finally {
        srv.close();
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === name)) await api("POST", "/v1/subscriptions/remove", { names: [name] });
      }
    });

    await step(page, problems, shots, "sidebar: Advanced opens into labelled groups", async () => {
      await go("home");
      for (const label of ["Routing", "Monitoring", "Configuration"]) {
        if (!(await page.locator(`aside nav[aria-label="${label}"]`).count())) throw new Error(`no ${label} group`);
      }
    });

    await step(page, problems, shots, "short window: the sidebar scrolls, the window does not", async () => {
      await page.setViewportSize({ width: 1100, height: 560 });
      await go("home");
      const last = page.locator("aside nav button").last();
      await last.scrollIntoViewIfNeeded();
      await last.click();
      await page.waitForSelector("main h1");
      await page.mouse.move(600, 300);
      await page.mouse.wheel(0, 2000);
      await sleep(200);
      const found = await windowScroll(page);
      const top = await page.evaluate(() => document.querySelector("aside").getBoundingClientRect().top);
      if (top !== 0) found.push(`sidebar moved to ${top}px`);
      if (found.length) throw new Error(found.join("; "));
      if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "short-window.png") });
      await page.setViewportSize({ width: 1100, height: 800 });
    });

    await step(page, problems, shots, "switch mode on Home (global, direct, rule)", async () => {
      await go("home");
      for (const [label, mode] of [
        ["Global", "global"],
        ["Direct", "direct"],
        ["Rule", "rule"],
      ]) {
        await page.locator("main button", { hasText: new RegExp(`^${label}$`) }).first().click();
        await until(async () => (await api("GET", "/v1/status")).mode === mode, `mode ${mode}`);
      }
    });

    await step(page, problems, shots, "Home: a mode change shows at once, waits with a spinner and takes no other click meanwhile (#88)", async () => {
      // The answer is held, as a reload in enhanced mode takes seconds:
      // quick clicks then queued reloads until the app lost Linker.
      const before = (await api("GET", "/v1/status")).mode;
      const label = { rule: "Rule", global: "Global", direct: "Direct" };
      const [target, other] = before === "global" ? ["rule", "direct"] : ["global", before === "direct" ? "rule" : "direct"];
      let release = () => {};
      const held = new Promise((r) => (release = r));
      const posts = [];
      const hold = async (route) => {
        if (route.request().method() !== "POST") return route.continue();
        posts.push(route.request().postDataJSON().mode);
        await held;
        await route.continue();
      };
      await page.route("**/v1/mode", hold);
      try {
        await go("home");
        const ctl = page.locator("main [data-mode-control]");
        await ctl.waitFor();
        const btn = (m) => ctl.getByRole("button", { name: label[m], exact: true });
        await btn(before).click(); // the mode in effect: nothing to send
        await sleep(300);
        if (posts.length) throw new Error(`the current mode was sent: ${posts}`);
        await btn(target).click();
        await until(async () => (await btn(target).getAttribute("aria-pressed")) === "true", "the choice shown at once");
        await page.locator("main [data-mode-busy]").waitFor();
        if (!(await btn(other).isDisabled())) throw new Error("the control takes clicks while the change runs");
        await btn(other).click({ force: true }).catch(() => {});
        await sleep(200);
        if (posts.join(",") !== target) throw new Error(`sent ${posts.join(",")}, want ${target} only`);
        await page.screenshot({ path: path.join(shots, "home-mode-busy.png") });
        release();
        // After the answer the choice stays pressed: the old mode must not
        // come back while the status catches up (it flashed for one poll).
        const flashed = [];
        for (const t0 = Date.now(); Date.now() - t0 < 2000; ) {
          if ((await btn(before).getAttribute("aria-pressed")) === "true") flashed.push(Date.now() - t0);
          await sleep(25);
        }
        if (flashed.length) throw new Error(`the old mode showed again after the answer (at ${flashed[0]} ms)`);
        await until(async () => (await page.locator("main [data-mode-busy]").count()) === 0, "the spinner gone");
        await until(async () => (await api("GET", "/v1/status")).mode === target, "the mode applied");
        if ((await btn(target).getAttribute("aria-pressed")) !== "true") throw new Error("the new mode is not shown once applied");
        if (await btn(other).isDisabled()) throw new Error("still disabled after the change");
      } finally {
        release();
        await page.unroute("**/v1/mode", hold);
        await api("POST", "/v1/mode", { mode: before }).catch(() => {});
      }
    });
    await step(page, problems, shots, "Home: the main group on the smart Auto says Automatic and the line in use", async () => {
      // The automatic group Linker makes is a smart group, which sing-box
      // does not see as a group: Home must still say "Automatic" and name
      // the line it uses, never the group as if it were a place.
      const saved = await api("GET", "/v1/profile?secrets=true");
      try {
        const members = (await api("GET", "/v1/status")).groups.find((g) => g.name === "Proxy").members;
        await api("POST", "/v1/groups/set", { group: { name: "Auto", type: "smart", include_all: true } });
        await api("POST", "/v1/groups/set", { group: { name: "Proxy", type: "select", proxies: ["Auto", ...members] } });
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Auto" });
        // The fixture's lines point at a closed port, so no health check
        // passes and Auto may have no line yet: then Proxy reports none
        // (never "Auto" as if it were a line), and Home says Automatic
        // without a place. Once Auto has a line, Home names its place.
        const proxy = async () => (await api("GET", "/v1/status")).groups.find((x) => x.name === "Proxy");
        await until(async () => (await proxy())?.selected === "Auto", "Proxy on Auto");
        await go("home");
        const main = page.locator("main");
        await until(async () => (await main.innerText()).includes("Automatic (fastest)"), "Home says Automatic");
        const now = (await proxy()).now;
        if (now === "Auto") throw new Error("Proxy reports the group Auto as its line");
        const text = await main.innerText();
        if (text.includes("Auto (picked automatically)")) throw new Error(`Home shows the group as a place: ${text.slice(0, 300)}`);
        if (now && !text.includes("(picked automatically)")) throw new Error(`Home names no line though Auto is on ${now}: ${text.slice(0, 300)}`);
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "home-smart-auto.png") });
      } finally {
        // Back on a line the saved profile has, then the saved profile:
        // no saved choice is left naming a member that is gone.
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" }).catch(() => {});
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
      }
    });

    await step(page, problems, shots, "Home: the exit IP hides for screenshots and stays hidden after a reload", async () => {
      // The fixture's lines reach nothing, so no exit location is ever
      // found: stand in one for the line in use (a documentation address).
      const ip = "203.0.113.7";
      const st = await api("GET", "/v1/status");
      const proxy = st.groups.find((g) => g.name === "Proxy");
      const line = proxy.now || proxy.selected;
      const regions = async (route) => route.fulfill({ json: { [line]: { country: "JP", city: "Tokyo", ip, checked_at: new Date().toISOString() } } });
      await page.route("**/v1/regions", regions);
      try {
        await page.evaluate(() => localStorage.removeItem("linker.hideExitIP"));
        await go("home");
        const value = page.locator("main [data-exit-ip-value]");
        await until(async () => (await value.innerText().catch(() => "")) === ip, "the exit IP on Home");
        await page.screenshot({ path: path.join(shots, "home-exit-ip-shown.png") });
        await page.locator("main [data-exit-ip-toggle]").click();
        const masked = await value.innerText();
        if (masked.includes("203") || !masked.includes("•")) throw new Error(`hidden exit IP still shows: ${masked}`);
        if (!(await page.locator("main").innerText()).includes("Exit IP")) throw new Error("no Exit IP label");
        await page.screenshot({ path: path.join(shots, "home-exit-ip-hidden.png") });
        await go("home");
        await until(async () => (await value.innerText().catch(() => "")).includes("•"), "the exit IP still hidden after a reload");
        if ((await page.locator("main").innerText()).includes(ip)) throw new Error("the exit IP shows somewhere else on Home");
        await page.locator("main [data-exit-ip-toggle]").click();
        await until(async () => (await value.innerText()) === ip, "the exit IP shown again");
      } finally {
        await page.unroute("**/v1/regions", regions);
        await page.evaluate(() => localStorage.removeItem("linker.hideExitIP")).catch(() => {});
      }
    });

    await step(page, problems, shots, "Home: a long name in the Line card and in Fastest lines loses its middle, not its end", async () => {
      // The fixture's lines reach nothing: made-up lines with delays, whose
      // names share a long start and differ only at the end.
      const names = [1, 2, 3, 4, 5].map((i) => `Japan Tokyo Premium IEPL Dedicated Line Netflix Disney ChatGPT Unlock Low Latency 0${i} x${i}.0`);
      const all = [...names, "Singapore 01"];
      const st = await api("GET", "/v1/status");
      const main = { name: "Proxy", type: "select", members: all, selected: all[0], now: all[0] };
      const status = async (route) => route.fulfill({ json: { ...st, nicknames: {}, groups: [main, ...st.groups.filter((g) => g.name !== "Proxy")] } });
      const at = new Date().toISOString();
      const delays = async (route) => route.fulfill({ json: { delays: Object.fromEntries(all.map((n, i) => [n, { ms: 46 + 13 * i, at }])) } });
      const size = page.viewportSize();
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      await page.route("**/v1/status", status);
      await page.route("**/v1/delays?*", delays);
      try {
        await go("home");
        const card = page.locator("main section", { hasText: "Fastest" }).last();
        await until(async () => (await card.innerText()).includes("46 ms"), "the made-up delays on Home");
        // Tall enough for every row, then narrower: the cut follows.
        for (const width of [1100, 860]) {
          await page.setViewportSize({ width, height: 1000 });
          for (const theme of THEMES) {
            await page.evaluate((v) => document.documentElement.setAttribute("data-theme", v), theme);
            await sleep(200);
            await page.screenshot({ path: path.join(shots, `home-long-names-${theme}-${width}.png`) });
          }
          const inUse = await page.locator("[data-line-card] [data-cut]").evaluate((el) => {
            const seen = el.querySelector("[aria-hidden]");
            return { text: seen.textContent, title: el.title, lines: new Set(Array.from(seen.getClientRects(), (r) => Math.round(r.top))).size, over: seen.getBoundingClientRect().width - el.getBoundingClientRect().width };
          });
          if (inUse.lines !== 2 || inUse.over > 0.5 || !inUse.text.startsWith("Japan Tokyo") || !inUse.text.includes("…") || !inUse.text.endsWith("01 x1.0") || inUse.title !== all[0]) throw new Error(`the Line card at ${width}: ${JSON.stringify(inUse)}`);
          const rows = await card.locator("[data-cut]").evaluateAll((els) =>
            els.map((el) => {
              const seen = el.querySelector("[aria-hidden]");
              return { text: seen.textContent, title: el.title, over: seen.getBoundingClientRect().width - el.getBoundingClientRect().width };
            }),
          );
          if (rows.length < 3) throw new Error(`${rows.length} rows at ${width}`);
          for (const [i, r] of rows.entries()) {
            const name = all[i];
            const cut = i < names.length || r.text !== name;
            if (i >= names.length && width === 1100 && cut) throw new Error(`"${name}" is cut though it has room: "${r.text}"`);
            if (r.over > 0.5) throw new Error(`"${r.text}" is ${r.over}px too wide at ${width}`);
            if (cut && (!r.text.startsWith(name.slice(0, 3)) || !r.text.includes("…") || !r.text.endsWith(name.slice(-3)))) throw new Error(`"${name}" shows as "${r.text}" at ${width}`);
            if (r.title !== (cut ? name : "")) throw new Error(`the tooltip of "${name}" is "${r.title}"`);
          }
        }
      } finally {
        await page.unroute("**/v1/status", status);
        await page.unroute("**/v1/delays?*", delays);
        await page.evaluate((v) => (v ? document.documentElement.setAttribute("data-theme", v) : document.documentElement.removeAttribute("data-theme")), was);
        await page.setViewportSize(size);
      }
    });

    await step(page, problems, shots, "Home: on, but neither the system proxy nor enhanced mode takes traffic: a notice turns the system proxy on", async () => {
      // This Linux has no system proxy Linker can set, so the status is
      // stubbed as on a Mac or Windows PC whose system proxy was turned
      // taken over by another program: capture "none", `other`. Every switch
      // then shows it off. Turning it on is stubbed too.
      let fixed = false;
      const stubStatus = async (route) => {
        const res = await route.fetch();
        const st = await res.json();
        st.running = true;
        st.system_proxy = fixed ? { enabled: true, server: st.listen } : { enabled: true, server: "127.0.0.1:10808", other: true };
        st.capture = fixed ? "system_proxy" : "none";
        await route.fulfill({ response: res, json: st });
      };
      let refused = false;
      const adminRefusal = { error: "unavailable", message: "macOS lets only an administrator change the system proxy: networksetup", retryable: false, reason_code: "sysproxy.admin" };
      const stubFix = (route) => {
        if (!refused) {
          // First as on a Mac where only an administrator may change it.
          refused = true;
          return route.fulfill({ status: 503, json: adminRefusal });
        }
        fixed = true;
        return route.fulfill({ json: { applied: true, changed: true, summary_code: "sysproxy.on", summary: "system proxy on" } });
      };
      await page.route("**/v1/status", stubStatus);
      await page.route("**/v1/system-proxy", stubFix);
      try {
        await go("home");
        const notice = page.locator("main [data-capture-notice]");
        await notice.waitFor({ timeout: 8000 });
        const text = await notice.innerText();
        if (!text.includes("Traffic isn't going through Linker")) throw new Error(`notice: ${text}`);
        const chip = await page.locator('main [data-status-chip="sysproxy"]').innerText();
        if (!/Off\s*$/.test(chip)) throw new Error(`another program's proxy shows as: ${chip}`);
        await go("overview");
        const sw = page.locator('main [data-anchor="sysproxy"] [role="switch"]');
        await sw.waitFor({ timeout: 8000 });
        if ((await sw.getAttribute("aria-checked")) !== "false") throw new Error("another program's proxy shows the switch on");
        await go("home");
        await notice.waitFor({ timeout: 8000 });
        // For review by eye: the notice, light and dark, both widths.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `capture notice ${theme} ${width}`);
            try {
              await shot.page.route("**/v1/status", stubStatus);
              await shot.page.reload();
              await shot.page.locator("main [data-capture-notice]").waitFor({ timeout: 8000 });
              await sleep(300);
              await shot.page.screenshot({ path: path.join(shots, `home-capture-notice-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
        await notice.locator("[data-capture-fix]").click();
        await page.getByText("macOS lets only an administrator change the system proxy").first().waitFor({ timeout: 8000 });
        await page.getByText("Turn on enhanced mode: it needs no system proxy").waitFor({ timeout: 8000 });
        // That refused request is the point: the browser logs it.
        const rest = problems.filter((p) => !/status of 503|HTTP 503: POST \/v1\/system-proxy/.test(p));
        problems.length = 0;
        problems.push(...rest);
        if (!(await notice.isVisible())) throw new Error("the notice went although the system proxy is off");
        // For review by eye: the toast, light and dark.
        for (const theme of THEMES) {
          const shot = await newPage(browser, base, theme, 1280, () => `sysproxy admin toast ${theme}`);
          try {
            await shot.page.route("**/v1/status", stubStatus);
            await shot.page.route("**/v1/system-proxy", (route) => route.fulfill({ status: 503, json: adminRefusal }));
            await shot.page.reload();
            await shot.page.locator("main [data-capture-notice] [data-capture-fix]").click();
            await shot.page.getByText("Turn on enhanced mode: it needs no system proxy").waitFor({ timeout: 8000 });
            await sleep(300);
            await shot.page.screenshot({ path: path.join(shots, `home-sysproxy-admin-${theme}.png`) });
          } finally {
            await shot.ctx.close();
          }
        }
        await notice.locator("[data-capture-fix]").click();
        await page.getByText("System proxy on: traffic now goes through Linker").waitFor({ timeout: 8000 });
        await until(async () => (await page.locator("main [data-capture-notice]").count()) === 0, "the notice goes once the system proxy is on");
      } finally {
        await page.unroute("**/v1/status", stubStatus);
        await page.unroute("**/v1/system-proxy", stubFix);
      }
      // The real daemon here: no system proxy to turn on, so no notice.
      await page.reload();
      await page.waitForSelector("main h1");
      await sleep(500);
      if (await page.locator("main [data-capture-notice]").count()) throw new Error("notice shown where there is no system proxy");
    });

    await step(page, problems, shots, "Diagnostics: a start whose system proxy macOS refused says why in a toast", async () => {
      // As on a Mac where only an administrator may change the system
      // proxy: the core starts, the change carries system_proxy_reason.
      // Status and start are stubbed; the real core keeps running.
      const stubStatus = async (route) => {
        const res = await route.fetch();
        const st = await res.json();
        st.running = false;
        await route.fulfill({ response: res, json: st });
      };
      let asked = null;
      const stubStart = (route) => {
        asked = route.request().postDataJSON();
        return route.fulfill({
          json: { applied: true, summary: "core started on 127.0.0.1:7890", warnings: ["system proxy: macOS lets only an administrator change the system proxy: networksetup"], system_proxy_reason: "sysproxy.admin" },
        });
      };
      await page.route("**/v1/status", stubStatus);
      await page.route("**/v1/core/start", stubStart);
      try {
        await go("overview");
        await page.locator('main button[aria-label="Start"]').click();
        await page.getByText("Turn on enhanced mode: it needs no system proxy").waitFor({ timeout: 8000 });
        if (!asked || !asked.system_proxy) throw new Error(`start asked ${JSON.stringify(asked)}`);
        const body = await page.locator("body").innerText();
        if (!body.includes("macOS lets only an administrator change the system proxy")) throw new Error("no reason in the toast");
        // The English warning is not shown as a second toast.
        if (body.includes("system proxy: macOS")) throw new Error("the raw warning shows too");
      } finally {
        await page.unroute("**/v1/status", stubStatus);
        await page.unroute("**/v1/core/start", stubStart);
      }
      await page.reload();
      await page.waitForSelector("main h1");
    });

    await step(page, problems, shots, "Home: the network check says when the network's DNS server stopped answering and public servers took over", async () => {
      // As in enhanced mode on a network whose router DNS is down (#290):
      // the status is stubbed; this run is not in enhanced mode.
      const stub = async (route) => {
        const res = await route.fetch();
        const st = await res.json();
        st.running = true;
        st.direct_dns = { failing: true, since: new Date(Date.now() - 120000).toISOString(), fallbacks: ["223.5.5.5", "1.1.1.1"], fallback_answers: 12 };
        await route.fulfill({ response: res, json: st });
      };
      await page.route("**/v1/status", stub);
      try {
        await go("home");
        const row = page.locator("main [data-dns-down]");
        await row.waitFor({ timeout: 8000 });
        const text = (await row.textContent()) || "";
        if (!text.includes("Network's DNS server") || !text.includes("223.5.5.5, 1.1.1.1")) throw new Error(`DNS row: ${text}`);
        for (const theme of THEMES) {
          const shot = await newPage(browser, base, theme, 1100, () => `dns down ${theme}`);
          try {
            await shot.page.route("**/v1/status", stub);
            await shot.page.reload();
            await shot.page.locator("main [data-dns-down]").waitFor({ timeout: 8000 });
            await sleep(300);
            await shot.page.screenshot({ path: path.join(shots, `home-dns-down-${theme}.png`) });
          } finally {
            await shot.ctx.close();
          }
        }
      } finally {
        await page.unroute("**/v1/status", stub);
      }
      await page.reload();
      await page.waitForSelector("main h1");
      await sleep(500);
      if (await page.locator("main [data-dns-down]").count()) throw new Error("DNS warning without a failing DNS server");
    });

    await step(page, problems, shots, "Home: a status chip opens Settings at its row and flashes it", async () => {
      for (const key of ["ipv6", "lan", "dns"]) {
        await go("home");
        const chip = page.locator(`main [data-status-chip="${key}"]`);
        await chip.waitFor();
        await chip.click();
        await until(async () => (await page.evaluate(() => location.hash)) === "#settings", `Settings from the ${key} chip`);
        const row = page.locator(`main [data-anchor="${key}"]`);
        await until(async () => (await row.getAttribute("class").catch(() => ""))?.includes("anchor-flash"), `the ${key} row flashing`);
        // IPv6 lives in the folded Advanced section: it must be opened.
        await until(async () => row.isVisible(), `the ${key} row visible`);
        await until(async () => row.evaluate((el) => {
          const r = el.getBoundingClientRect();
          return r.top >= 0 && r.bottom <= window.innerHeight;
        }), `the ${key} row scrolled into view`);
        if (key === "ipv6" && ALL_SHOTS) await page.screenshot({ path: path.join(shots, "settings-anchor-ipv6.png") });
      }
      // The chip says what the setting is: turning IPv6 off shows on Home.
      const before = await api("GET", "/v1/settings");
      try {
        await api("PATCH", "/v1/settings", { ipv6: false });
        await go("home");
        await until(async () => (await page.locator('main [data-status-chip="ipv6"]').innerText()).includes("Off"), "IPv6 Off on Home");
      } finally {
        await api("PATCH", "/v1/settings", { ipv6: before.ipv6 !== false });
      }
    });

    await step(page, problems, shots, "Data usage: ranges, dimensions, one Other item, an item's curve", async () => {
      await go("stats");
      const items = page.locator("main [data-item]");
      const title = page.locator("main [data-chart-title]");
      await items.first().waitFor();
      const names = await items.evaluateAll((els) => els.map((e) => e.getAttribute("data-item")));
      // 15 apps: the top 10, then one "Other", last.
      if (names.length !== 11 || names[0] !== "Safari" || names[10] !== "Other") throw new Error(`apps ranking: ${names.join(", ")}`);
      if ((await items.last().locator("span").first().innerText()) !== "Other") throw new Error("Other is not labelled Other");
      await items.nth(1).click();
      await until(async () => (await title.innerText()) === "Telegram", "Telegram in the chart");
      if ((await items.nth(1).getAttribute("aria-pressed")) !== "true") throw new Error("picked item not pressed");
      await page.locator("main button", { hasText: /^Show all$/ }).click();
      await until(async () => (await title.innerText()) === "All traffic", "back to all traffic");
      await page.locator("main button", { hasText: /^Today$/ }).first().click();
      // The hours the daemon gives for its own local day, as the page uses them.
      const todayBuckets = (await api("GET", "/v1/stats/series?range=today")).buckets;
      if (todayBuckets.length !== 24 || !todayBuckets.every((b, i) => b.endsWith(`T${String(i).padStart(2, "0")}`))) throw new Error(`today's buckets: ${todayBuckets.join(", ")}`);
      await until(async () => (await page.locator("main [data-chart] [aria-label]").count()) === 24, "24 hourly bars");
      await page.locator("main button", { hasText: /^By line$/ }).click();
      await until(async () => (await items.first().getAttribute("data-item")) === "Tokyo 01", "lines ranked");
      await page.locator("main button", { hasText: /^By device$/ }).click();
      await until(async () => (await items.first().getAttribute("data-item")) === "192.0.2.20", "devices ranked");
      await page.locator("main button", { hasText: /^30 days$/ }).click();
      await until(async () => (await page.locator("main [data-chart] [aria-label]").count()) === 30, "30 daily bars");
      for (const width of [860, 1100]) {
        await page.setViewportSize({ width, height: 800 });
        await sleep(150);
        const found = await overflow(page);
        if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
      }
    });

    await step(page, problems, shots, "Requests: details say when an app's own choice goes before the site's", async () => {
      const at = new Date(Date.now() - 60000).toISOString();
      const one = (id, more) => ({ id, network: "tcp", host: `${id}.example`, app: "Slack", process: "/Applications/Slack.app/Contents/MacOS/Slack", rule: "PROCESS-NAME,Slack", chain: ["Proxy", "Tokyo 01"], upload: 1000, download: 1000, start: at, end: at, via: "proxy", ...more });
      // By the app's rule; by the site's; by a module's rule about the app.
      const requests = [one("app"), one("site", { rule: "DOMAIN-SUFFIX,site.example" }), one("module", { layer: "module:Work" })];
      const stub = (route) => route.fulfill({ json: { total: requests.length, requests } });
      await page.route("**/v1/requests?*", stub);
      try {
        await page.evaluate(() => {
          for (const k of ["linker.req.q", "linker.req.state", "linker.req.app", "linker.req.line", "linker.req.rule", "linker.req.view"]) localStorage.removeItem(k);
        });
        await go("requests");
        for (const [id, want] of [["app", 1], ["site", 0], ["module", 0]]) {
          await page.locator(`main [data-request=${id}] button`).first().click();
          const panel = page.locator("main aside", { hasText: `${id}.example` });
          await panel.locator("[data-route-site]").waitFor({ timeout: 8000 });
          const note = panel.locator("[data-app-first]");
          if ((await note.count()) !== want) throw new Error(`${id}: ${await note.count()} notes, want ${want}`);
          if (want && !(await note.innerText()).includes("Slack has a choice of its own")) throw new Error(`note: ${await note.innerText()}`);
          if (want) await page.screenshot({ path: path.join(shots, "requests-app-first.png") });
        }
      } finally {
        await page.unroute("**/v1/requests?*", stub);
      }
    });

    await step(page, problems, shots, "Requests: By app sums open connections and live speed per app, sorts by speed or total, and a click shows that app's connections with their speed", async () => {
      // Live speeds need traffic that lasts; this run has none, so the
      // history is a fixture: Chrome downloading fast on two connections,
      // Telegram slowly on one, curl done (most bytes, no speed).
      const now = Date.now();
      const iso = (ms) => new Date(now - ms).toISOString();
      const fixture = {
        total: 5,
        requests: [
          { id: "c1", network: "tcp", host: "video.example", app: "Google Chrome", process: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", rule: "MATCH", chain: ["Proxy", "Tokyo 01"], upload: 52000, download: 31000000, start: iso(40000), active: true, via: "proxy", up_bps: 6200, down_bps: 2400000 },
          { id: "c2", network: "tcp", host: "api.example", app: "Google Chrome", process: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", rule: "MATCH", chain: ["Proxy", "Tokyo 01"], upload: 9000, download: 120000, start: iso(30000), active: true, via: "proxy", up_bps: 800, down_bps: 15000 },
          { id: "t1", network: "tcp", host: "149.154.167.51", app: "Telegram", process: "/Applications/Telegram.app/Contents/MacOS/Telegram", rule: "IP-CIDR,149.154.160.0/20", chain: ["Proxy", "Tokyo 01"], upload: 4000, download: 90000, start: iso(90000), active: true, via: "proxy", up_bps: 300, down_bps: 2100 },
          { id: "u1", network: "tcp", host: "mirror.example", app: "curl", process: "/usr/bin/curl", rule: "DOMAIN-SUFFIX,example", chain: ["DIRECT"], upload: 1000, download: 480000000, start: iso(600000), end: iso(300000), via: "direct" },
          { id: "u2", network: "tcp", host: "mirror.example", app: "curl", process: "/usr/bin/curl", rule: "DOMAIN-SUFFIX,example", chain: ["DIRECT"], upload: 1000, download: 1000, start: iso(700000), end: iso(690000), via: "direct" },
        ],
      };
      const stub = (route) => route.fulfill({ json: fixture });
      await page.route("**/v1/requests?*", stub);
      try {
        await page.evaluate(() => {
          for (const k of ["linker.req.q", "linker.req.state", "linker.req.app", "linker.req.line", "linker.req.rule", "linker.req.appSort"]) localStorage.removeItem(k);
          localStorage.setItem("linker.req.view", "apps");
        });
        await go("requests");
        const list = page.locator("main [data-testid=req-apps]");
        await list.waitFor({ timeout: 8000 });
        const order = async () => list.locator("[data-req-app]").evaluateAll((els) => els.map((e) => e.getAttribute("data-req-app")));
        let got = await order();
        if (got.join(",") !== "Google Chrome,Telegram,curl") throw new Error(`by speed: ${got}`);
        const chrome = list.locator('[data-req-app="Google Chrome"]');
        const chromeText = await chrome.innerText();
        if (!chromeText.includes("2 open · 2 requests") || !chromeText.includes("/s")) throw new Error(`Chrome row: ${chromeText}`);
        const curlSpeed = await list.locator('[data-req-app="curl"] [data-testid=req-app-speed]').innerText();
        if (curlSpeed.trim() !== "—") throw new Error(`curl (closed) shows a speed: ${curlSpeed}`);
        // For review by eye: By app, light and dark, both widths.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `requests by app ${theme} ${width}`);
            try {
              await shot.page.route("**/v1/requests?*", stub);
              await shot.page.evaluate(() => localStorage.setItem("linker.req.view", "apps"));
              await shot.page.goto(`${base}/#requests`);
              await shot.page.reload();
              await shot.page.locator("main [data-testid=req-apps] [data-req-app]").first().waitFor({ timeout: 10000 });
              await sleep(300);
              await shot.page.screenshot({ path: path.join(shots, `requests-by-app-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
        await page.getByRole("button", { name: "Total", exact: true }).click();
        await until(async () => (await order())[0] === "curl", "curl first by total");
        await page.getByRole("button", { name: "Speed", exact: true }).click();
        await until(async () => (await order())[0] === "Google Chrome", "Chrome first by speed again");
        // A click shows the app's connections, filtered, each with its speed.
        await chrome.click();
        await page.locator("main [data-request=c1]").waitFor({ timeout: 8000 });
        if (await page.locator("main [data-request=t1]").count()) throw new Error("the list is not filtered to Chrome");
        // textContent, not innerText: rows are in content-visibility:auto
        // blocks, and innerText of a block not yet painted is "".
        const speedEl = page.locator("main [data-request=c1] [data-testid=req-speed]");
        await speedEl.waitFor({ timeout: 8000 });
        const sp = (await speedEl.textContent()) || "";
        if (!sp.includes("↓2.3 MB/s")) throw new Error(`connection speed: ${sp}`);
        if (await page.locator("main [data-request=u1] [data-testid=req-speed]").count()) throw new Error("a closed connection shows a speed");
        // Without the app filter again the page is back at By app (#551):
        // by the filter's tag, also after a reload, and by Clear.
        const isView = (name) => page.locator("main").getByRole("button", { name, exact: true }).and(page.locator("[aria-pressed=true]")).count();
        const tag = page.locator("main button[aria-label='Remove filter Google Chrome']");
        await go("requests");
        await tag.click();
        await until(async () => (await chrome.count()) > 0 && (await isView("By app")) > 0, "back at By app after removing the filter");
        await chrome.click();
        await page.locator("main [data-shown] button").click();
        await until(async () => (await chrome.count()) > 0 && (await isView("By app")) > 0, "back at By app after Clear");
        // Connections chosen by hand stays when the filter goes.
        await chrome.click();
        await page.getByRole("button", { name: "By app", exact: true }).click();
        await page.getByRole("button", { name: "Connections", exact: true }).click();
        await tag.click();
        await page.locator("main [data-request=t1]").waitFor({ timeout: 8000 });
        if (!(await isView("Connections"))) throw new Error("left Connections, chosen by hand, when the filter was removed");
      } finally {
        await page.unroute("**/v1/requests?*", stub);
        await page.evaluate(() => {
          for (const k of ["linker.req.app", "linker.req.view", "linker.req.fromApps", "linker.req.appSort"]) localStorage.removeItem(k);
        });
      }
    });

    await step(page, problems, shots, "Requests: search (every word, -word), folded filters with removable tags, remembered; repeats grouped ×N; pause; Route… opens the site choice", async () => {
      // Requests through Linker's own port; the lines point at a closed
      // port, so nothing leaves the machine, but each request is listed.
      const listen = (await api("GET", "/v1/status")).listen;
      const via = (site) => viaLinker(listen, site);
      const sites = ["a.example.com", "b.example.com", "c.example.com", "one.test", "two.test", "three.test"];
      for (const site of sites) await via(site);
      let missing = sites;
      try {
        await until(async () => {
          const listed = new Set((await api("GET", "/v1/requests?limit=100")).requests.map((r) => r.host));
          missing = sites.filter((s) => !listed.has(s));
          return missing.length === 0;
        }, "requests listed");
      } catch (e) {
        throw new Error(`${e.message}: not listed ${missing.join(", ")}`);
      }
      // The lines' port is closed: each request failed, and says so with a
      // reason code and the line, never an address.
      await until(
        async () => (await api("GET", "/v1/requests?state=failed&limit=100")).requests.filter((r) => /example\.com|\.test$/.test(r.host) && r.error_code === "conn.refused").length >= 6,
        "failures recorded",
      );
      for (const r of (await api("GET", "/v1/requests?state=failed&limit=100")).requests) {
        if (/127\.0\.0\.1|:\d+|ui-smoke/.test(r.error)) throw new Error(`the failure shows an address or secret: ${r.error}`);
      }
      await go("requests");
      const shown = page.locator("main [data-shown]");
      const filters = page.locator("main [data-filters-button]");
      // One row: state chips, a search icon, Filters; no counts until filtered.
      if ((await filters.getAttribute("aria-expanded")) !== "false") throw new Error("the filters popover is open at first");
      if ((await page.locator("main [data-search]").count()) || (await shown.count())) throw new Error("search field or summary shown before filtering");
      const failedChip = page.locator('main [role=group][aria-label="State"] button', { hasText: "Failed" });
      if (Number(await failedChip.locator("span").last().innerText()) < 6) throw new Error(`Failed count: ${await failedChip.innerText()}`);
      await failedChip.click();
      await page.locator("main [data-request]").first().locator("button").first().click();
      const why = page.locator('main [data-error-code="conn.refused"]');
      await why.waitFor();
      const whyText = await why.innerText();
      if (!/(Tokyo 01|US West) · Connection refused/.test(whyText) || /127\.0\.0\.1/.test(whyText)) throw new Error(`failure details: ${whyText}`);
      await page.keyboard.press("Escape");
      await failedChip.click();
      // The popover by keyboard: Enter opens it with focus inside, Esc
      // closes it and gives focus back to the button.
      await filters.focus();
      await page.keyboard.press("Enter");
      await until(async () => (await filters.getAttribute("aria-expanded")) === "true", "popover opened by Enter");
      await until(async () => page.evaluate(() => !!document.activeElement?.closest("main [role=dialog]")), "focus moved into the popover");
      const rule = page.locator('main [role=dialog] [role=group][aria-label="Rule"] button', { hasText: "example.com" });
      await rule.first().click();
      await until(async () => (await filters.innerText()).trim() === "Filters · 1", "filter count on the button");
      await until(async () => /^3 of /.test(await shown.innerText()), "three example.com requests");
      await page.keyboard.press("Escape");
      await until(async () => (await filters.getAttribute("aria-expanded")) === "false", "Esc closes the popover");
      if (!(await page.evaluate(() => document.activeElement?.hasAttribute("data-filters-button")))) throw new Error("focus not back on Filters after Esc");
      // Remembered, and removable from its tag.
      await go("requests");
      await until(async () => /^3 of /.test(await shown.innerText()), "filter remembered after reload");
      await page.locator("main button[aria-label^='Remove filter']").click();
      await until(async () => (await shown.count()) === 0, "tag removes the filter; no summary without filters");
      // Search: "/" opens it, Esc clears and folds it back.
      await page.locator("main h1").click();
      await page.keyboard.press("/");
      await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search")), "/ opens the search");
      await page.keyboard.type("two.test");
      await until(async () => /^1 of /.test(await shown.innerText()), "search");
      // Route… opens the details at "From now on, send … via", focused.
      const row = page.locator("main [data-request]").first();
      await row.hover();
      await row.locator("button", { hasText: "Route…" }).click();
      await until(async () => page.evaluate(() => !!document.activeElement?.closest("[data-route-site]")), "the site choice focused");
      await page.keyboard.press("Escape");
      await page.locator("main [data-search]").focus();
      await page.keyboard.press("Escape");
      await until(async () => (await page.locator("main [data-search]").count()) === 0 && (await shown.count()) === 0, "Esc clears and folds the search");
      await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search-toggle")), "focus back on the search icon");
      // Every word must match; -word excludes.
      await page.keyboard.press("Enter");
      await page.locator("main [data-search]").fill("example.com -a.example");
      await until(async () => /^2 of /.test(await shown.innerText()), "a search that excludes a.example");
      await page.keyboard.press("Escape");
      await until(async () => (await shown.count()) === 0, "search cleared");
      // Repeats next to each other fold into one row with ×N (on by
      // default), and the API does the same with collapse=true.
      for (let i = 0; i < 3; i++) await via("again.test");
      await until(
        async () => (await api("GET", "/v1/requests?q=again.test&collapse=true&limit=10")).requests.some((r) => r.count === 3),
        "the API folds the three requests",
      );
      const again = page.locator("main [data-request]", { hasText: "again.test" });
      await until(async () => (await again.count()) === 1 && (await again.locator("[data-testid=req-count]").innerText()) === "×3", "one row with ×3");
      await page.locator("main [data-testid=req-fold]").click();
      await until(async () => (await again.count()) === 3, "three rows with repeats not grouped");
      await page.locator("main [data-testid=req-fold]").click();
      await until(async () => (await again.count()) === 1, "grouped again");
      // For review by eye: grouped rows, light and dark, both widths.
      for (const theme of THEMES)
        for (const width of WIDTHS) {
          const shot = await newPage(browser, base, theme, width, () => `requests grouped ${theme} ${width}`);
          try {
            await shot.page.goto(`${base}/#requests`);
            await shot.page.reload();
            await shot.page.locator("main [data-testid=req-count]").first().waitFor({ timeout: 10000 });
            await sleep(300);
            await shot.page.screenshot({ path: path.join(shots, `requests-grouped-${theme}-${width}.png`) });
          } finally {
            await shot.ctx.close();
          }
        }
      // Paused, the list does not change; resumed, it catches up.
      await page.locator("main [data-testid=req-pause]").click();
      await page.locator("main [data-testid=req-paused]").waitFor();
      await via("later.test");
      await until(async () => (await api("GET", "/v1/requests?q=later.test&limit=10")).requests.length > 0, "later.test recorded");
      await sleep(2500);
      const later = page.locator("main [data-request]", { hasText: "later.test" });
      if (await later.count()) throw new Error("a paused list showed a new request");
      await page.locator("main [data-testid=req-pause]").click();
      await until(async () => (await later.count()) > 0 && (await page.locator("main [data-testid=req-paused]").count()) === 0, "resumed list shows the new request");
      for (const width of [860, 1100]) {
        await page.setViewportSize({ width, height: 800 });
        await sleep(150);
        const found = await overflow(page);
        if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
      }
    });

    await step(page, problems, shots, "Requests: with 1000 rows and 30 new ones at every poll only the rows in view are drawn; scrolled down the list stays put; the last row is in reach", async () => {
      const own = await newPage(browser, base, "light", 1100, () => "requests busy");
      try {
        const pg = own.page;
        let newest = 1000;
        await pg.route("**/v1/requests?*", (route) => {
          const rows = Array.from({ length: 1000 }, (_, i) => newest - i).map((n) => ({
            id: `r${n}`, host: `h${n}.example`, chain: ["Proxy", "jp-1"], rule: "final", via: "proxy", upload: 100, download: 1000,
            active: false, start: new Date(1.7e12 + n * 50).toISOString(), end: new Date(1.7e12 + n * 50 + 20).toISOString(),
          }));
          newest += 30;
          return route.fulfill({ json: { requests: rows, total: rows.length } });
        });
        await pg.goto(`${base}/#requests`);
        await pg.reload();
        await pg.locator("main [data-request]").first().waitFor({ timeout: 10000 });
        const drawn = () => pg.evaluate(() => document.querySelectorAll("main [data-request]").length);
        const top = () => pg.evaluate(() => {
          const list = document.querySelector("main [role=list]");
          const box = list.parentElement.getBoundingClientRect();
          const r = [...document.querySelectorAll("main [data-request]")].find((x) => x.getBoundingClientRect().bottom > box.top + 1);
          return r && { id: r.dataset.request, y: Math.round(r.getBoundingClientRect().top - box.top), tall: r.offsetHeight };
        });
        // The rows a poll puts into the page (all of them move down).
        const made = await pg.evaluate(async () => {
          let n = 0;
          const o = new MutationObserver((ms) => ms.forEach((m) => m.addedNodes.forEach((x) => (n += x.dataset?.request ? 1 : 0))));
          o.observe(document.querySelector("main [role=list]"), { childList: true, subtree: true });
          await new Promise((r) => setTimeout(r, 6200));
          o.disconnect();
          return n;
        });
        console.log(`   rows drawn: ${await drawn()}, made in about 4 polls: ${made}`);
        if ((await drawn()) > 80 || made > 4 * 45) throw new Error(`${await drawn()} rows drawn, ${made} made in 6 s`);
        await pg.evaluate(() => (document.querySelector("main [role=list]").parentElement.scrollTop = 15010));
        await sleep(200);
        const before = await top();
        const polled = newest;
        await until(async () => newest >= polled + 60, "two more polls");
        await sleep(300);
        const after = await top();
        if (JSON.stringify(before) !== JSON.stringify(after)) throw new Error(`the list moved: ${JSON.stringify(before)} to ${JSON.stringify(after)}`);
        await pg.locator("main [data-testid=req-pause]").click();
        await pg.evaluate(() => (document.querySelector("main [role=list]").parentElement.scrollTop = 1e9));
        const oldest = `r${newest - 30 - 999}`;
        await until(async () => pg.evaluate((id) => {
          const r = document.querySelector(`main [data-request=${id}]`), box = document.querySelector("main [role=list]").parentElement.getBoundingClientRect();
          return !!r && r.getBoundingClientRect().bottom <= box.bottom + 1 && r.getBoundingClientRect().top >= box.top;
        }, oldest), `the last row ${oldest} in view`);
        await pg.evaluate(() => (document.querySelector("main [role=list]").parentElement.scrollTop = 0));
        await until(async () => (await top())?.y >= 0, "back at the top");
        await pg.screenshot({ path: path.join(shots, "requests-busy.png") });
        // The keyboard: Tab goes on past the rows first drawn, and a focused
        // row stays put and focused while new requests come in.
        await pg.locator("main [data-request] button").first().focus();
        // Each key waits for the page to draw: keys a millisecond apart, which
        // nobody types, run ahead of the rows and out of the list.
        for (let i = 0; i < 120; i++) {
          await pg.keyboard.press("Tab");
          const inside = await pg.evaluate(() => new Promise((done) => requestAnimationFrame(() => setTimeout(() => done(!!document.activeElement?.closest("[data-request]"))))));
          if (!inside) throw new Error(`Tab ${i + 1} left the list`);
        }
        const focused = () => pg.evaluate(() => {
          const r = document.activeElement?.closest("[data-request]");
          if (!r) return undefined;
          const box = document.querySelector("main [role=list]").parentElement.getBoundingClientRect(), at = r.getBoundingClientRect();
          return { id: r.dataset.request, y: Math.round(at.top - box.top), seen: at.top >= box.top - 1 && at.bottom <= box.bottom + 1 };
        });
        const deep = await focused();
        if (!deep?.seen || Number(deep.id.slice(1)) > newest - 30 - 50) throw new Error(`after 120 Tabs: ${JSON.stringify(deep)}`);
        await pg.evaluate(() => (document.querySelector("main [role=list]").parentElement.scrollTop = 0));
        await sleep(200);
        await pg.locator("main [data-testid=req-pause]").focus();
        await pg.locator("main [data-request] button").nth(2).focus();
        await pg.keyboard.press("Tab");
        const held = await focused();
        await pg.evaluate(() => document.querySelector("main [data-testid=req-pause]").click()); // resume
        const from = newest;
        await until(async () => newest >= from + 90, "three more polls");
        await sleep(300);
        if (!held || JSON.stringify(held) !== JSON.stringify(await focused())) throw new Error(`the focused row moved: ${JSON.stringify(held)} to ${JSON.stringify(await focused())}`);
      } finally {
        await own.ctx.close();
      }
    });

    await step(page, problems, shots, "Backups: scheduled backups switch, interval, keep, back up now; listed as Scheduled", async () => {
      await go("backups");
      const card = page.locator("main [data-autobackup]");
      await card.waitFor();
      await card.locator("button[role=switch]").click();
      await until(async () => (await api("GET", "/v1/backups/schedule")).enabled === true, "turned on");
      await card.locator("[data-autobackup-interval]").selectOption("12h");
      await card.locator("[data-autobackup-keep]").selectOption("3");
      await until(async () => {
        const a = await api("GET", "/v1/backups/schedule");
        return a.interval === "12h" && a.keep === 3;
      }, "interval and keep saved");
      await card.locator("[data-autobackup-run]").click();
      await until(async () => (await page.locator("main [data-backup-kind=auto]").count()) === 1, "listed as Scheduled");
      if (!/1 kept/.test(await card.innerText())) throw new Error(`count: ${await card.innerText()}`);
      for (const width of [860, 1100]) {
        await page.setViewportSize({ width, height: 800 });
        await sleep(150);
        const found = await overflow(page);
        if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, `autobackup-on-${width}.png`), fullPage: true });
      }
      await api("PATCH", "/v1/backups/schedule", { enabled: false });
    });

    await step(page, problems, shots, "Backups: WebDAV set up with a write-only password, plain-http warning, test, upload without credentials", async () => {
      // A WebDAV server in this process: Basic auth, MKCOL, PUT, PROPFIND, DELETE.
      const dav = { files: new Map(), dirs: new Set(["/"]), auth: [] };
      const davServer = http.createServer((req, res) => {
        const chunks = [];
        req.on("data", (c) => chunks.push(c));
        req.on("end", () => {
          dav.auth.push(req.headers.authorization || "");
          if (req.headers.authorization !== "Basic " + Buffer.from("smoke:dav-smoke-pw").toString("base64")) return res.writeHead(401).end();
          const p = decodeURIComponent(new URL(req.url, "http://x").pathname);
          const dir = p.replace(/\/?$/, "/");
          if (req.method === "MKCOL") return res.writeHead(dav.dirs.has(dir) ? 405 : (dav.dirs.add(dir), 201)).end();
          if (req.method === "PUT") return dav.files.set(p, Buffer.concat(chunks)), res.writeHead(201).end();
          if (req.method === "DELETE") return res.writeHead(dav.files.delete(p) ? 204 : 404).end();
          if (req.method === "GET") return dav.files.has(p) ? res.writeHead(200).end(dav.files.get(p)) : res.writeHead(404).end();
          if (req.method === "PROPFIND") {
            const items = [...dav.files.keys()].filter((f) => f.startsWith(dir) && !f.slice(dir.length).includes("/"));
            const body = `<?xml version="1.0"?><D:multistatus xmlns:D="DAV:"><D:response><D:href>${dir}</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>${items.map((f) => `<D:response><D:href>${f}</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>${dav.files.get(f).length}</D:getcontentlength><D:getlastmodified>${new Date().toUTCString()}</D:getlastmodified></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>`).join("")}</D:multistatus>`;
            return res.writeHead(207, { "Content-Type": "application/xml" }).end(body);
          }
          res.writeHead(405).end();
        });
      });
      await new Promise((r) => davServer.listen(0, "127.0.0.1", r));
      try {
        const davURL = `http://127.0.0.1:${davServer.address().port}/linker`;
        await go("backups");
        const card = page.locator("main [data-webdav]");
        await card.waitFor();
        await card.locator("[data-webdav-setup]").click(); // not set up: the form is folded
        await card.locator("[data-webdav-url]").fill(davURL);
        await card.locator("[data-webdav-http]").waitFor(); // plain http: the warning shows
        await card.locator("[data-webdav-user]").fill("smoke");
        await card.locator("[data-webdav-password]").fill("dav-smoke-pw");
        await card.locator("[data-webdav-save]").click();
        await until(async () => (await api("GET", "/v1/backups/webdav")).password_set === true, "password saved");
        const view = JSON.stringify(await api("GET", "/v1/backups/webdav"));
        if (view.includes("dav-smoke-pw")) throw new Error("the API returned the password");
        await until(async () => (await card.locator("[data-webdav-password]").inputValue()) === "", "the password field is emptied");
        await card.locator("[data-webdav-test]").click();
        await until(async () => (await page.locator("text=WebDAV works").count()) > 0, "test passes");
        await card.locator("[data-webdav-upload]").click();
        await until(async () => [...dav.files.keys()].some((f) => /^\/linker\/linker-[a-z0-9-]+-\d{8}-\d{6}\.linker-backup\.json$/.test(f)), "a backup uploaded");
        for (const [name, body] of dav.files) {
          const text = body.toString();
          if (text.includes(cred) || /"password":\s*"ui-smoke"/.test(text)) throw new Error(`${name} holds a node credential`);
        }
        const logs = JSON.stringify(await api("GET", "/v1/logs?limit=2000"));
        if (logs.includes("dav-smoke-pw")) throw new Error("the WebDAV password is in the log");
        // Restore from WebDAV: the folder's backups, one previewed.
        await card.locator("[data-webdav-list]").click();
        const row = card.locator("[data-webdav-file]").first();
        await row.waitFor();
        await row.getByRole("button").last().click();
        await until(async () => (await page.locator("text=/WebDAV · /").count()) > 0, "the WebDAV backup previewed");
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
          if (ALL_SHOTS) await card.screenshot({ path: path.join(shots, `webdav-${width}.png`) });
        }
      } finally {
        await api("PATCH", "/v1/backups/webdav", { enabled: false, url: "", clear_password: true });
        davServer.close();
      }
    });

    await step(page, problems, shots, "Backups: encrypted download with a passphrase; the file opens only with it", async () => {
      const phrase = "smoke backup passphrase";
      await go("backups");
      const actions = page.locator("main [data-backup-actions]");
      await actions.waitFor();
      // Including credentials turns encryption on; two different
      // passphrases keep Download off and say so.
      await actions.getByText("Include node credentials").click();
      if (!(await actions.locator("[data-backup-encrypt]").isChecked())) throw new Error("credentials did not turn encryption on");
      await actions.locator("[data-backup-passphrase]").fill(phrase);
      await actions.locator("[data-backup-passphrase-again]").fill(phrase + "x");
      await actions.locator("text=The two passphrases are not the same.").waitFor();
      if (!(await actions.locator("[data-backup-download]").isDisabled())) throw new Error("Download is on with different passphrases");
      // Recovery points download with the same options: off as well.
      const points = page.locator("main [data-backup-point-download]");
      if ((await points.count()) === 0) await api("POST", "/v1/profile/checkpoint", { reason: "ui-smoke" }), await points.first().waitFor();
      for (const b of await points.all()) if (!(await b.isDisabled())) throw new Error("a recovery point downloads with different passphrases");
      await actions.locator("[data-backup-passphrase-again]").fill(phrase);
      const theme = (t) => page.evaluate((v) => (v ? document.documentElement.setAttribute("data-theme", v) : document.documentElement.removeAttribute("data-theme")), t);
      const before = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      for (const scheme of ["light", "dark"]) {
        await theme(scheme);
        await sleep(150);
        await actions.screenshot({ path: path.join(shots, `backup-encrypt-${scheme}.png`) });
      }
      await theme(before);
      const [download] = await Promise.all([page.waitForEvent("download"), actions.locator("[data-backup-download]").click()]);
      if (!/\.linker-backup\.enc$/.test(download.suggestedFilename())) throw new Error(`file name: ${download.suggestedFilename()}`);
      const file = path.join(shots, "..", download.suggestedFilename());
      await download.saveAs(file);
      const text = fs.readFileSync(file, "utf8");
      if (!text.includes("linker-backup-encrypted") || text.includes(cred) || text.includes(phrase)) throw new Error("the file is not encrypted, or shows a secret");
      // Import: it asks for the passphrase; a wrong one says so.
      await actions.locator("input[type=file]").setInputFiles(file);
      const locked = page.locator("main [data-backup-locked]");
      await locked.waitFor();
      await locked.locator("[data-backup-open-passphrase]").fill("not the passphrase");
      await locked.locator("[data-backup-open]").click();
      await locked.locator("text=Wrong passphrase").waitFor();
      // The refused preview (401, wrong passphrase) is expected.
      const rest = problems.filter((p) => !/status of 401/.test(p));
      problems.length = 0;
      problems.push(...rest);
      for (const scheme of ["light", "dark"]) {
        await theme(scheme);
        await sleep(150);
        await locked.screenshot({ path: path.join(shots, `backup-unlock-${scheme}.png`) });
      }
      await theme(before);
      await locked.locator("[data-backup-open-passphrase]").fill(phrase);
      await locked.locator("[data-backup-open]").click();
      await until(async () => (await locked.count()) === 0 && (await page.locator("main section[aria-label='Review changes']").count()) > 0, "previewed with the passphrase");
      for (const width of [860, 1100]) {
        await page.setViewportSize({ width, height: 800 });
        await sleep(150);
        const found = await overflow(page);
        if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
      }
      const logs = JSON.stringify(await api("GET", "/v1/logs?limit=2000"));
      if (logs.includes(phrase)) throw new Error("the passphrase is in the log");
      await actions.getByText("Include node credentials").click();
    });

    await step(page, problems, shots, "Restore without credentials: the line is kept, marked and refused; adding its link again fills it in", async () => {
      const name = "Restore Check";
      const link = `ss://${cred}@127.0.0.1:25001#${encodeURIComponent(name)}`;
      await api("POST", "/v1/nodes/import", { text: link });
      // A public backup, then the line is gone here: restoring it brings
      // the line back without its password.
      const exp = await api("POST", "/v1/profile/backup", { include_secrets: false });
      await api("POST", "/v1/nodes/remove", { names: [name] });
      const preview = await api("POST", "/v1/profile/restore/preview", { data: exp.data });
      if (!preview.can_apply || !(preview.warning_details || []).some((w) => w.code === "missing_credentials" && w.params?.name === name)) throw new Error(`preview: can_apply ${preview.can_apply}, issues ${JSON.stringify(preview.issues)}, warnings ${JSON.stringify(preview.warning_details)}`);
      await api("POST", "/v1/profile/restore", { preview_id: preview.preview_id });
      const nodes = (await api("GET", "/v1/nodes")).nodes;
      if (!nodes.some((n) => n.name === name && n.missing_credentials)) throw new Error("not marked");
      const compiled = await api("GET", "/v1/profile/compiled");
      const out = compiled.outbounds.find((o) => o.tag === name);
      if (!out || out.type !== "block" || out.server) throw new Error(`outbound: ${JSON.stringify(out)}`);
      try {
        await go("locations");
        const badge = page.locator(`main [data-missing-credentials="${name}"]`);
        await until(async () => (await badge.count()) > 0, "marked on the Lines page");
        if (ALL_SHOTS) await page.locator(`main [data-line="${name}"]`).first().screenshot({ path: path.join(shots, "missing-credentials-line.png") });
        await badge.first().click();
        const dialog = page.getByRole("dialog");
        await dialog.locator("textarea").fill(link);
        await dialog.getByRole("button", { name: "Import" }).click();
        await until(async () => !(await api("GET", "/v1/nodes")).nodes.some((n) => n.name === name && n.missing_credentials), "filled in");
        await until(async () => (await badge.count()) === 0, "the mark is gone");
        const again = (await api("GET", "/v1/profile/compiled")).outbounds.find((o) => o.tag === name);
        if (!again || again.type !== "shadowsocks") throw new Error(`after filling: ${JSON.stringify(again && again.type)}`);
      } finally {
        await api("POST", "/v1/nodes/remove", { names: [name] }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Lines: delete one added by hand, and those that failed the test, after asking", async () => {
      const names = ["Del one", "Del two", "Del three"];
      await api("POST", "/v1/nodes/import", { text: lines(names, 23700) });
      const has = async () => (await api("GET", "/v1/nodes")).nodes.map((n) => n.name).filter((n) => names.includes(n)).sort().join();
      try {
        await go("locations");
        const row = page.locator('main [data-line="Del one"]');
        await until(async () => (await row.count()) > 0, "listed");
        await row.hover();
        await row.locator("[data-delete-line]").click();
        const dialog = page.getByRole("dialog");
        await dialog.getByRole("button", { name: "Cancel" }).click();
        if ((await has()) !== "Del one,Del three,Del two") throw new Error("deleted without asking");
        await row.hover();
        await row.locator("[data-delete-line]").click();
        await dialog.locator("[data-delete-confirm]").click();
        await until(async () => (await has()) === "Del three,Del two", "one deleted");
        // The two left point at closed ports: test them, then delete both.
        await api("POST", "/v1/test", { names: ["Del two", "Del three"] }).catch(() => {});
        await page.evaluate(() => localStorage.setItem("linker.loc.q", "Del t"));
        await page.reload();
        const note = page.locator("main [data-failed-lines]");
        await until(async () => (await note.count()) > 0 && (await note.getAttribute("data-failed-lines")) === "2", "says that two failed");
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "failed-lines.png") });
        // Closed with only one of them in view (a search): both count, so
        // the note stays closed without the search and after a reload.
        const search = (q) => page.evaluate((v) => localStorage.setItem("linker.loc.q", v), q).then(() => page.reload());
        const listed = () => until(async () => (await page.locator('main [data-line="Del two"]').count()) > 0, "the lines listed");
        await search("Del two");
        await until(async () => (await note.count()) > 0 && (await note.getAttribute("data-failed-lines")) === "1", "one of them in view");
        await note.getByRole("button", { name: "Close" }).click();
        await until(async () => (await note.count()) === 0, "the note closed");
        await search("Del t");
        await listed();
        await sleep(500);
        if (await note.count()) throw new Error("the closed note is back for the same lines");
        // The same result again keeps it closed; another failed line brings it back.
        await api("POST", "/v1/test", { names: ["Del two", "Del three"] }).catch(() => {});
        await page.reload();
        await listed();
        await sleep(500);
        if (await note.count()) throw new Error("the closed note is back after the same test result");
        await api("POST", "/v1/nodes/import", { text: lines(["Del ten"], 23710) });
        await api("POST", "/v1/test", { names: ["Del ten"] }).catch(() => {});
        await page.reload();
        await until(async () => (await note.count()) > 0 && (await note.getAttribute("data-failed-lines")) === "3", "back for a new failed line");
        await api("POST", "/v1/nodes/remove", { names: ["Del ten"] });
        await until(async () => (await note.count()) === 0, "closed again without the new line");
        // For review by eye: the line with its ×, light and dark, in Chinese too.
        for (const theme of THEMES)
          for (const lang of ["en", "zh"]) {
            const shot = await newPage(browser, base, theme, 1100, () => `failed lines ${theme} ${lang}`);
            try {
              await shot.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
              await shot.page.evaluate(() => (localStorage.setItem("linker.loc.q", "Del t"), (location.hash = "locations")));
              await shot.page.reload();
              const n = shot.page.locator("main [data-failed-lines]");
              await n.waitFor({ timeout: 10000 });
              await sleep(400);
              await shot.page.screenshot({ path: path.join(shots, `lines-failed-notice-${lang}-${theme}.png`) });
              const h = await n.evaluate((el) => [el.offsetHeight, el.firstElementChild.offsetHeight]);
              if (h[0] !== h[1]) throw new Error(`the × makes the line taller: ${h}`);
            } finally {
              await shot.ctx.close();
            }
          }
        await page.evaluate(() => localStorage.removeItem("linker.loc.failedClosed"));
        await page.reload();
        await note.getByRole("button", { name: "Delete them…" }).click();
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "failed-lines-dialog.png") });
        await dialog.locator("[data-delete-confirm]").click();
        await until(async () => (await has()) === "", "both deleted");
        await until(async () => (await note.count()) === 0, "the note is gone");
      } finally {
        await page.evaluate(() => (localStorage.removeItem("linker.loc.q"), localStorage.removeItem("linker.loc.failedClosed")));
        await api("POST", "/v1/nodes/remove", { names: [...names, "Del ten"] }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Logs: level filter, search, pause counts new lines, copy, export report; secrets masked", async () => {
      const listen = (await api("GET", "/v1/status")).listen;
      const via = (site) => viaLinker(listen, site);
      await via("logs-one.test");
      await until(async () => (await api("GET", "/v1/logs?source=core&level=error&limit=50")).logs.length > 0, "core errors logged");
      // The fixture's node password never reaches the log.
      const raw = JSON.stringify(await api("GET", "/v1/logs?limit=2000"));
      if (raw.includes("ui-smoke-password") || /password: ui-smoke\b/.test(raw)) throw new Error("a password is in the log");
      await go("logs");
      const rows = page.locator("main [data-logs] [data-log-level]");
      await until(async () => (await rows.count()) > 0, "log lines shown");
      const shown = page.locator("main [data-shown]");
      // Errors only.
      const errors = page.locator('main [role=group][aria-label="Level"] button', { hasText: "Errors" });
      await errors.click();
      await until(async () => /^\d+ of /.test(await shown.innerText()), "level filter summary");
      const levels = await rows.evaluateAll((els) => [...new Set(els.map((e) => e.getAttribute("data-log-level")))]);
      if (levels.some((l) => l !== "error")) throw new Error(`levels under Errors: ${levels}`);
      // Pause: new lines are counted, not shown.
      const before = await rows.count();
      await page.locator("main [data-logs-pause]").click();
      await via("logs-two.test");
      await until(async () => /\(\d+ new line/.test(await page.locator("main [data-logs-pause]").innerText()), "new lines counted while paused");
      if ((await rows.count()) !== before) throw new Error("the list changed while paused");
      await page.locator("main [data-logs-pause]").click();
      await until(async () => (await rows.count()) > before, "resume shows the new lines");
      // Search narrows to the second site.
      await page.locator("main h1").click();
      await page.keyboard.press("/");
      await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search")), "/ opens the search");
      await page.keyboard.type("logs-two.test");
      await until(async () => (await rows.count()) > 0 && (await rows.allInnerTexts()).every((x) => x.includes("logs-two.test")), "search");
      await page.locator("main [data-logs-copy]").click();
      await until(async () => (await page.locator("text=/\\d+ lines? copied/").count()) > 0, "copy says how many lines");
      const text = await page.locator("main").innerText();
      if (text.includes("ui-smoke-password")) throw new Error("a password is on the Logs page");
      // Export report: a zip with diagnostics.json and logs.txt, no password.
      const [download] = await Promise.all([page.waitForEvent("download"), page.locator("main [data-logs-export]").click()]);
      if (!/^linker-diagnostics-\d{8}-\d{6}\.zip$/.test(download.suggestedFilename())) throw new Error(`report name: ${download.suggestedFilename()}`);
      const zip = fs.readFileSync(await download.path());
      if (zip.subarray(0, 2).toString() !== "PK" || !zip.includes("diagnostics.json") || !zip.includes("logs.txt")) throw new Error("the report is not the expected zip");
      const report = await api("GET", "/v1/diagnostics");
      const reportText = JSON.stringify(report);
      if (/password: ui-smoke\b|"ui-smoke"|ui-smoke-password|aes-128-gcm:/.test(reportText) || reportText.includes(cred)) throw new Error("a secret is in the report");
      if (!report.profile.nodes.some((n) => n.name === "Tokyo 01")) throw new Error("the report lists no nodes");
      await page.locator("main [data-search]").focus();
      await page.keyboard.press("Escape");
      await errors.click();
      for (const width of [860, 1100]) {
        await page.setViewportSize({ width, height: 800 });
        await sleep(150);
        const found = await overflow(page);
        if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
      }
    });

    await step(page, problems, shots, "Policy groups: a big group has its own search and region filter; the current member is marked", async () => {
      const names = Array.from({ length: 30 }, (_, i) => `${i % 2 ? "🇯🇵 Osaka" : "🇺🇸 Dallas"} Q${String(i).padStart(2, "0")}`);
      await api("POST", "/v1/nodes/import", { text: lines(names, 21000) });
      try {
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        await go("policies");
        const card = page.locator('main [data-group="Proxy"]');
        await card.waitFor();
        if (!(await card.locator("[data-group-current]").innerText()).includes("Tokyo 01")) throw new Error("no current member in the header");
        if ((await card.locator('[data-member="Tokyo 01"]').getAttribute("aria-current")) !== "true") throw new Error("the current member is not marked");
        const members = card.locator("[data-member]");
        const all = await members.count();
        if (await card.locator("[data-shown]").count()) throw new Error("a summary before filtering");
        await card.locator('[role=group] button', { hasText: /^Japan/ }).click();
        await until(async () => (await members.count()) < all && (await members.count()) >= 15, "region filter");
        await card.locator("[data-search-toggle]").click();
        await card.locator("[data-search]").fill("Q01");
        await until(async () => (await members.count()) === 1, "search within the group");
        await go("policies");
        await until(async () => (await card.locator("[data-member]").count()) === 1, "group filters remembered");
        if (!(await card.locator("[data-search]").count())) throw new Error("a remembered search is folded");
        await card.locator("button", { hasText: "Clear filters" }).click();
        await until(async () => (await card.locator("[data-member]").count()) === all, "cleared");
        // The page's own search opens with Cmd/Ctrl+F.
        await page.locator("main h1").click();
        await page.keyboard.press("Control+f");
        await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search") && document.activeElement.getAttribute("aria-label") === "Search nodes"), "Ctrl+F opens the page search");
        await page.keyboard.press("Escape");
      } finally {
        await api("POST", "/v1/nodes/remove", { names });
        await page.evaluate(() => Object.keys(localStorage).filter((k) => /^linker\.(pol|req)\./.test(k)).forEach((k) => localStorage.removeItem(k)));
      }
    });

    await step(page, problems, shots, "chained lines: create, edit, unavailable, remove (#438)", async () => {
      // A subscription line a chain uses can go: then the chain is
      // unavailable, and the profile still loads.
      let body = lines(["Chain Exit"], 26200);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      const shoot = async (name) => {
        for (const v of ["light", "dark"]) {
          await theme(v);
          await sleep(200);
          await page.screenshot({ path: path.join(shots, `${name}-${v}.png`) });
        }
        await theme(was);
      };
      const card = page.locator("main [data-chains]");
      const row = (n) => card.locator(`[data-chain="${n}"]`);
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Chain", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await go("policies");
        await card.waitFor();
        if (!(await card.innerText()).includes("No chained lines")) throw new Error("no empty hint");
        // New chain: entry, exit, and a default name shown as the placeholder.
        await card.locator("[data-chain-new]").click();
        const ed = page.locator("[data-chain-editor]");
        await ed.waitFor();
        if (!(await page.locator("[data-chain-save]").isDisabled())) throw new Error("save without hops");
        await ed.locator("[data-chain-entry]").selectOption("Tokyo 01");
        if (await ed.locator('[data-chain-exit] option[value="Tokyo 01"]').count()) throw new Error("the entry is offered as the exit");
        await ed.locator("[data-chain-exit]").selectOption("US West");
        if ((await ed.locator("[data-chain-name]").getAttribute("placeholder")) !== "Tokyo 01 → US West") throw new Error("default name");
        await shoot("chains-editor");
        await page.locator("[data-chain-save]").click();
        await row("Tokyo 01 → US West").waitFor();
        // It is a line: in the lines table as a Chain, without a share button
        // or a via menu, and in the group editor's lines.
        const line = page.locator("main [data-all-nodes] tr", { hasText: "Tokyo 01 → US West" });
        await line.locator("[data-chain-via]").waitFor();
        if (!(await line.innerText()).includes("Chain")) throw new Error("no Chain source");
        if (await line.locator('button[aria-label^="Share"]').count()) throw new Error("a chain can be shared");
        // It joined the main group (#602), so the Lines page offers it.
        const proxy = async () => (await api("GET", "/v1/groups/config")).groups.find((g) => g.name === "Proxy").proxies || [];
        if (!(await proxy()).includes("Tokyo 01 → US West")) throw new Error(`not in the main group: ${(await proxy()).join()}`);
        await go("locations");
        await page.locator('main [data-line="Tokyo 01 → US West"]').first().waitFor();
        await go("policies");
        // A group takes it as a member like any line, straight after it is
        // made: offered in New group's members, and saved there.
        await page.locator("main button", { hasText: "New group" }).click();
        const dlg = page.locator("[role=dialog]");
        await dlg.locator("[data-group-name]").fill("Smoke chained");
        const member = dlg.locator("label", { hasText: "Tokyo 01 → US West" }).locator("input[type=checkbox]");
        if (!(await member.count())) throw new Error("the chain is not offered as a group member");
        await member.check();
        const save = dlg.locator("button.btn-primary", { hasText: "Save" });
        await until(async () => !(await save.isDisabled()), "Save on for a group with the chain");
        await save.click();
        await dlg.waitFor({ state: "detached" });
        const chained = async () => (await api("GET", "/v1/groups/config")).groups.find((g) => g.name === "Smoke chained");
        const made = await until(chained, "the group with the chain in the profile");
        if ((made.proxies || []).join() !== "Tokyo 01 → US West") throw new Error(`group saved as ${JSON.stringify(made.proxies)}`);
        // A second chain, through a subscription line that then goes away.
        await api("POST", "/v1/chains/set", { name: "Home via Tokyo", entry: "Tokyo 01", exit: "Chain Exit" });
        body = lines(["Another Line"], 26210);
        await api("POST", "/v1/subscriptions/update", { names: ["Smoke Chain"] });
        await go("policies");
        await row("Home via Tokyo").locator("[data-chain-missing]").waitFor();
        if (await row("Tokyo 01 → US West").locator("[data-chain-missing]").count()) throw new Error("the other chain is marked unavailable");
        await card.scrollIntoViewIfNeeded();
        await shoot("chains-card");
        // Rename it: the name shows, with the hops under it.
        await row("Tokyo 01 → US West").hover();
        await row("Tokyo 01 → US West").locator("[data-chain-edit]").click();
        await page.locator("[data-chain-name]").fill("US via Tokyo");
        await page.locator("[data-chain-name]").press("Enter");
        await row("US via Tokyo").waitFor();
        if (!(await row("US via Tokyo").innerText()).includes("Tokyo 01 → US West")) throw new Error("no hops under a named chain");
        await until(async () => ((await chained())?.proxies || []).join() === "US via Tokyo", "the group following the chain's new name");
        if (!(await proxy()).includes("US via Tokyo")) throw new Error("the main group did not follow the chain's new name");
        // Remove it from its row.
        await row("US via Tokyo").hover();
        await row("US via Tokyo").locator("[data-chain-delete-button]").click();
        await page.locator('[data-chain-delete="ok"]').waitFor();
        await page.locator("[data-chain-remove]").click();
        await until(async () => (await row("US via Tokyo").count()) === 0, "the chain removed");
      } finally {
        await theme(was).catch(() => {});
        await api("POST", "/v1/groups/remove", { name: "Smoke chained" }).catch(() => {});
        for (const c of (await api("GET", "/v1/chains")).chains) await api("POST", "/v1/chains/remove", { name: c.name }).catch(() => {});
        srv.close();
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Chain")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Chain"] });
      }
    });

    await step(page, problems, shots, "Policies: every Via menu is one width, pointed at or not (#602)", async () => {
      // A select is as wide as its widest option, and a Via menu lists its
      // choices only once pointed at: with a long line name, the rows the
      // pointer crossed grew and the rest stayed narrow.
      const long = "Smoke line with a long name for the via menus 01";
      await api("POST", "/v1/nodes/import", { text: lines([long], 26300) });
      try {
        await go("policies");
        const vias = page.locator('main [data-all-nodes] select[aria-label^="Via: "]');
        await vias.first().waitFor();
        if ((await vias.count()) < 3) throw new Error(`only ${await vias.count()} via menus`);
        for (let i = 0; i < 2; i++) await vias.nth(i).hover();
        await until(async () => (await vias.first().locator("option").count()) > 1, "the pointed-at menu listing its choices");
        await page.mouse.move(0, 0);
        await page.locator("main [data-all-nodes]").scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "policies-via-widths.png") });
        const widths = await vias.evaluateAll((els) => els.map((e) => Math.round(e.getBoundingClientRect().width)));
        if (Math.max(...widths) - Math.min(...widths) > 1) throw new Error(`via menus of different widths: ${widths.join(", ")}`);
      } finally {
        await api("POST", "/v1/nodes/remove", { names: [long] }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Lines: service tags, Check services with its first-use note, Works with filter", async () => {
      // A line never checked, at a closed local port: a check through it
      // fails at once, and nothing leaves the machine.
      await api("POST", "/v1/nodes/import", { text: lines(["Smoke unchecked"], 23900) });
      try {
        await page.evaluate(() => ["linker.unl.noted", "linker.loc.works", "linker.loc.src", "linker.loc.region", "linker.loc.q"].forEach((k) => localStorage.removeItem(k)));
        await go("locations");
        const tag = (line, svc) => page.locator(`main [data-line="${line}"] [data-unlock-tag="${svc}"]`);
        await tag("Tokyo 01", "netflix").waitFor();
        const want = [
          ["Tokyo 01", "netflix", "Netflix JP", "available"],
          ["Tokyo 01", "chatgpt", "ChatGPT JP", "available"],
          ["Tokyo 01", "claude", "Claude ✗", "blocked"],
          ["US West", "netflix", "Netflix US · own titles", "partial"],
          ["US West", "youtube-premium", "YouTube Premium · limited", "partial"],
          ["US West", "gemini", "Gemini !", "error"],
        ];
        // Sections off screen are not rendered (content-visibility: auto),
        // and innerText of what is not rendered is "": read the tag's text
        // from the DOM, after bringing its row into view.
        for (const [line, svc, text, status] of want) {
          const el = tag(line, svc);
          await el.scrollIntoViewIfNeeded();
          const shown = ((await el.textContent()) || "").trim();
          if (shown !== text) throw new Error(`${line} ${svc} tag: ${shown}`);
          if ((await el.getAttribute("data-unlock-status")) !== status) throw new Error(`${line} ${svc} status`);
        }
        // Works first: the blocked one after them.
        const order = await page.locator('main [data-line="Tokyo 01"] [data-unlock-tag]').evaluateAll((els) => els.map((e) => e.getAttribute("data-unlock-tag")));
        if (order.join() !== "netflix,chatgpt,claude") throw new Error(`tag order ${order.join()}`);
        const title = await tag("US West", "gemini").getAttribute("title");
        if (!/^Gemini: no answer \(timed out\)\nChecked /.test(title || "")) throw new Error(`error title: ${title}`);
        if (/127\.0\.0\.1/.test(title)) throw new Error("an address in a tag's title");
        // Screen readers hear what the hover says.
        if ((await tag("US West", "gemini").getAttribute("aria-label")) !== title) throw new Error("a tag's aria-label is not its title");
        await page.locator('main [data-line="Smoke unchecked"]').waitFor();
        if (await page.locator('main [data-line="Smoke unchecked"] [data-unlock-tags]').count()) throw new Error("a line never checked has tags");

        // Works with: available and own titles stay; refused and unchecked go.
        const shownLines = async () => (await page.locator("main [data-line]").evaluateAll((els) => els.map((e) => e.getAttribute("data-line")))).sort().join();
        await page.locator("main [data-filters-button]").click();
        const works = page.locator('[role=dialog] [role=group][aria-label="Works with"]');
        await works.waitFor();
        await works.locator("button", { hasText: /^Netflix/ }).click();
        await until(async () => (await shownLines()) === "Tokyo 01,US West", "Works with Netflix keeps available and own titles");
        await works.locator("button", { hasText: /^Claude/ }).click();
        await until(async () => (await shownLines()) === "US West", "Works with Claude leaves out the refused line");
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "lines-works-with.png") });
        await page.keyboard.press("Escape");
        const chip = page.locator("main button", { hasText: "Works with Claude" });
        await chip.waitFor();
        await chip.click();
        await until(async () => (await shownLines()) === "Smoke unchecked,Tokyo 01,US West", "Works with cleared");

        // Check services: the first time, a note under the toolbar; the
        // check can be stopped.
        const check = page.locator("main [data-unlock-check]");
        if ((await check.innerText()).trim() !== "Check services") throw new Error(`button: ${await check.innerText()}`);
        if (await page.locator("main [data-unlock-note]").count()) throw new Error("the note shows before the first check");
        await check.click();
        const note = page.locator("main [data-unlock-note]");
        await note.waitFor();
        if (!(await note.innerText()).includes("through the lines shown")) throw new Error(`note: ${await note.innerText()}`);
        if (!((await note.locator("a").getAttribute("href")) || "").includes("privacy.md#service-checks")) throw new Error("the note does not link the privacy policy");
        await until(async () => (await page.locator("main [data-unlock-running], main [data-unlock-stop]").count()) > 0 || (await api("GET", "/v1/unlock")).results["Smoke unchecked"], "the check starts");
        if (await page.locator("main [data-unlock-stop]").count()) {
          await page.locator("main [data-unlock-stop]").click().catch(() => {});
        }
        await until(async () => !(await api("GET", "/v1/unlock")).running && (await page.locator("main [data-unlock-check]").count()) > 0, "the check ends", 20000);
        if (await page.locator("main [data-unlock-tag]").filter({ hasText: /127\.0\.0\.1/ }).count()) throw new Error("an address in a tag");
        // Once on this device: not again after a reload.
        await go("locations");
        await page.locator("main [data-unlock-check]").click();
        await sleep(600);
        if (await page.locator("main [data-unlock-note]").count()) throw new Error("the first-use note shows again");
        if (await page.locator("main [data-unlock-stop]").count()) await page.locator("main [data-unlock-stop]").click().catch(() => {});
        await until(async () => !(await api("GET", "/v1/unlock")).running, "the second check ends", 20000);
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`Lines ${width}px: ${found.join("; ")}`);
        }
        await page.setViewportSize({ width: 1100, height: 800 });
      } finally {
        await api("POST", "/v1/unlock/cancel", {}).catch(() => {});
        await api("POST", "/v1/nodes/remove", { names: ["Smoke unchecked"] });
        await page.evaluate(() => ["linker.loc.works"].forEach((k) => localStorage.removeItem(k)));
      }
    });

    await step(page, problems, shots, "Sites: the AI tools menu shows which lines work with the AI services, and checks only when asked", async () => {
      const asked = [];
      let empty = false;
      const check = (route) => {
        const q = route.request().postDataJSON();
        asked.push(q);
        // Answered here: nothing is checked for real.
        return route.fulfill({ json: { results: {}, checked: 0, pending: q.dry_run ? { "Tokyo 01": ["chatgpt"] } : undefined } });
      };
      const cached = async (route) => {
        const res = await route.fetch();
        const st = await res.json();
        await route.fulfill({ response: res, json: empty ? { ...st, results: {} } : st });
      };
      await page.route("**/v1/unlock/check", check);
      await page.route("**/v1/unlock", cached);
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const menu = page.locator("main [role=menu]");
      const row = (name) => page.locator("main .card > div", { has: page.locator(".truncate", { hasText: name }) }).first();
      const open = async (name) => {
        await row(name).locator("button[aria-haspopup=menu]").click();
        await menu.waitFor();
      };
      const shoot = async (name) => {
        for (const v of ["light", "dark"]) {
          await theme(v);
          await sleep(200);
          await page.screenshot({ path: path.join(shots, `${name}-${v}.png`) });
        }
        await theme(was);
      };
      try {
        await go("sites");
        await open("AI tools");
        // US West works with Claude, Tokyo 01 only with ChatGPT: only the AI
        // services show, not Netflix.
        const claude = menu.locator('[role=menuitem][title^="US West"] [data-unlock-tag="claude"]');
        await claude.waitFor({ timeout: 8000 });
        if ((await claude.getAttribute("data-unlock-status")) !== "available") throw new Error("US West's Claude tag");
        if ((await menu.locator('[role=menuitem][title^="Tokyo 01"] [data-unlock-tag="claude"]').getAttribute("data-unlock-status")) !== "blocked") throw new Error("Tokyo 01's Claude tag");
        if (await menu.locator('[data-unlock-tag="netflix"]').count()) throw new Error("a streaming service in the AI tools menu");
        if (await menu.locator("[data-line-checks]").count()) throw new Error("offers a check although there are results");
        await shoot("sites-ai-lines");
        await page.keyboard.press("Escape");
        // Another row's menu says nothing about services.
        await open("Video and music");
        if (await menu.locator("[data-unlock-tags], [data-line-checks]").count()) throw new Error("service checks in another category's menu");
        await page.keyboard.press("Escape");
        // Nothing cached: an offer, and no request before the click.
        empty = true;
        await go("sites");
        await page.reload();
        await page.waitForSelector("main h1");
        await open("AI tools");
        const offer = menu.locator('[data-line-checks="none"]');
        await offer.waitFor({ timeout: 8000 });
        if (!(await offer.innerText()).includes("ChatGPT, Claude, Gemini")) throw new Error(`offer: ${await offer.innerText()}`);
        await shoot("sites-ai-check");
        await sleep(500);
        if (asked.length) throw new Error("opening the menu asked for a check");
        await offer.locator("[data-line-checks-start]").click();
        await until(() => asked.length === 2, "the check asked for");
        if (asked[1].dry_run || asked[1].targets.join() !== "chatgpt,claude,gemini" || !asked[1].nodes.includes("Tokyo 01")) throw new Error(`asked ${JSON.stringify(asked[1])}`);
        const found = await overflow(page);
        if (found.length) throw new Error(found.join("; "));
      } finally {
        await theme(was);
        await page.keyboard.press("Escape");
        await page.unroute("**/v1/unlock/check", check);
        await page.unroute("**/v1/unlock", cached);
      }
    });

    await step(page, problems, shots, "Policy groups: Check services beside Test speed, results as tags on members (#316)", async () => {
      // The fixture's results show on the AI group's members; its Check
      // services asks for the group's lines (answered here, so nothing is
      // checked for real).
      const endpoint = "**/v1/unlock/check";
      const asked = [];
      await page.route(endpoint, (route) => {
        asked.push(route.request().postDataJSON());
        return route.fulfill({ json: { results: {}, checked: 0, pending: {} } });
      });
      try {
        await go("policies");
        const card = page.locator('main [data-group="AI"]');
        const tag = card.locator('[data-member="Tokyo 01"] [data-unlock-tag="netflix"]');
        await tag.waitFor({ timeout: 10000 });
        if (((await tag.textContent()) || "").trim() !== "Netflix JP") throw new Error(`tag: ${await tag.textContent()}`);
        const check = card.locator("[data-unlock-check]");
        if ((await check.innerText()).trim() !== "Check services") throw new Error(`button: ${await check.innerText()}`);
        if (!/2 lines/.test((await check.getAttribute("title")) || "")) throw new Error(`hover: ${await check.getAttribute("title")}`);
        await page.screenshot({ path: path.join(shots, "policies-check-services.png") });
        await check.click();
        await until(() => asked.length > 0, "the check request");
        const nodes = (asked[0].nodes || []).join();
        if (nodes !== "US West,Tokyo 01" || !asked[0].dry_run) throw new Error(`asked ${JSON.stringify(asked[0])}`);
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`Policy groups ${width}px: ${found.join("; ")}`);
        }
        await page.setViewportSize({ width: 1100, height: 800 });
      } finally {
        await page.unroute(endpoint).catch(() => {});
      }
    });

    await step(page, problems, shots, "Lines: 600 lines filter fast, filters are remembered, the current line is shown and found", async () => {
      // Lines that point at a closed local port: nothing leaves the machine.
      const places = ["🇯🇵 Tokyo", "🇺🇸 Seattle", "🇭🇰 Hong Kong", "🇸🇬 Singapore", "🇩🇪 Frankfurt", "🇬🇧 London", "🇰🇷 Seoul", "🇹🇼 Taipei"];
      const names = Array.from({ length: 600 }, (_, i) => `${places[i % places.length]} P${String(i).padStart(3, "0")}`);
      const text = lines(names, 22000);
      await api("POST", "/v1/nodes/import", { text });
      try {
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        await go("locations");
        const shown = page.locator("main [data-shown]");
        await until(async () => (await page.locator("main [data-line]").count()) >= 600, "600 lines listed");
        if (await page.locator("main [data-current-card]").count()) throw new Error("the current line card is back");
        if (!(await page.locator("main [data-locate]").getAttribute("title")).includes("Tokyo 01")) throw new Error("the locate button does not name the current line");
        if ((await page.locator('main [data-line="Tokyo 01"]').getAttribute("aria-current")) !== "true") throw new Error("the current line is not marked");
        const timed = async (what, act, done, ms) => {
          const t0 = Date.now();
          await act();
          await until(done, what, 3000);
          const took = Date.now() - t0;
          if (took > ms) throw new Error(`${what} took ${took} ms (limit ${ms})`);
          return took;
        };
        // One row: region chips, a search icon, Filters; no summary yet.
        if ((await shown.count()) || (await page.locator("main [data-search]").count())) throw new Error("search field or summary shown before filtering");
        const total = String(await page.locator("main [data-line]").count());
        await page.locator("main h1").click();
        const search = await timed(
          "search",
          async () => {
            await page.keyboard.press("/");
            await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search")), "/ opens the search", 1000);
            await page.keyboard.type("P123");
          },
          async () => /^1 of /.test(await shown.innerText().catch(() => "")),
          900,
        );
        if ((await shown.innerText()).match(/of (\d+)/)?.[1] !== total) throw new Error(`summary: ${await shown.innerText()}, ${total} lines`);
        // Regions the search leaves empty give their place up: no "0" chips.
        const counts = await page.locator('main [role=group][aria-label="Region"] > button').allInnerTexts();
        if (counts.some((c) => /\s0$/.test(c.trim()))) throw new Error(`empty regions still shown: ${counts.join(", ")}`);
        await page.keyboard.press("Escape");
        await until(async () => (await shown.count()) === 0 && (await page.locator("main [data-search]").count()) === 0, "search cleared and folded");
        await page.keyboard.press("Control+f");
        await until(async () => page.evaluate(() => document.activeElement?.hasAttribute("data-search")), "Ctrl+F opens the search");
        await page.keyboard.press("Escape");
        // Filters popover: Tab walks through it and out (closing it); Esc
        // closes it with focus back on the button; grouping and sorting
        // are not counted as filters.
        const filters = page.locator("main [data-filters-button]");
        await filters.click();
        await until(async () => page.evaluate(() => !!document.activeElement?.closest("main [role=dialog]")), "focus in the popover");
        for (let i = 0; i < 12 && (await filters.getAttribute("aria-expanded")) === "true"; i++) await page.keyboard.press("Tab");
        if ((await filters.getAttribute("aria-expanded")) !== "false") throw new Error("Tab out of the popover does not close it");
        await filters.click();
        await page.locator("main [role=dialog] button", { hasText: "By speed" }).click();
        if ((await filters.innerText()).trim() !== "Filters") throw new Error(`sorting counted as a filter: ${await filters.innerText()}`);
        await page.locator("main [role=dialog] button", { hasText: "As listed" }).click();
        await page.keyboard.press("Escape");
        if (!(await page.evaluate(() => document.activeElement?.hasAttribute("data-filters-button")))) throw new Error("focus not back on Filters after Esc");
        // More: the regions past the first five, in a popover; Esc gives
        // focus back.
        const more = page.locator("main [data-more]");
        await more.click();
        const taipei = page.locator("main [role=dialog] button", { hasText: /^Taiwan/ });
        await taipei.waitFor();
        await page.keyboard.press("Escape");
        if (!(await page.evaluate(() => document.activeElement?.hasAttribute("data-more")))) throw new Error("focus not back on More after Esc");
        await more.click();
        await taipei.click();
        await until(async () => (await shown.innerText()).startsWith("75 of"), "a region from More");
        await page.locator("main button", { hasText: "Clear filters" }).click();
        await until(async () => (await shown.count()) === 0, "cleared");
        const japan = page.locator("main [role=group] button", { hasText: /^Japan/ });
        const chip = await timed("region filter", () => japan.click(), async () => (await shown.innerText().catch(() => "")).startsWith("76 of"), 500);
        // Remembered on this device.
        await go("locations");
        await until(async () => (await shown.innerText()).startsWith("76 of"), "filter remembered after reload");
        if ((await japan.getAttribute("aria-pressed")) !== "true") throw new Error("the Japan chip is not pressed after reload");
        // Show in list: the filter keeps Tokyo 01; with US only it must clear it.
        await page.locator("main [role=group] button", { hasText: /^United States/ }).click();
        await until(async () => (await shown.innerText()).startsWith("76 of"), "US filter");
        await page.locator("main [data-locate]").click();
        await until(async () => (await shown.count()) === 0, "locate clears the filter");
        await until(
          async () => page.locator('main [data-line="Tokyo 01"]').evaluate((el) => {
            const r = el.getBoundingClientRect();
            return r.top >= 0 && r.bottom <= innerHeight;
          }),
          "the current line scrolled into view",
        );
        // Cards: the choice is remembered; the current line is marked; a
        // click switches lines; locate works there too.
        const cards = page.locator('main [role=group][aria-label="View"] button[aria-label="Cards"]');
        await cards.click();
        await page.locator("main [data-cards]").first().waitFor();
        await go("locations");
        await page.locator("main [data-cards]").first().waitFor();
        if ((await cards.getAttribute("aria-pressed")) !== "true") throw new Error("card view not remembered");
        if ((await page.locator('main [data-cards] [data-line="Tokyo 01"]').getAttribute("aria-current")) !== "true") throw new Error("the current card is not marked");
        await page.locator('main [data-cards] [data-line="US West"]').click();
        await until(async () => (await api("GET", "/v1/status")).groups.find((g) => g.name === "Proxy")?.selected === "US West", "a card click switches lines");
        // Opening the page scrolls to the current line, even far down.
        const far = names[names.length - 1];
        await api("POST", "/v1/groups/select", { group: "Proxy", member: far });
        await go("locations");
        await until(
          async () => page.locator(`main [data-line="${far}"]`).evaluate((el) => {
            const r = el.getBoundingClientRect();
            return r.top >= 0 && r.bottom <= innerHeight;
          }),
          "the current line shown on opening the page",
        );
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        // (The width checks below run in the card view.)
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        }
        console.log(`  lines: search ${search} ms, region filter ${chip} ms with ${total} lines`);
      } finally {
        await api("POST", "/v1/nodes/remove", { names });
        await page.evaluate(() => Object.keys(localStorage).filter((k) => k.startsWith("linker.loc.")).forEach((k) => localStorage.removeItem(k)));
      }
    });

    await step(page, problems, shots, "popovers stay inside the window and never widen the page (Lines, Requests, Policy groups; 1100 and 860)", async () => {
      // Eight regions, so every chip row has a "More" at its right end.
      const places = ["🇯🇵 Tokyo", "🇺🇸 Seattle", "🇭🇰 Hong Kong", "🇸🇬 Singapore", "🇩🇪 Frankfurt", "🇬🇧 London", "🇰🇷 Seoul", "🇹🇼 Taipei"];
      const names = Array.from({ length: 24 }, (_, i) => `${places[i % places.length]} W${String(i).padStart(2, "0")}`);
      await api("POST", "/v1/nodes/import", { text: lines(names, 23000) });
      // inside: the page and the main area do not scroll sideways and the
      // open panel lies within the window.
      const inside = () =>
        page.evaluate(() => {
          const out = [];
          const de = document.documentElement;
          if (de.scrollWidth > de.clientWidth + 1) out.push(`page ${de.scrollWidth} > ${de.clientWidth}`);
          for (const el of document.querySelectorAll("main, main *")) {
            const cs = getComputedStyle(el);
            if (["auto", "scroll"].includes(cs.overflowY) && el.scrollWidth > el.clientWidth + 1 && el.clientWidth > 200 && !el.closest("[role=dialog], [aria-hidden]"))
              out.push(`${el.tagName.toLowerCase()}.${String(el.className).split(" ").slice(0, 3).join(".")} ${el.scrollWidth} > ${el.clientWidth}`);
          }
          for (const d of document.querySelectorAll("main [role=dialog]")) {
            const r = d.getBoundingClientRect();
            if (r.left < 0 || r.right > de.clientWidth + 1 || r.top < 0 || r.bottom > innerHeight + 1) out.push(`panel at ${Math.round(r.left)}..${Math.round(r.right)} x ${Math.round(r.top)}..${Math.round(r.bottom)}`);
          }
          return out;
        });
      const check = async (where, open) => {
        await open();
        await page.locator("main [role=dialog]").first().waitFor();
        await sleep(100);
        const found = await inside();
        await page.keyboard.press("Escape");
        if (found.length) throw new Error(`${where}: ${found.join("; ")}`);
      };
      try {
        for (const width of [1100, 860]) {
          await page.setViewportSize({ width, height: 800 });
          await go("locations");
          await page.locator("main [data-line]").first().waitFor();
          await check(`Lines More ${width}`, () => page.locator("main [data-more]").first().click());
          await check(`Lines Filters ${width}`, () => page.locator("main [data-filters-button]").click());
          await go("requests");
          await check(`Requests Filters ${width}`, () => page.locator("main [data-filters-button]").click());
          await go("policies");
          const card = page.locator('main [data-group="Proxy"]');
          await card.waitFor();
          await check(`Policy group More ${width}`, () => card.locator("[data-more]").click());
          // The group's More is at the right edge of the window.
          const right = await card.locator("[data-more]").evaluate((el) => document.documentElement.clientWidth - el.getBoundingClientRect().right);
          if (right > 320) throw new Error(`the group's More is not near the right edge (${Math.round(right)}px from it)`);
        }
        // The group header says what is used in a quiet line, no pill; the
        // member's card carries the tag.
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        await go("policies");
        const head = page.locator('main [data-group="Proxy"] [data-group-current]');
        await until(async () => /^Using: Tokyo 01/.test(await head.innerText()), "the group's using line");
        if (await head.locator("span.rounded-full").count()) throw new Error("a pill in the group header");
        const member = page.locator('main [data-group="Proxy"] [data-member="Tokyo 01"]');
        // Waited for: a long group's members are drawn a frame after the header
        // (content-visibility), and have no innerText until then.
        await until(async () => (await member.innerText()).includes("Current"), "the current member's tag");
      } finally {
        await page.setViewportSize({ width: 1100, height: 800 });
        await api("POST", "/v1/nodes/remove", { names });
      }
    });

    await step(page, problems, shots, "Lines: the current subscription limits the lines in use, by keyboard; the way back; removing it goes back to every line", async () => {
      // A subscription served from here: two lines on a closed port.
      const body = lines(["🇯🇵 Sub JP 1", "🇯🇵 Sub JP 2"], 24000);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const subURL = `http://127.0.0.1:${srv.address().port}/sub`;
      const proxySel = async () => (await api("GET", "/v1/status")).groups.find((g) => g.name === "Proxy")?.selected;
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Sub", url: subURL, group: "Proxy", update: true });
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        await go("locations");
        const button = page.locator("main [data-lines-from-button]");
        await until(async () => (await button.innerText()).trim() === "Subscription: All", "the switch says All");
        // By keyboard: Enter opens it with focus inside.
        await button.focus();
        await page.keyboard.press("Enter");
        await until(async () => page.evaluate(() => !!document.activeElement?.closest("main [role=dialog]")), "focus in the switch");
        const options = page.locator("main [role=dialog] [role=radio]");
        if ((await options.count()) !== 3 || (await options.first().getAttribute("aria-checked")) !== "true") throw new Error(`options: ${await options.allInnerTexts()}`);
        await page.locator('main [role=dialog] [data-source="subscription:Smoke Sub"]').click();
        await until(async () => (await api("GET", "/v1/status")).lines_from === "subscription:Smoke Sub", "the source saved");
        // Tokyo 01 is not one of its lines: the line moved to one of them.
        if (!/^🇯🇵 Sub JP [12]$/.test(await proxySel())) throw new Error(`selected: ${await proxySel()}`);
        await until(async () => (await page.locator("main [data-line]").count()) === 2, "only its lines listed");
        const note = page.locator("main [data-lines-from]");
        if (!(await note.innerText()).includes("Using only the lines of Smoke Sub")) throw new Error(`note: ${await note.innerText()}`);
        if (!(await button.innerText()).includes("Smoke Sub")) throw new Error(`button: ${await button.innerText()}`);
        // The source filter has nothing to choose now.
        await page.locator("main [data-filters-button]").click();
        if (await page.locator("main [role=dialog]", { hasText: "Source" }).count()) throw new Error("source filter still shown");
        await page.keyboard.press("Escape");
        // Kept across reloads; the note's button goes back to every line.
        await go("locations");
        await note.waitFor();
        await note.getByRole("button", { name: "Use every line" }).click();
        await until(async () => !(await api("GET", "/v1/status")).lines_from && (await note.count()) === 0, "back to every line");
        // Removing the current subscription goes back to every line too.
        await api("POST", "/v1/lines/from", { source: "subscription:Smoke Sub" });
        await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Sub"] });
        if ((await api("GET", "/v1/status")).lines_from) throw new Error("lines_from kept after removal");
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        }
      } finally {
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Sub")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Sub"] });
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Tokyo 01" });
        srv.close();
        await page.setViewportSize({ width: 1100, height: 800 });
      }
    });

    await step(page, problems, shots, "Subscriptions: overrides are behind My changes; create one with a rule (preview first), list it, switch it off; Clash Verge Rev import dry run", async () => {
      const body = lines(["Ovr HK 1", "Ovr JP 1"], 25000);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const names = async () => (await api("GET", "/v1/overrides")).overrides.map((o) => o.name);
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Ovr", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        if ((await names()).length) throw new Error(`overrides before the test: ${await names()}`);
        await go("subscriptions");
        // No overrides: the buttons only, no card and no count.
        const card = page.locator("main .card", { hasText: "Smoke Ovr" });
        const link = card.locator("[data-overrides-link]");
        await link.waitFor();
        if ((await link.innerText()).trim() !== "My changes") throw new Error(`card link: ${await link.innerText()}`);
        // Copy link: the real address goes to the clipboard (fetched on click,
        // never shown); the toast warns it holds the access token.
        const subURL = `http://127.0.0.1:${srv.address().port}/sub`;
        await page.context().grantPermissions(["clipboard-read", "clipboard-write"], { origin: new URL(base).origin });
        await page.evaluate(() => navigator.clipboard.writeText(""));
        if (await card.getByText("/sub", { exact: false }).count()) throw new Error("the card shows the subscription's path");
        await card.getByRole("button", { name: "Copy link of Smoke Ovr" }).click();
        await page.getByText("Link copied. It contains the subscription's access token", { exact: false }).waitFor();
        if ((await page.evaluate(() => navigator.clipboard.readText())) !== subURL) throw new Error("the clipboard does not hold the subscription's full address");
        // The address is fetched on click, but the clipboard write must start
        // within the click: WebKit (the macOS app) refuses a write after an
        // await, so the app said "Could not copy the link" every time.
        // Chromium would allow a late write, so this checks the order: with
        // the address request held, the write is already under way; once it
        // answers, the clipboard holds the address. A failed request shows
        // its own error, not a copy failure.
        const secrets = (u) => u.pathname === "/v1/subscriptions" && u.searchParams.get("secrets") === "true";
        await page.evaluate(async () => {
          await navigator.clipboard.writeText("");
          window.__clipCalls = [];
          const c = navigator.clipboard;
          for (const fn of ["write", "writeText"]) {
            const orig = c[fn].bind(c);
            c[fn] = (...a) => (window.__clipCalls.push(fn), orig(...a));
          }
        });
        let callsWhileHeld;
        const holdSecrets = async (route) => {
          await sleep(800); // well past the click; the answer cannot have come
          callsWhileHeld = await page.evaluate(() => [...window.__clipCalls]);
          await route.continue();
        };
        await page.route(secrets, holdSecrets);
        try {
          await card.getByRole("button", { name: "Copy link of Smoke Ovr" }).click();
          await until(async () => (await page.evaluate(() => navigator.clipboard.readText())) === subURL, "the slow address on the clipboard");
          if (!callsWhileHeld?.includes("write")) throw new Error(`the clipboard write waited for the address (calls while held: ${JSON.stringify(callsWhileHeld)})`);
        } finally {
          await page.unroute(secrets, holdSecrets);
        }
        const failSecrets = (route) => route.fulfill({ status: 409, json: { error: "conflict", message: "Smoke: the profile is being changed", retryable: true } });
        await page.route(secrets, failSecrets);
        try {
          await card.getByRole("button", { name: "Copy link of Smoke Ovr" }).click();
          await page.locator("[data-toast=error]", { hasText: "Smoke: the profile is being changed" }).waitFor();
          if (await page.getByText("Could not copy the link").count()) throw new Error("a failed request reads as a copy failure");
        } finally {
          await page.unroute(secrets, failSecrets);
        }
        // That refused request is the point: the browser logs it.
        const rest = problems.filter((p) => !/status of 409 \(Conflict\)/.test(p));
        problems.length = 0;
        problems.push(...rest);
        // QR code: a warning first, the code only after a click, never the
        // address as text; closing the dialog drops it.
        await card.getByRole("button", { name: "Show QR code of Smoke Ovr" }).click();
        const qrd = page.locator("[data-sub-qr]");
        await qrd.getByText("contains the subscription's access token", { exact: false }).waitFor();
        if (await qrd.locator("svg title").count()) throw new Error("the QR code was drawn before the click");
        await qrd.getByRole("button", { name: "Show QR code", exact: true }).click();
        await qrd.locator("svg title", { hasText: "QR code: Smoke Ovr" }).waitFor({ state: "attached" });
        if ((await qrd.innerText()).includes("/sub")) throw new Error("the dialog shows the subscription's address as text");
        await page.getByRole("dialog").getByRole("button", { name: "Close", exact: true }).click();
        await qrd.waitFor({ state: "detached" });
        const all = page.locator(`main [data-overrides-scope="all"]`);
        if ((await all.innerText()).trim() !== "My changes to all subscriptions" || (await all.evaluate((e) => e.classList.contains("card")))) throw new Error("the all-subscriptions row is not a button outside a card");
        // Create one with a rule through the editor.
        await link.click();
        const dialog = page.getByRole("dialog");
        await dialog.getByText("No overrides yet.").waitFor();
        await dialog.getByRole("button", { name: "New override" }).click();
        await dialog.getByText("Before your rules").waitFor();
        if ((await dialog.locator("[data-scope]").innerText()).trim() !== "Smoke Ovr") throw new Error("scope is not fixed to the subscription");
        await dialog.getByPlaceholder("My fixes").fill("Smoke override");
        await dialog.getByRole("button", { name: "Add rule" }).first().click();
        await dialog.getByRole("button", { name: "Text", exact: true }).click();
        await dialog.locator("form textarea").fill("DOMAIN-SUFFIX,smoke-ovr.example,DIRECT");
        await dialog.getByText("Valid rule").waitFor();
        await dialog.locator("form").locator("..").getByRole("button", { name: "Add rule", exact: true }).click();
        await dialog.locator('[data-rule="prepend"]', { hasText: "smoke-ovr.example" }).waitFor();
        if (await dialog.getByRole("button", { name: "Save", exact: true }).count()) throw new Error("Save offered before a preview");
        await dialog.getByRole("button", { name: "Preview", exact: true }).click();
        const preview = dialog.locator("[data-preview]");
        await preview.getByText("DOMAIN-SUFFIX,smoke-ovr.example,DIRECT", { exact: false }).waitFor();
        if ((await names()).length) throw new Error("the preview saved");
        await dialog.getByRole("button", { name: "Save", exact: true }).click();
        await until(async () => (await names()).includes("Smoke override"), "the override saved");
        await page.getByRole("button", { name: "Undo" }).waitFor();
        await dialog.locator('[data-override="Smoke override"]').waitFor();
        await until(async () => (await link.innerText()).trim() === "My changes · 1 override", "the card counts it");
        // Switch it off.
        await dialog.getByRole("switch", { name: "Override Smoke override on or off" }).click();
        await until(async () => (await api("GET", "/v1/overrides")).overrides.find((o) => o.name === "Smoke override")?.enabled === false, "switched off");
        await until(async () => (await link.innerText()).includes("1 off"), "the card says it is off");
        // Switching on an override with a security change previews it first.
        await api("POST", "/v1/overrides/set", { override: { name: "Smoke lax", scope: "subscription:Smoke Ovr", enabled: false, nodes: { add: [{ name: "Smoke lax node", type: "trojan", server: "lax.example", port: 443, password: "smoke-pw", tls: { enabled: true, insecure: true } }] } } });
        await dialog.locator('[data-override="Smoke lax"]').waitFor();
        await dialog.getByRole("switch", { name: "Override Smoke lax on or off" }).click();
        const ask = dialog.locator("[data-enable-preview]");
        await ask.getByText("Security change", { exact: true }).waitFor();
        if ((await api("GET", "/v1/overrides")).overrides.find((o) => o.name === "Smoke lax")?.enabled !== false) throw new Error("switched on before the security change was confirmed");
        await ask.getByRole("button", { name: "Switch on", exact: true }).click();
        await until(async () => (await api("GET", "/v1/overrides")).overrides.find((o) => o.name === "Smoke lax")?.enabled !== false, "switched on after confirming");
        // Clash Verge Rev import: a dry run lists the change and what is skipped.
        await dialog.getByRole("button", { name: "Import from Clash Verge Rev" }).click();
        const cvr = page.getByRole("dialog");
        await cvr.getByLabel("Override file").fill("prepend:\n  - DOMAIN-SUFFIX,cvr-smoke.example,DIRECT\n  - MATCH,DIRECT\n");
        await cvr.getByRole("button", { name: "Preview", exact: true }).click();
        const res = cvr.locator("[data-cvr-preview]");
        await res.getByText("cvr-smoke.example", { exact: false }).waitFor();
        await res.getByText("Not imported").waitFor();
        if ((await names()).includes("cvr")) throw new Error("the CVR dry run saved");
        const found = await overflow(page);
        if (found.length) throw new Error(found.join("; "));
        await cvr.getByRole("button", { name: "Close", exact: true }).click();
        await page.getByRole("dialog").getByRole("button", { name: "Close", exact: true }).click();
      } finally {
        for (const n of await names()) await api("POST", "/v1/overrides/remove", { name: n });
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Ovr")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Ovr"] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Subscriptions: renaming one in its edit dialog lists what follows (group, lines setting) and saves it all at once", async () => {
      const body = lines(["Ren HK 1", "Ren JP 1"], 25200);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const has = async (n) => (await api("GET", "/v1/subscriptions")).some((x) => x.name === n);
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Ren", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await api("POST", "/v1/lines/from", { source: "subscription:Smoke Ren" });
        await go("subscriptions");
        await page.getByRole("button", { name: "Edit Smoke Ren" }).click();
        const dialog = page.locator("[role=dialog]", { hasText: "Edit Smoke Ren" });
        const field = dialog.locator("[data-sub-name]");
        await field.fill("Smoke Renamed");
        const follows = dialog.locator("[data-sub-follows]");
        await follows.waitFor();
        await until(async () => /Proxy/.test(await follows.textContent()) && /lines_from/.test(await follows.textContent()), "the group and the lines setting listed");
        // A dry run: nothing changed yet.
        if (!(await has("Smoke Ren"))) throw new Error("renamed before Save");
        await dialog.screenshot({ path: path.join(shots, "subscription-rename.png") });
        await dialog.getByRole("button", { name: "Save", exact: true }).click();
        await until(async () => (await has("Smoke Renamed")) && !(await has("Smoke Ren")), "renamed");
        if ((await api("GET", "/v1/status")).lines_from !== "subscription:Smoke Renamed") throw new Error("lines_from did not follow");
        await page.locator("main", { hasText: "Smoke Renamed" }).waitFor();
        // A taken name is refused in the dialog before saving.
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Taken", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await go("subscriptions");
        await page.getByRole("button", { name: "Edit Smoke Renamed" }).click();
        const again = page.locator("[role=dialog]", { hasText: "Edit Smoke Renamed" });
        await again.locator("[data-sub-name]").fill("Smoke Taken");
        await again.getByText("already named").waitFor();
        if (!(await again.getByRole("button", { name: "Save", exact: true }).isDisabled())) throw new Error("Save enabled with a taken name");
        await page.keyboard.press("Escape");
        // The dry run's 409 is the expected answer, not a problem.
        const rest = problems.filter((p) => !/status of 409/.test(p));
        problems.length = 0;
        problems.push(...rest);
      } finally {
        await api("POST", "/v1/lines/from", { source: "" }).catch(() => {});
        for (const n of ["Smoke Ren", "Smoke Renamed", "Smoke Taken"]) if (await has(n)) await api("POST", "/v1/subscriptions/remove", { names: [n] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Subscriptions: a User-Agent set in the edit dialog is sent on the next download; emptying it goes back to Linker's", async () => {
      const body = lines(["UA HK 1"], 25400);
      const seen = [];
      const srv = http.createServer((req, res) => (seen.push(req.headers["user-agent"]), res.end(body)));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const sub = async () => (await api("GET", "/v1/subscriptions")).find((x) => x.name === "Smoke UA");
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke UA", url: `http://127.0.0.1:${srv.address().port}/sub`, update: true });
        if (!/^Linker\//.test(seen.at(-1) || "")) throw new Error(`added with ${seen.at(-1)}`);
        await go("subscriptions");
        await page.getByRole("button", { name: "Edit Smoke UA" }).click();
        const dialog = page.locator("[role=dialog]", { hasText: "Edit Smoke UA" });
        const field = dialog.locator("[data-sub-ua]");
        await field.waitFor();
        if ((await field.inputValue()) !== "" || (await field.getAttribute("placeholder")) !== "leave empty for Linker's own") throw new Error("the field is not empty with its hint");
        await field.fill("clash-verge/v2.6.0");
        const n = seen.length;
        await dialog.getByRole("button", { name: "Save", exact: true }).click();
        await until(async () => (await sub())?.user_agent === "clash-verge/v2.6.0", "saved");
        // Saving a new User-Agent downloads the subscription with it.
        await until(async () => seen.length > n && seen.at(-1) === "clash-verge/v2.6.0", "downloaded with the new User-Agent");
        // For review by eye: the dialog with a User-Agent, light and dark,
        // both widths; nothing scrolls sideways.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `subscription user agent ${theme} ${width}`);
            try {
              await shot.page.evaluate(() => (location.hash = "subscriptions"));
              await shot.page.reload();
              await shot.page.getByRole("button", { name: "Edit Smoke UA" }).click();
              const d = shot.page.locator("[role=dialog]", { hasText: "Edit Smoke UA" });
              await d.locator("[data-sub-ua]").waitFor();
              await sleep(300);
              if ((await d.locator("[data-sub-ua]").inputValue()) !== "clash-verge/v2.6.0") throw new Error("the dialog does not show the saved User-Agent");
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`${theme} ${width}px: ${found.join("; ")}`);
              await shot.page.screenshot({ path: path.join(shots, `subscription-user-agent-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
        // Emptied: Linker's own again.
        await page.getByRole("button", { name: "Edit Smoke UA" }).click();
        await field.fill("");
        await dialog.getByRole("button", { name: "Save", exact: true }).click();
        await until(async () => !(await sub())?.user_agent, "cleared");
        await until(async () => /^Linker\//.test(seen.at(-1) || ""), "downloaded with Linker's own again");
      } finally {
        if (await sub()) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke UA"] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Subscriptions: Add tries other clients' User-Agents; when none works the folded User-Agent field opens, and one typed there is sent and kept", async () => {
      const body = lines(["Panel HK 1"], 25500);
      const page404 = "<!DOCTYPE html><html><body>unsupported client</body></html>";
      // One panel answers clash-verge; the other only the client it names.
      const seen = [];
      const srv = http.createServer((req, res) => {
        const ua = req.headers["user-agent"] || "";
        seen.push(`${req.url} ${ua}`);
        const ok = req.url === "/verge" ? ua.startsWith("clash-verge/") : ua === "PanelClient/3";
        if (ok) return res.end(body);
        res.setHeader("Content-Type", "text/html");
        res.end(page404);
      });
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const at = (p) => `http://127.0.0.1:${srv.address().port}${p}`;
      const sub = async (n) => (await api("GET", "/v1/subscriptions")).find((x) => x.name === n);
      const open = async (pg, fresh) => {
        await pg.evaluate(() => (location.hash = "subscriptions"));
        if (fresh) await pg.reload();
        await pg.getByRole("button", { name: "Add", exact: true }).click();
        const d = pg.locator("[role=dialog]", { hasText: "Add subscription" });
        await d.locator("[data-sub-add-more]").waitFor();
        return d;
      };
      try {
        await go("subscriptions");
        // Fallback: clash-verge gets it, and is kept.
        let dialog = await open(page);
        if (await dialog.locator("[data-sub-add-more]").evaluate((e) => e.open)) throw new Error("the User-Agent fold starts open");
        await dialog.getByPlaceholder("https://…").fill(at("/verge"));
        await dialog.locator("input").nth(1).fill("Smoke Verge");
        await dialog.getByRole("button", { name: "Add and update" }).click();
        await until(async () => (await sub("Smoke Verge"))?.user_agent === "clash-verge/v2.0.0", "added with clash-verge kept");
        // Nothing works: the error, and the fold opens on its own.
        dialog = await open(page);
        await dialog.getByPlaceholder("https://…").fill(at("/own"));
        await dialog.locator("input").nth(1).fill("Smoke Panel");
        await dialog.getByRole("button", { name: "Add and update" }).click();
        await until(async () => dialog.locator("[data-sub-add-more]").evaluate((e) => e.open), "the User-Agent fold opened after the failure");
        await page.getByText("That address answered with a web page").first().waitFor();
        await sleep(300);
        await page.screenshot({ path: path.join(shots, "add-subscription-user-agent-after-failure.png") });
        await dialog.locator("[data-sub-add-ua]").fill("PanelClient/3");
        await dialog.getByRole("button", { name: "Add and update" }).click();
        await until(async () => (await sub("Smoke Panel"))?.user_agent === "PanelClient/3", "added with the typed User-Agent");
        // The first Add's 503 (not a subscription) is the expected answer.
        const rest = problems.filter((p) => !/status of 503|HTTP 503: POST \/v1\/subscriptions\/add/.test(p));
        problems.length = 0;
        problems.push(...rest);
        // For review by eye: the dialog with the fold open, light and
        // dark, both widths; nothing scrolls sideways.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `add subscription user agent ${theme} ${width}`);
            try {
              const d = await open(shot.page, true);
              await d.getByPlaceholder("https://…").fill("https://panel.example.com:8443/api/v1/client/subscribe");
              await d.locator("[data-sub-add-more] summary").click();
              await d.locator("[data-sub-add-ua]").fill("clash-verge/v2.0.0");
              await sleep(300);
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`${theme} ${width}px: ${found.join("; ")}`);
              await shot.page.screenshot({ path: path.join(shots, `add-subscription-user-agent-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
      } finally {
        for (const n of ["Smoke Verge", "Smoke Panel"]) if (await sub(n)) await api("POST", "/v1/subscriptions/remove", { names: [n] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Subscriptions: Update via, in Add's More options and the edit dialog; System proxy without one to use updates automatically and says why", async () => {
      const body = lines(["Via HK 1"], 25600);
      let hits = 0;
      const srv = http.createServer((_, res) => (hits++, res.end(body)));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const sub = async () => (await api("GET", "/v1/subscriptions")).find((x) => x.name === "Smoke Via");
      const notes = ["Last update went automatically", "上次按自动更新了"];
      try {
        // Added from the dialog, with System proxy picked under More options.
        await go("subscriptions");
        await page.getByRole("button", { name: "Add", exact: true }).click();
        let dialog = page.locator("[role=dialog]", { hasText: "Add subscription" });
        await dialog.getByPlaceholder("https://…").fill(`http://127.0.0.1:${srv.address().port}/sub`);
        await dialog.locator("input").nth(1).fill("Smoke Via");
        await dialog.locator("[data-sub-add-more] summary").click();
        const pick = dialog.locator("[data-sub-add-via]");
        if ((await pick.inputValue()) !== "") throw new Error("Update via does not start on Automatic");
        await pick.selectOption("system_proxy");
        await dialog.getByRole("button", { name: "Add and update" }).click();
        await until(async () => (await sub())?.update_via === "system_proxy", "added with update_via system_proxy");
        // This test machine has no system proxy Linker could use: it
        // updated automatically (directly), and says why.
        const added = await sub();
        if (!added.update_via_note || hits < 1) throw new Error(`no note after an automatic update: ${JSON.stringify(added)}`);
        await page.getByRole("button", { name: "Edit Smoke Via" }).click();
        dialog = page.locator("[role=dialog]", { hasText: "Edit Smoke Via" });
        await dialog.locator("[data-sub-via]").waitFor();
        if ((await dialog.locator("[data-sub-via]").inputValue()) !== "system_proxy") throw new Error("the edit dialog does not show System proxy");
        const note = await dialog.locator("[data-sub-via-note]").innerText();
        if (!notes.some((n) => note.startsWith(n))) throw new Error(`note: ${note}`);
        // For review by eye: both dialogs, English and Chinese, light and
        // dark, both widths; nothing scrolls sideways.
        for (const lang of ["en", "zh"])
          for (const theme of THEMES)
            for (const width of WIDTHS) {
              const shot = await newPage(browser, base, theme, width, () => `update via ${lang} ${theme} ${width}`);
              try {
                await shot.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
                await shot.page.evaluate(() => (location.hash = "subscriptions"));
                await shot.page.reload();
                const edit = lang === "en" ? "Edit Smoke Via" : "编辑 Smoke Via";
                await shot.page.getByRole("button", { name: edit }).click();
                const d = shot.page.locator("[role=dialog]").last();
                await d.locator("[data-sub-via-note]").waitFor();
                await sleep(300);
                let found = await overflow(shot.page);
                if (found.length) throw new Error(`edit ${lang} ${theme} ${width}px: ${found.join("; ")}`);
                await shot.page.screenshot({ path: path.join(shots, `subscription-update-via-${lang}-${theme}-${width}.png`) });
                await shot.page.keyboard.press("Escape");
                await shot.page.locator("[role=dialog]").waitFor({ state: "detached" });
                await shot.page.getByRole("button", { name: lang === "en" ? "Add" : "添加", exact: true }).click();
                const a = shot.page.locator("[role=dialog]").last();
                await a.getByPlaceholder("https://…").fill("https://panel.example.com:8443/api/v1/client/subscribe");
                await a.locator("[data-sub-add-more] summary").click();
                await a.locator("[data-sub-add-via]").selectOption("system_proxy");
                await sleep(300);
                found = await overflow(shot.page);
                if (found.length) throw new Error(`add ${lang} ${theme} ${width}px: ${found.join("; ")}`);
                await shot.page.screenshot({ path: path.join(shots, `add-subscription-update-via-${lang}-${theme}-${width}.png`) });
              } finally {
                await shot.ctx.close();
              }
            }
        // Back to Automatic in the edit dialog: saved, and no note. A new
        // way to update downloads the subscription again after the save:
        // wait for that download, or removing it below races the request.
        const before = hits;
        await dialog.locator("[data-sub-via]").selectOption("");
        await dialog.getByRole("button", { name: "Save", exact: true }).click();
        await until(async () => { const x = await sub(); return x && !x.update_via && !x.update_via_note; }, "back to automatic");
        await until(async () => hits > before, "downloaded again after the new way to update");
        await dialog.waitFor({ state: "detached" });
        await until(async () => !(await page.locator("main .animate-spin").count()), "the update after saving finished");
      } finally {
        if (await sub()) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Via"] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Overrides elsewhere: Lines and Policy groups tag added and changed nodes; Rules lists override rules read only in place, struck-through deletions; Edit opens the override", async () => {
      const body = lines(["Mark HK 1", "Mark JP 1"], 25100);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Marks", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await api("POST", "/v1/overrides/set", {
          override: {
            name: "Smoke marks",
            scope: "subscription:Smoke Marks",
            nodes: { patch: [{ match: "Mark HK", via: "US West" }], add: [{ name: "Smoke added", type: "trojan", server: "added.example", port: 443, password: "smoke-pw" }] },
            rules: { prepend: ["DOMAIN-SUFFIX,smoke-mark.example,DIRECT"], delete: ["PROCESS-NAME,Telegram,Proxy"] },
          },
        });
        const nodes = (await api("GET", "/v1/nodes")).nodes;
        const hk = nodes.find((n) => n.name.includes("Mark HK 1"));
        if (nodes.find((n) => n.name === "Smoke added")?.added_by !== "Smoke marks" || hk?.changed_by?.[0]?.override !== "Smoke marks" || hk.changed_by[0].fields.join() !== "via") throw new Error(`nodes api: ${JSON.stringify(nodes.map((n) => [n.name, n.added_by, n.changed_by]))}`);

        // Lines: quiet tags on the added and the changed line; the tag
        // opens the override, not the line.
        await go("locations");
        const added = page.locator('main [data-line="Smoke added"] [data-override-mark]');
        await added.waitFor();
        // textContent: a section off screen is not rendered
        // (content-visibility) and has no innerText.
        if ((await added.textContent()).trim() !== "Added by override Smoke marks") throw new Error(`added tag: ${await added.textContent()}`);
        const changed = page.locator('main [data-line*="Mark HK 1"] [data-override-mark]');
        if ((await changed.textContent()).trim() !== "Changed by override Smoke marks") throw new Error(`changed tag: ${await changed.textContent()}`);
        if ((await changed.getAttribute("title")) !== "Override Smoke marks changes: via") throw new Error(`changed title: ${await changed.getAttribute("title")}`);
        if (await page.locator('main [data-line*="Mark JP 1"] [data-override-mark]').count()) throw new Error("a line no override touched is tagged");
        const before = (await api("GET", "/v1/groups")).find?.((g) => g.name === "Proxy")?.selected;
        await changed.click();
        const editor = page.getByRole("dialog", { name: "Override Smoke marks" });
        await editor.waitFor();
        const after = (await api("GET", "/v1/groups")).find?.((g) => g.name === "Proxy")?.selected;
        if (before !== after) throw new Error("clicking the tag picked the line");
        await editor.getByRole("button", { name: "Close", exact: true }).click();
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`Lines ${width}px: ${found.join("; ")}`);
        }
        await page.setViewportSize({ width: 1100, height: 800 });

        // Policy groups: the same tags in All nodes; no Remove for a node
        // an override added (it is not in the profile's proxies).
        await go("policies");
        const row = page.locator("main tr", { hasText: "Smoke added" });
        await row.locator("[data-override-mark]", { hasText: "Added by override Smoke marks" }).waitFor();
        if (await row.getByRole("button", { name: "Delete Smoke added" }).count()) throw new Error("Remove offered for a node an override added");

        // Rules: the override's rule in its place (after the device rule,
        // before your own), read only; the rule it deletes struck through.
        await go("rules");
        const orow = page.locator('main [data-override-rule="Smoke marks"]');
        await orow.waitFor();
        if (!(await orow.innerText()).includes("smoke-mark.example") || !(await orow.innerText()).includes("From override Smoke marks")) throw new Error(`override row: ${await orow.innerText()}`);
        const order = await page.locator("main tbody tr").evaluateAll((rs) => rs.map((r) => (r.dataset.overrideRule ? "O" : r.innerText.includes("192.0.2.23") ? "D" : r.innerText.includes("Telegram") ? "T" : r.innerText.includes("example.com") ? "E" : "")).filter(Boolean).join(""));
        if (order !== "DTOE" && order !== "DOTE") throw new Error(`order: ${order}`);
        await orow.hover();
        const controls = await orow.locator("button").evaluateAll((bs) => bs.map((b) => b.getAttribute("aria-label")));
        if (controls.length !== 1 || controls[0] !== "Open override Smoke marks") throw new Error(`override row controls: ${controls}`);
        if (await orow.getAttribute("draggable")) throw new Error("override row draggable");
        const gone = page.locator('main tr[data-removed-by="Smoke marks"]');
        await gone.getByText("Removed by override Smoke marks").waitFor();
        if (!(await gone.locator(".line-through").count())) throw new Error("deleted rule not struck through");
        // Own rules keep their numbers: the endpoints count only them.
        const own = (await api("GET", "/v1/rules")).rules;
        if (own.some((r) => r.line.includes("smoke-mark.example")) || own.find((r) => r.line.startsWith("PROCESS-NAME,Telegram"))?.removed_by !== "Smoke marks") throw new Error("rules list");
        await orow.locator("[data-override-edit]", { hasText: "Edit" }).click();
        const ed = page.getByRole("dialog", { name: "Override Smoke marks" });
        await ed.waitFor();
        await ed.locator('[data-rule="prepend"]', { hasText: "smoke-mark.example" }).waitFor();
        await ed.getByRole("button", { name: "Close", exact: true }).click();
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`Rules ${width}px: ${found.join("; ")}`);
        }
      } finally {
        await page.setViewportSize({ width: 1100, height: 800 });
        if ((await api("GET", "/v1/overrides")).overrides.some((o) => o.name === "Smoke marks")) await api("POST", "/v1/overrides/remove", { name: "Smoke marks" });
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Marks")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Marks"] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Policy groups: long node, subscription, server and override names are cut in All nodes; Via and the buttons stay in the card (1100, 1001 and 860)", async () => {
      const longNode = "Smoke Long 🇯🇵 Tokyo Premium IEPL Dedicated Line 01 | Streaming | 10x traffic | Expires 2027-12-31";
      const longSub = "Smoke Long Subscription With A Name Nobody Would Type By Hand But A Panel Sends Anyway";
      const longOvr = "Smoke-long-override-with-a-name-much-longer-than-its-tag";
      const longServer = "a-very-long-host-name-for-one-node.region-number-one.some-provider.example";
      const srv = http.createServer((_, res) => res.end(lines([longNode, "Smoke Cut JP"], 25300)));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      // Each row's parts against the card: what is cut off or covered.
      const rows = (pg) =>
        pg.locator("main [data-all-nodes]").evaluate((card) => {
          const c = card.getBoundingClientRect();
          return [...card.querySelectorAll("tr")].map((tr) => {
            const cells = [...tr.cells].filter((td) => td.offsetWidth);
            const parts = [...tr.querySelectorAll("select, button, [data-text]")].filter((e) => e.offsetWidth);
            const via = tr.querySelector("select");
            const texts = [...tr.querySelectorAll("[data-text]")].filter((e) => e.offsetWidth);
            return {
              name: texts[0].dataset.text,
              title: texts[0].title,
              height: tr.offsetHeight,
              via: via.offsetWidth,
              share: !!tr.querySelector('button[aria-label^="Share"], button[aria-label^="分享"]'),
              out: parts.filter((e) => e.getBoundingClientRect().right > c.right + 0.5 || e.getBoundingClientRect().left < c.left).map((e) => e.getAttribute("aria-label") || e.textContent),
              over: parts.filter((e) => e.getBoundingClientRect().right > e.closest("td").getBoundingClientRect().right + 0.5).map((e) => e.getAttribute("aria-label") || e.textContent),
              cut: texts.filter((e) => e.querySelector(".truncate").scrollWidth > e.querySelector(".truncate").clientWidth).map((e) => e.dataset.text),
              cells: cells.map((td) => td.offsetWidth),
            };
          });
        });
      try {
        await go("policies");
        await page.locator("main [data-all-nodes] tr").first().waitFor();
        const short = (await rows(page)).filter((r) => r.cut.length);
        if (short.length) throw new Error(`cut with room to spare: ${JSON.stringify(short)}`);
        await api("POST", "/v1/subscriptions/add", { name: longSub, url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await api("POST", "/v1/overrides/set", {
          override: {
            name: longOvr,
            scope: `subscription:${longSub}`,
            nodes: { patch: [{ match: "Smoke Cut JP", via: "US West" }], add: [{ name: "Smoke far host", type: "trojan", server: longServer, port: 443, password: "smoke-pw" }] },
          },
        });
        for (const theme of THEMES)
          for (const lang of ["en", "zh", "zh-TW"]) {
            const own = await newPage(browser, base, theme, 1100, () => `all nodes ${theme} ${lang}`);
            try {
              await own.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
              await own.page.evaluate(() => (location.hash = "policies"));
              await own.page.reload();
              const card = own.page.locator("main [data-all-nodes]");
              await card.locator('tr:has(td:first-child [data-text*="Smoke Long"])').waitFor({ timeout: 10000 });
              for (const width of [1100, 1001, 860]) {
                await own.page.setViewportSize({ width, height: 800 });
                await sleep(150);
                const at = `${width}px ${theme} ${lang}`;
                // Pointed at, a Via menu lists every node and grows to its
                // widest: the least room the other columns get.
                const menu = card.locator('tr:has([data-text="Smoke far host"])').locator("select");
                await menu.scrollIntoViewIfNeeded();
                await menu.hover();
                await until(async () => (await menu.locator("option").count()) > 2, "the Via menu's choices listed");
                const all = await rows(own.page);
                if (all.find((r) => r.name === "Smoke far host").via < 170) throw new Error(`${at}: the Via menu did not grow to its full width`);
                for (const r of all) {
                  if (r.out.length || r.over.length) throw new Error(`${at}: ${r.name}: out of the card: ${r.out.join(", ")}; out of the cell: ${r.over.join(", ")}`);
                  if (!r.share) throw new Error(`${at}: ${r.name}: no share button`);
                  if (r.title !== r.name) throw new Error(`${at}: title ${r.title}`);
                }
                const long = all.find((r) => r.name.includes("Smoke Long"));
                if (!long || !long.cut.includes(long.name) || !long.cut.some((x) => x.includes(longSub))) throw new Error(`${at}: not cut: ${JSON.stringify(long)}`);
                const tokyo = all.find((r) => r.name === "Tokyo 01");
                if (tokyo.cut.includes("Tokyo 01")) throw new Error(`${at}: a short name is cut for a long one`);
                const found = await overflow(own.page);
                if (found.length) throw new Error(`${at}: ${found.join("; ")}`);
                // For review by eye, with one row's buttons showing.
                const row = card.locator('tr:has(td:first-child [data-text*="Smoke Long"])');
                await row.scrollIntoViewIfNeeded();
                await row.hover();
                await own.page.screenshot({ path: path.join(shots, `all-nodes-long-${width}-${lang}-${theme}.png`) });
              }
            } finally {
              await own.ctx.close();
            }
          }
      } finally {
        if ((await api("GET", "/v1/overrides")).overrides.some((o) => o.name === longOvr)) await api("POST", "/v1/overrides/remove", { name: longOvr });
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === longSub)) await api("POST", "/v1/subscriptions/remove", { names: [longSub] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Home, connected: the dot pulses a few times, then nothing on the page keeps moving", async () => {
      const own = await newPage(browser, base, "light", 1100, () => "home at rest");
      try {
        const moving = () => own.page.evaluate(() => document.getAnimations().map((a) => a.animationName || "transition"));
        await own.page.locator(".on-ring").waitFor({ state: "attached", timeout: 10000 });
        if (!(await moving()).includes("on-ring")) throw new Error("the dot does not pulse when Home opens");
        await sleep(4000);
        const left = await moving();
        if (left.length) throw new Error(`still moving: ${left.join(", ")}`);
      } finally {
        await own.ctx.close();
      }
    });

    // The desktop app (Wails) holds back what it sends to the window until
    // the page says it listens: without that, the tray menu, notifications
    // and linker:// links raise an open window but never change its page.
    await step(page, problems, shots, "Desktop app: the page says it listens, once, and then opens the page it is asked for", async () => {
      for (const kind of ["webkit", "webview2"]) {
        const ctx = await browser.newContext({ viewport: { width: 1100, height: 800 } });
        try {
          await ctx.addInitScript((k) => {
            window.told = [];
            const postMessage = (m) => {
              window.told.push(m);
              window.dispatchEvent(new CustomEvent("linker-go", { detail: "rules" })); // what the app was holding back
            };
            if (k === "webkit") window.webkit = { messageHandlers: { external: { postMessage } } };
            else (window.chrome ??= {}).webview = { postMessage };
          }, kind);
          const pg = await ctx.newPage();
          await pg.goto(`${base}/#home`);
          await pg.waitForFunction(() => location.hash === "#rules", null, { timeout: 10000 });
          const told = await pg.evaluate(() => window.told);
          if (told.join() !== "wails:runtime:ready") throw new Error(`${kind}: told the app ${JSON.stringify(told)}`);
        } finally {
          await ctx.close();
        }
      }
    });

    await step(page, problems, shots, "Page switches: no loader for a quick answer or a page seen before, a skeleton when it is slow, still with reduced motion", async () => {
      const nav = (pg, id) => pg.evaluate((d) => window.dispatchEvent(new CustomEvent("linker-go", { detail: d })), id);
      const slow = (ms) => async (route) => {
        await sleep(ms);
        await route.continue().catch(() => {});
      };
      const own = await newPage(browser, base, "light", 1100, () => "page switches");
      const pg = own.page;
      try {
        await pg.locator("main [data-line-card]").waitFor({ timeout: 10000 });
        // Every skeleton that ever shows is counted, however short.
        await pg.evaluate(() => {
          window.__skeletons = 0;
          new MutationObserver((ms) => {
            for (const m of ms) for (const n of m.addedNodes) if (n.nodeType === 1 && (n.matches("[data-skeleton]") || n.querySelector("[data-skeleton]"))) window.__skeletons++;
          }).observe(document.body, { childList: true, subtree: true });
        });
        const all = ["locations", "settings", "home", "apps", "sites", "devices", "requests", "stats", "rules", "subscriptions", "logs", "backups", "home"];
        // First visits; an answer slower than the wait may show one, here on a busy machine.
        for (const id of all) {
          await nav(pg, id);
          await sleep(500);
        }
        // Seen before: with every answer slow, each page still shows its
        // content in its first frames, and no loader.
        await pg.route(/\/v1\/(settings|apps|sites|lan|devices|requests|stats|rules|subscriptions|logs|nodes|profile\/backups)/, slow(900));
        await pg.evaluate(() => (window.__skeletons = 0));
        const has = { locations: "[data-line]", settings: "[data-find-row]", home: "[data-line-card]", rules: "table", backups: "[data-autobackup]" };
        for (const id of all) {
          await nav(pg, id);
          await sleep(120);
          if (has[id] && !(await pg.locator(`main ${has[id]}`).count())) throw new Error(`${id}: opened again without its content`);
          await sleep(300);
        }
        const n = await pg.evaluate(() => window.__skeletons);
        if (n) throw new Error(`${n} loaders on pages seen before`);
      } finally {
        await own.ctx.close();
      }
      // The first start with a slow Linker: Home and Lines, light and dark.
      for (const theme of THEMES)
        for (const [id, shape] of [["home", "home"], ["locations", "list"]]) {
          const shot = await newPage(browser, base, theme, 1100, () => `skeleton ${id} ${theme}`);
          try {
            await shot.page.route("**/v1/status", slow(2500));
            await shot.page.evaluate((h) => (location.hash = h), id);
            await shot.page.reload();
            await shot.page.waitForSelector("main");
            if (await shot.page.locator("[data-skeleton]").count()) throw new Error(`${id}: a skeleton at once`);
            const sk = shot.page.locator(`main [data-skeleton="${shape}"]`);
            await sk.waitFor({ timeout: 2000 });
            if ((await sk.getByRole("status").innerText()) !== "Loading…") throw new Error(`${id}: nothing for screen readers`);
            await sleep(700);
            const wide = await overflow(shot.page);
            if (wide.length) throw new Error(`${id}: ${wide.join("; ")}`);
            await shot.page.screenshot({ path: path.join(shots, `skeleton-${id}-${theme}.png`) });
            const light = () => shot.page.evaluate(() => [getComputedStyle(document.querySelector(".bone"), "::after").animationName, getComputedStyle(document.querySelector(".page-in")).animationName].join());
            if ((await light()) !== "bone-light,page-in") throw new Error(`motion: ${await light()}`);
            await shot.page.emulateMedia({ reducedMotion: "reduce" });
            if ((await light()) !== "none,none") throw new Error(`reduced motion: ${await light()}`);
            await sk.waitFor({ state: "detached", timeout: 8000 });
          } finally {
            await shot.ctx.close();
          }
        }
    });

    await step(page, problems, shots, "Lines: while Linker is off, Test speed and Check services say why on hover, focus and tap, and do nothing", async () => {
      const words = {
        en: ["Turn Linker on to test speed.", "Turn Linker on to check services."],
        zh: ["请先开启 Linker 再测速。", "请先开启 Linker 再检测服务。"],
        "zh-TW": ["請先開啟 Linker 再測速。", "請先開啟 Linker 再檢測服務。"],
      };
      for (const [theme, width, lang] of [["light", 1100, "en"], ["dark", 1100, "zh"], ["light", 860, "zh-TW"], ["dark", 860, "en"]]) {
        const where = `${theme} ${width} ${lang}`;
        const own = await newPage(browser, base, theme, width, () => `Linker off ${where}`);
        const p = own.page;
        try {
          let running = false;
          const asked = [];
          await p.route("**/v1/status", async (r) => {
            const res = await r.fetch();
            await r.fulfill({ response: res, json: { ...(await res.json()), running } });
          });
          p.on("request", (r) => r.method() === "POST" && /\/v1\/(test|unlock\/check)$/.test(new URL(r.url()).pathname) && asked.push(r.url()));
          await p.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
          await p.evaluate(() => (location.hash = "locations"));
          await p.reload();
          for (const [i, sel] of ["[data-test-lines]", "[data-unlock-check]"].entries()) {
            const button = p.locator(`main ${sel}`);
            await p.locator(`main ${sel}[aria-disabled="true"]`).waitFor({ timeout: 10000 });
            const note = p.getByRole("tooltip").filter({ hasText: words[lang][i] });
            const shown = async (how) => {
              await note.waitFor({ timeout: 3000 }).catch(() => {
                throw new Error(`${where} ${sel}: no reason on ${how}`);
              });
              const r = await note.boundingBox();
              const area = await p.locator("main").boundingBox();
              if (r.x < area.x || r.x + r.width > width) throw new Error(`${where} ${sel}: the note is cut off (${Math.round(r.x)}..${Math.round(r.x + r.width)}, page ${Math.round(area.x)}..${width})`);
            };
            const gone = () => note.waitFor({ state: "hidden", timeout: 3000 });
            const box = await button.boundingBox();
            await button.hover();
            await shown("hover");
            if (i === 0) await p.screenshot({ path: path.join(shots, `lines-off-reason-${lang}-${theme}-${width}.png`) });
            await p.mouse.move(5, 5);
            await gone();
            await button.focus();
            await shown("focus");
            if ((await button.evaluate((el) => document.getElementById(el.getAttribute("aria-describedby"))?.textContent)) !== words[lang][i]) throw new Error(`${where} ${sel}: a screen reader does not get the reason`);
            await p.keyboard.press("Enter");
            await p.keyboard.press("Escape");
            await gone();
            // At its place: click() would wait for a button that is not off.
            await p.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
            await p.mouse.move(5, 5);
            await shown("tap");
            await button.evaluate((el) => el.blur());
            await gone();
            const after = await button.boundingBox();
            if (JSON.stringify(after) !== JSON.stringify(box)) throw new Error(`${where} ${sel}: the button moved`);
          }
          if (asked.length) throw new Error(`${where}: asked for ${asked.join(", ")} while off`);
          const wide = await overflow(p);
          if (wide.length) throw new Error(`${where}: scrolls sideways: ${wide.join(", ")}`);
          // On again: plain buttons, no note.
          running = true;
          await p.reload();
          await p.locator("main [data-test-lines]:not([aria-disabled]):enabled").waitFor({ timeout: 10000 });
          await p.locator("main [data-test-lines]").hover();
          await sleep(150);
          if (await p.locator("main [role=tooltip]").count()) throw new Error(`${where}: a reason although Linker is on`);
          if (own.problems.length) throw new Error(`${where}: ${own.problems.join("; ")}`);
        } finally {
          await own.ctx.close();
        }
      }
    });

    await step(page, problems, shots, "Lines: hand-added copies of a subscription's lines show once, under the subscription, with a notice; removing them keeps the choice and Undo brings them back", async () => {
      const names = ["Dup HK 1", "Dup JP 1"];
      const srv = http.createServer((_, res) => res.end(lines(names, 25300)));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const saved = await api("GET", "/v1/profile?secrets=true");
      // Each wait says where it stopped, with what the daemon lists then.
      const dupState = async () => JSON.stringify((await api("GET", "/v1/nodes")).nodes.filter((n) => n.name.includes("Dup")).map((n) => [n.name, n.source, n.same_as]));
      const wait = async (loc, what, opts = {}) => {
        try {
          await loc.waitFor({ timeout: 10000, ...opts });
        } catch {
          throw new Error(`${what}: not seen; nodes ${await dupState()}`);
        }
      };
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Dup", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        // The profile Glenn had: the same lines also in the profile (as a
        // whole-config import from another app once wrote them), named in
        // the main group.
        const cur = await api("GET", "/v1/profile?secrets=true");
        const copies = names.map((n, i) => `{name: ${n}, type: shadowsocks, server: 127.0.0.1, port: ${25300 + i}, method: aes-128-gcm, password: ui-smoke}`);
        const yaml = cur.yaml
          .replace(/^proxies:\n( *)- /m, (_, ind) => `proxies:\n${copies.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `)
          .replace(/(- name: Proxy\n[\s\S]*?proxies:\n)( *)- /, (_, head, ind) => `${head}${names.map((n) => `${ind}- ${n}\n`).join("")}${ind}- `);
        await api("PUT", "/v1/profile", { revision: cur.revision, yaml });
        const nodes = (await api("GET", "/v1/nodes")).nodes;
        if (nodes.find((n) => n.name === "Dup HK 1")?.same_as !== "Smoke Dup/Dup HK 1") throw new Error(`same_as: ${JSON.stringify(nodes.filter((n) => n.name.includes("Dup")))}`);
        await api("POST", "/v1/groups/select", { group: "Proxy", member: "Smoke Dup/Dup JP 1" });

        await go("locations");
        const notice = page.locator("main [data-dup-lines]");
        await wait(notice, "the notice");
        if ((await notice.getAttribute("data-dup-lines")) !== "2" || !(await notice.innerText()).includes("2 lines you added by hand are identical to lines in your subscriptions.")) throw new Error(`notice: ${await notice.innerText()}`);
        // One row per line: the hand-added copy of HK, the chosen
        // subscription copy of JP; both under the subscription.
        await wait(page.locator('main [data-line="Dup HK 1"]'), "the HK row");
        const counts = await Promise.all(["Dup HK 1", "Smoke Dup/Dup HK 1", "Dup JP 1", "Smoke Dup/Dup JP 1"].map((n) => page.locator(`main [data-line="${n}"]`).count()));
        if (counts.join() !== "1,0,0,1") throw new Error(`rows: ${counts}`);
        for (const n of ["Dup HK 1", "Smoke Dup/Dup JP 1"]) {
          const text = await page.locator(`main [data-line="${n}"]`).innerText();
          if (!text.includes("Smoke Dup") || text.includes("Added by hand")) throw new Error(`${n} row: ${text}`);
        }
        // For review by eye: the notice and the confirmation, light and
        // dark, both widths; nothing scrolls sideways.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `duplicate lines ${theme} ${width}`);
            try {
              // The app reads the page from the address when it loads.
              await shot.page.evaluate(() => (location.hash = "locations"));
              await shot.page.reload();
              const n = shot.page.locator("main [data-dup-lines]");
              await wait(n, `the notice (${theme} ${width})`);
              await sleep(400); // the page first scrolls to the line in use
              await n.scrollIntoViewIfNeeded();
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`Lines ${theme} ${width}px: ${found.join("; ")}`);
              await shot.page.screenshot({ path: path.join(shots, `lines-dup-notice-${theme}-${width}.png`) });
              await n.locator("[data-dedupe]").click();
              await wait(shot.page.getByRole("dialog", { name: "Remove 2 hand-added copies?" }), `the dialog (${theme} ${width})`);
              await sleep(200);
              await shot.page.screenshot({ path: path.join(shots, `lines-dup-confirm-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }

        // Closed, the notice stays closed for the same lines, and comes
        // back when another line is a copy too (a page of its own).
        {
          const own = await newPage(browser, base, "light", 1100, () => "duplicate lines closed");
          try {
            let more = false;
            await own.page.route("**/v1/nodes", async (route) => {
              const res = await route.fetch();
              const json = await res.json();
              if (more) json.nodes.find((n) => n.source === "profile" && !n.same_as).same_as = "Smoke Dup/Dup HK 1";
              return route.fulfill({ response: res, json });
            });
            const n = own.page.locator("main [data-dup-lines]");
            const load = () => own.page.reload().then(() => own.page.locator('main [data-line="Smoke Dup/Dup JP 1"]').waitFor({ timeout: 10000 }));
            await own.page.evaluate(() => (location.hash = "locations"));
            await load();
            await wait(n, "the notice to close");
            await n.getByRole("button", { name: "Close" }).click();
            await wait(n, "the notice closed", { state: "detached" });
            await load();
            await sleep(500);
            if (await n.count()) throw new Error("the closed notice is back for the same lines");
            more = true;
            await load();
            await wait(n, "the notice back for a new copy");
            if ((await n.getAttribute("data-dup-lines")) !== "3") throw new Error(`back with ${await n.getAttribute("data-dup-lines")} lines`);
          } finally {
            await own.ctx.close();
          }
        }

        await notice.locator("[data-dedupe]").click();
        const dlg = page.getByRole("dialog", { name: "Remove 2 hand-added copies?" });
        await wait(dlg, "the dialog");
        await dlg.locator("[data-dedupe-confirm]").click();
        await wait(dlg, "the dialog closing", { state: "detached" });
        await wait(page.getByText("Removed 2 hand-added lines that a subscription also has").first(), "the toast");
        await wait(notice, "the notice going", { state: "detached" });
        await wait(page.locator('main [data-line="Dup HK 1"]'), "the HK row after");
        const after = (await api("GET", "/v1/nodes")).nodes.filter((n) => n.name.includes("Dup"));
        if (after.map((n) => `${n.name}:${n.source}`).sort().join() !== "Dup HK 1:subscription:Smoke Dup,Dup JP 1:subscription:Smoke Dup") throw new Error(`after: ${JSON.stringify(after)}`);
        const sel = (await api("GET", "/v1/groups")).find((g) => g.name === "Proxy")?.selected;
        if (sel !== "Dup JP 1") throw new Error(`selection: ${sel}`);
        await page.screenshot({ path: path.join(shots, "lines-dup-removed-light.png") });

        // Undo: the copies are back.
        await page.getByRole("button", { name: "Undo" }).click();
        await wait(page.getByText(/^Restored the recovery point of /).first(), "the undo toast");
        await wait(notice, "the notice after Undo");

        // The recovery point it saved says why, in the page's language.
        for (const [lang, want] of [["en", "Before removing duplicate lines"], ["zh", "去掉重复线路前"], ["zh-TW", "移除重複線路前"]]) {
          const shot = await newPage(browser, base, "light", 1100, () => `duplicate lines backup ${lang}`);
          try {
            await shot.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
            await shot.page.evaluate(() => (location.hash = "backups"));
            await shot.page.reload();
            await wait(shot.page.locator("main p", { hasText: want }).first(), `the backup's reason (${lang})`);
            await shot.page.screenshot({ path: path.join(shots, `backups-dup-reason-${lang}.png`) });
          } finally {
            await shot.ctx.close();
          }
        }
      } finally {
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Dup")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Dup"] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Sites › Where do these sites go now: the last result loads, a check shows each site's line, rule, status and hints, and fits at two widths", async () => {
      const last = await api("GET", "/v1/route/check");
      if (!Array.isArray(last.results) || last.sites.length !== 11 || last.sites.filter((s) => s.usual).length !== 7) throw new Error(`GET /v1/route/check: ${JSON.stringify(last)}`);
      // The check visits real sites; here a canned answer stands in for it.
      const site = (id, name, category, more) => ({ id, name, host: id + ".example", category, tries: 3, ...more });
      const canned = {
        checked_at: new Date().toISOString(),
        mode: "rule",
        sites: last.sites,
        results: [
          site("baidu", "Baidu", "china", { reached: true, status: 200, latency_ms: 31, rule: "GEOSITE,cn,DIRECT", chain: ["DIRECT"] }),
          site("bilibili", "Bilibili", "china", { reached: true, status: 200, latency_ms: 212, rule: "DOMAIN-SUFFIX,bilibili.com,Proxy", chain: ["Proxy", "HK 01"], hint: "china_via_line" }),
          site("google", "Google", "global", { reached: false, failed: 1, fail: "timeout", rule: "MATCH,DIRECT", chain: ["DIRECT"], hint: "blocked_direct" }),
          site("github", "GitHub", "global", { reached: true, status: 200, latency_ms: 140, rule: "DOMAIN-SUFFIX,github.com,Proxy", chain: ["Proxy", "JP 02"], predicted: "US 01", predicted_rule: "MATCH,Proxy", hint: "differs" }),
          site("chatgpt", "ChatGPT", "ai", { reached: true, status: 403, latency_ms: 180, rule: "GEOSITE,openai,AI", chain: ["AI", "US 01"] }),
          site("claude", "Claude", "ai", { reached: false, failed: 3, fail: "connect", predicted: "REJECT", predicted_rule: "DOMAIN-SUFFIX,claude.ai,REJECT" }),
        ],
      };
      await page.route("**/v1/route/check", (route) => (route.request().method() === "POST" ? route.fulfill({ json: canned }) : route.continue()));
      try {
        await go("sites");
        const card = page.locator("main [data-route-check]");
        await card.getByText("Baidu, Bilibili, Google, YouTube, GitHub, ChatGPT, Claude through Linker").waitFor();
        await card.scrollIntoViewIfNeeded();
        await card.getByRole("button", { name: /^Check/ }).click();
        await card.locator('[data-site="claude"]').waitFor({ timeout: 8000 });
        const text = async (id) => (await card.locator(`[data-site="${id}"]`).innerText()).replace(/\s+/g, " ");
        const want = {
          baidu: ["31 ms", "DIRECT", "GEOSITE,cn,DIRECT"],
          bilibili: ["Proxy → HK 01", "earlier rule catches it"],
          google: ["no answer in time", "may be blocked"],
          github: ["Proxy → JP 02", "would send it to US 01"],
          chatgpt: ["HTTP 403", "AI → US 01"],
          claude: ["could not connect", "REJECT (by the rules)", "DOMAIN-SUFFIX,claude.ai,REJECT"],
        };
        for (const [id, parts] of Object.entries(want)) {
          const got = await text(id);
          for (const p of parts) if (!got.includes(p)) throw new Error(`${id}: want ${JSON.stringify(p)} in ${JSON.stringify(got)}`);
        }
        if ((await card.locator("[data-hint]").count()) !== 3) throw new Error(`hints: ${await card.locator("[data-hint]").count()}`);
        if (!(await card.innerText()).includes("this computer's own path")) throw new Error("the limit is not stated");
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        }
        await page.setViewportSize({ width: 1100, height: 800 });
        await card.scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "route-check-sites.png") });
      } finally {
        await page.unroute("**/v1/route/check");
        await page.setViewportSize({ width: 1100, height: 800 });
      }
    });

    await step(page, problems, shots, "Line gone: a site sent to a line the subscription then drops stays, marked Line gone, using Proxy on Sites and Rules, and uses the line again once it is back", async () => {
      let body = lines(["Gone HK 1", "Gone JP 1"], 25200);
      const srv = http.createServer((_, res) => res.end(body));
      await new Promise((r) => srv.listen(0, "127.0.0.1", r));
      const name = "Smoke Gone";
      try {
        await api("POST", "/v1/subscriptions/add", { name, url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        const jp = (await api("GET", "/v1/nodes")).nodes.find((n) => n.name.includes("Gone JP 1"))?.name;
        if (!jp) throw new Error("no Gone JP 1 line");
        await api("POST", "/v1/sites/route", { domain: "smoke-gone.example", via: `node:${jp}` });
        body = lines(["Gone HK 1"], 25200);
        const res = await api("POST", "/v1/subscriptions/update", { names: [name] });
        if (!res[0]?.warnings?.some((w) => w.includes("smoke-gone.example"))) throw new Error(`update warnings: ${JSON.stringify(res)}`);
        const badge = async (where) => {
          await go(where);
          const b = page.locator(`main [data-gone="${jp}"]`).first();
          await b.waitFor();
          if ((await b.innerText()).trim() !== "Line gone, using Proxy") throw new Error(`${where} badge: ${await b.innerText()}`);
          for (const width of [860, 1100]) {
            await page.setViewportSize({ width, height: 800 });
            await sleep(150);
            const found = await overflow(page);
            if (found.length) throw new Error(`${where} ${width}px: ${found.join("; ")}`);
          }
          await page.setViewportSize({ width: 1100, height: 800 });
        };
        await badge("sites");
        // The choice stays the gone line's, named as written.
        const row = page.locator("main div", { has: page.locator(`[data-gone="${jp}"]`) }).filter({ has: page.locator('[aria-haspopup="menu"]') }).last();
        if (!(await row.locator('[aria-haspopup="menu"]').first().innerText()).includes(jp)) throw new Error(`route control: ${await row.locator('[aria-haspopup="menu"]').first().innerText()}`);
        await page.locator(`main [data-gone="${jp}"]`).first().scrollIntoViewIfNeeded();
        await page.screenshot({ path: path.join(shots, "line-gone-sites.png") });
        await badge("rules");
        body = lines(["Gone HK 1", "Gone JP 1"], 25200);
        await api("POST", "/v1/subscriptions/update", { names: [name] });
        await until(async () => !(await api("GET", "/v1/rules")).rules.some((r) => r.gone), "the rule uses the line again");
        await go("sites");
        await sleep(300);
        if (await page.locator("main [data-gone]").count()) throw new Error("badge stays with the line back");
      } finally {
        await page.setViewportSize({ width: 1100, height: 800 });
        await api("POST", "/v1/sites/route", { domain: "smoke-gone.example", via: "off" }).catch(() => {});
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === name)) await api("POST", "/v1/subscriptions/remove", { names: [name] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Settings › Version: one row per update state; release notes in a dialog, in the page's language", async () => {
      // The update API is answered here: Linker must not download a real
      // release in a test.
      const notes = "**Downloads.** `Linker_v9.0.0_macos.dmg` is the Mac app.\n\n- **Faster:** lines load quicker.\n- The `linker` CLI says more.\n\n**中文**\n\n**下载。** `Linker_v9.0.0_macos.dmg` 是 Mac 版。\n\n- **更快：** 线路加载更快。\n- `linker` 命令行说得更清楚。";
      const rel = { current: "v0.3.8", latest: "v9.0.0", notes, url: "https://example.invalid/r", asset: "Linker_v9.0.0_macos.dmg", can_install: true, newer: true };
      let cur = { ...rel, current: "v9.0.0", newer: false };
      const posts = [];
      const upd = (r) => {
        if (r.request().method() === "POST") {
          const what = new URL(r.request().url()).pathname;
          posts.push(what);
          if (what.endsWith("/download")) cur = { ...rel, downloading: true, progress: { done: 15000000, total: 50000000 } };
          if (what.endsWith("/cancel")) cur = { ...rel };
        }
        return r.fulfill({ json: cur });
      };
      await page.route("**/v1/update**", upd);
      const row = page.locator("main [data-update]");
      const show = async (state, phase) => {
        cur = state;
        await page.goto(`${base}/#settings`);
        await page.reload();
        await until(async () => (await row.getAttribute("data-update")) === phase, `the ${phase} row`);
      };
      try {
        await page.evaluate(() => localStorage.removeItem("linker-update-dismissed"));
        await show(cur, "latest");
        if (!(await row.innerText()).includes("Up to date")) throw new Error(`latest: ${await row.innerText()}`);
        await row.getByRole("button", { name: "Check for updates" }).waitFor();

        await show({ ...rel }, "newer");
        if (!(await row.innerText()).includes("New version v9.0.0")) throw new Error(`newer: ${await row.innerText()}`);
        // The notes open in a dialog, English part only, as Markdown.
        const link = row.locator("[data-release-notes]");
        await link.click();
        const dlg = page.locator("[role=dialog][aria-modal=true]");
        await dlg.getByText("What's new in v9.0.0", { exact: true }).waitFor();
        const body = dlg.locator("[data-release-notes-body]");
        if ((await body.locator("li").count()) !== 2 || (await body.locator("strong").first().innerText()) !== "Faster:" || (await body.locator("code").count()) !== 1)
          throw new Error(`notes: ${await body.innerHTML()}`);
        if (/Downloads|更快/.test(await body.innerText())) throw new Error(`notes kept another part: ${await body.innerText()}`);
        await page.keyboard.press("Escape");
        await dlg.waitFor({ state: "detached" });
        // Update: progress with a percentage, and Cancel.
        await row.getByRole("button", { name: "Update", exact: true }).click();
        await until(async () => (await row.getAttribute("data-update")) === "downloading" && (await row.locator("[data-progress]").innerText()) === "30% · 50 MB", "download progress");
        if (!posts.includes("/v1/update/download")) throw new Error(`posts: ${posts}`);
        await row.getByRole("button", { name: "Cancel" }).click();
        await until(async () => (await row.getAttribute("data-update")) === "newer", "cancelled");
        if (!posts.includes("/v1/update/cancel")) throw new Error(`posts: ${posts}`);

        await show({ ...rel, download_error: "download: timeout", download_error_code: "update.network" }, "failed");
        if (!(await row.innerText()).includes("Couldn't reach the download server")) throw new Error(`failed: ${await row.innerText()}`);
        await row.getByRole("button", { name: "Try again" }).waitFor();

        await show({ ...rel, downloaded: true }, "downloaded");
        await row.getByRole("button", { name: "Restart to update" }).waitFor();
        // The sidebar card opens the same dialog, with the same next step.
        await page.locator("[data-update-notice] button", { hasText: "What's new" }).click();
        await dlg.getByRole("button", { name: "Restart to update" }).waitFor();
        await page.keyboard.press("Escape");
        // Chinese pages show the Chinese part.
        await page.locator("main button", { hasText: /^简体中文$/ }).click();
        await until(async () => (await page.locator("main h1").innerText()) === "设置", "Simplified Chinese");
        await row.locator("[data-release-notes]").click();
        await dlg.getByText("v9.0.0 更新内容", { exact: true }).waitFor();
        const zh = await dlg.locator("[data-release-notes-body]").innerText();
        if (!zh.includes("更快") || /Faster|下载。/.test(zh)) throw new Error(`zh notes: ${zh}`);
        await page.keyboard.press("Escape");
        await page.locator("main button", { hasText: /^English$/ }).click();
        await until(async () => (await page.locator("main h1").innerText()) === "Settings", "back to English");
        // An update notification opens Settings with the notes.
        await page.goto(`${base}/#home`);
        await page.reload();
        await page.evaluate(() => window.dispatchEvent(new CustomEvent("linker-go", { detail: "whats-new" })));
        await dlg.getByText("What's new in v9.0.0", { exact: true }).waitFor();
        await page.keyboard.press("Escape");
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        }
      } finally {
        await page.unroute("**/v1/update**", upd);
        await page.setViewportSize({ width: 1100, height: 800 });
      }
    });

    await step(page, problems, shots, "Settings › Previous version: go back (asking about a changed profile) and remove", async () => {
      // The update API is answered here: nothing is installed or removed.
      const at = new Date(Date.now() - 86400000).toISOString();
      const keptUntil = new Date(Date.now() + 29 * 86400000).toISOString();
      const prev = { version: "v0.3.7", at, until: keptUntil, can_rollback: true };
      let cur = { current: "v0.3.8", latest: "v0.3.8", newer: false };
      let changed = false;
      const bodies = [];
      const upd = (r) => {
        const what = new URL(r.request().url()).pathname;
        if (what.endsWith("/rollback")) {
          const body = JSON.parse(r.request().postData() || "{}");
          bodies.push(body);
          const res = { version: "v0.3.7", from: "v0.3.8", profile_changed: changed, dry_run: !!body.dry_run, forgotten: !!body.forget };
          if (changed) res.changes = [{ kind: "mode", text: "mode" }];
          res.profile = changed ? body.profile : "unchanged";
          return r.fulfill({ json: res });
        }
        return r.fulfill({ json: cur });
      };
      await page.route("**/v1/update**", upd);
      const row = page.locator("main [data-previous-version]");
      const dlg = page.locator("[role=dialog][aria-modal=true]");
      const open = async () => {
        await page.goto(`${base}/#settings`);
        await page.reload();
        await page.locator("main [data-update]").waitFor();
      };
      try {
        // None kept: no row.
        await open();
        await sleep(300);
        if (await row.count()) throw new Error("a Previous version row with nothing kept");

        // Kept, profile unchanged: one click after the dry run.
        cur = { ...cur, previous: prev };
        await open();
        await row.waitFor();
        if (!(await row.innerText()).includes("v0.3.7")) throw new Error(`row: ${await row.innerText()}`);
        await row.getByRole("button", { name: "Go back to v0.3.7" }).click();
        await dlg.getByText("Your profile hasn't changed since the update.").waitFor();
        if (!bodies.at(-1)?.dry_run) throw new Error(`the dialog did not ask first: ${JSON.stringify(bodies)}`);
        await row.locator("..").screenshot({ path: path.join(shots, "previous-version.png") }).catch(() => {});
        await dlg.locator("[data-go-back-confirm]").click();
        await until(async () => bodies.some((b) => !b.dry_run && !b.forget), "the rollback request");
        const sent = bodies.find((b) => !b.dry_run && !b.forget);
        if (sent.profile) throw new Error(`profile choice sent for an unchanged profile: ${JSON.stringify(sent)}`);
        await until(async () => (await page.locator("main [data-update]").innerText()).includes("Reopening"), "Reopening after going back");
        if (await row.count()) throw new Error("the Previous version row stays while Linker reopens");

        // Kept, profile changed: Go back waits for a choice, then sends it.
        changed = true;
        bodies.length = 0;
        await open();
        await row.getByRole("button", { name: "Go back to v0.3.7" }).click();
        await dlg.getByText("Your profile changed since the update. Which one should v0.3.7 use?").waitFor();
        const confirm = dlg.locator("[data-go-back-confirm]");
        if (await confirm.isEnabled()) throw new Error("Go back is enabled before a profile choice");
        await dlg.locator("[data-profile-choice=restore]").check();
        await confirm.click();
        await until(async () => bodies.some((b) => !b.dry_run), "the rollback request");
        if (bodies.find((b) => !b.dry_run).profile !== "restore") throw new Error(`sent ${JSON.stringify(bodies)}`);

        // Remove asks first, then forgets the copy.
        bodies.length = 0;
        await open();
        await row.getByRole("button", { name: "Remove" }).click();
        await dlg.getByText("Remove the previous version?").waitFor();
        cur = { ...cur, previous: undefined };
        await dlg.getByRole("button", { name: "Remove" }).click();
        await until(async () => bodies.some((b) => b.forget && !b.dry_run), "the forget request");
        await row.waitFor({ state: "detached" });
        cur = { ...cur, previous: prev };
        await open();
        for (const width of [860, 1100]) {
          await page.setViewportSize({ width, height: 800 });
          await sleep(150);
          const found = await overflow(page);
          if (found.length) throw new Error(`${width}px: ${found.join("; ")}`);
        }
      } finally {
        await page.unroute("**/v1/update**", upd);
        await page.setViewportSize({ width: 1100, height: 800 });
      }
    });

    await step(page, problems, shots, "Settings › Update, installed for everyone: the shield, and a restart when another account updated", async () => {
      // The update API is answered here: nothing is installed.
      let cur;
      const upd = (r) => r.fulfill({ json: cur });
      await page.route("**/v1/update**", upd);
      const open = async () => {
        await page.goto(`${base}/#settings`);
        await page.reload();
        await page.locator("main [data-update]").waitFor();
      };
      try {
        // Downloaded: installing shows the shield.
        cur = { current: "v0.3.8", latest: "v0.3.9", newer: true, downloaded: true, can_install: true, needs_admin: true, asset: "Linker_v0.3.9_windows_amd64.exe", reminders: true };
        await open();
        await page.locator("main [data-update=downloaded] [data-needs-admin]").waitFor();

        // Another account updated it: restart, not the update again.
        cur = { current: "v0.3.8", latest: "v0.3.9", newer: false, installed: "v0.3.9", can_install: true, needs_admin: true, reminders: true };
        await open();
        await page.locator("main [data-update=installed] [data-restart-to-use]").waitFor();
        await page.getByText("v0.3.9 is installed for everyone; restart Linker to use it").waitFor();

        // The kept version: going back asks an administrator; no end date.
        cur = { current: "v0.3.9", latest: "v0.3.9", newer: false, reminders: true, previous: { version: "v0.3.8", at: new Date().toISOString(), until: "0001-01-01T00:00:00Z", can_rollback: true, needs_admin: true } };
        await open();
        const row = page.locator("main [data-previous-version]");
        await row.waitFor();
        if ((await row.innerText()).includes("kept until")) throw new Error(`row: ${await row.innerText()}`);
        if (!(await row.locator("[data-go-back] svg").count())) throw new Error("no shield on Go back");
      } finally {
        await page.unroute("**/v1/update**", upd);
      }
    });

    await step(page, problems, shots, "Settings › Install for everyone (Windows): asks first, sends the request, and says so when installed", async () => {
      // The app's answers are given here: nothing is installed.
      let scope = "user";
      let posted = 0;
      const app = (r) => {
        const what = new URL(r.request().url()).pathname;
        if (what === "/v1/app/install-all-users") {
          posted++;
          return r.fulfill({ json: { restarting: true } });
        }
        // Only the install field: with app false the page asks for no other
        // app-only things, which this daemon does not serve.
        if (what === "/v1/app") return r.fulfill({ json: { app: false, restart: false, install: scope } });
        return r.fallback();
      };
      await page.route("**/v1/app**", app);
      const open = async () => {
        await page.goto(`${base}/#settings`);
        await page.reload();
        await page.locator("main [data-update]").waitFor();
      };
      const dlg = page.locator("[role=dialog][aria-modal=true]");
      try {
        await open();
        const btn = page.locator("main [data-install-all-users]");
        await btn.waitFor();
        await btn.click();
        await dlg.getByText("Install Linker for everyone?").waitFor();
        if (posted) throw new Error("installed before the person confirmed");
        await dlg.locator("[data-install-all-users-confirm]").click();
        await until(async () => posted === 1, "the install request");
        await page.getByText("Installed for everyone. Restarting Linker…").waitFor();

        scope = "all-users";
        await open();
        await page.getByText("Installed for everyone on this computer").waitFor();
        if (await btn.count()) throw new Error("the install button shows on an all-users install");

        // Not an installed Windows app (the web UI, macOS, Linux): no row.
        scope = "";
        await open();
        await sleep(300);
        if ((await btn.count()) || (await page.getByText("Installed for everyone on this computer").count())) throw new Error("an install row outside Windows");
      } finally {
        await page.unroute("**/v1/app**", app);
      }
    });

    await step(page, problems, shots, "Settings › Version: manifest fallback, check error kinds and unknown download size", async () => {
      const rel = { current: "v0.6.3", latest: "v9.0.0", newer: true, notes: "", url: "https://example.invalid/release", asset: "Linker_v9.0.0_macos.dmg", can_install: true };
      let cur = { ...rel };
      const upd = (r) => r.fulfill({ json: cur });
      await page.route("**/v1/update**", upd);
      const row = page.locator("main [data-update]");
      const show = async (value, phase) => {
        cur = value;
        await page.goto(`${base}/#settings`);
        await page.reload();
        await until(async () => (await row.getAttribute("data-update")) === phase, `the ${phase} row`);
      };
      try {
        await show(rel, "newer");
        if ((await row.locator("[data-release-link]").getAttribute("href")) !== rel.url) throw new Error("no release link without notes");
        if (await row.locator("[data-release-notes]").count()) throw new Error("empty notes offered as a dialog");
        await page.evaluate(() => window.dispatchEvent(new CustomEvent("linker-go", { detail: "whats-new" })));
        const dlg = page.locator("[role=dialog][aria-modal=true]");
        await dlg.locator("[data-release-notes-body] [data-release-link]").waitFor();
        if ((await dlg.locator("[data-release-link]").getAttribute("href")) !== rel.url) throw new Error("empty notes dialog lost the release link");
        await page.keyboard.press("Escape");
        await show({ ...rel, downloading: true, progress: { done: 1500000, total: 0 } }, "downloading");
        if ((await row.locator("[data-progress]").innerText()) !== "1.5 MB" || (await row.getByRole("progressbar").getAttribute("aria-valuenow")) !== null) throw new Error("unknown-size progress needs a byte count, not a percentage");
        for (const [lang, labels] of [
          ["English", ["GitHub rate limit; try later", "Can't reach GitHub", "Update check failed"]],
          ["简体中文", ["GitHub 限流，稍后再试", "连不上 GitHub", "检查更新失败"]],
          ["繁體中文", ["GitHub 限流，稍後再試", "連不上 GitHub", "檢查更新失敗"]],
        ]) {
          for (const [index, kind] of ["rate_limited", "unreachable", "failed"].entries()) {
            await show({ current: "v0.6.3", newer: false, error: "fixture check detail", error_kind: kind }, kind === "failed" ? "check_failed" : kind);
            // newPage's init script restores English on every reload.
            await page.locator("main button", { hasText: new RegExp(`^${lang}$`) }).click();
            const htmlLang = lang === "English" ? "en" : lang === "简体中文" ? "zh-CN" : "zh-TW";
            await until(async () => (await page.locator("html").getAttribute("lang")) === htmlLang, `${lang} applied`);
            const text = row.locator("span[title]");
            if ((await text.getAttribute("title")) !== "fixture check detail") throw new Error(`${lang}/${kind} lost its error detail`);
            if ((await text.innerText()) !== labels[index]) throw new Error(`${lang}/${kind}: ${await text.innerText()}`);
            if (lang === "简体中文" && kind === "rate_limited") await row.screenshot({ path: path.join(shots, "update-rate-limit-zh.png") });
          }
        }
      } finally {
        await page.locator("main button", { hasText: /^English$/ }).click().catch(() => {});
        await page.unroute("**/v1/update**", upd);
      }
    });

    await step(page, problems, shots, "Settings › Version: reminders off hide the new-version card; a dismissed release is kept by the daemon", async () => {
      // Releases are answered here; the setting itself is the daemon's.
      const rel = { current: "v0.3.8", latest: "v9.0.0", notes: "- x", url: "https://example.invalid/r", asset: "Linker_v9.0.0_macos.dmg", can_install: true, newer: true };
      let dismissedNow = "";
      const dismissals = [];
      const upd = async (r) => {
        const what = new URL(r.request().url()).pathname;
        if (what.endsWith("/dismiss")) {
          dismissedNow = r.request().postDataJSON().version;
          dismissals.push(dismissedNow);
        }
        const reminders = (await api("GET", "/v1/settings")).update_reminders;
        return r.fulfill({ json: { ...rel, reminders, dismissed: dismissedNow } });
      };
      await page.route("**/v1/update**", upd);
      const card = page.locator("[data-update-notice]");
      const sw = page.getByRole("switch", { name: "Check for new versions automatically" });
      try {
        // A release this browser dismissed before is handed to the daemon
        // once, and the browser forgets it.
        await page.evaluate(() => localStorage.setItem("linker-update-dismissed", "v9.0.0"));
        await page.goto(`${base}/#settings`);
        await page.reload();
        await until(async () => dismissals.includes("v9.0.0"), "the old dismissal handed over");
        if (await page.evaluate(() => localStorage.getItem("linker-update-dismissed"))) throw new Error("the browser kept its copy");
        await sleep(300);
        if (await card.count()) throw new Error("the card shows for a dismissed release");
        // Cleared: the card is back; its × dismisses through the daemon.
        dismissedNow = "";
        await page.reload();
        await card.waitFor({ timeout: 8000 });
        await card.getByRole("button", { name: "Don't remind me of this version" }).click();
        await until(async () => (await card.count()) === 0, "the card to go");
        if (dismissals[dismissals.length - 1] !== "v9.0.0") throw new Error(`dismissals: ${dismissals}`);
        // Reminders off: no card for a newer release, and the setting sticks.
        dismissedNow = "";
        await page.reload();
        await card.waitFor({ timeout: 8000 });
        if ((await sw.getAttribute("aria-checked")) !== "true") throw new Error("reminders are off by default");
        await sw.click();
        await until(async () => (await api("GET", "/v1/settings")).update_reminders === false, "reminders off saved");
        await until(async () => (await card.count()) === 0, "the card to go with reminders off");
        // The Version row still says what is known and offers the update.
        if (!(await page.locator("main [data-update]").innerText()).includes("New version v9.0.0")) throw new Error("the Version row lost the release");
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const p2 = await newPage(browser, base, theme, width, () => `update reminders ${theme} ${width}`);
            try {
              await p2.page.route("**/v1/update**", upd);
              await p2.page.evaluate(() => (location.hash = "settings"));
              await p2.page.reload();
              const row = p2.page.getByRole("switch", { name: "Check for new versions automatically" });
              await row.waitFor({ timeout: 8000 });
              await p2.page.locator("main [data-update]").locator("..").screenshot({ path: path.join(shots, `update-reminders-${theme}-${width}.png`) });
              if (await p2.page.locator("[data-update-notice]").count()) throw new Error(`${theme} ${width}: the card shows with reminders off`);
              const wide = await overflow(p2.page);
              if (wide.length) throw new Error(`${theme} ${width}: ${wide.join("; ")}`);
            } finally {
              await p2.ctx.close();
            }
          }
      } finally {
        await api("PATCH", "/v1/settings", { update_reminders: true }).catch(() => {});
        await page.unroute("**/v1/update**", upd);
      }
    });

    await step(page, problems, shots, "Settings: 繁體中文 switches the pages, font and <html lang>, and back", async () => {
      await go("settings");
      await page.locator("main button", { hasText: /^繁體中文$/ }).click();
      await until(async () => (await page.locator("main h1").innerText()) === "設定", "Traditional title");
      const state = await page.evaluate(() => ({ lang: document.documentElement.lang, saved: localStorage.getItem("linker.lang"), font: getComputedStyle(document.body).fontFamily }));
      if (state.lang !== "zh-TW" || state.saved !== "zh-TW" || !state.font.includes("PingFang TC")) throw new Error(JSON.stringify(state));
      await page.locator("main button", { hasText: /^English$/ }).click();
      await until(async () => (await page.locator("main h1").innerText()) === "Settings", "back to English");
    });

    await step(page, problems, shots, "Settings: Русский switches the pages, counts and <html lang>, and a Russian system starts in it", async () => {
      await go("settings");
      await page.locator("main button", { hasText: /^Русский$/ }).click();
      await until(async () => (await page.locator("main h1").innerText()) === "Настройки", "Russian title");
      const state = await page.evaluate(() => ({ lang: document.documentElement.lang, saved: localStorage.getItem("linker.lang") }));
      if (state.lang !== "ru" || state.saved !== "ru") throw new Error(JSON.stringify(state));
      await page.locator("main button", { hasText: /^English$/ }).click();
      await until(async () => (await page.locator("main h1").innerText()) === "Settings", "back to English");
      // No choice saved: the first of the system's languages the app has.
      for (const [locale, want] of [["ru-RU", "Настройки"], ["fa-IR", "تنظیمات"], ["fr-FR", "Settings"]]) {
        const ctx = await browser.newContext({ locale, viewport: { width: 1100, height: 800 } });
        try {
          await ctx.addInitScript(() => localStorage.setItem("linker.onboarding", "done"));
          const p = await ctx.newPage();
          await p.goto(`${base}/#settings`);
          await p.locator("main h1", { hasText: want }).waitFor({ timeout: 8000 });
        } finally {
          await ctx.close();
        }
      }
    });

    await step(page, problems, shots, "Settings: فارسی mirrors the page (sidebar right, arrows turned), addresses stay left to right, and back", async () => {
      await go("settings");
      await page.locator("main button", { hasText: /^فارسی$/ }).click();
      await until(async () => (await page.locator("main h1").innerText()) === "تنظیمات", "Persian title");
      const state = await page.evaluate(() => {
        const side = document.querySelector("aside").getBoundingClientRect();
        return { lang: document.documentElement.lang, dir: document.documentElement.dir, saved: localStorage.getItem("linker.lang"), right: Math.round(innerWidth - side.right), wide: document.documentElement.scrollWidth > document.documentElement.clientWidth };
      });
      if (state.lang !== "fa" || state.dir !== "rtl" || state.saved !== "fa" || state.right !== 0 || state.wide) throw new Error(JSON.stringify(state));
      // Not a reload: that starts in English again.
      await page.locator("aside button:has(.lucide-house)").click();
      await page.locator("main .lucide-chevron-right").first().waitFor();
      const home = await page.evaluate(() => ({
        arrow: getComputedStyle(document.querySelector("main .lucide-chevron-right")).scale,
        mono: getComputedStyle(document.querySelector("main .font-mono")).unicodeBidi,
      }));
      if (home.arrow !== "-1 1" || home.mono !== "plaintext") throw new Error(JSON.stringify(home));
      await page.locator("aside button:has(.lucide-settings)").click();
      await page.locator("main button", { hasText: /^English$/ }).click();
      await until(async () => (await page.evaluate(() => document.documentElement.dir)) === "ltr", "left to right again");
    });

    await step(page, problems, shots, "Settings: notification switches show the defaults and save", async () => {
      await go("settings");
      const sw = (name) => page.locator(`section[aria-label="Notifications"] [role=switch][aria-label="${name}"]`);
      await sw("Subscription plans").waitFor();
      await until(async () => !(await sw("Subscription plans").isDisabled()), "switches loaded");
      const want = { "Subscription plans": "true", "Enhanced mode problems": "true", "New versions": "true", "Line failovers": "false", "Network policies": "false" };
      for (const [name, on] of Object.entries(want)) {
        if ((await sw(name).getAttribute("aria-checked")) !== on) throw new Error(`${name} is not ${on} by default`);
      }
      await sw("Line failovers").click();
      await until(async () => (await api("GET", "/v1/notifications")).settings.failover === true, "failover saved");
      await go("settings");
      await until(async () => (await sw("Line failovers").getAttribute("aria-checked")) === "true", "failover still on after reload");
      await sw("Line failovers").click();
      await until(async () => (await api("GET", "/v1/notifications")).settings.failover === false, "failover off again");
    });

    await step(page, problems, shots, "Settings › DNS: Reach remote DNS shows Through proxy, Direct saves dns.remote_detour, and back", async () => {
      const profileYAML = async () => (await api("GET", "/v1/profile")).yaml || JSON.stringify(await api("GET", "/v1/profile"));
      try {
        await go("settings");
        const row = page.locator("[data-dns-remote-detour]");
        await row.waitFor();
        const pressed = async () => (await row.locator("button[aria-pressed=true]").textContent())?.trim();
        if ((await pressed()) !== "Through proxy") throw new Error(`default: ${await pressed()}`);
        await row.getByRole("button", { name: "Direct", exact: true }).click();
        await until(async () => (await api("GET", "/v1/settings")).dns_remote_detour === "direct", "direct saved");
        await until(async () => (await pressed()) === "Direct", "Direct shown");
        // For review by eye: the DNS card with Direct chosen, light and
        // dark, both widths; nothing scrolls sideways.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `remote DNS detour ${theme} ${width}`);
            try {
              await shot.page.evaluate(() => (location.hash = "settings"));
              await shot.page.reload();
              const r = shot.page.locator("[data-dns-remote-detour]");
              await r.waitFor();
              await until(async () => (await r.locator("button[aria-pressed=true]").textContent())?.trim() === "Direct", `Direct shown (${theme} ${width})`);
              const card = shot.page.locator("section", { has: r });
              await card.scrollIntoViewIfNeeded();
              await sleep(300);
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`${theme} ${width}px: ${found.join("; ")}`);
              await card.screenshot({ path: path.join(shots, `settings-remote-dns-detour-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
        await row.getByRole("button", { name: "Through proxy", exact: true }).click();
        await until(async () => (await api("GET", "/v1/settings")).dns_remote_detour === "proxy", "proxy saved");
        // proxy is the default: the profile does not keep the key.
        if (/remote_detour/.test(await profileYAML())) throw new Error("the profile keeps remote_detour after going back to proxy");
      } finally {
        await api("PATCH", "/v1/settings", { dns_remote_detour: "proxy" }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Settings › Advanced network: folded by default; a SOCKS port saves, a clash is refused in words, empty turns it off", async () => {
      await go("settings");
      const adv = page.locator("[data-advanced-network]");
      await adv.waitFor();
      if (await adv.evaluate((d) => d.open)) throw new Error("the advanced section is open by default");
      await adv.locator("summary").click();
      const socks = adv.getByLabel("SOCKS port");
      await socks.waitFor();
      const port = `127.0.0.1:${await freePort()}`;
      await socks.fill(port);
      await socks.press("Enter");
      await until(async () => (await api("GET", "/v1/settings")).socks_listen === port, "socks_listen saved");
      await page.locator("[data-lan-extra-ports]").waitFor();
      // The HTTP port on the same number: refused, with a readable reason.
      const httpField = adv.getByLabel("HTTP port");
      await httpField.fill(port.replace("127.0.0.1", "0.0.0.0"));
      await httpField.press("Enter");
      await until(async () => (await page.locator(".border-bad").allInnerTexts()).some((t) => /already one of Linker's ports/.test(t)), "a readable clash message");
      if ((await api("GET", "/v1/settings")).http_listen !== "") throw new Error("a clashing HTTP port was saved");
      // The refused PATCH /v1/settings is expected (400 and its console line).
      const rest = problems.filter((p) => !/status of 400/.test(p));
      problems.length = 0;
      problems.push(...rest);
      await socks.fill("");
      await socks.press("Enter");
      await until(async () => (await api("GET", "/v1/settings")).socks_listen === "", "socks_listen off");
    });

    await step(page, problems, shots, "Settings › Advanced network: IPv6 off and on, enhanced-mode stack and MTU save; a bad MTU is refused in words", async () => {
      await go("settings");
      const adv = page.locator("[data-advanced-network]");
      if (!(await adv.evaluate((d) => d.open))) await adv.locator("summary").click();
      const ipv6 = adv.locator('[role=switch][aria-label="IPv6"]');
      await ipv6.click();
      await until(async () => (await api("GET", "/v1/settings")).ipv6 === false, "ipv6 off saved");
      await ipv6.click();
      await until(async () => (await api("GET", "/v1/settings")).ipv6 === true, "ipv6 on again");
      await adv.getByLabel("Network stack").selectOption("gvisor");
      await until(async () => (await api("GET", "/v1/settings")).tun_stack === "gvisor", "stack saved");
      const mtu = adv.getByLabel("MTU");
      await mtu.fill("1000");
      await mtu.press("Enter");
      await until(async () => (await page.locator(".border-bad").allInnerTexts()).some((t) => /MTU 1000 is out of range: use 1280 to 9000/.test(t)), "a readable MTU message");
      await mtu.fill("1500");
      await mtu.press("Enter");
      await until(async () => (await api("GET", "/v1/settings")).tun_mtu === 1500, "MTU saved");
      // Back to the defaults: the profile has none of them again.
      await adv.getByLabel("Network stack").selectOption("mixed");
      await mtu.fill("");
      await mtu.press("Enter");
      await until(async () => {
        const st = await api("GET", "/v1/settings");
        return st.tun_stack === "mixed" && st.tun_mtu === 0;
      }, "defaults again");
      const yaml = (await api("GET", "/v1/profile")).yaml;
      if (/tun_stack|tun_mtu|ipv6/.test(yaml)) throw new Error("defaults left in the profile");
      const rest = problems.filter((p) => !/status of 422|status of 400/.test(p));
      problems.length = 0;
      problems.push(...rest);
    });

    await step(page, problems, shots, "Settings › Advanced network: the Fake IP filter saves one entry per line; a bad line or an unknown rule list is refused in words", async () => {
      await go("settings");
      const adv = page.locator("[data-advanced-network]");
      if (!(await adv.evaluate((d) => d.open))) await adv.locator("summary").click();
      const box = adv.locator("[data-fake-ip-filter] textarea");
      const saveBtn = adv.locator("[data-fake-ip-filter-save]");
      await box.fill("+.corp.example\n\ntime.apple.com\n");
      await saveBtn.click();
      await until(async () => (await api("GET", "/v1/settings")).fake_ip_filter.join(",") === "+.corp.example,time.apple.com", "filter saved");
      for (const [line, msg] of [["exa mple", /is not a Fake IP filter entry/], ["rule-set:nope", /there is no rule list named nope/]]) {
        await box.fill("+.corp.example\n" + line);
        await saveBtn.click();
        await until(async () => (await page.locator(".border-bad").allInnerTexts()).some((t) => msg.test(t)), `a readable message for ${line}`);
      }
      if ((await api("GET", "/v1/settings")).fake_ip_filter.length !== 2) throw new Error("a refused list was saved");
      await box.fill("");
      await saveBtn.click();
      await until(async () => (await api("GET", "/v1/settings")).fake_ip_filter.length === 0, "filter cleared");
      const rest = problems.filter((p) => !/status of 422/.test(p));
      problems.length = 0;
      problems.push(...rest);
    });

    await step(page, problems, shots, "Rules page: a temporary rule shows its end and can be extended and ended", async () => {
      const made = await api("POST", "/v1/sites/route", { domain: "temp-smoke.example", via: "direct", for: "2h" });
      const end = Date.parse(made.temporary.expires);
      await go("rules");
      const section = page.locator('section[aria-label="Temporary rules"]');
      await section.waitFor();
      if (!(await section.textContent()).includes("temp-smoke.example")) throw new Error("the temporary rule is not listed");
      await section.locator("button", { hasText: "+1 hour" }).click();
      await until(async () => {
        const r = (await api("GET", "/v1/temporary")).rules.find((x) => x.subject === "site:temp-smoke.example");
        return r && Date.parse(r.expires) >= end + 3600e3 - 1000;
      }, "extended by an hour");
      await section.locator("button", { hasText: "End now" }).click();
      await until(async () => !(await api("GET", "/v1/temporary")).rules.some((x) => x.subject === "site:temp-smoke.example"), "ended");
      await section.waitFor({ state: "detached" });
    });

    await step(page, problems, shots, "Rules page: a pasted module is previewed, added, marked on Sites, turned off and removed", async () => {
      await api("POST", "/v1/sites/route", { domain: "mod-smoke.example", via: "direct" });
      await go("rules");
      const section = page.locator('section[aria-label="Modules"]');
      await section.waitFor();
      await section.locator("button", { hasText: "Add module" }).click();
      const dialog = page.getByRole("dialog");
      await dialog.locator("button", { hasText: "Paste text" }).click();
      await dialog.locator("textarea").fill("#!name=Smoke Module\n[Rule]\nDOMAIN-SUFFIX,mod-smoke.example,REJECT\nDOMAIN-SUFFIX,other-smoke.example,PROXY\n[Script]\nx = type=cron\n");
      await dialog.locator("button", { hasText: "Preview" }).click();
      await dialog.getByText("Decides these instead of your own routes").waitFor();
      if (!(await dialog.textContent()).includes("scripts are never run")) throw new Error("the skipped [Script] section is not shown");
      if ((await api("GET", "/v1/modules")).modules.length !== 0) throw new Error("the preview added the module");
      await dialog.locator("button", { hasText: "Add and turn on" }).click();
      await dialog.waitFor({ state: "detached" });
      await until(async () => (await api("GET", "/v1/modules")).modules.some((m) => m.name === "Smoke Module" && m.enabled), "module added");
      await section.getByText("Smoke Module").waitFor();
      const ex = await api("POST", "/v1/route/explain", { host: "mod-smoke.example" });
      if (ex.layer !== "module:Smoke Module") throw new Error(`explain layer ${ex.layer}`);
      await go("sites");
      await page.getByText("Decided by module Smoke Module").first().waitFor();
      await go("rules");
      await page.getByRole("switch", { name: "Module Smoke Module" }).click();
      await until(async () => (await api("GET", "/v1/modules")).modules.some((m) => m.name === "Smoke Module" && !m.enabled), "module off");
      await page.getByRole("button", { name: "Remove Smoke Module" }).click();
      await until(async () => (await api("GET", "/v1/modules")).modules.length === 0, "module removed");
      await api("POST", "/v1/sites/route", { domain: "mod-smoke.example", via: "off" });
    });

    await step(page, problems, shots, "Profile page hides node secrets until confirmed", async () => {
      await go("profile");
      const area = page.locator("main textarea");
      await until(async () => (await area.inputValue()).includes("Tokyo 01"), "profile YAML");
      const hidden = await area.inputValue();
      // The fixture's node password is "ui-smoke".
      if (hidden.includes("password: ui-smoke") || !hidden.includes("***")) throw new Error("profile shows the node password by default");
      await page.click("main button:has-text('Show secrets')");
      const warn = page.locator("[role=alertdialog]");
      await warn.waitFor();
      if ((await area.inputValue()).includes("password: ui-smoke")) throw new Error("secrets shown before confirming");
      await warn.locator("button", { hasText: "Show it anyway" }).click();
      await until(async () => (await area.inputValue()).includes("password: ui-smoke"), "secrets after confirming");
      // Leaving the page hides them again.
      await go("profile");
      await until(async () => (await area.inputValue()).includes("Tokyo 01"), "profile YAML again");
      if ((await area.inputValue()).includes("password: ui-smoke")) throw new Error("secrets still shown after leaving the page");
    });

    // #293: many warnings of one kind are one expandable line, and the
    // Check/Save result stays pinned above the editor instead of being a
    // toast the warnings push away.
    await step(page, problems, shots, "Profile result pinned above the editor, warnings grouped", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      try {
        await go("profile");
        const area = page.locator("main textarea");
        await until(async () => (await area.inputValue()).includes("Tokyo 01"), "profile YAML");
        const extra = [
          "overrides:",
          "  - name: Smoke fixes",
          "    scope: all",
          "    nodes:",
          `      remove: [${Array.from({ length: 12 }, (_, i) => `"^nomatch${i}"`).join(", ")}]`,
          "smoke_unknown_a: 1",
          "smoke_unknown_b: 2",
        ].join("\n");
        await area.fill(`${(await area.inputValue()).trimEnd()}\n${extra}\n`);
        await page.click("main button:has-text('Check')");
        const bar = page.locator("main [data-result]");
        await bar.waitFor();
        if ((await bar.getAttribute("data-result")) !== "ok") throw new Error(`check failed: ${await bar.innerText()}`);
        await until(async () => (await bar.innerText()).includes("12 override warnings"), "12 override warnings in one line");
        if (!(await bar.innerText()).includes("2 unknown profile keys")) throw new Error("unknown keys not grouped");
        if (await page.locator("[data-toast=warn], [data-toast=error]").count()) throw new Error("warnings shown as toasts");
        await bar.locator("button", { hasText: "12 override warnings" }).click();
        await until(async () => (await bar.locator("li").count()) === 12, "the 12 warnings listed when opened");
        await page.screenshot({ path: path.join(shots, "profile-result-check.png") });
        await page.click("main button:has-text('Save')");
        await until(async () => (await bar.innerText()).startsWith("Saved"), "Saved pinned above the editor");
        if (!(await bar.innerText()).includes("12 override warnings")) throw new Error("save result lost its warnings");
        if (await page.locator("[data-toast=warn], [data-toast=error]").count()) throw new Error("save warnings shown as toasts");
        await page.screenshot({ path: path.join(shots, "profile-result-saved.png") });
        await bar.locator("button[aria-label=Close]").click();
        await until(async () => (await bar.count()) === 0, "result closed");
      } finally {
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
      }
    });

    // #295: a policy group is created, renamed and deleted from the Policy
    // groups page; a rename lists what follows it; deleting a group a rule
    // uses is refused, naming the rule.
    await step(page, problems, shots, "LAN password: set in Settings, shown on Devices only when asked (the QR too), changed, turned off", async () => {
      const pass = "s3cret-pw:1";
      // A LAN address of its own, so the page looks the same on any
      // machine; the auth comes from the daemon as it is.
      const fakeAddr = async (pg) =>
        pg.route(/\/v1\/lan(\?|$)/, async (route) => {
          const res = await route.fetch();
          route.fulfill({ response: res, json: { ...(await res.json()), addresses: [{ ip: "192.168.1.20", interface: "en0" }], gateway: undefined } });
        });
      try {
        await api("PATCH", "/v1/settings", { allow_lan: true });
        await go("settings");
        const sw = page.getByRole("switch", { name: "Require a password" });
        await sw.waitFor();
        await sw.click();
        await page.locator("[data-lan-user]").fill("phone");
        await page.locator("[data-lan-password]").fill(pass);
        await page.getByRole("button", { name: "Turn on", exact: true }).click();
        await until(async () => {
          const st = await api("GET", "/v1/settings");
          return st.lan_user === "phone" && st.lan_password_set;
        }, "saved");
        if (JSON.stringify(await api("GET", "/v1/settings")).includes(pass)) throw new Error("GET /v1/settings shows the password");
        if (JSON.stringify(await api("GET", "/v1/lan")).includes(pass)) throw new Error("GET /v1/lan shows the password without secrets");
        if ((await api("GET", "/v1/lan?secrets=true")).auth?.password !== pass) throw new Error("secrets=true does not give the password");
        // Settings rows, light and dark, both widths.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `lan password settings ${theme} ${width}`);
            try {
              await shot.page.evaluate(() => (location.hash = "settings"));
              await shot.page.reload();
              const row = shot.page.locator("[data-anchor=lan]");
              await row.waitFor();
              await shot.page.getByRole("switch", { name: "Require a password" }).waitFor();
              // The LAN rows at the top of the page.
              await row.evaluate((e) => e.scrollIntoView({ block: "start" }));
              await sleep(300);
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`${theme} ${width}px: ${found.join("; ")}`);
              await shot.page.screenshot({ path: path.join(shots, `lan-password-settings-${theme}-${width}.png`) });
            } finally {
              await shot.ctx.close();
            }
          }
        // Devices: the username; the password and the QR wait for Show.
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const shot = await newPage(browser, base, theme, width, () => `lan password devices ${theme} ${width}`);
            try {
              await fakeAddr(shot.page);
              await shot.page.evaluate(() => (location.hash = "devices"));
              await shot.page.reload();
              const auth = shot.page.locator("[data-lan-auth]");
              await auth.getByText("phone").waitFor();
              if ((await shot.page.content()).includes(pass)) throw new Error("the page has the password before Show");
              await shot.page.locator("[data-lan-qr-hidden]").waitFor();
              await shot.page.getByText("Devices that use gateway mode or reach Linker through enhanced mode are not asked").waitFor();
              const card = shot.page.locator("section", { has: auth });
              const found = await overflow(shot.page);
              if (found.length) throw new Error(`${theme} ${width}px: ${found.join("; ")}`);
              await sleep(300);
              await card.screenshot({ path: path.join(shots, `lan-password-devices-${theme}-${width}.png`) });
              await shot.page.locator("[data-lan-reveal]").click();
              await shot.page.locator("[data-lan-password-shown]").getByText(pass, { exact: true }).waitFor();
              await shot.page.locator("[data-lan-qr=auth]").waitFor();
              await sleep(300);
              await card.screenshot({ path: path.join(shots, `lan-password-devices-shown-${theme}-${width}.png`) });
              // Hide again.
              await shot.page.locator("[data-lan-reveal]").click();
              await shot.page.locator("[data-lan-qr-hidden]").waitFor();
            } finally {
              await shot.ctx.close();
            }
          }
        // A new password from its row; the username stays.
        await go("settings");
        const change = page.locator("[data-lan-password-change]");
        await change.fill("another-pw");
        await change.press("Enter");
        await until(async () => (await api("GET", "/v1/lan?secrets=true")).auth?.password === "another-pw", "password changed");
        if ((await api("GET", "/v1/settings")).lan_user !== "phone") throw new Error("the username changed with the password");
        // Off: no username, no password.
        await page.getByRole("switch", { name: "Require a password" }).click();
        await until(async () => (await api("GET", "/v1/settings")).lan_user === "", "turned off");
        if ((await api("GET", "/v1/lan")).auth) throw new Error("still asks for a password");
      } finally {
        await api("PATCH", "/v1/settings", { lan_user: "", allow_lan: false }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Devices: name a device, change it and clear it", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      const nameOf = async () => (await api("GET", "/v1/devices")).devices.find((d) => d.ip === "192.0.2.20")?.name || "";
      try {
        await go("devices");
        const row = page.locator("main div.px-5.py-4", { hasText: "192.0.2.20" }).first();
        const pencil = row.getByRole("button", { name: "Name this device" });
        for (const name of ["Living room TV", "Bedroom TV", ""]) {
          await pencil.click();
          await row.getByRole("textbox", { name: "Name this device" }).fill(name);
          await row.getByRole("button", { name: "Save", exact: true }).click();
          await until(async () => (await nameOf()) === name, `named "${name}"`);
          await until(async () => name === "" || (await row.innerText()).includes(name), "shown on the page");
          if (ALL_SHOTS && name === "Bedroom TV") await page.screenshot({ path: path.join(shots, "device-named.png") });
        }
      } finally {
        await api("PUT", "/v1/profile", { yaml: saved.yaml });
      }
    });

    await step(page, problems, shots, "Policy groups: groups inside groups open in place, and a line picked there is really used", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      const names = ["🇭🇰 HK 1", "🇭🇰 HK 2", "🇯🇵 JP 1", "🇯🇵 JP 2"];
      const now = async (n) => (await api("GET", "/v1/status")).groups.find((g) => g.name === n)?.selected;
      try {
        await api("POST", "/v1/nodes/import", { text: lines(names, 23800) });
        const set = (name, proxies) => api("POST", "/v1/groups/set", { group: { name, type: "select", proxies } });
        await set("Main HK", names.slice(0, 2));
        await set("Main JP", names.slice(2));
        await set("Main provider", ["Main HK", "Main JP"]);
        await set("Spare provider", ["Tokyo 01"]);
        await set("Top", ["Spare provider", "Main provider"]);
        await go("policies");
        const card = page.locator('main [data-group="Top"]');
        await card.waitFor();
        if ((await now("Top")) !== "Spare provider") throw new Error("starts elsewhere");
        // The arrow only opens; nothing changes until a member is chosen.
        await card.locator('[data-open-group="Main provider"]').click();
        await card.locator('[data-open-group="Main JP"]').click();
        if ((await now("Top")) !== "Spare provider") throw new Error("opening a group chose it");
        const jp2 = card.locator(`[data-nested="Main JP"] [data-member="${names[3]}"]`);
        for (const width of [1100, 860]) {
          await page.setViewportSize({ width, height: 800 });
          await jp2.scrollIntoViewIfNeeded();
          if (await page.evaluate(() => document.documentElement.scrollWidth > document.documentElement.clientWidth)) throw new Error(`wider than the window at ${width}`);
          if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, `nested-groups-${width}.png`) });
        }
        await page.setViewportSize({ width: 1100, height: 800 });
        // Choosing the line switches all three groups on the way.
        await jp2.click();
        await until(async () => (await now("Main JP")) === names[3] && (await now("Main provider")) === "Main JP" && (await now("Top")) === "Main provider", "every group on the way switched");
        await until(async () => (await card.locator("[data-group-current]").innerText()).includes(names[3]), "the card names the line in use");
        // What is open, and a folded card, are remembered.
        await page.locator('main [data-group="Main HK"] [data-fold]').click();
        await page.reload();
        await jp2.waitFor();
        await until(async () => (await jp2.getAttribute("aria-current")) === "true", "the line is marked");
        if (await page.locator('main [data-group="Main HK"] [data-member]').count()) throw new Error("the folded card opened again");
        await card.locator('[data-open-group="Main provider"]').click();
        await until(async () => (await card.locator("[data-nested]").count()) === 0, "closed again");
      } finally {
        await page.setViewportSize({ width: 1100, height: 800 });
        await page.evaluate(() => Object.keys(localStorage).filter((k) => /^linker\.pol\.(open|fold)\./.test(k)).forEach((k) => localStorage.removeItem(k)));
        await api("PUT", "/v1/profile", { yaml: saved.yaml });
      }
    });

    await step(page, problems, shots, "Subscriptions: a sidebar dot says what needs a look; deleting asks first and can be undone", async () => {
      const name = "Smoke Plan";
      let info = "upload=0; download=95; total=100";
      let down = false;
      const srv = http.createServer((_, res) => {
        if (down) res.writeHead(503);
        else res.setHeader("subscription-userinfo", info);
        res.end(down ? "" : lines(["Plan HK 1", "Plan JP 1"], 25300));
      });
      await listen(srv);
      const subs = () => api("GET", "/v1/subscriptions");
      const update = () => api("POST", "/v1/subscriptions/update", { names: [name] }).catch(() => {});
      const dots = page.locator("aside [data-sub-dot]");
      const why = async (want) => {
        await go("subscriptions");
        await until(async () => (want ? (await dots.count()) === 1 && (await dots.textContent()).includes(want) : (await dots.count()) === 0), `sidebar dot: ${want || "none"}`);
      };
      const dlg = page.locator("[role=dialog]");
      const trash = page.locator(`main button[aria-label="Delete the subscription ${name} and its lines"]`);
      try {
        await api("POST", "/v1/subscriptions/add", { name, url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await why(`${name}: data running low`);
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const at = `${theme} ${width}`;
            const p = await newPage(browser, base, theme, width, () => `subscription dot ${at}`);
            try {
              await p.page.goto(`${base}/#subscriptions`);
              await p.page.reload(); // the app reads the hash on load
              const dot = p.page.locator("aside [data-sub-dot]");
              const adv = p.page.locator("aside button[aria-expanded]");
              await dot.waitFor();
              const entry = p.page.locator("aside button", { has: p.page.locator("[data-sub-dot]") });
              if (!(await entry.innerText()).startsWith("Subscriptions") || !(await entry.getAttribute("title")).includes("data running low")) throw new Error(`${at}: the dot is not on Subscriptions with its reason`);
              await p.page.locator(`main button[aria-label="Delete the subscription ${name} and its lines"]`).click();
              const ask = p.page.locator("[role=dialog]");
              if (!(await ask.innerText()).includes("Its 2 lines go with it")) throw new Error(`${at}: ${await ask.innerText()}`);
              await p.page.screenshot({ path: path.join(shots, `subscription-delete-${theme}-${width}.png`) });
              await ask.getByRole("button", { name: "Cancel", exact: true }).click();
              if (!(await subs()).some((x) => x.name === name)) throw new Error(`${at}: deleted by Cancel`);
              await adv.click();
              await until(async () => (await dot.count()) === 1 && (await adv.locator("[data-sub-dot]").count()) === 1 && (await adv.getAttribute("title")).includes("data running low"), `${at}: the dot on the folded Advanced`);
              await p.page.screenshot({ path: path.join(shots, `subscription-dot-${theme}-${width}.png`) });
              const wide = await overflow(p.page);
              if (wide.length) throw new Error(`${at}: ${wide.join(", ")}`);
              if (p.problems.length) throw new Error(`${at}: ${p.problems.join("; ")}`);
            } finally {
              await p.ctx.close();
            }
          }

        // Fixed at the provider: gone after an update on the page.
        info = "upload=0; download=5; total=100";
        await page.locator(`main button[aria-label="Update ${name} now"]`).click();
        await until(async () => (await dots.count()) === 0, "the dot goes away with the problem");
        info = `upload=0; download=5; total=100; expire=${Math.floor(Date.now() / 1000) + 3 * 86400 - 60}`;
        await update();
        await why(`${name}: expires in`);
        info = "upload=0; download=5; total=100";
        await update();
        down = true;
        await update();
        await update();
        await why("");
        await update();
        await why(`${name}: the last 3 updates failed`);

        // Deleted while the address is down: Undo says so and changes nothing.
        await trash.click();
        await dlg.locator("[data-delete-confirm]").click();
        await until(async () => !(await subs()).some((x) => x.name === name), "deleted");
        await until(async () => (await dots.count()) === 0, "no dot for a deleted subscription");
        const undo = page.locator("[data-toast=ok]").getByRole("button", { name: "Undo", exact: true });
        await undo.click();
        await page.locator("[data-toast=error]", { hasText: "could not be added back now" }).waitFor();
        problems.length = 0; // the refused restore is the point here
        if ((await subs()).some((x) => x.name === name)) throw new Error("added back without its lines");

        // With the address back, Undo brings it and its lines back.
        down = false;
        await api("POST", "/v1/subscriptions/add", { name, url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        await go("subscriptions");
        await trash.click();
        await dlg.locator("[data-delete-confirm]").click();
        await undo.waitFor();
        await page.screenshot({ path: path.join(shots, "subscription-delete-undo.png") });
        await undo.click();
        await until(async () => (await subs()).find((x) => x.name === name)?.nodes === 2, "back with its lines");
        await trash.waitFor();
      } finally {
        if ((await subs()).some((x) => x.name === name)) await api("POST", "/v1/subscriptions/remove", { names: [name] });
        srv.close();
      }
    });

    await step(page, problems, shots, "Lines: Undo after a switch goes back, unless the line changed since", async () => {
      const using = async () => (await api("GET", "/v1/status")).groups.find((g) => g.name === "Proxy").selected;
      const pick = (member) => api("POST", "/v1/groups/select", { group: "Proxy", member });
      const undo = page.locator("[data-toast=ok]").getByRole("button", { name: "Undo", exact: true });
      const row = (n) => page.locator(`main [data-line="${n}"]`);
      const press = (n) => row(n).click({ position: { x: 12, y: 12 } });
      try {
        await pick("Tokyo 01");
        await go("locations");
        await press("US West");
        await until(async () => (await using()) === "US West", "switched");
        await undo.waitFor();
        await page.screenshot({ path: path.join(shots, "line-switch-undo.png") });
        await undo.click();
        await until(async () => (await using()) === "Tokyo 01", "back on the line before");
        await page.locator("[data-toast=ok]", { hasText: "Back to" }).waitFor();

        // A second switch takes the first one's Undo away.
        await until(async () => (await row("Tokyo 01").innerText()).length > 0 && (await undo.count()) === 0, "no Undo of an Undo");
        await page.reload();
        await page.waitForSelector("main h1");
        await press("US West");
        await undo.waitFor();
        await until(async () => (await using()) === "US West", "switched again");
        await page.waitForTimeout(2300); // the page has seen the new choice
        await press("Tokyo 01");
        await until(async () => (await using()) === "Tokyo 01", "and back by hand");
        await until(async () => (await undo.count()) === 1, "one Undo at a time");

        // Changed elsewhere (menu bar, CLI): Undo leaves that choice alone.
        await pick("DIRECT");
        await undo.click();
        await page.locator("[data-toast=info]", { hasText: "changed since" }).waitFor();
        if ((await using()) !== "DIRECT") throw new Error(`Undo replaced a newer choice: ${await using()}`);
      } finally {
        await pick("Tokyo 01");
      }
    });

    await step(page, problems, shots, "Settings: search by Ctrl+F finds rows by name and by other words, in the folded section too", async () => {
      for (const theme of THEMES)
        for (const width of WIDTHS) {
          const at = `${theme} ${width}`;
          const p = await newPage(browser, base, theme, width, () => `settings search ${at}`);
          try {
            await p.page.goto(`${base}/#settings`);
            await p.page.reload();
            await p.page.locator("[data-find-row]").first().waitFor();
            const adv = p.page.locator("[data-advanced-network]");
            const shown = () => p.page.evaluate(() => [...document.querySelectorAll("[data-find-row]")].filter((e) => e.offsetHeight > 0).map((e) => e.innerText.split("\n")[0]));
            const all = (await shown()).length;
            await p.page.keyboard.press("Control+f");
            const input = p.page.locator("[data-search]");
            await until(() => input.evaluate((e) => e === document.activeElement), `${at}: Ctrl+F opens the search`);
            const find = async (q, want, not) => {
              await input.fill(q);
              await sleep(120);
              const got = await shown();
              for (const w of want) if (!got.includes(w)) throw new Error(`${at}: "${q}" misses ${w}: ${got.join(", ")}`);
              for (const w of not) if (got.includes(w)) throw new Error(`${at}: "${q}" shows ${w}`);
              const empty = await p.page.evaluate(() => [...document.querySelectorAll("[data-finding] > .card")].filter((c) => c.offsetHeight > 0 && ![...c.querySelectorAll("[data-find-row]")].some((r) => r.offsetHeight > 0)).length);
              if (empty) throw new Error(`${at}: "${q}" leaves ${empty} empty cards`);
              const wide = await overflow(p.page);
              if (wide.length) throw new Error(`${at}: "${q}": ${wide.join(", ")}`);
            };
            await find("TUN", ["Enhanced mode", "Network stack"], ["Appearance", "Language"]);
            await p.page.screenshot({ path: path.join(shots, `settings-search-${theme}-${width}.png`) });
            await find("开机", ["Open at login"], ["Appearance", "Enhanced mode"]);
            await find("mtu", ["MTU"], ["Appearance"]);
            await find("no such setting", [], ["Appearance"]);
            await p.page.locator("[data-find-none]", { hasText: "no such setting" }).waitFor();
            await p.page.keyboard.press("Escape");
            await until(async () => (await shown()).length === all, `${at}: Esc shows every row again`);
            if (await adv.evaluate((e) => e.open)) throw new Error(`${at}: Advanced network stays open after the search`);
            if (p.problems.length) throw new Error(`${at}: ${p.problems.join("; ")}`);
          } finally {
            await p.ctx.close();
          }
        }
    });

    await step(page, problems, shots, "Checkboxes, radios and drop-downs are the app's own", async () => {
      const srv = http.createServer((_, res) => res.end(lines(["Tick 01"], 25200)));
      await listen(srv);
      const drop = async () => {
        if ((await api("GET", "/v1/subscriptions")).some((x) => x.name === "Smoke Tick")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Tick"] });
      };
      try {
        await api("POST", "/v1/subscriptions/add", { name: "Smoke Tick", url: `http://127.0.0.1:${srv.address().port}/sub`, group: "Proxy", update: true });
        for (const theme of THEMES)
          for (const width of WIDTHS) {
            const at = `${theme} ${width}`;
            const p = await newPage(browser, base, theme, width, () => `checkboxes ${at}`);
            try {
              await p.page.goto(`${base}/#policies`);
              await p.page.reload(); // the app reads the hash on load
              await p.page.locator('main [data-group="Proxy"] button[aria-label="Edit group Proxy"]').click();
              const dlg = p.page.locator("[role=dialog]");
              const box = (name) => dlg.locator("label", { hasText: name }).locator("input[type=checkbox]");
              const tick = box("Smoke Tick");
              await tick.waitFor();
              await p.page.screenshot({ path: path.join(shots, `group-editor-${theme}-${width}.png`) });
              const looks = (el) => el.evaluate((e) => {
                const c = getComputedStyle(e);
                return { appearance: c.appearance, bg: c.backgroundColor, outline: c.outlineStyle, w: e.offsetWidth, h: e.offsetHeight };
              });
              for (const el of [...(await dlg.locator("input[type=checkbox]").all()), dlg.locator("select").first()])
                if ((await looks(el)).appearance !== "none") throw new Error(`${at}: a control drawn by the system in the group editor`);
              // The words are part of the target; the keyboard works too.
              const was = await tick.isChecked();
              await dlg.getByText("Smoke Tick", { exact: true }).click();
              if ((await tick.isChecked()) === was) throw new Error(`${at}: a click on the label does nothing`);
              await tick.focus();
              await p.page.keyboard.press("Space");
              if ((await tick.isChecked()) !== was) throw new Error(`${at}: Space does nothing`);
              await p.page.keyboard.press("Tab");
              await p.page.keyboard.press("Shift+Tab");
              await sleep(200); // colours fade in
              const ring = await looks(tick);
              if (ring.outline !== "solid" || ring.w !== 16 || ring.h !== 16) throw new Error(`${at}: focused checkbox ${JSON.stringify(ring)}`);
              await tick.setChecked(true);
              await sleep(200);
              const on = (await looks(tick)).bg;
              await tick.setChecked(false);
              await sleep(200);
              if (on === (await looks(tick)).bg) throw new Error(`${at}: checked looks like unchecked`);
              const wide = await overflow(p.page);
              if (wide.length) throw new Error(`${at}: ${wide.join(", ")}`);
              if (p.problems.length) throw new Error(`${at}: ${p.problems.join("; ")}`);
            } finally {
              await p.ctx.close();
            }
          }
      } finally {
        await drop();
        srv.close();
      }
    });

    await step(page, problems, shots, "Policy groups: create, rename and delete a group", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      const config = async (name) => (await api("GET", "/v1/groups/config")).groups.find((g) => g.name === name);
      const rule = "DOMAIN-SUFFIX,group-smoke.example,Smoke group";
      try {
        await go("policies");
        await page.locator("main button", { hasText: "New group" }).click();
        const dlg = page.locator("[role=dialog]");
        await dlg.locator("[data-group-name]").fill("Smoke group");
        await dlg.locator("select[aria-label=Type]").selectOption("fallback");
        await dlg.locator("select[aria-label='Test every']").selectOption("5m");
        for (const m of ["Tokyo 01", "US West"]) await dlg.locator("label", { hasText: m }).locator("input[type=checkbox]").check();
        const save = dlg.locator("button.btn-primary", { hasText: "Save" });
        await until(async () => !(await save.isDisabled()), "Save on once the group checks out");
        await page.screenshot({ path: path.join(shots, "group-editor-new.png") });
        await save.click();
        await dlg.waitFor({ state: "detached" });
        const made = await until(() => config("Smoke group"), "the new group in the profile");
        if (made.type !== "fallback" || made.proxies.join(",") !== "Tokyo 01,US West" || made.interval !== "5m") throw new Error(`saved as ${JSON.stringify(made)}`);
        const card = page.locator('main [data-group="Smoke group"]');
        await card.waitFor();

        // A rule uses it: renaming lists the rule, and the rule follows.
        await api("POST", "/v1/rules/add", { rule, position: 0 });
        await card.locator("button[aria-label='Edit group Smoke group']").click();
        await dlg.locator("[data-group-name]").fill("Smoke renamed");
        await until(async () => (await dlg.locator("[data-group-follows]").count()) && (await dlg.locator("[data-group-follows]").innerText()).includes("group-smoke.example"), "the rule listed under the rename");
        await page.screenshot({ path: path.join(shots, "group-editor-rename.png") });
        await until(async () => !(await save.isDisabled()), "Save on for the rename");
        await save.click();
        await dlg.waitFor({ state: "detached" });
        await until(() => config("Smoke renamed"), "renamed in the profile");
        const rules = (await api("GET", "/v1/profile")).yaml;
        if (!rules.includes("group-smoke.example,Smoke renamed") || rules.includes("Smoke group")) throw new Error("the rule did not follow the rename");

        // Still used by the rule: Delete names it and deletes nothing.
        const renamed = page.locator('main [data-group="Smoke renamed"]');
        await renamed.waitFor();
        await renamed.locator("button[aria-label='Delete group Smoke renamed']").click();
        await until(async () => (await dlg.locator("[data-group-delete=in-use]").count()) === 1, "in-use answer");
        if (!(await dlg.innerText()).includes("rule DOMAIN-SUFFIX,group-smoke.example,Smoke renamed")) throw new Error("the rule using it is not named");
        if (await dlg.locator("button", { hasText: "Delete" }).count()) throw new Error("Delete offered for a group in use");
        // The refused dry run is expected (422 and its console line).
        const rest = problems.filter((p) => !/status of 422/.test(p));
        problems.length = 0;
        problems.push(...rest);
        await page.screenshot({ path: path.join(shots, "group-delete-in-use.png") });
        await dlg.locator("button", { hasText: "Close" }).last().click();
        await dlg.waitFor({ state: "detached" });

        // Once nothing uses it, Delete asks and deletes.
        await api("POST", "/v1/rules/remove", { rule: "DOMAIN-SUFFIX,group-smoke.example,Smoke renamed" });
        await renamed.locator("button[aria-label='Delete group Smoke renamed']").click();
        await until(async () => (await dlg.locator("[data-group-delete=ok]").count()) === 1, "ok to delete");
        await dlg.locator("button", { hasText: "Delete" }).click();
        await dlg.waitFor({ state: "detached" });
        await until(async () => !(await config("Smoke renamed")), "group deleted");
        // Groups that overrides add or Linker's own have no Edit button;
        // the profile's own do.
        if (!(await page.locator("main button[aria-label='Edit group Proxy']").count())) throw new Error("no Edit on the profile's Proxy group");
      } finally {
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
      }
    });

    await step(page, problems, shots, "making the main group automatic keeps the lines on the Lines page; a profile left without them gets them back", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      const groups = async () => (await api("GET", "/v1/status")).groups;
      const selected = async (name) => (await groups()).find((g) => g.name === name)?.selected;
      const chosen = await selected("Proxy");
      const lines = page.locator("main [data-line]");
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      const before = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const lost = page.locator("main [data-lines-lost]");
      try {
        // Policy groups > Edit > Type: Automatic, on the main group.
        await go("policies");
        await page.locator("main button[aria-label='Edit group Proxy']").click();
        const dlg = page.locator("[role=dialog]");
        await dlg.locator("select[aria-label=Type]").selectOption("url-test");
        await dlg.locator("[data-main-auto]").waitFor();
        const save = dlg.locator("button.btn-primary", { hasText: "Save" });
        await until(async () => !(await save.isDisabled()), "Save on");
        await page.screenshot({ path: path.join(shots, "main-group-automatic.png") });
        await save.click();
        await dlg.waitFor({ state: "detached" });
        const auto = await until(async () => {
          const s = await selected("Proxy");
          return s !== chosen && s;
        }, "the automatic group chosen");
        const members = (await groups()).find((g) => g.name === auto).members;
        if (members.join(",") !== "Tokyo 01,US West") throw new Error(`${auto} has ${members.join(",")}`);
        await go("locations");
        await until(async () => (await lines.count()) === 2, "both lines on the Lines page");
        if (await lost.count()) throw new Error("the lines are said to be gone");

        // A profile an earlier version left without a main group.
        const now = await api("GET", "/v1/profile");
        const yaml = saved.yaml.replace(/type: select/g, "type: url-test");
        if (yaml === saved.yaml) throw new Error("no select group to change");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml });
        await lost.waitFor();
        for (const [width, scheme] of [
          [1100, "light"],
          [1100, "dark"],
          [860, "light"],
          [860, "dark"],
        ]) {
          await page.setViewportSize({ width, height: 720 });
          await theme(scheme);
          await sleep(200);
          const wide = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth);
          if (wide) throw new Error(`the page is wider than the window at ${width}`);
          await page.screenshot({ path: path.join(shots, `lines-lost-${width}-${scheme}.png`) });
        }
        await lost.locator("button").click();
        await until(async () => (await lines.count()) === 2, "the lines back");
        await lost.waitFor({ state: "detached" });
      } finally {
        await page.setViewportSize({ width: 1100, height: 800 });
        await theme(before);
        const now = await api("GET", "/v1/profile");
        await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
        await api("POST", "/v1/groups/select", { group: "Proxy", member: chosen });
      }
    });

    await step(page, problems, shots, "add and remove a rule on the Rules page", async () => {
      await go("rules");
      await page.click("main button:has-text('New rule')");
      const dlg = page.locator("[role=dialog]");
      await dlg.locator("select[aria-label=Type]").first().selectOption("DOMAIN-KEYWORD");
      await dlg.locator("input[aria-label=Value]").first().fill("ui-smoke");
      await dlg.locator("select[aria-label=Policy]").selectOption("AI");
      await dlg.locator("text=Valid rule").waitFor();
      await dlg.locator("button", { hasText: "Add rule" }).click();
      await dlg.waitFor({ state: "detached" });
      const rules = (await api("GET", "/v1/rules")).rules.map((r) => r.line);
      if (rules[1] !== "DOMAIN-KEYWORD,ui-smoke,AI") throw new Error(`added rule not right after the device rule: ${rules.slice(0, 3).join(" | ")}`);
      const row = page.locator("tbody tr", { hasText: "ui-smoke" });
      await row.hover();
      await row.locator("button[aria-label^='Remove rule']").click();
      await until(async () => !(await api("GET", "/v1/rules")).rules.some((r) => r.line.includes("ui-smoke")), "rule removal");
      await row.waitFor({ state: "detached" });
    });

    await step(page, problems, shots, "Requests: why this line, then a rule for the site, tested again", async () => {
      const host = "www.why-smoke.example";
      const line = "DOMAIN-SUFFIX,why-smoke.example,DIRECT";
      const start = new Date(Date.now() - 60000).toISOString();
      const row = { id: "why1", host, dest_ip: "192.0.2.80", dest_port: "443", network: "tcp", app: "curl", process: "/usr/bin/curl", chain: ["Main", "Tokyo 01"], rule: "final", via: "proxy", upload: 1, download: 2, active: false, start, end: start };
      const fixture = (route) => route.fulfill({ json: { requests: [row], total: 1 } });
      let asked;
      const watch = (req) => { if (req.url().endsWith("/v1/route/explain")) asked = req.postDataJSON(); };
      await page.route(/\/v1\/requests(\?|$)/, fixture);
      page.on("request", watch);
      try {
        await go("requests");
        await page.locator("main [data-request=why1]").locator("button").first().click();
        await page.locator("[data-why]").click();
        // The Rules page has the request filled in and tested.
        const add = page.locator("[data-test-add]");
        await add.waitFor();
        if ((await page.getByLabel("Website or IP to test", { exact: true }).inputValue()) !== host) throw new Error("the request's site is not filled in");
        if (asked?.host !== host || asked.process !== "curl" || asked.port !== 443 || asked.ips?.[0] !== "192.0.2.80") throw new Error(`asked ${JSON.stringify(asked)}`);
        if (!(await add.innerText()).includes("why-smoke.example")) throw new Error("no rule offered for the site");
        await page.screenshot({ path: path.join(shots, "why-this-line.png") });
        await add.click();
        const dlg = page.locator("[role=dialog]");
        await until(async () => (await dlg.locator("input[aria-label=Value]").first().inputValue()) === "why-smoke.example", "the site in the new rule");
        await dlg.locator("select[aria-label=Policy]").selectOption("DIRECT");
        await dlg.locator("text=Valid rule").waitFor();
        await dlg.locator("button", { hasText: "Add rule" }).click();
        await dlg.waitFor({ state: "detached" });
        // Tested again by itself: the new rule wins now.
        await page.locator("main .card", { has: add }).getByText(line, { exact: true }).waitFor();
        await page.locator("[data-test-edit]").click();
        await until(async () => (await dlg.locator("input[aria-label=Value]").first().inputValue()) === "why-smoke.example", "the rule that matched in the editor");
        await page.keyboard.press("Escape");
        await dlg.waitFor({ state: "detached" });
        // Opened later, the page starts empty.
        await go("rules");
        if (await add.count()) throw new Error("the request is still tested");
      } finally {
        await page.unroute(/\/v1\/requests(\?|$)/, fixture);
        page.off("request", watch);
        if ((await api("GET", "/v1/rules")).rules.some((r) => r.line === line)) await api("POST", "/v1/rules/remove", { rule: line });
      }
    });

    await step(page, problems, shots, "importing a configuration keeps the person's own rules", async () => {
      const mine = "DOMAIN-SUFFIX,own-smoke.example,DIRECT";
      await api("POST", "/v1/rules/add", { rule: mine });
      let sent;
      let known = false; // this daemon's profile was written by hand: it cannot tell
      const fixture = async (route) => {
        const req = route.request().postDataJSON();
        if (!req.dry_run) sent = req;
        // Nothing is imported for real: later steps use this profile.
        const real = await (await route.fetch({ postData: JSON.stringify({ ...req, dry_run: true }) })).json();
        await route.fulfill({ json: known ? { ...real, own_rules_known: true, own_rules_kept: true, own_rules: [{ rule: mine }, { rule: "DOMAIN-SUFFIX,gone.example,Old line", problem: "x", missing: "Old line" }] } : real });
      };
      await page.route("**/v1/profile/import-clash", fixture);
      try {
        for (known of [false, true]) {
          await go("locations");
          await page.getByRole("button", { name: "Add", exact: true }).click();
          const dlg = page.getByRole("dialog");
          await dlg.locator("textarea").fill("proxies:\n  - {name: New, type: http, server: 127.0.0.1, port: 9}\nproxy-groups:\n  - {name: Main, type: select, proxies: [New]}\nrules:\n  - MATCH,Main\n");
          await dlg.getByRole("button", { name: "Preview", exact: true }).click();
          const own = dlg.locator("[data-own-rules]");
          await own.waitFor();
          const text = await own.textContent();
          if (!text.includes(mine)) throw new Error(`own rules: ${text}`);
          if (known && (!text.includes("Keep my rule") || !text.includes("Not kept: Old line is no longer there"))) throw new Error(`own rules: ${text}`);
          const box = own.getByRole("checkbox");
          if ((await box.isChecked()) !== known) throw new Error(`keep my rules ticked: ${!known}, Linker knows: ${known}`);
          await own.scrollIntoViewIfNeeded();
          await page.screenshot({ path: path.join(shots, `import-own-rules-${known ? "known" : "old"}.png`) });
          await box.click();
          await dlg.getByRole("button", { name: "Import", exact: true }).click();
          await dlg.waitFor({ state: "detached" });
          if (sent?.keep_rules !== !known) throw new Error(`sent keep_rules ${sent?.keep_rules}`);
        }
      } finally {
        await page.unroute("**/v1/profile/import-clash", fixture);
        await api("POST", "/v1/rules/remove", { rule: mine });
      }
    });

    await step(page, problems, shots, "share a node and export nodes on the Policies page", async () => {
      await go("policies");
      const row = page.locator("tbody tr").filter({ has: page.locator("td:first-child", { hasText: /^Tokyo 01$/ }) });
      await row.hover();
      await row.locator("button[aria-label='Share Tokyo 01']").click();
      const dlg = page.locator("[role=dialog]");
      const link = dlg.locator("textarea");
      await until(async () => (await link.inputValue()).startsWith("ss://"), "placeholder share link");
      const placeholder = await link.inputValue();
      const qr = dlg.locator("svg:has(title)");
      if (await qr.count()) throw new Error("QR code shown without secrets");
      await dlg.locator("[role=switch]").click();
      if (await qr.count()) throw new Error("QR code shown before confirming");
      await dlg.locator("button", { hasText: "Show it anyway" }).click();
      await until(async () => (await link.inputValue()) !== placeholder && (await qr.count()) === 1, "share link with secrets and QR code");
      await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
      await page.click("main button:has-text('Export')");
      await until(async () => (await dlg.locator("textarea").inputValue()).startsWith("# Secrets are placeholders"), "Clash export");
      await dlg.locator("button", { hasText: "sing-box" }).click();
      await until(async () => (await dlg.locator("textarea").inputValue()).includes('"outbounds"'), "sing-box export");
      await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
    });

    await step(page, problems, shots, "route a site on the Sites page, then remove it", async () => {
      await go("sites");
      const before = (await api("GET", "/v1/sites")).sites.length;
      await routeSite(page);
      const sites = await until(async () => {
        const s = (await api("GET", "/v1/sites")).sites;
        return s.find((x) => x.domain === "ui-smoke.test") && s;
      }, "site rule");
      const site = sites.find((x) => x.domain === "ui-smoke.test");
      if (site.route === "off") throw new Error("site saved without a route");
      await api("POST", "/v1/sites/route", { domain: "ui-smoke.test", via: "off" });
      const after = (await api("GET", "/v1/sites")).sites.length;
      if (after !== before) throw new Error(`site rule not removed (${before} -> ${after})`);
    });

    await step(page, problems, shots, "Sites › My sites: a search from 6 sites on finds by name and by choice, says when nothing matches, clears, and fits at two widths", async () => {
      const before = (await api("GET", "/v1/sites")).sites;
      if (before.length >= 6) throw new Error(`${before.length} sites are left from earlier steps, want fewer than 6`);
      const was = await page.evaluate(() => document.documentElement.getAttribute("data-theme"));
      const theme = (v) => page.evaluate((x) => (x ? document.documentElement.setAttribute("data-theme", x) : document.documentElement.removeAttribute("data-theme")), v);
      const added = [["youtube.com", "proxy"], ["docs.github.com", "proxy"], ["bilibili.com", "direct"], ["taobao.com", "direct"], ["news.example.org", "proxy"], ["ads.example.net", "reject"], ["wikipedia.org", "proxy"]];
      try {
        await go("sites");
        const mine = page.locator("main section").filter({ has: page.getByRole("heading", { name: "My sites", exact: true }) });
        await mine.waitFor();
        if (await mine.locator("[data-search-toggle]").count()) throw new Error("a search shows for a short list");
        for (const [domain, via] of added) await api("POST", "/v1/sites/route", { domain, via });
        await go("home");
        await go("sites");
        const total = before.length + added.length;
        const rows = mine.getByRole("button", { name: /^Remove / });
        const shows = async (what, names) => {
          const want = names.map((n) => `Remove ${n}`).sort().join();
          await until(async () => (await rows.evaluateAll((l) => l.map((b) => b.getAttribute("aria-label")).sort().join())) === want, `${what}: ${names.join(", ")}`);
        };
        await mine.locator("[data-search-toggle]").waitFor();
        if ((await rows.count()) !== total) throw new Error(`${await rows.count()} rows, want ${total}`);
        const views = async (name) => {
          for (const width of [1100, 860]) {
            await page.setViewportSize({ width, height: 800 });
            const box = await mine.locator("[data-search]").boundingBox().catch(() => null);
            if (name !== "closed" && !(box?.width >= 220)) throw new Error(`${width}px: the search field is ${box?.width} px wide`);
            for (const v of ["light", "dark"]) {
              await theme(v);
              await sleep(200);
              const found = await overflow(page);
              if (found.length) throw new Error(`${name} ${width}px: ${found.join("; ")}`);
              await mine.getByRole("heading").evaluate((e) => e.scrollIntoView({ block: "center" }));
              await page.screenshot({ path: path.join(shots, `sites-search-${name}-${width}-${v}.png`) });
            }
          }
          await theme(was);
          await page.setViewportSize({ width: 1100, height: 800 });
        };
        await views("closed");
        await page.keyboard.press("/");
        const field = mine.locator("[data-search]");
        await field.fill("TUBE");
        await shows("part of a name", ["youtube.com"]);
        await mine.getByText(`1 of ${total} sites`).waitFor();
        await field.fill("direct");
        await shows("a choice", [...before.filter((s) => s.route === "direct").map((s) => s.domain), "bilibili.com", "taobao.com"]);
        await field.fill("example block");
        await shows("a name and a choice", ["ads.example.net"]);
        await field.fill("example");
        await shows("two names", [...before.filter((s) => s.domain.includes("example")).map((s) => s.domain), "news.example.org", "ads.example.net"]);
        await views("found");
        await field.fill("nothing like this");
        await mine.getByText("No sites match.").waitFor();
        await views("none");
        await mine.locator("[data-no-match]").getByRole("button", { name: "Clear search" }).click();
        await until(async () => (await rows.count()) === total, "all sites again");
        // Adding a site shows it, whatever was searched.
        await page.keyboard.press("/");
        await field.fill("bili");
        await shows("before adding", ["bilibili.com"]);
        await mine.getByRole("textbox").last().fill("added-smoke.test");
        await page.keyboard.press("Enter");
        added.push(["added-smoke.test"]);
        await rows.and(page.getByRole("button", { name: "Remove added-smoke.test" })).waitFor();
        if ((await rows.count()) !== total + 1) throw new Error("the search stayed on after adding a site");
      } finally {
        await theme(was);
        await page.setViewportSize({ width: 1100, height: 800 });
        for (const [domain] of added) await api("POST", "/v1/sites/route", { domain, via: "off" }).catch(() => {});
      }
    });

    await step(page, problems, shots, "Sites page: no page-wide duration; Temporary 1 hour in a row's route menu, then +1 hour and End now on the row", async () => {
      const host = "temp-ui.example";
      await api("POST", "/v1/sites/route", { domain: host, via: "proxy" });
      await go("sites");
      // The duration is no longer a control at the top of the page.
      if (await page.locator("main [data-duration]").count()) throw new Error("a duration control is on the page outside a route menu");
      if (await page.locator('main [role=group][aria-label="Duration"], main [role=group][aria-label="How long"]').count())
        throw new Error("a page-wide duration control is still there");
      const row = page.locator("main div.px-5").filter({ has: page.locator(`button[aria-label="Remove ${host}"]`) });
      await row.waitFor();
      if (await row.locator("[data-temp-tag]").count()) throw new Error("time left shown before any temporary route");
      await row.locator('button[aria-haspopup="menu"]').click();
      const menu = page.locator("[role=menu]");
      await menu.locator("[data-duration]").waitFor();
      // For good by default; Temporary offers the durations and says what it means.
      if ((await menu.locator('[data-duration] button[aria-pressed="true"]').textContent()) !== "Permanent") throw new Error("the menu does not start at Permanent");
      await menu.locator("[data-duration] button", { hasText: "Temporary" }).click();
      await menu.locator("[data-duration] button", { hasText: "1 hour" }).click();
      if (!(await menu.textContent()).includes("goes the way it did before")) throw new Error("no explanation of Temporary");
      await menu.getByRole("menuitem", { name: "Direct" }).click();
      const rule = await until(async () => (await api("GET", "/v1/temporary")).rules.find((x) => x.subject === `site:${host}`), "temporary rule");
      const end = Date.parse(rule.expires);
      if (Math.abs(end - Date.now() - 3600e3) > 120e3) throw new Error(`does not end in an hour: ${rule.expires}`);
      const tag = row.locator("[data-temp-tag]");
      await tag.waitFor();
      if (!/left/.test(await tag.textContent())) throw new Error(`time left not shown: ${await tag.textContent()}`);
      await tag.click();
      await page.getByRole("dialog").locator("button", { hasText: "+1 hour" }).click();
      await until(async () => {
        const r = (await api("GET", "/v1/temporary")).rules.find((x) => x.subject === `site:${host}`);
        return r && Date.parse(r.expires) >= end + 3600e3 - 1000;
      }, "extended by an hour");
      await tag.click();
      await page.getByRole("dialog").locator("button", { hasText: "End now" }).click();
      await until(async () => !(await api("GET", "/v1/temporary")).rules.some((x) => x.subject === `site:${host}`), "ended");
      await tag.waitFor({ state: "detached" });
      await api("POST", "/v1/sites/route", { domain: host, via: "off" });
    });

    await step(page, problems, shots, "Clash config: the import dialog previews what comes in and what it replaces", async () => {
      await go("locations");
      await page.click("main button:has-text('Add')");
      const dlg = page.locator("[role=dialog]");
      await dlg.locator("textarea").fill(`proxies:
  - {name: Smoke SS, type: ss, server: 127.0.0.1, port: 9, cipher: aes-128-gcm, password: ui-smoke}
proxy-groups:
  - {name: Smoke, type: select, proxies: [Smoke SS, DIRECT]}
rules:
  - MATCH,Smoke
`);
      const before = (await api("GET", "/v1/groups")).map((g) => g.name).join(",");
      await dlg.getByRole("button", { name: "Preview", exact: true }).click();
      await dlg.locator("text=/Replaces your \\d+ lines?/").waitFor({ timeout: 5000 });
      await dlg.locator("text=Lines: Smoke SS").waitFor({ timeout: 3000 });
      await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
      if ((await api("GET", "/v1/groups")).map((g) => g.name).join(",") !== before) throw new Error("previewing changed the profile");
    });

    await step(page, problems, shots, "Clash config: this computer's settings are kept unless ticked", async () => {
      const saved = await api("GET", "/v1/profile?secrets=true");
      const status = await api("GET", "/v1/status");
      const settings = await api("GET", "/v1/settings");
      await go("locations");
      await page.click("main button:has-text('Add')");
      const dlg = page.locator("[role=dialog]");
      const other = status.mode === "global" ? "direct" : "global";
      await dlg.locator("textarea").fill(`mode: ${other}
hosts: {smoke-a.test: 10.0.0.2, smoke-b.test: 10.0.0.3}
proxies:
  - {name: Smoke SS, type: ss, server: 127.0.0.1, port: 9, cipher: aes-128-gcm, password: ui-smoke}
proxy-groups:
  - {name: Smoke, type: select, proxies: [Smoke SS, DIRECT]}
rules:
  - MATCH,Smoke
`);
      await dlg.getByRole("button", { name: "Preview", exact: true }).click();
      await dlg.getByText("The config also sets these settings of this computer", { exact: true }).waitFor({ timeout: 5000 });
      const mode = dlg.getByRole("checkbox", { name: "Use the config's Mode" });
      const hosts = dlg.getByRole("checkbox", { name: "Use the config's Hosts" });
      if ((await mode.isChecked()) || (await hosts.isChecked())) throw new Error("a setting is ticked by default");
      await hosts.check();
      await dlg.getByText(/Using the config's 2 entries/).waitFor();
      await page.screenshot({ path: path.join(shots, "import-local-settings.png") });
      await dlg.getByRole("button", { name: "Import", exact: true }).click();
      await dlg.waitFor({ state: "detached" });
      const after = await api("GET", "/v1/settings");
      if ((await api("GET", "/v1/status")).mode !== status.mode) throw new Error("import changed the mode without asking");
      if (after.test_url !== settings.test_url) throw new Error("import changed the test URL");
      if (!after.dns_hosts?.["smoke-a.test"]) throw new Error("ticked hosts were not taken from the config");
      const now = await api("GET", "/v1/profile");
      await api("PUT", "/v1/profile", { revision: now.revision, yaml: saved.yaml });
    });

    await step(page, problems, shots, "enhanced mode where the helper is not running: clear hint, switch stays off, page responsive", async () => {
      await go("settings");
      const status = await api("GET", "/v1/status");
      const sw = page.locator("button[role=switch][aria-label='Enhanced mode']").first();
      await sw.waitFor();
      if (!status.helper) {
        // No Linker Helper on this system: the switch is disabled and says why.
        if (await sw.isEnabled()) throw new Error("switch enabled although the helper is not available");
        await page.locator("text=Not available on this system yet").first().waitFor({ timeout: 3000 });
      } else if (status.helper_setup && status.helper !== "ready") {
        // This Linker cannot install the helper (the CLI daemon, Linux): the
        // page says up front which command starts it, and the switch cannot
        // turn on (so no "preflight" or install error appears).
        if (await sw.isEnabled()) throw new Error("switch can be turned on although the helper must be started by hand");
        const cmd = page.locator("main code", { hasText: status.helper_setup.command });
        await cmd.first().waitFor({ timeout: 3000 });
        if (/installed when you turn this on/.test(await page.locator("main").innerText())) throw new Error("still promises to install the helper");
        log.checks.push({ name: "enhanced mode on this system", command: status.helper_setup.command, mode: status.helper_setup.mode });
        await go("home");
        await page.locator("main button", { hasText: "Start the Linker Helper first" }).first().waitFor({ timeout: 3000 });
      } else {
        // The helper cannot be installed here: turning it on must fail with
        // a message and leave the switch off, without hanging.
        await sw.click();
        const plan = page.locator("[role=dialog] button", { hasText: "Continue" });
        if (await plan.isVisible().catch(() => false)) await plan.click();
        // Error toasts: the preflight check may say it could not run first;
        // the refusal itself must follow and say why.
        const texts = async () => (await page.locator(".border-bad").allInnerTexts()).map((t) => t.replace(/\s+/g, " ").trim());
        const refusal = /not available|not supported|unsupported|cannot install|helper/i;
        let seen = [];
        try {
          await until(async () => (seen = await texts()).some((t) => refusal.test(t)), "a message saying enhanced mode is unavailable", 15000);
        } catch {
          throw new Error(`no clear message; error toasts: ${JSON.stringify(seen)}`);
        }
        log.checks.push({ name: "enhanced mode messages on Linux", texts: seen });
        await until(async () => (await sw.getAttribute("aria-checked")) === "false" && (await sw.isEnabled()), "the switch to settle off", 15000);
        if ((await api("GET", "/v1/status")).tun) throw new Error("status says tun is on");
        // The refused POST /v1/tun is expected (501 and its console line).
        const rest = problems.filter((p) => !/\/v1\/tun\b|status of 501/.test(p));
        problems.length = 0;
        problems.push(...rest);
      }
      await go("home");
    });
    await step(page, problems, shots, "Settings reopens the getting started guide; Skip leaves it", async () => {
      await go("settings");
      await page.getByRole("button", { name: "Open guide", exact: true }).click();
      await page.getByRole("heading", { name: "Get started in three steps" }).waitFor();
      // Lines exist already, so the guide starts at picking one.
      await page.locator('li[aria-current="step"]', { hasText: "Pick a line" }).waitFor();
      await page.screenshot({ path: path.join(shots, "onboarding-reopened.png") });
      // The test lines point at closed ports: each says why it failed.
      await page.getByRole("button", { name: "Test speed", exact: true }).click();
      await until(async () => (await page.locator("[data-line-failure]").count()) > 0, "a failed line says why");
      const why = await page.locator("[data-line-failure]").first().innerText();
      if (!/refused/i.test(why) || /127\.0\.0\.1/.test(why)) throw new Error(`the reason reads: ${why}`);
      await page.screenshot({ path: path.join(shots, "onboarding-failed.png") });
      await page.getByRole("button", { name: "Skip", exact: true }).click();
      await page.getByRole("heading", { name: "Get started in three steps" }).waitFor({ state: "detached" });
      await go("home");
      if (await page.getByRole("heading", { name: "Get started in three steps" }).count()) throw new Error("the guide came back after Skip");
    });
    await step(page, problems, shots, "first run: the guide recommends migrating, imports, and moves on to picking a line", async () => {
      const status = await api("GET", "/v1/status");
      const profile = await api("GET", "/v1/profile");
      await api("PUT", "/v1/profile", { revision: profile.revision, yaml: `mode: rule\nlisten: ${status.listen}\ngroups: [{name: Proxy, type: select, proxies: [DIRECT]}]\nrules: ["MATCH,Proxy"]\n` });
      // A person who never saw the guide and has no lines gets it.
      await page.evaluate(() => localStorage.removeItem("linker.onboarding"));
      await go("home");
      await page.getByRole("heading", { name: "Get started in three steps" }).waitFor();
      const first = page.locator("main section button").first();
      await first.getByText("Recommended", { exact: true }).waitFor();
      if (!/^Move over from /.test((await first.innerText()).trim())) throw new Error(`the first choice is not migration: ${await first.innerText()}`);
      await page.screenshot({ path: path.join(shots, "onboarding-import.png") });
      await first.click();
      const dialog = page.getByRole("dialog");
      await dialog.getByText("Migration fixture", { exact: true }).waitFor();
      await dialog.getByRole("button", { name: "Preview", exact: true }).click();
      await dialog.getByText("1 line · 1 group · 1 rule", { exact: true }).waitFor();
      await dialog.getByRole("button", { name: "Import", exact: true }).click();
      await dialog.waitFor({ state: "detached" });
      if ((await api("GET", "/v1/status")).nodes !== 1) throw new Error("migration did not import the detected node");
      const backups = (await api("GET", "/v1/profile/backups")).backups;
      if (!backups.some(point => point.reason === "before Clash import")) throw new Error("migration did not save its recovery point");
      await page.locator('li[aria-current="step"]', { hasText: "Pick a line" }).waitFor();
      await page.getByRole("button", { name: "Skip", exact: true }).click();
      await page.getByRole("heading", { name: "Get started in three steps" }).waitFor({ state: "detached" });
    });
  } finally {
    await ctx.close();
  }
}

// languageAndKeys: every page in Chinese, Russian or Persian shows no English
// sentences and in English none of theirs (names, addresses and code excepted); dialogs take focus,
// keep Tab inside, close on Esc and give focus back, and Enter in a field
// presses the dialog's main button.
// SIMPLIFIED: characters only Simplified Chinese writes; Traditional pages
// must not show them (the same list the Go tests use).
const SIMPLIFIED = fs
  .readFileSync(path.join(__dirname, "..", "..", "internal", "i18n", "simplified.txt"), "utf8")
  .split("\n")
  .filter((l) => !l.startsWith("#"))
  .join("");
// The language picker names each language in its own words.
const LANG_NAMES = ["English", "中文", "简体中文", "繁體中文", "Русский", "فارسی"];

// ruleSets: the Rules page's rule sets card with a list served locally
// whose address carries tokens in its path and query. The card shows the
// host only, no token anywhere on the page or in the API; the list's first
// copy asks before the core restarts, then shows its rule.
async function ruleSets(browser, base, api, shots) {
  const TOKENS = ["smk7tok3nPath42", "smk8tok3nQuery77"];
  let ready = false;
  const lists = http.createServer((req, res) => {
    if (!ready || !req.url.startsWith(`/sub/${TOKENS[0]}/list.txt`)) {
      res.writeHead(404);
      res.end("not yet");
      return;
    }
    res.writeHead(200, { "Content-Type": "text/plain" });
    res.end("DOMAIN-SUFFIX,smoke-ads.test\n");
  });
  const port = await listen(lists);
  const saved = await api("GET", "/v1/profile?secrets=true");
  const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "rule sets");
  const leaks = async () => {
    const seen = (await page.content()) + JSON.stringify(await api("GET", "/v1/rulesets"));
    const found = TOKENS.filter((x) => seen.includes(x));
    if (found.length) throw new Error(`token text shown: ${found.length} of ${TOKENS.length}`);
  };
  try {
    const url = `http://127.0.0.1:${port}/sub/${TOKENS[0]}/list.txt?key=${TOKENS[1]}`;
    const card = page.getByRole("region", { name: "Rule sets and Geo data" });

    await step(page, problems, shots, "rule sets: a list not downloaded yet, its host only", async () => {
      // The rule goes first, indented like the rules already there.
      const yaml = `${saved.yaml.replace(/^rules:\n( *)- /m, (_, ind) => `rules:\n${ind}- RULE-SET,SmokeList,REJECT\n${ind}- `)}rule_sets:\n  - {name: SmokeList, url: "${url}", format: list}\n`;
      if (/^rule_sets:/m.test(saved.yaml)) throw new Error("the profile already has rule_sets");
      await api("PUT", "/v1/profile", { yaml, revision: saved.revision });
      await page.evaluate(() => (location.hash = "rules"));
      await page.reload();
      await page.waitForSelector("main h1");
      await card.getByText("SmokeList", { exact: true }).waitFor({ timeout: 8000 });
      await card.getByText(`127.0.0.1:${port}`).waitFor({ timeout: 5000 });
      await card.getByText("Not downloaded yet", { exact: false }).first().waitFor({ timeout: 5000 });
      // The start fetched it at once and failed: the card says so, with a retry.
      const banner = card.getByTestId("rule-data");
      await banner.getByText("Could not download SmokeList yet", { exact: false }).waitFor({ timeout: 10000 });
      await banner.getByRole("button", { name: "Try now" }).waitFor({ timeout: 2000 });
      await leaks();
      for (const theme of THEMES)
        for (const width of WIDTHS) {
          const p2 = await newPage(browser, base, theme, width, () => `rule sets ${theme} ${width}`);
          try {
            await p2.page.evaluate(() => (location.hash = "rules"));
            await p2.page.reload();
            const c2 = p2.page.getByRole("region", { name: "Rule sets and Geo data" });
            await c2.getByTestId("rule-data").waitFor({ timeout: 8000 });
            await c2.screenshot({ path: path.join(shots, `rulesets-pending-${theme}-${width}.png`) });
            if (p2.problems.length) throw new Error(`${theme} ${width}: ${p2.problems.join("; ")}`);
          } finally {
            await p2.ctx.close();
          }
        }
    });

    await step(page, problems, shots, "rule sets: a first copy asks before restarting the core", async () => {
      ready = true;
      await card.getByRole("button", { name: "Update SmokeList" }).click();
      const dlg = page.getByRole("dialog");
      await dlg.waitFor({ timeout: 8000 });
      if (!(await dlg.innerText()).includes("SmokeList")) throw new Error("the dialog does not name the list");
      await page.screenshot({ path: path.join(shots, "rulesets-confirm.png") });
      await dlg.getByRole("button", { name: "Update and restart" }).click();
      await until(async () => (await card.innerText()).includes("1 rule") && !(await card.innerText()).includes("Not downloaded"), "the list's first copy", 15000);
      const r = (await api("GET", "/v1/rulesets")).rule_sets.find((x) => x.name === "SmokeList");
      if (r?.loaded !== "local") throw new Error(`loaded = ${r?.loaded}`);
      await until(async () => (await card.getByTestId("rule-data").count()) === 0, "the missing-data note to go", 8000);
      await leaks();
      await card.screenshot({ path: path.join(shots, "rulesets-card.png") });
    });
  } finally {
    await ctx.close();
    const now = await api("GET", "/v1/profile?secrets=true").catch(() => undefined);
    if (now) await api("PUT", "/v1/profile", { yaml: saved.yaml, revision: now.revision }).catch(() => {});
    lists.close();
  }
}

// desktopGateway: gateway mode on the Devices page. Turned on for real it
// says enhanced mode is needed (the smoke profile has none); the working
// state, with the values a phone sets, is drawn from a stubbed /v1/lan in
// both themes and widths. Turned off again at the end.
// fakeModel is an OpenAI-compatible model service on a local port for the
// assistant checks: asked something, it looks where the site goes
// (explain_route), proposes a rule (add_rule), then says to apply the card.
async function fakeModel() {
  const server = http.createServer((req, res) => {
    let body = "";
    req.on("data", (c) => (body += c));
    req.on("end", () => {
      let msgs = [];
      try {
        msgs = JSON.parse(body).messages || [];
      } catch {
        // an empty request is answered like a first one
      }
      const last = msgs[msgs.length - 1] || {};
      res.writeHead(200, { "Content-Type": "text/event-stream" });
      const send = (v) => res.write(`data: ${JSON.stringify(v)}\n\n`);
      const call = (name, args) =>
        send({ choices: [{ index: 0, delta: { tool_calls: [{ index: 0, id: `call_${Date.now()}`, type: "function", function: { name, arguments: JSON.stringify(args) } }] } }] });
      if (last.role === "user") {
        send({ choices: [{ index: 0, delta: { content: "Let me check where it goes." } }] });
        call("explain_route", { host: "assist-smoke.example" });
      } else if (last.role === "tool" && String(last.content).includes('"proposal"')) {
        send({ choices: [{ index: 0, delta: { content: "**Checked.** Apply the card to send `assist-smoke.example` direct:\n\n- it adds one rule\n- Undo puts it back" } }] });
      } else {
        call("add_rule", { rule: "DOMAIN-SUFFIX,assist-smoke.example,DIRECT" });
      }
      send({ choices: [{ index: 0, delta: {}, finish_reason: "stop" }] });
      send({ choices: [], usage: { prompt_tokens: 1200, completion_tokens: 40 } });
      res.end("data: [DONE]\n\n");
    });
  });
  const port = await listen(server);
  return { server, base: `http://127.0.0.1:${port}/v1` };
}

// assistantChecks: the AI assistant page against a local stand-in model.
// The setup card first; then, in light and dark at both widths, a question
// gives tool steps, a reply and a proposal card that changes nothing until
// applied; once: apply, Undo, and the history.
// FAKE_CLAUDE answers like `claude -p --output-format stream-json` and
// keeps its arguments, so the check can see Claude Code's own tools denied.
const FAKE_CLAUDE = `#!/usr/bin/env node
const fs = require("fs");
fs.writeFileSync(ARGS_FILE, JSON.stringify(process.argv.slice(2)));
let input = "";
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", () => {
  const line = (v) => process.stdout.write(JSON.stringify(v) + "\\n");
  line({ type: "system", subtype: "init", session_id: "smoke-session" });
  line({ type: "assistant", session_id: "smoke-session", message: { content: [{ type: "text", text: "Claude Code here: your rules look fine." }] } });
  line({ type: "result", subtype: "success", is_error: false, result: "done", session_id: "smoke-session", total_cost_usd: 0.01 });
});
`;

async function assistantChecks(browser, base, api, shots) {
  if (WEB) {
    const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "assistant-web");
    await step(page, problems, shots, "AI assistant on the LAN web page: off until the router allows it", async () => {
      await page.evaluate(() => (location.hash = "agents"));
      await page.reload();
      await page.getByText("The assistant is off on this web page").waitFor();
      await page.getByText("linker assistant set --lan-web").waitFor();
    });
    await ctx.close();
    return;
  }
  const model = await fakeModel();
  const rules = async () => JSON.stringify(await api("GET", "/v1/rules"));
  try {
    for (const theme of THEMES)
      for (const width of WIDTHS) {
        const first = theme === THEMES[0] && width === WIDTHS[0];
        const { ctx, page, problems } = await newPage(browser, base, theme, width, () => `assistant-${theme}-${width}`);
        try {
          if (width === WIDTHS[0])
            await step(page, problems, shots, `AI assistant: the setup card until a model is set; then the chat (${theme})`, async () => {
              await api("DELETE", "/v1/assistant/conversations/all");
              await api("PATCH", "/v1/assistant", { provider: "anthropic", model: "" });
              await page.evaluate(() => (location.hash = "agents"));
              await page.reload();
              await page.getByText("Set up the assistant").waitFor();
              await page.screenshot({ path: path.join(shots, `assistant-setup-${theme}-${width}.png`) });
              await api("PATCH", "/v1/assistant", { provider: "openai", base_url: model.base, model: "smoke-model" });
              const st = await api("GET", "/v1/assistant");
              if (!st.ready || st.key_set) throw new Error(`not ready: ${JSON.stringify(st)}`);
            });
          await step(page, problems, shots, `AI assistant: a question gives steps, a reply and a proposal that changes nothing yet (${theme}, ${width})`, async () => {
            await api("DELETE", "/v1/assistant/conversations/all");
            await page.evaluate(() => localStorage.removeItem("linker.assistant.conversation"));
            await page.evaluate(() => (location.hash = "agents"));
            await page.reload();
            const box = page.getByRole("textbox", { name: "Ask about your network…" });
            await box.waitFor();
            await page.getByText("What can I help with?").waitFor();
            await box.fill("Send assist-smoke.example direct, my key is sk-test-0123456789abcdefABCDEF");
            await box.press("Enter");
            const card = page.locator("[data-proposal]");
            await card.waitFor({ timeout: 15000 });
            await page.getByText("Apply the card to send").waitFor();
            await page.getByText("1 link or key kept on this computer").waitFor();
            if (!(await card.textContent()).includes("assist-smoke.example")) throw new Error("the card does not show the rule");
            if ((await rules()).includes("assist-smoke.example")) throw new Error("the proposal changed the rules before it was applied");
            const pending = await card.locator(".font-semibold").first().textContent();
            if (!/^Add a rule (at the top|as rule \d+)/.test(pending)) throw new Error(`the pending card reads "${pending}", not what Apply will do`);
            const o = await overflow(page);
            if (o.length) throw new Error(`sideways scroll: ${o.join(", ")}`);
            await page.screenshot({ path: path.join(shots, `assistant-proposal-${theme}-${width}.png`) });
          });
          if (first)
            await step(page, problems, shots, "AI assistant: apply the card, Undo it; the history lists the chat", async () => {
              const card = page.locator("[data-proposal]");
              await card.getByRole("button", { name: "Apply", exact: true }).click();
              await card.getByText("Applied").waitFor();
              await card.getByText(/^Rule added/).waitFor();
              await until(async () => (await rules()).includes("DOMAIN-SUFFIX,assist-smoke.example,DIRECT"), "rule applied");
              await page.screenshot({ path: path.join(shots, `assistant-applied-${theme}-${width}.png`) });
              // Undo restores the recovery point saved before the change. A
              // restore is checked as a whole, and earlier checks leave state
              // it refuses (a saved choice a group no longer has): then Undo
              // says why it can't, which counts too.
              const seen = [];
              page.on("response", (r) => r.url().includes("/v1/profile/restore") && seen.push(`${r.status()} ${new URL(r.url()).pathname}`));
              await card.getByRole("button", { name: "Undo" }).click();
              const undone = await until(async () => {
                if (!(await rules()).includes("assist-smoke.example")) return "undone";
                const why = await page.locator(".border-bad").allTextContents().catch(() => []);
                return why.find((x) => x.trim() !== "");
              }, "Undo removes the rule or says why it can't", 60000).catch((e) => {
                throw new Error(`${e.message} (restore requests: ${seen.join(", ") || "none"})`);
              });
              if (undone !== "undone") await api("POST", "/v1/rules/remove", { rule: "DOMAIN-SUFFIX,assist-smoke.example,DIRECT", if_exists: true });
              // Backups says what the point was saved before, in the page's
              // language; an older point, without a code, keeps its English
              // change after translated words.
              await api("POST", "/v1/profile/checkpoint", { reason: "before the assistant's change: mode set to global" });
              for (const [lang, want, old] of [
                ["en", /^Before the AI assistant's change: Add a rule (at the top|as rule \d+)/, "Before the AI assistant's change: mode set to global"],
                ["zh", /^AI 助手修改前：(在最前面添加一条规则|添加规则，作为第 \d+ 条)/, "AI 助手修改前：mode set to global"],
                ["zh-TW", /^AI 助手修改前：(在最前面新增一條規則|新增規則，作為第 \d+ 條)/, "AI 助手修改前：mode set to global"],
              ]) {
                const shot = await newPage(browser, base, "light", 1100, () => `assistant backup ${lang}`);
                try {
                  await shot.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
                  await shot.page.evaluate(() => (location.hash = "backups"));
                  await shot.page.reload();
                  await shot.page.locator("main p", { hasText: old }).first().waitFor({ timeout: 10000 });
                  await shot.page.locator("main p", { hasText: want }).first().waitFor({ timeout: 10000 });
                  await shot.page.screenshot({ path: path.join(shots, `backups-assistant-reason-${lang}.png`) });
                } finally {
                  await shot.ctx.close();
                }
              }
              await page.getByRole("button", { name: "History" }).click();
              const dialog = page.getByRole("dialog");
              await dialog.getByText("Send assist-smoke.example direct").waitFor();
              if ((await dialog.textContent()).includes("0123456789abcdef")) throw new Error("the history shows the pasted key");
              await page.keyboard.press("Escape");
              await page.getByRole("button", { name: "Assistant settings" }).first().click();
              await page.getByText("Set up the assistant").waitFor();
              await page.getByRole("button", { name: "Cancel" }).click();
              await page.getByRole("textbox", { name: "Ask about your network…" }).waitFor();
            });
        } finally {
          await ctx.close();
        }
      }
    if (process.platform !== "win32") {
      const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "assistant-claude-code");
      try {
        await step(page, problems, shots, "AI assistant: hand chats to Claude Code found on this computer", async () => {
          await api("DELETE", "/v1/assistant/conversations/all");
          const st = await api("GET", "/v1/assistant");
          if (!st.delegates?.some((d) => d.kind === "claude-code")) throw new Error(`Claude Code not found: ${JSON.stringify(st.delegates ?? [])}`);
          await page.evaluate(() => (location.hash = "agents"));
          await page.reload();
          await page.getByRole("button", { name: "Assistant settings" }).first().click();
          await page.getByText("Set up the assistant").waitFor();
          await page.getByRole("button", { name: "Claude Code", exact: true }).click();
          await page.getByText("Linker needs no key").waitFor();
          await page.getByText(/^Found at .*fake-bin/).waitFor();
          if (await page.getByText("API key", { exact: true }).isVisible()) throw new Error("Claude Code asks for a key");
          await page.waitForTimeout(400); // the segmented control's transition
          await page.screenshot({ path: path.join(shots, "assistant-claude-code-setup.png") });
          await page.getByRole("button", { name: "Save", exact: true }).click();
          const box = page.getByRole("textbox", { name: "Ask about your network…" });
          await box.waitFor();
          await page.getByText("Claude Code · Claude Code's default").waitFor();
          await box.fill("Are my rules fine?");
          await box.press("Enter");
          await page.getByText("Claude Code here: your rules look fine.").waitFor({ timeout: 15000 });
          const args = JSON.parse(fs.readFileSync(path.join(OUT, "fake-claude-args.json"), "utf8"));
          for (const want of ["--disallowedTools", "Bash", "--permission-mode", "dontAsk", "mcp__linker"]) {
            if (!args.includes(want)) throw new Error(`Claude Code started without ${want}: ${args.join(" ")}`);
          }
        });
      } finally {
        await ctx.close();
      }
      // The same card in dark, for a look (no further checks).
      const dark = await newPage(browser, base, "dark", 1100, () => "assistant-claude-code-dark");
      try {
        await step(dark.page, dark.problems, shots, "AI assistant: the Claude Code setup card (dark)", async () => {
          await dark.page.evaluate(() => (location.hash = "agents"));
          await dark.page.reload();
          await dark.page.getByRole("button", { name: "Assistant settings" }).first().click();
          await dark.page.getByText("Linker needs no key").waitFor();
          await dark.page.waitForTimeout(400);
          await dark.page.screenshot({ path: path.join(shots, "assistant-claude-code-setup-dark.png") });
        });
      } finally {
        await dark.ctx.close();
      }
    }
  } finally {
    await api("DELETE", "/v1/assistant/conversations/all").catch(() => {});
    await api("PATCH", "/v1/assistant", { provider: "anthropic", model: "", base_url: "" }).catch(() => {});
    model.server.close();
  }
}

async function desktopGateway(browser, base, api, shots) {
  const lan = await api("GET", "/v1/lan");
  if (!lan.desktop_gateway?.supported || lan.gateway?.supported) return;
  const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "desktop-gateway");
  const card = page.locator('main [data-testid="desktop-gateway"]');
  try {
    await step(page, problems, shots, "gateway mode: off, it warns there is no password", async () => {
      await page.evaluate(() => (location.hash = "devices"));
      await page.reload();
      await card.waitFor({ timeout: 8000 });
      await card.getByText("Turn it on only on a network you trust").waitFor({ timeout: 3000 });
    });
    await step(page, problems, shots, "gateway mode: on without enhanced mode asks for it", async () => {
      await card.getByRole("button", { name: "Turn on gateway mode" }).click();
      await card.getByText("Gateway mode works through enhanced mode").waitFor({ timeout: 8000 });
      await card.getByRole("button", { name: "Turn on enhanced mode" }).waitFor({ timeout: 3000 });
      const g = (await api("GET", "/v1/lan")).desktop_gateway;
      if (!g.enabled || g.active || g.reason !== "needs_tun") throw new Error(`status ${JSON.stringify(g)}`);
    });
    await step(page, problems, shots, "gateway mode: the switch turns it off", async () => {
      await card.getByRole("switch", { name: "Gateway mode" }).click();
      await card.getByRole("button", { name: "Turn on gateway mode" }).waitFor({ timeout: 8000 });
      if ((await api("GET", "/v1/lan")).desktop_gateway.enabled) throw new Error("still on");
    });
  } finally {
    await ctx.close();
    await api("POST", "/v1/lan/gateway", { enabled: false }).catch(() => {});
  }
  const active = {
    supported: true, enabled: true, active: true, interface: "en0", dns: false, dns_error: "listen udp 192.168.1.20:53: bind: address already in use",
    addresses: [{ ip: "192.168.1.20", netmask: "255.255.255.0", prefix: 24 }, { ip: "10.0.0.5", netmask: "255.255.0.0", prefix: 16 }],
  };
  for (const theme of THEMES) for (const width of WIDTHS) {
    const { ctx, page, problems } = await newPage(browser, base, theme, width, () => "desktop-gateway-shot");
    await page.route("**/v1/lan", async (route) => {
      const res = await route.fetch();
      route.fulfill({ response: res, json: { ...(await res.json()), desktop_gateway: active } });
    });
    await step(page, problems, shots, `gateway mode: working, the values to set (${theme} ${width})`, async () => {
      await page.evaluate(() => (location.hash = "devices"));
      await page.reload();
      const c = page.locator('main [data-testid="desktop-gateway"]');
      await c.getByText("255.255.255.0").waitFor({ timeout: 8000 });
      await c.getByText("an unused address in 192.168.1.0/24").waitFor({ timeout: 3000 });
      await c.getByText("could not start on port 53").waitFor({ timeout: 3000 });
      await c.scrollIntoViewIfNeeded();
      await c.screenshot({ path: path.join(shots, `devices-gateway-${theme}-${width}.png`) });
    });
    await ctx.close();
  }
}

// killSwitch: Settings › Advanced › Enhanced mode has the kill switch on
// macOS and Linux (not Windows, where GET /v1/settings leaves it out). Off
// by default, its switch saves it; while it blocks (stand-in status) the
// row says so and how to get out.
async function killSwitch(browser, base, api, shots) {
  const before = await api("GET", "/v1/settings");
  if (before.tun_kill_switch === undefined) return;
  const open = async (page) => {
    await page.evaluate(() => (location.hash = "settings"));
    await page.reload();
    await page.waitForSelector("main details");
    await page.evaluate(() => document.querySelectorAll("main details").forEach((d) => (d.open = true)));
    const row = page.locator('main [data-anchor="kill-switch"]');
    await row.waitFor({ timeout: 8000 });
    await row.scrollIntoViewIfNeeded();
    return row;
  };
  {
    const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "kill-switch");
    try {
      await step(page, problems, shots, "kill switch: off by default; its switch turns it on and off", async () => {
        if (before.tun_kill_switch !== false) throw new Error(`default ${before.tun_kill_switch}`);
        const row = await open(page);
        const sw = row.getByRole("switch", { name: "Kill switch" });
        await row.getByText("A Wi-Fi sign-in page").waitFor({ timeout: 3000 });
        await sw.click();
        await until(async () => (await api("GET", "/v1/settings")).tun_kill_switch === true, "saved on");
        // Enhanced mode is off here: on, but it must say it protects nothing.
        await row.getByText("Not active, nothing is blocked: enhanced mode is off").waitFor({ timeout: 8000 });
        if ((await api("GET", "/v1/settings")).kill_switch?.inactive !== "enhanced_mode_off") throw new Error("inactive reason");
        await sw.click();
        await until(async () => (await api("GET", "/v1/settings")).tun_kill_switch === false, "saved off");
      });
    } finally {
      await ctx.close();
      await api("PATCH", "/v1/settings", { tun_kill_switch: false }).catch(() => {});
    }
  }
  for (const theme of THEMES) for (const width of WIDTHS) {
    const { ctx, page, problems } = await newPage(browser, base, theme, width, () => "kill-switch-shot");
    await page.route("**/v1/settings", async (route) => {
      if (route.request().method() !== "GET") return route.continue();
      const res = await route.fetch();
      route.fulfill({ response: res, json: { ...(await res.json()), tun_kill_switch: true, kill_switch: { armed: true, blocking: true } } });
    });
    await step(page, problems, shots, `kill switch: blocking, says how to get out (${theme} ${width})`, async () => {
      const row = await open(page);
      await row.getByText("Blocking now").waitFor({ timeout: 8000 });
      await sleep(300);
      await page.screenshot({ path: path.join(shots, `settings-kill-switch-blocking-${theme}-${width}.png`) });
    });
    await ctx.close();
  }
  for (const theme of THEMES) {
    const { ctx, page, problems } = await newPage(browser, base, theme, 1100, () => "kill-switch-shot");
    await page.route("**/v1/settings", async (route) => {
      if (route.request().method() !== "GET") return route.continue();
      const res = await route.fetch();
      route.fulfill({ response: res, json: { ...(await res.json()), tun_kill_switch: true, kill_switch: { armed: false, inactive: "helper_outdated", error: "this Linker Helper is older than Linker and has no kill switch" } } });
    });
    // As on a Mac, where Linker installs the Helper itself.
    await page.route("**/v1/status", async (route) => {
      const res = await route.fetch();
      const json = await res.json();
      delete json.helper_setup;
      route.fulfill({ response: res, json });
    });
    let installs = 0;
    await page.route("**/v1/helper/install", (route) => {
      installs++;
      route.fulfill({ status: 200, json: {} });
    });
    await step(page, problems, shots, `kill switch: on but not active says so, and offers the Helper update (${theme})`, async () => {
      const row = await open(page);
      await row.getByText("Not active, nothing is blocked: this Linker Helper is older").waitFor({ timeout: 8000 });
      const update = row.getByTestId("helper-update");
      await update.waitFor({ timeout: 8000 });
      await sleep(300);
      await page.screenshot({ path: path.join(shots, `settings-kill-switch-inactive-${theme}-1100.png`) });
      await update.click();
      await until(async () => installs === 1, "the update asked for");
    });
    await ctx.close();
  }
  for (const theme of THEMES) {
    const { ctx, page, problems } = await newPage(browser, base, theme, 1100, () => "kill-switch-shot");
    await step(page, problems, shots, `kill switch: off, what it does (${theme})`, async () => {
      await open(page);
      await sleep(300);
      await page.screenshot({ path: path.join(shots, `settings-kill-switch-${theme}-1100.png`) });
    });
    await ctx.close();
  }
}

// listenersAndSubRules: a sub-rule table made on the Rules page, checked
// before it is saved; a listener on it made in Settings › Advanced, with
// the warning for a port open to other devices without a password, and
// its password never shown.
async function listenersAndSubRules(browser, base, api, shots) {
  const PASSWORD = "smk9listenerPw31";
  const saved = await api("GET", "/v1/profile?secrets=true");
  const port = await freePort();
  const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "listeners");
  const go = async (hash) => {
    await page.evaluate((h) => (location.hash = h), hash);
    await page.reload();
    await page.waitForSelector("main h1");
  };
  // Settings loads before it shows the Advanced section: wait for it.
  const openAdvanced = async (pg = page) => {
    await pg.waitForSelector("[data-advanced-network]", { state: "attached", timeout: 8000 });
    await pg.evaluate(() => document.querySelector("[data-advanced-network]")?.setAttribute("open", ""));
  };
  try {
    const card = page.locator("main [data-sub-rules]");
    await step(page, problems, shots, "sub-rules: a new table without MATCH says it falls back, and saves", async () => {
      await go("rules");
      await card.waitFor({ timeout: 8000 });
      await card.locator("[data-sub-rules-new]").click();
      await card.getByLabel("Name").fill("smoke-work");
      await card.locator("[data-sub-rules-text]").fill("DOMAIN-SUFFIX,corp.example.com,DIRECT\nNETWORK,udp,REJECT");
      await card.locator("[data-sub-rules-fallback]").getByText("falls back to the main rules").waitFor({ timeout: 3000 });
      await card.locator("[data-sub-rules-save]").click();
      await card.locator('[data-sub-rules-tab="smoke-work"]').waitFor({ timeout: 8000 });
      const ts = await api("GET", "/v1/sub-rules");
      const w = ts.find((x) => x.name === "smoke-work");
      if (!w || w.rules.length !== 2) throw new Error(`saved ${JSON.stringify(ts)}`);
    });
    await step(page, problems, shots, "sub-rules: a wrong line is refused before saving, and said so", async () => {
      await card.locator('[data-sub-rules-tab="smoke-work"]').click();
      await card.locator("[data-sub-rules-text]").fill("MATCH,DIRECT\nNETWORK,udp,REJECT");
      await card.locator("[data-sub-rules-save]").click();
      await card.locator("[data-sub-rules-problem]").getByText("MATCH must be the last rule").waitFor({ timeout: 5000 });
      // The refused dry run is expected (422 and its console line).
      const rest = problems.filter((p) => !/status of 422/.test(p));
      problems.length = 0;
      problems.push(...rest);
      const w = (await api("GET", "/v1/sub-rules")).find((x) => x.name === "smoke-work");
      if (w.rules[0] !== "DOMAIN-SUFFIX,corp.example.com,DIRECT") throw new Error("the wrong table was saved");
      await card.getByRole("button", { name: "Cancel" }).click();
    });
    const sec = page.locator("main [data-listeners]");
    await step(page, problems, shots, "listeners: open without a password warns; saved on the sub-rule table", async () => {
      await go("settings");
      await openAdvanced();
      await sec.locator("[data-listener-add]").click();
      const form = sec.locator("[data-listener-form]");
      await form.getByLabel("Name").fill("smoke-lis");
      await form.getByLabel("Address").fill(`0.0.0.0:${port}`);
      await form.locator("[data-listener-form-warning]").getByText("without a password").waitFor({ timeout: 3000 });
      // Saved on this computer only: a test opens no port to the network.
      await form.getByLabel("Address").fill(`127.0.0.1:${port}`);
      if (await form.locator("[data-listener-form-warning]").count()) throw new Error("warning for a loopback address");
      await form.getByRole("radio", { name: "Sub-rule table" }).or(form.getByRole("button", { name: "Sub-rule table" })).first().click();
      await form.getByLabel("Table").selectOption("smoke-work");
      await form.getByLabel("User").fill("me");
      await form.getByLabel("Password").fill(PASSWORD);
      await form.locator("[data-listener-save]").click();
      await sec.locator('[data-listener="smoke-lis"]').waitFor({ timeout: 8000 });
      const l = (await api("GET", "/v1/listeners")).listeners.find((x) => x.name === "smoke-lis");
      if (!l || l.rules !== "smoke-work" || l.users?.[0]?.password !== "***") throw new Error(`saved ${JSON.stringify(l)}`);
      const real = (await api("GET", "/v1/listeners?secrets=true")).listeners.find((x) => x.name === "smoke-lis");
      if (real.users[0].password !== PASSWORD) throw new Error("the password was not saved");
      if ((await page.content()).includes(PASSWORD)) throw new Error("the page shows the password");
    });
    await step(page, problems, shots, "listeners: editing keeps the hidden password", async () => {
      await sec.getByRole("button", { name: "Edit smoke-lis" }).click();
      const form = sec.locator("[data-listener-form]");
      await form.getByRole("button", { name: "One policy" }).or(form.getByRole("radio", { name: "One policy" })).first().click();
      await form.locator("[data-listener-save]").click();
      await until(async () => (await api("GET", "/v1/listeners")).listeners.find((x) => x.name === "smoke-lis")?.policy, "the policy to be saved");
      const real = (await api("GET", "/v1/listeners?secrets=true")).listeners.find((x) => x.name === "smoke-lis");
      if (real.users[0].password !== PASSWORD) throw new Error("editing lost the password");
      // Backups names the point saved before it, in the page's language.
      for (const [lang, want] of [["en", "Before: Listener smoke-lis saved on"], ["zh", "修改前：已保存监听端口 smoke-lis"], ["zh-TW", "修改前：已儲存監聽連接埠 smoke-lis"]]) {
        const shot = await newPage(browser, base, "light", 1100, () => `listener backup ${lang}`);
        try {
          await shot.page.addInitScript((l) => localStorage.setItem("linker.lang", l), lang); // the last one added wins
          await shot.page.evaluate(() => (location.hash = "backups"));
          await shot.page.reload();
          await shot.page.locator("main p", { hasText: want }).first().waitFor({ timeout: 10000 });
          await shot.page.screenshot({ path: path.join(shots, `backups-listener-reason-${lang}.png`) });
        } finally {
          await shot.ctx.close();
        }
      }
    });
    await step(page, problems, shots, "listeners: a speed cap is checked, saved, shown in the row and removed when cleared", async () => {
      const listener = async () => (await api("GET", "/v1/listeners")).listeners.find((x) => x.name === "smoke-lis");
      await sec.getByRole("button", { name: "Edit smoke-lis" }).click();
      let form = sec.locator("[data-listener-form]");
      await form.locator("[data-listener-limit-down]").fill("20");
      await form.locator("[data-listener-limit-up]").fill("fast");
      await form.getByText("Use 0.1 to 100000 Mbit/s").waitFor({ timeout: 3000 });
      if (await form.locator("[data-listener-save]").isEnabled()) throw new Error("a bad cap can be saved");
      await form.locator("[data-listener-limit-up]").fill("5");
      await form.locator("[data-listener-save]").click();
      await until(async () => (await listener())?.limit?.down === 20 && (await listener())?.limit?.up === 5, "the cap to be saved");
      const cap = sec.locator('[data-listener="smoke-lis"] [data-listener-cap]');
      await cap.getByText("cap ↓20 ↑5 Mbit/s").waitFor({ timeout: 5000 });
      await sec.getByRole("button", { name: "Edit smoke-lis" }).click();
      form = sec.locator("[data-listener-form]");
      if ((await form.locator("[data-listener-limit-down]").inputValue()) !== "20") throw new Error("the form does not show the saved cap");
      await form.locator("[data-listener-limit-down]").fill("");
      await form.locator("[data-listener-limit-up]").fill("");
      await form.locator("[data-listener-save]").click();
      await until(async () => !(await listener())?.limit, "the cap to be removed");
      await until(async () => (await cap.count()) === 0, "the row to drop the cap");
      for (const theme of THEMES)
        for (const width of WIDTHS) {
          const p2 = await newPage(browser, base, theme, width, () => `listeners ${theme} ${width}`);
          try {
            await p2.page.evaluate(() => (location.hash = "settings"));
            await p2.page.reload();
            await p2.page.waitForSelector("main h1");
            await openAdvanced(p2.page);
            const s2 = p2.page.locator("main [data-listeners]");
            await s2.locator('[data-listener="smoke-lis"]').waitFor({ timeout: 8000 });
            await s2.locator("[data-listener-add]").click();
            await s2.getByLabel("Address").fill("0.0.0.0:7920");
            await s2.locator("[data-listener-form-warning]").waitFor({ timeout: 3000 });
            await s2.screenshot({ path: path.join(shots, `listeners-${theme}-${width}.png`) });
            await p2.page.evaluate(() => (location.hash = "rules"));
            await p2.page.reload();
            const c2 = p2.page.locator("main [data-sub-rules]");
            await c2.locator('[data-sub-rules-tab="smoke-work"]').click();
            await c2.locator("[data-sub-rules-fallback]").waitFor({ timeout: 5000 });
            await c2.screenshot({ path: path.join(shots, `sub-rules-${theme}-${width}.png`) });
            const wide = await overflow(p2.page);
            if (wide.length) throw new Error(`${theme} ${width}: scrolls sideways: ${wide.join(", ")}`);
            if (p2.problems.length) throw new Error(`${theme} ${width}: ${p2.problems.join("; ")}`);
          } finally {
            await p2.ctx.close();
          }
        }
    });
    await step(page, problems, shots, "sub-rules: a table a listener uses is not deleted", async () => {
      await go("settings");
      await openAdvanced();
      await sec.getByRole("button", { name: "Edit smoke-lis" }).click();
      const form = sec.locator("[data-listener-form]");
      await form.getByRole("button", { name: "Sub-rule table" }).or(form.getByRole("radio", { name: "Sub-rule table" })).first().click();
      await form.getByLabel("Table").selectOption("smoke-work");
      await form.locator("[data-listener-save]").click();
      await until(async () => (await api("GET", "/v1/listeners")).listeners.find((x) => x.name === "smoke-lis")?.rules, "the table to be saved");
      await go("rules");
      await card.locator('[data-sub-rules-tab="smoke-work"]').click();
      await card.getByRole("button", { name: "Delete table" }).click();
      await card.locator("[data-sub-rules-problem]").getByText("still in use").waitFor({ timeout: 5000 });
      // The refused removal is expected (422 and its console line).
      const rest = problems.filter((p) => !/status of 422/.test(p));
      problems.length = 0;
      problems.push(...rest);
      if (!(await api("GET", "/v1/sub-rules")).some((x) => x.name === "smoke-work")) throw new Error("deleted anyway");
    });
  } finally {
    await ctx.close();
    const now = await api("GET", "/v1/profile?secrets=true").catch(() => undefined);
    if (now) await api("PUT", "/v1/profile", { yaml: saved.yaml, revision: now.revision }).catch(() => {});
  }
}

async function languageAndKeys(browser, base, api, shots) {
  for (const lang of ["zh", "zh-TW", "ru", "fa", "en"]) {
    const ctx = await browser.newContext({ viewport: { width: 1100, height: 800 } });
    await ctx.addInitScript(([l]) => {
      localStorage.setItem("linker.lang", l);
      localStorage.setItem("linker.advanced", "1");
      localStorage.setItem("linker.onboarding", "done");
    }, [lang]);
    const page = await ctx.newPage();
    const found = [];
    for (const id of PAGES) {
      await page.goto(`${base}/#${id}`);
      await page.reload();
      await page.waitForSelector("main h1", { timeout: 8000 }).catch(() => {});
      await page.waitForLoadState("networkidle", { timeout: 4000 }).catch(() => {});
      const hits = await page.evaluate(([lang, simplified, langNames]) => {
        const vis = (el) => { const r = el.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(el).visibility !== "hidden"; };
        const texts = [];
        const w = document.createTreeWalker(document.querySelector("main") || document.body, NodeFilter.SHOW_TEXT);
        let n;
        while ((n = w.nextNode())) {
          const el = n.parentElement;
          const t = n.textContent.trim();
          // Code, names and addresses are the same in every language.
          if (!t || !el || !vis(el) || el.closest("textarea, code, pre, .font-mono, input, [translate=no]")) continue;
          texts.push(t);
        }
        for (const el of document.querySelectorAll("main [aria-label], main [placeholder]")) if (vis(el)) for (const a of ["aria-label", "placeholder"]) { const v = el.getAttribute(a); if (v) texts.push(v); }
        const clean = (t) => t.replace(/https?:\/\/\S+|\S+\.\S+|\b[\w-]+:\/\/\S*/g, "");
        const own = texts.filter((t) => !langNames.includes(t));
        const english = (t) => /\b[A-Za-z]{3,}[ ,']+[a-z]{2,}[ ,']+[a-z]{2,}\b/.test(clean(t));
        if (lang === "en") return own.filter((t) => /[\u4e00-\u9fff\u0400-\u04ff\u0600-\u06ff]/.test(t));
        if (lang === "ru" || lang === "fa") return own.filter((t) => english(t) || /[\u4e00-\u9fff]/.test(t));
        if (lang === "zh") return own.filter(english);
        // Traditional: no English sentences and no Simplified-only characters.
        return own.filter((t) => english(t) || [...t].some((c) => simplified.includes(c)));
      }, [lang, SIMPLIFIED, LANG_NAMES]);
      for (const h of hits) found.push(`${id}: ${h.slice(0, 80)}`);
    }
    const name =
      lang === "zh-TW"
        ? "Traditional Chinese pages show no English sentences or Simplified characters"
        : `${{ zh: "Chinese", ru: "Russian", fa: "Persian", en: "English" }[lang]} pages show no text in the other language`;
    if (found.length) bad(name, [...new Set(found)].slice(0, 12).join("; "));
    else ok(name);
    await ctx.close();
  }

  const { ctx, page, problems } = await newPage(browser, base, "light", 1100, () => "keyboard");
  try {
    await step(page, problems, shots, "pages this platform does not offer are hidden (tunnel audit outside macOS)", async () => {
      const features = (await api("GET", "/v1/status")).features ?? {};
      await page.goto(`${base}/#audit`);
      await page.reload();
      await page.waitForSelector("main h1");
      const entry = await page.locator("aside button", { hasText: "Tunnel audit" }).count();
      if (features.network_audit === false) {
        if (entry) throw new Error("the sidebar shows Tunnel audit where it is not offered");
        if (!(await page.locator("aside [aria-current=page]", { hasText: "Home" }).count())) throw new Error("#audit did not go back to Home");
      } else if (!entry) throw new Error("the sidebar hides Tunnel audit where it is offered");
    });
    await step(page, problems, shots, "Linker stops answering mid-session: the offline screen shows retries, then recovers", async () => {
      await page.goto(`${base}/#home`);
      await page.reload();
      await page.waitForSelector("main h1");
      const down = (r) => r.abort("connectionrefused");
      // In a browser (the CLI daemon): the command to start it.
      await page.route("**/v1/status", down);
      const browserTitle = page.getByText("Can't reach the Linker daemon", { exact: true });
      await browserTitle.waitFor({ timeout: 15000 });
      await page.getByText("linker daemon run", { exact: true }).waitFor();
      await page.getByText(/Waited \d+ s · try \d+/).waitFor();
      await page.screenshot({ path: path.join(shots, "offline-browser.png") });
      await page.unroute("**/v1/status", down);
      await browserTitle.waitFor({ state: "detached", timeout: 10000 });
      // In the app: no command, a reconnecting message.
      const app = (r) => r.fulfill({ json: { app: true, restart: true } });
      await page.route("**/v1/app", app);
      await page.route("**/v1/status", down);
      const appTitle = page.getByText("Linker's background isn't responding. Reconnecting…", { exact: true });
      await appTitle.waitFor({ timeout: 15000 });
      if (await page.getByText("linker daemon run", { exact: true }).count()) throw new Error("the app shows the CLI command");
      await page.screenshot({ path: path.join(shots, "offline-app.png") });
      await page.unroute("**/v1/status", down);
      await page.unroute("**/v1/app", app);
      await appTitle.waitFor({ state: "detached", timeout: 10000 });
      // The refused requests are the point of this step.
      const rest = problems.filter((p) => !/v1\/status|ERR_CONNECTION_REFUSED|Failed to load resource/.test(p));
      problems.length = 0;
      problems.push(...rest);
    });
    await step(page, problems, shots, "an outdated Linker Helper in enhanced mode: Home asks to update it, other pages say so, Later hides it until the next start", async () => {
      // Simulated: the smoke daemon has no helper.
      let stale = true;
      let installs = 0;
      const status = async (r) => {
        const res = await r.fetch();
        const json = await res.json();
        if (stale) Object.assign(json, { tun: true, helper: "outdated", helper_stale: true });
        return r.fulfill({ response: res, json });
      };
      const install = async (r) => {
        installs++;
        stale = false;
        const res = await r.fetch({ url: r.request().url().replace("/v1/helper/install", "/v1/status"), method: "GET" });
        return r.fulfill({ response: res, json: await res.json() });
      };
      // Which stage failed, in the error.
      const at = (what, p) => p.catch((e) => {
        throw new Error(`${what}: ${e.message}`);
      });
      // In-app navigation (a reload would start the app again).
      const nav = (label) => page.locator("aside button", { hasText: label }).first().click();
      await page.route("**/v1/status", status);
      await page.route("**/v1/helper/install", install);
      try {
        await page.goto(`${base}/#home`);
        await page.reload();
        const banner = page.locator("[data-testid=helper-stale]");
        await at("banner on Home", banner.waitFor({ timeout: 10000 }));
        await banner.getByText("The Linker Helper is from an older version", { exact: true }).waitFor();
        await page.screenshot({ path: path.join(shots, "helper-stale-home.png") });
        for (const label of ["Apps", "Lines", "Policy groups"]) {
          await nav(label);
          await at(`outdated-helper note on ${label}`, page.locator("main [data-testid=helper-stale-note]").waitFor({ timeout: 10000 }));
        }
        // Later: gone for this session.
        await nav("Home");
        await at("banner back on Home", banner.waitFor());
        await banner.getByRole("button", { name: "Later" }).click();
        await at("banner gone after Later", banner.waitFor({ state: "detached" }));
        await nav("Apps");
        await page.locator("main [data-testid=helper-stale-note]").waitFor();
        await nav("Home");
        await page.locator("main h1").waitFor();
        if (await banner.count()) throw new Error("the banner came back in the same session after Later");
        // The next start asks again; Update now updates and the banner goes.
        await page.reload();
        await at("banner after a restart", banner.waitFor({ timeout: 10000 }));
        await banner.getByRole("button", { name: "Update now" }).click();
        await at(`banner gone after Update now (installs ${installs})`, banner.waitFor({ state: "detached", timeout: 10000 }));
        if (installs !== 1) throw new Error(`helper install called ${installs} times`);
        await at("toast after the update", page.getByText("Linker Helper updated; this version's fixes are active now").waitFor());
        await nav("Apps");
        await page.locator("main h1").waitFor();
        if (await page.locator("main [data-testid=helper-stale-note]").count()) throw new Error("the Apps note stayed after the update");
      } finally {
        await page.unroute("**/v1/status", status);
        await page.unroute("**/v1/helper/install", install);
      }
    });
    await step(page, problems, shots, "the Linker Helper restarted unexpectedly: Home says Linker is reconnecting, then why it gave up", async () => {
      // Simulated: the smoke daemon has no helper.
      let rec = { state: "reconnecting", since: new Date().toISOString() };
      const status = async (r) => {
        const res = await r.fetch();
        const json = await res.json();
        Object.assign(json, { tun: true, helper: "ready", running: false });
        if (rec) json.helper_recovery = rec;
        else delete json.helper_recovery;
        return r.fulfill({ response: res, json });
      };
      await page.route("**/v1/status", status);
      try {
        await page.goto(`${base}/#home`);
        await page.reload();
        const notice = page.locator("[data-testid=helper-recovery]");
        await notice.waitFor({ timeout: 10000 });
        await notice.getByText("Reconnecting…", { exact: true }).waitFor();
        if ((await notice.getAttribute("data-state")) !== "reconnecting") throw new Error("not in the reconnecting state");
        await page.screenshot({ path: path.join(shots, "helper-recovery-reconnecting.png") });
        rec = { state: "failed", since: rec.since, tries: 5, error: "tun: permission denied" };
        await page.reload();
        await notice.getByText("Linker could not reconnect", { exact: true }).waitFor({ timeout: 10000 });
        await notice.getByText(/tun: permission denied/).waitFor();
        await page.screenshot({ path: path.join(shots, "helper-recovery-failed.png") });
        rec = null;
        await page.reload();
        await page.locator("main h1").waitFor();
        await notice.waitFor({ state: "detached", timeout: 10000 });
      } finally {
        await page.unroute("**/v1/status", status);
      }
    });
    await step(page, problems, shots, "enhanced mode saved but not elevated: a slim notice above the status card keeps Home on one screen", async () => {
      // Simulated: Windows' elevated app model after an install or a start
      // at login: enhanced mode is saved (tun) but this process is not
      // elevated, so the core runs in normal mode.
      let restarts = 0;
      const status = async (r) => {
        const res = await r.fetch();
        const json = await res.json();
        Object.assign(json, { tun: true, tun_needs_admin: true, admin_supported: true, helper: "missing", capture: "tun" });
        delete json.admin;
        delete json.helper_setup;
        return r.fulfill({ response: res, json });
      };
      const restart = async (r) => {
        restarts++;
        return r.fulfill({ json: { restarting: true } });
      };
      await page.route("**/v1/status", status);
      await page.route("**/v1/app/restart-as-admin", restart);
      try {
        await page.goto(`${base}/#home`);
        await page.reload();
        const banner = page.locator("[data-testid=tun-needs-admin]");
        await banner.waitFor({ timeout: 10000 });
        await banner.getByText("Enhanced mode needs administrator rights", { exact: true }).waitFor();
        await banner.getByText("Restart as administrator once to turn it on (UAC asks).", { exact: true }).waitFor();
        const m = await banner.evaluate((el) => {
          const r = el.getBoundingClientRect();
          const lines = [...el.querySelectorAll("p")].map((p) => Math.round(p.getBoundingClientRect().height));
          const status = document.querySelector("main section.card");
          const grid = document.querySelector("main .grid.grid-cols-3");
          return {
            h: Math.round(r.height), w: Math.round(r.width), lines, top: Math.round(r.top),
            statusTop: status ? Math.round(status.getBoundingClientRect().top) : -1,
            gridKids: grid ? grid.children.length : -1,
          };
        });
        if (m.lines.length !== 2 || m.lines[0] > 24 || m.lines[1] > 22) throw new Error(`the notice text wraps: ${JSON.stringify(m.lines)}`);
        if (m.h > 64) throw new Error(`the notice is ${m.h}px tall; a slim notice is at most 64`);
        if (m.statusTop < 0 || m.top >= m.statusTop) throw new Error(`the notice is not above the status card: top ${m.top}, status ${m.statusTop}`);
        if (m.gridKids !== 3) throw new Error(`the row of three cards has ${m.gridKids} items (the notice was put in the grid)`);
        // The longer why lives in the tooltip and in Settings.
        const tip = (await banner.getAttribute("title")) || "";
        if (!/elevated process create the virtual network interface/.test(tip)) throw new Error("the notice's tooltip lost the explanation");
        // The lower cards still on screen: not pushed out of the window.
        const lower = await page.evaluate(() => {
          const home = [...document.querySelectorAll("main section")].find((s) => /Fastest lines/.test(s.textContent));
          if (!home) return null;
          const r = home.getBoundingClientRect();
          return { bottom: Math.round(r.bottom), height: Math.round(r.height), inner: window.innerHeight };
        });
        if (!lower || lower.height < 60 || lower.bottom > lower.inner + 1) throw new Error(`Fastest lines squeezed out: ${JSON.stringify(lower)}`);
        await page.screenshot({ path: path.join(shots, "tun-needs-admin-home.png") });
        // The one restart button asks for the UAC restart.
        await banner.getByRole("button", { name: "Restart as administrator" }).click();
        await page.getByText("Restarting Linker as administrator…").first().waitFor({ timeout: 5000 });
        if (restarts !== 1) throw new Error(`restart-as-admin called ${restarts} times, want 1`);
        await page.locator("aside button", { hasText: "Settings" }).first().click();
        await page.getByText("Windows only lets an elevated process create the virtual network interface", { exact: false }).first().waitFor({ timeout: 10000 });
        await page.screenshot({ path: path.join(shots, "tun-needs-admin-settings.png") });
      } finally {
        await page.unroute("**/v1/status", status);
        await page.unroute("**/v1/app/restart-as-admin", restart);
      }
    });
    await step(page, problems, shots, "macOS 13+: the Linker Helper in the app waits for approval; Settings says where and opens System Settings", async () => {
      // Simulated: the smoke daemon has no SMAppService.
      let approves = 0;
      const status = async (r) => {
        const res = await r.fetch();
        const json = await res.json();
        Object.assign(json, { helper: "missing", helper_registration: "requires_approval" });
        return r.fulfill({ response: res, json });
      };
      const approve = async (r) => {
        const res = await r.fetch({ url: r.request().url().replace("/v1/helper/approve", "/v1/status"), method: "GET" });
        await r.fulfill({ response: res, json: await res.json() });
        approves++; // after answering: the route goes once this is seen
      };
      await page.route("**/v1/status", status);
      await page.route("**/v1/helper/approve", approve);
      try {
        await page.goto(`${base}/#settings`);
        await page.reload();
        const line = page.locator("main [data-testid=helper-approval]");
        await line.getByText("Login Items & Extensions", { exact: false }).waitFor({ timeout: 10000 });
        await line.scrollIntoViewIfNeeded();
        if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, "helper-approval-settings.png") });
        await line.getByRole("button", { name: "Open System Settings" }).click();
        await until(async () => approves === 1, "the approve call");
      } finally {
        await page.unroute("**/v1/status", status);
        await page.unroute("**/v1/helper/approve", approve);
      }
    });
    await step(page, problems, shots, "linker:// links: the app asks first; allow with remember, Esc cancels, Settings revokes", async () => {
      // The desktop app's routes, simulated: the CLI daemon has none.
      let pending = { id: "smoke1", expires: new Date(Date.now() + 60000).toISOString(), action: { kind: "mode", mode: "global" } };
      const answers = [];
      const app = (r) => r.fulfill({ json: { app: true, restart: true } });
      const action = (r) => (pending ? r.fulfill({ json: pending }) : r.fulfill({ status: 204, body: "" }));
      const answer = (r) => {
        answers.push({ id: r.request().url().split("/").pop(), ...r.request().postDataJSON() });
        pending = undefined;
        return r.fulfill({ json: { done: true } });
      };
      await page.route("**/v1/app", app);
      await page.route("**/v1/app/action", action);
      await page.route("**/v1/app/action/*", answer);
      await page.route("**/v1/app/clash-links", (r) => r.fulfill({ json: { supported: false, on: false } }));
      await page.goto(`${base}/#home`);
      await page.reload();
      const dlg = page.getByRole("dialog", { name: "Allow this link?" });
      await dlg.getByText("A link from another program or web page wants to:", { exact: true }).waitFor({ timeout: 8000 });
      await dlg.getByText("Switch Linker to Global mode", { exact: true }).waitFor();
      if (await dlg.getByRole("button", { name: "Allow", exact: true }).evaluate((b) => b === document.activeElement)) throw new Error("Allow has the focus: a stray Enter would approve");
      await page.screenshot({ path: path.join(shots, "link-confirm.png") });
      await dlg.getByRole("checkbox", { name: "Don't ask again for mode changes" }).check();
      await dlg.getByRole("button", { name: "Allow", exact: true }).click();
      await dlg.waitFor({ state: "detached" });
      if (JSON.stringify(answers[0]) !== JSON.stringify({ id: "smoke1", allow: true, remember: true })) throw new Error(`answer: ${JSON.stringify(answers[0])}`);
      pending = { id: "smoke2", expires: new Date(Date.now() + 60000).toISOString(), action: { kind: "select", group: "Proxy", member: "Smoke SS" } };
      await dlg.getByText("Use Smoke SS in Proxy", { exact: true }).waitFor({ timeout: 8000 });
      await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
      if (JSON.stringify(answers[1]) !== JSON.stringify({ id: "smoke2", allow: false, remember: false })) throw new Error(`Esc: ${JSON.stringify(answers[1])}`);
      // A temporary route says where the site goes and when that ends.
      const routeEnds = new Date(Date.now() + 3600000);
      pending = { id: "smoke3", expires: new Date(Date.now() + 60000).toISOString(), action: { kind: "route", site: "chat.openai.com", via: "US", for: "1h", until: routeEnds.toISOString() } };
      await dlg.getByText(/^Send chat\.openai\.com through United States until .*\d{2}/).waitFor({ timeout: 8000 });
      await dlg.getByRole("checkbox", { name: "Don't ask again for temporary routes" }).check();
      await page.screenshot({ path: path.join(shots, "link-confirm-route.png") });
      await dlg.getByRole("button", { name: "Allow", exact: true }).click();
      await dlg.waitFor({ state: "detached" });
      if (JSON.stringify(answers[2]) !== JSON.stringify({ id: "smoke3", allow: true, remember: true })) throw new Error(`route: ${JSON.stringify(answers[2])}`);
      // A one-click subscription import: the name and the domain, a warning
      // for http, and no "don't ask again".
      pending = { id: "smoke4", expires: new Date(Date.now() + 60000).toISOString(), action: { kind: "install-config", sub_name: "Air Cloud", sub_host: "http://sub.example.com/…", insecure: true } };
      await dlg.getByText("Add the subscription \u201cAir Cloud\u201d from sub.example.com", { exact: true }).waitFor({ timeout: 8000 });
      await dlg.getByText(/is not encrypted \(http\)/).waitFor();
      if (await dlg.getByRole("checkbox").count()) throw new Error("a subscription import offers \"don't ask again\"");
      await page.screenshot({ path: path.join(shots, "link-confirm-install.png") });
      await dlg.getByRole("button", { name: "Cancel", exact: true }).click();
      await dlg.waitFor({ state: "detached" });
      if (JSON.stringify(answers[3]) !== JSON.stringify({ id: "smoke4", allow: false, remember: false })) throw new Error(`install: ${JSON.stringify(answers[3])}`);
      pending = { id: "smoke5", expires: new Date(Date.now() + 60000).toISOString(), action: { kind: "install-config", sub_name: "Air", sub_host: "https://sub.example.com/…", existing: "Air" } };
      await dlg.getByText("Update your subscription \u201cAir\u201d: you added this address already", { exact: true }).waitFor({ timeout: 8000 });
      if (await dlg.getByText(/not encrypted/).count()) throw new Error("an https import shows the http warning");
      await dlg.getByRole("button", { name: "Allow", exact: true }).click();
      await dlg.waitFor({ state: "detached" });
      if (JSON.stringify(answers[4]) !== JSON.stringify({ id: "smoke5", allow: true, remember: false })) throw new Error(`install existing: ${JSON.stringify(answers[4])}`);
      // Settings lists what runs without asking and can ask again.
      const puts = [];
      const settings = async (r) => {
        try {
          if (r.request().method() === "GET") {
            const res = await r.fetch();
            return await r.fulfill({ response: res, json: { ...(await res.json()), quick_links_trusted: ["mode"] } });
          }
          puts.push(r.request().postDataJSON());
          return await r.fulfill({ json: { applied: true, summary: "settings saved", summary_code: "settings.saved", revision: "x" } });
        } catch {
          // The reload below can cancel a request still being answered;
          // the page asks again.
        }
      };
      await page.route("**/v1/settings", settings);
      await page.goto(`${base}/#settings`);
      await page.reload();
      await page.getByText("Links that run without asking", { exact: true }).waitFor();
      await page.getByRole("button", { name: "Ask again", exact: true }).click();
      await until(async () => puts.length > 0, "the settings to be saved");
      if (JSON.stringify(puts[0].quick_links_trusted) !== "[]") throw new Error(`revoke sent ${JSON.stringify(puts[0].quick_links_trusted)}`);
      await page.unroute("**/v1/settings", settings);
      await page.unroute("**/v1/app/action/*", answer);
      await page.unroute("**/v1/app/action", action);
      await page.unroute("**/v1/app", app);
      await page.unroute("**/v1/app/clash-links");
    });
    await step(page, problems, shots, "in the app, links to other sites open in the browser and a dropped link does not replace the page", async () => {
      const opened = [];
      await page.route("**/v1/app", (r) => r.fulfill({ json: { app: true, restart: true, open: true } }));
      await page.route("**/v1/app/action", (r) => r.fulfill({ status: 204, body: "" }));
      await page.route("**/v1/app/clash-links", (r) => r.fulfill({ json: { supported: false, on: false } }));
      await page.route("**/v1/app/open", (r) => {
        opened.push(r.request().postDataJSON().url);
        return r.fulfill({ json: { opened: true } });
      });
      const asked = page.waitForResponse("**/v1/app");
      await page.goto(`${base}/#home`);
      await page.reload();
      await asked;
      await sleep(500);
      const before = page.url();
      const windows = page.context().pages().length;
      const res = await page.evaluate(() => {
        const click = (href, target) => {
          const a = document.createElement("a");
          a.href = href;
          if (target) a.target = target;
          a.textContent = "x";
          document.body.append(a);
          const went = a.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true }));
          a.remove();
          return went;
        };
        const drop = (on) => {
          const data = new DataTransfer();
          data.setData("text/uri-list", "https://example.com/dropped");
          return on.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: data }));
        };
        const field = document.createElement("input");
        document.body.append(field);
        const out = [click("https://example.com/blank", "_blank"), click("https://example.com/plain"), drop(document.body), drop(field), click("#home")];
        field.remove();
        return out;
      });
      // false: the page kept the click or drop from the web view.
      if (JSON.stringify(res) !== "[false,false,false,true,true]") throw new Error(`handled ${JSON.stringify(res)}`);
      await until(async () => opened.length === 2, "two links opened");
      if (opened.join() !== "https://example.com/blank,https://example.com/plain") throw new Error(`opened ${opened}`);
      if (page.url() !== before || page.context().pages().length !== windows) throw new Error(`the window went to ${page.url()}`);
      for (const p of ["open", "clash-links", "action"]) await page.unroute(`**/v1/app/${p}`);
      await page.unroute("**/v1/app");
    });
    await step(page, problems, shots, "Settings: the clash:// takeover switch (desktop app only) asks the app to turn it on", async () => {
      let state = { supported: true, on: false };
      const puts = [];
      await page.route("**/v1/app", (r) => r.fulfill({ json: { app: true, restart: true } }));
      await page.route("**/v1/app/action", (r) => r.fulfill({ status: 204, body: "" }));
      await page.route("**/v1/app/clash-links", (r) => {
        if (r.request().method() === "PUT") {
          puts.push(r.request().postDataJSON());
          state = { ...state, on: r.request().postDataJSON().on };
        }
        return r.fulfill({ json: state });
      });
      await page.goto(`${base}/#settings`);
      await page.reload();
      const sw = page.getByRole("switch", { name: "Open clash:// links" });
      await sw.waitFor({ timeout: 8000 });
      if ((await sw.getAttribute("aria-checked")) !== "false") throw new Error("the takeover starts on");
      await sw.scrollIntoViewIfNeeded();
      await page.screenshot({ path: path.join(shots, "settings-clash-links.png") });
      await sw.click();
      await until(async () => (await sw.getAttribute("aria-checked")) === "true", "switch on");
      if (JSON.stringify(puts) !== JSON.stringify([{ on: true }])) throw new Error(`puts ${JSON.stringify(puts)}`);
      await page.unroute("**/v1/app/clash-links");
      await page.unroute("**/v1/app/action");
      await page.unroute("**/v1/app");
      // Outside the desktop app the row is not there (and nothing asks for it).
      await page.reload();
      await page.getByRole("switch").first().waitFor();
      if (await page.getByRole("switch", { name: "Open clash:// links" }).count()) throw new Error("the switch shows without the app");
    });
    await step(page, problems, shots, "a server's service (linker server install): desktop-only items give way to a note", async () => {
      await page.route("**/v1/app", (r) => r.fulfill({ json: { app: false, restart: false, server: true } }));
      await page.goto(`${base}/#overview`);
      await page.reload();
      await page.locator("[data-server-proxy]").waitFor({ timeout: 8000 });
      if (await page.getByRole("switch", { name: "System proxy" }).count()) throw new Error("the system proxy switch shows on a server");
      await page.locator("[data-server-proxy]").click();
      await until(async () => page.url().includes("#devices"), "Devices opened");
      await page.goto(`${base}/#settings`);
      await page.reload();
      await page.locator("[data-server-note]").waitFor({ timeout: 8000 });
      for (const name of ["Open at login", "Enhanced mode"]) {
        if (await page.getByRole("switch", { name, exact: true }).count()) throw new Error(`${name} shows on a server`);
      }
      if (await page.locator("[data-advanced-tun]").count()) throw new Error("the TUN settings show on a server");
      await page.locator("[data-server-note]").scrollIntoViewIfNeeded();
      await page.screenshot({ path: path.join(shots, "settings-server.png") });
      await page.unroute("**/v1/app");
      // Not a server: the switches are back.
      await page.reload();
      await page.getByRole("switch", { name: "Open at login" }).waitFor({ timeout: 8000 });
    });

    await step(page, problems, shots, "dialogs: focus moves in, Tab stays inside, Esc closes and gives focus back", async () => {
      await page.goto(`${base}/#locations`);
      await page.reload();
      const add = page.locator("main button", { hasText: "Add" }).first();
      await add.focus();
      await page.keyboard.press("Enter");
      const dlg = page.getByRole("dialog");
      await dlg.waitFor();
      if (!(await dlg.evaluate((d) => d.contains(document.activeElement)))) throw new Error("focus did not move into the dialog");
      for (let i = 0; i < 12; i++) {
        await page.keyboard.press("Tab");
        if (!(await dlg.evaluate((d) => d.contains(document.activeElement)))) throw new Error(`Tab ${i + 1} left the dialog`);
      }
      await page.keyboard.press("Shift+Tab");
      if (!(await dlg.evaluate((d) => d.contains(document.activeElement)))) throw new Error("Shift+Tab left the dialog");
      await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
      if (!(await add.evaluate((b) => b === document.activeElement))) throw new Error("focus did not return to the button that opened the dialog");
    });
    await step(page, problems, shots, "dialogs: Enter in a field presses the main button", async () => {
      await page.goto(`${base}/#subscriptions`);
      await page.reload();
      await page.locator("main button", { hasText: "Add" }).first().click();
      const dlg = page.getByRole("dialog");
      await dlg.waitFor();
      await dlg.locator("input").first().fill("http://127.0.0.1:9/ui-smoke-enter");
      await dlg.locator("input").nth(1).fill("Smoke Enter");
      const sent = page.waitForRequest((r) => r.url().includes("/v1/subscriptions/add") && r.method() === "POST", { timeout: 5000 });
      await page.keyboard.press("Enter");
      await sent;
      // The address is dead, so the first update fails and the dialog stays.
      await page.waitForTimeout(1500);
      if (await dlg.count()) await page.keyboard.press("Escape");
      await dlg.waitFor({ state: "detached" });
      const subs = await api("GET", "/v1/subscriptions");
      if (subs.some((x) => x.name === "Smoke Enter")) await api("POST", "/v1/subscriptions/remove", { names: ["Smoke Enter"] });
      // The dead address's failed refresh is expected.
      const rest = problems.filter((p) => !/ui-smoke-enter|status of 5\d\d|\/v1\/subscriptions\/add/.test(p));
      problems.length = 0;
      problems.push(...rest);
    });
  } finally {
    await ctx.close();
  }
}

// englishCounts checks the English dictionary without a browser: counts
// use the plural form ({n, plural, one {# line} other {# lines}}), so the
// app never says "1 lines" or "line(s)".
function englishCounts() {
  const src = fs.readFileSync(path.join(__dirname, "..", "..", "web", "src", "i18n.tsx"), "utf8");
  const enEnd = src.indexOf('"home.welcome": "欢迎使用 Linker"');
  const en = src.slice(0, src.lastIndexOf("\n};", enEnd));
  const entries = [...en.matchAll(/^\s*"([^"]+)":\s*"((?:[^"\\]|\\.)*)"/gm)].map((m) => [m[1], JSON.parse(`"${m[2]}"`)]);
  // The app's own formatter, taken from the source.
  const start = src.indexOf("export function format(");
  const body = src
    .slice(start, src.indexOf("\n}\n", start) + 3)
    .replace(/export function format\([^)]*\): string/, "function format(s, vars, lang = 'en')")
    .replace("const forms: Record<string, string> = {};", "const forms = {};");
  const format = new Function(`const dir = () => "ltr"; ${body}; return format;`)();
  const countVar = /\{(n|count|nodes|groups|rules|p|g|r|total|kept|renamed|days)\}\s+([a-z]+)\b/g;
  const found = [];
  for (const [key, value] of entries) {
    if (value.includes("(s)")) found.push(`${key}: "(s)"`);
    const plain = value.replace(/\{\w+, plural,(?:[^{}]|\{[^{}]*\})*\}/g, "");
    for (const m of plain.matchAll(countVar)) if (/s$/.test(m[2]) && !["is", "was", "has", "this"].includes(m[2])) found.push(`${key}: "{${m[1]}} ${m[2]}" without a plural form`);
    if (value.includes(", plural,")) {
      const vars = Object.fromEntries([...value.matchAll(/\{(\w+)[,}]/g)].map((m) => [m[1], 1]));
      const one = format(value, vars);
      if (/\b1 [a-z]+s\b/.test(one) && !/\b1 (is|was|has)\b/.test(one)) found.push(`${key}: "${one}" with a count of 1`);
    }
  }
  if (found.length) bad("English counts use plural forms", found.slice(0, 15).join("; "));
  else ok("English counts use plural forms");
}

// The accent colours (LNK-84), as web/src/index.css defines them: Linker
// keeps the choice, every window follows it from the status.
const ACCENTS = {
  mist: { light: "95 115 134", dark: "152 174 198" },
  sage: { light: "94 118 101", dark: "150 182 158" },
  mint: { light: "83 119 116", dark: "142 186 180" },
  clay: { light: "138 105 88", dark: "212 170 148" },
  mono: { light: "18 18 20", dark: "236 236 238" },
};

const accentVar = (page) => page.evaluate(() => getComputedStyle(document.documentElement).getPropertyValue("--accent").trim());

// accentPage opens Settings with the given browser storage already there
// (set once, so reloads keep what the app writes).
async function accentPage(browser, base, theme, width, storage, lang = "en") {
  const ctx = await browser.newContext({ viewport: { width, height: 800 }, colorScheme: theme });
  await ctx.addInitScript(
    ([th, st, lg]) => {
      if (sessionStorage.getItem("accent-init")) return;
      sessionStorage.setItem("accent-init", "1");
      localStorage.setItem("linker.theme", th);
      localStorage.setItem("linker.lang", lg);
      localStorage.setItem("linker.onboarding", "done");
      for (const [k, v] of Object.entries(st)) localStorage.setItem(k, v);
    },
    [theme, storage, lang],
  );
  const page = await ctx.newPage();
  const problems = watch(page, () => `accent ${theme} ${width}`);
  await page.goto(`${base}/#settings`);
  await page.waitForSelector("main [data-accent-choice]");
  return { ctx, page, problems };
}

async function accentChecks(browser, base, api, shots) {
  // Migration: this browser chose clay before Linker kept the accent, and
  // Linker has none yet: the UI hands it over once.
  {
    const st = await api("GET", "/v1/status");
    if (st.accent !== "mist" || st.accent_chosen) bad("accent: none chosen at first (mist)", JSON.stringify([st.accent, st.accent_chosen]));
    else ok("accent: none chosen at first (mist)");
    const { ctx, page, problems } = await accentPage(browser, base, "light", 1100, { "linker.accent": "clay" });
    await step(page, problems, shots, "accent: this browser's earlier choice goes to Linker once", async () => {
      await until(async () => (await api("GET", "/v1/status")).accent === "clay", "Linker to have clay");
      const s = await api("GET", "/v1/settings");
      if (!s.accent_chosen) throw new Error("not chosen");
      if ((await accentVar(page)) !== ACCENTS.clay.light) throw new Error(`--accent ${await accentVar(page)}`);
      if ((await page.evaluate(() => localStorage.getItem("linker.accent.migrated"))) !== "1") throw new Error("not marked migrated");
      // Once: a different colour in this browser's storage now is only a
      // cache, and Linker's comes back.
      await page.evaluate(() => localStorage.setItem("linker.accent", "mint"));
      await page.reload();
      await page.waitForSelector("main [data-accent-choice]");
      await until(async () => (await accentVar(page)) === ACCENTS.clay.light, "clay again after reload");
      await sleep(2500);
      if ((await api("GET", "/v1/status")).accent !== "clay") throw new Error("sent again");
    });
    await ctx.close();
  }
  // Linker already has one: it wins over another browser's old choice.
  {
    await api("PATCH", "/v1/settings", { accent: "sage" });
    const { ctx, page, problems } = await accentPage(browser, base, "dark", 1100, { "linker.accent": "mint" });
    await step(page, problems, shots, "accent: Linker's choice wins over this browser's old one", async () => {
      await until(async () => (await accentVar(page)) === ACCENTS.sage.dark, "sage");
      await sleep(2500);
      if ((await api("GET", "/v1/status")).accent !== "sage") throw new Error("the browser's old choice replaced Linker's");
      if ((await page.evaluate(() => localStorage.getItem("linker.accent"))) !== "sage") throw new Error("cache not updated");
    });
    await ctx.close();
  }
  // Every accent in light and dark, chosen in Settings: the colour in
  // force, Linker's setting, and a second window following on its next
  // status poll (every 2 s).
  for (const theme of THEMES)
    for (const width of WIDTHS) {
      const { ctx, page, problems } = await accentPage(browser, base, theme, width, {});
      const other = await ctx.newPage();
      await other.goto(`${base}/#locations`);
      await other.waitForSelector("main h1");
      for (const [id, want] of Object.entries(ACCENTS)) {
        await step(page, problems, shots, `accent ${id} (${theme}, ${width})`, async () => {
          await page.locator(`main [data-accent-choice="${id}"]`).click();
          await until(async () => (await accentVar(page)) === want[theme], `--accent ${want[theme]}`, 3000);
          if ((await page.locator(`main [data-accent-choice="${id}"]`).getAttribute("aria-checked")) !== "true") throw new Error("swatch not checked");
          await until(async () => (await api("GET", "/v1/status")).accent === id, "Linker to keep it", 3000);
          await until(async () => (await accentVar(other)) === want[theme], "the other window to follow", 5000);
          const sideways = [...(await overflow(page)), ...(await overflow(other))];
          if (sideways.length) throw new Error(sideways.join("; "));
          if (ALL_SHOTS) await page.screenshot({ path: path.join(shots, `accent-${id}-${theme}-${width}.png`) });
        });
      }
      await ctx.close();
    }
  // Another setting changed right after the accent, with Settings open all
  // along, sends only itself: not the accent the page loaded with, nor a
  // setting changed elsewhere meanwhile.
  {
    await api("PATCH", "/v1/settings", { accent: "mist" });
    const { ctx, page, problems } = await accentPage(browser, base, "light", 1100, {});
    await step(page, problems, shots, "accent: stays when another setting is changed right after it", async () => {
      const before = await api("GET", "/v1/settings");
      const ipv6 = page.getByRole("switch", { name: "IPv6" });
      try {
        await page.locator('main [data-accent-choice="clay"]').click();
        await until(async () => (await api("GET", "/v1/status")).accent === "clay", "Linker to have clay", 3000);
        await api("PATCH", "/v1/settings", { update_reminders: !before.update_reminders });
        await page.locator("main details").evaluateAll((ds) => ds.forEach((d) => (d.open = true)));
        await ipv6.click();
        await until(async () => ((await api("GET", "/v1/settings")).ipv6 !== false) !== (before.ipv6 !== false), "IPv6 saved", 5000);
        await sleep(2500); // a status poll
        const after = await api("GET", "/v1/settings");
        if (after.accent !== "clay") throw new Error(`Linker's accent went back to ${after.accent}`);
        if (after.update_reminders === before.update_reminders) throw new Error("a setting changed elsewhere was undone");
        if ((await accentVar(page)) !== ACCENTS.clay.light) throw new Error(`--accent ${await accentVar(page)}`);
        if ((await page.locator('main [data-accent-choice="clay"]').getAttribute("aria-checked")) !== "true") throw new Error("swatch not checked");
      } finally {
        await api("PATCH", "/v1/settings", { ipv6: before.ipv6 !== false, update_reminders: before.update_reminders !== false });
      }
    });
    await ctx.close();
  }
  // With the system theme, the swatches follow a change of the system's
  // light or dark while Settings is open.
  {
    const ctx = await browser.newContext({ viewport: { width: 1100, height: 800 }, colorScheme: "light" });
    await ctx.addInitScript(() => {
      localStorage.setItem("linker.theme", "system");
      localStorage.setItem("linker.lang", "en");
      localStorage.setItem("linker.onboarding", "done");
    });
    const page = await ctx.newPage();
    const problems = watch(page, () => "accent swatches follow the system");
    await page.goto(`${base}/#settings`);
    await page.waitForSelector("main [data-accent-choice]");
    await step(page, problems, shots, "accent: swatches follow a system light/dark change", async () => {
      const swatch = () => page.locator('main [data-accent-choice="sage"]').evaluate((el) => getComputedStyle(el).backgroundColor);
      if ((await swatch()) !== "rgb(94, 118, 101)") throw new Error(`light swatch ${await swatch()}`);
      await page.emulateMedia({ colorScheme: "dark" });
      await until(async () => (await swatch()) === "rgb(150, 182, 158)", "the dark swatch", 3000);
      await page.emulateMedia({ colorScheme: "light" });
      await until(async () => (await swatch()) === "rgb(94, 118, 101)", "the light swatch again", 3000);
    });
    await ctx.close();
  }
  // A failed save puts Linker's colour back.
  {
    const { ctx, page, problems } = await accentPage(browser, base, "light", 860, {});
    await page.route("**/v1/settings", (r) => (r.request().method() === "PATCH" ? r.fulfill({ status: 400, contentType: "application/json", body: JSON.stringify({ error: "bad_request", message: "refused for the test" }) }) : r.continue()));
    const before = (await api("GET", "/v1/status")).accent;
    await step(page, problems, shots, "accent: a failed save shows Linker's colour again", async () => {
      problems.push = () => 0; // the refused request is expected here
      await page.locator('main [data-accent-choice="clay"]').click();
      await until(async () => (await accentVar(page)) === ACCENTS[before].light, `back to ${before}`, 3000);
      if ((await page.locator(`main [data-accent-choice="${before}"]`).getAttribute("aria-checked")) !== "true") throw new Error("swatch not back");
    });
    await ctx.close();
  }
  // The new hint in three languages.
  const hints = { en: "Linker keeps it, so its web page uses it too.", zh: "由 Linker 保存，它的网页也用同一个。", "zh-TW": "由 Linker 保存，它的網頁也用同一個。" };
  for (const [lang, text] of Object.entries(hints)) {
    const { ctx, page, problems } = await accentPage(browser, base, "light", 860, {}, lang);
    await step(page, problems, shots, `accent hint in ${lang}`, async () => {
      await page.getByText(text).waitFor({ timeout: 4000 });
      const sideways = await overflow(page);
      if (sideways.length) throw new Error(sideways.join("; "));
    });
    await ctx.close();
  }
  await api("PATCH", "/v1/settings", { accent: "mist" });
}

// routeSite adds ui-smoke.test on the Sites page with the page's own form.
async function routeSite(page) {
  const input = page.locator("main input[placeholder*='.']").first();
  await input.waitFor();
  await input.fill("ui-smoke.test");
  await input.press("Enter");
}

main().catch((e) => {
  console.error(e);
  process.exit(2);
});
