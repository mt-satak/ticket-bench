# 99. まとめ：Laravel PHP と Laravel Rust の設計思想の違い

同じ仕様のチケット予約 API を、Laravel PHP（PHP-FPM と Octane）と Laravel Rust（0.2.0 ベータ）で作りました。そのうえで、Laravel Cloud の同じ条件（1 vCPU / 4 GB、同じ MySQL）で動かして測りました。この文書は、01〜12 の解説と計測の結果（results/README.md）をもとに、2 つのフレームワークの考え方の違いをまとめたものです。Zenn の記事や LT の下書きにも使います。

## 1. ひとことで言うと

Laravel Rust は、**Laravel の書き心地を保ったまま、PHP が実行時に決めていたことを、コンパイル時に決めるフレームワーク**です。

ルート、モデル、ファクトリー、FormRequest、ジョブ、`php artisan` に当たるコマンドなど、Laravel の道具立てはほぼそのまま並んでいます。違うのは、それらが「動かしてみて初めて分かる約束」ではなく、「型としてコンパイラーが確かめる約束」になっている点です。

## 2. 同じ名前、違う中身

| やりたいこと | Laravel PHP | Laravel Rust | 違い |
| --- | --- | --- | --- |
| ルート | `Route::get('/events/{event}', [EventController::class, 'show'])` | `route.get("/events/{event}", events::show)` | ほぼ同じ。Rust はクラスではなく関数を登録する |
| 入力の受け取り | コントローラーの引数への DI、FormRequest | 引数の型で決まるエクストラクタ（`Valid<StoreTicket>`、`Section<Bench>` など） → 06 | 何を受け取るかが関数のシグネチャに全部出る |
| バリデーション | `rules()` の配列 | `#[laravel::input]` の struct のフィールドに `#[validate(...)]` | エラーの文言まで PHP 版と同じだった |
| モデル | Eloquent（プロパティは実行時に決まる） | `#[model]` を付けた struct → 02 | 列の型を struct に書く。型が合わなければビルドが通らない |
| クエリ | クエリビルダー、Larastan で型を補う | 型付きクエリ（`Event::starts_at` などの列の定数）→ 04 | 列名の打ち間違いはコンパイルエラー |
| API リソース | `JsonResource` | `Serialize` を derive した struct と `From` → 04 | 変換を型で書く |
| エラー | 例外と `try` / `catch` | `Result` と `?` 演算子 → 03、`#[status(409)]` を付けたエラー型 | 失敗が戻り値の型に出る |
| 関連の読み込み | 遅延読み込み（触るとクエリが走る） | 読み込むまで `NotLoaded` | 知らないうちに N+1 クエリになることがない |
| コミット後にジョブを積む | `->afterCommit()` | トランザクション中の `dispatch()` は自動でコミットまで待つ | 書かなくてよい分、Rust のほうが暗黙 |
| 設定 | `config('bench.token')` | `#[derive(Section)]` の struct を `Section<Bench>` で受け取る | 設定も型。環境変数の既定値も型に書く |
| テスト | PHPUnit、`RefreshDatabase` | `#[laravel::test]`、テストごとに DB のコピーを作って並列に流す → 11 | テスト名も中身も PHP 版と同じ 3 本にできた |
| デプロイするもの | ソースと vendor | 1 つのバイナリ（マイグレーションもバイナリに入る） | ビルドの時間がかかるが、配るものは単純 |

### 同じ処理を並べる

申し込みのハンドラーです。PHP 版（`TicketController::store`）は、同じ email の重複を例外で受けて 422 に変えます。

```php
public function store(StoreTicketRequest $request, Event $event, ReserveTicket $reserve): JsonResponse
{
    try {
        $ticket = $reserve($event, $request->validated());
    } catch (UniqueConstraintViolationException) {
        throw ValidationException::withMessages([
            'email' => ['The email has already been taken.'],
        ]);
    }

    return response()->json(['data' => [/* ... */]], 201);
}
```

Rust 版（`tickets::store`）は、戻り値の `Result` を `match` で見分けます。

