#!/usr/bin/env python3
"""Forward a bounded local Agent request to its connected browser profile."""
import json
import os
from pathlib import Path
import socket
import socketserver
import struct
import sys
import threading
import uuid

from agent_common import AgentError, MAX_MESSAGE, METHODS, PROFILE_ID, check_socket, paths, runtime_dir


class Host:
    def __init__(self, config, source, sink):
        self.config, self.source, self.sink = config, source, sink
        self.lock = threading.Lock()
        self.pending_lock = threading.Lock()
        self.pending = {}
        self.server = None
        self.server_thread = None
        self.profile = None
        self.semaphore = threading.BoundedSemaphore(8)

    def send(self, message):
        body = json.dumps(message, ensure_ascii=False).encode()
        with self.lock:
            self.sink.write(struct.pack("<I", len(body)) + body)
            self.sink.flush()

    def register(self, profile):
        if self.server or not isinstance(profile, dict) or not PROFILE_ID.fullmatch(str(profile.get("id", ""))):
            raise AgentError("INVALID_PROFILE", "Invalid or repeated Agent profile registration")
        root = runtime_dir(self.config)
        self.endpoint, self.registry = paths(root, profile["id"])
        if self.endpoint.exists() or self.endpoint.is_symlink():
            check_socket(self.endpoint)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
                probe.settimeout(.3)
                try:
                    probe.connect(str(self.endpoint))
                except ConnectionRefusedError:
                    self.endpoint.unlink()
                else:
                    raise AgentError("DUPLICATE_PROFILE", "Another browser context already uses this Agent profile ID")
        owner = self
        class Handler(socketserver.StreamRequestHandler):
            def handle(self):
                if not owner.semaphore.acquire(blocking=False):
                    return
                try:
                    self.connection.settimeout(5)
                    line = self.rfile.readline(MAX_MESSAGE + 1)
                    if not line:
                        return
                    if len(line) > MAX_MESSAGE or not line.endswith(b"\n"):
                        raise AgentError("MESSAGE_TOO_LARGE", "Expected one JSON request of at most 64 KiB")
                    try:
                        request = json.loads(line)
                    except ValueError as error:
                        raise AgentError("INVALID_REQUEST", "Request must be valid JSON") from error
                    if not isinstance(request, dict) or type(request.get("version")) is not int or request["version"] != 1 or not isinstance(request.get("method"), str) or request["method"] not in METHODS:
                        raise AgentError("UNSUPPORTED_METHOD", "Use linker-launcher schema for supported API methods")
                    if set(request) - {"version", "method", "params", "apply", "ifGeneration"} or not isinstance(request.get("params", {}), dict) or type(request.get("apply", False)) is not bool:
                        raise AgentError("INVALID_REQUEST", "Unexpected fields or invalid Agent parameters")
                    event = threading.Event()
                    item = {"event": event, "result": None}
                    request_id = uuid.uuid4().hex
                    with owner.pending_lock:
                        owner.pending[request_id] = item
                    try:
                        owner.send({"kind": "agentRequest", "id": request_id, "request": request})
                        if not event.wait(120):
                            raise AgentError("OUTCOME_UNKNOWN", "Request timed out; inspect state before retrying a write")
                        result = item["result"]
                    finally:
                        with owner.pending_lock:
                            owner.pending.pop(request_id, None)
                    self.wfile.write(json.dumps(result, ensure_ascii=False).encode() + b"\n")
                except AgentError as error:
                    try:
                        self.wfile.write(json.dumps({"ok": False, "error": {"code": error.code, "message": str(error)}}).encode() + b"\n")
                    except OSError:
                        pass
                except (OSError, ValueError):
                    pass
                finally:
                    owner.semaphore.release()
        class Server(socketserver.ThreadingUnixStreamServer):
            daemon_threads = True
            request_queue_size = 8
        self.server = Server(str(self.endpoint), Handler)
        self.endpoint.chmod(0o600)
        self.profile = {"id": profile["id"], "label": str(profile.get("label", "Current Profile"))[:80], "version": str(profile.get("version", ""))[:32]}
        self.server_thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.server_thread.start()
        self.write_registry()
        self.send({"kind": "agentReady"})

    def write_registry(self):
        temporary = self.registry.with_suffix(".tmp-" + str(os.getpid()))
        descriptor = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(descriptor, "w") as output:
            json.dump(self.profile, output)
        temporary.replace(self.registry)

    def run(self):
        try:
            while True:
                header = self.source.read(4)
                if len(header) != 4:
                    break
                size = struct.unpack("<I", header)[0]
                if not 0 < size <= 1024 * 1024:
                    break
                body = self.source.read(size)
                if len(body) != size:
                    break
                message = json.loads(body)
                if message.get("kind") == "agentHello":
                    self.register(message.get("profile"))
                elif message.get("kind") == "agentResult":
                    with self.pending_lock:
                        item = self.pending.get(message.get("id"))
                        if item:
                            result = message.get("result")
                            item["result"] = result if isinstance(result, dict) else {"ok": False, "error": {"code": "INVALID_RESPONSE", "message": "Browser returned an invalid result"}}
                            item["event"].set()
                elif message.get("kind") == "agentLabel" and self.profile:
                    self.profile["label"] = str(message.get("label", "Current Profile"))[:80]
                    self.write_registry()
                else:
                    raise AgentError("INVALID_MESSAGE", "Unexpected Agent channel message")
        except (AgentError, ValueError, OSError, TypeError, AttributeError) as error:
            try:
                self.send({"kind": "agentError", "message": str(error) if isinstance(error, AgentError) else "Agent channel stopped"})
            except OSError:
                pass
        finally:
            with self.pending_lock:
                for item in self.pending.values():
                    item["result"] = {"ok": False, "error": {"code": "OUTCOME_UNKNOWN", "message": "Browser disconnected; inspect state before retrying a write"}}
                    item["event"].set()
            if self.server:
                if self.server_thread:
                    self.server.shutdown()
                self.server.server_close()
                self.endpoint.unlink(missing_ok=True)
                self.registry.unlink(missing_ok=True)


def main():
    config = json.loads(Path(__file__).with_name("config.json").read_text())
    if len(sys.argv) < 2 or sys.argv[1] != config["origin"]:
        return
    Host(config, sys.stdin.buffer, sys.stdout.buffer).run()


if __name__ == "__main__":
    main()
