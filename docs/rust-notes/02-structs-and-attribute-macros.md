# 02. struct と型、属性マクロと derive

## 1. このコミットでやったこと

events と tickets のマイグレーションと、Event / Ticket のモデル・ファクトリーを作りました。テーブル定義は PHP 版と完全に一致しています（日時の列は、別のコミットで PHP 版を DATETIME にそろえました）。

## 2. 出てきた Rust の概念

### struct と型の指定

`rust/src/models/event.rs` のモデルは、列を1つずつ型付きで並べた struct（構造体）です。

```rust
#[model]
pub struct Event {
    pub id: u64,
    pub title: String,
    pub venue: String,
    pub starts_at: Timestamp,
    pub capacity: i64,
    #[default]
    pub reserved_count: i64,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,

    #[has_many]
    pub tickets: HasMany<Ticket>,
}
```

- `pub`：外のモジュールから見えるようにする指定です。付けないと、そのファイルの中からしか使えません。
- `u64` / `i64`：64 ビットの整数で、`u` は符号なし、`i` は符号付きです。`table.id()` が作る列は `BIGINT UNSIGNED` なので `u64`、`capacity` は符号付き `BIGINT` なので `i64` にしました。PHP の `int` は（64 ビット環境では）常に符号付き 64 ビットなので、この区別はありません。
- `String`：文字列です。Rust には `&str` という別の文字列型もあります。その違いは所有権の回（→ 後で解説）で扱います。
- `Timestamp`：Laravel Rust が用意している「ある瞬間の時刻」の型で、UTC で保存されます。

struct はデータだけを持ちます。メソッドは、別の `impl` ブロックに書きます。

```rust
impl Event {
    pub fn remaining(&self) -> i64 {
        self.capacity - self.reserved_count
    }
}
```

`&self` は「自分自身を読み取り専用で借りる」という意味です。`-> i64` は戻り値の型です。

### 属性マクロと derive

`#[model]` や `#[default]`、`#[has_many]` が属性です。PHP 8 のアトリビュートと見た目は似ていますが、働きがまったく違います。`#[model]` は**属性マクロ**で、コンパイルの前にこの struct を読み、たくさんのコードを自動で生成します。

- `Event::query()`、`Event::find_or_fail(id)`、`Event::factory()` などの関連関数
- 型付きの列の定数：`Event::starts_at`、`Ticket::code` など。`Ticket::code.eq(...)` に UUID 以外を渡すとコンパイルエラーになります
- `Clone`、`Debug`、`Serialize` の実装（後述の derive と同じもの）

derive は、属性マクロの一種で、決まった機能（トレイト）の実装を自動生成します。たとえば `#[derive(Debug)]` を付けると、`println!("{event:?}")` で中身を表示できるようになります。`#[model]` は `Clone`・`Debug`・`Serialize` を自動で derive するので、自分で書く必要はありません（同梱のスキルにも「自分でもう一度 derive しない」とあります）。

ファクトリーも属性マクロで作ります。

```rust
#[factory(Event)]
pub struct EventFactory;

impl EventFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<Event> {
        create!(Event {
            title: fake.sentence(),
            venue: fake.city(),
            starts_at: fake.future(365.days()),
            capacity: 100,
        })
    }
}
```

`pub struct EventFactory;` は、フィールドを持たない struct です。`#[factory(Event)]` が、`Event::factory()` から呼ばれる仕組みを生成します。`create!(...)` は関数マクロで、名前の最後に `!` が付きます。定員制御のコミットで解説します。

## 3. PHP / Laravel ならどう書くか

`php/app/Models/Event.php` の対応する部分です。

```php
#[Fillable(['title', 'venue', 'starts_at', 'capacity'])]
class Event extends Model
{
    use HasFactory;

    protected function casts(): array
    {
        return [
            'starts_at' => 'datetime',
            'capacity' => 'integer',
            'reserved_count' => 'integer',
        ];
    }

    public function tickets(): HasMany
    {
        return $this->hasMany(Ticket::class);
    }

    public function remaining(): int
    {
        return $this->capacity - $this->reserved_count;
    }
}
```

| | PHP（Eloquent） | Rust（Laravel Rust） |
| --- | --- | --- |
| 列の宣言 | 書かない。DB から取った値が `$attributes` 配列に入り、`__get` で読む | struct のフィールドとして全部書く |
| 列の型 | `casts()` で必要な列だけ変換する | フィールドの型がそのまま列の型 |
| 書き込める列 | `#[Fillable]` で許可する | `create!` に書いた列だけ。必須の列が抜けているとコンパイルエラー |
| DB の既定値がある列 | 特に書かない（作成直後のモデルには値が入っていない） | `#[default]` を付けると、`create!` で省略でき、DB が決めた値が読み戻される |
| 関連 | `tickets()` メソッド。`$event->tickets` に触ると、その場でクエリが走る | `#[has_many]` のフィールド。明示的に読み込むまで `NotLoaded` のまま |
| アトリビュートの働き | 実行時にリフレクションで読まれる「メタデータ」 | コンパイル前にコードを生成する「マクロ」 |

## 4. Rust ならではの点

- **DB とのずれが、コンパイルの時点で見つかります。** Eloquent では、列名のタイプミスは実行するまで分かりません。Laravel Rust では、`Event::titel` のように書いた時点でコンパイルが通りません。
- **関連する型どうしも検査されます。** Event の id を試しに `i64` にすると、Ticket の `event_id: u64` と合わないので、ビルドが止まります（下の「つまずきやすい点」）。PHP なら、どちらも `int` なので、この種の不一致はそもそも起きません。
- **マクロが生成したコードは、手で書いたコードと同じ速さで動きます。** PHP のアトリビュートはリフレクションで読むので実行時に手間がかかりますが（Laravel はキャッシュしています）、Rust のマクロはビルド時に普通のコードに展開されるので、実行時のコストがありません。その代わり、マクロが多いほどビルドは遅くなります。

## 5. つまずきやすい点

このコミットのコードは1回でコンパイルが通りました。解説のために、Event の `id` だけをわざと `i64` に変えたときのエラーを載せます。

```text
error[E0277]: a `u64` field can't hold a `i64` key
    --> src/models/event.rs:19:9
     |
  19 |     pub tickets: HasMany<Ticket>,
     |         ^^^^^^^^^^^^^^^^^^^^^^^ expected a field of the key's type
     |
     = note: give the foreign key field the type of the key it refers to, or `Option` of it

error[E0308]: mismatched types
 --> src/models/ticket.rs:7:1
  |
7 | #[model]
  | ^^^^^^^^ expected `Option<&i64>`, found `Option<&u64>`
```

読み方は次のとおりです。

- 1つ目が本題です。「`tickets` の関連をたどると、Ticket の外部キー（`u64`）に Event のキー（`i64`）を入れることになるが、型が違う」と言っています。`note:` に直し方（外部キーをキーと同じ型にする）まで書いてあります。
- 2つ目以降は、同じ原因から派生したエラーです。指している場所が `#[model]` なのは、マクロが生成したコードの中で起きているためです。**Rust のエラーは、最初の1つを直すと残りも消えることが多い**ので、上から読みます。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「構造体を使用して関係のあるデータを構造化する」 https://doc.rust-jp.rs/book-ja/ch05-00-structs.html
- 同「データ型」（整数型の種類） https://doc.rust-jp.rs/book-ja/ch03-02-data-types.html
- 同「マクロ」 https://doc.rust-jp.rs/book-ja/ch19-06-macros.html
- Laravel Rust「Models」 https://laravel.com/rust/docs/models
- Laravel Rust「Model Factories」 https://laravel.com/rust/docs/factories
