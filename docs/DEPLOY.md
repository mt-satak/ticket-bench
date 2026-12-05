# Laravel Cloud へのデプロイと計測の手順

docs/PLAN.md の「Laravel Cloud へのデプロイと計測」を、2026 年 12 月 5 日時点の Laravel Cloud の公式ドキュメント（https://laravel.com/cloud/docs ）に合わせて具体化した手順書です。プランから変えた点は、末尾の「プランから変えた点」にまとめています。

アカウント作成・支出上限・アプリと DB の作成・シークレットの設定は人が行います（CLAUDE.md）。Claude Code は、人が `cloud auth` で認証したあとの Cloud CLI の操作と、確認・計測のスクリプトの実行を手伝います。

## 0. 構成

| アプリ | ルートディレクトリ | ランタイム | コンピュート | DB | キューワーカー |
| --- | --- | --- | --- | --- | --- |
| ticket-php-fpm | `php` | PHP 8.5（PHP-FPM + Nginx） | `pro.m-1vcpu-4gb` × 1 | `ticket_php_fpm` | Queue workers、4 プロセス |
| ticket-php-octane | `php` | PHP 8.5（Octane + FrankenPHP） | `pro.m-1vcpu-4gb` × 1 | `ticket_php_octane` | Queue workers、4 プロセス |
| ticket-rust | `rust` | Rust（Laravel Rust） | `pro.m-1vcpu-4gb` × 1 | `ticket_rust` | Custom worker、`--concurrency=4` を 1 プロセス |

- プランは **Growth**。1 vCPU / 4GB は Pro クラスで、Starter では使えないため
- MySQL はクラスタ 1 つ（`mysql-pro-4gb`、1 vCPU / 4GB）に、データベースを 3 つ作る
- 3 つとも同じリージョンに置く。自宅から k6 を流すなら、遅延の小さい **東京（ap-northeast-1）** を推奨
- Pro のコンピュートと MySQL は休止（scale to zero）しない。計測中に勝手に眠ることはない
- ワーカーはアプリと同じコンピュート（1 vCPU）で動く（Worker cluster は使わない）

## 1. アカウントと支出上限

1. Laravel Cloud にサインアップし、Organization を作る
2. プランを **Growth** にする
3. **Organization → Settings → Billing → Spending limit** で支出上限を **$50** に設定する（最低 $5）。**Stop all compute**（上限に達したらアプリ・DB を止める）も有効にする
   - 上限の 50%（$25）・80%・90%・100% で通知が来る
   - 計測の日程が延びたり、やり直しが増えたりしたら引き上げる

**$50 にした根拠**（料金表からの概算。東京の時間単価は、米国東部の秒単価に月額上限の比率をかけて見積もった。実際の単価は Billing の画面で確かめる）

| 項目 | 単価の目安 | 2 日間（48 時間）動かした場合 | 1 か月消し忘れた場合 |
| --- | --- | --- | --- |
| アプリ `pro.m-1vcpu-4gb` × 3 | 約 $0.05 / 時間・台（東京の月額上限 $34） | 約 $7 | $34 × 3 = $102 |
| MySQL `mysql-pro-4gb` × 1 | 約 $0.07 / 時間（米国東部の月額上限 $48） | 約 $3.5 | 約 $50 |
| 通信量 | Pro 1 台あたり月 100GB まで込み | 計測で 1 台あたり 2GB 程度の見込みで、追加料金はほぼなし | — |
| 使用量の合計 | | **約 $11** | **約 $150** |
| Growth プランの月額 | $20 / 月 | $20 | $20 |

- Growth の月額が支出上限に含まれるかは確かめていない。含まれる前提でも、2 日分の使用量に十分な余裕がある
- 計測の途中で上限に達してアプリが止まると、計測をやり直すことになるので、ぎりぎりの値は避けた
- 消し忘れても $50 で止まるので、約 $170 まで膨らむのを防げる

## 2. MySQL

1. **Add database** から MySQL のクラスタを作る。サイズは `mysql-pro-4gb`、リージョンはアプリと同じ
2. バージョンが **8.4** か確かめる。8.0 なら **Organization → Resources → Databases** の黄色いバナーの **Upgrade** で 8.4 にする（元に戻せない。短い停止あり）
3. クラスタの中にデータベースを 3 つ作る：`ticket_php_fpm`、`ticket_php_octane`、`ticket_rust`
   - PHP の 2 アプリで DB を分けるのは、共有すると、計測していない側のアプリのキューワーカーが、計測中のジョブを横取りするため

## 3. アプリ

どのアプリも、GitHub の `mt-satak/ticket-bench`、`main` ブランチから作ります。モノレポとして検出されると、ルートディレクトリを選ぶ画面が出ます。

### 3-1. ticket-rust

1. アプリを作り、ルートディレクトリに **`rust`** を選ぶ。`Cargo.toml` の `laravel-rust` からランタイムは Rust になる
2. **Build commands**（あらかじめ入っているものと同じはず）

   ```sh
   npm ci --audit false
   npm run build
   cargo build --release
   ```

