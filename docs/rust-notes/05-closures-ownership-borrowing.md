# 05. クロージャと所有権・借用

## 1. このコミットでやったこと

申し込み API（`POST /api/events/{id}/tickets`）の本体、定員制御を作りました。イベント行への条件付き UPDATE で席を確保し、同じトランザクションでチケットを INSERT します。成功は 201、満席は 409 です。同じ email の重複を 422 にする処理は、次のコミットで足します。

## 2. 出てきた Rust の概念

コードは `rust/src/actions/reserve_ticket.rs` です。

```rust
pub async fn reserve_ticket(event: &Event, name: &str, email: &str) -> laravel::Result<Ticket> {
    let event_id = event.id;

    db::transaction(async |tx| {
        let updated = db::query!(
            tx,
            "UPDATE events SET reserved_count = reserved_count + 1, updated_at = now()
              WHERE id = {event_id} AND reserved_count < capacity"
        )
        .update()
        .await?;

        if updated == 0 {
            return Err(SoldOut.into());
        }

        create!(Ticket {
            event_id,
            name,
            email,
            code: str::uuid(),
        })
        .await
    })
    .await
}
```

### 所有権と借用

Rust では、値には必ず1人の「持ち主」（所有者）がいます。持ち主がいなくなると、値はその場で片付けられます（メモリが解放される）。ガベージコレクションはありません。

値を渡す方法は2通りです。

- **移動（move）**：持ち主ごと渡します。渡したあと、元の変数はもう使えません（→ 04 のコンパイルエラー）。
- **借用（borrow）**：`&` を付けて「見せるだけ」貸します。持ち主は変わらず、貸したあとも元の変数を使えます。

`reserve_ticket` の引数は、すべて借用です。

| 引数 | 型 | 意味 |
| --- | --- | --- |
| `event` | `&Event` | イベントを借りる。読むだけなので、持ち主はハンドラーのまま |
| `name` | `&str` | 文字列を借りる。`&str` は「どこかにある文字列を指す参照」 |
| `email` | `&str` | 同上 |

ハンドラーでは、`&` を付けて貸しています。

```rust
let ticket = actions::reserve_ticket(&event, &form.name, &form.email).await?;
```

`String` は「自分で文字列を持っている型」、`&str` は「文字列を借りて見ている型」です（→ 02 で予告した違い）。この関数は名前と email を読んで INSERT するだけなので、借りれば足ります。

ちなみに、`name: String` で受け取り、ハンドラーから `form.name` を移動して渡す書き方もコンパイルは通ります。そのあと `form.name` を使わないからです。ただ、読むだけの引数は借用にするのが Rust の慣習です。

### クロージャ

`async |tx| { ... }` がクロージャ（その場で作る無名関数）です。PHP の `function () use ($event, $data) { ... }` や `fn () => ...` に当たります。`|tx|` の部分が引数で、`db::transaction` がトランザクションを渡してくれます。

クロージャは、外側の変数（`event_id`、`name`、`email`）を**取り込んで**使えます。PHP の `use (...)` と違い、Rust では取り込む変数を書きません。中で使った変数を、コンパイラーが自動で判断して取り込みます。

取り込み方には、借用と移動があります。どちらが許されるかは、そのクロージャが何回呼ばれるかで決まります。

```rust
// laravel-rust-database の定義（抜粋）
pub async fn transaction<T, F>(&self, callback: F) -> Result<T>
where
    F: AsyncFnOnce(&mut Transaction<'_, DB>) -> Result<T>,

pub async fn transaction_with_attempts<T, F>(&self, attempts: u32, callback: F) -> Result<T>
where
    F: AsyncFnOnce(&mut Transaction<'_, DB>) -> Result<T> + Clone,
```

- `db::transaction` は `AsyncFnOnce`、つまり「最大1回だけ呼ぶ非同期クロージャ」を受け取ります。1回しか呼ばないので、取り込んだ値を中で移動してもかまいません。
- デッドロックのときに最初からやり直す `transaction_with_attempts` は、`+ Clone` も要求します。やり直すたびにクロージャを複製して呼ぶので、中身を移動してしまうと2回目に使えなくなるからです。