```rust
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

やっていることは同じで、返す JSON も同じです。違うのは次の 3 点です。

- **何を受け取るか**：PHP はフレームワークが引数を DI で埋めます。Rust は引数の型（`Event`、`Valid<StoreTicket>`）を見て、ルートモデルバインディングとバリデーションを済ませた値を渡します。型が「この関数が動く前提」になっています。
- **失敗の扱い**：PHP の `try` / `catch` は、どの例外が飛んでくるかを関数の型からは読めません。Rust は `laravel::Result` という戻り値の型に「失敗するかもしれない」が出ていて、`?` で上に渡すか、`match` で見分けるかを選びます。
- **成功の形**：`Created<TicketCreated>` という型で「201 で、この形の JSON を返す」ことが決まります。PHP は `response()->json(..., 201)` の中身を読むまで分かりません。

## 3. 設計思想の違い

### 3-1. 実行時からコンパイル時へ

PHP では、プロパティの有無、列の型、引数の型の多くは、動かしたときに分かります。Larastan のような静的解析で補えますが、解析が通らなくてもアプリは動きます。

Laravel Rust では、ビルドが通らないとアプリが動きません。このプロジェクトで実際に出たコンパイルエラーは、どれも PHP なら実行時（あるいは本番）で初めて気づく種類のものでした。

| エラー | 何が起きたか | PHP なら |
| --- | --- | --- |
| `a u64 field can't hold a i64 key` | イベントの id を i64、チケットの event_id を u64 にした | 型の食い違いに気づかない（PHP の int は 1 種類） |
| E0382 `borrow of partially moved value` | 文字列の列を移したあとで、同じモデルのメソッドを呼んだ → 04 | 対応するものがない（PHP は値をコピーするか共有する） |
| E0255 | `#[middleware]` が作る struct と、同じ名前のモジュールがぶつかった | クラス名の衝突は、オートロードのときに初めて分かる |

その代わり、ビルドには時間がかかります。手元の M1 ではリリースビルドに 5 分 52 秒かかりました。Laravel Cloud では依存のキャッシュなしで 1.6 分、キャッシュありで 0.5 分です。PHP はビルドコマンドを含めて 0.4 分でした。

### 3-2. 例外ではなく、値で失敗を返す

PHP の例外は、どこからでも投げられ、どこかで捕まえられます。便利ですが、関数の型からは「この関数が何で失敗するか」が分かりません。

Rust は失敗を `Result<T, E>` という戻り値で返します（→ 03）。満席は `SoldOut` という型で、`#[status(409)]` を付けるだけで `{"message": "Sold out"}` の 409 になります。

```rust
#[derive(Debug, thiserror::Error, Status)]
#[error("Sold out")]
#[status(409)]
pub struct SoldOut;
```

PHP 版では、満席の例外がログに出ないように `ShouldntReport` を付けました。Laravel Rust は、4xx を「想定内の結果」として最初からログに書きません。「エラーの種類ごとに、HTTP のどの結果になるか」を型に持たせる設計です。

### 3-3. 暗黙の便利さを減らし、残すものは選ぶ

Eloquent の魅力は、`$ticket->event` と書くだけで関連が読み込まれる、といった暗黙の便利さです。Laravel Rust はその多くをやめています。

- 関連は、明示的に読み込むまで `NotLoaded` です。知らないうちに N+1 クエリになることはありません。
- クロージャが外の変数をどう取り込むか（借用か移動か）や、値を複製するか（`.clone()`）は、コードに書くか、コンパイラーが決めて誤りを指摘します（→ 05、07）。
- 設定も入力も、関数の引数の型として受け取ります。どこからでも呼べる `config()` や `request()` に当たるものは使いません。

ただし、便利さを全部捨ててはいません。トランザクション中に積んだジョブは、何も書かなくてもコミットまで待ちます（PHP の `afterCommit()` に当たる動き）。存在しない API への 404 は、最初から `{"message":"Not Found"}` という JSON です。PHP 版は `bootstrap/app.php` で、この形に手で合わせました。**型で守れるところは型で守り、Laravel らしい既定の振る舞いは残す**、という選び方に見えます。

