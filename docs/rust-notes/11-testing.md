# 11. Rust のテストと PHPUnit の違い

## 1. このコミットでやったこと

PHP 版と同じ3本のテスト（定員・重複・ジョブ）を、同じ名前で `rust/tests/reserve_ticket.rs` に書きました。3本とも通り、コードをわざと壊すと対応するテストが落ちることも確かめました。これで、プランのステップ4の完了条件（`cargo test` が通る、契約テストで PHP と同じ結果になる）をすべて満たしました。

## 2. 出てきた Rust の概念

```rust
use app::jobs::SendTicketMail;
use app::models::Event;
use laravel::queue;
use laravel::testing::prelude::*;

#[laravel::test]
async fn test_dispatches_mail_job_on_success(app: Application) -> laravel::Result<()> {
    let queue = queue::fake();
    let event = Event::factory().create().await?;

    let response = app
        .post(format!("/api/events/{}/tickets", event.id))
        .json(json!({ "name": "Satak", "email": "satak@example.com" }))
        .await;
    response.assert_created();
    let ticket_id = response.json()["data"]["id"].as_u64();

    queue.assert_pushed_times::<SendTicketMail>(1);
    queue.assert_pushed_where::<SendTicketMail>(|job| Some(job.ticket.id) == ticket_id);

    Ok(())
}
```

### テストは言語と Cargo に組み込まれている

Rust では、テストの仕組みが言語と Cargo に最初から入っています。PHPUnit のような別のツールは要りません。

- `#[test]` を付けた関数がテストになります。`cargo test` が、それを探して全部実行します。
- `tests/` ディレクトリのファイルは「結合テスト」です。1ファイルが1つの独立したクレート（→ 01）としてコンパイルされ、アプリはライブラリ `app` として外から使います（`use app::models::Event;`）。`[lib] name = "app"` を変えてはいけない理由がこれです。
- アプリのコードと同じファイルの末尾に `#[cfg(test)] mod tests { ... }` を書けば「単体テスト」になります。`#[cfg(test)]` は「テストのときだけコンパイルする」という指定で、本番のバイナリには入りません。

### `#[laravel::test]`

`#[laravel::test]` は、Laravel Rust の属性マクロ（→ 02）です。素の `#[test]` に、次のことを足してくれます。

- `async fn` のテストを動かす（→ 08）。
- 引数 `app: Application` に、テスト用に起動したアプリを渡す。サーバーは起動せず、`app.post(...)` は HTTP スタックに直接リクエストを流します。
- `src/testing.rs` の設定（`.env.testing` の読み込み、`QUEUE_CONNECTION=sync` などの上書き、`refresh_database()`）を当てる。

戻り値を `laravel::Result<()>` にすると、テストの中で `?`（→ 03）が使えます。`Err` が返ればテストは失敗します。

### アサーション

- フレームワークのアサーション：`assert_created()`、`assert_status(409)`、`assert_exact_json(...)`、`app.assert_database_count("tickets", 3)` など。
- 言語のアサーション：`assert_eq!(左, 右)` は Rust 標準の関数マクロ（→ 06）です。違えばパニックし、テストが失敗します。

### フェイクの「持ち手」

`let queue = queue::fake();` が返すのは、フェイクを有効にしておく「持ち手」です。この変数が生きている間だけフェイクが効き、変数が片付けられる（スコープを抜ける）とフェイクも外れます（持ち主と片付け → 05）。同梱スキルに「`let _ = queue::fake();` と書くな」とあるのはこのためです。`let _ =` は値をすぐ捨てるので、その場でフェイクが外れてしまいます。

## 3. PHP / Laravel ならどう書くか

`php/tests/Feature/ReserveTicketTest.php` の同じテストです。

```php
public function test_dispatches_mail_job_on_success(): void
{
    Queue::fake();
    $event = Event::factory()->create();

    $response = $this->postJson("/api/events/{$event->id}/tickets", [
        'name' => 'Satak',
        'email' => 'satak@example.com',
    ])->assertCreated();

    $ticket = Ticket::findOrFail($response->json('data.id'));

    Queue::assertCount(1);
    Queue::assertPushed(SendTicketMail::class, fn (SendTicketMail $job) => $job->ticket->is($ticket));
}
```