3. **Deploy commands**

   ```sh
   /var/www/bin/rust migrate --force
   ```

   バイナリは `Cargo.toml` の `name`（`rust`）の名前で `/var/www/bin` に置かれる。シードはここでは入れず、確認のときに `/api/bench/reset` で入れる
4. App cluster のコンピュートを **`pro.m-1vcpu-4gb`**、オートスケールの方式を **None**（1 台に固定）にする
5. **Add database** でクラスタの `ticket_rust` を付ける（`DATABASE_URL` が自動で入る）
6. 環境変数（**4. 環境変数**）を設定する
7. App cluster の **Background processes → New background process → Custom worker** で、次のコマンドを **プロセス数 1** で追加する

   ```sh
   /var/www/bin/rust queue:work --concurrency=4
   ```

   組み込みの **Queue workers** は `rust queue:work` を動かすが、並行数を指定できないため Custom worker にする
8. ヘルスチェック（起動・準備）は `/up` を見る
9. デプロイする。ビルドのログで、`rust-toolchain.toml` の **1.100.1** が使われたか確かめる（モノレポのサブディレクトリにあるファイルを読むかは、ドキュメントに書かれていない）。ビルドは 15 分以内に終わる必要がある（ローカルの M1 で約 6 分）

### 3-2. ticket-php-fpm

1. アプリを作り、ルートディレクトリに **`php`** を選ぶ
2. **General Settings → Runtime** で **PHP 8.5** を選ぶ（新しい環境の既定は 8.6）
3. **Build commands**

   ```sh
   composer install --no-dev
   npm ci --audit false
   npm run build
   php artisan optimize
   ```

4. **Deploy commands**

   ```sh
   php artisan migrate --force
   ```

5. App cluster のコンピュートを **`pro.m-1vcpu-4gb`**、オートスケールを **None** にする。**Use Octane as runtime は オフ**
6. **Add database** で `ticket_php_fpm` を付ける（`DB_CONNECTION`、`DB_HOST` などが自動で入る）
7. 環境変数（**4. 環境変数**）を設定する
8. App cluster の **Background processes → New background process → Queue workers** で、**プロセス数 4** で追加する（`php artisan queue:work` が 4 つ動く）
9. デプロイする

### 3-3. ticket-php-octane

ticket-php-fpm と同じ手順で、次の 2 点だけ変えます。

- データベースは `ticket_php_octane`
- App cluster の **Use Octane as runtime** をオンにする（FrankenPHP で動く）

同じリポジトリ・同じルートディレクトリ（`php`）で 2 つ目のアプリを作れない場合は、ticket-php-fpm の中に **2 つ目の環境**（例：`octane`）を作り、その環境だけ Octane をオンにします。データベースの分け方は同じです。

## 4. 環境変数

Cloud は `APP_KEY`、`APP_ENV=production`、`APP_DEBUG=false`、`APP_URL`、DB の接続情報を自動で入れます。そのほかに次を設定します。

| 変数 | ticket-php-fpm / octane | ticket-rust | 理由 |
| --- | --- | --- | --- |
| `BENCH_TOKEN` | ランダムな値 | ランダムな値 | 計測用エンドポイントのトークン。`openssl rand -hex 24` などで作る。コミットしない |
| `DB_CONNECTION` | （自動で入る） | `mysql` | Rust には `DATABASE_URL` しか入らない。未設定だと既定の接続名 `postgres` になり、時刻の精度もずれる |
| `QUEUE_CONNECTION` | `database` | `database` | 念のため明示 |
| `MAIL_MAILER` | `log` | `log` | 確認メールは送らずログに書く |
| `LOG_CHANNEL` | `stderr` | `stderr` | 出力先を両方そろえる（Cloud は標準出力・標準エラーを Logs に集める） |
| `LOG_LEVEL` | `debug` | `info`（既定のまま） | PHP の log メーラーは debug レベルで書くので、`info` だとメールが 1 行も出ない。Rust は info で書く |
| `QR_SPAWN_BLOCKING` | — | `false` | QR を `spawn_blocking` に逃がすかどうか。計測で `true` も試す |

次の値はフレームワークの既定のまま変えず、計測結果と一緒に記録します（片方だけに調整を入れないため）。

- PHP-FPM のワーカー数（Cloud はメモリから自動で決める。4GB でおよそ 136）
- Octane のワーカー数（既定では FPM の 3 分の 1。`LARAVEL_CLOUD_OCTANE_WORKERS` で変えられる）
- Rust の DB 接続プールの上限（既定 10。`DB_MAX_CONNECTIONS` で変えられる）と、Tokio のワーカースレッド数（CPU の数）

## 5. エッジ（Cloudflare）の設定

すべての通信は Cloudflare のエッジを通ります。計測を邪魔しないよう、各アプリで次を確かめます。

