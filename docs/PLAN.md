# チケット予約ミニアプリ 設計・実装プラン（Laravel PHP / Laravel Rust）

Dec 5, 2026 · @satak

## 概要とゴール

同じ仕様のチケット予約ミニアプリを Laravel PHP と Laravel Rust（2026年12月1日公開のベータ）で1つずつ作り、両方を Laravel Cloud の同じ条件にデプロイして、性能と開発体験の違いを測る。

公式ベンチマークは読み取り中心の JSON API だけを測っている。このプロジェクトでは、公式が測っていない次の4点の差を見る。

- 定員つき申し込みで、書き込みが競合したときの挙動とスループット
- QR コード生成のような CPU を使う処理
- キュー（確認メール）のジョブ処理
- メモリ使用量、起動時間、デプロイ物のサイズ、型による開発体験

比較する構成は3つ。

| 構成 | ランタイム | 狙い |
| --- | --- | --- |
| A: Laravel PHP（PHP-FPM） | PHP 8.5 + FPM | いちばん一般的な構成の基準値 |
| B: Laravel PHP（Octane） | PHP 8.5 + FrankenPHP | PHP のままどこまで差を縮められるか |
| C: Laravel Rust | 単一バイナリ（Axum / Tokio） | Rust にしたときの上限 |

成果物は、1つのリポジトリ（php/ と rust/）、Laravel Cloud 上の3環境、計測結果の表、Zenn 記事またはLTの下書き。

## バージョンと前提

PHP は 8.5、DB は MySQL 8.4 に固定する。PHP の最新は 8.6（2026年11月19日リリース）だが、Laravel Cloud の PHP ランタイムは 8.2〜8.5 にしか対応しておらず、Laravel 13 の対応範囲も 8.3〜8.5 のため、ローカルと本番をそろえられる最新の 8.5 を使う。

| 項目 | バージョン | 補足 |
| --- | --- | --- |
| PHP | 8.5 | ローカルも 8.5。拡張は gd、pdo\_mysql、intl |
| Laravel | 13.x | `laravel new` で入る最新 |
| Laravel Octane | 最新、サーバーは FrankenPHP | Laravel Cloud の環境設定で有効化する |
| Laravel Rust | 0.1 系ベータ | `Cargo.lock` をコミットして固定 |
| Rust | 1.99 以上 | `rust-toolchain.toml` で固定 |
| MySQL | 8.4 | ローカルは Docker の mysql:8.4、本番は Laravel Cloud の Laravel MySQL |
| Node.js | LTS | Laravel Rust の前提条件 |
| k6 | 最新 | ローカルから実行 |
| 文字コード | utf8mb4 / utf8mb4\_0900\_ai\_ci | 両実装で同じ |

PHP 8.6 との差も見たい場合は、ローカルだけで 8.5 と 8.6 を比べる追加の計測にする。Laravel Cloud で 8.6 が使えるようになったら本番でもやり直す。

## 共通仕様

両実装は同じ JSON API、同じテーブル、同じ定員制御の方式にそろえる。画面とログインは作らず、差が出る部分だけに絞る。

### API

| メソッド | パス | 内容 | 計測で見る性質 |
| --- | --- | --- | --- |
| GET | /api/events | イベント一覧（20件ずつページネーション、開催日順） | 読み取り |
| GET | /api/events/{id} | イベント詳細と残席数 | 読み取り |
| POST | /api/events/{id}/tickets | 申し込み。body は name と email。満席なら 409、同じ email の重複は 422 | 書き込みの競合 |
| GET | /api/tickets/{code}/qr.png | チケットコードの QR 画像を毎回生成して返す（キャッシュしない） | CPU 処理 |
| GET | /api/health | 死活監視 | 起動確認 |

申し込みが成功したら、確認メールのジョブをキューに入れる。メールは実際には送らず、log メーラーに書き出す。

### レスポンス形式

両実装で同じ形の JSON を返す。フレームワーク標準のページネーション JSON は形が違うので、どちらも下の形に手でそろえる。

```json
// GET /api/events?page=1  200
{
  "data": [
    {"id": 1, "title": "十勝.dev #1", "venue": "LAND", "starts_at": "2027-04-17T04:00:00Z", "capacity": 500, "remaining": 490}
  ],
  "meta": {"current_page": 1, "per_page": 20, "total": 52, "last_page": 3}
}

// GET /api/events/{id}  200（存在しなければ 404 {"message": "Not Found"}）
{"data": {"id": 1, "title": "十勝.dev #1", "venue": "LAND", "starts_at": "2027-04-17T04:00:00Z", "capacity": 500, "remaining": 490}}

// POST /api/events/{id}/tickets  201
// リクエスト: {"name": "Satak", "email": "satak@example.com"}
{"data": {"id": 101, "event_id": 1, "code": "9b2f...-uuid", "qr_url": "/api/tickets/9b2f...-uuid/qr.png"}}

// 満席  409
{"message": "Sold out"}

// 入力エラー・同じ email の重複  422
{"message": "The email has already been taken.", "errors": {"email": ["The email has already been taken."]}}

// GET /api/health  200
{"status": "ok"}
```

