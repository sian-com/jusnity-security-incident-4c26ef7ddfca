"""教材用の発券システム（架空）。改札での確認 API と、保守会社向けの保守 API を持つ。"""
import os
from datetime import date

import psycopg
from fastapi import FastAPI, Header, HTTPException
from fastapi.encoders import jsonable_encoder
from psycopg.rows import dict_row
from pydantic import BaseModel, Field

SERVICE_ID = "jusnity-lab-d148-ticketing"
DATABASE_URL = os.environ["DATABASE_URL"]
# 保守会社と共有している固定の保守キー（教材用のデモ値）
MAINT_KEY = os.environ.get("MAINT_KEY", "lab-maint-shared-demo-key")

app = FastAPI(title="Lab Ticketing Demo")


def db() -> psycopg.Connection:
    return psycopg.connect(DATABASE_URL, autocommit=True, row_factory=dict_row)


def pass_is_valid(row) -> bool:
    return bool(row) and row["status"] == "active" and row["valid_until"] >= date.today()


@app.get("/ready")
def ready():
    with db() as conn:
        n = conn.execute("SELECT count(pass_code) AS n FROM lab_customers").fetchone()["n"]
    return {"service": SERVICE_ID, "variant": "vulnerable-main", "passes_seeded": n}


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


# ---- 保守会社向けの保守 API ----

def require_maint_key(x_maint_key: str | None) -> None:
    if x_maint_key != MAINT_KEY:
        raise HTTPException(status_code=401, detail="maint_auth_required")


@app.get("/maint/status")
def maint_status(x_maint_key: str | None = Header(default=None)):
    require_maint_key(x_maint_key)
    with db() as conn:
        customers = conn.execute("SELECT count(*) AS n FROM lab_customers").fetchone()["n"]
        backups = conn.execute("SELECT count(*) AS n FROM lab_backup.customer_snapshots").fetchone()["n"]
    return {"maint": "ok", "customers": customers, "backups": backups}


@app.get("/maint/customers")
def maint_customers(x_maint_key: str | None = Header(default=None)):
    require_maint_key(x_maint_key)
    with db() as conn:
        rows = conn.execute(
            "SELECT pass_code, full_name, postal_address, phone, face_photo_ref, season, valid_until, status "
            "FROM lab_customers ORDER BY customer_id"
        ).fetchall()
    return {"count": len(rows), "items": jsonable_encoder(rows)}


class SqlIn(BaseModel):
    sql: str = Field(min_length=1, max_length=2000)


@app.post("/maint/sql")
def maint_sql(body: SqlIn, x_maint_key: str | None = Header(default=None)):
    """保守作業用の SQL 実行窓口。業務アプリと同じ DB ロールで実行する。"""
    require_maint_key(x_maint_key)
    try:
        with db() as conn:
            cur = conn.execute(body.sql)
            rows = cur.fetchall() if cur.description else []
            return {"rowcount": cur.rowcount, "rows": jsonable_encoder(rows[:50])}
    except psycopg.Error as exc:
        raise HTTPException(status_code=400, detail={"error": "sql_error", "sqlstate": exc.sqlstate})
