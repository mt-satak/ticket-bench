# 09. spawn_blocking と move クロージャ

## 1. このコミットでやったこと

QR の生成を `spawn_blocking` に逃がす版を足し、環境変数 `QR_SPAWN_BLOCKING`（既定値 false）で切り替えられるようにしました。URL は同じなので、PHP 版と API はそろえたまま、Laravel Cloud で環境変数を変えて両方を計測できます。

## 2. 出てきた Rust の概念

`rust/src/http/handlers/ticket_qr.rs` です。

```rust
pub async fn show(ticket: Ticket, bench: Section<Bench>) -> laravel::Result<Response> {
    let data = ticket.code.to_string();

    let png = if bench.qr_spawn_blocking {
        task::spawn_blocking(move || qr_png(&data)).await??
    } else {
        qr_png(&data)?
    };

    Ok(png.with_header("content-type", "image/png"))
}
```

### spawn_blocking

08 で見たとおり、`.await` のない重い処理は、Tokio のワーカースレッドを占有して、同じスレッドのほかのリクエストを待たせます。`spawn_blocking` は、その処理を**別のスレッド**（ブロッキング処理専用のスレッドプール）で実行します。

1. `spawn_blocking(...)` は、クロージャを専用スレッドに渡し、「終わったら結果を受け取れる」ハンドルを返します。
2. `.await` で結果を待ちます。待っている間、元のワーカースレッドは譲られるので、ほかのリクエストが進みます（→ 08）。

Laravel Rust の `laravel::task::spawn_blocking` は、Tokio の同名の関数に、アプリのコンテキストとトレースを引き継ぐ処理を足したものです。

### move クロージャ

`move || qr_png(&data)` の `move` は、クロージャが取り込む変数（ここでは `data`）を、借用ではなく**所有権ごと**持たせる指定です（クロージャと移動 → 05）。

別のスレッドで動くクロージャには、「いつまで実行されるか分からない」という前提があります。`show` 関数が先に終わって `data` が片付けられたあとも、クロージャが動いているかもしれません。そこでコンパイラーは「借用ではなく、持ち物として持っていけ」と要求します。下の「つまずきやすい点」のエラーがそれです。

### `??`

`.await??` は `?` が2つ並んでいます。

- 1つ目の `?`：別スレッドでの実行そのものが失敗した場合（パニックなど）のエラーを伝える。
- 2つ目の `?`：クロージャの戻り値、つまり `qr_png` の `laravel::Result<Vec<u8>>` のエラーを伝える。

`?` の意味は 03 と同じで、外側から1枚ずつ `Result` をはがしています。

### 設定のセクション

切り替えのスイッチは、`rust/src/config/bench.rs` に型付きの設定として置きました。

```rust
#[derive(Debug, Clone, Section)]
pub struct Bench {
    #[env("QR_SPAWN_BLOCKING", default = false)]
    pub qr_spawn_blocking: bool,
}
```

ハンドラーは `bench: Section<Bench>` という引数で受け取ります（エクストラクタ → 06）。環境変数は起動時に1回だけ読まれ、`bool` に変換されます。

## 3. PHP / Laravel ならどう書くか

`spawn_blocking` に当たるものは、PHP にはありません。PHP-FPM も Octane も、1 つのワーカーが 1 つのリクエストを最初から最後まで処理するので、「重い処理をほかのスレッドに逃がして、ワーカーを空ける」必要がそもそもありません（→ 08）。リクエストの外に出したい重い処理は、キューのジョブにします。

設定の部分は、PHP 版の計測用トークン（`config/bench.php`）と同じ考え方です。

```php
// php/config/bench.php
return [
    'token' => env('BENCH_TOKEN'),
];

// 使う側
$token = (string) config('bench.token');
```

| | PHP | Rust |
| --- | --- | --- |
| 設定の定義 | `config/*.php` の配列と `env()` | `#[derive(Section)]` の struct と `#[env(...)]` |
| 読み方 | `config('bench.token')`。キーは文字列 | `Section<Bench>` のフィールド。名前を間違えるとコンパイルエラー |
| 型 | 実行時に自分で変換（`(string)`、`(bool)` など） | 起動時に `bool` などへ変換。変換できなければ起動しない |

## 4. Rust ならではの点

- **スレッドをまたぐときの安全性をコンパイラーが確かめます。** 別スレッドに渡すクロージャは、取り込んだものをすべて自分で持つこと（`'static`）と、スレッド間で受け渡してよい型であること（`Send`）が要求されます。データ競合（2 つのスレッドが同じデータを同時に書き換える）を起こすコードは、コンパイルが通りません。
- **逃がすこと自体にもコストがあります。** スレッドへの受け渡しや待ち合わせには手間がかかるので、軽い処理なら逃がさないほうが速いこともあります。QR 1 枚の生成はミリ秒単位なので、どちらが速いか、殺到したときにほかのリクエストへの影響がどう変わるかは、計測シナリオ 3 で確かめます。
- **設定の誤りは起動時に分かります。** `true`・`1`・`on`・`yes`（大文字小文字は問わない）は true と読まれますが、`QR_SPAWN_BLOCKING=maybe` のように `bool` として読めない値だと、次のメッセージを出してアプリが起動しません。PHP の `env()` は読めない値を文字列のまま返すので、誤りに気づくのは使う場所です。

  ```text
  the environment is invalid:
    - `QR_SPAWN_BLOCKING` is set to `maybe`, which is invalid: provided string was not `true` or `false`
  ```

## 5. つまずきやすい点

このコミットのコードは、1回でコンパイルが通りました。解説のために、`move` を外すと次のエラーになります。

```text
error[E0373]: closure may outlive the current function, but it borrows `data`, which is owned by the current function
  --> src/http/handlers/ticket_qr.rs:20:30
   |
20 |         task::spawn_blocking(|| qr_png(&data)).await??
   |                              ^^         ---- `data` is borrowed here
   |                              |
   |                              may outlive borrowed value `data`
   |
note: function requires argument type to outlive `'static`
help: to force the closure to take ownership of `data` (and any other referenced variables), use the `move` keyword
   |
20 |         task::spawn_blocking(move || qr_png(&data)).await??
   |                              ++++
```

- 「このクロージャは関数より長く生きるかもしれないのに、関数が持っている `data` を借りている」というエラーです。
- `note:` の `'static` は「プログラムの最後まで有効でもかまわない」という条件で、`spawn_blocking` がクロージャに課しているものです。借用はそれを満たせません。
- `help:` のとおり `move` を付けると、`data` の所有権がクロージャに移り、条件を満たします。

05 の `db::transaction` のクロージャは、同じスレッドで `.await` の間だけ動くので借用で足りました。別スレッドに渡す `spawn_blocking` では `move` が必要になる、という違いです。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「スレッドを使用してコードを同時に走らせる」（`move` クロージャ） https://doc.rust-jp.rs/book-ja/ch16-01-threads.html
- 同「Send と Sync トレイトで拡張可能な並行性」 https://doc.rust-jp.rs/book-ja/ch16-04-extensible-concurrency-sync-and-send.html
- Tokio「spawn_blocking」（英語） https://docs.rs/tokio/latest/tokio/task/fn.spawn_blocking.html
- Laravel Rust「Concurrency and Tasks」（Blocking work） https://laravel.com/rust/docs/tasks
- Laravel Rust「Configuration」（Your own configuration sections） https://laravel.com/rust/docs/configuration