### 3-4. 1 リクエスト 1 プロセスから、1 プロセスで並行に

PHP-FPM は、1 つのリクエストを 1 つのワーカープロセスが最後まで処理します。この計測では、Laravel Cloud の既定で 136 個のワーカーが動いていました。Octane は、プロセスを常駐させて起動の手間を省きます（ワーカーは 45 個）。

Laravel Rust は、1 つのプロセスの中で、Tokio の非同期ランタイムが多数のリクエストを切り替えながら処理します（→ 08）。DB の待ち時間のあいだに、ほかのリクエストを進められます。そのため、少ない CPU とメモリで多くのリクエストを受けられます。

一方で、CPU を使い続ける処理（QR 画像の生成）は、ほかのリクエストを待たせるおそれがあります。そこで `spawn_blocking` で別のスレッドに逃がす書き方があります（→ 09）。ただし、この計測の 1 vCPU では、逃がす先のコアがないので上限は上がりませんでした。毎秒 1,500 件を超えると、逃がす版のほうがむしろ失敗が増えました。**`spawn_blocking` が効くのは、空いているコアがあるとき**です。

### 3-5. ソースを配るか、バイナリを配るか

PHP は、ソースと vendor をそのまま配り、OPcache で実行時に最適化します。Laravel Rust は、ビルドしたバイナリを配ります。マイグレーションも Rust のファイルで、バイナリに入ります。

- デプロイ物は、PHP が約 48 MB（ほとんどが vendor）、Rust が約 36 MB（ほとんどがバイナリ）でした（手元で同じビルドをした概算）。
- 休止からの起動は、Rust が 0.19 秒、Octane が 0.67 秒、FPM が 0.82 秒でした（Flex 2GB）。scale to zero で費用を抑える使い方には、Rust の起動の速さが効きます。

## 4. 計測から見えたこと

数字の詳細と測り方は results/README.md にあります。ここでは結論に関わるものだけを抜き出します。

| 指標 | PHP-FPM | PHP Octane | Laravel Rust |
| --- | --- | --- | --- |
| 読み取りの上限（毎秒、p95 < 500ms） | 100 | 250 | 1,600 |
| 申し込み殺到の完了時間 | 4.82 秒（21 件が 503） | 3.54 秒 | 3.05 秒 |
| 定員超過 | 0 件 | 0 件 | 0 件 |
| QR の上限（毎秒） | 70 | 100 | 500 以上 |
| キュー 10,000 件 | 198.8 秒 | 145.8 秒 | 213.0 秒 |
| 負荷時のメモリ | 約 880 MB | 約 650 MB | 約 370 MB |
| 休止からの起動 | 0.82 秒 | 0.67 秒 | 0.19 秒 |

読み取れることは次のとおりです。

- **リクエストをさばく力とメモリは、Rust が大きく上回りました。** 読み取りの上限は Octane の約 6 倍、FPM の約 16 倍でした。FPM は毎秒 150 件あたりで受けきれなくなり、Laravel Cloud のプロキシが 503 を返しました。
- **正しさは 3 つとも同じでした。** 定員の制御は SQL の条件付き UPDATE で行っているので、言語やフレームワークによらず、定員超過は 0 件でした。正しさを決めているのは DB の使い方です。
- **Rust がいちばん遅い項目もありました。** キューの処理と、ビルドの時間です。キューは、PHP が 4 つのプロセスで処理するのに対し、Rust は 1 つのプロセスで同時に 4 件を処理します。この形の違いが効いているのかは、まだ調べていません。
- **既定値が結果を左右します。** FPM のワーカー 136 個、Octane の 45 個、Rust の DB 接続プール 10 本は、どれもフレームワークと Laravel Cloud の既定のままです。Rust は読み取りでも QR でも毎秒 1,600 件前後で頭打ちになりました。一方、DB を使わない `/api/health` は毎秒 3,000 件まで詰まりませんでした。上限を決めているのは、DB 接続プールの可能性が高いです（未検証）。
- **数字を読むときの注意**：すべて 1 vCPU、1 台、1 回ずつの計測です。リクエストは Laravel Cloud の入口（Cloudflare とプロキシ）を通っています。起動の時間だけは Flex のコンピュートで測りました。

