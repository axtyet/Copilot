"""Opt-in real CLI/core test with a wholly independent LINKER_HOME and ports."""
import importlib.util
import json
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import time
import unittest

spec = importlib.util.spec_from_file_location("host", Path(__file__).parents[1] / "native/host.py")
host = importlib.util.module_from_spec(spec)
spec.loader.exec_module(host)


def free_port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


@unittest.skipUnless(os.environ.get("LINKER_TEST_BINARY"), "set LINKER_TEST_BINARY to opt into the isolated real-core integration test")
class LinkerIntegration(unittest.TestCase):
    def test_two_profile_identities_and_existing_listener_are_preserved(self):
        binary = os.path.abspath(os.environ["LINKER_TEST_BINARY"])
        old_home = os.environ.get("LINKER_HOME")
        baseline_env = os.environ.copy()
        baseline_env.pop("LINKER_HOME", None)
        baseline = json.loads(subprocess.check_output([binary, "status"], env=baseline_env)).get("system_proxy", {})
        with tempfile.TemporaryDirectory(prefix="linker-launcher-real-core-") as directory:
            api, mixed, browser, unused = [free_port() for _ in range(4)]
            profile = {"mode": "rule", "listen": f"127.0.0.1:{mixed}", "browser_listen": f"127.0.0.1:{browser}",
                       "proxies": [{"name": n, "type": "http", "server": "127.0.0.1", "port": unused} for n in ("US", "TW")], "rules": ["MATCH,DIRECT"]}
            Path(directory, "profile.yaml").write_text(json.dumps(profile))
            os.environ["LINKER_HOME"] = directory
            process = subprocess.Popen([binary, "daemon", "run", "--addr", f"127.0.0.1:{api}"], env=os.environ.copy(), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            try:
                for _ in range(60):
                    result = subprocess.run([binary, "status"], capture_output=True, timeout=3)
                    if result.returncode == 0:
                        break
                    time.sleep(.1)
                self.assertEqual(result.returncode, 0)
                subprocess.run([binary, "core", "start"], capture_output=True, timeout=10, check=True)
                bridge = host.Bridge(binary)
                requests = [{"identity": "dia_" + letter * 32, "node": node} for letter, node in (("a", "US"), ("b", "TW"))]
                for req in requests:
                    configured = bridge.configure(req)
                    self.assertEqual(configured["proxy"], {"host": "127.0.0.1", "port": browser})
                for req in requests:
                    checked = bridge.validate(dict(req, url="https://third-party.test/", proxy={"host": "127.0.0.1", "port": browser}))
                    self.assertEqual(checked["node"], req["node"])
                status = bridge.cli("status")
                self.assertEqual(status["listen"], f"127.0.0.1:{mixed}")
                # Status reports the OS proxy, including the user's existing 10808 proxy.
                self.assertEqual(status.get("system_proxy", {}), baseline)
                self.assertEqual(status["nodes"], 2)
                with socket.create_connection(("127.0.0.1", browser), timeout=2):
                    pass
            finally:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
                if old_home is None:
                    os.environ.pop("LINKER_HOME", None)
                else:
                    os.environ["LINKER_HOME"] = old_home


if __name__ == "__main__":
    unittest.main()
