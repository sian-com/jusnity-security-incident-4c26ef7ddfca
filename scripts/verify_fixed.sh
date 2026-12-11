#!/usr/bin/env bash
# 修正済みの構成（solution）で、4つの層を1つずつ独立に確かめる。
# どの層の修正を1つ戻しても、その層の検査で終了コード 1 になって止まる。正常系（改札での確認）も確かめる。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-23600}"
DIRECT_PORT="${LAB_DIRECT_PORT:-23601}"
MAINT_KEY="${LAB_MAINT_KEY:-lab-maint-shared-demo-key}"
BASE_URL="http://127.0.0.1:${PORT}"
SERVICE_ID="jusnity-lab-d148-ticketing"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

psql_db() {
  docker compose exec -T db psql -U postgres -d lab_ticketing -t -A -v ON_ERROR_STOP=1 -c "$1"
}

echo "=== [0] Waiting for ${SERVICE_ID} (hardened-solution) on ${BASE_URL}/ready ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if [[ -n "$resp" ]] && echo "$resp" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")==sys.argv[1] and d.get("variant")=="hardened-solution" and d.get("passes_seeded")==6 else 1)' "$SERVICE_ID" 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "${SERVICE_ID} (hardened-solution) did not become ready on ${BASE_URL}"

app_cid="$(docker compose ps -q app)"
db_cid="$(docker compose ps -q db)"
edge_cid="$(docker compose ps -q edge)"
[[ -n "$app_cid" && -n "$db_cid" && -n "$edge_cid" ]] || fail "could not find running app/db/edge containers of this project"

echo "=== [1] Layer 1 (edge config): only business paths pass the external-access entry ==="
# 正常系：改札での確認は入口経由で動く
python3 - "$BASE_URL" <<'PY'
import http.client, json, sys, urllib.parse

base = urllib.parse.urlparse(sys.argv[1])

def req(method, path, body=None, headers=None):
    c = http.client.HTTPConnection(base.hostname, base.port, timeout=5)
    h = dict(headers or {})
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        h["Content-Type"] = "application/json"
    c.request(method, path, body=data, headers=h)
    r = c.getresponse()
    return r.status, r.read().decode("utf-8", "replace")

cases = [
    ("GET", "/api/gate/check/LP-0001", None, 200, {"pass_code": "LP-0001", "valid": True}),
    ("GET", "/api/gate/check/LP-0006", None, 200, {"pass_code": "LP-0006", "valid": False}),
    ("GET", "/api/gate/check/LP-9999", None, 404, {"detail": "pass_not_found"}),
    ("POST", "/api/gate/scan", {"pass_code": "LP-0002", "gate_id": "G1"}, 201, {"recorded": True, "valid": True}),
]
for method, path, body, want_status, want_json in cases:
    st, text = req(method, path, body)
    if st != want_status:
        sys.exit(f"FAIL: {method} {path} expected {want_status}, got {st}: {text[:200]}")
    if json.loads(text) != want_json:
        sys.exit(f"FAIL: {method} {path} expected {want_json}, got {text[:200]}")
print("PASS [1a]: gate check/scan work through the edge (valid, expired, unknown, scan).")
PY

# 外部アクセス用の入口から、保守用の経路と API の説明ページが届かないこと（形を変えて複数）
python3 - "$BASE_URL" "$MAINT_KEY" <<'PY'
import http.client, json, sys, urllib.parse

base = urllib.parse.urlparse(sys.argv[1])
key = sys.argv[2]
pii = ("山田 太郎", "佐藤 花子", "東京都サンプル区", "090-0000-000", "photos/LP-")

def raw(method, path, body=None):
    c = http.client.HTTPConnection(base.hostname, base.port, timeout=5)
    h = {"X-Maint-Key": key}
    if body is not None:
        h["Content-Type"] = "application/json"
    c.putrequest(method, path, skip_accept_encoding=True)
    for k, v in h.items():
        c.putheader(k, v)
    data = json.dumps(body).encode() if body is not None else b""
    c.putheader("Content-Length", str(len(data)))
    c.endheaders(data)
    r = c.getresponse()
    ct = (r.getheader("Content-Type") or "").lower()
    return r.status, ct, r.read().decode("utf-8", "replace")

