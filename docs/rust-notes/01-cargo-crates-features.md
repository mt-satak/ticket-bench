# 01. Cargo・クレート・feature

## 1. このコミットでやったこと

`laravel new rust --rust` で Laravel Rust の雛形を作りました。そのうえで、Rust のバージョンを `rust-toolchain.toml` で 1.100.1 に固定し、DB ドライバーを PostgreSQL から MySQL に切り替えました。

## 2. 出てきた Rust の概念

### Cargo と Cargo.toml

Cargo は Rust のビルドツール兼パッケージマネージャーです。依存は `rust/Cargo.toml` に書きます。

```toml
[package]
name = "rust"
edition = "2024"
rust-version = "1.99"

[lib]
name = "app"

[dependencies]
laravel-rust = { version = "0.2", features = ["database-mysql"] }
serde = { version = "1", features = ["derive"] }
tokio = { version = "1", features = ["fs", "io-util", "macros"] }
```

- `[package]`：このプロジェクト自体の情報です。`edition = "2024"` は言語の「版」で、PHP のバージョンとは別物です。キーワードの追加など、後方互換を壊す変更を版ごとに切り替えます。`rust-version` は「最低でもこの Rust が必要」という宣言です。
- `[dependencies]`：使うクレート（後述）とバージョンの条件です。`"0.2"` は「0.2.x の最新」、`"1"` は「1.x の最新」という意味になります。Composer の `^0.2`、`^1` と同じ考え方です。
- 依存を解決した結果の正確なバージョンは `Cargo.lock` に記録されます。このプロジェクトでは 405 個のクレートが固定されています。

### クレート

クレートはコンパイルの単位で、PHP のパッケージに近いものです。公開されているクレートは crates.io（Packagist に当たる）から取ってきます。

このプロジェクトは、1つのパッケージの中に2つのクレートを持っています。

- **ライブラリクレート** `src/lib.rs`：アプリ本体です。`[lib] name = "app"` という指定があるので、外からは `app` という名前で参照します。
- **バイナリクレート** `src/main.rs`：実行ファイル（`target/debug/rust`）の入口です。中身はライブラリを呼ぶだけです。

```rust
// src/main.rs
fn main() -> ExitCode {
    app::configure().run()
}
```

テスト（`tests/*.rs`）も `app::...` でライブラリを使います。そのため、アプリの中身をライブラリ側に置く構成になっています。

### feature

feature は「クレートの機能のうち、どれをコンパイルに含めるか」を選ぶスイッチです。今回の変更はこの1行です。

```toml
# 変更前
laravel-rust = { version = "0.2", features = ["database-postgres", "redis", "sqs"] }
# 変更後
laravel-rust = { version = "0.2", features = ["database-mysql"] }
```

接続の定義は、PostgreSQL の代わりに MySQL を登録しました（`src/config/database.rs`）。

```rust
database
    .add_connection(
        "mysql",
        // Same whole-second TIMESTAMP columns as the PHP app...
        ConnectionConfig::new("mysql://root@127.0.0.1/laravel").time_precision(0),
    )
    .apply_env(env);
```

`#[config::section]` などの `#[...]` は「属性マクロ」です。モデルを作るコミットで解説します。

### rust-toolchain.toml

```toml
[toolchain]
channel = "1.100.1"
components = ["clippy", "rustfmt"]
```

`rust/` の中で `cargo` を実行すると、rustup がこのファイルを読み、指定の版のコンパイラーを使います。

## 3. PHP / Laravel ならどう書くか

| やること | php/ | rust/ |
| --- | --- | --- |
| 依存の宣言 | `composer.json` の `require` | `Cargo.toml` の `[dependencies]` |
| 確定したバージョン | `composer.lock` | `Cargo.lock` |
| 言語のバージョン | `"php": "^8.3"`（最低限の宣言） | `rust-version = "1.99"`（最低限の宣言）、`rust-toolchain.toml`（使う版の固定） |
| ローカルの版の固定 | asdf の `.tool-versions` | `rust-toolchain.toml` |
| DB ドライバーの選択 | `.env` の `DB_CONNECTION=mysql`。ドライバー自体は PHP 拡張 `pdo_mysql` | `Cargo.toml` の feature `database-mysql` と、`.env` の `DB_CONNECTION=mysql` |

PHP 版では、`composer.json` に MySQL 用の記述はありません。Laravel 本体には MySQL も PostgreSQL も SQLite もすべてのドライバーのコードが入っていて、実行時に `DB_CONNECTION` を見て選びます。

## 4. Rust ならではの点

- **使わない機能はそもそもコンパイルされない。** feature から `database-postgres` を外すと、PostgreSQL 用のコードはバイナリに入りません。Laravel Rust のドキュメントには「ドライバーの feature がなければ `laravel::db` モジュール自体が存在しない」とあります。PHP は全部入りのコードを毎回読み込み（OPcache で軽くはなりますが）、実行時に分岐します。Rust はビルドの時点で決まるので、実行時の分岐のコストもありません。今回 redis と sqs も外したので、依存クレートは 448 → 405 に減りました。
- **その代わり、ビルドに時間がかかる。** feature を変えると、関係するクレートを作り直します。キャッシュなしのデバッグビルドは 61 秒（Apple M1）でした。PHP はビルドの工程がなく、`composer install` すればすぐ動きます。この差は、記事の「ビルド時間」と「デプロイ物のサイズ」の比較にそのまま出ます。
- **ツールチェーンをファイルで固定する文化。** 同じソースでも、コンパイラーの版でエラーや警告が変わることがあります。`rust-toolchain.toml` をリポジトリに入れておくと、手元・CI・Laravel Cloud で同じ版を使えます。

## 5. つまずきやすい点

このコミットではコンパイルエラーは出ませんでした。代わりに、次の2つでつまずきやすいです。

- `rust-toolchain.toml` を置いた直後に `cargo` などを実行すると、次の警告が出て 1.100.1 が自動でインストールされます。

  ```text
  warn: the missing active toolchain `1.100.1-aarch64-apple-darwin` has been auto-installed
  warn: auto-installation is deprecated for most `rustup` commands
  ```

  rustup で入れた `stable` が同じ 1.100.1 でも、「1.100.1」という名前のツールチェーンは別物として扱われます。今後は自動インストールされなくなるので、そのときは `rustup install` を実行します。
- `DB_CONNECTION` が指すのは、ドライバー名ではなく `src/config/database.rs` で付けた**接続名**です。設定しないと既定値は `postgres` です。

## 6. もっと知りたいとき

- The Rust Programming Language 日本語版「Hello, Cargo!」 https://doc.rust-jp.rs/book-ja/ch01-03-hello-cargo.html
- 同「パッケージとクレート」 https://doc.rust-jp.rs/book-ja/ch07-01-packages-and-crates.html
- The Cargo Book「Features」 https://doc.rust-lang.org/cargo/reference/features.html
- rustup「The toolchain file」 https://rust-lang.github.io/rustup/overrides.html#the-toolchain-file
- Laravel Rust「Database」の Configuration / Drivers https://laravel.com/rust/docs/database