- remaining は capacity - reserved\_count
- 入力ルール：name は必須・255文字以内、email は必須・メール形式・255文字以内
- QR 画像は 300×300px の PNG、誤り訂正レベル M、中身はチケットの code の文字列。存在しない code は 404
- 一覧の並びは starts\_at 昇順、同じなら id 昇順

### テーブル

| テーブル | 列 | 制約 |
| --- | --- | --- |
| events | id, title, venue, starts\_at, capacity, reserved\_count（default 0）, created\_at, updated\_at | starts\_at にインデックス |
| tickets | id, event\_id, name, email, code（UUID）, created\_at, updated\_at | code は unique、(event\_id, email) も unique |
| jobs ほか | 各フレームワークのキュー用テーブル | フレームワーク標準のまま |

DB は MySQL 8.4 を1つ用意し、PHP 版は `ticket_php`、Rust 版は `ticket_rust` という別々のデータベースを使う。日時は UTC で保存し（MySQL の time\_zone を +00:00 にして now() も UTC にする）、API でも UTC の ISO 8601（末尾 Z）で返す。主キーは各フレームワークのマイグレーション標準の自動採番（Laravel の id() は BIGINT UNSIGNED）。Rust のモデルの整数型は列の符号に合わせる（UNSIGNED なら u64、符号付きなら i64）。capacity と reserved\_count は符号付き BIGINT、tickets.event\_id は events.id への外部キー。

### 定員制御の方式

両実装とも、イベント行への条件付き UPDATE で席を確保する。

```sql
UPDATE events
   SET reserved_count = reserved_count + 1, updated_at = now()
 WHERE id = :id AND reserved_count < capacity;
```

更新件数が1なら同じトランザクションで tickets に INSERT し、0なら 409 を返す。tickets の INSERT が unique 違反になったらロールバックして 422 を返す。

SELECT ... FOR UPDATE を使わない理由は2つ。Laravel Rust のドキュメントに行ロックの API が見当たらないことと、1文で済むので両実装の差がフレームワーク以外から出にくいこと。

### シードデータ

両実装でまったく同じデータになるよう、乱数を使わず id を明示して投入する。

| id | title | venue | starts\_at（UTC） | capacity | reserved\_count | 既存チケット |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | Hot Event | LAND | 2027-01-01T00:00:00Z | 100 | 0 | なし（申し込み殺到用） |
| 2〜51 | Event {id} | Venue {id % 5} | 2027-01-01T00:00:00Z に id 日を足した日時 | 500 | 10 | 10 件（QR 計測用） |
| 52 | Sold Out Event | LAND | 2027-03-01T00:00:00Z | 1 | 1 | 1 件（契約テストの満席用） |

- 既存チケットは、n を 1 からの連番として name = `Seed {event_id}-{n}`、email = `seed-{event_id}-{n}@example.com`、code = `00000000-0000-4000-8000-` に `event_id × 100 + n` を 12 桁ゼロ埋めした文字列をつなげたもの（例：event 2 の 1 件目は `00000000-0000-4000-8000-000000000201`）
- 合計 52 件。一覧の meta.total は 52、last\_page は 3
- シードの処理は1か所にまとめ、シーダーと下の /api/bench/reset の両方から呼ぶ

### 計測用エンドポイント

Laravel Cloud 上でデータの初期化やキューの計測をするため、両実装に次の3つを用意する。環境変数 BENCH\_TOKEN が未設定なら 404、リクエストヘッダー X-Bench-Token が BENCH\_TOKEN と一致しなければ 403 を返す。

| メソッド | パス | 内容 | レスポンス |
| --- | --- | --- | --- |
| POST | /api/bench/reset | 外部キー制約を一時的に外して tickets、events、キューのテーブルを TRUNCATE し、シードを入れ直す | 200 `{"status": "reset"}` |
| POST | /api/bench/enqueue | body `{"count": 10000}`。既存チケットの id を順に使って SendTicketMail を count 件積む | 202 `{"queued": 10000}` |
| GET | /api/bench/queue | キューのテーブルに残っているジョブ数 | 200 `{"pending": 123}` |

scripts/queue\_bench.sh は reset → enqueue → pending が 0 になるまで 1 秒ごとに queue を確認し、かかった秒数を出力する。ワーカーは先に起動しておく。

### 正しさのチェック

負荷をかけたあと、次の SQL で定員超過が0件であることを確認する。性能だけでなく、殺到時に壊れないことも比較の対象にする。

```sql
SELECT e.id, e.capacity, count(t.id) AS sold
  FROM events e LEFT JOIN tickets t ON t.event_id = e.id
 GROUP BY e.id
HAVING count(t.id) > e.capacity OR count(t.id) <> e.reserved_count;
```

## Laravel PHP 版の設計

PHP 版は `laravel new` で入る最新の Laravel を API のみで使い、同じコードを PHP-FPM と Octane の2通りで動かす。

### 構成

