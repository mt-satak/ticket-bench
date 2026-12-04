# 03. mod と use、Result と ? 演算子

## 1. このコミットでやったこと

PHP 版と同じシードデータ（イベント 52 件・チケット 501 件、id 明示）を投入する `seed_bench_data()` を `src/actions/` に作り、シーダーから呼ぶようにしました。投入結果は、PHP 版と全列一致しています（作成日時を除く）。

## 2. 出てきた Rust の概念

### mod と use

Rust では、ファイルを置いただけではコンパイルされません。`mod` で「このモジュールがある」と宣言して、はじめてコードの一部になります。今回は3か所に書きました。

```rust
// src/lib.rs（クレートのルート）
pub mod actions;
```

```rust
// src/actions/mod.rs
mod seed_bench_data;

pub use seed_bench_data::{HOT_EVENT_ID, SOLD_OUT_EVENT_ID, seed_bench_data, seed_code};
```

```rust
// database/seeders/mod.rs
use crate::actions;

#[seeder(default, without_events)]
pub async fn database() -> laravel::Result<()> {
    actions::seed_bench_data().await
}
```

- `pub mod actions;`：`src/actions/mod.rs`（または `src/actions.rs`）を `actions` モジュールとして読み込みます。`pub` なので、テストなどクレートの外からも `app::actions` で使えます。
- `mod seed_bench_data;`：`src/actions/seed_bench_data.rs` を読み込みます。`pub` がないので、`actions` の外からは直接見えません。
- `pub use ...`：中のものを `actions` の直下に出し直します（再エクスポート）。おかげで、呼ぶ側は `actions::seed_bench_data::seed_bench_data()` ではなく `actions::seed_bench_data()` と書けます。
- `use crate::actions;`：`crate` は「このクレートのルート」です。そこからのパスで名前を持ち込みます。
- `use laravel::prelude::*;`：`*` でまとめて持ち込みます。`.days()` や `.plus()` はここから来ています。

モジュールの中では、`pub` を付けないものはすべて非公開です。`seed_bench_data.rs` の中の `struct SeedEvent` や `fn seed_events()` は、このファイルの外からは使えません。

### Result と ? 演算子

Rust には例外がありません。失敗するかもしれない関数は `Result<成功時の型, エラーの型>` を返します。`laravel::Result<T>` は、エラーの型を `laravel::Error` に決めた別名です。

```rust
fn utc(date: civil::Date) -> laravel::Result<Timestamp> {
    Ok(date.at(0, 0, 0, 0).in_tz("UTC")?.timestamp())
}
```

- `Ok(値)` が成功です。失敗は `Err(エラー)` で表します。
- `in_tz("UTC")` も `Result` を返します（不正なタイムゾーン名なら失敗する）。後ろの `?` は「成功なら中身を取り出して続ける。失敗なら、そのエラーを持ってこの関数からすぐ戻る」という意味です。

呼ぶ側も `?` でつなぎます。

```rust
starts_at: utc(civil::date(2027, 3, 1))?,
```

一方、「ここで失敗するのはプログラムのバグ」という場所では `expect` を使います。

```rust
pub fn seed_code(event_id: u64, n: u64) -> Uuid {
    format!("00000000-0000-4000-8000-{:012}", event_id * 100 + n)
        .parse()
        .expect("seed codes are valid UUIDs")
}
```

`.parse()` は `Result` を返しますが、この文字列は必ず正しい UUID の形になります。`expect` は、失敗したらメッセージを出してプログラムを止め（パニック）、成功なら中身を返します。そのため、この関数の戻り値は `Result` ではなく `Uuid` にできます。

## 3. PHP / Laravel ならどう書くか

`php/app/Actions/SeedBenchData.php` が対応します。

```php
namespace App\Actions;

use App\Models\Event;
use Carbon\CarbonImmutable;
use Illuminate\Support\Facades\DB;

final class SeedBenchData
{
    public function __invoke(): void
    {
        // ...
        $base = CarbonImmutable::parse('2027-01-01 00:00:00', 'UTC');
        // ...
        DB::transaction(function () use ($events, $tickets) {
            Event::query()->insert($events);
            Ticket::query()->insert($tickets);
        });
    }
}
```

