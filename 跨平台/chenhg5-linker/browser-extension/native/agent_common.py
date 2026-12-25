"""Private, per-OS-user Unix-socket transport for the launcher Agent API."""
import json
import os
from pathlib import Path
import re
import socket
import stat

PROFILE_ID = re.compile(r"p_[0-9a-f]{32}\Z")
MAX_MESSAGE = 65536
METHODS = {"profile.get", "nodes.list", "sites.list", "profile.activate", "profile.restore", "sites.upsert", "sites.remove", "policy.set", "guard.set", "site.launch"}
READ_METHODS = {"profile.get", "nodes.list", "sites.list"}


class AgentError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def runtime_dir(config):
    path = Path(config.get("agent_run_dir") or f"/tmp/linker-launcher-{os.getuid()}")
    try:
        path.mkdir(mode=0o700, parents=True, exist_ok=True)
        info = path.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise AgentError("INSECURE_DIRECTORY", "Agent runtime directory must be a private directory owned by this OS user")
    except OSError as error:
        raise AgentError("RUNTIME_UNAVAILABLE", "Cannot access the private Agent runtime directory") from error
    return path


def paths(root, profile):
    if not isinstance(profile, str) or not PROFILE_ID.fullmatch(profile):
        raise AgentError("INVALID_PROFILE", "Use an exact profile ID from linker-launcher profiles")
    endpoint = root / (profile + ".sock")
    if len(os.fsencode(endpoint)) > 100:
        raise AgentError("PATH_TOO_LONG", "Agent socket path exceeds the platform limit")
    return endpoint, root / (profile + ".json")


def check_socket(path):
    try:
        info = path.lstat()
        if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise AgentError("INSECURE_SOCKET", "Refusing an Agent socket with unexpected ownership or permissions")
    except FileNotFoundError as error:
        raise AgentError("PROFILE_OFFLINE", "Profile is offline; open the browser and enable Agent access in the launcher Settings") from error


def request(root, profile, payload, timeout=125):
    endpoint, _ = paths(root, profile)
    check_socket(endpoint)
    body = json.dumps(payload, ensure_ascii=False).encode() + b"\n"
    if len(body) > MAX_MESSAGE:
        raise AgentError("MESSAGE_TOO_LARGE", "Agent request exceeds 64 KiB")
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(timeout)
            client.connect(str(endpoint))
            client.sendall(body)
            stream = client.makefile("rb")
            line = stream.readline(1024 * 1024 + 1)
            if not line or len(line) > 1024 * 1024:
                raise AgentError("INVALID_RESPONSE", "Agent connection ended without a bounded result; inspect state before retrying a write")
            return json.loads(line)
    except (socket.timeout, TimeoutError) as error:
        raise AgentError("OUTCOME_UNKNOWN", "Request timed out; inspect profile state before retrying a write") from error
    except (ConnectionRefusedError, FileNotFoundError) as error:
        raise AgentError("PROFILE_OFFLINE", "Profile is offline; enable Agent access in launcher Settings") from error
    except (OSError, ValueError) as error:
        raise AgentError("CONNECTION_FAILED", "Agent connection failed; inspect state before retrying a write") from error


def profiles(root):
    found = []
    for path in sorted(root.glob("p_*.json")):
        try:
            info = path.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077 or info.st_size > 4096:
                continue
            data = json.loads(path.read_text())
            endpoint, _ = paths(root, data["id"])
            check_socket(endpoint)
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
                probe.settimeout(.2)
                probe.connect(str(endpoint))
            found.append({key: data[key] for key in ("id", "label", "version")})
        except (OSError, ValueError, KeyError, TypeError, AgentError):
            continue
    return found
