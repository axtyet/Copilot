// Checks web/src/i18n.tsx: counts take each language's plural form, and the
// system's languages pick one of ours.
// node scripts/check-i18n.mjs
import { build } from "esbuild";

const out = await build({
  entryPoints: [new URL("../src/i18n.tsx", import.meta.url).pathname],
  bundle: true, format: "esm", write: false, platform: "node", external: ["react", "react/jsx-runtime"],
  // Only the pure functions are used here; React stays out.
  plugins: [{ name: "no-react", setup(b) {
    b.onResolve({ filter: /^react/ }, (a) => ({ path: a.path, namespace: "stub" }));
    b.onLoad({ filter: /.*/, namespace: "stub" }, () => ({ contents: "const f = () => ({}); export const createContext = f, useCallback = f, useContext = f, useEffect = f, useState = f, jsx = f, jsxs = f, Fragment = f;" }));
  } }],
});
const { format, systemLang, dateLocale, isZh, dir, chain, keepLTR, textDir } = await import("data:text/javascript;base64," + Buffer.from(out.outputFiles[0].text).toString("base64"));
let bad = 0;
const same = (got, want, what) => {
  if (got === want) return;
  console.error(`${what}: ${JSON.stringify(got)}, want ${JSON.stringify(want)}`);
  bad++;
};
const ru = "{n, plural, one {# сервер} few {# сервера} many {# серверов} other {# сервера}} из {total}";
for (const [n, want] of [[0, "серверов"], [1, "сервер"], [2, "сервера"], [5, "серверов"], [11, "серверов"], [21, "сервер"], [22, "сервера"], [112, "серверов"], [1.5, "сервера"]])
  same(format(ru, { n, total: 9 }, "ru"), `${n} ${want} из 9`, `ru ${n}`);
const en = "{n, plural, one {# line} other {# lines}}";
for (const [n, want] of [[0, "0 lines"], [1, "1 line"], ["1", "1 line"], [21, "21 lines"]]) same(format(en, { n }, "en"), want, `en ${n}`);
for (const [tags, want] of [[["ru-RU", "en-US"], "ru"], [["ru"], "ru"], [["uk-UA", "ru"], "ru"], [["en-GB", "ru"], "en"], [["zh-Hant-HK"], "zh-TW"], [["zh-CN", "ru"], "zh"], [["fr", "de"], "en"], [["fa-IR", "en"], "fa"], [[], "en"]])
  same(systemLang(tags), want, `system ${tags}`);
same(dateLocale("ru"), "ru-RU", "dates");
same(["en", "ru", "fa"].map(dir).join(), "ltr,ltr,rtl", "direction");
// Persian: a value with letters keeps its own direction, a number does not need to.
same(format("{a} از {n}", { a: "1.2 GB", n: 3 }, "fa"), "\u20681.2 GB\u2069 از 3", "fa values");
same(format("{a}", { a: "1.2 GB" }, "en"), "1.2 GB", "en values");
same(chain("en", ["A", "B"]), "A → B", "path");
same(chain("fa", ["A", "B"]), "\u2068A\u2069 ← \u2068B\u2069", "fa path");
same([isZh("en"), isZh("zh"), isZh("zh-TW"), isZh("ru")].join(), "false,true,true,false", "isZh");
const iso = (s) => `\u2068${s}\u2069`;
same(keepLTR("با vless://، ss:// و"), `با ${iso("vless://")}، ${iso("ss://")} و`, "links");
same(keepLTR("فایل .sgmodule و +.lan، *.a.com"), `فایل ${iso(".sgmodule")} و ${iso("+.lan")}، ${iso("*.a.com")}`, "patterns");
same(keepLTR("پایان. Linker"), "پایان. Linker", "a full stop");
same([textDir("Gmail، Maps"), textDir("Gmail، نقشه")].join(), "ltr,", "names only");
if (bad) process.exit(1);
console.log("ok: i18n");
