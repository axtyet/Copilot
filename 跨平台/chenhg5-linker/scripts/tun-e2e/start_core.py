"""POST a sing-box config to a Linker Helper socket's /start."""
import base64
import http.client
import json
import socket
import sys


class UnixConn(http.client.HTTPConnection):
    def __init__(self, path):
        super().__init__("helper")
        self.path = path

    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(self.path)


sock, cfg = sys.argv[1], sys.argv[2]
body = json.dumps({"Config": base64.b64encode(open(cfg, "rb").read()).decode()})
c = UnixConn(sock)
c.request("POST", "/start", body, {"Content-Type": "application/json"})
r = c.getresponse()
out = r.read().decode()
if r.status != 200:
    print(out, file=sys.stderr)
    sys.exit(1)
