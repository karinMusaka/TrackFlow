"""E2E stage A: fixture root + scan via the MCP helper/CLI, MCP tool round trips. Scratch DB only."""
import json, os, shutil, sqlite3, subprocess, sys, time
# Work directory (scratch DB, fixture root, disk image): E2E_DIR, default /tmp/trackflow-e2e. Never the user's DB.
SP = os.environ.get("E2E_DIR", "/tmp/trackflow-e2e"); os.makedirs(SP, exist_ok=True)
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = f"{REPO}/build/TrackFlow.app/Contents/MacOS"
ROOT, DB = f"{SP}/root", f"{SP}/e2e.sqlite"
# Fixture projects are copied (never modified) from E2E_SOURCE, default ~/Documents/Ableton Projects.
SRC = os.environ.get("E2E_SOURCE", os.path.expanduser("~/Documents/Ableton Projects"))
ok = fail = 0
def check(name, cond, detail=""):
    global ok, fail
    if cond: ok += 1; print("  PASS", name)
    else: fail += 1; print("  FAIL", name, detail)

# fresh fixture tree
for p in [ROOT, DB, DB + "-wal", DB + "-shm"]:
    if os.path.isdir(p): shutil.rmtree(p)
    elif os.path.exists(p): os.remove(p)
os.makedirs(f"{ROOT}/idea"); os.makedirs(f"{ROOT}/request/あまねもも")
# Copies of real projects under fixed fixture names (the project name comes from the folder name).
# "indus beat 1" needs a set with collectable User Library samples; "devil's Theme" can be any small project.
# Override a source with E2E_SRC_INDUS / E2E_SRC_DEVIL / E2E_SRC_0214 when the real folders move.
SOURCES = {
    f"{ROOT}/idea/indus beat 1 Project": os.environ.get("E2E_SRC_INDUS", f"{SRC}/idea/2026/dark shuffle 002 project/dark shuffle 002 Project"),
    f"{ROOT}/idea/20260214 Project": os.environ.get("E2E_SRC_0214", f"{SRC}/idea/20260214 Project"),
    f"{ROOT}/request/あまねもも/devil's Theme Project": os.environ.get("E2E_SRC_DEVIL", f"{SRC}/idea/2026/Rock Riff 2/ROck Riff 2 Project"),
}
for dst, src in SOURCES.items():
    if not os.path.isdir(src): sys.exit(f"E2E source missing: {src} (set E2E_SRC_* to another project)")
    shutil.copytree(src, dst, symlinks=True)
# an export next to the project (preview + related files); 1 s of silence
import wave
with wave.open(f"{ROOT}/request/あまねもも/devil's Theme_mix.wav", "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(44100); w.writeframes(b"\0\0" * 44100)

env = dict(os.environ, TRACKFLOW_DB=DB)
# The DB is created by the first open; seed roots like the app's settings do.
proc = subprocess.Popen([f"{APP}/trackflow-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
mid = 0
def rpc(method, params=None, notify=False):
    global mid
    msg = {"jsonrpc": "2.0", "method": method}
    if params is not None: msg["params"] = params
    if not notify: mid += 1; msg["id"] = mid
    proc.stdin.write(json.dumps(msg, ensure_ascii=False) + "\n"); proc.stdin.flush()
    if notify: return None
    line = proc.stdout.readline()
    return json.loads(line)
def tool(name, args):
    r = rpc("tools/call", {"name": name, "arguments": args})["result"]
    return r.get("isError"), r.get("structuredContent", {}), r["content"][0]["text"]

print("[A1] MCP handshake")
r = rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "e2e", "version": "1"}})
check("initialize", r["result"]["protocolVersion"] == "2025-11-25", r)
rpc("notifications/initialized", notify=True)
tools = rpc("tools/list")["result"]["tools"]
check("17 tools", len(tools) == 17, len(tools))

c = sqlite3.connect(DB); c.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('roots',?)", (json.dumps([ROOT]),)); c.commit(); c.close()

print("[A2] scan via CLI (ingest)")
out = subprocess.run([f"{REPO}/.build/debug/trackflow-cli", "scan"], env=env, capture_output=True, text=True, timeout=300)
check("cli scan exit 0", out.returncode == 0 and "failed 0" in out.stdout, out.stdout + out.stderr[-300:])
c = sqlite3.connect(DB)
names = sorted(r[0] for r in c.execute("select name from projects"))
check("3 projects ingested", names == ["20260214", "devil's Theme", "indus beat 1"], names)
check("snapshots exist", c.execute("select count(*) from snapshots").fetchone()[0] >= 3)
check("folder_created recorded", c.execute("select count(*) from projects where folder_created is not null").fetchone()[0] == 3)

print("[A3] MCP reads/writes")
err, data, text = tool("list_projects", {})
check("list_projects", not err and len(data.get("projects", [])) == 3, text[:200])
err, data, text = tool("update_project", {"project": "indus beat 1", "title": "E2E 曲名", "kind": "work", "add_tags": ["e2e"]})
check("update title/kind/tag", not err and data.get("title") == "E2E 曲名" and data.get("kind") == "work" and "e2e" in data.get("tags", []), text[:200])
check("start_source folder", data.get("start_source") in ("folder", "firstSave"), data.get("start_source"))
err, data, text = tool("get_project", {"project": "E2E 曲名"})
check("lookup by title", not err and (data.get("name") == "indus beat 1" or "indus beat 1" in text), text[:200])
err, data, text = tool("get_report", {"project": "indus beat 1"})
check("get_report", not err and "## 現状" in data.get("report", "") and "進捗スコア" in data.get("facts", ""), text[:200])
err, data, text = tool("add_task", {"project": "indus beat 1", "title": "E2E タスク", "estimate_minutes": -5})
check("add_task", not err, text[:200])
est = sqlite3.connect(DB).execute("select estimate_minutes from tasks where title='E2E タスク'").fetchone()
check("estimate clamped or rejected", est is None or est[0] is None or est[0] >= 5, est)
err, data, text = tool("create_project", {"name": "E2E New", "kind": "idea"})
import glob
check("create_project", not err and len(glob.glob(f"{ROOT}/**/E2E New Project", recursive=True)) == 1, text[:300])
err, data, text = tool("create_project", {"name": "../escape", "kind": "idea"})
check("path escape refused", err, text[:200])
err, data, text = tool("pomodoro", {"action": "start", "project": "indus beat 1"})
check("pomodoro start", not err, text[:200])
err, data, text = tool("pomodoro", {"action": "stop"})
check("pomodoro stop", not err, text[:200])
err, data, text = tool("request_action", {"action": "trash", "project": "E2E New"})
check("trash is request only", not err and len(glob.glob(f"{ROOT}/**/E2E New Project", recursive=True)) == 1, text[:200])
proc.stdin.close(); proc.wait(timeout=10)
check("helper exits cleanly", proc.returncode == 0, proc.stderr.read()[-300:])
print(f"STAGE A: {ok} passed, {fail} failed")
sys.exit(1 if fail else 0)
