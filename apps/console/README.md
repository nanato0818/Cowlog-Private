# Cowlog 管理コンソール

AWS配信版は [Cowlog 管理コンソール](https://ni4k2ij5gk.execute-api.ap-northeast-1.amazonaws.com/) から開けます。東京リージョンの `cowlog-dev-console` が画面を配信し、既存の `cowlog-dev` から実データを取得します。開発者用のメールアドレスとパスワードでログインします。ユーザー管理は /users です。

コンソール更新時はリポジトリルートで次のコマンドを実行します。既存スタックのAPI接続先とシークレット参照は引き継がれます。

```sh
export AWS_PROFILE=cowlog-dev AWS_REGION=ap-northeast-1
sam build --template-file infra/aws/console.yaml --build-dir /tmp/cowlog-console-build
sam deploy --template-file /tmp/cowlog-console-build/template.yaml --stack-name cowlog-dev-console --resolve-s3 --capabilities CAPABILITY_IAM
```

首輪build 12以降では「設定・診断」でGPSの通常待ち時間を5〜45秒で変更できる。報告された設定値と反映待ちの予約値を区別する。Wi-Fi OTAの更新ファイル登録と端末への予約は別の操作。親機がLoRaで予約を通知し、首輪が登録済みWi-Fiでファイルを直接取得する。

## ローカル開発

以下は旧ローカル試作版の説明です。共通キーは無効です。AWSの確認には配信版を利用してください。

リポジトリルートで起動します。

```sh
python3 apps/console/server.py
```

ブラウザで http://127.0.0.1:5180/ を開きます。別ポートや設定ファイルには `--port` と `--config` を使えます。

- 全体状況では牧区と最終位置、首輪の状態、確認対象を表示します。
- データ分析は番号・名称・首輪IDと状態で絞り込めます。
- 日別履歴は日本時間で選択でき、AWS受信時刻、経路、時間帯別の測定件数、個別JSON、CSVを確認できます。
- 「首輪管理」で実機IDと管理番号を登録し、牛の名前・個体識別番号・生年月日・品種・アイコン・メモを編集します。装着時に「稼働開始」を押すと、サーバーの開始時刻以降を集計します。再実行で開始時刻は変わりません。
- 「削除」は履歴を保持して一覧から外します。削除中の受信分は保存せず、親機への応答では再送不要の duplicates に含めて ignored にも件数を返します。復元時には元の管理番号が空いている必要があります。同一IDを別の牛に使い回す機能はありません。実機の電源やOTA登録は変わりません。
- 「設定・診断」で首輪の送信間隔はプリセットまたは15〜3600秒のカスタム値で予約できます。「反映済み」は首輪が予約と同じ版・秒数を測定に含めて報告した状態です。実際の開発用DBへの変更です。

端末モニターには親機と首輪の最新記録を表示します。牧場単位の親機の最終設定照会時刻は表示できます。親機7以降でWi-Fi RSSI・送信待ち件数、対応親機と首輪6以降で前回送信のACKと再送回数を表示します。イベントログにはダッシュボードAPIが返す通知履歴を表示します。
