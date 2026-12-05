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
- API ルートは `install:api` を使わず手で有効化した（Sanctum を入れないため）。routes/api.php を作り、bootstrap/app.php の withRouting に `api:` を足しただけ。api グループに throttle は付かないので、負荷試験で 429 は出ない
- config/database.php の mysql の照合順序の既定値が `utf8mb4_unicode_ci` だったので、プランに合わせて `utf8mb4_0900_ai_ci` にした。あわせて `'timezone' => '+00:00'` を足した。Laravel は接続時に NAMES・time_zone・sql_mode を 1 つの `SET` 文にまとめて送るので、往復は増えない。Laravel Cloud では DB_* が環境変数で入るため、.env ではなく config の既定値で直している
- Laravel 13 の `php artisan test` と `pint --test` は、Claude Code から実行すると 1 行の JSON（`{"tool":"phpunit","result":"passed",...}`）で結果を返した。エージェントからの実行を検知して出力を変えているようだ
- シードの処理は app/Actions/SeedBenchData.php にまとめ、DatabaseSeeder から呼ぶ（/api/bench/reset からも呼ぶ予定）。プランが id を決めているのはイベントだけだが、チケットも id を明示し、(event_id, n) の順に 1〜501 を振った（event 2 の 1 件目が id=1、event 52 の 1 件目が id=501）。Rust 版も同じ規則にする。created_at / updated_at は投入時刻で、全行同じ値
- 一覧は `EventResource::collection($paginator->getCollection())->additional(['meta' => [...]])` で `data` と `meta` だけの形にした。仕様にない端のケースは、Laravel では次の挙動になる（Rust 版も合わせるか、違いを記録する）
  - `?page=4`（範囲外）：200、`data` は空配列、`meta.current_page` は 4
  - `?page=abc` や `?page=0`：1 ページ目として扱う
