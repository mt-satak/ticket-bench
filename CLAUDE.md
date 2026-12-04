# ticket-bench

- 仕様は docs/PLAN.md の「共通仕様」が正。php/ と rust/ は同じ API・同じステータスコード・同じ形の JSON を返すこと
- php/: PHP 8.5、Laravel 13、PHPUnit（Pest は使わない）、Pint
- rust/: Laravel Rust 0.2 系ベータ（laravel new で入った版。Cargo.lock で固定）。作業の前に、laravel new が生成したエージェント向けスキルと https://laravel.com/rust/docs を読む
- DB: `docker compose up -d` で MySQL 8.4。PHP は ticket_php、Rust は ticket_rust、テストは *_test
- 定員制御は PLAN.md の条件付き UPDATE を使う。SELECT ... FOR UPDATE やアプリ側のロックは使わない
- 性能比較が目的なので、片方だけにキャッシュや最適化を入れない。入れるときは両方に入れて docs/NOTES.md に記録する
- ドキュメントにない API で詰まったら 30 分で回避策に切り替え、docs/NOTES.md に経緯を書く
- シーダーは id=1 を人気イベント（定員 100）、id=2〜51 を通常イベント（定員 500）、id=52 を満席イベント（定員 1、チケット 1 件）にする
- 計測用の /api/bench/* は PLAN.md の「計測用エンドポイント」どおり両方に実装する
- ローカルの k6 はスクリプトの動作確認だけに使う。性能の数値は Laravel Cloud 上でだけ記録する
- Laravel Cloud のアカウント作成、支出上限、アプリと DB の作成、シークレット（BENCH_TOKEN など）の設定は人が行う。Claude Code は手順の案内と、人が認証したあとの cloud CLI の操作までを行う
- 小さなコミット単位ごとに作業を止め、変更したファイルとコミットメッセージ案を示して、コミットされてから次に進む。大きすぎるコミットは不可。コミットメッセージは日本語で書く
- Claude Code が git commit してよいのは、利用者が「コミットしていい」と言ったときだけ。それ以外は利用者が手動でコミットする
- GitHub の public リポジトリで公開する。.env、トークン（BENCH_TOKEN など）、個人情報はコミットしない。設定例は .env.example に置く
- 利用者は PHP / Laravel には詳しいが Rust は初心者。rust/ の作業は小さなコミットに分け、コミット単位ごとに、docs/PLAN.md の「Rust 実装時の解説ルール」に従って解説を書く。解説を書き終えるまで次のコミット単位に進まない。docs/rust-notes/README.md のコミットハッシュは、利用者がコミットしたあと次の単位で埋める