## 5. 開発体験

### 同じだったこと

- ルートの書き方は、ほぼ 1 行ずつ対応します。

  ```php
  Route::post('/events/{event}/tickets', [TicketController::class, 'store']);
  Route::get('/tickets/{ticket:code}/qr.png', [TicketQrController::class, 'show']);
  ```

  ```rust
  route.post("/events/{event}/tickets", tickets::store);
  route.get("/tickets/{ticket:code}/qr.png", ticket_qr::show);
  ```

- バリデーションのエラーの文言、404 の JSON の形、ファクトリーの書き方、テストの書き方（`app.post(...).assert_status(409)`）は、PHP 版とほぼ同じでした。契約テスト（10 ケース）は、PHP 版と Rust 版の両方で全部通りました。
- 「アクション」「サブリソースのハンドラー」といった整理のしかたも、Laravel のコミュニティでよく見る形です。

### 違ったこと、つまずいたこと

- **コンパイルエラーとの付き合い方**：所有権と借用（→ 05）は、PHP に対応するものがありません。ただ、エラーメッセージがどの行で何が起きたかを詳しく説明するので、読めば直せる種類のものでした。
- **ベータであること**：プランを書いた時点では 0.1 系を想定していましたが、`laravel new` で入ったのは 0.2.0 で、マイグレーションのマクロの書き方が変わっていました。定数時間の比較のように、内部にはあるのに公開されていないヘルパーもありました（`subtle` クレートを直接使った）。
- **ドキュメントがクレートに同梱されている**：インストールした版と同じ版のドキュメントが手元にあり、AI エージェント向けのスキル（`.agents/skills/`）と AGENTS.md も付いてきます。「Laravel PHP から API を推測するな、同梱のドキュメントを読め」という指示があり、Claude Code での実装では、これが大いに役立ちました。
- **ビルドの時間**：変更するたびにコンパイルが要ります。手元のデバッグビルドでも、依存を含めた最初のビルドは 61 秒でした。PHP の「保存して再読み込み」の速さはありません。
- **実装にかかった時間**：どちらも Claude Code が実装し、PHP 版は約 0.5 時間、Rust 版は約 2.1 時間でした。Rust 版の時間には、コミットごとにこの解説を書いた時間が含まれます。

## 6. どちらを選ぶか（この計測から言えること）

結論ではなく、判断の材料として書きます。

- **Laravel PHP（特に Octane）が向いているとき**
  - パッケージの豊富さと、変更してすぐ試せる速さが大事なとき
  - 負荷が毎秒数百件までに収まるとき（この計測では Octane が毎秒 250 件まで p95 500ms 未満、失敗 0 件）
  - キューの処理が中心のとき（この計測ではいちばん速かった）
- **Laravel Rust が向いているとき**
  - 少ない CPU とメモリで多くのリクエストをさばきたいとき
  - scale to zero で、起動の速さが体験と費用に効くとき
  - 型とコンパイラーで守りたい不変条件が多いとき
  - ベータ版であることと、エコシステムがまだ小さいことを受け入れられるとき
- **どちらでも同じだったこと**：正しさは DB の使い方で決まります。定員超過を防いだのは、言語ではなく条件付き UPDATE でした。

## 7. もっと知りたいとき

- このプロジェクトの解説：README.md の目次（01〜12）
- 計測の結果と測り方：results/README.md、docs/NOTES.md
- The Rust Programming Language 日本語版 https://doc.rust-jp.rs/book-ja/
- Laravel Rust のドキュメント https://laravel.com/rust/docs
- Laravel Cloud のドキュメント https://laravel.com/cloud/docs
