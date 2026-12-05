# k6 シナリオ

docs/PLAN.md「k6 シナリオ」のシナリオ 1〜3 です。シナリオ 4（キュー）は scripts/queue_bench.sh、シナリオ 5（起動）は手で計測します。

性能の数値は Laravel Cloud 上でだけ記録します。ローカルではスクリプトが動くことの確認だけに使い、結果は `results/local/`（gitignore 済み）に出します。

## 共通の変数

k6 の変数は `-e NAME=value` で渡します（シェルの環境変数は読まれません）。

| 変数 | 必須 | 内容 |
| --- | --- | --- |
| `BASE_URL` | ○ | 計測するアプリの URL（例：`https://ticket-rust.example.com`） |
| `BENCH_TOKEN` | | 指定すると、シナリオの前に `POST /api/bench/reset` でデータを初期化する |

結果のファイル名は `results/<シナリオ>-<構成>.json` にそろえます。構成は `php-fpm`、`php-octane`、`rust`、QR だけ `rust-blocking`（`QR_SPAWN_BLOCKING=true` で動かした Rust 版）です。

## シナリオ 1：読み取り（01_read.js）

一覧 80%・詳細 20% を、10 分かけて毎秒 50 から 2,000 リクエストまで上げます。

```sh
k6 run -e BASE_URL=$BASE_URL -e BENCH_TOKEN=$BENCH_TOKEN \
  --summary-export results/read-rust.json k6/01_read.js
```

各リクエストに「その時点の目標レート」を 50 刻みで丸めたタグ `rate_bucket` を付けているので、サマリーに帯ごとの p95 が出ます。記録用の表の「p95 が 500ms を超える直前のリクエスト数」と「毎秒 200 リクエスト時の p95」は、ここから読みます。

```sh
jq '[.metrics | to_entries[] | select(.key | startswith("http_req_duration{rate_bucket"))
     | {rate: (.key | capture("rate_bucket:(?<b>[0-9]+)").b | tonumber), p95: .value["p(95)"]}]
    | sort_by(.rate)' results/read-rust.json
```

`dropped_iterations` が出ている場合は、VU が足りず目標レートを出せていません。`-e MAX_VUS=...` を増やして流し直します。

## シナリオ 2：申し込み殺到（02_rush.js）

定員 100 の人気イベントに 500 VU が同時に申し込みます。201 がちょうど 100 件でなければ、しきい値で失敗します（終了コード 99）。

```sh
k6 run -e BASE_URL=$BASE_URL -e BENCH_TOKEN=$BENCH_TOKEN \
  --summary-export results/rush-rust.json k6/02_rush.js
```

流したあと、DB で scripts/check_capacity.sql を実行し、0 行であることを確かめます。全件が返るまでの時間は `iteration_duration` の `max` です。

## シナリオ 3：QR 生成（03_qr.js）

シードのチケットの QR を、5 分かけて毎秒 10 から 500 まで上げます。`rate_bucket` は 10 刻みです。

```sh
k6 run -e BASE_URL=$BASE_URL -e BENCH_TOKEN=$BENCH_TOKEN \
  --summary-export results/qr-rust.json k6/03_qr.js
```

## 追加：/api/health の上限（health_ceiling.js）

プランのシナリオではない追加の確認です。DB も重い処理も使わない `GET /api/health` を、3 分かけて毎秒 100 から 3,000 まで上げます（`rate_bucket` は 100 刻み、データの初期化はしない）。ほかのシナリオの上限がアプリの処理によるものか、その手前（HTTP の受け付けや Laravel Cloud の入口）によるものかを切り分けるために使いました。

```sh
k6 run -e BASE_URL=$BASE_URL --summary-export results/health-rust.json k6/health_ceiling.js
```

## ローカルでの動作確認

時間とレートを小さくして流します。

```sh
k6 run -e BASE_URL=http://127.0.0.1:8000 -e BENCH_TOKEN=local-token \
  -e START_RATE=10 -e MAX_RATE=60 -e DURATION=20s -e BUCKET=10 -e PRE_VUS=10 -e MAX_VUS=50 \
  --summary-export results/local/read-rust.json k6/01_read.js
```

| 変数 | 01_read の既定値 | 03_qr の既定値 |
| --- | --- | --- |
| `START_RATE` | 50 | 10 |
| `MAX_RATE` | 2000 | 500 |
| `DURATION` | 10m | 5m |
| `BUCKET` | 50 | 10 |
| `PRE_VUS` / `MAX_VUS` | 200 / 2000 | 100 / 1000 |

02_rush は `-e VUS=...` で VU 数を変えられます（既定値 500）。
