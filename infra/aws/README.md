# Cowlog AWS HTTPSバックエンド

2026-11-09作成。DynamoDB + Lambda + API Gateway HTTP API用の実装とSAMテンプレートです。2026-12-09に東京リージョンへ開発スタック `cowlog-dev` を配置しました。

## 2026-12-14 認証の運用

東京リージョンでは牧場ごとに1組のスタックを使う。所属先はAPIの FarmId と Cognito プール、Registry の FARM#<farm> / MEMBER#<sub> で固定する。クライアントが任意の牧場を選ぶ方式には対応しない。

1. identity.yaml の ConsoleOrigin は末尾のスラッシュなしのコンソールURL。既存スタック名に -identity を付ける。開発者のみAWSから Developers に招待する。管理コンソールはメールアドレスとパスワードでログインする。
2. template.yaml には認証スタック出力の MemberPool、MobileClient、OperatorArn を渡す。LegacyAccess は off を維持する。/mobile/v1/ は JWT と所属照合、通常の /v1/ はサーバー間の OperatorKey、親機送信とOTA確認は既存の機器認証を使う。
3. console.yaml には MemberPool、BrowserClient、LoginDomain、OperatorArn と API スタックの ApiUrl、RegistryTable、FarmId を渡す。ユーザー管理からアプリ利用者を招待・停止・再有効化する。アプリには開発者権限を付与しない。
4. アプリの設定ファイルは下記の configure_app.py で新規生成する。古い固定キー入りファイルや旧接続先は使用しない。管理用シークレットもアプリに含めない。

## 実装したこと

- 機器、開発者、アプリ利用者の認証を分離。
- 首輪ID・番号・牛アイコンの手動登録。既存ID・番号の競合防止、同じ内容の登録の再試行に対応。
- 番号とアイコンの変更。番号予約とメタデータの変更をDynamoDBトランザクションで一体化。
- 測定記録を受け付け、時刻・座標・活動秒数などを検査して保存。
- 同じ固定ID・系列ID・通し番号の再送を重複保存しない。同じIDで異なる内容なら409。
- 遅れて届いた古いGPSで最新位置を上書きしない。履歴保存後のキャッシュ更新に失敗しても、再送で修復する。
- 一覧・日本時間の日別履歴・首輪一覧・牧場GeoJSONの読み取り。DynamoDB Queryのページ分割を最後まで読む。
- 位置なし／活動未測定／電池不明は不明のまま返し、架空データへ切り替えない。
- AWSの内部エラーは503。要求本文・認証ヘッダーをログへ出さない。

## 構成とDB

```text
首輪 --HTTPS--> API Gateway --> Lambda --> DynamoDB
アプリ <--HTTPS API--> 同じLambda
```

この版はHTTPSを使う単一牧場向けの試作です。MQTT／IoT Core、実際の首輪ファームウェアのAWS通信は未実装です。

| テーブル | キー | 内容 |
|---|---|---|
| Registry | pk=FARM#牧場ID、sk=COLLAR#固定ID／NUMBER#番号／LIMITS | 首輪、表示番号、アイコン、最新測定と最新有効位置のキャッシュ、番号予約、登録件数 |
| Measurements | device_id=牧場＋首輪、record_key=T#UTC時刻#系列ID#通し番号 または D#系列ID#通し番号 | 時系列履歴と重複判定用の小さな項目 |
| Areas | farm_id=牧場ID、area_id=BOUNDARIES | 5区画のGeoJSON文書と版ハッシュ |

以前の案にあった時刻用GSIは使っていません。時系列用のソートキーと、重複防止用の別項目を一緒に保存し、GSIの反映待ちに依存せず日付で検索できる形にしました。

## API

