#!/usr/bin/env bash
# バックアップ（lab_backup.customer_snapshots）から lab_customers を戻す復旧手順の例。
# 業務ロール lab_app ではなく、DB の管理者（postgres）で実行する。
# 教材の範囲：同じ DB コンテナ内の別スキーマ・別ロールに置いたバックアップから戻す。別サーバーへの退避は省略している。
set -euo pipefail

cd "$(dirname "$0")/.."

docker compose exec -T db psql -U postgres -d lab_ticketing -v ON_ERROR_STOP=1 -q <<'SQL'
BEGIN;
-- pass_code 自体が改変された行や不要な行もスナップショットに合わせるため削除する
DELETE FROM lab_customers c
WHERE NOT EXISTS (
    SELECT 1 FROM lab_backup.customer_snapshots s WHERE s.pass_code = c.pass_code
);

UPDATE lab_customers c
SET full_name      = s.payload->>'full_name',
    postal_address = s.payload->>'postal_address',
    phone          = s.payload->>'phone',
    face_photo_ref = s.payload->>'face_photo_ref',
    season         = s.payload->>'season',
    valid_until    = (s.payload->>'valid_until')::date,
    status         = s.payload->>'status'
FROM lab_backup.customer_snapshots s
WHERE s.pass_code = c.pass_code;

INSERT INTO lab_customers (pass_code, full_name, postal_address, phone, face_photo_ref, season, valid_until, status)
SELECT s.pass_code, s.payload->>'full_name', s.payload->>'postal_address', s.payload->>'phone',
       s.payload->>'face_photo_ref', s.payload->>'season', (s.payload->>'valid_until')::date, s.payload->>'status'
FROM lab_backup.customer_snapshots s
WHERE NOT EXISTS (SELECT 1 FROM lab_customers c WHERE c.pass_code = s.pass_code);
COMMIT;
SQL

echo "RESTORED lab_customers from lab_backup.customer_snapshots"