| | PHP | Rust |
| --- | --- | --- |
| ファイルの読み込み | Composer の PSR-4 オートロード。`App\Actions\SeedBenchData` は `app/Actions/SeedBenchData.php` から自動で読まれる | `mod` で1つずつ宣言する。宣言しないファイルはコンパイルされない |
| 名前の持ち込み | `use App\Models\Event;` | `use crate::models::Event;` |
| 公開範囲 | クラスのメンバーに `public` / `private`。クラス自体は常にどこからでも使える | モジュール単位。`pub` がなければそのモジュールの中だけ |
| 失敗の伝え方 | 例外を投げる。`CarbonImmutable::parse()` が投げた例外は、捕まえなければ呼び出し元へ勝手に伝わる | `Result` を返す。呼び出し元へ伝えるには `?` を書く |
| 「ありえない失敗」 | 特に区別しない | `expect` / `unwrap` でパニック |

Laravel Rust のスキルに従い、PHP 版の「`__invoke` を持つクラス」ではなく、ただの async 関数にしています。Rust では関数をそのままモジュールに置けるので、包むクラスが要りません。

## 4. Rust ならではの点

- **失敗する可能性が、関数の型に書いてあります。** PHP では、ある関数が例外を投げるかどうかはシグネチャから分かりません（`@throws` はただのコメントです）。Rust では、戻り値が `Result` なら失敗しうる、`Timestamp` なら失敗しない、と型で分かります。
- **エラーを無視できません。** `Result` を受け取ったら、`?` で伝えるか、`match` で処理するか、`expect` で「ありえない」と宣言するかを選ぶ必要があります。そのまま使おうとするとコンパイルエラーになります（下記）。PHP の例外のように、気づかないうちに上へ飛んでいくことはありません。
- **`?` は短いけれど明示的です。** 失敗しうる呼び出しには必ず `?` が付くので、コードを読むだけで「どこで途中で戻りうるか」が分かります。
- **モジュールを明示的に宣言するので、コンパイルの範囲が厳密に決まります。** オートローダーのように実行時にファイルを探しに行くことはありません。

## 5. つまずきやすい点

このコミットのコードは、コンパイルエラーなしで通りました。代わりに、次の2点を載せます。

**`?` を付け忘れたとき**（解説用に、わざと外して出したエラー）

```text
error[E0308]: mismatched types
  --> src/actions/seed_bench_data.rs:90:20
   |
90 |         starts_at: utc(civil::date(2027, 3, 1)),
   |                    ^^^^^^^^^^^^^^^^^^^^^^^^^^^^ expected `Timestamp`, found `Result<Timestamp, Error>`
   |
help: use the `?` operator to extract the `Result<laravel::time::Timestamp, laravel::Error>` value, propagating a `Result::Err` value to the caller
   |
90 |         starts_at: utc(civil::date(2027, 3, 1))?,
   |                                                +
```

「`Timestamp` が欲しいのに `Result<Timestamp, Error>` が来た」というエラーです。`help:` に、`?` を付ける直し方と、その意味（エラーなら呼び出し元に伝える）まで書いてあります。`?` を使えるのは、その関数自身が `Result`（または、後で出てくる `Option`）を返す場合だけです。

**rustfmt の折り返し**

最初は `seed_event(id, "Hot Event", "LAND", date, 100, 0)` という6引数の関数を書きました。`cargo fmt --check` で、1引数1行に折り返すように指摘されました。位置だけで並ぶ引数は読みにくいので、`SeedEvent { id: ..., title: ..., ... }` とフィールド名を書く形に直しました。PHP 8 なら名前付き引数で書けるところですが、Rust の関数には名前付き引数がありません。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「肥大化していくプロジェクトをパッケージ、クレート、モジュールを利用して管理する」 https://doc.rust-jp.rs/book-ja/ch07-00-managing-growing-projects-with-packages-crates-and-modules.html
- 同「Result で回復可能なエラー」 https://doc.rust-jp.rs/book-ja/ch09-02-recoverable-errors-with-result.html
- 同「panic!すべきかするまいか」 https://doc.rust-jp.rs/book-ja/ch09-03-to-panic-or-not-to-panic.html
- Laravel Rust「Seeding」 https://laravel.com/rust/docs/seeding
- Laravel Rust「Dates and Time」 https://laravel.com/rust/docs/time
