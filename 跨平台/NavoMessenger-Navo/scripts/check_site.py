"""Check the production Jekyll build with Python 3 and beautifulsoup4.

Usage: python3 scripts/check_site.py /path/to/_site
"""
import json
import sys
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit
from xml.etree import ElementTree

from bs4 import BeautifulSoup


ORIGIN = "https://www.navo.im"
LANGS = ("en", "zh-CN", "ru", "es", "pt-BR", "ar", "fa", "tr", "id", "ja")
PLATFORMS = {"android", "ios", "windows", "macos"}
ROOTS = {lang: "/" if lang == "en" else f"/{lang}/" for lang in LANGS}
TESTNET_TERMS = {
    "en": "testnet", "zh-CN": "测试网", "ru": "тестовой сети", "es": "red de pruebas",
    "pt-BR": "rede de testes", "ar": "شبكة TON التجريبية", "fa": "شبکهٔ آزمایشی",
    "tr": "test ağı", "id": "jaringan uji", "ja": "テストネット",
}


def read_html(site, path):
    file = site / path.lstrip("/")
    if path.endswith("/"):
        file /= "index.html"
    return BeautifulSoup(file.read_text(encoding="utf-8"), "html.parser")


def check_google_tags(doc, path, public=True):
    sources = (
        "https://www.googletagmanager.com/gtm.js?id=GTM-5Q427T4D",
        "https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js?client=ca-pub-8846782544598831",
    )
    for src in sources:
        tags = doc.find_all("script", src=lambda value: value and value.startswith(src.split("?")[0]))
        assert len(tags) == int(public), (path, src, len(tags))
        if public:
            tag = tags[0]
            assert tag.find_parent("head") and tag["src"] == src and tag.has_attr("async"), path
            if src == sources[1]:
                assert tag.get("crossorigin") == "anonymous", path
    init = [s for s in doc.find_all("script", src=False) if "gtag('js'" in (s.string or "")]
    assert len(init) == int(public), path
    if public:
        assert init[0].find_parent("head") and "window.dataLayer" in init[0].string, path


def check_topic(doc, path, lang, entity, catalog_text):
    """Keep the structured article, visible worked example and searchable controls in sync."""
    assert len(doc.select("#example")) == 1, path
    parts = doc.select(
        ".instructions li, #example p, #example dt, #example dd, "
        ".chapter-tip h2, .chapter-tip > p:first-of-type"
    )
    body = entity["articleBody"]
    assert len(parts) >= 6 and all(part.get_text(strip=True) in body for part in parts), path
    for scope in doc.select("article header .scope"):
        assert scope.find(string=True).strip() in body, path
    for prop, key in (("published", "datePublished"), ("modified", "dateModified")):
        times = doc.select(f'meta[property="article:{prop}_time"]')
        assert [t["content"] for t in times] == [entity[key]], path
    labels = doc.select(".guide-labels[data-nosnippet] bdi")
    assert labels and len(labels) == len({el.text for el in labels}), path
    for label in labels:
        assert label["lang"] == ("zh-CN" if lang == "zh-CN" else "en"), path
        assert label.text.strip() and label.text in catalog_text[path], path
    if doc.body["data-section"] == "share":
        alt = doc.select_one(".share-preview img")["alt"]
        assert alt and alt == doc.select_one('meta[property="og:image:alt"]')["content"], path
        assert alt == doc.select_one('meta[name="twitter:image:alt"]')["content"], path


