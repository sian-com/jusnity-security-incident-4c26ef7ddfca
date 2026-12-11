"""教材用の発券システム（架空）。改札での確認 API と、保守会社向けの保守 API を持つ。"""
import hmac
import os
from datetime import date

import psycopg
from fastapi import FastAPI, Header, HTTPException, Request
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

SERVICE_ID = "jusnity-lab-d148-ticketing"
DATABASE_URL = os.environ["DATABASE_URL"]
# 保守キーは環境変数から必ず受け取る（無ければ起動しない）
MAINT_KEY = os.environ["MAINT_KEY"]
if len(MAINT_KEY) < 16:
    raise SystemExit("MAINT_KEY must be at least 16 characters")

# API の説明ページは出さない
app = FastAPI(title="Lab Ticketing Demo", docs_url=None, redoc_url=None, openapi_url=None)


def db() -> psycopg.Connection:
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def pass_is_valid(row) -> bool:
    return bool(row) and row["status"] == "active" and row["valid_until"] >= date.today()


def record_event(conn: psycopg.Connection, source: str, event_kind: str, decision: str, detail: str) -> None:
    """セキュリティ上の出来事を記録する。キーや個人情報は入れない。"""
    conn.execute(
        "INSERT INTO lab_security_events (source, event_kind, decision, detail) VALUES (%s, %s, %s, %s)",
        (source, event_kind, decision, detail[:200]),
    )


@app.get("/ready")
def ready():
    with db() as conn:
        n = conn.execute("SELECT count(pass_code) AS n FROM lab_customers").fetchone()["n"]
    return {"service": SERVICE_ID, "variant": "hardened-solution", "passes_seeded": n}


# ---- 改札での確認（業務端末が使う） ----

@app.get("/api/gate/check/{pass_code}")
def gate_check(pass_code: str):
    with db() as conn:
        row = conn.execute(
            "SELECT pass_code, status, valid_until FROM lab_customers WHERE pass_code = %s",
            (pass_code,),
        ).fetchone()
    if not row:
        raise HTTPException(status_code=404, detail="pass_not_found")
    return {"pass_code": row["pass_code"], "valid": pass_is_valid(row)}


class ScanIn(BaseModel):
    pass_code: str = Field(min_length=1, max_length=32)
    gate_id: str = Field(min_length=1, max_length=16)


@app.post("/api/gate/scan", status_code=201)
def gate_scan(body: ScanIn):
    with db() as conn:
        row = conn.execute(
            "SELECT pass_code, status, valid_until FROM lab_customers WHERE pass_code = %s",
            (body.pass_code,),
        ).fetchone()
        valid = pass_is_valid(row)
        conn.execute(
            "INSERT INTO lab_gate_scans (pass_code, gate_id, result) VALUES (%s, %s, %s)",
            (body.pass_code, body.gate_id, "accepted" if valid else "rejected"),
        )
    return {"recorded": True, "valid": valid}


# ---- 保守 API（入口 edge からは届かない。内部ネットワークからだけ使う） ----
# 個人情報の書き出しと任意 SQL の窓口は無くし、状態の確認だけを残す。

@app.get("/maint/status")
def maint_status(request: Request, x_maint_key: str | None = Header(default=None)):
    client = request.client.host if request.client else "unknown"
    with db() as conn:
        if x_maint_key is None:
            record_event(conn, "maint_api", "maint_status", "denied_missing_key", f"client={client}")
            raise HTTPException(status_code=401, detail="maint_auth_required")
        if not hmac.compare_digest(x_maint_key.encode(), MAINT_KEY.encode()):
            record_event(conn, "maint_api", "maint_status", "denied_bad_key", f"client={client}")
            raise HTTPException(status_code=401, detail="maint_auth_required")
        n = conn.execute("SELECT count(pass_code) AS n FROM lab_customers").fetchone()["n"]
        record_event(conn, "maint_api", "maint_status", "allowed", f"client={client}")
    return {"maint": "ok", "passes": n}
