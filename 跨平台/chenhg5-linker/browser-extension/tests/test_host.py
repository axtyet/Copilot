import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

spec = importlib.util.spec_from_file_location("host", Path(__file__).parents[1] / "native/host.py")
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)
ID = "dia_" + "a" * 32
PROXY = {"host": "127.0.0.1", "port": 7900}


class Fake(host.Bridge):
    def __init__(self):
        self.status = {"running": True, "mode": "rule", "revision": "one"}
        self.rules = [{"type": "IN-USER", "value": ID, "policy": "US"}]
        self.route = {"node": "US"}
        self.samples = [{"ok": True, "status": 200, "ms": n} for n in (100, 130, 110)]
        self.probed = []
        self.change = False
        self.exit = {"ip": "203.0.113.10", "country": "US"}

    def cli(self, *args):
        if args == ("status",):
            return self.status.copy()
        if args == ("settings", "show"):
            return {"browser_listen": "127.0.0.1:7900"}
        if args == ("rule", "list"):
            return {"rules": self.rules}
        if args[:2] == ("route", "explain"):
            return self.route
        raise AssertionError(args)

    def probe(self, url, proxy, identity, timeout):
        self.probed.append((url, proxy, identity))
        return self.samples[len(self.probed) - 1]

    def trace(self, proxy, identity, timeout):
        if self.change:
            self.status["revision"] = "two"
        return self.exit


def request(**overrides):
    return dict({"identity": ID, "node": "US", "proxy": PROXY, "url": "https://site.test/start", "healthUrl": "https://site.test/health", "country": "US"}, **overrides)