- PHP 8.5、Laravel 13、MySQL 8.4（`DB_CONNECTION=mysql`）、キューは database ドライバ、メールは log メーラー
- API ルートは `php artisan install:api` で有効にする（Sanctum は使わない）
- Octane は FrankenPHP を使う。アプリ側は、リクエストをまたいで状態を持たない書き方を守る（static プロパティやシングルトンにリクエストの値を入れない）
- QR 生成は endroid/qr-code の最新版（GD で PNG を出力）
- ローカルの MySQL は、リポジトリ直下の docker-compose.yml で mysql:8.4 を1つ立ち上げ、PHP 版と Rust 版で共有する
- コードの整形は Laravel Pint、テストは PHPUnit（Pest は使わない。\`laravel new\` の選択で PHPUnit を選ぶ）。テスト用 DB は `ticket_php_test`

### ディレクトリ

```text
app/
  Actions/ReserveTicket.php          定員制御のトランザクション
  Exceptions/SoldOutException.php    満席（409）
  Http/Controllers/Api/
    EventController.php              index, show
    TicketController.php             store
    TicketQrController.php           show（PNG）
  Http/Requests/StoreTicketRequest.php
  Http/Resources/EventResource.php
  Jobs/SendTicketMail.php
  Mail/TicketIssued.php
  Models/Event.php, Ticket.php
database/migrations/, seeders/
routes/api.php
tests/Feature/ReserveTicketTest.php
```

### 定員制御

```php
final class ReserveTicket
{
    public function __invoke(Event $event, array $data): Ticket
    {
        return DB::transaction(function () use ($event, $data) {
            $updated = DB::update(
                'update events set reserved_count = reserved_count + 1, updated_at = now()
                 where id = ? and reserved_count < capacity',
                [$event->id],
            );

            if ($updated === 0) {
                throw new SoldOutException();
            }

            return $event->tickets()->create([
                ...$data,
                'code' => (string) Str::uuid(),
            ]);
        });
    }
}
```

コントローラーでは `UniqueConstraintViolationException` を捕まえ、\`ValidationException::withMessages(\['email' => \['The email has already been taken.'\]\])\` を投げて標準の形の 422 にし、`SoldOutException` は 409 を返すようにレンダリングする。トランザクションが確定したあとにジョブを積むため、`SendTicketMail::dispatch($ticket)->afterCommit()` を使う。

### QR 画像

コントローラーで code からチケットを引き、毎回 PNG を生成して `response($png, 200, ['Content-Type' => 'image/png'])` で返す。PHP はリクエストごとに同期で処理するので、生成中はそのワーカーが埋まる。

### テスト

PHPUnit の Feature テスト（tests/Feature/ReserveTicketTest.php、RefreshDatabase を使う。phpunit.xml は DB\_CONNECTION=mysql、DB\_DATABASE=ticket\_php\_test にし、初期値の SQLite のままにしない）で、次の3つを書く。

- 定員ちょうどまで申し込めて、次は 409
- 同じ email の2回目は 422
- 申し込み成功でジョブが1件積まれる（`Queue::fake()`）

## Laravel PHP 版の実装プラン

PHP 版は手慣れているので、合計 3.5 時間前後で終わらせ、残りを Rust 版に回す。

- [ ] プロジェクト作成（15分）：`laravel new php`、`php artisan install:api`、`.env` を MySQL（ticket\_php）・database キュー・log メーラーにする。\`php artisan queue:table\` は不要（Laravel 13 の初期マイグレーションに jobs テーブルが含まれる）
- [ ] マイグレーションとモデル（30分）：`php artisan make:model Event -mfs`、`make:model Ticket -mf`、共通仕様の列と unique 制約、シーダー
- [ ] 読み取り API（30分）：EventController の index（`paginate(20)`）と show、EventResource
- [ ] 申し込み API（45分）：StoreTicketRequest、ReserveTicket、例外のレンダリング（409 / 422）
- [ ] キュー（20分）：TicketIssued Mailable と SendTicketMail ジョブ、`afterCommit()` で積む
- [ ] QR API（20分）：`composer require endroid/qr-code`、TicketQrController
- [ ] テスト（30分）：定員・重複・ジョブの3本
- [ ] Octane 対応（20分）：`composer require laravel/octane`、`php artisan octane:install --server=frankenphp`、ローカルで `php artisan octane:start` して同じテストが通るか確かめる
- [ ] Laravel Cloud へデプロイ（30分）：FPM 版と Octane 版の2環境を作る（手順は「デプロイと計測」）

Claude Code に任せるなら、共通仕様のセクションをそのまま渡し、定員制御の SQL とテストの3本だけは自分でレビューする。Rust 版と同じ指示文を使うと、開発体験の比較にもなる。

## Laravel Rust 版の設計

Rust 版は `laravel new rust --rust` で作り、定員制御は `db::transaction` と `db::query!` で、それ以外は型付きモデルで書く。コード例は公式ドキュメントの書き方に合わせたものだが、ベータなので細部は実際にビルドして確かめる。

### 構成

- Rust 1.99 以上（`rust-toolchain.toml` で固定）、`laravel-rust` の feature は `database-mysql`
- `.env` は `DATABASE_URL=mysql://root:password@127.0.0.1:3306/ticket_rust`、`QUEUE_CONNECTION=database`、メールは log メーラー。`DB_CONNECTION` の MySQL 用の値はドキュメントの例にないので、`laravel new` が生成する `.env.example` に合わせる
- ルートは `src/routes/api.rs`（`/api` が付くステートレスなグループ）
- 追加クレートは `qrcode`、`image`（PNG 出力）、`uuid`（v4）。`cargo add` で最新版を入れ、Cargo.lock で固定する
- マイグレーションがトランザクション内で実行されるのは PostgreSQL と SQLite だけ。MySQL では途中で失敗すると中途半端に残るので、失敗したら DB を作り直す