| メソッド・パス | 権限 | 結果 |
|---|---|---|
| POST /v1/collars | 管理 | 首輪ID・番号・アイコンの登録。新規201、同内容の再試行200 |
| PUT /v1/collars/{device_id}/number | 管理 | 番号・アイコン更新 |
| POST /v1/measurements | 送信 | 1〜100件の測定を保存 |
| PUT /v1/collars/{device_id}/interval | 管理 | 秒数と期待する設定版を渡して次回通信での変更を予約 |
| GET /v1/gateway/intervals | 送信 | 親機向けの首輪ID・最新設定版・予約秒数 |
| GET /v1/collars | 閲覧 | 首輪一覧、予約した間隔と子機が最後に報告した間隔・版 |
| GET /v1/dashboard | 閲覧 | アプリ用の一覧 |
| GET /v1/cows/{id}/history?date=YYYY-MM-DD | 閲覧 | 日本時間の日別履歴 |
| GET /v1/cows/{id}/history-range?before=YYYY-MM-DD | 閲覧 | 指定日の日本時間0時より前の履歴。古い順に最大500件。続きは `next_cursor` を `cursor` に指定する |
| GET /v1/farm/areas | 閲覧 | 取り込み済みの牧場区画 |

すべて `Authorization: Bearer ...`。アプリへ送信用資格情報を入れません。登録例は `{"device_id":"collar-ABC123","number":"0007","cow_style":"brown"}`。固定IDは半角英数字で始まり、英数字・`_ . : -` の1〜64文字。番号は半角数字1〜12桁。アイコンは `unknown`／`holstein`／`brown`／`black`。

**DBに首輪IDを登録することと、実物の首輪をAWSへ接続することは別です。** 登録した直後は未受信です。AWS版では、測定を受け付ける前に登録が必要です。

測定形式は `docs/data-contract.md` と既存 `apps/api/app.py` の検査関数を共用しています。番号が変わっても固定IDに紐づくAWS履歴は維持します。既存SQLiteの内部ID・装着履歴をDynamoDBへ自動移行するツールは含みません。

## ローカル検証

リポジトリルートで実行します。テストはMotoの模擬DynamoDBを使い、実際のAWSに書き込みません。

```sh
python3.12 -m venv .venv
.venv/bin/pip install -r infra/aws/requirements-dev.txt
.venv/bin/python -m unittest discover -s infra/aws/tests -v
.venv/bin/python -m unittest discover -s apps/api -q
.venv/bin/cfn-lint infra/aws/template.yaml
```

SDKは `apps/api/requirements.txt` で固定しています。デプロイ成果物には `Makefile` で `app.py` と `aws_backend.py` とSDKだけをコピーします。ローカルDB・設定JSON・テストを一括アップロードしません。

今回確認済み：模擬AWSテスト9件、既存APIテスト20件、CloudFormationテンプレート検査、Makefileの成果物作成とimport。2026-12-09にSAMの検証・ビルドと、開発スタック上のHTTPS通信を確認しました。

## 配置手順

AWS SAM CLIとAWSの認証設定がある環境で、リポジトリルートから以下を実行する想定です。

```sh
sam build --template-file infra/aws/template.yaml
sam deploy --guided --template-file .aws-sam/build/template.yaml --region ap-northeast-1
```

スタック名は例として `cowlog-dev`、FarmIdは `daigo`。テンプレートはDynamoDB3表、Lambda、API Gateway、Secrets Manager3件、ロググループ、実行ロールを作ります。配置後は利用料金が発生するAWSリソースです。開発スタックは `cowlog-dev`、AWS CLIのプロファイル名も `cowlog-dev` です。

DynamoDBはオンデマンド、ポイントインタイムリカバリ有効。スタック削除時もDBを保持する設定です。データの保存期間は未確定のためTTLによる自動削除は設定していません。

配置後、アプリの接続設定をプライベートファイルへ作成できます。標準出力にトークンは出しません。ファイルは0600で作成し、既存ファイルは上書きしません。

```sh
.venv/bin/python infra/aws/configure_app.py --stack cowlog-dev --output .private/cowlog.json
cd apps/mobile/cowlog_flutter
flutter run --dart-define-from-file=../../../.private/cowlog.json
```

このツールは公開クライアントID、リージョン、APIのURLとデモ設定だけを書き出します。

## 牧場区画の取り込み

```sh
.venv/bin/python infra/aws/import_areas.py --stack cowlog-dev --geojson docs/daigo-boundaries.geojson
```

既存文書を置き換える場合だけ `--replace` を指定します。取り込み対象は添付画像から復元した境界で、測量値ではありません。アプリの地図は現在もローカルの5区画を描画します。AWS区画の自動取得・同期はまだ接続していません。

