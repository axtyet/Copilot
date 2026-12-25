#!/usr/bin/env python3
"""Restricted native messaging bridge. No daemon token enters the extension."""
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit

TRACE_URL = "https://www.cloudflare.com/cdn-cgi/trace"
IDENTITY = re.compile(r"dia_[0-9a-f]{32}\Z")


class GateError(Exception):
    pass


def web_url(value):
    if not isinstance(value, str) or len(value) > 2048:
        raise GateError("网址无效")
    try:
        url = urlsplit(value)
        port = url.port
    except ValueError:
        raise GateError("网址无效")
    if url.scheme not in ("http", "https") or not url.hostname or url.username or url.password:
        raise GateError("只支持不含账号密码的 HTTP / HTTPS 网址")
    if any(ord(c) < 32 for c in value):
        raise GateError("网址包含无效字符")
    return url


def origin(url):
    return (url.scheme, url.hostname, url.port or (443 if url.scheme == "https" else 80))


def endpoint(value):
    try:
        parsed = urlsplit("http://" + value)
        if parsed.hostname not in ("127.0.0.1", "::1") or not parsed.port:
            raise ValueError()
        if parsed.path or parsed.query or parsed.fragment or parsed.username:
            raise ValueError()
        return {"host": parsed.hostname, "port": parsed.port}
    except (ValueError, TypeError):
        raise GateError("Linker 的浏览器入口必须监听在本机回环地址")


def cached_regions(home):
    """Optional display metadata only; never a substitute for live gate checks."""
    try:
        if not isinstance(home, str) or not home:
            return {}
        path = Path(home) / "regions.json"
        if path.stat().st_size > 2 * 1024 * 1024:
            return {}
        data = json.loads(path.read_text())
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError, TypeError):
        return {}