| やりたいこと | PHP（PHPUnit） | Rust（Laravel Rust） |
| --- | --- | --- |
| テストの実行 | `php artisan test` | `cargo test` |
| テストの書き方 | `TestCase` を継承したクラスの `test_` メソッド | `#[laravel::test]` を付けた `async fn` |
| 単体テスト | tests/Unit/ のクラス | 同じファイルの末尾の `#[cfg(test)] mod tests` |
| HTTP を通したテスト | `$this->postJson()` | `app.post(...).json(...)` |
| キューのフェイク | `Queue::fake()`（テストの終わりまで有効） | `let queue = queue::fake();`（変数が生きている間だけ有効） |
| DB の初期化 | `RefreshDatabase`：最初に1回マイグレーションし、各テストをトランザクションで包む | `refresh_database()`：テストごとに DB のコピーを使い、各テストをトランザクションで包む |
| 実行順 | 1つずつ順番に（並列は ParaTest などが必要） | 標準で並列 |
| テスト用 DB | phpunit.xml の `DB_DATABASE=ticket_php_test` | .env.testing の `DATABASE_URL=.../ticket_rust_test` |

## 4. Rust ならではの点

- **テストが標準で並列に走ります。** 今回の3本は同時に走り、それぞれが `ticket_rust_test_1`〜`_3` という別々の DB のコピーを使いました。テストどうしが同じ行を取り合わないので、並列でも結果が安定します。PHPUnit は標準では1本ずつ順番です。
- **テストのコードも、型検査を通ります。** `queue.assert_pushed_where::<SendTicketMail>(|job| ...)` の `job` は `SendTicketMail` 型なので、`job.ticket.id` と書き間違えればコンパイルエラーです。PHP のクロージャ `fn (SendTicketMail $job) => ...` は、型宣言を間違えても実行するまで分かりません。
- **テスト専用のコードを本番から確実に外せます。** `#[cfg(test)]` の中身は、本番のバイナリには1バイトも入りません。
- **ビルドの時間がテストの時間に乗ります。** テストを流す前にコンパイルが必要なので、コードを変えた直後の `cargo test` は数秒〜十数秒待ちます（ビルド済みなら、今回の5本は全体で2秒）。PHPUnit はすぐ走り出します。

## 5. つまずきやすい点

このコミットのテストは、1回で通りました。代わりに、わざとコードを壊したときのテストの失敗の出方を載せます（ジョブを積む行を消した場合）。

```text
test test_dispatches_mail_job_on_success ... FAILED

thread 'test_dispatches_mail_job_on_success' panicked at tests/reserve_ticket.rs:66:11:
assertion `left == right` failed: expected job `app::jobs::send_ticket_mail::SendTicketMail` to be pushed 1 time(s), but recorded 0
```

- Rust のテストの失敗は「パニック」として報告されます。`panicked at` のあとがテストのファイルと行番号です。
- `assertion left == right failed` は、`assert_eq!` 系の比較が合わなかったことを表します。フレームワークのアサーションは、何がどう違ったか（1回のはずが0回）までメッセージに入れてくれます。

もう1つ、テストを書くときに気になった点があります。キューのフェイクは「トランザクションがコミットされてから記録する」とドキュメントにあります。一方、テストは全体がコミットされないトランザクションの中で動きます。それでもジョブは記録されたので、Laravel Rust はテスト用のトランザクションを数えていないようです（PHP 版と同じ挙動）。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「自動テストを書く」 https://doc.rust-jp.rs/book-ja/ch11-00-testing.html
- 同「テストの体系化」（単体テストと結合テスト） https://doc.rust-jp.rs/book-ja/ch11-03-test-organization.html
- Laravel Rust「Testing」 https://laravel.com/rust/docs/testing
- Laravel Rust「Queues」の Testing https://laravel.com/rust/docs/queues
