"""E2E stage B: drive the real app on the scratch DB/root from stage A. Never touches the user's DB or projects."""
import glob, hashlib, json, os, plistlib, shutil, sqlite3, subprocess, sys, time
# Work directory (scratch DB, fixture root, disk image): E2E_DIR, default /tmp/trackflow-e2e. Never the user's DB.
SP = os.environ.get("E2E_DIR", "/tmp/trackflow-e2e"); os.makedirs(SP, exist_ok=True)
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = f"{REPO}/build/TrackFlow.app/Contents/MacOS"
AX = f"{REPO}/.build/e2e-ax"
ROOT, DB = f"{SP}/root", f"{SP}/e2e.sqlite"
ok = fail = 0
def check(name, cond, detail=""):
    global ok, fail
    if cond: ok += 1; print("  PASS", name)
    else: fail += 1; print("  FAIL", name, detail)
def ax(*a, timeout=60):
    r = subprocess.run([AX, *a], capture_output=True, text=True, timeout=timeout)
    return r.returncode == 0, (r.stdout + r.stderr).strip()
def sha(p): return hashlib.sha256(open(p, "rb").read()).hexdigest()
def db(q, *a): c = sqlite3.connect(DB); r = c.execute(q, a).fetchall(); c.close(); return r
def k(path): return path[len("/private"):] if path.startswith("/private/") else path   # macOS: /tmp == /private/tmp
def db_has_path(path): return db("select count(*) from projects where path in (?,?)", path, k(path))[0][0] == 1
def setting(k, v):
    c = sqlite3.connect(DB); c.execute("INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)", (k, v)); c.commit(); c.close()
