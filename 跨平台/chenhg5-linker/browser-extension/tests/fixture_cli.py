#!/usr/bin/env python3
"""Synthetic Linker state used only by the isolated browser integration test."""
import json
import os
from pathlib import Path
import sys

p = Path(os.environ["LINKER_FIXTURE_STATE"])
state = json.loads(p.read_text())
args = sys.argv[1:]
if args == ["status"]:
    result = {"running": state.get("running", True), "mode": state.get("coreMode", "rule"), "revision": str(state["revision"]), "version": "test-fixture", "home": str(p.parent), "nicknames": state.get("nicknames", {})}
elif args == ["node", "list"]:
    result = {"nodes": [{"name": "US", "type": "http", "source": "profile"}, {"name": "TW", "type": "http", "source": "subscription:Airport A"}] + state.get("extraNodes", [])}
elif args == ["settings", "show"]:
    result = {"browser_listen": f"127.0.0.1:{state['port']}"}
elif args == ["rule", "list"]:
    result = {"rules": state["rules"]}
elif args[:2] == ["rule", "add"]:
    _, identity, node = args[args.index("--rule") + 1].split(",")
    state["rules"] = [{"type": "IN-USER", "value": identity, "policy": node}] + [r for r in state["rules"] if r.get("value") != identity]
    state["revision"] += 1
    p.write_text(json.dumps(state))
    result = {"applied": True}
elif args[:2] == ["route", "explain"]:
    identity = args[args.index("--user") + 1]
    result = {"node": next((r["policy"] for r in state["rules"] if r.get("value") == identity), "DIRECT")}
else:
    raise SystemExit(2)
print(json.dumps(result))
