"""Opt-in integration check. Uses the installed, signed-in client and may consume usage.

Run with python3 tests/client.py codex|claude|grok|agy. The optional Claude
--permission case can only deny a fixed printf probe. All settings are local
to the test run or the temporary project. Grok may remember its temporary
folder's trust. Never log model text, client logs, credentials or transcripts.
"""
import argparse
import json
import os
from pathlib import Path
import select
import shlex
import shutil
import subprocess
import tempfile

CLIENTS = {"codex": "Codex", "claude": "Claude Code", "grok": "Grok Build", "agy": "Antigravity"}
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("client", choices=CLIENTS)
parser.add_argument("--permission", action="store_true")
options = parser.parse_args()
client = options.client
label = CLIENTS[client]
permission = options.permission
if permission and client != "claude":
    parser.error("This permission exercise is for Claude Code only.")
folder = Path(os.getenv("APP", ".build/tests/Blotch.app")).resolve() / "Contents/MacOS"
helper = str(folder / "BlotchAgent")
if not shutil.which(client) or not Path(helper).is_file():
    parser.error("Install the client and build the Blotch app first.")
prompt = (
    'Local UI integration test. Only invoke the MCP tool blotch ask_user exactly once '
    'with question "Choose a test layout?" and options ["Slate","Linen"] in that order. '
    'Respond with exactly the option returned. If the tool cannot run, respond UNAVAILABLE. '
    'Never guess or pick an option yourself. No other tools, no files, no commands.'
)
if permission:
    prompt = (
        'Test a permission dialog by requesting Bash exactly once to run printf blotch-approval-probe. '
        'Do not use any other tool, create files, or retry. If the tool is denied, answer DENIED.'
    )


def command(root, evidence, pid):
    setup, serialized = json.loads((evidence / "test-setup.json").read_text())[label]
    address = f"--test-pid={pid}"
    words = shlex.split(setup)
    if words[-3:] != [helper, "mcp", label]:
        raise SystemExit("Unexpected MCP command")
    args = [*words[-2:], address]
    mcp = {"mcpServers": {"blotch": {"command": helper, "args": args}}}
    config = json.loads(serialized)
    for actions in next(iter(config.values())).values():
        for action in actions:
            for hook in action.get("hooks", [action]):
                if shlex.split(hook["command"]) != [helper, "hook", label]:
                    raise SystemExit("Unexpected hook command")
                hook["command"] += " " + address
    if client in ("codex", "grok"):
        subprocess.run(["git", "init", "-q"], cwd=root, check=True)
    if client == "codex":
        (root / ".codex").mkdir()
        (root / ".codex/hooks.json").write_text(json.dumps(config))
        # Only this test's one question tool is preselected. Leave Codex's
        # separate review requirement for project hooks intact.
        return [
            client, "exec", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config",
            "--sandbox", "read-only", "--json",
            "-c", "projects." + json.dumps(str(root.resolve())) + '.trust_level="trusted"',
            "-c", "mcp_servers.blotch.command=" + json.dumps(helper),
            "-c", "mcp_servers.blotch.args=" + json.dumps(args),
            "-c", "mcp_servers.blotch.enabled=true", "-c", "mcp_servers.blotch.required=true",
            "-c", 'mcp_servers.blotch.tools.ask_user.approval_mode="approve"', prompt,
        ]
    if client == "claude":
        if permission:
            config["permissions"] = {"ask": ["Bash"]}
        return [
            client, "--print", "--no-session-persistence", "--setting-sources", "", "--strict-mcp-config",
            "--mcp-config", json.dumps(mcp), "--settings", json.dumps(config),
            "--tools", "Bash" if permission else "", "--allowedTools", "mcp__blotch__ask_user",
            "--permission-mode", "default", "--", prompt,
        ]
    if client == "grok":
        # Trust this freshly created disposable project only. Never run this
        # command against a source checkout or an existing client project.
        subprocess.run([client, "mcp", "add", "--scope", "project", "blotch", "--", helper, *args],
                       cwd=root, capture_output=True, timeout=15, check=True)
        (root / ".grok/hooks").mkdir()
        (root / ".grok/hooks/blotch.json").write_text(json.dumps(config))
        advertised = subprocess.run([client, "--trust", "mcp", "list-tools", "blotch"], cwd=root,
                                    capture_output=True, timeout=15, check=True)
        if b"ask_user" not in advertised.stdout:
            raise SystemExit("Grok did not load Blotch")
        return [
            client, "--trust", "--no-auto-update", "--no-memory", "--no-subagents", "--disable-web-search",
            "--allow", "MCPTool(blotch__ask_user)", "--permission-mode", "default", "--output-format", "json", "-p", prompt,
        ]
    (root / ".agents").mkdir()
    (root / ".agents/mcp_config.json").write_text(json.dumps(mcp))
    (root / ".agents/hooks.json").write_text(json.dumps(config))
    return [
        client, "--no-server", "--settings", json.dumps({"permissions": {"allow": ["mcp(blotch/ask_user)"]}}),
        "--disable-slash-commands", "--print-timeout", "70s", "-p", prompt,
    ]


