# NOTES

詰まった点・回避策・両実装に入れた最適化の記録。記事の「開発体験」の材料にする。

## 環境構築

- 2026-12-05 時点のローカル環境：macOS（Apple Silicon）、PHP 8.5.8（gd / intl / pdo_mysql）、Composer 2.10.2、Node.js 26.12.1、Docker（Rancher Desktop）、MySQL 8.4.13（docker compose）
- Laravel CLI は Composer の laravel/installer ではなく、Rust 製の新しい CLI（0.5.1）。`curl -fsSL https://laravel.com/install.sh | sh` で `~/.laravel/bin` に入る。`laravel new` に `--php` / `--rust` / `--go` があり、言語の選択を飛ばせる
- Rust は rustup で 1.100.1（stable）を入れた。プランの「1.99 以上」を満たす
- k6 は Homebrew で 2.4.0
- Laravel Rust の既定 DB は PostgreSQL。MySQL にするには Cargo.toml の laravel-rust の feature を `database-postgres` から `database-mysql` に替える（公式ドキュメントの Installation）
