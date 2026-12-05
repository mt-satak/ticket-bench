# Laravel Cloud へのデプロイと計測の手順

docs/PLAN.md の「Laravel Cloud へのデプロイと計測」を、2026 年 12 月 5 日時点の Laravel Cloud の公式ドキュメント（https://laravel.com/cloud/docs ）に合わせて具体化した手順書です。プランから変えた点は、末尾の「プランから変えた点」にまとめています。

アカウント作成・支出上限・アプリと DB の作成・シークレットの設定は人が行います（CLAUDE.md）。Claude Code は、人が `cloud auth` で認証したあとの Cloud CLI の操作と、確認・計測のスクリプトの実行を手伝います。

## 0. 構成

| アプリ | ルートディレクトリ | ランタイム | コンピュート | DB | キューワーカー |
| --- | --- | --- | --- | --- | --- |
| ticket-php-fpm | `php` | PHP 8.5（PHP-FPM + Nginx） | `pro.m-1vcpu-4gb` × 1 | `ticket_php_fpm` | Custom worker、`php artisan queue:work` を 4 プロセス |
| ticket-php-octane | `php` | PHP 8.5（Octane + FrankenPHP） | `pro.m-1vcpu-4gb` × 1 | `ticket_php_octane` | Custom worker、`php artisan queue:work` を 4 プロセス |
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
| MySQL `mysql-pro-4gb` × 1 | 約 $0.078 / 時間（東京の月額上限 $56.60。作成画面の表示） | 約 $3.7 | 約 $57 |
| 通信量 | Pro 1 台あたり月 100GB まで込み | 計測で 1 台あたり 2GB 程度の見込みで、追加料金はほぼなし | — |
| 使用量の合計 | | **約 $11** | **約 $160** |
| Growth プランの月額 | $20 / 月 | $20 | $20 |

- Growth の月額が支出上限に含まれるかは確かめていない。含まれる前提でも、2 日分の使用量に十分な余裕がある
- 計測の途中で上限に達してアプリが止まると、計測をやり直すことになるので、ぎりぎりの値は避けた
- 消し忘れても $50 で止まるので、約 $180 まで膨らむのを防げる

## 2. MySQL

1. **Resources → Databases** の **New database cluster** でクラスタを作る

   | 項目 | 設定 |
   | --- | --- |
   | Name | `ticket_bench` |
   | Type | **Laravel MySQL 8.4**（最初から選べる。アップグレードは不要だった） |
   | Region | **Asia Pacific (Tokyo)**（既定は US East なので必ず変える） |
   | Configuration | プリセット（Dev / Prod / Scale）は使わず **Custom configuration** を開く |

2. **Custom configuration**（Database cluster configuration）

   | 項目 | 設定 | 理由 |
   | --- | --- | --- |
   | Compute | **Pro 4 GiB · 1 vCPU** | `mysql-pro-4gb` |
   | Scale to zero | オフ | 計測中に眠らせない |
   | Storage | 5 GiB | 計測のデータは数 MB |
   | Automatically upsize | オフ | |
   | Enable public endpoint | **オン** | 手元から `scripts/check_capacity.sql` を流すため。計測が終わったらオフにするか、クラスタごと削除する |
   | Maintenance window | **Set time：Monday 9:00PM - 9:30PM UTC**（日本時間 火曜 6:00〜6:30） | 週末の計測とぶつけない |
   | Backups | Daily backups、保持 **1 day** | 計測用の偽データなので最小 |

   作成画面の料金の表示は **$56.60/月**（＋バックアップ $0.12/GiB・月）だった
3. クラスタの **Databases → New database** で、データベースを 3 つ作る：`ticket_rust`、`ticket_php_fpm`、`ticket_php_octane`（名前を入れるだけ。サイズなどは聞かれない）
   - クラスタを作ると `production` というデータベースが自動でできるが、使わない
   - PHP の 2 アプリで DB を分けるのは、共有すると、計測していない側のアプリのキューワーカーが、計測中のジョブを横取りするため