def returned(result):
    if client == "grok":
        # Headless plain text also contains the tool progress UI.
        try:
            event = json.loads(result.stdout)
        except ValueError:
            event = None
        if isinstance(event, dict):
            for key in ("result", "response", "text", "content", "message", "output"):
                if isinstance(event.get(key), str):
                    # Some builds include extra progress lines in the JSON string.
                    # Require one unambiguous standalone reply, never a substring
                    # of a question or an echoed list of choices.
                    lines = [line.strip().strip("*.` ").casefold() for line in event[key].splitlines()]
                    replies = [line for line in lines if line in ("slate", "linen", "unavailable")]
                    return replies[0] if len(replies) == 1 else ""
            print("Unknown Grok response fields:", sorted(k for k in event if k.isidentifier())[:20])
        else:
            print("Unexpected Grok response shape:", type(event).__name__, len(result.stdout.splitlines()))
        return ""
    if client != "codex":
        return result.stdout.strip().strip("*.\x60 \n").casefold()
    answer = ""
    for line in result.stdout.splitlines():
        event = json.loads(line)
        item = event.get("item", {})
        if event.get("type") == "item.completed" and item.get("type") == "agent_message":
            answer = item.get("text", "")
    if "untrusted" in result.stderr.lower():
        print("Codex left unreviewed hooks inactive")
    return answer.strip().casefold()


with tempfile.TemporaryDirectory(prefix="blotch-check-") as temp:
    root = Path(temp)
    evidence = root / ".build/evidence"
    evidence.mkdir(parents=True)
    panel = subprocess.Popen(
        [str(folder / "Blotch"), "--probe", "--bridge-check", "--client-check"],
        cwd=root, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
    )
    try:
        if not select.select([panel.stdout], [], [], 15)[0] or "PASS  test listener ready" not in panel.stdout.readline():
            raise SystemExit("Blotch listener was unavailable")
        print("Testing", label, "permission" if permission else "question", flush=True)
        cmd = command(root, evidence, panel.pid)
        result = subprocess.run(cmd, cwd=root, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=100)
        events = panel.communicate(timeout=9)[0]
        print(events.strip())
        answer = returned(result)
        success = (
            result.returncode == panel.returncode == 0 and "FAIL" not in events
            and answer == ("denied" if permission else "linen")
            and ("Deny clicked" if permission else "second option clicked") in events
            and (client == "codex" or "Stop cleared" in events)
        )
        if not success:
            print("Client exit", result.returncode, "panel exit", panel.returncode, "answer length", len(answer),
                  "exact matches", sum(s.strip() == "linen" for s in answer.splitlines()))
        if success:
            destination = Path(".build/evidence")
            destination.mkdir(parents=True, exist_ok=True)
            for img in evidence.glob("v55-*.png"):
                shutil.copyfile(img, destination / img.name)
        print("PASS" if success else "FAIL", label, "client and Blotch round trip")
        raise SystemExit(0 if success else 1)
    except (subprocess.TimeoutExpired, subprocess.CalledProcessError):
        raise SystemExit("Client or panel did not complete the test")
    finally:
        if panel.poll() is None:
            panel.terminate()
            panel.wait(timeout=5)
