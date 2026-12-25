#!/usr/bin/env python3
"""A JSON CLI for the opt-in launcher Agent interface; no browser automation."""
import argparse
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from agent_common import AgentError, profiles, request, runtime_dir


class Parser(argparse.ArgumentParser):
    def error(self, message):
        raise AgentError("INVALID_ARGUMENT", message)


def main(argv=None):
    parser = Parser(description="Control an opted-in Linker Launcher browser profile. Start with guide, schema and profiles.")
    parser.add_argument("command", choices=["guide", "schema", "profiles", "status", "nodes", "sites", "call"])
    parser.add_argument("method", nargs="?")
    parser.add_argument("--profile", help="Exact public profile ID from profiles")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--params", default="{}", help="JSON object; prefer --params-file for generated input")
    group.add_argument("--params-file", help="Path to a UTF-8 JSON object")
    parser.add_argument("--apply", action="store_true", help="Execute a mutation instead of returning its dry-run plan")
    parser.add_argument("--if-generation", type=int, help="Reject execution if the profile changed since the plan")
    root = Path(__file__).resolve().parent
    try:
        args = parser.parse_args(argv)
        if args.command == "guide":
            print((root / "AGENT.md").read_text())
            return 0
        if args.command == "schema":
            print((root / "agent-schema.json").read_text())
            return 0
        config = json.loads((root / "config.json").read_text())
        runtime = runtime_dir(config)
        if args.command == "profiles":
            print(json.dumps({"ok": True, "data": {"profiles": profiles(runtime)}}, ensure_ascii=False))
            return 0
        if not args.profile:
            raise AgentError("PROFILE_REQUIRED", "Pass --profile with an exact ID from linker-launcher profiles")
        method = {"status": "profile.get", "nodes": "nodes.list", "sites": "sites.list"}.get(args.command, args.method)
        if not method:
            raise AgentError("METHOD_REQUIRED", "Use call METHOD; see linker-launcher schema")
        try:
            params = json.loads(Path(args.params_file).read_text() if args.params_file else args.params)
        except (ValueError, OSError) as error:
            raise AgentError("INVALID_ARGUMENT", "Parameters must be a readable JSON object") from error
        payload = {"version": 1, "method": method, "params": params, "apply": args.apply}
        if args.if_generation is not None:
            payload["ifGeneration"] = args.if_generation
        result = request(runtime, args.profile, payload)
        print(json.dumps(result, ensure_ascii=False))
        return 0 if result.get("ok") else 5
    except AgentError as error:
        print(json.dumps({"ok": False, "error": {"code": error.code, "message": str(error)}}, ensure_ascii=False))
        return 6 if error.code in {"PROFILE_OFFLINE", "CONNECTION_FAILED"} else 7 if error.code == "OUTCOME_UNKNOWN" else 2
    except (OSError, ValueError):
        print(json.dumps({"ok": False, "error": {"code": "INSTALLATION_ERROR", "message": "Reinstall the launcher local components"}}))
        return 8


if __name__ == "__main__":
    raise SystemExit(main())