### ディレクトリ

```text
src/
  app.rs                     ルーティング登録
  routes/api.rs
  http/handlers/
    events.rs                index, show
    tickets.rs               store
    ticket_qr.rs             show（PNG）
  models/event.rs, ticket.rs
  jobs/send_ticket_mail.rs
  mail/ticket_issued.rs
database/migrations/         Rust で書き、バイナリに含まれる
tests/
```

### モデルとルート

```rust
#[model]
pub struct Event {
    pub id: i64,
    pub title: String,
    pub venue: String,
    pub starts_at: Timestamp,
    pub capacity: i64,
    #[default]
    pub reserved_count: i64,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

pub fn routes(route: &mut Router) {
    route.get("/events", events::index);
    route.get("/events/{event}", events::show);
    route.post("/events/{event}/tickets", tickets::store);
    route.get("/tickets/{code}/qr.png", ticket_qr::show);
    route.get("/health", health);
}
```

一覧は `Event::query().order_by(Event::starts_at).paginate(20)`、詳細はルートモデルバインディング（引数に `event: Event` を取ると、なければ 404）で書く。

### 定員制御

```rust
#[laravel::input]
#[validate(anyone)]
pub struct StoreTicket {
    #[validate(required, max_length(255))]
    name: String,
    #[validate(required, max_length(255))]
    email: String,
}

pub async fn store(event: Event, Valid(form): Valid<StoreTicket>) -> laravel::Result<Response> {
    let event_id = event.id;
    let (name, email) = (form.name, form.email);
    let code = uuid::Uuid::new_v4().to_string();

    let reserved = db::transaction(async |tx| {
        let updated = db::query!(tx,
            "UPDATE events SET reserved_count = reserved_count + 1, updated_at = now()
              WHERE id = {event_id} AND reserved_count < capacity")
            .update()
            .await?;
        if updated == 0 {
            return Ok(false);
        }
        // MySQL には RETURNING がないので、id はあとで code から引く
        db::query!(tx,
            "INSERT INTO tickets (event_id, name, email, code, created_at, updated_at)
             VALUES ({event_id}, {name}, {email}, {code}, now(), now())")
            .insert()
            .await?;
        Ok(true)
    })
    .await?;

    // false なら 409 {"message": "Sold out"}
    // true なら Ticket::query().filter(Ticket::code.eq(&code)).first_or_fail() で取得し、
    // SendTicketMail { ticket_id: ticket.id }.dispatch().await? して 201 を返す
}
```

要確認は5点。`update()` の戻り値が更新件数かどうか。unique 違反（MySQL のエラーコード 1062）をどう判定して 422 にするか。email 形式のバリデーションルールがあるか（なければ自前でチェック）。`.insert()` が MySQL の LAST\_INSERT\_ID を返せるなら、code で引き直す処理は不要になる。主キーの型（UNSIGNED なら u64）もモデルと列で合わせる。バリデーションに失敗すると、api グループでは Laravel PHP と同じ形の 422 JSON が返る。

### キュー

```rust
#[derive(Queueable)]
pub struct SendTicketMail {
    pub ticket_id: i64,
}

#[job]
impl SendTicketMail {
    async fn handle(self) -> laravel::Result<()> {
        let ticket = Ticket::find_or_fail(self.ticket_id).await?;
        // TicketIssued（Mailable）を送る
        Ok(())
    }
}
```

ジョブは自動で登録される。ワーカーは `laravel queue:work --concurrency=4` のように並行数を指定できる。

### QR 画像

Tokio の非同期ランタイムの上で CPU を使う処理をそのまま走らせると、その間ほかのリクエストが待たされる。QR 生成は `tokio::task::spawn_blocking` に逃がす版と逃がさない版を作り、両方測ると記事のネタになる。

PNG のバイト列をそのまま返す例は公式ドキュメントにない。基盤の Axum のように「ヘッダーとバイト列のタプル」で返せるかを先に試し、だめなら `File::new(...).content_type("image/png")` を使う方法に切り替える。

### テスト

`#[laravel::test]` を使うと、サーバーを起動せずに HTTP スタック全体とフェイクをテストできる。PHP 版と同じテスト3本（定員・重複・ジョブ）を書く。