class HostTests(unittest.TestCase):
    def snapshot_bridge(self, home):
        bridge = host.Bridge()
        def cli(*args):
            if args == ("status",):
                return {"running": True, "mode": "rule", "home": str(home), "nicknames": {"US": "Friendly"}}
            if args == ("node", "list"):
                return {"nodes": [{"name": "US", "type": "trojan", "source": "subscription:Airport A", "password": "never-return-this", "server": "private-endpoint"}]}
            raise AssertionError(args)
        bridge.cli = cli
        return bridge

    def test_snapshot_only_returns_safe_display_metadata(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            (home / "regions.json").write_text(json.dumps({"US": {"country": "us", "city": "Los Angeles", "checked_at": "2026-11-30T00:00:00Z", "ip": "203.0.113.1", "org": "private", "error": "private error"}}))
            node = self.snapshot_bridge(home).snapshot()["nodes"][0]
            self.assertEqual((node["name"], node["label"], node["country"], node["city"]), ("US", "Friendly", "US", "Los Angeles"))
            self.assertTrue(node["regionError"])
            self.assertEqual(node["source"], "subscription:Airport A")
            for field in ("server", "password", "ip", "org", "error"):
                self.assertNotIn(field, node)

    def test_snapshot_bad_or_missing_cache_does_not_hide_nodes(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            for content in (None, "broken", "[]", json.dumps({"US": "bad entry"})):
                if content is not None:
                    (home / "regions.json").write_text(content)
                node = self.snapshot_bridge(home).snapshot()["nodes"][0]
                self.assertEqual(node["name"], "US")
                self.assertEqual(node["country"], "")

    def test_snapshot_never_shows_city_without_a_valid_country(self):
        with tempfile.TemporaryDirectory() as directory:
            home = Path(directory)
            for region in ({"city": "Unknown"}, {"country": "invalid", "city": "Unknown"}, {"country": None, "city": "Unknown"}):
                (home / "regions.json").write_text(json.dumps({"US": region}))
                node = self.snapshot_bridge(home).snapshot()["nodes"][0]
                self.assertEqual(node["country"], "")
                self.assertEqual(node["city"], "")

    def test_stable_exact_route_passes(self):
        bridge = Fake()
        result = bridge.preflight(request())
        self.assertEqual(result["avgMs"], 113)
        self.assertEqual(result["jitterMs"], 30)
        self.assertEqual(len(bridge.probed), 3)
        self.assertTrue(all(p == ("https://site.test/health", PROXY, ID) for p in bridge.probed))

    def test_route_mismatch_before_any_probe(self):
        bridge = Fake()
        with self.assertRaises(host.GateError):
            bridge.preflight(request(node="TW"))
        self.assertEqual(bridge.probed, [])

    def test_modes_and_rule_precedence(self):
        for mode in ("global", "direct"):
            bridge = Fake()
            bridge.status["mode"] = mode
            with self.assertRaises(host.GateError):
                bridge.preflight(request())
        bridge = Fake()
        bridge.rules.insert(0, {"type": "DOMAIN", "value": "third-party.test", "policy": "TW"})
        with self.assertRaises(host.GateError):
            bridge.preflight(request())
        bridge = Fake()
        bridge.rules.insert(0, {"type": "IN-USER", "value": "another-profile", "policy": "TW"})
        bridge.preflight(request())
        bridge = Fake()
        bridge.status["last_error"] = "core reload failed"
        with self.assertRaises(host.GateError):
            bridge.preflight(request())

    def test_http_failure_timeout_and_flapping_block(self):
        for sample in ({"ok": False, "status": 403, "ms": 100}, {"ok": False, "status": 0, "ms": 6000}, {"ok": True, "status": 200, "ms": 2600}):
            bridge = Fake()
            bridge.samples[1] = sample
            with self.assertRaises(host.GateError):
                bridge.preflight(request())
        bridge = Fake()
        bridge.samples[1]["ms"] = 1300
        with self.assertRaises(host.GateError):
            bridge.preflight(request())

    def test_country_and_midflight_revision_change(self):
        bridge = Fake()
        with self.assertRaises(host.GateError):
            bridge.preflight(request(country="TW"))
        bridge = Fake()
        bridge.change = True
        with self.assertRaises(host.GateError):
            bridge.preflight(request())

    def test_invalid_arguments_and_external_bridge_are_rejected(self):
        for url in ("file:///etc/passwd", "javascript:alert(1)", "https://u:p@a.test", "https://a.test:99999"):
            with self.assertRaises(host.GateError):
                host.web_url(url)
        for address in ("0.0.0.0:7900", "proxy.test:7900", "127.0.0.1:7900/path"):
            with self.assertRaises(host.GateError):
                host.endpoint(address)
        bridge = Fake()
        with self.assertRaises(host.GateError):
            bridge.preflight(request(healthUrl="https://other.test/health"))
        with self.assertRaises(host.GateError):
            bridge.preflight(request(policy={"samples": 0}))
        with self.assertRaises(host.GateError):
            bridge.handle({"op": "shell", "command": "anything"})
        with self.assertRaises(host.GateError):
            bridge.identity("dia_a; echo bad")

    def test_watch_shares_route_and_exit_but_samples_each_site(self):
        bridge = Fake()
        targets = [{"key": "one", "url": "https://one.test/"}, {"key": "two", "url": "https://two.test/", "healthUrl": "https://two.test/health"}]
        result = bridge.watch(request(targets=targets))
        self.assertEqual({r["key"] for r in result["targets"]}, {"one", "two"})
        self.assertEqual(len(bridge.probed), 2)
        self.assertEqual(result["exit"]["country"], "US")
        bridge = Fake()
        bridge.samples[0] = {"ok": False, "status": 503, "ms": 100}
        result = bridge.watch(request(targets=targets[:1]))
        self.assertFalse(result["targets"][0]["ok"])

    def test_watch_rejects_invalid_target_batches_and_rule_changes(self):
        for targets in ([], [{}], [{"key":"one", "url":"https://one.test", "healthUrl":"https://other.test"}], [{"key":"x", "url":"https://one.test"}] * 9):
            with self.assertRaises(host.GateError):
                Fake().watch(request(targets=targets))
        bridge = Fake()
        bridge.change = True
        with self.assertRaises(host.GateError):
            bridge.watch(request(targets=[{"key":"one", "url":"https://one.test"}]))


if __name__ == "__main__":
    unittest.main()
