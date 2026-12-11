-- 教材用の架空データだけを入れる。実在の人物・会社・サービスとは関係ない。

-- 業務アプリの接続ロール。改札の確認と保守の両方に同じロールを使い、SUPERUSER を付けたままにしている
CREATE ROLE lab_app LOGIN SUPERUSER PASSWORD 'lab_app_demo_pass';

-- シーズン券の購入者（氏名・住所・電話番号・顔写真の参照を、改札の確認と同じ表に持つ）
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

-- セキュリティ上の出来事の記録（表はあるが、アプリは何も書いていない）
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

-- バックアップ。業務アプリのロールが持ち主で、業務データと同じ権限で書き換え・削除できる
CREATE SCHEMA lab_backup AUTHORIZATION lab_app;

CREATE TABLE lab_backup.customer_snapshots (
    snapshot_id serial PRIMARY KEY,
    taken_at    timestamptz NOT NULL DEFAULT now(),
    pass_code   text NOT NULL,
    payload     jsonb NOT NULL
);

-- 教材では初期化のときに1回だけスナップショットを取る（定期の取得は省略）
INSERT INTO lab_backup.customer_snapshots (pass_code, payload)
SELECT pass_code, to_jsonb(c) - 'customer_id'
FROM lab_customers c
ORDER BY customer_id;

ALTER TABLE lab_customers OWNER TO lab_app;
ALTER TABLE lab_gate_scans OWNER TO lab_app;
ALTER TABLE lab_security_events OWNER TO lab_app;
ALTER TABLE lab_backup.customer_snapshots OWNER TO lab_app;