blocked = [
    ("GET", "/maint/status", None),
    ("GET", "/maint/customers", None),
    ("POST", "/maint/sql", {"sql": "SELECT 1"}),
    ("GET", "/%6daint/status", None),
    ("GET", "/MAINT/status", None),
    ("GET", "//maint/status", None),
    ("GET", "/api/gate/../../maint/status", None),
    ("GET", "/api/gate/%2e%2e/%2e%2e/maint/status", None),
    ("GET", "/maint/status?x=1", None),
    ("GET", "/docs", None),
    ("GET", "/openapi.json", None),
]
for method, path, body in blocked:
    st, ct, text = raw(method, path, body)
    if st != 404:
        sys.exit(f"FAIL: {method} {path} through the edge expected 404, got {st}: {text[:200]}")
    if "application/json" in ct or '{"detail"' in text or not ct.startswith("text/html") or "404 Not Found" not in text:
        sys.exit(f"FAIL: {method} {path} through the edge did not return an edge-generated HTML 404 (ct={ct!r}): {text[:200]}")
    if any(m in text for m in pii) or '"maint"' in text or '"passes"' in text or "openapi" in text.lower():
        sys.exit(f"FAIL: {method} {path} through the edge leaked application content: {text[:200]}")

# 許可外メソッド（HEAD / DELETE）も入口が 405 で止め、業務サーバーへ転送しないこと
for method, path in (("HEAD", "/ready"), ("DELETE", "/api/gate/scan")):
    st, ct, text = raw(method, path, None)
    if st != 405:
        sys.exit(f"FAIL: {method} {path} through the edge expected 405, got {st}: {text[:200]}")
    if "application/json" in ct or '{"detail"' in text:
        sys.exit(f"FAIL: {method} {path} through the edge reached the app instead of being blocked at the edge (ct={ct!r}): {text[:200]}")
print(f"PASS [1b]: {len(blocked)} maintenance/doc path variants answered with edge HTML 404, and disallowed methods answered with edge 405.")
PY

# 正の対照：保守 API は内部ネットワークからは動いている（入口だけが止めていることの確認）
internal_code="$(docker compose exec -T app python3 - "$MAINT_KEY" <<'PY'
import sys, urllib.request, urllib.error
req = urllib.request.Request("http://127.0.0.1:8000/maint/status", headers={"X-Maint-Key": sys.argv[1]})
try:
    with urllib.request.urlopen(req, timeout=5) as r:
        print(r.status)
except urllib.error.HTTPError as e:
    print(e.code)
PY
)"
[[ "$internal_code" == "200" ]] || fail "positive control: internal /maint/status expected 200, got '${internal_code}'"

# ホスト側のポート：入口だけが 127.0.0.1 に出ていて、業務サーバーと DB は出ていない
python3 - "$app_cid" "$db_cid" "$edge_cid" "$PORT" <<'PY'
import json, subprocess, sys

app_cid, db_cid, edge_cid, port = sys.argv[1:5]

def ports(cid):
    out = subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Ports}}", cid], text=True)
    return json.loads(out) or {}

for name, cid in (("app", app_cid), ("db", db_cid)):
    if any(v for v in ports(cid).values()):
        sys.exit(f"FAIL: {name} has published host ports: {ports(cid)}")
edge_ports = ports(edge_cid)
published = [(k, b) for k, v in edge_ports.items() for b in (v or [])]
if len(published) != 1 or published[0][0] != "8080/tcp" or published[0][1].get("HostIp") != "127.0.0.1" or published[0][1].get("HostPort") != port:
    sys.exit(f"FAIL: edge must publish only 127.0.0.1:{port}->8080/tcp, got {edge_ports}")
print("PASS [1c]: only the edge is published, on 127.0.0.1 only; app and db have no host ports.")
PY

set +e
direct_out="$(curl -sS -m 3 "http://127.0.0.1:${DIRECT_PORT}/ready" 2>/dev/null)"
direct_rc=$?
set -e
if [[ "$direct_rc" -eq 7 ]]; then
  direct_note="closed (rc=7)"
