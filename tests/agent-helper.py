"""Talk to an isolated helper. Never attach the test to a user's agent socket."""
import json
import plistlib
from pathlib import Path
import subprocess
import sys

helper = sys.argv[1]


def send(mode, client, *requests):
    text = "".join(json.dumps(item) + "\n" for item in requests)
    reply = subprocess.run(
        [helper, mode, client, "--self-test"], text=True, input=text, capture_output=True,
        timeout=4, check=True,
    )
    return [json.loads(line) for line in reply.stdout.splitlines()]


for client in ("Codex", "Claude Code", "Grok Build", "Antigravity"):
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
        {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
         "params": {"name": "ask_user", "arguments": {"question": "Which option?", "options": ["A", "B"]}}},
        {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "allow"}},
    ]
    init, tools, unanswered, invalid = send("mcp", client, *messages)
    version = plistlib.loads((Path(helper).parents[1] / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    assert init["result"]["serverInfo"]["version"] == version
    assert init["result"]["protocolVersion"] == "2025-06-18"
    assert [tool["name"] for tool in tools["result"]["tools"]] == ["ask_user"]
    assert unanswered["result"]["isError"] is True and invalid["error"]["code"] == -32601
print("PASS  MCP handshake, single question tool, missing listener and unsupported tool")


for client in ("Codex", "Claude Code"):
    event = {"hook_event_name": "PermissionRequest", "session_id": "test", "cwd": "/example",
             "tool_name": "Bash", "tool_input": {"command": "make test"}}
    for payload in (event, {}, {**event, "tool_input": {"command": "x" * 70000}},
                    {**event, "tool_name": "AskUserQuestion"}, {**event, "tool_input": None}):
        assert send("hook", client, payload) == [{}]
print("PASS  unavailable, malformed and oversized hooks leave the choice with the host")