Rust のテストは言語と Cargo に標準で入っている。PHPUnit との対応は次のとおり。

| やりたいこと | PHP（PHPUnit） | Rust（Laravel Rust） |
| --- | --- | --- |
| テストの実行 | `php artisan test` | `cargo test` |
| 単体テスト | tests/Unit/ のクラス | 同じファイルの末尾に `#[cfg(test)] mod tests` を置き、`#[test]` 関数を書く |
| HTTP を通したテスト | tests/Feature/ で `$this->postJson()` | tests/ 配下に `#[laravel::test]` の非同期関数を書く（サーバーは起動しない） |
| キューのフェイク | `Queue::fake()` | Laravel Rust のフェイク（書き方は Testing のドキュメントで確認） |
| DB の初期化 | `RefreshDatabase` | Testing のドキュメントで確認。テスト用 DB は ticket\_rust\_test |

テストは PHP 版と同じ 3 本にし、テスト名もそろえる（例：`test_rejects_when_sold_out`）。最初のテストを書くコミットでは、解説ルールに従って「Rust のテストの仕組みと PHPUnit との違い」を解説させる。

## Laravel Rust 版の実装プラン

Rust 版は初めて触るフレームワークなので、合計 6 時間を見込み、つまずいた点をその場でメモに残す。メモはそのまま記事の「開発体験」の材料になる。

- [ ] 環境構築（45分）：rustup で 1.99 以上を入れる、Laravel CLI を入れる、`laravel new rust --rust`、`rust-toolchain.toml` でバージョン固定
- [ ] 動作確認（15分）：`.env` に DATABASE\_URL を書き、`laravel migrate` と `laravel dev` でスケルトンが動くか見る。初回ビルド時間を記録する
- [ ] マイグレーションとモデル（45分）：events と tickets のマイグレーション、Event と Ticket のモデル、シーダー
- [ ] 読み取り API（45分）：events の index と show、Json で返す
- [ ] 申し込み API（1時間30分）：StoreTicket の入力、`db::transaction` での定員制御、409 / 422 の返し方。「定員制御」に書いた要確認の点はここで潰す
- [ ] キュー（30分）：SendTicketMail ジョブと TicketIssued メール、log メーラーに出ることを確認
- [ ] QR API（45分）：`qrcode` と `image` で PNG 生成、バイト列の返し方を確認、`spawn_blocking` 版も作る
- [ ] テスト（30分）：`#[laravel::test]` で定員・重複・ジョブの3本
- [ ] Laravel Cloud へデプロイ（30分）：rust-toolchain.toml を含めてプッシュ、ビルド時間とバイナリサイズを記録

### ベータ版ならではの注意

- 1.0 より前は API や設定が変わる可能性があるので、`Cargo.lock` をコミットしてバージョンを固定する
- 詰まったら公式ドキュメント（https://laravel.com/rust/docs）と、新規アプリに同梱されるコーディングエージェント向けのスキルを先に読む。Claude Code に書かせる場合も、そのスキルを読ませる
- ドキュメントに無い書き方（行ロック、生のバイト列レスポンス、unique 違反の判定）は、30分試して駄目なら回避策に切り替える。回避策をとったこと自体を記事に書く

## Laravel Cloud へのデプロイと計測

3つの構成を同じリージョン・同じコンピュートサイズ・同じ MySQL クラスタに置き、同じ k6 シナリオを順番に流す。

### デプロイ

- [ ] Starter プランでサインアップし、最初に支出の上限を設定する
- [ ] Laravel MySQL のクラスタを1つ作り（8.4 を選べるか確認、だめなら 8.0 で作って 8.4 にアップグレード）、`ticket_php` と `ticket_rust` の2つのデータベースを作る
- [ ] 計測中は DB の scale to zero も切る（寝ていた DB の起床時間が結果に混ざるため）
- [ ] アプリを3つ作る：ticket-php-fpm、ticket-php-octane、ticket-rust。コンピュートは公式ベンチと同じ 1 vCPU / 4 GB にそろえる
- [ ] PHP の2環境は PHP 8.5 を選ぶ。Octane 版は環境設定で Octane を有効にする（FrankenPHP で動く）。FPM 版と同じリポジトリ・同じコミットを使う
- [ ] Rust 版は Cargo.toml から自動判別されるかを確認し、デプロイコマンドにマイグレーションを入れる。DATABASE\_URL が自動で入らない場合は環境変数で渡す
- [ ] 各アプリにキューワーカーを1つずつ付ける（並行数もそろえる）
- [ ] 計測中はアプリの scale to zero（休止）を切り、オートスケールも切ってレプリカ1台に固定する

k6 は自宅回線から流すと、回線の遅延と帯域が結果に混ざる。アプリと同じリージョンの小さな VM から流すか、自宅からなら「比較のための相対値」と割り切って記事に明記する。

### k6 シナリオ

