# 04. トレイト（Serialize・From）と型付きクエリ

## 1. このコミットでやったこと

イベント一覧（`GET /api/events`）と詳細（`GET /api/events/{id}`）、死活監視（`GET /api/health`）を作りました。PHP 版と同じ 15 パターンのリクエストを両方に送り、JSON とステータスコードがすべて一致することを確かめました。

## 2. 出てきた Rust の概念

### トレイト

トレイトは「この型はこういう機能を持つ」という約束で、PHP のインターフェースに近いものです。今回は2つ使いました。

**Serialize（JSON にできる）**

```rust
#[derive(Serialize)]
pub struct EventResource {
    id: u64,
    title: String,
    venue: String,
    starts_at: Timestamp,
    capacity: i64,
    remaining: i64,
}
```

`#[derive(Serialize)]` で、`Serialize` トレイトの実装が自動で生成されます（derive → 02 参照）。フィールドがすべて `Serialize` を実装していれば、struct 全体も JSON にできます。`Timestamp` も `Serialize` を実装していて、`"2027-01-01T00:00:00Z"` という文字列になります。ハンドラーが `Json(...)` で包んで返すと、この実装を使って JSON の本文が作られます。

**From（ある型から別の型へ変換できる）**

```rust
impl From<Event> for EventResource {
    fn from(event: Event) -> Self {
        let remaining = event.remaining();

        Self {
            id: event.id,
            title: event.title,
            venue: event.venue,
            starts_at: event.starts_at,
            capacity: event.capacity,
            remaining,
        }
    }
}
```

`impl トレイト for 型` で、トレイトを手で実装します。`From<Event>` を実装すると、次の3通りで変換できるようになります。

```rust
EventResource::from(event)            // そのまま呼ぶ
let resource: EventResource = event.into();  // 逆向きの into() も自動で使える
events.map(EventResource::from)       // 関数として渡す
```

詳細のハンドラーでは `into()` を使っています。

```rust
pub async fn show(event: Event) -> Json<EventDetail> {
    Json(EventDetail { data: event.into() })
}
```

`into()` は、変換先の型を文脈から決めます。ここでは `data` フィールドの型が `EventResource` なので、`From<Event> for EventResource` が選ばれます。

### 型付きクエリ

```rust
let events = Event::query()
    .order_by(Event::starts_at)
    .order_by(Event::id)
    .paginate(20)
    .await?;
```

`Event::starts_at` は、`#[model]` が生成した「列の定数」です（→ 02 参照）。中身は「events テーブルの starts_at 列で、型は `Timestamp`」という情報を持った値です。列名を文字列で書かないので、`Event::start_at` のように書き間違えるとコンパイルが通りません。

結果の `events` は `Paginator<Event>` 型です。`current_page()` や `total()` は `u64` を返すので、`PageMeta` のフィールドも `u64` にしています。ここが違う型だと、やはりコンパイルエラーになります。

`async fn` と `.await` は、非同期処理の書き方です。QR のコミットで詳しく扱います。

## 3. PHP / Laravel ならどう書くか

`php/app/Http/Resources/EventResource.php` と `php/app/Http/Controllers/Api/EventController.php` が対応します。

```php
public function toArray(Request $request): array
{
    return [
        'id' => $this->id,
        'title' => $this->title,
        'venue' => $this->venue,
        'starts_at' => $this->starts_at->toIso8601ZuluString(),
        'capacity' => $this->capacity,
        'remaining' => $this->remaining(),
    ];
}
```

```php
$events = Event::query()
    ->orderBy('starts_at')
    ->orderBy('id')
    ->paginate(20);
```

| | PHP | Rust |
| --- | --- | --- |
| JSON にできることの宣言 | `JsonResource` を継承し、`toArray()` で配列を返す（`JsonSerializable` インターフェースに近い） | `Serialize` トレイトを derive する |
| モデルからの変換 | `new EventResource($event)`。中で `$this->id` と書くと、包んだモデルの値が読まれる | `impl From<Event> for EventResource` |
| 日時の形 | `toIso8601ZuluString()` で手で整形（標準だと `.000000Z` が付く） | `Timestamp` の `Serialize` が最初からこの形 |
| 並び順の列 | `'starts_at'` という文字列 | `Event::starts_at` という型付きの定数 |

## 4. Rust ならではの点

- **トレイトは、あとから既存の型に付けられます。** PHP のインターフェースは、クラスの定義に `implements` と書く必要があります。Rust では、自分のトレイトを他人の型に、他人のトレイト（`From`）を自分の型に、別の場所で実装できます。`From<Event> for EventResource` は、`Event` にも `EventResource` にも手を入れずに書いた「変換の定義」です。
- **JSON の形がコンパイル時に決まります。** PHP の `toArray()` は実行時に配列を作るので、キーのタイプミスは実行するまで分かりません。Rust の `Serialize` の実装は、struct の定義からコンパイル時に作られます。JSON のキーは struct のフィールド名そのものです。
- **クエリの列の名前と型を、コンパイラーが確かめます。** Larastan でもある程度は検査できますが、Rust ではビルド自体が通りません。

## 5. つまずきやすい点

Rust 版で初めて、本物のコンパイルエラーが出ました。最初は `From` の中を、自然な順番でこう書きました。

```rust
Self {
    id: event.id,
    title: event.title,
    venue: event.venue,
    starts_at: event.starts_at,
    capacity: event.capacity,
    remaining: event.remaining(),
}
```

```text
error[E0382]: borrow of partially moved value: `event`
  --> src/http/handlers/events.rs:25:24
   |
22 |             venue: event.venue,
   |                    ----------- value partially moved here
...
25 |             remaining: event.remaining(),
   |                        ^^^^^ value borrowed here after partial move
   |
   = note: partial move occurs because `event.venue` has type `std::string::String`, which does not implement the `Copy` trait
```

- `title: event.title` は、`event` の中の `String` をコピーせず、`EventResource` へ**移動**（move）します。移動したあとの `event.title` は、もう使えません（コンパイラーが使用を禁止します）。
- `event.remaining()` は `&self`、つまり `event` 全体を借りるメソッドです（→ 02 参照）。一部が移動済みの `event` は貸せないので、エラーになります。
- `id` や `capacity` のような整数は `Copy`（コピーしても安い型）なので、取り出しても元は使えます。`note:` は「`String` は `Copy` ではないので移動になった」と説明しています。

直し方は、移動を始める前に `let remaining = event.remaining();` で計算しておくことです。PHP では値の受け渡しがコピー（オブジェクトなら参照の共有）なので、この種のエラーはありません。所有権と借用は、定員制御のコミットで詳しく扱います。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「トレイト：共通の振る舞いを定義する」 https://doc.rust-jp.rs/book-ja/ch10-02-traits.html
- 同「所有権とは？」（ムーブ） https://doc.rust-jp.rs/book-ja/ch04-01-what-is-ownership.html
- Rust By Example 日本語版「From および Into」 https://doc.rust-jp.rs/rust-by-example-ja/conversion/from_into.html
- Laravel Rust「Models」の Serializing models https://laravel.com/rust/docs/models
- Laravel Rust「Pagination」 https://laravel.com/rust/docs/pagination
