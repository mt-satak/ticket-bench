# NOTES

詰まった点・回避策・両実装に入れた最適化の記録。記事の「開発体験」の材料にする。

## 環境構築

- 2026-12-05 時点のローカル環境：macOS（Apple Silicon）、PHP 8.5.8（gd / intl / pdo_mysql）、Composer 2.10.2、Node.js 26.12.1、Docker（Rancher Desktop）、MySQL 8.4.13（docker compose）
- Laravel CLI は Composer の laravel/installer ではなく、Rust 製の新しい CLI（0.5.1）。`curl -fsSL https://laravel.com/install.sh | sh` で `~/.laravel/bin` に入る。`laravel new` に `--php` / `--rust` / `--go` があり、言語の選択を飛ばせる
- Rust は rustup で 1.100.1（stable）を入れた。プランの「1.99 以上」を満たす
- k6 は Homebrew で 2.4.0
- Laravel Rust の既定 DB は PostgreSQL。MySQL にするには Cargo.toml の laravel-rust の feature を `database-postgres` から `database-mysql` に替える（公式ドキュメントの Installation）

## PHP 版

- `laravel new php --php --database=mysql --phpunit --no-boost --no-node` で Laravel 13.45.0 が入った。`--no-boost` でも php/ に CLAUDE.md と AGENTS.md（同じ内容）が置かれ、中身は「作業の前に Laravel Boost をインストールせよ」というエージェント向けの初期案内だった。Boost は入れない方針なので両方削除し、指示はルートの CLAUDE.md に一本化した
- 生成された .env の DB_DATABASE はディレクトリ名の `php`、DB_PASSWORD は空だった
- bootstrap/app.php には最初から `shouldRenderJsonWhen(fn ($request) => $request->is('api/*') || $request->expectsJson())` が入っていて、/api/* の例外は JSON で返る
- `php artisan install:api` は必ず laravel/sanctum（または --passport で Passport）を入れる。Sanctum を入れないオプションはない