def mcp(calls):
    env = dict(os.environ, TRACKFLOW_DB=DB)
    p = subprocess.Popen([f"{APP}/trackflow-mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, env=env)
    out = []
    msgs = [{"jsonrpc": "2.0", "id": 0, "method": "initialize", "params": {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "e2e", "version": "1"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"}]
    msgs += [{"jsonrpc": "2.0", "id": i + 1, "method": "tools/call", "params": {"name": n, "arguments": a}} for i, (n, a) in enumerate(calls)]
    for m in msgs:
        p.stdin.write(json.dumps(m, ensure_ascii=False) + "\n"); p.stdin.flush()
        if "id" in m: out.append(json.loads(p.stdout.readline()))
    p.stdin.close(); p.wait(timeout=10)
    return [o.get("result", {}) for o in out[1:]]

# --- exFAT disk image as the archive target
DMG = f"{SP}/e2e-exfat.dmg"
subprocess.run(["hdiutil", "detach", "/Volumes/TFE2E", "-force"], capture_output=True)
if os.path.exists(DMG): os.remove(DMG)
subprocess.run(["hdiutil", "create", "-size", "100m", "-fs", "ExFAT", "-volname", "TFE2E", DMG], check=True, capture_output=True)
subprocess.run(["hdiutil", "attach", DMG], check=True, capture_output=True)
info = plistlib.loads(subprocess.run(["diskutil", "info", "-plist", "/Volumes/TFE2E"], capture_output=True).stdout)
db_exec = sqlite3.connect(DB); db_exec.execute("DELETE FROM settings WHERE key='tutorial.version'"); db_exec.commit(); db_exec.close()   # B0 needs a first launch
setting("archive.volumeUUID", info["VolumeUUID"]); setting("archive.volumeName", "TFE2E"); setting("tracker.enabled", "0")

# --- launch on the scratch DB
subprocess.run(["pkill", "-x", "TrackFlow"]); time.sleep(1.5)
app = subprocess.Popen([f"{APP}/TrackFlow"], env=dict(os.environ, TRACKFLOW_DB=DB), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
try:
    print("[B0] first-launch tutorial (the stage-A DB has never seen it)")
    check("tutorial opens on first launch", ax("wait", "TrackFlow へようこそ", "90")[0])
    for t in ["Ableton のプロジェクトはどこにありますか？", "保存するだけで進み具合を記録", "空いている時間に作業を入れます", "AI はこの Mac の中で動きます"]:
        ax("press", "次へ", "exact")
        check(f"setup page: {t}", ax("wait", t, "10")[0])
    ax("press", "画面の案内へ", "exact")
    tour = ["プロジェクトの一覧", "全体を見る画面", "現在地", "プロジェクトの状態", "締切を決める", "プロジェクトのタブ", "スケジュール", "ステータスバー", "準備ができました"]
    check("tour starts on the real window", ax("wait", tour[0], "10")[0])
    for t in tour[1:]:
        ax("press", "次へ", "exact")
        check(f"tour stop: {t}", ax("wait", t, "10")[0])
    ax("press", "始める", "exact")
    check("tour closes", ax("gone", "準備ができました", "10")[0])
    check("tutorial marked as seen", db("select value from settings where key='tutorial.version'") == [("1",)])
    okm, msg = ax("menu", "ヘルプ", "TrackFlow チュートリアル")
    check("Help menu reopens it", okm and ax("wait", "TrackFlow へようこそ", "10")[0], msg)
    ax("press", "スキップ", "exact")
    check("skip closes it", ax("gone", "TrackFlow へようこそ", "10")[0])

    print("[B1] launch")
    deadline = time.time() + 90   # the first launch after a rebuild is slow (signature check)
    while time.time() < deadline and not ax("has", "E2E 曲名")[0]: time.sleep(1)
    check("app shows titled project", ax("has", "E2E 曲名")[0])
    check("folder name shown next to title", ax("has", "indus beat 1")[0])

    print("[B2] MCP write reaches the running app")
    mcp([("update_project", {"project": "indus beat 1", "title": "E2E 曲名2"})])
    check("title updated in app", ax("wait", "E2E 曲名2", "40")[0])

    print("[B2b] sidebar tooltip shows the plan's concept")
    mcp([("update_plan", {"project": "indus beat 1", "concept": "E2E コンセプト"})])
    check("concept in the sidebar tooltip", ax("wait", "どういう曲にしたいか：E2E コンセプト", "40")[0])

    print("[B3] every global screen opens from the 表示 menu")
    marks = {"整理": "件を移動", "作業記録": "ポモドーロ", "プラグイン": "どのプロジェクトでも未使用", "退避": "ディスクを選ぶ", "ダッシュボード": "現在地"}
    for screen, mark in marks.items():
        okm, msg = ax("menu", "表示", screen)
        check(f"open {screen}", okm and ax("wait", mark, "40")[0], msg)

    print("[B4] project tabs")
    check("select project row", ax("row", "E2E 曲名2")[0])
    for tab, mark in {"スケジュール": "計画上の完成", "企画": "音でリファレンスと比べる", "ファイル": "集めて保存", "レポート": "次にやること", "概要": "作業リズムからの予測"}.items():
        okm, msg = ax("menu", "プロジェクト", tab)
        check(f"tab {tab}", okm and ax("wait", mark, "15")[0], msg)

    print("[B5] collect all + undo (indus beat 1)")
    proj = f"{ROOT}/idea/indus beat 1 Project"
    als = max(glob.glob(f"{proj}/*.als"), key=os.path.getmtime)
    before = sha(als)
    ax("menu", "プロジェクト", "ファイル"); time.sleep(1)
    okp, msg = ax("press", "すべてを集めて保存")
    check("open collect sheet", okp and ax("wait", "集めて保存", "10")[0], msg)
    okp, msg = ax("press", "集めて保存", "exact")
    check("collect ran", okp and ax("wait", "件をコピー", "60")[0], msg)
    imported = glob.glob(f"{proj}/Samples/Imported/*")
    check("samples copied into project", len(imported) > 0, imported)
    check(".als rewritten", sha(als) != before)
    okp, msg = ax("press", "元に戻す")
    time.sleep(1)
    if ax("has", "元に戻す")[0]: ax("press", "元に戻す", "exact")
    deadline = time.time() + 30
    while time.time() < deadline and sha(als) != before: time.sleep(0.5)
    check("undo restores the original set byte for byte", sha(als) == before, msg)

    print("[B6] organize one project + undo (devil's Theme)")
    old = f"{ROOT}/request/あまねもも/devil's Theme Project"
    ax("menu", "表示", "整理"); time.sleep(2)
    ax("wait", "devil's Theme", "30")   # the plan is computed off the main thread
    check("look-alike ideas section", ax("has", "似ているアイデア")[0])
    ax("press", "選択を解除")
    okt, msg = ax("toggle", "devil's Theme")
    check("tick devil's Theme", okt, msg)
    okp, msg = ax("press", "件を移動")
    check("open move sheet", okp and ax("wait", "キャンセル", "10")[0], msg)
    okp, msg = ax("press", "移動", "exact")
    deadline = time.time() + 30
    while time.time() < deadline and os.path.isdir(old): time.sleep(0.5)
    moved = [m for m in glob.glob(f"{ROOT}/*/*/devil's Theme Project") if "/request/" not in m]
    check("folder moved on disk", not os.path.isdir(old) and len(moved) == 1, (msg, moved))
    if moved:
        check("DB path follows", db_has_path(moved[0]))
        check("export moved with it", os.path.exists(os.path.join(os.path.dirname(moved[0]), "devil's Theme_mix.wav")))
    time.sleep(3)
    check("no duplicate after rescan", db("select count(*) from projects where name=?", "devil's Theme")[0][0] == 1)
    okp, msg = ax("press", "直前の整理を元に戻す")
    if ax("wait", "キャンセル", "3")[0]: ax("press", "元に戻す", "exact")
    deadline = time.time() + 30
    while time.time() < deadline and not os.path.isdir(old): time.sleep(0.5)
    check("undo puts the folder back", os.path.isdir(old) and os.path.exists(f"{ROOT}/request/あまねもも/devil's Theme_mix.wav"), msg)
    check("DB path back", db_has_path(old))

    print("[B7] archive copy to the exFAT image")
    ax("menu", "表示", "退避"); time.sleep(2)
    okt, msg = ax("toggle", "devil's Theme")
    check("tick archive candidate", okt, msg)
    okp, msg = ax("press", "件を退避")
    check("open archive sheet", okp and ax("wait", "退避する", "10")[0], msg)
    okp, msg = ax("press", "退避する", "exact")
    deadline = time.time() + 60
    dest = []
    while time.time() < deadline and not dest:
        dest = glob.glob("/Volumes/TFE2E/TrackFlow Archive/*/*/devil's Theme Project"); time.sleep(0.5)
    time.sleep(2)
    if dest:
        src_files = sorted(os.path.relpath(f, old) for f in glob.glob(f"{old}/**/*", recursive=True) if os.path.isfile(f) and not os.path.basename(f).startswith((".", "Icon")))
        ok_all = all(sha(f"{old}/{r}") == sha(f"{dest[0]}/{r}") for r in src_files)
        check(f"archive copy matches ({len(src_files)} files)", ok_all)
        check("original kept (copy mode)", os.path.isdir(old))
        check("archive recorded in DB", db("select archive_json is not null from projects where path in (?,?)", old, k(old)) == [(1,)])
    else:
        check("archive folder created", False, msg)

    print("[B8] MCP trash request → in-app confirmation")
    # Stage A queued exactly one request: trash E2E New.
    okw = ax("wait", "確認する", "15")[0]
    check("request banner shown", okw)
    newp = glob.glob(f"{ROOT}/**/E2E New Project", recursive=True)
    if okw and newp:
        ax("press", "確認する", "exact"); time.sleep(1); ax("press", "確認画面を開く"); time.sleep(1)
        okp, msg = ax("press", "ゴミ箱へ移す", "exact")
        deadline = time.time() + 20
        while time.time() < deadline and os.path.isdir(newp[0]): time.sleep(0.5)
        check("trashed after confirmation", not os.path.isdir(newp[0]), msg)
        check("removed from DB", db("select count(*) from projects where name='E2E New'")[0][0] == 0)
        check("other projects untouched", sorted(r[0] for r in db("select name from projects")) == ["20260214", "devil's Theme", "indus beat 1"])
        for t in glob.glob(os.path.expanduser("~/.Trash/E2E New Project*")): shutil.rmtree(t)

    print("[B9] delete a project from the menu, with its export")
    trash = os.path.expanduser("~/.Trash")
    before_trash = set(os.listdir(trash))
    check("select devil's Theme", ax("row", "devil's Theme")[0])
    okm, msg = ax("menu", "プロジェクト", "プロジェクトを削除…")
    check("open delete sheet", okm and ax("wait", "ゴミ箱へ移す", "10")[0], msg)
    okt, msg = ax("toggle", "書き出し音源")
    check("tick exports", okt, msg)
    okp, msg = ax("press", "ゴミ箱へ移す", "exact")
    deadline = time.time() + 20
    while time.time() < deadline and os.path.isdir(old): time.sleep(0.5)
    check("folder trashed", not os.path.isdir(old), msg)
    check("export trashed", not os.path.exists(f"{ROOT}/request/あまねもも/devil's Theme_mix.wav"))
    check("removed from DB", db("select count(*) from projects where name=?", "devil's Theme")[0][0] == 0)
    check("others untouched", sorted(r[0] for r in db("select name from projects")) == ["20260214", "indus beat 1"])
    # Clean up only what this test put in the Trash (copies under the scratch dir are owned by group wheel).
    import grp
    for n in set(os.listdir(trash)) - before_trash:
        f = os.path.join(trash, n)
        if n.startswith("devil's Theme") and grp.getgrgid(os.stat(f).st_gid).gr_name == "wheel":
            shutil.rmtree(f) if os.path.isdir(f) else os.remove(f)
finally:
    app.terminate(); app.wait(timeout=10)
    subprocess.run(["hdiutil", "detach", "/Volumes/TFE2E", "-force"], capture_output=True)
print(f"STAGE B: {ok} passed, {fail} failed")
sys.exit(1 if fail else 0)