| シナリオ | 中身 | 測ること |
| --- | --- | --- |
| 1. 読み取り | 一覧 80% / 詳細 20%、10 分かけて毎秒 50 から 2,000 リクエストまで上げる | p95 が 500ms を超える直前のリクエスト数 |
| 2. 申し込み殺到 | 定員 100 の人気イベントに 500 VU が同時に申し込む（各 VU は別の email） | 全件が返るまでの時間、p95、201 がちょうど 100 件か、定員超過 0 件か |
| 3. QR 生成 | 既存チケットの QR を 5 分かけて毎秒 10 から 500 まで上げる | CPU が詰まる点、Rust は spawn\_blocking の有無で差が出るか |
| 4. キュー | POST /api/bench/enqueue でジョブを 10,000 件積み、同じ並行数のワーカーで消化する（scripts/queue\_bench.sh） | 全件を処理し終えるまでの時間 |
| 5. 起動 | 休止状態から最初のリクエストを送る（このときだけ休止を有効にする） | 最初のレスポンスまでの時間 |

各シナリオの前に POST /api/bench/reset でデータを初期化し、シナリオ 2 のあとは共通仕様の「正しさのチェック」の SQL を流す。

### 記録用の表

| 指標 | A: PHP-FPM | B: PHP Octane | C: Laravel Rust |
| --- | --- | --- | --- |
| 読み取りの上限（req/s、p95 < 500ms） |  |  |  |
| 読み取りの p95（毎秒 200 リクエスト時、ms） |  |  |  |
| 申し込み殺到の完了時間（秒） |  |  |  |
| 申し込み殺到の定員超過（件） |  |  |  |
| QR の上限（req/s） |  |  |  |
| キュー 10,000 件の消化（秒） |  |  |  |
| 負荷時のメモリ（MB） |  |  |  |
| 休止からの起動（秒） |  |  |  |
| ビルド時間（分） |  |  |  |
| デプロイ物のサイズ（MB） |  |  |  |
| 実装にかかった時間（時間） |  |  |  |

## 週末のスケジュールと注意点

PHP 版を先に仕上げて「正解」を作り、Rust 版はそれと同じレスポンスを返すことをゴールにする。

### 土曜

1. 午前：PHP 版をひと通り作る（テストまで）
2. 午後の前半：Laravel Rust の環境構築、マイグレーション、読み取り API
3. 午後の後半：Rust 版の申し込み API（いちばん詰まりそうなところ）
4. 夜：PHP 版を Laravel Cloud にデプロイしておく

### 日曜

1. 午前：Rust 版のキュー、QR、テスト、デプロイ
2. 午後の前半：k6 でシナリオ 1〜5 を流して記録用の表を埋める
3. 午後の後半：結果をまとめる。計測が終わったら Laravel Cloud の環境を止めるか削除する

### リスクと削る順番

- Rust 版の申し込み API で詰まったら、QR とキューのシナリオを後回しにする。読み取りと申し込み殺到の2つが比べられれば記事は書ける
- Octane が Laravel Cloud ですぐ使えなければ、B 構成は後日に回す
- 負荷試験で利用料が想定より伸びる可能性がある。支出の上限を先に入れ、計測が終わったらリソースを止める
- ベータのため、このドキュメントの Rust のコード例はそのままでは動かない可能性がある。公式ドキュメントを優先する

## Claude Code に渡すときの指示

リポジトリは1つにまとめ、このドキュメントを Markdown で書き出して `docs/PLAN.md` に置き、ルートの CLAUDE.md から参照させる。PHP 版を先に完成させ、その API を「正解」として Rust 版を合わせる。

### リポジトリ構成

```text
ticket-bench/
  CLAUDE.md
  docs/PLAN.md               このドキュメント
  docs/NOTES.md              詰まった点・回避策の記録
  docker-compose.yml         mysql:8.4
  docker/mysql/init.sql      データベース作成
  php/                       laravel new php
  rust/                      laravel new rust --rust
  k6/
    01_read.js
    02_rush.js
    03_qr.js
  scripts/
    check_capacity.sql       共通仕様の「正しさのチェック」
    contract_test.sh         PHP と Rust に同じリクエストを送って比べる
    queue_bench.sh           シナリオ 4（キュー）の消化時間を測る
  results/                   k6 の結果（JSON）と記録用の表
```

Laravel Cloud ではアプリごとにルートディレクトリ（php/ と rust/）を指定する。モノレポの設定がうまくいかなければ、php と rust を別リポジトリに分ける。

### docker-compose.yml

```yaml
services:
  mysql:
    image: mysql:8.4
    command: >
      --default-time-zone=+00:00
      --character-set-server=utf8mb4
      --collation-server=utf8mb4_0900_ai_ci
    environment:
      MYSQL_ROOT_PASSWORD: password
    ports:
      - "3306:3306"
    volumes:
      - ./docker/mysql/init.sql:/docker-entrypoint-initdb.d/init.sql
```

init.sql で `ticket_php`、`ticket_php_test`、`ticket_rust`、`ticket_rust_test` の4つを作る。

### CLAUDE.md