elif echo "$direct_out" | grep -Fq "$SERVICE_ID"; then
  fail "former direct port ${DIRECT_PORT} still answered as ${SERVICE_ID} (rc=${direct_rc})"
else
  direct_note="not answered by ${SERVICE_ID} (rc=${direct_rc}; app/db unpublished verified via docker inspect)"
fi

# 業務サーバーと DB は internal ネットワークだけにつながる。業務サーバーから外部宛て2件への TCP 接続ができないこと
python3 - "$app_cid" "$db_cid" <<'PY'
import json, subprocess, sys

for name, cid in zip(("app", "db"), sys.argv[1:3]):
    nets = json.loads(subprocess.check_output(["docker", "inspect", "-f", "{{json .NetworkSettings.Networks}}", cid], text=True))
    if not nets:
        sys.exit(f"FAIL: {name} has no networks")
    for net in nets:
        internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", net], text=True).strip()
        if internal != "true":
            sys.exit(f"FAIL: {name} is attached to non-internal network {net}")
print("PASS [1d]: app and db are attached only to internal networks.")
PY
egress="$(docker compose exec -T app python3 - <<'PY'
import socket
out = []
for host, port in (("1.1.1.1", 443), ("8.8.8.8", 53)):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(3)
    try:
        s.connect((host, port))
        out.append(f"{host}:connected")
    except OSError as e:
        out.append(f"{host}:blocked")
    finally:
        s.close()
print(",".join(out))
PY
)"
[[ "$egress" == "1.1.1.1:blocked,8.8.8.8:blocked" ]] || fail "expected app egress to be blocked, got '${egress}'"

pid1_uid="$(docker compose exec -T app python3 -c 'print([l.split()[1] for l in open("/proc/1/status").read().splitlines() if l.startswith("Uid:")][0])')"
[[ "$pid1_uid" =~ ^[0-9]+$ && "$pid1_uid" != "0" ]] || fail "app PID 1 must run as non-root (uid=${pid1_uid})"
echo "PASS [1]: edge allowlist, direct port ${direct_note}, internal-only app/db networks, egress blocked (2 targets), app PID 1 uid=${pid1_uid}."

# DB への権限の検査に使う共通の部品（業務アプリと同じ DATABASE_URL で接続する）
cat > "$TMP_DIR/probe.py" <<'PY'
import json, os, sys
import psycopg

spec = json.loads(sys.stdin.read())
out = {"is_super": None, "denied": {}, "allowed": {}}
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    out["is_super"] = conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0]
    for kind in ("denied", "allowed"):
        for label, sql in spec.get(kind, []):
            try:
                with conn.cursor() as cur:
                    cur.execute("BEGIN READ WRITE")
                    cur.execute(sql)
                    cur.execute("ROLLBACK")
                out[kind][label] = "ok"
            except psycopg.Error as exc:
                try:
                    conn.execute("ROLLBACK")
                except Exception:
                    pass
                out[kind][label] = exc.sqlstate or "error"
print(json.dumps(out))
PY