## 3. アプリ

どのアプリも、GitHub の `mt-satak/ticket-bench`、`main` ブランチから作ります。モノレポとして検出されると、「Application directory」の画面で `/php`（Laravel PHP）と `/rust`（Laravel Rust）が出るので、どちらかを選びます。

ダッシュボードでの流れと、設定の場所は次のとおりです。

| 設定 | 場所 |
| --- | --- |
| アプリ名・リージョン・Entrypoint | 作成時の「Create your application」。リージョンは **Asia Pacific (Tokyo)** |
| 作成時のリソースの追加 | 「Add resources」では **Database・Cache・WebSockets をすべて外す**（DB はあとで既存のクラスタのものを付ける。Cache を付けると Rust のデプロイ前チェックで失敗する） |
| PHP のバージョン・環境変数 | 上部タブ **Settings → Environment → General** |
| Build commands・Deploy commands | **Settings → Environment → Deployments** |
| コンピュート・休止・ワーカー | キャンバスの **App cluster** → General（Compute、Scale to zero、Scheduler、Background processes） |
| オートスケール | App cluster → **Autoscaling**（トグルをオフ＝1 台に固定） |
| Octane（PHP）／Inertia SSR（Rust） | App cluster → **Advanced** |
| DB の付け外し | キャンバスで DB を追加し、クラスタ `ticket_bench` のデータベースを選ぶ |
| エッジのキャッシュ・ファイアウォール | キャンバスの **Edge network** → Cache / Firewall |

設定を変えると画面の下に「pending changes」が出るので、最後に **Deploy** を押して反映します。同じ作業は Cloud CLI でもできます（末尾の付録。ticket-php-octane は CLI で作った）。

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
8. **Edge network → Cache** で **Bypass cache** をオンにする。ヘルスチェックを設定する欄はなかった（App cluster の Advanced には Inertia SSR の切り替えだけ。オフのまま）
9. デプロイする。ビルドのログに **`Using Rust 1.100.1 from rust-toolchain.toml`** と出て、モノレポのサブディレクトリの `rust-toolchain.toml` も読まれた。最初のビルドは cargo のリリースビルドが 1 分 02 秒（ビルドコマンド全体で 76 秒）で、15 分の制限には十分余裕がある

### 3-2. ticket-php-fpm

