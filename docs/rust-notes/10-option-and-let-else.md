# 10. Option と let-else

## 1. このコミットでやったこと

計測用エンドポイント（`POST /api/bench/reset`、`POST /api/bench/enqueue`、`GET /api/bench/queue`）と、それを守るミドルウェアを作りました。これで契約テストが Rust 版でも 10 件すべて通るようになりました。

## 2. 出てきた Rust の概念

`rust/src/http/middleware/bench_token.rs` のミドルウェアです。

```rust
#[middleware]
pub async fn ensure_bench_token(bench: Section<Bench>, request: Request, next: Next) -> laravel::Result<Response> {
    let Some(token) = bench.token.as_deref() else {
        laravel::abort!(404);
    };

    let given = request.header("x-bench-token").unwrap_or_default();

    if !bool::from(given.as_bytes().ct_eq(token.as_bytes())) {
        laravel::abort!(403);
    }

    Ok(next.run(request).await)
}
```

### Option

Rust には null がありません。「値があるかもしれないし、ないかもしれない」は `Option<T>` という型で表します。

- `Some(値)`：値がある
- `None`：値がない

このプロジェクトでは2か所に出てきます。

```rust
// rust/src/config/bench.rs
#[env("BENCH_TOKEN")]
pub token: Option<String>,   // 環境変数が未設定（または空）なら None
```

```rust
request.header("x-bench-token")   // Option<&str>。ヘッダーがなければ None
```

`Option<String>` は `String` そのものではないので、そのまま文字列として使おうとするとコンパイルエラーになります。中身を取り出すには、`None` のときにどうするかを必ず書く必要があります。

- `unwrap_or_default()`：`None` なら、その型の既定値（文字列なら `""`）を使う。
- `as_deref()`：`Option<String>` を `Option<&str>` に変える（中身を借用で見る → 05）。

### let-else

```rust
let Some(token) = bench.token.as_deref() else {
    laravel::abort!(404);
};
```

`let パターン = 値 else { ... };` は、値がパターンに合えば変数を作り、合わなければ `else` のブロックを実行する構文です。

- `Some(token)` に合えば（トークンが設定されていれば）、中身が `token` という名前で使えるようになります。
- 合わなければ（`None` なら）、`else` のブロックで 404 を返して終わります。

`else` のブロックは、必ず関数から抜ける（`return`、`abort!`、`?` でのエラーなど）必要があります。抜けずに次の行へ進むと、`token` が存在しないことになってしまうからです。早めに条件をはじいて、本筋を浅く保つ書き方（ガード節）に向いています。`match`（→ 06）でも書けますが、「合わなければ抜ける」だけなら let-else のほうが短く書けます。

### イテレーター（少しだけ）

`rust/src/http/handlers/bench_jobs.rs` で、ジョブを count 件作る部分です。

```rust
let jobs = (0..input.count as usize).map(|i| SendTicketMail {
    ticket: tickets[i % tickets.len()].clone(),
});
queue::bulk(jobs).await?;
```

`0..n` は 0 から n-1 までの範囲で、`.map(|i| ...)` はそれぞれをジョブに変換します（クロージャ → 05）。PHP の `array_map` に似ていますが、Rust のイテレーターは**遅延評価**です。この時点ではまだ1件も作られず、`queue::bulk` が順に取り出すときに1件ずつ作られます。PHP のジェネレーター（`yield`）に近い動きです。

## 3. PHP / Laravel ならどう書くか

`php/app/Http/Middleware/EnsureBenchToken.php` が対応します。

```php
public function handle(Request $request, Closure $next): Response
{
    $token = (string) config('bench.token');

    if ($token === '') {
        return response()->json(['message' => 'Not Found'], 404);
    }

    if (! hash_equals($token, (string) $request->header('X-Bench-Token'))) {
        return response()->json(['message' => 'Forbidden'], 403);
    }

    return $next($request);
}
```

| | PHP | Rust |
| --- | --- | --- |
| 値がないこと | `null`。型は `?string` | `None`。型は `Option<String>` |
| ないときの扱い | `(string)` で `''` に変換して比べる。変換を忘れても動いてしまう | `unwrap_or_default()` や let-else で必ず書く。書かないとコンパイルエラー |
| 早めにはじく | `if (...) { return ...; }` | `let Some(x) = ... else { return ... };` |
| 一定時間の比較 | `hash_equals` | `subtle` クレートの `ct_eq` |
| 設定の読み方 | `config('bench.token')` | ミドルウェアの引数 `Section<Bench>`（→ 09） |

## 4. Rust ならではの点

- **null による事故が、型で防がれます。** PHP では `?string` を `string` として扱うと、実行時に `TypeError` になったり、`null` が `''` として素通りしたりします。Rust の `Option<String>` は `String` とは別の型なので、`None` の扱いを書かない限りコンパイルが通りません。「ヌルポインタ例外」に当たるものが起きない仕組みです。
- **値がないことと、値が空文字であることを区別できます。** `Option<String>` は「ない（`None`）」と「空文字（`Some("")`）」が別の値です。ここでは Laravel Rust が空の環境変数を `None` として読むので、PHP 版の「空なら 404」と同じ動きになっています。
- **イテレーターは遅延評価なので、大きな配列を作らずに済みます。** 10,000 件のジョブを先にまとめて作らなくても、`queue::bulk` が必要な分ずつ受け取れます。

## 5. つまずきやすい点

このコミットで、本物のコンパイルエラーが1つ出ました。最初はミドルウェアのファイルを、関数と同じ名前の `ensure_bench_token.rs` にしていました。

```text
error[E0255]: the name `ensure_bench_token` is defined multiple times
 --> src/http/middleware/mod.rs:7:9
  |
1 | mod ensure_bench_token;
  | ----------------------- previous definition of the module `ensure_bench_token` here
...
7 | pub use ensure_bench_token::ensure_bench_token;
  |         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ `ensure_bench_token` reimported here
  |
  = note: `ensure_bench_token` must be defined only once in the type namespace of this module
```

- Rust の名前には「型の名前空間」と「値の名前空間」があります。モジュールは型の名前空間に入ります。普通の関数は値の名前空間なので、同じ名前のモジュールと共存できます。
- ところが `#[middleware]` は、関数の代わりに**同じ名前の struct** を生成します（マクロのソースに `struct #name;` とあります）。struct は型の名前空間にも入るので、モジュール `ensure_bench_token` とぶつかりました。
- ファイル名を `bench_token.rs` に変えて解決しました。属性マクロ（→ 02）が裏でどんなコードを作るかを知らないと、エラーの理由が分かりにくい例です。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「Option enum と Null 値に勝る利点」 https://doc.rust-jp.rs/book-ja/ch06-01-defining-an-enum.html
- 同「イテレーターで一連の要素を処理する」 https://doc.rust-jp.rs/book-ja/ch13-02-iterators.html
- Rust リファレンス「let-else」（英語） https://doc.rust-lang.org/reference/statements.html#let-else-statements
- Laravel Rust「Middleware」 https://laravel.com/rust/docs/middleware
- Laravel Rust「Queues」（Dispatching jobs in bulk） https://laravel.com/rust/docs/queues