def verify(site, routes):
    sitemap = ElementTree.parse(site / "sitemap.xml")
    urls = [item.text for item in sitemap.findall(".//{*}loc")]
    assert len(urls) == len(routes) * len(LANGS) + 4
    assert len(urls) == len(set(urls)), "Duplicate sitemap URL"
    assert ORIGIN + "/pass.html" not in urls
    assert "google.com, pub-8846782544598831, DIRECT, f08c47fec0942fa0" in (site / "ads.txt").read_text().splitlines()
    for path in ("/pass.html", "/theme/", "/hiso/admin/"):
        check_google_tags(read_html(site, path), path, public=False)
    assert "noindex" in read_html(site, "/pass.html").select_one('meta[name="robots"]')["content"]
    assert ORIGIN + "/sitemap.xml" in (site / "robots.txt").read_text()
    articles = {slug for slug in routes.values() if slug.startswith("guides/") and slug != "guides/"}
    assert len(set(routes.values())) == len(routes), "Duplicate routes"
    retained = {"assistant": "telegram-ai-assistant", "summaries": "telegram-chat-summary",
                "share": "telegram-summary-image", "privacy": "navo-ai-privacy",
                "badge": "navo-community-badges"}
    for key, slug in retained.items():
        assert routes[key] == f"guides/{slug}/", key
    groups = {
        "startai": set("startai aikey aimodels assistant rewrite summaries share autoreply analysis airecords privacy temporary customai memory aifiles voice websearch artwork workspace skills mcp aitasks aiexport aibackup usage".split()),
        "badge": set("badge claim photo motion stock audience drafts showcase poster manage series stats".split()),
        "wallet": set("wallet issue mint pricing gift sale buy recover earnings".split()),
    }
    topics = set.union(*groups.values())
    assert len(topics) == sum(map(len, groups.values()))
    assert {routes[k] for k in topics} <= articles
    topic_text = set()
    ui = json.loads((Path(__file__).resolve().parents[1] / "docs/_data/ui.json").read_text())
    task_guides = {"translate", "logout", "twostep", "timer"}
    scenarios = task_guides | {"devices", "phone", "applock", "poll", "invite", "filter"}
    versioned = scenarios | {"call", "screen", "export", "mini", "privacy", "share"}
    workflows = versioned | {"qr", "login", "notify", "cache", "media", "search", "saved", "schedule"}
    assert {routes[k] for k in workflows} <= articles
    related_guides = set()
    ton_url = "https://ton.app/app/navo"
    ton_labels = set()
    catalog_text = {}
    for lang, root in ROOTS.items():
        catalog = read_html(site, root + routes["guides"])
        catalog_text.update({a["href"]: a["data-match"] for a in catalog.select(".catalog a[data-match]")})
        jumps = [a["href"] for a in catalog.select(".guide-jumps a")]
        assert jumps == ["#" + h["id"] for h in catalog.select("[data-group] h2")], lang
        for hub, members in groups.items():
            group = catalog.find("h2", id="group-" + {
                "startai": "assistantHub", "badge": "badgesHub", "wallet": "testnetHub",
            }[hub])
            assert group and {a["href"] for a in group.parent.select(".catalog a")} == {
                root + routes[key] for key in members
            }, (lang, hub)
        support = read_html(site, root + routes["support"])
        help_urls = {a["href"] for a in support.select(".related a")}
        assert all(root + routes[k] in help_urls for k in ("login", "qr", "notify", "media", "cache")), lang
    titles, descriptions, inbound, expected = set(), set(), set(), set()
    links = 0
    for view, suffix in routes.items():
        paths = {lang: root + suffix for lang, root in ROOTS.items()}
        targets = {lang: ORIGIN + path for lang, path in paths.items()}
        for lang, path in paths.items():
            root, url = ROOTS[lang], targets[lang]
            doc = read_html(site, path)
            check_google_tags(doc, path)
            assert len(doc.select('script[src="/assets/js/site-count.js"]')) == 1, path
            expected.add(url)
            assert url in urls and doc.html["lang"] == lang, path
            assert (doc.html.get("dir") == "rtl") == (lang in ("ar", "fa")), path
            assert doc.body["data-section"] == view, path
            # Ton.app reads the public homepage HTML without executing JavaScript.
            listing = doc.find_all("a", href=ton_url)
            if view == "index":
                assert len(listing) == 1 and listing[0].find_parent("footer"), path
                link = listing[0]
                assert link.get("target") == "_blank" and "noopener" in link.get("rel", []), path
                label = link.get_text(strip=True)
                assert "Ton.app" in label and label not in ton_labels, path
                ton_labels.add(label)
                assert doc.select_one(f'#features a[href="{root + routes["startai"]}"]'), path
                assert doc.select_one(f'.reading-links a[href="{root + routes["summaries"]}"]'), path
                badge = doc.select_one(f'#features a[href="{root + routes["badge"]}"]')
                text = badge.find_parent("article").p.get_text(" ", strip=True)
                assert "TON" in text and "NFT" in text and TESTNET_TERMS[lang] in text, path
            else:
                assert not listing, path
            assert len(doc.select("h1")) == 1 and doc.h1.get_text(strip=True), path
            assert not doc.select('meta[name="robots"][content*="noindex"]'), path
            assert [n["href"] for n in doc.select('link[rel="canonical"]')] == [url], path
            alts = doc.select("link[hreflang]")
            assert len(alts) == len(LANGS) + 1, path
            assert {n["hreflang"]: n["href"] for n in alts} == dict(targets, **{"x-default": targets["en"]}), path
            assert {a["lang"]: a["href"] for a in doc.select(".language-grid a")} == paths, path
            title = doc.title.get_text(strip=True)
            desc = doc.select_one('meta[name="description"]')["content"]
            assert title and desc, path
            assert doc.select_one('meta[property="og:url"]')["content"] == url, path
            assert doc.select_one('meta[property="og:locale"]')["content"].startswith(lang.split("-")[0]), path
            for name, value in (("title", title), ("description", desc)):
                assert doc.select_one(f'meta[property="og:{name}"]')["content"] == value, path
                assert doc.select_one(f'meta[name="twitter:{name}"]')["content"] == value, path
            ids = [n["id"] for n in doc.select("[id]")]
            assert len(ids) == len(set(ids)), (path, [i for i in ids if ids.count(i) > 1])
            for node in doc.select("a[href], use[href], img[src], script[src], link[rel=stylesheet]"):
                ref = node.get("href", node.get("src"))
                assert ref and ref.strip(), (path, node)
                target = urlsplit(urljoin(url, ref))
                if target.netloc != "www.navo.im":
                    continue
                dest = site / unquote(target.path).lstrip("/")
                if target.path.endswith("/"):
                    dest /= "index.html"
                assert dest.is_file(), (path, ref)
                if target.path == path and target.fragment:
                    assert target.fragment in ids, (path, ref)
                if node.name == "a" and target.path != path and not node.has_attr("hreflang"):
                    inbound.add(ORIGIN + target.path)
                links += 1
            schema = [json.loads(n.string) for n in doc.select('script[type="application/ld+json"]')]
            assert schema[0]["inLanguage"] == lang, path
            assert title not in titles and desc not in descriptions, path
            titles.add(title)
            descriptions.add(desc)
            entity = schema[0]
            assert entity["url"] == url and entity["description"] == desc, path
            if view in PLATFORMS or view in ("index", "download"):
                assert entity["@type"] == "WebPage" and entity["name"] == title, path
                assert entity["about"]["@type"] == "SoftwareApplication", path
                assert entity["about"]["downloadUrl"] == ORIGIN + root + "download.html", path
                assert doc.select_one(".release-info"), path
                if view in PLATFORMS:
                    guide = "desktop" if view in {"windows", "macos"} else "accounts"
                    assert doc.select_one(f'.chapter a[href="{root + routes[guide]}"]'), path
                if view in {"index", "download"}:
                    for guide in ("accounts", "desktop"):
                        assert doc.select_one(f'main a[href="{root + routes[guide]}"]'), path
                if view == "download":
                    assert doc.select_one(".home-platforms header p").get_text(strip=True) == desc, path
                continue
            assert entity["name"] == doc.h1.get_text(strip=True), path
            if view == "guides":
                assert entity["@type"] == "CollectionPage", path
                assert {item["url"] for item in entity["hasPart"]} == {ORIGIN + root + s for s in articles}, path
                assert {a["href"] for a in doc.select(".catalog a")} == {
                    root + slug for key, slug in routes.items() if key not in ("guides", "index", "download")
                }, path
            elif view == "support":
                assert entity["@type"] == "ContactPage", path
                assert len(doc.select(".support-checklist li")) == 4, path
                assert doc.select_one('a[href="mailto:support@navo.im"]'), path
            else:
                assert entity["@type"] == "TechArticle" and entity["headline"] == entity["name"], path
                assert entity["datePublished"] <= entity["dateModified"], path
                references = {a["href"] for a in doc.select(".sources a")}
                if view in topics:
                    body = entity["articleBody"]
                    assert body not in topic_text and desc == doc.select_one("article header p").get_text(strip=True), path
                    topic_text.add(body)
                    check_topic(doc, path, lang, entity, catalog_text)
                    assert doc.select_one(".guide-version bdi").text == "Navo 4.3.4", path
                    policy = "/zh-CN/privacy.html" if lang == "zh-CN" else "/privacy.html"
                    assert doc.select_one(f'.chapter-tip a[href="{policy}"]'), path
                    assert doc.select_one(f'.sources a[href="{root}download.html"]').get_text(strip=True), path
                    assert "https://github.com/NavoMessenger/Navo/releases" in references, path
                    if view not in groups["startai"]:
                        assert doc.select_one('.chapter-tip a[href="https://badge.navo.im/"]'), path
                    if "citation" in entity:
                        assert doc.select_one(f'.scope a[href="{entity["citation"]}"]'), path
                    if view in groups:
                        assert {a["href"] for a in doc.select(".topic-index a")} == {
                            root + routes[k] for k in groups[view] - {view}
                        }, path
                    if view in groups["wallet"]:
                        for item in (title, desc, doc.h1.text):
                            assert ui[lang]["testnetHub"] in item, path
                        assert ui[lang]["marketScope"] in doc.select_one("article header").text, path
                else:
                    assert entity["citation"] in references, path
                    assert any("/Navo-Client/blob/" in ref for ref in references), path
                if lang == "fa" and view in ("translation", "fix"):
                    assert doc.select_one(".conversation > p[lang=zh-CN]"), path
                    assert doc.select_one(".conversation details p[lang=en]"), path
                if view == "accounts":
                    image = doc.select_one(".platform-view img")["src"]
                    assert "/mobile/" in image and entity["image"] == ORIGIN + image, path
                    assert doc.select_one('meta[property="og:image"]')["content"] == entity["image"], path
                    assert doc.select_one(".field-check").get_text(strip=True), path
                if view == "desktop":
                    frames = [ORIGIN + img["src"] for img in doc.select(".switch-frames img")]
                    assert len(frames) == 2 and entity["image"] == frames, path
                if view == "share":
                    assert ORIGIN + doc.select_one(".share-preview img")["src"] == entity["image"], path
                if view == "export":
                    assert "4.3.3" in desc and "attachments/42/route.pdf" in doc.select_one("#example").text, path
                if view == "badge":
                    assert ui[lang]["badgeLegacy"] in doc.select_one("article header").text, path
                if view in ("media", "export") and lang in ("ru", "ar", "fa", "tr", "id", "pt-BR"):
                    label = "Auto-download media" if view == "media" else "Export chat history"
                    assert label in doc.select_one("article").text, path
                if view == "summaries":
                    assert len(doc.select(".sequence dd")) == 3, path
                if view in ("call", "screen"):
                    assert len(doc.select(".platform-matrix tbody tr")) == 3, path
                assert entity["articleSection"] in [n.get_text(strip=True) for n in doc.select(".chapters strong")], path
                related_guides.update(a["href"] for a in doc.select(".related a"))
                if view in {"accounts", "desktop"}:
                    other, context = ("desktop", "folders") if view == "accounts" else ("accounts", "logout")
                    assert doc.select_one(f'.related a[href="{root + routes[other]}"]'), path
                    assert doc.select_one(f'.chapter p a[href="{root + routes[context]}"]'), path
                    assert doc.select_one("article header p").get_text(strip=True) == desc, path
                if view in scenarios | {"accounts", "desktop"}:
                    assert doc.select_one("#example details summary").get_text(strip=True), path
                    assert doc.select_one("#example details p").get_text(strip=True), path
                    assert entity["headline"] == doc.h1.get_text(strip=True), path
                if view in versioned:
                    if view in topics:
                        assert doc.select_one(".guide-version"), path
                    elif view not in task_guides:
                        assert "4.3.4" in desc, path
                    else:
                        assert doc.select_one(".field-check").get_text(strip=True), path
                        assert doc.select_one(".guide-version").get_text(strip=True) != "Navo 4.3.4", path
                        if view == "timer":
                            assert [n.text for n in doc.select("#example dt")] == ["08:55", "09:00", "09:10"], path
                            assert len(doc.select("#example dd")) == 3, path
                        if view == "translate":
                            source = doc.select_one("#example > p[dir=auto]")
                            assert source["lang"] == {"en": "es", "fa": "fa"}.get(lang, "en"), path
                    assert doc.select_one(".guide-version bdi").text == "Navo 4.3.4", path
                    assert doc.select_one("article header p").get_text(strip=True) == desc, path
                if view in workflows:
                    assert entity["datePublished"] <= entity["dateModified"], path
                    assert doc.select_one("#example p").get_text(strip=True), path
                    if view in workflows - {"media", "search", "export", "privacy", "share", "filter"}:
                        assert entity["citation"] == doc.select_one(".sources a")["href"], path
                assert entity["dateModified"].startswith(doc.time["datetime"]), path
                assert schema[1]["@type"] == "BreadcrumbList", path
                assert [i["item"] for i in schema[1]["itemListElement"]] == [
                    ORIGIN + root, ORIGIN + root + "guides/", url
                ], path
                assert len(doc.select(".instructions li")) >= 3 and doc.select_one(".chapter-tip h2"), path
                localized = {root + s for s in articles}
                sidebar = [a["href"] for a in doc.select(".chapters a") if a["href"] in localized]
                assert len(sidebar) == len(articles) and len(set(sidebar)) == len(sidebar), path
                position = sidebar.index(path)
                turns = sidebar[max(0, position-1):position] + (sidebar[position+1:position+2] or [root + "guides/"])
                assert [a["href"] for a in doc.select(".turn-page a")] == turns, path
                assert len(doc.select(".related a")) >= 3, path
                assert doc.select_one(".chapters a[aria-current]")["href"] == path, path
                for a in doc.select(".related a, .turn-page a, .chapters a"):
                    assert a["href"].startswith(root) and a.get_text(strip=True), path
    for root in ROOTS.values():
        for key in scenarios | topics:
            assert root + routes[key] in related_guides, (root, key)
    documents = ("/privacy.html", "/zh-CN/privacy.html", "/terms.html", "/build.html")
    assert set(urls) - expected == {ORIGIN + p for p in documents}
    for path in documents:
        doc = read_html(site, path)
        check_google_tags(doc, path)
        if path.endswith("privacy.html"):
            assert doc.select_one('a[href="https://telegram.org/tos/content-licensing"]'), path
            assert doc.select_one('a[href="https://core.telegram.org/api/terms"]'), path
            assert "TON" in doc.get_text() and "Mini App" in doc.get_text(), path
            assert {a["hreflang"] for a in doc.select("link[hreflang]")} == {"en", "zh-CN", "x-default"}, path
    assert len(topic_text) == len(topics) * len(LANGS)
    assert expected.issubset(inbound), expected - inbound
    print(f"{len(urls)} sitemap URLs, {len(expected)} localized pages, "
          f"{len(LANGS)*len(articles)} guides, {links} local links and assets checked.")


if __name__ == "__main__":
    routes_file = Path(__file__).resolve().parents[1] / "docs/_data/routes.json"
    verify(Path(sys.argv[1]), dict(json.loads(routes_file.read_text()), index="", download="download.html"))