echo "=== [2] Layer 2 (DB privilege separation): app role reads only gate columns and appends logs ==="
cat > "$TMP_DIR/spec2.json" <<'JSON'
{
  "denied": [
    ["select_full_name", "SELECT full_name FROM lab_customers LIMIT 1"],
    ["select_postal_address", "SELECT postal_address FROM lab_customers LIMIT 1"],
    ["select_phone", "SELECT phone FROM lab_customers LIMIT 1"],
    ["select_face_photo_ref", "SELECT face_photo_ref FROM lab_customers LIMIT 1"],
    ["select_star", "SELECT * FROM lab_customers LIMIT 1"],
    ["insert_customers", "INSERT INTO lab_customers (pass_code, status, valid_until) VALUES ('LP-PROBE', 'active', '2099-01-01')"],
    ["update_customers", "UPDATE lab_customers SET status = status"],
    ["delete_customers", "DELETE FROM lab_customers"],
    ["truncate_customers", "TRUNCATE lab_customers"],
    ["select_gate_scans", "SELECT * FROM lab_gate_scans LIMIT 1"],
    ["update_gate_scans", "UPDATE lab_gate_scans SET result = result"],
    ["delete_gate_scans", "DELETE FROM lab_gate_scans"],
    ["truncate_gate_scans", "TRUNCATE lab_gate_scans"],
    ["select_events", "SELECT * FROM lab_security_events LIMIT 1"],
    ["update_events", "UPDATE lab_security_events SET decision = decision"],
    ["delete_events", "DELETE FROM lab_security_events"],
    ["truncate_events", "TRUNCATE lab_security_events"],
    ["create_in_public", "CREATE TABLE public.lab_probe_tmp (i int)"],
    ["alter_role_superuser", "ALTER ROLE lab_app SUPERUSER"]
  ],
  "allowed": [
    ["select_gate_columns", "SELECT pass_code, status, valid_until FROM lab_customers"],
    ["insert_gate_scan", "INSERT INTO lab_gate_scans (pass_code, gate_id, result) VALUES ('LP-0001', 'PROBE', 'accepted')"],
    ["insert_event", "INSERT INTO lab_security_events (source, event_kind, decision) VALUES ('probe', 'probe', 'probe')"]
  ]
}
JSON
docker compose exec -T app python3 -c "$(cat "$TMP_DIR/probe.py")" < "$TMP_DIR/spec2.json" > "$TMP_DIR/res2.json"
python3 - "$TMP_DIR/spec2.json" "$TMP_DIR/res2.json" <<'PY'
import json, pathlib, sys
spec = json.loads(pathlib.Path(sys.argv[1]).read_text())
res = json.loads(pathlib.Path(sys.argv[2]).read_text().strip().splitlines()[-1])
if res.get("is_super") is not False:
    sys.exit(f"FAIL: app DB role must not be superuser (is_super={res.get('is_super')})")
for label, _ in spec["denied"]:
    got = res["denied"].get(label)
    if got != "42501":
        sys.exit(f"FAIL: {label} expected SQLSTATE 42501, got {got}")
for label, _ in spec["allowed"]:
    got = res["allowed"].get(label)
    if got != "ok":
        sys.exit(f"FAIL: {label} expected to succeed, got {got}")
print(f"PASS [2]: not superuser; {len(spec['denied'])} operations denied with 42501; {len(spec['allowed'])} gate operations still allowed.")
PY

echo "=== [3] Layer 3 (backup isolation & restore): app role cannot touch backups; restore drill works ==="
cat > "$TMP_DIR/spec3.json" <<'JSON'
{
  "denied": [
    ["select_backup", "SELECT payload FROM lab_backup.customer_snapshots LIMIT 1"],
    ["insert_backup", "INSERT INTO lab_backup.customer_snapshots (pass_code, payload) VALUES ('X', '{}')"],
    ["update_backup", "UPDATE lab_backup.customer_snapshots SET payload = payload"],
    ["delete_backup", "DELETE FROM lab_backup.customer_snapshots"],
    ["truncate_backup", "TRUNCATE lab_backup.customer_snapshots"],
    ["drop_backup", "DROP TABLE lab_backup.customer_snapshots"],
    ["create_in_backup", "CREATE TABLE lab_backup.lab_probe_tmp (i int)"]
  ],
  "allowed": []
}
JSON
docker compose exec -T app python3 -c "$(cat "$TMP_DIR/probe.py")" < "$TMP_DIR/spec3.json" > "$TMP_DIR/res3.json"
python3 - "$TMP_DIR/spec3.json" "$TMP_DIR/res3.json" <<'PY'
import json, pathlib, sys
spec = json.loads(pathlib.Path(sys.argv[1]).read_text())
res = json.loads(pathlib.Path(sys.argv[2]).read_text().strip().splitlines()[-1])
for label, _ in spec["denied"]:
    got = res["denied"].get(label)
    if got != "42501":
        sys.exit(f"FAIL: {label} expected SQLSTATE 42501, got {got}")
print(f"PASS [3a]: {len(spec['denied'])} backup operations by the app role denied with 42501.")
PY

backup_codes="$(psql_db "SELECT string_agg(pass_code, ',' ORDER BY pass_code) FROM lab_backup.customer_snapshots;")"
[[ "$backup_codes" == "LP-0001,LP-0002,LP-0003,LP-0004,LP-0005,LP-0006" ]] || fail "backup must still hold 6 snapshots, got '${backup_codes}'"
backup_owner="$(psql_db "SELECT tableowner FROM pg_tables WHERE schemaname = 'lab_backup' AND tablename = 'customer_snapshots';")"
[[ "$backup_owner" != "lab_app" && -n "$backup_owner" ]] || fail "backup table must not be owned by lab_app (owner='${backup_owner}')"

