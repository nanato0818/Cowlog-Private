# 非公開版の引き継ぎ

2026年12月23日に開発中のソースを初回コミットとして整理しました。以前のコミット履歴、実測ログ、認証情報、署名用ファイルは含みません。古い資料にある導入状況やビルド番号は当時の記録です。

- 作業先は [nanato0818/Cowlog-Private](https://github.com/nanato0818/Cowlog-Private) です。旧公開リポジトリには送信しません。
- 首輪は `firmware/radio/child` の PlatformIO 環境 `cowlog_collar` です。`firmware/radio` 配下で `config_key_local.h`、`parent/include/wifi_local.h`、首輪別の `child/include/ota_local.h` を復元します。単体親機用には `parent/include` の `cloud_local.h` と `ota_local.h` も必要です。[無線の手順](../firmware/radio/README.md)を参照してください。
- 共用親機は [unified_gateway](../unified_gateway) の `unified_s3` です。`private/` に親機の `wifi_local.h`、`cloud_local.h`、`ota_local.h`、`config_key_local.h` と水位計の `runtime_keys.h` を別途復元します。
- [Mizulog](https://github.com/nanato0818/Mizulog) とこのリポジトリを同じ親フォルダに複製すると、両方のテストを参照できます。PlatformIOで統合親機をビルド後、`unified_gateway` から `bash tests/run.sh --gateway-only` で確認します。統合親機は両リポジトリに同一の初期コピーがあり、以後の変更は自動同期されません。
- 次回は開発端末のローカル設定を復元し、対象端末とビルド番号を確認してから実機試験を行ってください。今回の保存作業では機器とAWSの更新は行っていません。
