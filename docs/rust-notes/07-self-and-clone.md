# 07. self の受け取り方と clone

## 1. このコミットでやったこと

申し込みが成功したら、確認メールのジョブ（SendTicketMail）を積むようにしました。ジョブはワーカーで TicketIssued メールを log メーラーに送ります。件名と本文は PHP 版と同じです。

## 2. 出てきた Rust の概念

### self の受け取り方

`rust/src/jobs/send_ticket_mail.rs` のジョブです。

```rust
#[derive(Queueable)]
pub struct SendTicketMail {
    pub ticket: Ticket,
}

#[job]
impl SendTicketMail {
    async fn handle(self) -> laravel::Result<()> {
        mail::to(&self.ticket.email)
            .send(TicketIssued { ticket: self.ticket })
            .await?;

        Ok(())
    }
}
```

メソッドの最初の引数 `self` には、3つの書き方があります。

| 書き方 | 意味 | このプロジェクトでの例 |
| --- | --- | --- |
| `&self` | 自分を読み取り専用で借りる。呼んだあとも値は使える | `Event::remaining(&self)`（→ 02） |
| `&mut self` | 自分を書き換えられる形で借りる | （まだ出てきていない） |
| `self` | 自分の所有権を受け取る。呼んだあと、呼び出し元はその値を使えない | `SendTicketMail::handle(self)` |

`handle(self)` は、ジョブを「使い切る」メソッドです。ジョブは1回実行したら終わりなので、所有権ごと受け取ります。おかげで、中の `self.ticket` を `TicketIssued` へ移動できます（移動 → 05）。`&self` だったら、借りているだけなので中身を移動できません。

`mail::to(&self.ticket.email)` は email を借りて宛先を作り、そのあと `self.ticket` を移動しています。借用は宛先を作った時点で終わるので、同じ式の中で移動しても問題ありません。

### clone

`rust/src/actions/reserve_ticket.rs` で、ジョブを積む部分です。

```rust
let ticket = create!(Ticket { event_id, name, email, code: str::uuid() }).await?;

SendTicketMail { ticket: ticket.clone() }.dispatch().await?;

Ok(ticket)
```

`ticket` は2か所で必要です。ジョブに持たせる分と、関数の戻り値として返す分です。1つの値には持ち主が1人しかいないので（→ 05）、`.clone()` で複製を作り、片方をジョブに渡しています。

`clone()` は `Clone` トレイト（→ 04）のメソッドで、`#[model]` が自動で derive しています（→ 02）。`String` などの中身もまるごとコピーするので、手間がかかる操作です。Rust では、このコストのかかる複製を `.clone()` と書いて明示します。

### トランザクションの中で積む

`dispatch()` はトランザクションのクロージャの中で呼んでいます。Laravel Rust は、トランザクションの中で積んだジョブをコミットまで待たせ、ロールバックしたら捨てます。そのため、満席や重複で失敗したときにジョブが残ることはありません。

## 3. PHP / Laravel ならどう書くか

`php/app/Jobs/SendTicketMail.php` と `php/app/Mail/TicketIssued.php` が対応します。

```php
class SendTicketMail implements ShouldQueue
{
    use Queueable;

    public function __construct(public Ticket $ticket) {}

    public function handle(): void
    {
        Mail::to($this->ticket->email)->send(new TicketIssued($this->ticket));
    }
}
```

```php
// php/app/Actions/ReserveTicket.php（トランザクションの中）
SendTicketMail::dispatch($ticket)->afterCommit();

return $ticket;
```

| | PHP | Rust |
| --- | --- | --- |
| ジョブの宣言 | `implements ShouldQueue` と `use Queueable` | `#[derive(Queueable)]` と `#[job] impl` |
| モデルを持たせる | `SerializesModels` が id だけ保存し、実行時に引き直す | 同じ（主キーだけ保存し、実行前に引き直す） |
| `handle` の受け取り方 | `$this` を使う。オブジェクトはいつでも共有される | `self` で所有権を受け取る |
| 同じ値を2か所で使う | `$ticket` をそのまま渡す（オブジェクトのハンドルを共有） | `.clone()` で複製する |
| コミット後に積む | `->afterCommit()` を付ける | トランザクションの中で積めば自動 |
| メール | Mailable クラスの `envelope()` と `content()` | `#[derive(Mailable)]` と `#[mail(subject = ..., text = ...)]` |
| payload | PHP のシリアライズ形式で 712 バイト | JSON で 158 バイト（`{"ticket":502}`） |

## 4. Rust ならではの点

- **コストのかかる複製が、コードに見えます。** PHP では、`$ticket` を別の変数やジョブに渡しても、同じオブジェクトを共有するだけです（`clone` と書かない限り複製されない）。そのため、片方での変更がもう片方に見えてしまう、という事故が起きえます。Rust は、共有するなら借用、別々に持つなら `.clone()` と、必ずどちらかを選ばせます。
- **「使い切る」ことを型で表せます。** `handle(self)` は、呼んだあとジョブの値が使えなくなることを保証します。同じジョブを誤って2回実行するコードは、コンパイルが通りません。
- **ジョブは自動で登録されます。** `#[job]` を付けるだけで、ワーカーが `app::jobs::send_ticket_mail::SendTicketMail` という名前で見つけます。ただし `mod jobs;` を書き忘れると、そのファイルはコンパイルされず、警告も出ないまま何も動きません（同梱スキルの注意事項 → 03 の mod）。

## 5. つまずきやすい点

このコミットのコードは、1回でコンパイルが通りました。解説のために、`ticket.clone()` の `.clone()` を外すと、次のエラーになります。

```text
error[E0382]: use of moved value: `ticket`
  --> src/actions/reserve_ticket.rs:42:12
   |
32 |         let ticket = create!(Ticket {
   |             ------ move occurs because `ticket` has type `Ticket`, which does not implement the `Copy` trait
...
40 |         SendTicketMail { ticket }.dispatch().await?;
   |                          ------ value moved here
41 |
42 |         Ok(ticket)
   |            ^^^^^^ value used here after move
   |
help: consider cloning the value if the performance cost is acceptable
   |
40 |         SendTicketMail { ticket: ticket.clone() }.dispatch().await?;
   |                                ++++++++++++++++
```

- 40 行目で `ticket` をジョブへ移動し、42 行目でもう一度使おうとしている、というエラーです。04 の「一部だけ移動」と違い、今回は値まるごとの移動です。
- `help:` は `.clone()` を提案しつつ、「性能のコストが許容できるなら」と添えています。複製を作るかどうかは、書く人が判断するという Rust の考え方が表れています。

別の直し方として、ジョブにモデルではなく `ticket_id: u64` を持たせる方法もあります（プランの最初の案）。整数は `Copy` なので複製の手間がかかりません。今回は PHP 版と同じく「モデルを持たせる」形にそろえました。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「メソッド記法」（`&self` と `self`） https://doc.rust-jp.rs/book-ja/ch05-03-method-syntax.html
- 同「所有権とは？」の「変数とデータの相互作用法: クローン」 https://doc.rust-jp.rs/book-ja/ch04-01-what-is-ownership.html
- Laravel Rust「Queues」（Models in jobs、Database transactions） https://laravel.com/rust/docs/queues
- Laravel Rust「Mail」 https://laravel.com/rust/docs/mail