`Fn` / `FnMut` / `FnOnce`（と、その非同期版）は、「何回呼べるか」「取り込んだ値をどう扱うか」の約束（トレイト → 04）です。

## 3. PHP / Laravel ならどう書くか

`php/app/Actions/ReserveTicket.php` が対応します（ジョブを積む部分は省略）。

```php
public function __invoke(Event $event, array $data): Ticket
{
    return DB::transaction(function () use ($event, $data) {
        $updated = DB::update(
            'update events set reserved_count = reserved_count + 1, updated_at = now()
             where id = ? and reserved_count < capacity',
            [$event->id],
        );

        if ($updated === 0) {
            throw new SoldOutException;
        }

        return $event->tickets()->create([
            ...$data,
            'code' => (string) Str::uuid(),
        ]);
    });
}
```

| | PHP | Rust |
| --- | --- | --- |
| クロージャへの持ち込み | `use ($event, $data)` と明示。値はコピー（オブジェクトは参照の共有） | 書かない。使った変数をコンパイラーが借用か移動で取り込む |
| 引数の渡し方 | 値渡し（配列はコピーオンライト、オブジェクトはハンドルの共有） | 移動か借用（`&`）を型で選ぶ |
| メモリの片付け | 参照カウントと GC。リクエストが終わればまとめて捨てる | 持ち主がいなくなった時点で片付ける |
| 満席 | `throw new SoldOutException` | `return Err(SoldOut.into())`（`Result` → 03） |

`SoldOut` は、`#[derive(thiserror::Error, Status)]` と `#[status(409)]` で作ったエラー型です。ハンドラーまで `?` で伝わると、`{"message": "Sold out"}` の 409 になります。4xx は「想定内の結果」としてログに書かれないので、PHP 版の `ShouldntReport` に当たる指定は要りません。

## 4. Rust ならではの点

- **メモリ安全を、実行時ではなくコンパイル時に保証します。** 「移動したあとの値を使う」「借りている最中に持ち主が値を捨てる」といった誤りは、すべてコンパイルエラーになります。GC がないのに、解放済みメモリへのアクセスが起きません。
- **GC の停止がありません。** PHP-FPM はリクエストごとにメモリを丸ごと捨てるので GC の影響は小さいのですが、Octane のように常駐すると、GC や、リクエストをまたいで残る状態に気を配る必要があります。Rust は持ち主がいなくなった時点で片付くので、常駐プロセスでもメモリの使い方が予測しやすくなります。負荷時のメモリ使用量は、記事の計測項目の1つです。
- **クロージャの使われ方が型に出ます。** `AsyncFnOnce` か `+ Clone` かで、ライブラリが「何回呼ぶつもりか」が分かります。PHP では、クロージャが何回呼ばれるかはドキュメントを読むしかありません。

## 5. つまずきやすい点

このコミットのコードは、1回でコンパイルが通りました。最初から引数を借用（`&Event`、`&str`）にしたので、所有権のエラーが起きなかったためです。04 で出た `borrow of partially moved value` が、所有権のエラーの典型例です。

注意したいのは、`db::transaction` を `transaction_with_attempts`（デッドロック時に再実行）に替えたときです。クロージャが `Clone` でなければならないので、取り込んだ値を中で移動するコードはコンパイルできなくなります。このプロジェクトは、プランどおり再実行なしの `db::transaction` を使います。条件付き UPDATE は1文で、同じ行のロックを取り合うだけなので、デッドロックは起きにくい構造です。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「所有権を理解する」 https://doc.rust-jp.rs/book-ja/ch04-00-understanding-ownership.html
- 同「参照と借用」 https://doc.rust-jp.rs/book-ja/ch04-02-references-and-borrowing.html
- 同「クロージャ：環境をキャプチャできる匿名関数」 https://doc.rust-jp.rs/book-ja/ch13-01-closures.html
- Laravel Rust「Database」の Transactions https://laravel.com/rust/docs/database
- Laravel Rust「Error Handling」の Errors with their own status https://laravel.com/rust/docs/errors