- 日時は `toIso8601ZuluString()` で `2027-01-01T00:00:00Z`（マイクロ秒なし）。Laravel 標準のシリアライズは `.000000Z` が付くので使わない
- 404 は bootstrap/app.php の `render(NotFoundHttpException)` で /api/* だけ `{"message": "Not Found"}` にした。標準では "No query results for model [App\\Models\\Event] 9999." や "The route api/nope could not be found." になる
- 申し込みはプランのコードどおり ReserveTicket で条件付き UPDATE → INSERT。重複の 422 は UniqueConstraintViolationException を捕まえて ValidationException に変える。重複時はトランザクションがロールバックされ、reserved_count は増えない（curl で確認）
- SoldOutException は `ShouldntReport` を実装し、ログに書かないようにした。殺到時に 409 が数百回起きても、PHP 側だけログのファイル書き込みが乗らないようにするため。Rust 版も 409 はログに出さない
- 照合順序 utf8mb4_0900_ai_ci は大文字小文字を区別しないので、`SATAK@example.com` と `satak@example.com` は同じ email として 422 になる。DB の制約で判定しているので Rust 版も同じになる
- Laravel の JSON は `/` を `\/` にエスケープする（`"qr_url":"\/api\/tickets\/..."`）。JSON としては同じ値。Rust（serde_json）はエスケープしないので、バイト数がわずかに違う
- ローカルの簡易確認：`PHP_CLI_SERVER_WORKERS=16 php artisan serve` に、人気イベント（定員 100）へ 150 件を 16 並列で送ると、201 が 100 件、409 が 50 件で、定員超過 0 件だった
- 確認メールのジョブは、ReserveTicket のトランザクションの中で `SendTicketMail::dispatch($ticket)->afterCommit()` で積む。コントローラーで積むと、トランザクションが終わったあとなので afterCommit が意味を持たない。どちらでも、積まれるのはコミット確定後で同じ。Rust 版はプランどおりトランザクションのあとに dispatch する
- ジョブの payload は 712 バイト（PHP のシリアライズ形式。Ticket は SerializesModels で id だけ保存され、実行時に SELECT で引き直す）
- メール（TicketIssued）の中身はチケットの値だけ（宛先・件名 "Your ticket"・name・code・QR の相対 URL）。イベントを引くと SELECT が 1 本増えるので入れていない。Rust 版も同じ中身・同じクエリ数（tickets を 1 回引く）にそろえる
- ジョブ 1 件の処理は、ローカルで 60ms 前後（初回、log メーラーへの書き出し込み）
- QR は endroid/qr-code 6.2.0（PHP ^8.5 が必須。PHP 8.5 を選んだのでそのまま入った）。PngWriter は GD で描く
- endroid は `size` の外側に `margin` を足すので、`size: 280, margin: 10` で 300×300px にした。1 モジュールは floor(280 / モジュール数) px で、端数は余白に回して中央に寄せる（RoundBlockSizeMode::Margin）。QR の大きさはコードの中身で変わる。シードのコード（数字とハイフンだけ）は英数字モードになり 25×25 モジュール（バージョン 2）・1 モジュール 11px・余白 12〜13px、英字 a〜f を含むランダムな UUID はバイトモードで 29×29 モジュール（バージョン 3）・9px・余白 19〜20px。Rust 版も同じ計算で描く（※最初は「29×29」とだけ書いていたが、Rust 版との比較で誤りに気づいて直した）
- endroid の PNG は 16 色のパレットで書き出され、getimagesize では bits=1 だった。Rust の image クレートで 8bit グレースケールにすると、PNG のエンコードの手間とサイズが変わるので、Rust 版で何ビットになるかも記録する
- ローカル（php artisan serve、1 並列）で QR 1 枚の応答は 30ms 前後
- 応答には Laravel 標準の `Cache-Control: no-cache, private` が付く
- テストは tests/Feature/ReserveTicketTest.php の 3 本（test_rejects_when_sold_out / test_rejects_duplicate_email / test_dispatches_mail_job_on_success）。Rust 版も同じ名前にする。ReserveTicket から定員の条件やジョブの dispatch を消すと、対応するテストが落ちることを確認した
- RefreshDatabase のテスト用トランザクションの中でも、afterCommit のジョブはアプリ側のトランザクションのコミットで積まれる（Laravel がテスト用のトランザクションを数えない）。Queue::fake() でも 1 件として記録された
- 計測用エンドポイントは EnsureBenchToken ミドルウェアでガードする。トークンは config/bench.php 経由で読む（Laravel Cloud では config:cache されるので env() を直接呼ばない）。比較は hash_equals。未設定は 404 `{"message":"Not Found"}`、不一致は 403 `{"message":"Forbidden"}`（403 の本文はプランに指定がないので、404 と同じ形にした）
- reset は `Schema::withoutForeignKeyConstraints()` の中で tickets・events・jobs・job_batches・failed_jobs を TRUNCATE し、SeedBenchData を呼ぶ
- enqueue は `Queue::bulk()` で 1,000 件ずつ 1 回の INSERT にまとめた。1 件ずつ dispatch すると 10,000 回 INSERT することになる。jobs は 6 列なので、1 文に 10,922 件を超えて入れるとプレースホルダーの上限（65,535）を超える。Rust 版も「まとめて INSERT」にそろえるか、違いを記録する。count は 1〜100,000（範囲外は 422）。チケットが 0 件なら 409（プランに指定なし）
- ローカルの目安：enqueue 10,000 件は約 2.2 秒（php artisan serve）。1 ワーカー（`queue:work`）で 10,000 件の消化は 165 秒（1 件約 16ms、失敗 0、log に 10,000 通、4.6MB）

## PHP 版（Octane）

- `composer require laravel/octane`（v2.26.0）と `php artisan octane:install --server=frankenphp` で入った。FrankenPHP のバイナリ（206MB）は php/ 直下にダウンロードされ、php/.gitignore に `frankenphp` などが自動で追記された
- **ダウンロードされた FrankenPHP v1.14.1 は PHP 8.6.0 を内蔵していた**（Caddy v2.11.9）。プランの「PHP 8.5 固定」と食い違うが、ローカルの Octane は動作確認だけに使い、性能の数値は Laravel Cloud（PHP 8.5 のランタイム）でだけ取るので、8.6 のまま使うことにした（利用者の判断）。gd / pdo_mysql / intl は内蔵されている
- config/octane.php のサーバーの既定値が roadrunner だったので frankenphp にした。.env.example にも `OCTANE_SERVER=frankenphp` を足した
- アプリ側はリクエストをまたぐ状態（static プロパティやシングルトンにリクエストの値）を持っていないので、コードの変更は不要だった
- `php artisan octane:start --server=frankenphp --workers=4` で、読み取り・申し込み（201 / 422 / 409）・QR・/api/bench/* が FPM 相当（artisan serve）と同じ結果になった。人気イベントに 150 件を 16 並列で送り、201 が 100 件・409 が 50 件・定員超過 0 件
- ローカルの目安：QR 1 枚の応答は Octane で 11ms 前後、artisan serve で 30ms 前後。Laravel の起動処理がリクエストごとに走らない分の差

## 契約テスト

- scripts/contract_test.sh は、プランの 8 ケースに /api/health と最初の /api/bench/reset を足した 10 ケース。ステータスコードと JSON のキーの集合（`keys == [...]`）を見る。id・code・日時の値は比べない。BASE_URL はプランに「引数」と「環境変数」の両方の記述があるので、引数を優先し、なければ環境変数を使う。macOS 標準の bash 3.2 でも動く書き方にした（shellcheck の指摘なし）
- PHP 版に対して、artisan serve（FPM 相当）と Octane の両方で 10 件すべて PASS。トークンを間違えると reset が 403 で FAIL になり、終了コード 1 を返す

## Rust 版（環境構築）

- `laravel new rust --rust` で作成（npm install と初回ビルド込みで 170 秒）。**laravel-rust は 0.2.0 だった**（プランは 0.1 系を想定）。12 月 1 日の公開後に 0.2 が出ていた。0.2.0 の破壊的変更は `migrations!` マクロの書き方だけで、雛形は新しい書き方になっている。Cargo.lock で 0.2.0 に固定する
- 雛形には rust/AGENTS.md（CLAUDE.md は `@AGENTS.md` だけ）と .agents/skills/ の 8 つのスキルが同梱されている。PHP 版の Boost の案内と違い、中身は実際のガイドライン（「Laravel PHP から API を推測するな、同梱ドキュメントを読め」「コメントは最小限」など）なので残して従う。フレームワークのドキュメントは crate に同梱されていて、`.agents/skills/writing-laravel-rust-apps/scripts/docs-path.sh` で場所が分かる（~/.cargo/registry/.../laravel-rust-0.2.0/docs、合計 1.5MB）
- rust-toolchain.toml で 1.100.1 に固定した。中身は stable と同じ版でも、rustup は別のツールチェーンとして初回に自動インストールする
- Cargo.toml の feature は `["database-postgres", "redis", "sqs"]` を `["database-mysql"]` だけにした（プランの指定どおり。redis と sqs は使わない）。依存クレートは 448 → 405
- DB の接続は src/config/database.rs で定義する。雛形の `postgres` 接続を `mysql` に替え、`DB_CONNECTION=mysql` と `DATABASE_URL=mysql://...` を .env.example に書いた。**`DB_CONNECTION` を設定しないと既定の接続名は `postgres` になる**ので、Laravel Cloud でも `DB_CONNECTION=mysql` を環境変数に入れること
- Laravel Rust は時刻を既定でマイクロ秒（TIMESTAMP(6)）で保存する。PHP 版の列は秒精度の TIMESTAMP なので、接続に `.time_precision(0)` を付けてそろえた（`DB_TIME_PRECISION` を設定すればそちらが優先される）
- セッションのタイムゾーンは、ドライバーの sqlx が接続のたびに `SET time_zone='+00:00', NAMES 'utf8mb4'` を送るので、何もしなくても UTC になる
- テスト用 DB は rust/.env.testing で `ticket_rust_test` を指す（`cargo test` は .env の代わりに .env.testing を読む）。`refresh_database` は、それを元にテストごとのコピー `ticket_rust_test_1`、`_2`… を作るので、DB ユーザーには CREATE DATABASE の権限が要る
- Rust 版のキューのテーブルは PHP 版と形が違う（時刻が datetime 型、job_batch_jobs テーブルが追加される）。プランどおり各フレームワーク標準のまま
- ビルド時間（Apple M1・8 コア・16GB、`cargo clean` のあと）：デバッグビルド 61 秒、デバッグのバイナリ 95MB。中間生成物は .cargo/config.toml の設定で ~/.cargo/build/laravel-rust に置かれる（1.4GB）
- `laravel serve`（`./target/debug/rust serve`）で /up と /api/version が 200、存在しない /api/* は `{"message":"Not Found"}` の 404。PHP 版で手で合わせた 404 の形が、Rust 版では最初から同じだった

## テーブル定義のそろえ方

- Laravel Rust のスキーマビルダーは、MySQL では `timestamp` / `timestamps()` を DATETIME 型で作る（TIMESTAMP を作る方法はない）。PHP 版は TIMESTAMP 型だったので、PHP 版のマイグレーションを `dateTime('starts_at')` と `datetimes()` に変え、両方とも DATETIME（秒精度）にそろえた（利用者の判断）。デプロイ前なので、既存のマイグレーションを直接書き換えた
- そろえたあと、events と tickets の列・型・NULL 可否・既定値・照合順序・インデックス・外部キーが、ticket_php と ticket_rust で完全に一致することを information_schema で確認した。PHP 版のテスト・契約テストも通り、API の出力は変わらない

## Rust 版（マイグレーションとモデル）

- マイグレーションは `laravel make:migration` で作る Rust のファイル（database/migrations/*.rs）で、バイナリに含まれる。MySQL では DDL が暗黙にコミットされるので、1 ファイルに 1 テーブルにした
- `table.id()` と `foreign_id` は BIGINT UNSIGNED になるので、モデルの id と event_id は u64 にした（プランの「UNSIGNED なら u64」どおり）。capacity と reserved_count は符号付き BIGINT なので i64。イベントの id だけ i64 にすると、チケットの event_id（u64）と合わず、コンパイルエラー（`a u64 field can't hold a i64 key`）になる
- created_at / updated_at は NULL を許す列だが、雛形の User モデルとドキュメントの例に合わせて `Timestamp`（Option なし）にした。モデル経由で作ると必ず値が入る
- チケットの code は `laravel::str::Uuid` 型にした。`laravel::str::uuid()` が v4 の UUID を返すので、プランにある uuid クレートは追加しなかった
- モデルの関連（`#[has_many]` / `#[belongs_to]`）は遅延読み込みされず、読み込むまで `NotLoaded` のまま。PHP の `$ticket->event` のように、触っただけでクエリが走ることはない
- モデルは 1 回でコンパイルが通った。一時的なテストで、ファクトリーでの作成・既定値の読み戻し・UUID の読み書き・秒精度の時刻を確認した（テストは消した）

## Rust 版（シーダー）

- シードの処理は rust/src/actions/seed_bench_data.rs の `seed_bench_data()` にまとめた。同梱スキルの「アクションは空の struct で包まず、ただの async 関数にする」に従った（PHP 版は `__invoke` を持つクラス）。database/seeders/mod.rs から呼び、あとで /api/bench/reset からも呼ぶ
- `Event::insert(rows)` / `Ticket::insert(rows)` に `row!(...)` の Vec を渡して、それぞれ 1 回の INSERT にした。id を明示でき、created_at / updated_at は insert が自動で入れる。2 つの INSERT は `db::transaction` にまとめた
- starts_at は Jiff（`laravel::time`）の `civil::date(2027, 1, 1).plus(id.days())` を UTC の Timestamp に変換して作る
- `laravel migrate:fresh --seed` で投入し、PHP 版とイベント 52 行・チケット 501 行の全列（created_at / updated_at を除く）が一致することを確認した。自動採番の続き（events 53、tickets 502）も同じ
- rustfmt（雛形の設定は max_width 120）は、引数の多い関数呼び出しを 1 引数 1 行に折り返す。位置引数が 6 個の関数をやめて、struct のフィールド名を書く形にした

## Rust 版（読み取り API）

- 一覧は `Event::query().order_by(Event::starts_at).order_by(Event::id).paginate(20)`。Laravel Rust の Paginator をそのまま JSON にすると、Laravel PHP 標準と同じ平らな形（links、from、to など）になるので、PHP 版と同じく `data` と `meta` の形に手でそろえた。中身は `Paginator::map(EventResource::from)` で変換する
- レスポンス用の struct に `Serialize` を derive し、`impl From<Event> for EventResource` でモデルから変換する（ドキュメント「Serializing models」の書き方。PHP の API リソースに当たる）
- Timestamp はそのまま JSON にすると `2027-01-01T00:00:00Z`（秒精度なので小数なし）。PHP 版で `toIso8601ZuluString()` を使って合わせた形と同じ
- 存在しない id、数字でない id、存在しない /api/* の 404 は、最初から `{"message":"Not Found"}` だった。PHP 版では bootstrap/app.php で手で合わせた形
- 仕様にない端のケース（page=4、abc、0、-1、1.5、page なし）も含め、PHP 版と Rust 版に同じ 15 パターンのリクエストを送り、JSON とステータスコードが全部一致した
- /api/health を追加した。雛形の /api/version はそのまま残した（契約テストの対象外）
- Rust 版で初めてのコンパイルエラーは E0382（borrow of partially moved value）。From の中で String の列を移したあとに `event.remaining()` を呼んだため。先に残席数を計算して直した

## Rust 版（申し込み API）

- プランの「要確認 5 点」の結果
  1. `db::query!(...).update()` は更新件数（u64）を返す
  2. unique 違反は `db::is_unique_violation(&error)` で判定できる（MySQL の 1062 も対象）
  3. `email` ルールがある
  4. MySQL でも `insert_returning_id()` で LAST_INSERT_ID が取れる（`Option<i64>`）。ただしチケットの INSERT は、PHP 版の Eloquent `create()` に合わせてモデルの `create!(Ticket { .. })` にした。id 入りのモデルが返るので、code で引き直す必要はない
  5. 主キーは u64（マイグレーションのコミットで確認済み）
- 定員制御は src/actions/reserve_ticket.rs の `reserve_ticket()`。`db::transaction` の中で、`db::query!` の条件付き UPDATE → 0 件なら `SoldOut`（409）→ `create!` の順。`create!` は `tx` を渡さなくても同じトランザクションに参加する
- 409 は `#[derive(thiserror::Error, Status)]` と `#[status(409)]` を付けた `SoldOut`。4xx は「想定内の結果」としてログに書かれない（PHP 版で `ShouldntReport` を付けたのと同じ結果）
- `db::transaction` が受け取るクロージャは `AsyncFnOnce`（1 回だけ呼ばれる）なので、取り込んだ値を中で移動してもよい。デッドロック時に再実行する `transaction_with_attempts` は `Clone` も要求する
- 入力エラーの 422 は、メッセージの文言まで PHP 版と同じだった（required、email、max_length）
- Rust 版の JSON は `/` をエスケープしない（PHP 版は `\/`）
- 人気イベントに 150 件を 16 並列で送り、201 が 100 件・409 が 50 件・定員超過 0 件
- 同じ email の重複は、ハンドラーで `match` に `if db::is_unique_violation(&error)` のガードを付けて見分け、`invalid!(email => "The email has already been taken.")` で 422 にした。PHP 版の「UniqueConstraintViolationException を捕まえて ValidationException を投げる」と同じ形の JSON になり、ログにも書かれない。重複時はトランザクションごとロールバックされる

## Rust 版（キュー）

- ジョブは src/jobs/send_ticket_mail.rs の `SendTicketMail { ticket: Ticket }`。モデルをフィールドに持たせると、積むときは主キーだけ保存し、ワーカーが実行前に引き直す（PHP 版の SerializesModels と同じ動きで、SELECT も 1 回）。`#[job]` を付けた impl は自動で登録される（ただし `mod` を宣言したモジュールの中だけ）
- ジョブは reserve_ticket のトランザクションの中で `dispatch()` する。Laravel Rust は、トランザクション中に積んだジョブをコミットまで待たせ、ロールバックなら捨てる。PHP 版の `afterCommit()` と同じ意味で、何も指定しなくてよい
- メールは `#[derive(Mailable)]` と `#[mail(subject = "Your ticket", text = "mail.ticket-issued")]` のテキストだけのメール。本文は resources/views/mail/ticket-issued.html（MiniJinja）で、PHP 版の Blade と同じ中身。ジョブの中では `mail::to(..).send(..)` で同期的に送る（`mail::queue` は積む時点で本文を作るので、PHP 版と処理の流れが変わる）
- payload は JSON で 158 バイト（`{"ticket":502}` と主キーだけ）。PHP 版は PHP のシリアライズ形式で 712 バイト
- log メーラーの出力先が違う。Rust 版は tracing の構造化ログ 1 行で標準エラー出力（雛形の `LOG_CHANNEL=stderr`）、PHP 版は storage/logs/laravel.log（メールのヘッダーと本文を複数行）。キューの計測でログの書き込みの重さが変わるので、Laravel Cloud でのログの出力先を両方そろえて記録する
- 成功時だけ積まれ、重複・満席・入力エラーでは積まれないことを確認。`queue:work --stop-when-empty` で 1 件処理して、メールがログに出た（デバッグビルドで 5.2ms）

## Rust 版（QR）

- QR は qrcode 0.15.0 と image 0.25.10。どちらも使う feature だけにした（qrcode は `std` と `image`、image は `png`）。プランの「`cargo add` で最新版」どおり Cargo.lock で固定
- PNG のバイト列は、`Vec<u8>` に `.with_header("content-type", "image/png")` を付けて返せた。プランで心配していた「生のバイト列の返し方」は問題なく、`File::new(...)` に逃げる必要はなかった
- チケットはルートモデルバインディング `{ticket:code}`（code は Uuid 型）で引く。UUID として読めない文字列や存在しない code は 404 `{"message":"Not Found"}`
- 描き方は PHP 版（endroid）と同じ計算にした。1 モジュール = floor(280 / モジュール数) px、300×300 の白い画像の中央に置く。シードのコードでも英字入りの UUID でも、QR の位置と大きさは PHP 版と一致した（25×25・11px・余白 12px / 29×29・9px・余白 19px）。ただしデータ部分のモジュールは 625 個中 116 個違った。ライブラリごとにマスクパターンなどの選び方が違うためと考えられる。どちらもデコードして中身を照合するツールがないので、読み取れるかは未確認
- PNG は Rust 版が 8bit グレースケールで 2,128 バイト（シードのコード）、PHP 版は 16 色パレット（bits=1）で 463 バイト。QR の計測では、レスポンスのサイズが約 4.6 倍違うことも結果に含まれる
- このコミットでは、QR の生成を async ハンドラーの中でそのまま行う（`spawn_blocking` に逃がさない版）。デバッグビルドのローカルで 1 枚 16ms 前後（参考値。PHP は artisan serve で 30ms、Octane で 11ms）
- `spawn_blocking` に逃がす版を足し、環境変数 `QR_SPAWN_BLOCKING`（既定値 false）で切り替えるようにした。URL は同じなので PHP 版と API はそろったまま、Laravel Cloud では環境変数を変えて再起動するだけで両方を測れる。設定は src/config/bench.rs の `Bench` セクション（`#[derive(Section)]`、`#[env("QR_SPAWN_BLOCKING", default = false)]`）で、ハンドラーは `Section<Bench>` で受け取る
- Tokio の `tokio::task::spawn_blocking` ではなく、Laravel Rust の `laravel::task::spawn_blocking` を使った。アプリのコンテキストとトレースのスパンを引き継ぐ以外は同じ
- 両方のモードで同じ PNG（MD5 一致）が返ることを確認した

## Rust 版（計測用エンドポイント）

- ガードは `#[middleware]` の `ensure_bench_token`。ミドルウェアもハンドラーと同じく `Section<Bench>` を引数で受け取れる。`BENCH_TOKEN` は Bench セクションの `Option<String>` で、未設定か空なら None → 404、`X-Bench-Token` と一致しなければ 403。比較は `subtle` クレートの `ct_eq`（一定時間の比較。PHP 版の `hash_equals` に当たる。Laravel Rust も内部で同じクレートを使っているが、公開されたヘルパーはなかった）
- ハンドラーは同梱スキルの「CRUD の動詞に合わない操作はサブリソースにする」に従い、`bench_resets::store`（POST /bench/reset）、`bench_jobs::store`（POST /bench/enqueue）、`bench_jobs::index`（GET /bench/queue）にした。PHP 版は BenchController の reset / enqueue / queue
- reset は `db::default_connection()?.schema().without_foreign_key_constraints(..)` の中で 6 つのテーブル（tickets、events、jobs、job_batches、job_batch_jobs、failed_jobs）を TRUNCATE し、`seed_bench_data()` を呼ぶ。1 つの接続の上で行うので、接続プールでも外部キーのチェックを外した状態が保たれる
- enqueue は `queue::bulk(jobs)`。database ドライバーは 500 行ずつ INSERT する（PHP 版は 1,000 件ずつにした）
- `#[middleware]` は関数名と同じ名前の struct を生成するので、同じ名前のモジュール（ファイル）にすると E0255 になる。モジュールは bench_token.rs にした
- 403 の本文、入力エラーの 422 の文言、件数、reset でジョブが消えることまで PHP 版と同じだった。**契約テストが Rust 版でも 10 / 10 PASS**（プランのステップ 4 の完了条件の片方）
- ローカルの参考値：enqueue 10,000 件は Rust 版（デバッグビルド）0.8 秒、PHP 版（artisan serve）2.0 秒。Rust 版のワーカー（`--concurrency=4`、デバッグビルド）で 1,000 件の消化は 5 秒、失敗 0

## Rust 版（テスト）

- テストは rust/tests/reserve_ticket.rs の 3 本で、名前は PHP 版とそろえた（test_rejects_when_sold_out / test_rejects_duplicate_email / test_dispatches_mail_job_on_success）。中身も PHP 版と同じ観点（409 と exact JSON、422 と exact JSON とロールバック、ジョブが 1 件で中身が作られたチケット）
- 3 本とも 1 回で通った。`queue::fake()` は「トランザクションのコミット後にだけ記録する」とドキュメントにあるが、テストを包むトランザクションの中でも記録された（PHP 版と同じく、テスト用のトランザクションは数えない）
- reserve_ticket から定員の条件・ジョブの dispatch・重複の 422 への変換をそれぞれ外すと、対応するテストが落ちることを確認した
- テストは並列に走り、`refresh_database` がテストごとに DB のコピー（ticket_rust_test_1〜3）を使う。`cargo test` 全体（5 本）は、ビルド済みなら 2 秒
- **プランのステップ 4 の完了条件（`cargo test` が通る、contract_test.sh で PHP と同じ結果）をすべて満たした**

## k6

- k6 v2.4.0 では、変数は `-e NAME=value` で渡せる。`k6 run` はシェルの環境変数も `__ENV` に入れる（`--include-system-env-vars` の既定が true）が、`k6 inspect` は既定で入れないので、inspect で確かめるときは `--include-system-env-vars` を付ける（最初は inspect の結果から「入らない」と誤解していた。2026-12-05 に `k6 run` で確かめて訂正）
- 01_read と 03_qr は ramping-arrival-rate。記録用の表の「p95 が 500ms を超える直前のリクエスト数」を、時系列の生データなしで読めるように、各リクエストに「その時点の目標レート」を丸めたタグ `rate_bucket` を付け、帯ごとに常に通るしきい値（`p(95)>=0`）を置いた。k6 はしきい値のあるタグ付きのサブメトリクスだけをサマリーに出すため
- 02_rush は、201 / 409 / それ以外を Counter で数え、`tickets_created` が 100 件ちょうどでなければしきい値で失敗する。終了後に人気イベントの残席をログに出す
- どのシナリオも、`BENCH_TOKEN` を渡すと `setup()` で /api/bench/reset を呼ぶ
- ローカルで PHP 版（Octane、ワーカー 4）と Rust 版（デバッグビルド）に、時間とレートを小さくして 3 シナリオを流し、results/local/ にサマリー JSON が出ることを確認した。殺到はどちらも 201 が 100 件・409 が 400 件・それ以外 0 件、残席 0、check_capacity 0 行（**プランのステップ 5 の完了条件**）

## キューの計測（scripts/queue_bench.sh）

- reset → enqueue → 1 秒ごとに /api/bench/queue を見て、pending が 0 になるまでの秒数を出す。ワーカーは enqueue の途中から処理を始めるので、「enqueue の時間」「enqueue 後から 0 まで」「enqueue 開始から 0 まで（total）」の 3 つを出し、記録用の表には total を載せる。`OUT=results/queue-<構成>.json` で結果を JSON にも保存する
- /api/bench/queue は jobs テーブルの件数だけを返すので、失敗したジョブ（failed_jobs に移る）も「処理済み」に数えてしまう。計測のあと、ワーカーのログか DB で失敗が 0 件であることを確かめる
- pending が 30 秒減らなければ「ワーカーが動いていないかも」と警告し、TIMEOUT（既定 1800 秒）で打ち切る
- **macOS の bash 3.2 の落とし穴**：`set -u` のもとで `"...（pending=$pending）"` と書くと、全角の「）」のバイトまで変数名の一部として読まれ、`pending�: unbound variable` で落ちた。変数の直後に全角文字が来るときは `${pending}` と囲む
- ワーカーの並行数のそろえ方に注意。PHP の `queue:work` は 1 プロセスで 1 件ずつ処理するので、並行数 N にするにはプロセスを N 個起動する。Rust は 1 プロセスで `queue:work --concurrency=N`。Laravel Cloud で「同じ並行数」にするときは、この違いを踏まえて設定し、設定内容を記録する
- ローカルで、Rust 版（デバッグビルド、`--concurrency=4`）と PHP 版（`queue:work` 1 プロセス）に流して動くことを確認した（数値は記録しない）

## デプロイの準備

- Laravel Cloud の Rust アプリのビルドは `cargo build --release` と `npm ci && npm run build`、デプロイコマンドは `<バイナリ名> migrate --force`（Laravel Rust の docs/deployment.md）。このプロジェクトのバイナリ名はパッケージ名の `rust`
- ローカル（Apple M1）での参考値：Rust のリリースビルドは依存クレートを含めて 5 分 52 秒、バイナリは 36.8MB（strip なし）。Rust 版のフロントエンド（Inertia + React）は `npm ci && npm run build` で 27 秒
- PHP 版は雛形を `--no-node` で作ったため package-lock.json がなく、`npm ci` が失敗した（ロックファイル必須）。トップページの welcome ビューが `@vite` を使うので、Cloud でもフロントエンドのビルドが要る。`npm install` で package-lock.json を作ってコミットし、`npm ci && npm run build`（7 秒）が通ることを確認した。Rust 版と同じく、どちらもフロントエンドをビルドする条件にそろえる
- Laravel Cloud はすべての通信を Cloudflare のエッジに通し、拡張子でキャッシュするファイルがある（調査した公式ドキュメントによる）。QR の URL は `.png` で終わるので、エッジでキャッシュされると「毎回生成」の計測にならない。PHP 版は Laravel 標準の `Cache-Control: no-cache, private` が付くが、Rust 版の QR には Cache-Control がなかった。両方の QR に `Cache-Control: no-store` を明示的に付けた（PHP 版は Symfony が `private` を足して `no-store, private`）。JSON の API は、PHP 版だけ `no-cache, private` が付き、Rust 版は付かない。拡張子のない URL は既定ではキャッシュされないはずなので、デプロイ後に `cf-cache-status` で確かめる
- Laravel Cloud の WAF（Cloudflare の OWASP ルール）は、ライブラリの既定の User-Agent を弾くことがあると公式ドキュメントにある。k6 の 3 シナリオ（`userAgent` オプション）と、curl を使う contract_test.sh・queue_bench.sh（`-A`）に、`ticket-bench-k6/1.0` / `ticket-bench-scripts/1.0` で始まる User-Agent を付けた

## Laravel Cloud の調査（2026-12-05）と決めたこと

公式ドキュメント（https://laravel.com/cloud/docs ）を読んで分かった、プランの前提との食い違いと、利用者が決めたこと。手順は docs/DEPLOY.md。

- 1 vCPU / 4GB は Pro クラス（`pro.m-1vcpu-4gb`）で、Growth プラン以上が必要。Starter は Flex（最大 1 vCPU / 2GB）だけで、スケールなし・Worker cluster なし。MySQL も 4GB は `mysql-pro-4gb`（Growth 以上）。→ **Growth で Pro 4GB にする**（利用者の判断）。Pro は休止しないので、プランの「DB の scale to zero を切る」は不要になり、シナリオ 5（休止からの起動）は一時的に Flex に切り替えて測る
- CLI は「リポジトリ＋ルートディレクトリ」でアプリを見分けるので、同じ `php/` から 2 つのアプリを作れるかは分からない（ダッシュボードでの可否は未記載）。→ **まず 2 アプリをダッシュボードで試し、だめなら 1 アプリに環境を 2 つ作る**（利用者の判断）。どちらでも DB は `ticket_php_fpm` と `ticket_php_octane` に分ける（共有すると、計測していない側のワーカーが計測中のジョブを取る）
- キューワーカーの並行数は **4**（利用者の判断）。PHP は Queue workers を 4 プロセス、Rust は Custom worker で `rust queue:work --concurrency=4` を 1 プロセス（組み込みの Queue workers は並行数を指定できない）
- PHP は新しい環境の既定が 8.6 なので、8.5 を明示的に選ぶ
- Rust アプリには `DATABASE_URL` だけが入り、`DB_CONNECTION` は入らない（予想どおり。手で `mysql` を設定する）
- Cloud は Rust に `LOG_CHANNEL=laravel-cloud-socket` を入れる。PHP の既定は未記載。ログの書き込みの条件をそろえるため、両方 `LOG_CHANNEL=stderr` にする。さらに、PHP の log メーラーは debug レベルで書く（ローカルの laravel.log でも `local.DEBUG`）ので、Cloud の既定の `LOG_LEVEL=info` ではメールがログに出ない。Rust は info で書くので出る。PHP だけ `LOG_LEVEL=debug` にして、両方ともメールをログに書く条件にそろえる
- Octane の既定のワーカー数は FPM の 3 分の 1（4GB で FPM 約 136、Octane 約 45。私の計算）。Rust の DB 接続プールの既定は 10。どれもフレームワーク（と Cloud）の既定のまま変えずに記録する
- Growth の Basic rate limiting（有効にすると 1 IP あたり毎分 100）と Under Attack Mode は、計測では必ずオフにする

## Laravel Cloud へのデプロイ（2026-12-05）

- 3 環境（ticket-rust、ticket-php-fpm、ticket-php-octane）を東京リージョンに作り、すべて `/api/health` が 200、契約テスト 10 / 10 PASS、`cf-cache-status: BYPASS`。**プランのステップ 6 の完了条件を満たした**。MySQL は `ticket_bench`（Laravel MySQL 8.4、Pro 4 GiB・1 vCPU、作成画面の表示で $56.60/月）
- Rust：ビルドのログに `Using Rust 1.100.1 from rust-toolchain.toml`。モノレポのサブディレクトリの `rust-toolchain.toml` も読まれた。最初のデプロイは cargo のリリースビルドが 1 分 02 秒（ビルドコマンド全体 76 秒、アップロード 20.5 秒、デプロイ全体 2 分 46 秒）。2 回目は依存クレートのキャッシュでビルド 16 秒・全体 1 分 16 秒。ローカルの M1（5 分 52 秒）よりかなり速い。Cloud のビルドは `release profile [optimized + debuginfo]` で、ローカルと違いデバッグ情報が入る
- Rust の最初のデプロイは、DB と `DB_CONNECTION` を設定する前だったので、`/api/events` が `database connection 'postgres' isn't defined` の 500 になった（予想どおり。設定後は解消）
- Cloud 上の Rust 版の JSON には `cache-control: no-cache, private` が付いていた（ローカルでは付かない。Cloud 側で足している）
- PHP-FPM：ダッシュボードで作ったワーカーが `type: custom`、コマンド `php artisan` だけで登録され、コマンドの一覧を出して終了→再起動を繰り返してジョブが処理されなかった。CLI の `cloud background-process:update` で `php artisan queue:work`（4 プロセス）に直した。組み込みの worker 型は `--sleep` の既定が 10 秒（Laravel は 3 秒）なので、3 環境とも Custom worker で各フレームワークの既定のオプションにそろえた
- PHP のビルドコマンド：Cloud が最初に入れるのは `composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader`。DEPLOY.md の最初の版の `composer install --no-dev` ではオートローダーの最適化が抜けていたので、FPM も Octane も Cloud の既定に `php artisan optimize` を足したコマンドにそろえた（ビルドのログに `Generating optimized autoload files` と `Caching framework bootstrap, configuration, and metadata`）
- ticket-php-octane は CLI だけで作った。CLI の `application:create --root-directory=php` で、同じリポジトリ・同じルートディレクトリの 2 つ目のアプリを作れた。Flex から Pro にするには、先に休止（scale to zero）をオフにする必要があった（`Size: The selected size cannot be used in combination with hibernation`）。ログに `FrankenPHP started` が出て、Octane で動いていることを確かめた
- `LOG_CHANNEL=stderr` は Cloud が入れる `laravel-cloud-socket` の上書きになる（ダッシュボードで「You are overwriting 1 injected variable」と出る）が、標準エラー出力も Cloud の Logs に集まる。Rust のメールは info レベルの構造化ログ 1 件、PHP は debug レベルで、Logs に件名や本文が出ることを確かめた
- 環境の設定にリクエストのタイムアウト 20 秒がある（3 環境とも既定値）。Firewall の既定では Block path と Browser integrity check が有効、Rate limiting と Under Attack Mode は無効（3 環境とも同じ）
- 自宅（東京リージョンまで）から `/api/health` を同じ接続で 2 回送ると、2 回目は 0.063 秒。1 回目は TLS の接続確立に 0.77 秒かかる。k6 は接続を使い回すので、計測では主に 2 回目の値が効く
- Claude Code から `cloud deploy` を実行すると、最初は Claude Code の安全確認（auto モードの判定）で止められた。利用者の判断で、コミットしないローカルの設定 `.claude/settings.local.json` に `Bash(cloud deploy *)` の許可を足した（単独の `cloud deploy ...` にだけ当てはまる）

## 計測：自宅からの k6 が遮断され、東京の EC2 に切り替えた（2026-12-05）

- 最初は自宅から ticket-rust に `scripts/measure.sh` を流した。読み取り（毎秒 50→2,000）の途中、**毎秒 450〜500 件あたりから、自宅から Laravel Cloud の入口への接続がほぼすべて `dial: i/o timeout`** になった（失敗 29,520 件）。アプリに届くリクエストは毎分 約 26,000 件から 681 件に落ち、アプリの CPU は 8% 前後、DB は 6% 以下で余裕があった。入口の IP はアプリと cloud.laravel.com で同じなので、同じ時間に cloud CLI も使えなくなり、殺到の準備（reset）と定員の確認が失敗した。QR も開始直後から 32% が失敗した。これらの結果は無効として results/local/home-blocked/ に移した（コミットしない）
- 切り分け：新しい接続で 1 秒ごとに 4 つの宛先（アプリ、cloud.laravel.com、別の IP の Cloudflare のサイト、Google）を確かめながら、毎秒 300→700 件を 3 分流した
  - 負荷をかける前から、入口の 2 つだけ約半分が失敗していた（最初の遮断が残っていた）。ほかの 2 つは全部成功
  - 負荷中は、入口の 2 つがほぼ全部失敗した。ほかの 2 つも周期的に約 3 割失敗した（k6 が大量に接続をやり直したことで、手元の Mac かルーターが一時的に詰まったとみられる。負荷が終わるとすぐ戻った）
  - 負荷が終わったあとは、入口の 2 つだけが失敗し続けた。入口の IP に ping は届くが、TCP の 443 番は応答しない
  - 自宅の回線は IPv4 over IPv6 ではなく、ルーターの次はすぐインターネットだった（「IPv4 over IPv6 の接続数の上限」という仮説は外れ）
  - 負荷を止めてから 30 分前後で回復した（最初の 15 分は毎秒の確認を続けていたので、それで長引いた可能性もある）
- 結論：**Laravel Cloud の入口（Cloudflare）の DDoS 対策が、自宅の IP からの TCP 接続を止めた**とみている。cloud.laravel.com まで止まったので、環境ごとの設定（Basic rate limiting はオフのまま。オンにすると 1 IP あたり毎分 100 件、遮断は 5 分）ではない。公式ドキュメントには、負荷試験のやり方や IP を許可する方法の記載がない
- 判断（利用者）：アプリは Laravel Cloud に置いたまま、**k6 を東京リージョンの EC2 から流す**。比べた案は、Grafana Cloud k6（Laravel の公式ブログで毎秒 17,935 件を流した方法。ただし今回の VU 数では 1 台から流れる可能性が高く、結果の保存方法を作り直す必要があり、トークンを外部に渡すことになる）と、デプロイ先ごと AWS に移す案（入口がなくなるが、作業が大きく、「Laravel Cloud で比べる」という前提が変わる）
- EC2（c7g.xlarge、4 vCPU / 8 GB、Ubuntu 24.04、k6 v2.4.0）からアプリまでは、接続 2〜3 ms、1 リクエスト 約 50 ms。毎秒 300→2,000 件を 3 分流しても遮断されず、失敗 0 件だった。k6 のマシンの CPU は計測中ずっと 30% 未満で、負荷をかける側は詰まっていない
- macOS の rsync（openrsync）で `-e "ssh -i ..."` を付けてディレクトリを送ると、終了コード 0 を返したのにリモートに何も届かず、手元に `ubuntu@<IP>icket-bench` という名前のディレクトリができた（`:t` が落ちてローカルのパスとして扱われた）。`tar czf - ... | ssh ... 'tar xzf -'` で送った

## シナリオ 5：休止からの起動（2026-12-05）

- 休止（scale to zero）できるのは Flex のコンピュートだけ（公式ドキュメント）。3 構成とも `cloud instance:update --size=flex-2gb --scale-to-zero=1` で「1 分リクエストがなければ休止」にし、再デプロイした（休止の設定は再デプロイで反映される）。待ち時間の最小は 1 分で受け付けられた。インスタンスの JSON では `hibernationTimeout: 1` になり、環境の `usesHibernation` が true になった
- 休止中かどうかは、環境の `status` では分からなかった（休止中も `running`）。`cloud environment:metrics` の `replicaCount` が 0 になるので、これで判定した（デプロイの約 1 分後に 0 になった）
- 3 構成ともスケジューラーは無効で、定期実行のコマンドもないので、勝手に起きることはない。キューのワーカーはアプリのインスタンスの上で動いているので、アプリと一緒に止まる（キューに積まれたジョブでは起きない、と公式ドキュメントにある）
- 自宅から送ると、入口（Cloudflare）までの TLS の接続確立だけで 0.71〜1.69 秒かかり、ぶれが大きかった。そのため `scripts/startup_bench.sh` は「TLS が終わってから最初のバイトまで」で cold と warm を比べる。最初は TTFB の差で出していたが、TLS のぶれが混ざるので変えた（どちらで計算しても順番と桁は同じ）
- 結果（3 回の中央値）：Rust 0.19 秒、Octane 0.67 秒、FPM 0.82 秒。公式ドキュメントの「新しい Flex は 500ms 未満で起きる」に、Rust だけが収まった

## 記録用の表の残り（2026-12-05）

- ビルド時間は `cloud deployment:logs <ID> --json` の `build.steps[].durationMs`（git.clone、image.prep、ビルドコマンド、image.cleanup、image.upload）から取れた。デプロイ物のサイズはログに出ないので、手元で同じビルドをして測った概算にした（results/README.md）
- **Laravel Cloud は main へのプッシュで 3 環境とも自動でデプロイする**（push to deploy）。PR をマージするたびに、コードの変更がなくても 3 環境が再デプロイされていた（PR #5・#6・#7 のマージの 3〜7 秒後に、3 環境のデプロイが始まっている。deployment:list の `trigger` は null で、理由は記録されていなかった）。計測の時間帯には自動のデプロイが入っていないことを、デプロイの開始・終了の時刻で確かめた。計測中に PR をマージしないこと
- 実装にかかった時間は、コミットの author date から出した目安。履歴を書き換えたとき（地域名の削除）に committer date は変わったが、author date は元の順番のまま残っていた
