# Cowlog

放牧牛の首輪から届く位置情報を記録し、移動経路、活動率、移動距離、牧草の利用状況を確認するシステムです。

| 場所 | 内容 |
| --- | --- |
| [Flutterアプリ](apps/mobile/cowlog_flutter) | iOS・Android、牛の一覧、活動履歴、地図、通知 |
| [管理コンソール](apps/console) | 首輪の登録、端末モニター、分析、設定 |
| [API](apps/api)・[AWS](infra/aws) | データ受信、活動判定、認証、通知、インフラ定義 |
| [首輪](firmware/radio/child) | GNSS測位、LoRa、保存と再送、OTA |
| [統合親機](unified_gateway) | CowlogとMizulogの共用ゲートウェイ |
| [ハードウェア](hardware)・[開発資料](docs) | 設計・仕様と過去の検証資料 |

## 開発を始める

アプリは `apps/mobile/cowlog_flutter` で `flutter pub get`、`flutter test` の順で確認できます。デモ起動は `flutter run --dart-define=COWLOG_DEMO=true` です。Androidには別途 `android/app/google-services.json` を用意してください。

APIのテストはPython仮想環境に `pip install -r infra/aws/requirements-dev.txt` で依存関係を入れ、`apps/api` で `python -m unittest discover`、`infra/aws` で `python -m unittest discover -s tests` を実行します。

[引き継ぎとローカル設定](docs/HANDOFF.md)を確認してから実機を扱ってください。初期のSwiftUI版や単体親機のソースも保存しています。統合親機には単体親機用のファームウェアを書き込まないでください。