1. アプリを作り、ルートディレクトリに **`php`** を選ぶ
2. **Settings → Environment → General** で PHP のバージョンを **8.5** にする（新しい環境の既定は 8.6）
3. **Build commands**（Cloud が最初に入れるコマンドに `php artisan optimize` を足したもの。`--optimize-autoloader` を落とさないこと）

   ```sh
   composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader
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
8. App cluster の **Background processes → New process → Custom worker** で、次のコマンドを **プロセス数 4** で追加する

   ```sh
   php artisan queue:work
   ```

   - ダッシュボードで作ったとき、コマンドが `php artisan` だけで登録され、ワーカーがコマンドの一覧を出して終了→再起動を繰り返し、ジョブが処理されなかった。登録後に `cloud background-process:list` などでコマンドを確かめる
   - 組み込みの worker 型（Queue workers）は、`--sleep` の既定が 10 秒で Laravel の既定（3 秒）と違う。Rust と同じく Custom worker にして、各フレームワークの既定のオプションで動かす
9. **Edge network → Cache** で **Bypass cache** をオンにする
10. デプロイする

### 3-3. ticket-php-octane

ticket-php-fpm と同じ手順で、次の 2 点だけ変えます。

- データベースは `ticket_php_octane`
- App cluster の **Use Octane as runtime** をオンにする（FrankenPHP で動く）

同じリポジトリ・同じルートディレクトリ（`php`）の 2 つ目のアプリは、CLI の `cloud application:create --root-directory=php` で作れた（付録）。ダッシュボードで作れない場合も、CLI を使えばよい。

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

- **Edge network → Cache → Bypass cache** をオン（すべてのリクエストがエッジのキャッシュを通らずアプリに届く）。Respect Vary header はオフ、Purge edge cache on deploy はオンのまま
- **Edge network → Firewall**：**Rate limiting** はオフ（Growth の Basic は、有効にすると 1 IP あたり毎分 100 リクエストで制限する）、**Under Attack Mode** はオフ（JavaScript のチャレンジが出て k6 が通らなくなる）。3 環境とも既定でオフだった
- Firewall の既定で有効な Block path（`.php` で終わる URL などを弾く）と Browser integrity check はそのまま（3 環境とも同じ条件）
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

**2026-12-05 の結果**：3 環境とも `/api/health` が 200、契約テスト 10 / 10 PASS、QR と JSON の `cf-cache-status` は `BYPASS`、100 件のジョブを数秒で処理（ステップ 6 の完了条件を満たした）。

各環境の URL は公開リポジトリには載せない（外から重い API を叩かれると計測に雑音が混ざるため）。ダッシュボードか `cloud application:list` で確かめる。

## 7. 計測（ステップ 7）

詳しいコマンドは k6/README.md にあります。結果は `scripts/measure.sh` が `results/<シナリオ>-<構成>.json` に保存します（構成：`php-fpm`、`php-octane`、`rust`、`rust-blocking`。QR を毎秒 2,000 件まで上げた追加の計測は `rust-2000`、`rust-blocking-2000`）。

**k6 は東京リージョンの EC2 から流す。** 自宅から流すと、毎秒 500 件前後で Laravel Cloud の入口（Cloudflare）に自宅の IP が遮断され、30 分ほど cloud CLI やダッシュボードにもつながらなくなった（経緯は NOTES.md「計測：自宅からの k6 が遮断され…」）。

### 7-0. k6 用の EC2（AWS のアカウントと aws CLI の認証は人が行う）

すべてのリソースに `Project=ticket-bench` のタグを付け、計測が終わったら削除する。

```sh
export AWS_PROFILE=<個人のプロファイル> AWS_REGION=ap-northeast-1
# キーペア（秘密鍵は ~/.ssh に置き、リポジトリには入れない）
aws ec2 create-key-pair --key-name ticket-bench-k6 --key-type ed25519 \
  --tag-specifications 'ResourceType=key-pair,Tags=[{Key=Project,Value=ticket-bench}]' \
  --query KeyMaterial --output text > ~/.ssh/ticket-bench-k6.pem && chmod 600 ~/.ssh/ticket-bench-k6.pem
# セキュリティグループ（SSH は自宅の IPv4 からだけ）
aws ec2 create-security-group --group-name ticket-bench-k6 --description "ticket-bench k6" --vpc-id <デフォルト VPC>
aws ec2 authorize-security-group-ingress --group-id <SG> --protocol tcp --port 22 --cidr <自宅の IPv4>/32
# EC2：c7g.xlarge（4 vCPU / 8 GB）、Ubuntu 24.04 arm64、gp3 16 GB
aws ec2 run-instances --instance-type c7g.xlarge --key-name ticket-bench-k6 --security-group-ids <SG> \
  --image-id "$(aws ssm get-parameter --name /aws/service/canonical/ubuntu/server/24.04/stable/current/arm64/hvm/ebs-gp3/ami-id --query Parameter.Value --output text)" \
  --associate-public-ip-address --metadata-options HttpTokens=required \
  --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=16,VolumeType=gp3,DeleteOnTermination=true}' \
  --tag-specifications 'ResourceType=instance,Tags=[{Key=Name,Value=ticket-bench-k6},{Key=Project,Value=ticket-bench}]'