- **Rate limiting** はオフ（Growth の Basic は、有効にすると 1 IP あたり毎分 100 リクエストで制限する）
- **Under Attack Mode** はオフ（JavaScript のチャレンジが出て k6 が通らなくなる）
- **Edge network** の「キャッシュを迂回する」設定があれば有効にする
- k6 とスクリプトは、`ticket-bench-k6/1.0` などの User-Agent を送る（WAF がライブラリの既定の User-Agent を弾くことがあるため。設定済み）

## 6. デプロイ後の確認（ステップ 6 の完了条件）

各アプリの URL を `BASE_URL` に入れて確かめます。

```sh
curl -s "$BASE_URL/api/health"                     # {"status":"ok"}
BENCH_TOKEN=... scripts/contract_test.sh "$BASE_URL"  # 10 / 10 PASS
```

キャッシュされていないことを、2 回目のレスポンスの `cf-cache-status` で確かめます（`HIT` なら設定を見直す）。

```sh
C=00000000-0000-4000-8000-000000000201
curl -sI "$BASE_URL/api/tickets/$C/qr.png" | grep -iE 'cf-cache-status|cache-control'
curl -sI "$BASE_URL/api/events/2"          | grep -iE 'cf-cache-status|cache-control'
```

ワーカーが動いていることを、少ない件数で確かめます。

```sh
BENCH_TOKEN=... scripts/queue_bench.sh "$BASE_URL" 100
```

デプロイの画面から、**ビルド時間** と **デプロイ物のサイズ**（記録用の表の項目）を控えます。

## 7. 計測（ステップ 7）

詳しいコマンドは k6/README.md にあります。結果は `results/<シナリオ>-<構成>.json` に保存します（構成：`php-fpm`、`php-octane`、`rust`、`rust-blocking`）。

1. 計測は 1 アプリずつ行う。ほかのアプリはそのまま置いておく（ワーカーは空のキューを待つだけ）
2. 自宅から流す場合は、回線の遅延と帯域が結果に混ざるので、「比較のための相対値」として記事に明記する
3. シナリオごとの手順
   - **1. 読み取り**：`k6/01_read.js`
   - **2. 申し込み殺到**：`k6/02_rush.js`。201 がちょうど 100 件でなければ k6 が失敗する。DB に外から接続できるなら `scripts/check_capacity.sql` も流して 0 行を確かめる
   - **3. QR**：`k6/03_qr.js`。Rust は `QR_SPAWN_BLOCKING=false` と `true` の 2 回（`true` は `qr-rust-blocking.json`）。切り替えたら再デプロイする
   - **4. キュー**：`OUT=results/queue-<構成>.json scripts/queue_bench.sh "$BASE_URL" 10000`。終わったらログでジョブの失敗が 0 件か確かめる
   - **5. 起動**：Pro のコンピュートは休止できない。計測するときだけ、そのアプリを `flex-2gb` にして Scale to zero を有効にし、眠らせてから最初のリクエストの時間を測る。終わったら Pro に戻す（コンピュートのサイズが変わる点は記事に明記する）
4. 負荷時のメモリは、Cloud の **Monitoring → Metrics**（または `cloud environment:metrics`）で、各シナリオの時間帯の値を控える

## 8. 後片付け

計測が終わったら、3 つのアプリ（環境）と MySQL のクラスタを削除します。プランを Growth のまま残すかどうかも決めます。最後に **Billing** で請求額を確かめます。

## 付録：Cloud CLI

```sh
npm install -g @laravel/cloud-cli   # Node.js 22 以上（または Homebrew：brew tap laravel/cloud-cli https://github.com/laravel/cloud-cli && brew install laravel/cloud-cli/cloud）
cloud auth                          # ブラウザで認証（ここは人が行う）
cloud repo:config                   # このリポジトリの既定のアプリと環境を決める
cloud deploy                        # デプロイ
cloud deploy:monitor                # デプロイの進み具合
cloud environment:variables         # 環境変数の確認・設定
cloud environment:logs              # ログ
cloud environment:metrics --period=1h
cloud usage                         # 使った金額
```

## プランから変えた点

- **Starter ではなく Growth**：1 vCPU / 4GB は Pro クラスで、Starter では使えない
- **MySQL も Pro（`mysql-pro-4gb`）**。Pro は休止しないので、「DB の scale to zero を切る」作業は要らない
- **データベースを 3 つにした**（`ticket_php` を FPM 用と Octane 用に分けた）
- **Rust のワーカーは Custom worker**：組み込みの Queue workers では並行数を指定できない
- **シナリオ 5（起動）は一時的に Flex に切り替える**：Pro のコンピュートは休止できない
- **環境変数を足した**：Rust の `DB_CONNECTION=mysql`、両方の `LOG_CHANNEL=stderr`、PHP の `LOG_LEVEL=debug`
- **PHP 8.5 を明示的に選ぶ**：新しい環境の既定は 8.6