## 開発環境の確認（2026-12-09）

- CloudFormationの作成完了を確認。大醍醐の5区画を取り込み、閲覧用トークンで取得済み。
- 試験首輪 `cowlog-smoke-01`（管理番号 `9901`）の疑似GPSを3点保存し、最新位置と日別・期間履歴の読み戻し、同じ2点の再送が重複扱いになること、古い位置の後着で最新位置が戻らないことを確認。
- トークンなしと、閲覧用トークンによる送信は401。アプリの開発用接続設定は `.private/cowlog-dev.json` に保存（Git管理外、権限0600）。
- 親機・首輪からの送信、アプリ実機での接続、20頭規模のAWS負荷と費用は未検証。

## 残る確認と制約

- アプリ用の認証はCognitoへ移行済み。首輪ごとの証明書は未実装。
- 資格情報を更新した場合、Secrets Managerの変更だけでLambdaの環境変数は更新されません。`CredentialRevision` を変更して再配置し、アプリ・首輪側の資格情報も更新します。
- 首輪は最大100件を試作上限として登録時に制限。大量の首輪での負荷試験は未実施。一覧は首輪ごとに直近2時間と過去7日の比較時間帯を読みます。増設時には日次集計・一覧キャッシュ等で最適化します。
- 日別履歴の読み取りは最大10,000件。超過時は途中を黙って切らず413を返します。短周期で大量に測る場合は集約・ページ取得APIが必要です。
- 100件の受信本文は全件の入力を先に検査しますが、DB保存は記録単位のトランザクションです。途中の一時障害では503となり、送信側が同じIDで再送する前提です。
- 送信側の再送待ち保存、圏外中の首輪内保存、電池・加速度の実測、首輪本体への番号書き込みは未実装。
- 公開前に実際のIAM、API URL、権限別の通信、実機GPS、障害復旧、使用料金・運用監視を確認する必要があります。

参考：
- https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transaction-apis.html
- https://docs.aws.amazon.com/amazondynamodb/latest/developerguide/transaction-apis-iam.html
- https://docs.aws.amazon.com/lambda/latest/dg/services-apigateway.html
- https://docs.aws.amazon.com/serverless-application-model/latest/developerguide/building-custom-runtimes.html

## iPhoneのプッシュ通知

AWS版は毎分、既存の活動率・GPS判定に基づいて各首輪の要確認理由の増減を照合する。新しい理由をまとめてイベントにし、同じ理由が続く間は追加配信しない。通信途絶は親機の設定取得が3分止まったとき、または親機がオンラインで首輪の受信が送信周期の5回分途絶えたときに記録する。管理番号はAWSの首輪登録を使う。

AWSの設定手順

1. CowlogのApp IDでPush Notificationsを有効にして署名プロファイルを更新する。
2. スタックと同じリージョンにCowlog用のSNSプラットフォームアプリケーションを用意し、AppleのAPNs認証情報、チームID、CowlogのBundle IDを設定する。IAMポリシーに合わせて名前は `Cowlog` で始める。
3. スタックをビルド・更新する際に `PushPlatformArn` にそのARNを指定する。このスタックは一つのAPNs環境に対応する。開発署名はAPNS_SANDBOX、TestFlight・配布署名はAPNSの配信先を使い、環境ごとのスタックとアプリの接続先を合わせる。
4. 実データ接続のiPhoneアプリで設定タブの「要確認」「通信途絶」を選び、iOSの許可を与える。初期値は両方オフ。
5. 検証対象の首輪で新しい要確認を発生させ、ロック中の通知、本文とホーム履歴の一致、個体画面への遷移、同一理由の継続時に再通知されないことを確認する。

通知と配信待ちはRegistryの同一トランザクションで作成する。新規登録した端末への過去通知の一括送信は行わない。配信直前に端末の設定を再確認し、配信エラーは次の実行で再試行する（最長24時間）。ホームには直近100件を返す。SNS受付後・配信待ち更新前に中断した場合には再送があり得る。同一イベントでは同じAPNs collapse IDを使う。