```

EC2 には、手元と同じ版の k6（GitHub の Releases の `k6-v2.4.0-linux-arm64.tar.gz`、チェックサムを照合）と jq を入れ、`k6/` と `scripts/` だけを送る（macOS の rsync はうまく送れなかったので tar を使う）。

```sh
COPYFILE_DISABLE=1 tar czf - k6 scripts | ssh -i ~/.ssh/ticket-bench-k6.pem ubuntu@<EC2> 'mkdir -p ticket-bench && tar xzf - -C ticket-bench'
```

`BENCH_TOKEN` は EC2 のディスクに保存せず、計測のたびに SSH の標準入力で渡す。EC2 には cloud CLI がないので、殺到のあとの定員の確認は手元の Mac で行う（qr と queue は最初にデータを初期化するので、その前に確認する）。

```sh
# 1. EC2 で読み取りと殺到（SSH が切れても止まらないように setsid で切り離す）
ssh ... "read -r BENCH_TOKEN; export BENCH_TOKEN; cd ticket-bench; ulimit -n 65535; \
  nohup setsid scripts/measure.sh rust <URL> ticket_rust read rush > measure.log 2>&1 < /dev/null &" < ~/.ticket-bench-token
# 2. 手元の Mac で定員の確認（0 行なら OK）
scripts/cloud_check_capacity.sh ticket_rust > results/capacity-rust.txt
# 3. EC2 で QR とキュー（1 と同じ形で、シナリオを qr queue にする）
# 4. 結果を手元に持ってくる
ssh ... 'cd ticket-bench && tar czf - results/*-rust.*' | tar xzf -
```

### 7-1. 進め方

1. 計測は 1 アプリずつ行う。ほかのアプリはそのまま置いておく（ワーカーは空のキューを待つだけ）
2. 応答時間には、EC2 から入口（Cloudflare とプロキシ）を通るぶん（数十 ms）が含まれる。3 構成とも同じ条件
3. シナリオごとの手順
   - **1. 読み取り**：`k6/01_read.js`
   - **2. 申し込み殺到**：`k6/02_rush.js`。201 がちょうど 100 件でなければ k6 が失敗する。DB に外から接続できるなら `scripts/check_capacity.sql` も流して 0 行を確かめる
   - **3. QR**：`k6/03_qr.js`。Rust は `QR_SPAWN_BLOCKING=false` と `true` の 2 回（`true` は `qr-rust-blocking.json`）。切り替えたら再デプロイする
   - **4. キュー**：`OUT=results/queue-<構成>.json scripts/queue_bench.sh "$BASE_URL" 10000`。終わったらログでジョブの失敗が 0 件か確かめる
   - **5. 起動**：Pro のコンピュートは休止できない。計測するときだけ、そのアプリを `flex-2gb` にして Scale to zero を有効にし、眠らせてから最初のリクエストの時間を測る。終わったら Pro に戻す（コンピュートのサイズが変わる点は記事に明記する）。負荷はかけないので、自宅から流してよい
     ```sh
     # Flex 2GB にして、1 分リクエストがなければ休止（設定は再デプロイで反映される）
     cloud instance:update <INSTANCE_ID> --size=flex-2gb --scale-to-zero=1 --force
     cloud deploy <アプリ> production
     # 休止（メトリクスの replicaCount が 0）を確かめてから /api/health を送る。3 回くり返す
     scripts/startup_bench.sh rust <URL> <ENV_ID> 3
     # Pro に戻す（休止を有効にしたままでは Pro のサイズにできないので、休止のオフと同じコマンドで変える）
     cloud instance:update <INSTANCE_ID> --scale-to-zero=false --size=pro.m-1vcpu-4gb --force
     cloud deploy <アプリ> production
     ```
4. 負荷時のメモリは、Cloud の **Monitoring → Metrics**（または `cloud environment:metrics`）で、各シナリオの時間帯の値を控える
5. 環境の設定にリクエストのタイムアウト **20 秒**（`timeout: 20`、3 環境とも既定値）がある。高負荷で 20 秒を超えたリクエストは Cloud 側で打ち切られるので、殺到や QR の結果を読むときに考慮する
6. Cloud の Rust のビルドは `release profile [optimized + debuginfo]` で、ローカル（`[optimized]`）と違いデバッグ情報が入る。デプロイ物のサイズを比べるときに注意する

## 8. 後片付け

計測が終わったら、3 つのアプリ（環境）と MySQL のクラスタを削除します。プランを Growth のまま残すかどうかも決めます。最後に **Billing** で請求額を確かめます。

AWS の k6 用の EC2、セキュリティグループ、キーペアも削除します（`Project=ticket-bench` のタグで探す）。手元の `~/.ssh/ticket-bench-k6.pem` も消します。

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

ticket-php-octane は、次の流れで CLI だけで作った（ID は `cloud application:get` などで確かめる）。

```sh
# アプリ（同じリポジトリ・同じルートディレクトリ php の 2 つ目も作れた）
cloud application:create --name=ticket-php-octane --repository=mt-satak/ticket-bench \
  --source-provider=github --region=ap-northeast-1 --root-directory=php

