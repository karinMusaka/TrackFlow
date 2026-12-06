"""E2E stage C: English UI sweep on the scratch DB left by stages A/B. Opens every screen, tab and settings tab with
the app in English and lists visible strings that still contain Japanese (user data such as project names, tags,
paths and calendar event names is expected; anything else is a missing translation)."""
import os, re, sqlite3, subprocess, sys, time
SP = os.environ.get("E2E_DIR", "/tmp/trackflow-e2e")
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = f"{REPO}/build/TrackFlow.app/Contents/MacOS"
AX = f"{REPO}/.build/e2e-ax"
DB = f"{SP}/e2e.sqlite"
ok = fail = 0
def check(name, cond, detail=""):
    global ok, fail
    if cond: ok += 1; print("  PASS", name)
    else: fail += 1; print("  FAIL", name, detail)
def ax(*a):
    r = subprocess.run([AX, *a], capture_output=True, text=True, timeout=60)
    return r.returncode == 0, r.stdout + r.stderr
c = sqlite3.connect(DB); c.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('language','en')"); c.commit()
data = set()
for name, title in c.execute("select name, title from projects"): data |= {name, title or ""}
data |= {t for (t,) in c.execute("select tag from project_tags")}
c.close()
jp = re.compile(r"[ぁ-んァ-ヶ一-龠]")
subprocess.run(["pkill", "-x", "TrackFlow"]); time.sleep(1.5)
app = subprocess.Popen([f"{APP}/TrackFlow", "-AppleLanguages", "(en)"], env=dict(os.environ, TRACKFLOW_DB=DB),
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
leftovers = {}
def sweep(where):
    time.sleep(2)
    _, out = ax("dump")
    for line in out.splitlines():
        if jp.search(line) and not any(d and d in line for d in data) and "/" not in line and line != "日本語":
            leftovers.setdefault(line, where)
try:
    deadline = time.time() + 90
    while time.time() < deadline and not ax("has", "Work Log")[0]: time.sleep(1)
    check("English sidebar", ax("has", "Work Log")[0])   # launch lands on the last project, not the dashboard
    for screen, mark in {"Dashboard": "Your Rank", "Organize": "Select All", "Work Log": "Pomodoro", "Plug-ins": "Plug-ins", "Archive": "Choose Disk"}.items():
        okm, _ = ax("menu", "View", screen)
        check(f"open {screen}", okm and ax("wait", mark, "30")[0])
        sweep(screen)
    okm, _ = ax("menu", "Help", "TrackFlow Tutorial")
    check("open tutorial", okm and ax("wait", "Welcome to TrackFlow", "15")[0])
    for i in range(5):
        sweep(f"tutorial page {i + 1}")
        ax("press", "Tour the Screen" if i == 4 else "Next", "exact"); time.sleep(0.8)
    for i in range(9):
        time.sleep(1); sweep(f"tour stop {i + 1}")
        ax("press", "Get Started" if i == 8 else "Next", "exact")
    check("tutorial closed", ax("gone", "You're all set", "10")[0])
    ax("wait", "indus beat 1", "20")   # the sidebar fills after the first reload
    okr, msg = ax("row", "indus beat 1")
    if not okr:
        _, dump = ax("dump")
        print("  window text:", [l for l in dump.splitlines() if l.strip()][:30])
    check("select project", okr, msg.strip())
    for tab in ["Overview", "Tasks", "Schedule", "Report", "Files", "Plan", "Plug-ins"]:
        okm, _ = ax("menu", "Project", tab)
        check(f"tab {tab}", okm)
        sweep(f"tab {tab}")
    okm, _ = ax("menu", "TrackFlow", "Settings…")
    # The Settings window reopens on the tab it was last left on; go to General first.
    opened = okm and ax("wait", "General", "15")[0] and ax("press", "General", "exact")[0] and ax("wait", "Language", "15")[0]
    if not opened:
        _, dump = ax("dump")
        print("  settings window text:", [l for l in dump.splitlines() if l.strip()][:40])
    check("open settings", opened, f"menu ok={okm}")
    for t in ["General", "Calendar", "AI & MCP", "Data"]:
        ax("press", t, "exact"); sweep(f"settings {t}")
finally:
    app.terminate(); app.wait(timeout=10)
    c = sqlite3.connect(DB); c.execute("DELETE FROM settings WHERE key='language'"); c.commit(); c.close()
print("\nJapanese still on screen (excluding project names, tags and paths):")
for line, where in sorted(leftovers.items(), key=lambda x: x[1]): print(f"  [{where}] {line[:150]}")
print(f"STAGE C: {ok} passed, {fail} failed, {len(leftovers)} Japanese strings to review")
sys.exit(1 if fail else 0)