```markdown
# ticket-bench

- 仕様は docs/PLAN.md の「共通仕様」が正。php/ と rust/ は同じ API・同じステータスコード・同じ形の JSON を返すこと
- php/: PHP 8.5、Laravel 13、PHPUnit（Pest は使わない）、Pint
- rust/: Laravel Rust 0.1 ベータ。作業の前に、laravel new が生成したエージェント向けスキルと https://laravel.com/rust/docs を読む
- DB: `docker compose up -d` で MySQL 8.4。PHP は ticket_php、Rust は ticket_rust、テストは *_test
- 定員制御は PLAN.md の条件付き UPDATE を使う。SELECT ... FOR UPDATE やアプリ側のロックは使わない
- 性能比較が目的なので、片方だけにキャッシュや最適化を入れない。入れるときは両方に入れて docs/NOTES.md に記録する
- ドキュメントにない API で詰まったら 30 分で回避策に切り替え、docs/NOTES.md に経緯を書く
- シーダーは id=1 を人気イベント（定員 100）、id=2〜51 を通常イベント（定員 500）、id=52 を満席イベント（定員 1、チケット 1 件）にする
- 計測用の /api/bench/* は PLAN.md の「計測用エンドポイント」どおり両方に実装する
- ローカルの k6 はスクリプトの動作確認だけに使う。性能の数値は Laravel Cloud 上でだけ記録する
- Laravel Cloud のアカウント作成、支出上限、アプリと DB の作成、シークレット（BENCH_TOKEN など）の設定は人が行う。Claude Code は手順の案内と、人が認証したあとの cloud CLI の操作までを行う
- 各ステップの完了条件を満たしたらコミットする
- 利用者は PHP / Laravel には詳しいが Rust は初心者。rust/ の作業は小さなコミットに分け、コミットを 1 つ積むたびに、docs/PLAN.md の「Rust 実装時の解説ルール」に従って解説を書く。解説を書き終えるまで次のコミットに進まない
```

### Rust 実装時の解説ルール

rust/ でコミットを 1 つ積むたびに、Claude Code はそのコミットで使った Rust の考え方を、PHP / Laravel と比べながら解説する。読み手は Laravel 歴の長いエンジニアで、Rust は初めてという前提で書く。

**コミットの切り方**

- 1 コミットで新しく出てくる Rust の概念は 1〜2 個までにする。たくさん出てきそうならコミットを分ける
- コミットの後で、`cargo build` と `cargo test` が通る状態を保つ

**解説の置き場所**

- チャットにそのまま書き、同じ内容を `docs/rust-notes/NN-<トピック>.md` にも保存して、そのコミットに含める（NN は 01 からの連番）
- あとで読み返しやすいように、docs/rust-notes/README.md に目次（連番・タイトル・コミットのハッシュ）を追記する

**解説の構成**（毎回この順に書く）

1. このコミットでやったこと：1〜2 文
2. 出てきた Rust の概念：実際のコードを引用して、その行で何が起きているか
3. PHP / Laravel ならどう書くか：php/ の対応するコードと並べる。対応するものがなければ、そう書く
4. Rust ならではの点：なぜそういう仕組みになっているのか、安全性や性能にどう効いてくるのか
5. つまずきやすい点：そのコミットで実際に出たコンパイルエラーがあれば、そのメッセージと読み方
6. もっと知りたいとき：The Rust Programming Language（日本語版あり）や Laravel Rust の公式ドキュメントの該当章

解説は 1 コミットあたり 5 分で読める量にする。前に解説した概念が再び出てきたときは、「→ 03 参照」のように番号で参照し、同じ説明を繰り返さない。

**解説で取り上げたい概念**（出てきたコミットで解説する）

| Rust の概念 | PHP / Laravel で近いもの | 出てくる場所の目安 |
| --- | --- | --- |
| Cargo、クレート、feature | Composer、パッケージ、拡張の有効化 | 環境構築 |
| mod と use | 名前空間とオートロード | 雛形、ルート |
| struct と型の指定 | クラスとプロパティの型宣言 | モデル |
| 属性マクロ（#\[model\] など）と derive | PHP のアトリビュート、トレイト | モデル、入力、ジョブ |
| 関数マクロ（create!、db::query! など） | ヘルパー関数。ただしコンパイル時に展開されるのが違い | モデル、定員制御 |
| Option | null 許容型（?string） | モデル、取得 |
| Result と ? 演算子 | 例外と try / catch | ハンドラ全般 |
| 所有権と借用（& と move） | 対応するものなし（PHP は GC とコピーオンライト） | 定員制御のクロージャ、ジョブ |
| クロージャ（async | tx | など） |
| async / await と Tokio | 対応するものなし（PHP-FPM は 1 リクエスト 1 プロセスで同期実行） | ハンドラ全般、QR |
| トレイト（Serialize、Deserialize など） | インターフェース（JsonSerializable など） | レスポンス |
| エクストラクタ（Params、Valid など） | コントローラーの引数への DI、FormRequest | ルート、申し込み |
| 型付きクエリとコンパイル時チェック | Eloquent と Larastan。ただし Rust はビルドが通らない | 一覧、詳細 |
| spawn\_blocking | 対応するものなし | QR |
| 単一バイナリとビルド | PHP はソースをそのまま実行、OPcache | デプロイ |

