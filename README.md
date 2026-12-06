# TrackFlow

Ableton Live のプロジェクト（`.als`）を自動で計測し、進捗・ペース・スケジュール・タスクを管理する macOS アプリ。
設計と判定ロジックは [docs/SPEC.md](docs/SPEC.md)。

## 必要なもの

- macOS 14 以上、Xcode（Swift 6）
- [Ollama](https://ollama.com) 0.36 以上（`brew upgrade ollama`）
  ```
  ollama pull embeddinggemma-2:270m   # 工程判定・類似検索・タスクの工程推定
  ollama pull embeddinggemma-2:740m   # 任意：音でリファレンスと比べる（音声対応版）
  ```
  TrackFlow 起動時に Ollama が止まっていれば、Ollama.app を自動でバックグラウンド起動します。
  モデルが未取得なら、設定（⌘,）の「AI モデル」からダウンロードできます（ターミナル不要）。

## 起動

```
./scripts/bundle.sh          # build/TrackFlow.app を作成
open build/TrackFlow.app
```

初回は `~/Documents/Ableton Projects` を取り込みます（Google Drive 等の追加フォルダは設定（⌘,）から追加できます）。
以後は2分ごとに保存を検知して記録します。追跡フォルダは設定（⌘,）で変更できます。

| キー | 操作 |
|---|---|
| ⌃⌘1〜5 | ダッシュボード／整理／作業記録／プラグイン／退避（サイドバーの順） |
| ⌘0 | ダッシュボードに戻る |
| ⌘1〜7 | 概要／タスク／スケジュール／レポート／ファイル／企画／プラグイン |
| ⌘F | プロジェクトを検索 |
| ⌘N | 新規プロジェクト |
| ⌘T | タスク追加 |
| ⌘R | 再スキャン |
| ⌘D | 締切の設定／解除（解除した日付は、もう一度 ⌘D で戻る） |
| ⌘G | 進捗レポートを開く（プロジェクト表示中のみ） |
| ⇧⌘P | ポモドーロの開始／停止 |

サイドバーでは ↑↓ で画面とプロジェクトを続けて移動できます。

## カレンダー連携

- Mac のカレンダー経由で Google カレンダーと同期します（システム設定 → インターネットアカウント → Google でカレンダーをオン）
- 初回はアプリの「アクセスを許可」から macOS の許可が必要です
- アプリは「TrackFlow Local Signing」（このMac専用の自己署名証明書）で署名します。更新しても許可は保たれます
- 許可が外れたときは、設定（⌘,）の「許可をリセットしてもう一度」で直せます（ターミナル不要）
- このキーチェーンの Apple Development 証明書は失効しているため署名に使いません（使うと macOS がマルウェアとしてゴミ箱に移します）

## コマンドライン

```
swift run trackflow-cli list
swift run trackflow-cli report <プロジェクト名>
swift run trackflow-cli tasks <プロジェクト名>
swift run trackflow-cli stage <タスク名>
swift run trackflow-cli collect-scan <プロジェクト名>   # すべてを集めて保存のドライラン（書き込みなし）
```

`TRACKFLOW_DB=/path/to.sqlite` で DB を切り替えられます（既定: `~/Library/Application Support/TrackFlow/trackflow.sqlite`）。

## テスト

```
swift test
```
