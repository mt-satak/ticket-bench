# 06. エクストラクタと関数マクロ

## 1. このコミットでやったこと

申し込み API で、同じイベントに同じ email で申し込んだときに 422 を返すようにしました。DB の unique 制約の違反を見分けて、PHP 版とまったく同じ JSON（`message` と `errors.email`）にしています。これで申し込み API は PHP 版と同じ動きになりました。

## 2. 出てきた Rust の概念

`rust/src/http/handlers/tickets.rs` のハンドラーです。

```rust
#[laravel::input]
#[validate(anyone)]
pub struct StoreTicket {
    #[validate(required, max_length(255))]
    name: String,
    #[validate(required, email, max_length(255))]
    email: String,
}

pub async fn store(event: Event, Valid(form): Valid<StoreTicket>) -> laravel::Result<Created<TicketCreated>> {
    let ticket = match actions::reserve_ticket(&event, &form.name, &form.email).await {
        Err(error) if db::is_unique_violation(&error) => {
            invalid!(email => "The email has already been taken.");
        }
        result => result?,
    };

    Ok(Created(TicketCreated { data: ticket.into() }))
}
```

### エクストラクタ

ハンドラーの引数に型を書くと、Laravel Rust がリクエストからその型の値を取り出して（extract して）渡してくれます。この仕組みをエクストラクタと呼びます。

- `event: Event`：URL の `{event}` から、イベントを DB で引いて渡します（ルートモデルバインディング → 04）。見つからなければ、ハンドラーは呼ばれず 404 になります。
- `Valid(form): Valid<StoreTicket>`：リクエストの本文（JSON）を `StoreTicket` に読み込み、`#[validate(...)]` のルールで検証してから渡します。ルールに合わなければ、ハンドラーは呼ばれず 422 になります。

`Valid(form)` は、引数の位置で中身を取り出す書き方（パターン）です。`Valid` は値を1つ包むだけの struct なので、`Valid(form)` と書くと中身の `StoreTicket` が `form` という名前で使えます。

`Valid<T>` は本文を読み切るので、引数の最後に置くきまりです。

### 関数マクロ

名前の最後に `!` が付くものは、関数ではなくマクロです。コンパイルの前に、書いた中身から普通の Rust のコードを生成します（属性マクロ → 02 と同じく、展開はビルド時）。このプロジェクトでは、ここまでに次のものを使いました。

| マクロ | 働き |
| --- | --- |
| `format!("...{n}")` | 文字列を組み立てる（Rust 標準） |
| `vec![...]` | `Vec` を作る（Rust 標準） |
| `db::query!(tx, "... WHERE id = {event_id} ...")` | SQL の `{event_id}` を `?` のプレースホルダーに置き換え、変数をバインドする |
| `create!(Ticket { ... })` | モデルの INSERT を組み立てる。必須の列が抜けているとコンパイルエラー |
| `row!(Event { ... })` | まとめて INSERT する1行分を組み立てる（→ 03） |
| `invalid!(email => "...")` | その項目の入力エラーを作って、関数から**すぐ戻る** |

関数ではできないことができるのが、マクロを使う理由です。

- `db::query!` は、SQL の文字列の中の `{event_id}` という書き方を読み取り、変数をバインドするコードに変えます。普通の関数は文字列の中身を見て、同名の変数を取り出すことはできません。存在しない変数名を書けば、コンパイルエラーになります（SQL 自体の正しさは実行時に DB が判断します）。
- `create!` は、struct のように書いた `Ticket { ... }` を見て、どの列に値を入れるかをコンパイル時に確かめます。
- `invalid!` は、展開されると `return Err(...)` になります。関数呼び出しでは呼び出し元の関数から `return` できないので、マクロにしています。

### match とガード

```rust
let ticket = match actions::reserve_ticket(...).await {
    Err(error) if db::is_unique_violation(&error) => {
        invalid!(email => "The email has already been taken.");
    }
    result => result?,
};
```

`match` は、値の形で分岐する構文です。上の腕から順に試します。

1. `Err(error) if db::is_unique_violation(&error)`：エラーで、しかも unique 違反なら、`invalid!` で 422 を返して終わります。`if ...` の部分を**ガード**と呼びます。
2. `result => result?`：それ以外はすべてここに来ます。`Ok(ticket)` ならチケットを取り出し、それ以外のエラー（満席の 409 など）なら `?` で呼び出し元に伝えます（→ 03）。

## 3. PHP / Laravel ならどう書くか

