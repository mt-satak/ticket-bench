# 08. async / await と Tokio

## 1. このコミットでやったこと

チケットの QR 画像を返す `GET /api/tickets/{code}/qr.png` を作りました。300×300 の PNG で、QR の位置と大きさは PHP 版と同じです。このコミットでは、QR を async のハンドラーの中でそのまま作ります。それが何を意味するかが今回のテーマで、次のコミットで `spawn_blocking` に逃がす版を足します。

## 2. 出てきた Rust の概念

`rust/src/http/handlers/ticket_qr.rs` です。

```rust
pub async fn show(ticket: Ticket) -> laravel::Result<Response> {
    let png = qr_png(&ticket.code.to_string())?;

    Ok(png.with_header("content-type", "image/png"))
}

fn qr_png(data: &str) -> laravel::Result<Vec<u8>> {
    let code = QrCode::with_error_correction_level(data, EcLevel::M)?;
    // ...QR を描き、300×300 の画像の中央に置いて PNG にする
    Ok(png)
}
```

### async / await

これまでのハンドラーは、すべて `async fn` でした（→ 04 で予告）。

- `async fn` は、呼んだ瞬間には実行されません。「あとで実行できる処理」（Future）を返すだけです。
- `.await` を付けると、その処理を実行し、終わるまで待ちます。待っている間（たとえば MySQL の応答待ち）は、スレッドをほかの処理に譲ります。

```rust
let events = Event::query().order_by(Event::starts_at).paginate(20).await?;
```

この `.await` の間、DB の応答を待つだけでスレッドを占有しません。同じスレッドで、ほかのリクエストの処理が進みます。

### Tokio

Future を実際に動かす仕組みを「ランタイム」と呼び、Laravel Rust は Tokio を使っています（基盤の Axum も Tokio の上で動く）。Tokio は、CPU のコア数ほどのワーカースレッドを用意し、たくさんのリクエストの Future をそのスレッドに割り振って、`.await` で譲られるたびに切り替えながら進めます。少ないスレッドで大量の同時接続をさばけるのはこのためです。

### `.await` のない重い処理は、スレッドを譲らない

`qr_png` は普通の関数（`async` ではない）で、QR の符号化・描画・PNG の圧縮を CPU で一気に行います。途中に `.await` がないので、終わるまでワーカースレッドを譲りません。

その間、同じスレッドに割り振られたほかのリクエストは待たされます。QR のリクエストが殺到して、すべてのワーカースレッドが QR を作っている状態になると、`/api/health` のような軽いリクエストまで返事が遅れます。プランの計測シナリオ 3 で、`spawn_blocking` の有無で差が出るか見るのはこのためです。

## 3. PHP / Laravel ならどう書くか

`php/app/Http/Controllers/Api/TicketQrController.php` が対応します。

```php
public function show(Ticket $ticket): Response
{
    $qrCode = new QrCode(
        data: $ticket->code,
        errorCorrectionLevel: ErrorCorrectionLevel::Medium,
        size: 280,
        margin: 10,
    );

    $png = (new PngWriter)->write($qrCode)->getString();

    return response($png, 200, ['Content-Type' => 'image/png']);
}
```

コードの形はほとんど同じですが、動かし方が違います。

| | PHP-FPM | Octane（FrankenPHP） | Laravel Rust（Tokio） |
| --- | --- | --- | --- |
| 1 つのワーカーが同時に扱うリクエスト | 1 つ | 1 つ | たくさん（`.await` のたびに切り替える） |
| 同時に処理できる数 | プロセス数（`pm.max_children`） | ワーカー数 | ワーカースレッド数 × 切り替え |
| DB の応答待ちの間 | そのプロセスは待つだけ | そのワーカーは待つだけ | スレッドを譲り、ほかのリクエストを進める |
| QR を作っている間 | そのプロセスが埋まる。ほかのプロセスは影響なし | 同左 | そのスレッドに割り振られたリクエストが**全部**待たされる |

PHP では、1 リクエストが 1 プロセス（またはワーカー）を占有するのが前提なので、「重い処理がほかのリクエストを止める」という心配は、プロセスが足りなくなるまでありません。Rust の async は、少ないスレッドを多くのリクエストで分け合う代わりに、1 つの重い処理が同じスレッドのほかのリクエストを巻き込みます。

## 4. Rust ならではの点

- **切り替えは協調的です。** Tokio はタスクを途中で強制的に止めません。タスクが `.await` で自分から譲ったときだけ切り替わります。だから DB や HTTP の待ちには強く、CPU を使い続ける処理には弱い、という性質になります。
- **Future は、await するまで何もしません。** PHP の関数呼び出しは書いた瞬間に実行されますが、Rust の `async fn` は Future を作るだけです。下の「つまずきやすい点」のような事故につながります。
- **async の仕組みはコンパイル時に作られます。** `async fn` は、コンパイラーが「どこまで進んだか」を覚える状態機械に変換します。スレッドを大量に作らずに大量の接続をさばけるので、メモリ使用量も少なく済みます（記事の計測項目「負荷時のメモリ」）。

## 5. つまずきやすい点

このコミットのコードは、1回でコンパイルが通りました。

async で特に危ないのは、`.await` の付け忘れです。解説のために、申し込みでジョブを積む行から `.await?` を外すと、エラーではなく警告になります。

```text
warning: unused `PendingDispatch` that must be used
  --> src/actions/reserve_ticket.rs:40:9
   |
40 |         SendTicketMail { ticket: ticket.clone() }.dispatch();
   |         ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
   |
   = note: a job is dispatched only when the dispatch is awaited
help: use `let _ = ...` to ignore the resulting value
```

- コンパイルは通ってしまいます。そして**ジョブは積まれません**。`dispatch()` は「積む準備」を作るだけで、`.await` してはじめて積まれるからです（`note:` の説明）。
- `help:` の `let _ = ...` は「この値は使わない」と明示して警告を消す方法ですが、今回それをするとジョブが積まれないまま静かになってしまいます。ここでの正しい直し方は `.await?` を付けることです。
- PHP の `SendTicketMail::dispatch($ticket)` は、戻り値（PendingDispatch）が破棄される文の終わりで、自動的に積まれます。同じ感覚で書くと、Rust では何も起きません。**警告をゼロに保つ**（`cargo clippy` を通す）のが、この種の事故を防ぐいちばん確かな方法です。

## 6. もっと知りたいとき

- The Rust Programming Language（英語版）第 17 章「Fundamentals of Asynchronous Programming」 https://doc.rust-lang.org/book/ch17-00-async-await.html
- Tokio のチュートリアル（英語） https://tokio.rs/tokio/tutorial
- Laravel Rust「Concurrency and Tasks」 https://laravel.com/rust/docs/tasks
- Laravel Rust「Responses」 https://laravel.com/rust/docs/responses
