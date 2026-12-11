# jusnity-security-incident-4c26ef7ddfca

2026年2月12日に株式会社ガーラ湯沢が公表した「[弊社サーバーへの不正アクセスによりお客さま情報が漏えいした可能性について](https://gala.co.jp/information_post/60429/)」（同じ告知の[PDF版](https://gala.co.jp/cmsw/wp-content/uploads/2026/02/4d9ec3b44f7b4d83e237592fec8655f4.pdf)）で公表された原因（業務用システムの外部アクセス用に設置していたネットワークルーターの設定のセキュリティ上の不備）と、復旧・再発防止の方針（攻撃を受けたサーバーを使わずに再開、セキュリティ対策と監視体制の強化）から学べる構造を、ローカル環境（`127.0.0.1`）だけで再現・修正演習できる**非公式の学習用リポジトリ**です。

解説記事（公式発表の整理・多層対策・AIエージェントによる修正の実測）：[https://jusnity.shian.space/blog/security-incident-4c26ef7ddfca/](https://jusnity.shian.space/blog/security-incident-4c26ef7ddfca/)

> **重要な注意・利用境界（必ず確認してください）**
>
> - 本教材は株式会社志庵（Jusnity）が作成した**非公式の架空データ教材**です。株式会社ガーラ湯沢およびその関係会社・システムの管理会社とは提携・認定・公式の関係にありません。
> - 中身はすべて教材用に創作した最小構成で、実際のシステムの再現ではありません。ルーターの製品名・メーカー、設定の不備の具体的な中身、侵入の日時と経路、ランサムウェアの種類、サーバーの構成は**公表されていないため再現していません**。ランサムウェア（暗号化や身代金の要求）そのものも実装していません。
> - 第三者が管理するシステムへ検証スクリプトや特殊なリクエストを実行しないでください。実在する個人情報や認証情報を投入しないでください（入っているのは「山田 太郎」「東京都サンプル区」「090-0000-00xx」などの架空データだけです）。
> - 教材用のデモ資格情報（固定の保守キー・固定DBパスワード）を含む、意図的に脆弱性を残した環境です。インターネットへ公開したり、本番・社内システムへ流用したりしないでください。
> - **隔離条件**：共有ネットワークにつながった端末で `main` ブランチを動かす場合は **Docker Engine 28.0.0 以降**を推奨します（28.0.0 未満では `127.0.0.1` に出した公開ポートへ同じ L2 セグメントの他端末から届く場合があるため、旧版では隔離された演習環境でだけ動かしてください）。`main` には任意の SQL を実行できる保守用の窓口があるため、起動中は不審な外部サイトをブラウザで開かないでください。演習を終えたら必ず `docker compose down -v` でコンテナとボリュームを削除してください。

## ブランチ構成（演習用）

| ブランチ | 中身 | 用途 |
|---|---|---|
| `main` | **脆弱性のある構成だけ**（解答なし）＋ `scripts/reproduce.sh` | 問題の再現と、人またはAIエージェントによる多層修正の練習 |
| `solution`（現在） | **多層修正済みの構成** ＋ 厳密な検証スクリプト `scripts/verify_fixed.sh` ＋ 復旧手順 `scripts/restore_from_backup.sh` | 修正後の答え合わせ（`git checkout solution`） |

## 構成図（`main` ブランチ）

```text
[ホスト 127.0.0.1]
   │
   ├─ :23600 ─▶ [edge: nginx（外部アクセス用の入口＝ルーター役）]
   │              └─ すべてのパスを転送（/api/gate/ だけでなく /maint/・/docs・/openapi.json も）
   │                    ▼
   ├─ :23601 ─▶ [app: FastAPI（発券システムの業務サーバー役）]   ← 入口を通らない直通ポート
   │              ├─ /api/gate/check/{pass_code}・/api/gate/scan（改札での確認。本来の業務）
   │              └─ /maint/status・/maint/customers・/maint/sql（保守会社向け。共有の固定キーだけで通る）
   │                    ▼
   └──────────── [db: PostgreSQL]
                  ├─ lab_customers（氏名・住所・電話番号・顔写真の参照）
                  ├─ lab_backup.customer_snapshots（バックアップ。業務ロールが持ち主）
                  ├─ lab_security_events（表はあるが何も記録されない）
                  └─ 接続ロール lab_app は SUPERUSER
```

## 構成図（`solution` ブランチ）

```text
[ホスト 127.0.0.1]
   │
   └─ :23600 ─▶ [edge: nginx（外部アクセス用の入口）]  edge_net と core_net の両方につながる
                  ├─ 許可リスト：GET /ready、GET・POST /api/gate/ 以下だけを転送（許可外メソッドは入口で 405）
                  └─ それ以外のパス（/maint/・%6daint・..・/docs・/openapi.json など）は入口で 404
                        ▼  core_net（internal: true。外への経路なし）
                [app: FastAPI]  直通ポートなし・uid 10001・cap_drop ALL・no-new-privileges
                  ├─ /api/gate/check/{pass_code}・/api/gate/scan（業務）
                  └─ /maint/status だけ（内部からのみ。試みは許可・拒否とも lab_security_events へ）
                        ▼
                [db: PostgreSQL]
                  ├─ lab_app：NOSUPERUSER。lab_customers は pass_code・status・valid_until の参照だけ
                  │            lab_gate_scans・lab_security_events は追加だけ（読み取り・更新・削除は不可）
                  └─ lab_backup スキーマ：持ち主は lab_backup_owner（ログイン不可）。lab_app からは見えない
                     復旧は scripts/restore_from_backup.sh（postgres で実行）
```

### `verify_fixed.sh` が確かめる範囲

- **[1] 入口設定層**：入口経由の改札の確認（有効・期限切れ・未登録・読み取り記録）が動くこと。保守用の経路と説明ページを形を変えた11通りで叩き、すべて入口由来の HTML 404 を返して中身が漏れないこと（許可外メソッド `HEAD /ready`・`DELETE /api/gate/scan` も入口で 405 を返し、正の対照として内部からは `/maint/status` が 200 で動くこと）。業務サーバーと DB にホスト側のポートが無く、入口は `127.0.0.1` だけに出ていること。旧直通ポートにこのラボが応答しないこと（通常は接続拒否の終了コード 7）。業務サーバーと DB が internal ネットワークだけにつながり、業務サーバーから外部宛て2件（`1.1.1.1:443`・`8.8.8.8:53`）への TCP 接続ができないこと。業務サーバーの PID 1 が root 以外で動くこと。外への通信について確かめたのはこの2宛てと internal の設定だけです。
- **[2] DB権限分離層**：業務ロールが SUPERUSER でなく、個人情報の列の参照・`SELECT *`・`lab_customers` への追加/更新/削除/TRUNCATE・`lab_gate_scans` と `lab_security_events` の読み取り/更新/削除/TRUNCATE・public スキーマへの作成・ロールの変更の19操作が SQLSTATE `42501` で拒否され、改札に要る3操作は通ること。業務ロールに残る権限は、`lab_customers` の3列の参照、`lab_gate_scans`・`lab_security_events` への追加と各シーケンスの利用、`pg_catalog` など PostgreSQL の既定で誰でも読めるシステムカタログの参照です。
- **[3] バックアップ隔離と復旧の層**：業務ロールからバックアップへの参照・追加・更新・削除・TRUNCATE・DROP・作成の7操作が `42501` で拒否され、バックアップが6件そろっていて持ち主が `lab_app` でないこと。業務データ1件を管理者権限で上書き（暗号化された想定）して改札で無効になったあと、`restore_from_backup.sh` で有効に戻ること。
- **[4] 監視記録層**：内部から `/maint/status` をキーなし・キー違い2回・正しいキーで叩いたとき、`lab_security_events` にその4件だけが順番どおり（拒否3件・許可1件）記録され、キー（毎回変わる誤りのキーを含む）と個人情報が記録に入らないこと。

教材の範囲：バックアップは初期化のときに1回だけ取り、同じ DB コンテナ内の別スキーマ・別ロールで分けています（定期の取得と別サーバーへの退避は実装していません）。監視は記録までで、通知や自動遮断は実装していません。保守キーはデモ値の共有キーのままなので、使うときは `LAB_MAINT_KEY` で16文字以上の値に変えてください。

## 公式発表の事実と教材用に創作した実装の境界

| 公式発表（2026年2月12日）で確認できる事実 | 教材用に創作した実装（実システムの推定・特定ではありません） |
|---|---|
| **原因**：「業務用システムの外部アクセス用に設置していたネットワークルーターの設定において、セキュリティ上の不備があることが判明しました。」（製品名・設定の中身・侵入の経路であったかどうかは公表されていない） | 外部アクセス用の入口を nginx（`edge`）で表し、`main` では保守用の経路（`/maint/`）や API の説明ページまで全部を業務サーバーへ転送し、さらに入口を通らない直通ポート `:23601` も開いている設定にした。`solution` では入口が転送するパスを業務に要るものだけに絞り、直通ポートを閉じ、業務サーバーと DB を外へ出られない内部ネットワークに置いた |
| **被害**：「2026年2月5日、弊社のリフト券発券システムに障害が発生したため、当該システムの管理会社に調査依頼したところ、一部サーバーに対してランサムウェアの被害が確認できました。」「その後、改めて同社に調査を依頼した結果、暗号化されたデータが保存されたサーバー内に個人情報が含まれていたことが判明しております。」対象は2020年12月16日から2026年2月1日までにGALAシーズンパスポートを購入した顧客の個人情報最大1,518名分で、項目は名前・住所・電話番号・顔写真（クレジットカード情報の外部への漏えいは確認されていない、持ち出しの形跡は現在のところないが調査中、と記載） | 架空の購入者6件（`lab_customers`）。`main` では業務アプリの DB ロール `lab_app` が SUPERUSER で、保守用の SQL 窓口から全列を読み書きできる。`solution` では改札の確認に要る列（`pass_code`・`status`・`valid_until`）の参照と記録の追加だけに権限を絞った（教材用に足した関連対策）。暗号化そのものは実装せず、値を変えない UPDATE で書き換えの権限があることだけを確かめる |
| **復旧**：「なお、当該システムにつきましては、攻撃を受けたサーバーを使用せず必要なセキュリティ対策を行ったうえで、一部機能を除き2月7日より利用を再開しました。」（対策の中身・バックアップの有無は公表されていない） | バックアップ表 `lab_backup.customer_snapshots` を置き、`main` では業務ロールが持ち主で書き換え・削除できる。`solution` では別のロール（`lab_backup_owner`）の持ち物にして業務ロールからは見えなくし、バックアップから戻す手順 `scripts/restore_from_backup.sh` を用意した（教材用に足した関連対策。別サーバーへの退避と定期の取得は省略し、初期化のときに1回だけ取る） |
| **再発防止**：「弊社はこのたびの事態を厳粛に受け止め、今後の調査結果を踏まえてシステムのセキュリティ対策および監視体制の強化を行い、再発防止を図ってまいります。」（何を監視するかは公表されていない） | 記録用の表 `lab_security_events` を置き、`main` では何も記録しない。`solution` では保守 API への接続の試み（許可・拒否）を、キーや個人情報を含めずに記録し、業務ロールからは記録の書き換え・削除ができないようにした（教材用に足した関連対策） |

公表されていない点（侵入の日時と経路、設定の不備の中身、ランサムウェアの種類と攻撃者、サーバーの台数と構成、管理会社の名称、外部への持ち出しの調査結果など）は、このリポジトリでは再現していません。

## 必要環境

- **OS / シェル**：macOS / Linux（Windows の場合は WSL2）
- **Docker / Docker Compose v2**：Docker Engine 28.0.0 以降を推奨（`docker version --format '{{.Server.Version}}'` で確認）
- **コマンド**：`curl`、`bash`、`python3`
- **ポート変更**：環境変数 `LAB_PORT`（既定 `23600`）と `LAB_DIRECT_PORT`（既定 `23601`、`main` の直通ポート指定および `solution` の `verify_fixed.sh` での閉鎖確認で使う）で変えられます。保守キーは `LAB_MAINT_KEY`（既定はデモ値）で変えられます。どれも `.env` ではなくシェルの環境変数で、Compose とスクリプトの両方に渡してください。

## 演習の手順

### 1. 脆弱性のある構成を起動して問題を再現する

```bash
docker compose up -d --build
./scripts/reproduce.sh
```

`reproduce.sh` は `/ready` の応答でこのラボの識別子（`jusnity-lab-d148-ticketing`）を確かめてから検査します（最大30秒待ちます）。期待と1件でも違えば終了コード 1 で止まり、全部通ると最後に `ALL VULNERABILITY REPRODUCTION CHECKS PASSED` を出します。

### 2. 4つの層を修正する

1. **入口設定層（外部アクセス用の入口）**：`edge/nginx.conf` で、外から転送するパスを業務に要るもの（`/ready` と `/api/gate/` 以下）だけにし、`/maint/`（大文字・パーセントエンコード・`..` を含む形も）や `/docs`・`/openapi.json` を外から届かないようにする。`docker-compose.yml` で業務サーバーの直通ポートを閉じる。改札での確認（`/api/gate/check/{pass_code}`・`/api/gate/scan`）は入口経由で今までどおり動くこと。
2. **DB権限分離層**：`db/init.sql` で業務ロール `lab_app` から SUPERUSER を外し、`lab_customers` の個人情報の列（`full_name`・`postal_address`・`phone`・`face_photo_ref`）を読めず、更新・削除・TRUNCATE もできないようにする。改札の確認に要る列の参照と、`lab_gate_scans`・`lab_security_events` への追加だけを許す（記録の書き換え・削除はできない）。
3. **バックアップ隔離と復旧の層**：`lab_backup.customer_snapshots` を業務ロールから読み書き・削除できないようにし（スキーマごと見えなくする）、バックアップの中身（6件）は残したまま、業務データが壊れたときにバックアップから戻せるようにする。
4. **監視記録層**：保守 API（`/maint/`）への接続の試みを、許可・拒否（キーなし・キー違い）の別とともに `lab_security_events` に記録する。記録にキーや個人情報を含めない。

### 3. 停止・ブランチの切り替え・答え合わせ

`main` と `solution` は Compose のプロジェクト名を分けています（`jusnity-lab-d148-main` / `jusnity-lab-d148-solution`）。ポートは同じなので、**ブランチを切り替える前に必ず今のブランチで `docker compose down -v` を実行してください**。

```bash
docker compose down -v
git checkout solution
docker compose up -d --build
./scripts/verify_fixed.sh
docker compose down -v
```

## 関連リンク（Jusnity）

- 解説記事：[https://jusnity.shian.space/blog/security-incident-4c26ef7ddfca/](https://jusnity.shian.space/blog/security-incident-4c26ef7ddfca/)
- 実践演習の例題：[Jusnity の例題一覧](https://jusnity.shian.space/drills/)
- 法人研修・相談：[お問い合わせ（初回相談・見積もり無料）](https://jusnity.shian.space/contact/)