`php/app/Http/Controllers/Api/TicketController.php` と `php/app/Http/Requests/StoreTicketRequest.php` が対応します。

```php
public function rules(): array
{
    return [
        'name' => ['required', 'string', 'max:255'],
        'email' => ['required', 'string', 'email', 'max:255'],
    ];
}

public function store(StoreTicketRequest $request, Event $event, ReserveTicket $reserve): JsonResponse
{
    try {
        $ticket = $reserve($event, $request->validated());
    } catch (UniqueConstraintViolationException) {
        throw ValidationException::withMessages([
            'email' => ['The email has already been taken.'],
        ]);
    }

    return response()->json([...], 201);
}
```

| | PHP | Rust |
| --- | --- | --- |
| 入力の検証 | FormRequest の `rules()`。ルールは文字列の配列 | `#[laravel::input]` の struct。ルールは `#[validate(...)]`、型（`String`）は struct のフィールドで決まるので `string` ルールは要らない |
| 検証済みの値 | `$request->validated()` は配列 | `form.name` のように型付きのフィールド |
| 引数への注入 | サービスコンテナーがタイプヒントを見て、実行時に解決する（`ReserveTicket` も注入） | エクストラクタ。どう取り出すかはコンパイル時に決まる。アクションはただの関数なので注入しない |
| 特定のエラーだけ扱う | `catch (UniqueConstraintViolationException)` で例外のクラスを選ぶ | `match` とガードで、エラーの値を関数（`is_unique_violation`）で調べる |
| 422 を返す | `throw ValidationException::withMessages(...)` | `invalid!(email => "...")` |

## 4. Rust ならではの点

- **入力が型になります。** PHP の `$request->validated()['email']` は、キーを間違えても実行するまで分かりません。Rust の `form.email` は、フィールド名を間違えればコンパイルが通りません。検証に通った値だけが `StoreTicket` の形でハンドラーに届きます。
- **エラーが値なので、条件で選べます。** PHP の `catch` は例外のクラスで選びますが、Rust のエラーは普通の値なので、`is_unique_violation` のような関数で中身を調べて分岐できます。DB のドライバーごとに違うエラーコード（MySQL の 1062 など）の違いは、この関数が吸収しています。
- **マクロは「コードを書くコード」です。** PHP では、SQL の文字列とバインドする値を別々に書きます（`DB::update('... where id = ?', [$event->id])`）。`db::query!` は1つの文字列にまとめて書けて、しかも値は必ずバインドされるので、SQL インジェクションが起きる書き方をしにくくなっています。

## 5. つまずきやすい点

このコミットのコードは、1回でコンパイルが通りました。

解説のために、`db::query!` の SQL の中の `{event_id}` をわざと `{event_idx}` に書き換えると、次のエラーになります。

```text
error[E0425]: cannot find value `event_idx` in this scope
  --> src/actions/reserve_ticket.rs:18:23
   |
18 |           let updated = db::query!(
   |  _______________________^
19 | |             tx,
20 | |             "UPDATE events SET reserved_count = reserved_count + 1, updated_at = now()
21 | |               WHERE id = {event_idx} AND reserved_count < capacity"
22 | |         )
```

SQL の文字列の中に書いた名前なのに、「その変数がない」とコンパイラーが指摘しています。マクロが `{event_idx}` を「変数 `event_idx` をバインドするコード」に展開したためです。PHP の `DB::update('... where id = ?', [$eventIdx])` なら、未定義の変数は実行時の警告になるだけです。

注意したいのは `invalid!` の働きです。見た目は関数呼び出しですが、展開されると `return` になるので、その行より後ろは実行されません。PHP の `throw` と同じつもりで読むと分かりやすいです。`match` の腕の型がそろっているのも、そのためです。1つ目の腕は `return` で抜けるので値を返さず、2つ目の腕の `Ticket` が `match` 全体の値になります。

`Valid<T>` を引数の最後以外に置くと、本文を読み切ったあとに別のエクストラクタが動くことになるので、使えません（同梱スキルの注意事項）。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「match 制御フロー構造」 https://doc.rust-jp.rs/book-ja/ch06-02-match.html
- 同「パターン記法」（マッチガード） https://doc.rust-jp.rs/book-ja/ch18-03-pattern-syntax.html
- 同「マクロ」 https://doc.rust-jp.rs/book-ja/ch19-06-macros.html
- Laravel Rust「Validation」（Adding errors after validation） https://laravel.com/rust/docs/validation
- Laravel Rust「Database」（Handling errors） https://laravel.com/rust/docs/database