# 環境：PHP 8.5、ビルド／デプロイのコマンド、DB、エッジのキャッシュを迂回
cloud environment:update <ENV_ID> --php-version=8.5 \
  --build-command="$(printf 'composer install --no-dev --no-interaction --prefer-dist --optimize-autoloader\nnpm ci --audit false\nnpm run build\nphp artisan optimize')" \
  --deploy-command="php artisan migrate --force" \
  --database-id=<ticket_php_octane の ID（cloud database:list ticket_bench）> --cache-strategy=bypass --force

# 環境変数（トークンはファイルから標準入力で渡し、コマンドラインに出さない）
tr -d '\n' < ~/.ticket-bench-token | cloud environment:variables <ENV_ID> --action=set --key=BENCH_TOKEN --force
cloud environment:variables <ENV_ID> --action=set --key=LOG_LEVEL --value=debug --force   # ほかの変数も同じ

# App cluster：Pro にする前に休止（scale to zero）をオフにする必要がある
cloud instance:update <INSTANCE_ID> --scale-to-zero=false --size=pro.m-1vcpu-4gb \
  --scaling-type=none --min-replicas=1 --max-replicas=1 --uses-octane=true --uses-scheduler=false --force

# ワーカー
cloud background-process:create <INSTANCE_ID> --type=custom --command="php artisan queue:work" --processes=4

# デプロイ
cloud deploy ticket-php-octane production
```

## プランから変えた点

- **Starter ではなく Growth**：1 vCPU / 4GB は Pro クラスで、Starter では使えない
- **MySQL も Pro（`mysql-pro-4gb`）**。Pro は休止しないので、「DB の scale to zero を切る」作業は要らない
- **データベースを 3 つにした**（`ticket_php` を FPM 用と Octane 用に分けた）
- **ワーカーは 3 環境とも Custom worker**：組み込みの Queue workers では Rust の並行数を指定できず、PHP では `--sleep` の既定が Laravel と違う（10 秒）ため
- **シナリオ 5（起動）は一時的に Flex に切り替える**：Pro のコンピュートは休止できない
- **環境変数を足した**：Rust の `DB_CONNECTION=mysql`、両方の `LOG_CHANNEL=stderr`、PHP の `LOG_LEVEL=debug`
- **PHP 8.5 を明示的に選ぶ**：新しい環境の既定は 8.6
- **PHP のビルドに `--optimize-autoloader` と `php artisan optimize` を入れる**：本番の Laravel の標準的な最適化。FPM と Octane で同じコマンドにそろえる
- **k6 は自宅ではなく東京リージョンの EC2 から流す**：自宅からでは Laravel Cloud の入口に遮断された（プランの「アプリと同じリージョンの小さな VM から流す」案を採った）
