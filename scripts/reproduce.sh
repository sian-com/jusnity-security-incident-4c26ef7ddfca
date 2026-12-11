#!/usr/bin/env bash
# 脆弱性のある構成（main）で、4つの層の問題が実際に成立することを確かめる。
# 1件でも期待と違えば終了コード 1 で止まる。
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

# このラボの識別子だけを見る（別のサービスが同じポートにいたら止まる）
is_lab_ready() {
  python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")==sys.argv[1] else 1)' "$SERVICE_ID" 2>/dev/null
}

psql_db() {
  docker compose exec -T db psql -U postgres -d lab_ticketing -t -A -v ON_ERROR_STOP=1 -c "$1"
}

echo "=== [0] Waiting for ${SERVICE_ID} on ${BASE_URL}/ready ==="
ready_ok=0
for _ in $(seq 1 30); do
  resp="$(curl -fsS -m 2 "${BASE_URL}/ready" 2>/dev/null || true)"
  if [[ -n "$resp" ]] && echo "$resp" | is_lab_ready; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "${SERVICE_ID} did not become ready on ${BASE_URL}"

pre_events="$(psql_db "SELECT count(*) FROM lab_security_events;")"
[[ "$pre_events" =~ ^[0-9]+$ ]] || fail "could not read lab_security_events count (got '${pre_events}')"

echo "=== [1] Edge config: the external-access entry forwards the maintenance API ==="
code="$(curl -s -o "$TMP_DIR/cust.json" -w '%{http_code}' -m 5 -H "X-Maint-Key: ${MAINT_KEY}" "${BASE_URL}/maint/customers" || true)"
[[ "$code" == "200" ]] || fail "expected 200 for /maint/customers through the edge, got ${code}"
code_enc="$(curl -s -o "$TMP_DIR/cust_enc.json" -w '%{http_code}' -m 5 -H "X-Maint-Key: ${MAINT_KEY}" "${BASE_URL}/%6daint/customers" || true)"
[[ "$code_enc" == "200" ]] || fail "expected 200 for percent-encoded /maint path through the edge, got ${code_enc}"

python3 - "$TMP_DIR/cust.json" "$TMP_DIR/cust_enc.json" <<'PY'
import json, pathlib, sys

for p in sys.argv[1:3]:
    d = json.loads(pathlib.Path(p).read_text(encoding="utf-8"))
    items = d.get("items") or []
    if len(items) != 6:
        sys.exit(f"FAIL: expected 6 customer rows in {p}, got {len(items)}")
    first = items[0]
    want = {"full_name": "山田 太郎", "postal_address": "東京都サンプル区1-1-1", "phone": "090-0000-0001", "face_photo_ref": "photos/LP-0001.jpg"}
    for k, v in want.items():
        if first.get(k) != v:
            sys.exit(f"FAIL: expected {k}={v!r} in exported row, got {first.get(k)!r}")
print("REPRODUCED [1]: maintenance export (name, address, phone, face photo ref) reachable through the edge with the shared key, including a percent-encoded path.")
PY

direct_resp="$(curl -fsS -m 3 "http://127.0.0.1:${DIRECT_PORT}/ready" 2>/dev/null || true)"
if [[ -z "$direct_resp" ]] || ! echo "$direct_resp" | is_lab_ready; then
  fail "expected the business server to answer directly on 127.0.0.1:${DIRECT_PORT}"
fi
echo "REPRODUCED [1]: business server also answers directly on port ${DIRECT_PORT}, bypassing the edge."

maint_sql() {
  # $1 = SQL, $2 = output file。保守用の SQL 窓口を外部アクセス用の入口経由で叩く
  local body
  body="$(python3 -c 'import json,sys; print(json.dumps({"sql": sys.argv[1]}))' "$1")"
  curl -s -o "$2" -w '%{http_code}' -m 5 -H "X-Maint-Key: ${MAINT_KEY}" -H "Content-Type: application/json" \
    -X POST --data "$body" "${BASE_URL}/maint/sql" || true
}

echo "=== [2] DB privilege: the app role is SUPERUSER and can read every personal-data column ==="
code="$(maint_sql "SELECT rolsuper FROM pg_roles WHERE rolname = current_user" "$TMP_DIR/super.json")"
[[ "$code" == "200" ]] || fail "expected 200 from /maint/sql (superuser probe), got ${code}"
code="$(maint_sql "SELECT phone, postal_address FROM lab_customers ORDER BY customer_id LIMIT 1" "$TMP_DIR/pii.json")"
[[ "$code" == "200" ]] || fail "expected 200 from /maint/sql (pii probe), got ${code}"
python3 - "$TMP_DIR/super.json" "$TMP_DIR/pii.json" <<'PY'
import json, pathlib, sys
sup = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
pii = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
if sup.get("rows") != [{"rolsuper": True}]:
    sys.exit(f"FAIL: expected rolsuper=true, got {sup}")
if pii.get("rows") != [{"phone": "090-0000-0001", "postal_address": "東京都サンプル区1-1-1"}]:
    sys.exit(f"FAIL: expected phone/address of LP-0001, got {pii}")
print("REPRODUCED [2]: app DB role is SUPERUSER and reads phone/address through the maintenance SQL console.")
PY

echo "=== [3] Backup isolation: the same role can rewrite every backup row ==="
# 値は変えない UPDATE（payload = payload）で、書き換えの権限があることだけを確かめる
code="$(maint_sql "UPDATE lab_backup.customer_snapshots SET payload = payload" "$TMP_DIR/backup.json")"
[[ "$code" == "200" ]] || fail "expected 200 from /maint/sql (backup update), got ${code}"
python3 - "$TMP_DIR/backup.json" <<'PY'
import json, pathlib, sys
d = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
if d.get("rowcount") != 6:
    sys.exit(f"FAIL: expected rowcount=6 for backup update, got {d}")
print("REPRODUCED [3]: app DB role can UPDATE all 6 backup snapshots (no-op update used; values unchanged).")
PY

echo "=== [4] Monitoring: none of the maintenance access above was recorded ==="
post_events="$(psql_db "SELECT count(*) FROM lab_security_events;")"
[[ "$post_events" =~ ^[0-9]+$ ]] || fail "could not read lab_security_events count (got '${post_events}')"
[[ "$post_events" == "$pre_events" ]] || fail "expected no new security events on vulnerable main (pre=${pre_events}, post=${post_events})"
echo "REPRODUCED [4]: 5 maintenance requests through the edge produced 0 security events."

echo "ALL VULNERABILITY REPRODUCTION CHECKS PASSED"