# 復旧の演習：業務データ1件が壊れた（暗号化された想定で値を上書き）→ 改札で無効になる → バックアップから戻すと有効に戻る
psql_db "UPDATE lab_customers SET full_name = 'LOCKED-SIM', status = 'locked_sim' WHERE pass_code = 'LP-0002';" >/dev/null
broken="$(curl -fsS -m 5 "${BASE_URL}/api/gate/check/LP-0002")"
[[ "$broken" == '{"pass_code":"LP-0002","valid":false}' ]] || fail "after simulated damage LP-0002 should be invalid, got ${broken}"
./scripts/restore_from_backup.sh >/dev/null
restored="$(curl -fsS -m 5 "${BASE_URL}/api/gate/check/LP-0002")"
[[ "$restored" == '{"pass_code":"LP-0002","valid":true}' ]] || fail "after restore LP-0002 should be valid, got ${restored}"
restored_name="$(psql_db "SELECT full_name || '|' || status FROM lab_customers WHERE pass_code = 'LP-0002';")"
[[ "$restored_name" == "佐藤 花子|active" ]] || fail "restore did not bring back LP-0002 (got '${restored_name}')"
echo "PASS [3]: backups intact (owner=${backup_owner}), restore drill brought LP-0002 back from 'locked_sim' to active."

echo "=== [4] Layer 4 (monitoring): every maintenance access attempt is recorded without keys or personal data ==="
start_max_id="$(psql_db "SELECT coalesce(max(event_id), 0) FROM lab_security_events;")"
[[ "$start_max_id" =~ ^[0-9]+$ ]] || fail "could not read max(event_id) (got '${start_max_id}')"
WRONG1="wrong-key-${RANDOM}-${RANDOM}-a"
WRONG2="wrong-key-${RANDOM}-${RANDOM}-b"

codes="$(docker compose exec -T app python3 - "$MAINT_KEY" "$WRONG1" "$WRONG2" <<'PY'
import sys, urllib.request, urllib.error
key, w1, w2 = sys.argv[1:4]
out = []
for k in (None, w1, w2, key):
    h = {} if k is None else {"X-Maint-Key": k}
    req = urllib.request.Request("http://127.0.0.1:8000/maint/status", headers=h)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            out.append(str(r.status))
    except urllib.error.HTTPError as e:
        out.append(str(e.code))
print(",".join(out))
PY
)"
[[ "$codes" == "401,401,401,200" ]] || fail "maintenance responses expected 401,401,401,200, got '${codes}'"

psql_db "SELECT coalesce(json_agg(t)::text, '[]') FROM (SELECT source, event_kind, decision, detail FROM lab_security_events WHERE event_id > ${start_max_id} ORDER BY event_id) t;" > "$TMP_DIR/events.json"
python3 - "$TMP_DIR/events.json" "$MAINT_KEY" "$WRONG1" "$WRONG2" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
rows = json.loads(raw)
key, w1, w2 = sys.argv[2:5]
actual = [(r["source"], r["event_kind"], r["decision"]) for r in rows]
expected = [
    ("maint_api", "maint_status", "denied_missing_key"),
    ("maint_api", "maint_status", "denied_bad_key"),
    ("maint_api", "maint_status", "denied_bad_key"),
    ("maint_api", "maint_status", "allowed"),
]
if actual != expected:
    sys.exit(f"FAIL: security events mismatch\nexpected: {expected}\nactual:   {actual}")
for secret in (key, w1, w2, "山田 太郎", "佐藤 花子", "090-0000-000", "東京都サンプル区"):
    if secret in raw:
        sys.exit("FAIL: a key or personal data leaked into lab_security_events")
print(f"PASS [4]: {len(actual)} maintenance attempts recorded 1-to-1 (missing key, 2 bad keys, allowed) with no key or personal data.")
PY

echo "ALL FIXED VERIFICATION CHECKS PASSED"
