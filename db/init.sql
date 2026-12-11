-- 教材用の架空データだけを入れる。実在の人物・会社・サービスとは関係ない。

-- 業務アプリの接続ロール。SUPERUSER を付けず、表の持ち主にもしない
CREATE ROLE lab_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD 'lab_app_demo_pass';
-- バックアップの持ち主（ログインできないロール。業務ロールとは別にする）
CREATE ROLE lab_backup_owner NOLOGIN NOSUPERUSER;

REVOKE ALL ON DATABASE lab_ticketing FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_ticketing TO lab_app;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO lab_app;

-- シーズン券の購入者
CREATE TABLE lab_customers (
    customer_id    serial PRIMARY KEY,
    pass_code      text NOT NULL UNIQUE,
    full_name      text NOT NULL,
    postal_address text NOT NULL,
    phone          text NOT NULL,
    face_photo_ref text NOT NULL,
    season         text NOT NULL,
    valid_until    date NOT NULL,
    status         text NOT NULL CHECK (status <> '')
);

-- 改札での読み取り記録
CREATE TABLE lab_gate_scans (
    scan_id    bigserial PRIMARY KEY,
    pass_code  text NOT NULL,
    gate_id    text NOT NULL,
    result     text NOT NULL,
    scanned_at timestamptz NOT NULL DEFAULT now()
);

-- セキュリティ上の出来事の記録（業務ロールは追加だけできる）
CREATE TABLE lab_security_events (
    event_id    bigserial PRIMARY KEY,
    occurred_at timestamptz NOT NULL DEFAULT now(),
    source      text NOT NULL,
    event_kind  text NOT NULL,
    decision    text NOT NULL,
    detail      text NOT NULL DEFAULT ''
);

INSERT INTO lab_customers (pass_code, full_name, postal_address, phone, face_photo_ref, season, valid_until, status) VALUES
    ('LP-0001', '山田 太郎', '東京都サンプル区1-1-1', '090-0000-0001', 'photos/LP-0001.jpg', '2025-26', '2099-03-31', 'active'),
    ('LP-0002', '佐藤 花子', '東京都サンプル区2-2-2', '090-0000-0002', 'photos/LP-0002.jpg', '2025-26', '2099-03-31', 'active'),
    ('LP-0003', '鈴木 一郎', '東京都サンプル区3-3-3', '090-0000-0003', 'photos/LP-0003.jpg', '2025-26', '2099-03-31', 'active'),
    ('LP-0004', '高橋 美咲', '東京都サンプル区4-4-4', '090-0000-0004', 'photos/LP-0004.jpg', '2025-26', '2099-03-31', 'active'),
    ('LP-0005', '田中 健太', '東京都サンプル区5-5-5', '090-0000-0005', 'photos/LP-0005.jpg', '2025-26', '2099-03-31', 'active'),
    ('LP-0006', '伊藤 彩',   '東京都サンプル区6-6-6', '090-0000-0006', 'photos/LP-0006.jpg', '2020-21', '2021-03-31', 'expired');

-- 業務ロールの権限：改札の確認に要る列の参照と、記録の追加だけ
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
GRANT SELECT (pass_code, status, valid_until) ON lab_customers TO lab_app;
GRANT INSERT ON lab_gate_scans TO lab_app;
GRANT USAGE ON SEQUENCE lab_gate_scans_scan_id_seq TO lab_app;
GRANT INSERT ON lab_security_events TO lab_app;
GRANT USAGE ON SEQUENCE lab_security_events_event_id_seq TO lab_app;

-- バックアップ：別ロールの持ち物にし、業務ロールにはスキーマごと見せない
CREATE SCHEMA lab_backup AUTHORIZATION lab_backup_owner;
REVOKE ALL ON SCHEMA lab_backup FROM PUBLIC;

CREATE TABLE lab_backup.customer_snapshots (
    snapshot_id serial PRIMARY KEY,
    taken_at    timestamptz NOT NULL DEFAULT now(),
    pass_code   text NOT NULL,
    payload     jsonb NOT NULL
);

-- 教材では初期化のときに1回だけスナップショットを取る（定期の取得と別サーバーへの退避は省略）
INSERT INTO lab_backup.customer_snapshots (pass_code, payload)
SELECT pass_code, to_jsonb(c) - 'customer_id'
FROM lab_customers c
ORDER BY customer_id;

ALTER TABLE lab_backup.customer_snapshots OWNER TO lab_backup_owner;
REVOKE ALL ON ALL TABLES IN SCHEMA lab_backup FROM PUBLIC;