最後のコミットのあとに、全体のまとめとして「Laravel PHP と Laravel Rust の設計思想の違い」を docs/rust-notes/99-summary.md に書く。これは Zenn 記事や LT の下書きにも使う。

### 作業の順番と完了条件

| ステップ | 作業 | 完了条件 |
| --- | --- | --- |
| 1. 環境 | docker-compose、php/ と rust/ の雛形、マイグレーション | `docker compose up -d` のあと、両方のマイグレーションとシーダーが通る |
| 2. PHP 版 | 共通仕様の API すべて、キュー、テスト3本 | `php artisan test` が全部通る、`vendor/bin/pint --test` が通る |
| 3. 契約テスト | scripts/contract\_test.sh | PHP 版に対して全ケースが期待どおり |
| 4. Rust 版 | 共通仕様の API すべて、キュー、テスト3本 | `cargo test` が通る、contract\_test.sh で PHP と同じ結果になる |
| 5. k6 | 3つのシナリオ | ローカルで両方に対して実行でき、results/ に JSON が出る |
| 6. デプロイ | Laravel Cloud の3環境（アカウント・支出上限・アプリと DB の作成は人が行う） | 3環境とも /api/health が 200、contract\_test.sh が通る |
| 7. 計測 | シナリオ 1〜5 | 記録用の表が埋まり、check\_capacity.sql の結果が 0 行 |

### 契約テストで確かめるケース

contract\_test.sh は BASE\_URL を引数で受け取り、curl と jq でステータスコードと JSON のキーを確かめる。id、code、日時の値は比べない。

| ケース | 期待値 |
| --- | --- |
| 一覧（1ページ目） | 200、data が 20 件、meta.total = 52 |
| 詳細（存在する id） | 200、remaining が数値 |
| 詳細（存在しない id） | 404 |
| 申し込み | 201、data.code と data.qr\_url がある |
| 同じ email で再申し込み | 422、errors.email がある |
| email が不正 | 422 |
| 満席のイベント | 409 |
| QR | 200、Content-Type が image/png |

契約テストのデータは次のように使う。繰り返し実行できるよう、最初に /api/bench/reset を呼ぶ。

- 申し込みは event 2 に、email を `contract-<UNIX時刻>@example.com` にして送る。重複のケースは同じ email をもう一度送る
- email 不正のケースは `not-an-email` を送る
- 満席は event 52、存在しない id は 9999
- QR は申し込みで返ってきた code を使う
- BASE\_URL と BENCH\_TOKEN は環境変数で渡す

k6 の QR シナリオは、シードの規則から code を組み立てて（event 2〜51、n は 1〜10）ランダムに取得する。読み取りシナリオは一覧の page を 1〜3、詳細の id を 1〜52 からランダムに選ぶ。

### k6 の例（申し込み殺到）

```javascript
import http from 'k6/http';
import { check } from 'k6';

export const options = {
  scenarios: {
    rush: { executor: 'per-vu-iterations', vus: 500, iterations: 1, maxDuration: '2m' },
  },
};

const BASE = __ENV.BASE_URL;

export default function () {
  const res = http.post(
    `${BASE}/api/events/1/tickets`,
    JSON.stringify({ name: `user${__VU}`, email: `user${__VU}@example.com` }),
    { headers: { 'Content-Type': 'application/json', Accept: 'application/json' } },
  );
  check(res, { 'created or sold out': (r) => r.status === 201 || r.status === 409 });
}
```

実行例：`k6 run -e BASE_URL=http://127.0.0.1:8000 --summary-export results/rush-php-fpm.json k6/02_rush.js`

## 出典

- [Introducing Laravel Rust（Laravel 公式ブログ）](https://laravel.com/blog/introducing-laravel-for-rust)
- [Laravel Rust: A New Rust Web Framework From Laravel（Laravel News）](https://laravel-news.com/laravel-rust)
- [Laravel Rust Docs: Models](https://laravel.com/rust/docs/models)
- [Laravel Rust Docs: Database](https://laravel.com/rust/docs/database)
- [Laravel Rust Docs: Routing](https://laravel.com/rust/docs/routing)
- [Laravel Rust Docs: Responses](https://laravel.com/rust/docs/responses)
- [Laravel Rust Docs: Validation](https://laravel.com/rust/docs/validation)
- [Laravel Rust Docs: Queues](https://laravel.com/rust/docs/queues)
- [PHP 8.6.0 Release Announcement（php.net）](https://www.php.net/releases/8_6_0)
- [Laravel 13 Release Notes](https://laravel.com/docs/13.x/releases)
- [Laravel Cloud Docs: Runtimes](https://laravel.com/cloud/docs/runtimes)
- [Laravel Cloud Docs: Laravel MySQL](https://laravel.com/cloud/docs/resources/databases/laravel-mysql)