class Bridge:
    def __init__(self, linker=None, curl="/usr/bin/curl"):
        self.linker = linker or str(Path.home() / ".local/bin/linker")
        self.curl = curl

    def cli(self, *args):
        try:
            p = subprocess.run([self.linker, *args], capture_output=True, timeout=12, check=False)
        except (OSError, subprocess.TimeoutExpired):
            raise GateError("无法联系 Linker，请先打开 Linker")
        if p.returncode:
            raise GateError("Linker 操作失败，请在 Linker 中检查内核和配置")
        try:
            return json.loads(p.stdout)
        except (ValueError, TypeError):
            raise GateError("Linker 返回了无法识别的结果")

    def identity(self, value):
        if not isinstance(value, str) or not IDENTITY.fullmatch(value):
            raise GateError("Profile 标识无效")
        return value

    def snapshot(self):
        status = self.cli("status")
        nodes = self.cli("node", "list").get("nodes", [])
        names = status.get("nicknames", {})
        regions = cached_regions(status.get("home"))
        display_nodes = []
        for node in nodes:
            region = regions.get(node["name"], {})
            if not isinstance(region, dict):
                region = {}
            country = region.get("country", "")
            country = country.upper() if isinstance(country, str) else ""
            country = country if re.fullmatch("[A-Z]{2}", country) else ""
            city = region.get("city", "") if country else ""
            checked = region.get("checked_at", "") if country else ""
            display_nodes.append({"name": node["name"], "label": names.get(node["name"], node["name"]),
                                  "source": str(node.get("source", "profile"))[:200],
                                  "type": str(node.get("type", ""))[:32], "country": country,
                                  "city": city[:128] if isinstance(city, str) else "",
                                  "regionCheckedAt": checked[:64] if isinstance(checked, str) else "",
                                  "regionError": bool(region.get("error"))})
        return {"running": status.get("running", False), "mode": status.get("mode"),
                "version": status.get("version"), "revision": status.get("revision"),
                "nodes": display_nodes}

    def configure(self, req):
        identity = self.identity(req.get("identity"))
        node = req.get("node")
        if not isinstance(node, str) or not node or len(node) > 512 or any(c in node for c in ",\r\n"):
            raise GateError("线路名称无效")
        snap = self.snapshot()
        if not snap["running"] or snap["mode"] != "rule":
            raise GateError("请先开启 Linker 内核并使用规则模式")
        if node not in [n["name"] for n in snap["nodes"]]:
            raise GateError("这条线路已不存在，请重新选择")
        settings = self.cli("settings", "show")
        proxy = endpoint(settings.get("browser_listen"))
        # Only this profile's namespaced rule changes. Existing groups and ports stay intact.
        self.cli("rule", "add", "--rule", f"IN-USER,{identity},{node}", "--position", "0")
        checked = self.validate({"identity": identity, "node": node, "url": TRACE_URL, "proxy": proxy})
        return {"proxy": proxy, "revision": checked["revision"]}

    def validate(self, req):
        identity = self.identity(req.get("identity"))
        node = req.get("node")
        url = web_url(req.get("url"))
        status = self.cli("status")
        if not status.get("running"):
            raise GateError("Linker 内核未运行，已拦截启动")
        if status.get("last_error"):
            raise GateError("Linker 报告内核错误，无法确认线路状态")
        if status.get("mode") != "rule":
            raise GateError("Linker 当前不是规则模式，无法保证 Profile 线路")
        if req.get("revision") is not None and status.get("revision") != req["revision"]:
            raise GateError("检查期间 Linker 配置发生变化，请重新检查")
        proxy = endpoint(self.cli("settings", "show").get("browser_listen"))
        if proxy != req.get("proxy"):
            raise GateError("Linker 浏览器入口已变化，请重新启用线路")
        rules = self.cli("rule", "list").get("rules", [])
        found = False
        for rule in rules:
            if rule.get("type") != "IN-USER":
                raise GateError("Profile 规则前存在其他分流规则，请重新启用线路")
            if rule.get("value") == identity:
                if rule.get("policy") != node:
                    raise GateError("当前线路与网站绑定的线路不一致")
                found = True
                break
        if not found:
            raise GateError("Profile 线路规则已丢失，请重新启用线路")
        route = self.cli("route", "explain", "--host", url.hostname, "--port", str(url.port or (443 if url.scheme == "https" else 80)), "--user", identity)
        if route.get("node") != node or route.get("uncertain"):
            raise GateError("实际分流结果与绑定线路不一致")
        return {"revision": status.get("revision"), "proxy": proxy, "node": node}

    def curl_args(self, url, proxy, identity, timeout):
        host = "[::1]" if proxy["host"] == "::1" else proxy["host"]
        return [self.curl, "--silent", "--show-error", "--noproxy", "", "--proxy", f"http://{host}:{proxy['port']}",
                "--proxy-basic", "--proxy-user", f"{identity}:{identity}", "--connect-timeout", "3",
                "--max-time", str(timeout), "--proto", "=http,https", "--proto-redir", "=http,https",
                "--max-redirs", "3", "--location", "--url", url]

    def probe(self, url, proxy, identity, timeout):
        args = self.curl_args(url, proxy, identity, timeout)
        def run(method):
            return subprocess.run(args + method + ["--output", os.devnull, "--write-out", "%{http_code} %{time_total}"], capture_output=True, timeout=timeout + 2)
        try:
            p = run(["--head"])
            if p.stdout.decode().startswith("405 ") or p.stdout.decode().startswith("501 "):
                p = run(["--range", "0-0", "--max-filesize", "2097152"])
            code, elapsed = p.stdout.decode().strip().split()
            return {"ok": p.returncode == 0 and 200 <= int(code) < 400, "status": int(code), "ms": round(float(elapsed) * 1000)}
        except (OSError, ValueError, subprocess.TimeoutExpired):
            return {"ok": False, "status": 0, "ms": timeout * 1000}

    def trace(self, proxy, identity, timeout):
        args = self.curl_args(TRACE_URL, proxy, identity, timeout)
        try:
            p = subprocess.run(args + ["--fail", "--max-filesize", "65536"], capture_output=True, timeout=timeout + 2)
            fields = dict(line.split("=", 1) for line in p.stdout.decode().splitlines() if "=" in line)
            if p.returncode or not fields.get("ip") or not re.fullmatch("[A-Z]{2}", fields.get("loc", "")):
                raise ValueError()
            return {"ip": fields["ip"], "country": fields["loc"]}
        except (OSError, ValueError, subprocess.TimeoutExpired, UnicodeError):
            raise GateError("无法核实线路的实际出口，已拦截启动")

    def preflight(self, req):
        site = web_url(req.get("url"))
        health = req.get("healthUrl") or req["url"]
        if origin(web_url(health)) != origin(site):
            raise GateError("检查地址必须与启动网站同源")
        before = self.validate(req)
        policy = req.get("policy") or {}
        timeout = self.number(policy, "timeout", 6, 2, 10)
        samples = self.number(policy, "samples", 3, 3, 5)
        max_ms = self.number(policy, "maxMs", 2500, 100, 10000)
        jitter = self.number(policy, "maxJitter", 1000, 50, 5000)
        results = [self.probe(health, before["proxy"], req["identity"], timeout) for _ in range(samples)]
        if not all(r["ok"] for r in results):
            statuses = ", ".join(str(r["status"]) if r["status"] else "超时/连接失败" for r in results)
            raise GateError(f"连续连接检查未全部成功（{statuses}），已拦截启动")
        times = [r["ms"] for r in results]
        if max(times) > max_ms:
            raise GateError(f"线路延迟过高（最慢 {max(times)} ms，上限 {max_ms} ms），已拦截启动")
        if max(times) - min(times) > jitter:
            raise GateError(f"线路波动过大（{max(times) - min(times)} ms），已拦截启动")
        exit_info = self.trace(before["proxy"], req["identity"], timeout)
        country = req.get("country", "")
        if country and (not re.fullmatch("[A-Z]{2}", country) or country != exit_info["country"]):
            raise GateError(f"出口国家不符合要求：当前 {exit_info['country']}，要求 {country}")
        self.validate(dict(req, revision=before["revision"]))
        return {"revision": before["revision"], "exit": exit_info, "samples": results, "avgMs": round(sum(times) / len(times)), "jitterMs": max(times) - min(times), "checkedAt": int(time.time() * 1000)}

    def watch(self, req):
        """One bounded health sample per protected site, with a shared route/exit check."""
        before = self.validate(req)
        targets = req.get("targets")
        if not isinstance(targets, list) or not 1 <= len(targets) <= 8:
            raise GateError("持续守护每个 Profile 最多同时检查 8 个网站")
        for target in targets:
            if not isinstance(target, dict) or not isinstance(target.get("key"), str) or len(target["key"]) > 80:
                raise GateError("守护目标无效")
            if origin(web_url(target.get("url"))) != origin(web_url(target.get("healthUrl") or target["url"])):
                raise GateError("检查地址必须与守护网站同源")
        timeout = min(self.number(req.get("policy") or {}, "timeout", 6, 2, 10), 3)
        def probe_target(target):
            return dict(self.probe(target.get("healthUrl") or target["url"], before["proxy"], req["identity"], timeout), key=target["key"])
        with ThreadPoolExecutor(max_workers=4) as executor:
            results = list(executor.map(probe_target, targets))
        exit_info = self.trace(before["proxy"], req["identity"], timeout)
        self.validate(dict(req, revision=before["revision"]))
        return {"targets": results, "exit": exit_info, "checkedAt": int(time.time() * 1000)}

    @staticmethod
    def number(data, key, default, low, high):
        value = data.get(key, default)
        if type(value) is not int or not low <= value <= high:
            raise GateError("检测阈值超出允许范围")
        return value

    def handle(self, req):
        if not isinstance(req, dict):
            raise GateError("消息格式无效")
        operations = {"ping": lambda _: {"ready": True}, "snapshot": lambda _: self.snapshot(), "configure": self.configure, "validate": self.validate, "preflight": self.preflight, "watch": self.watch}
        if req.get("op") not in operations:
            raise GateError("不支持的操作")
        return operations[req["op"]](req)


def main():
    config = json.loads(Path(__file__).with_name("config.json").read_text())
    if len(sys.argv) < 2 or sys.argv[1] != config["origin"]:
        return
    bridge = Bridge(config["linker"])
    while True:
        length = sys.stdin.buffer.read(4)
        if not length:
            break
        if len(length) != 4:
            break
        size = struct.unpack("<I", length)[0]
        if not 0 < size <= 65536:
            break
        payload = sys.stdin.buffer.read(size)
        if len(payload) != size:
            break
        try:
            response = {"ok": True, "data": bridge.handle(json.loads(payload))}
        except (GateError, ValueError, TypeError, KeyError) as e:
            response = {"ok": False, "error": str(e) if isinstance(e, GateError) else "请求参数无效"}
        except Exception:
            response = {"ok": False, "error": "本机检查器发生错误，已拦截启动"}
        body = json.dumps(response, ensure_ascii=False).encode()
        sys.stdout.buffer.write(struct.pack("<I", len(body)) + body)
        sys.stdout.buffer.flush()


if __name__ == "__main__":
    main()
