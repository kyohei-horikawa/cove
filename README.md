# Cove

写真と開発作業のための、macOS専用ネイティブファイルマネージャー。Coveは「入り江」。個人用の初期版0.1.0です。

## 起動
```sh
cd /Users/kyohei/orca/projects/cove
./scripts/build-app.sh
open build/Cove.app
```
作成済みアプリは`build/Cove.app`。macOS 14+、Apple Silicon、Xcode/Swift 6が必要。外部依存はApple Swift Argument Parser 1.8.2のみ（初回build時にGitHubから取得）。Developer ID署名・公証なしのローカル用。Finderと共存し、ファイルを外部送信しません。

## 使い方
| 操作 | ショートカット |
|---|---|
| パス入力 / 親フォルダ / 戻る・進む | ⌘L / ⌘↑ / ⌘[・⌘] |
| このフォルダを検索 / 検索を閉じる | ⌘F / Esc |
| コマンドと場所 / フォルダへ移動 | ⇧⌘P / ⌘P |
| ワークスペース保存 | ⇧⌘S |
| リスト表示 / タイル表示 | ⌥⌘1 / ⌥⌘2 |
| タブ作成 / 閉じる / 復元 | ⌘T / ⌘W / ⇧⌘T |
| 新規フォルダ / 名前変更 / ゴミ箱 | ⇧⌘N / Return / ⌘Delete（確認あり） |
| コピー / ペースト / コピーした項目を移動 | ⌘C / ⌘V / ⌥⌘V（確認あり） |
| 対向ペインへコピー / 移動 | F5 / F6（移動は確認あり） |
| Quick Look / 隠しファイル / パスコピー | Space / ⇧⌘. / ⌥⌘C |
| 1・2ペイン切替 / 情報パネル | ⌘2 / ⌥⌘I |
| フォルダ統計 / 履歴 / 限定Undo | ⇧⌘I / ⇧⌘H / ⌘Z |

各ペイン上部の一覧／四角のボタンでリストとタイルを切り替えられます。選択を維持し、表示形式も次回起動に復元します。写真のサムネイルと情報パネルのプレビューは非同期で読み込みます。RAWは埋め込み画像を取れる場合のみ表示します。
各ペイン下部の「すべて」メニューでRAW／JPEG／画像／動画／フォルダ／XMPを絞り込めます。名前検索と併用でき、設定はペインごとに保存します。絞り込みは拡張子による分類で、元ファイルを書き換えません。
ワークスペースメニューで現在のペイン構成・タブ・場所・表示形式・種類フィルター・密度・並べ替えを名前付きで保存できます。保存した名前を選ぶと復元し、「直前の配置に戻す」で切替前へ戻れます。名前変更と保存設定の削除も同じメニューから行えます。
⇧⌘Pで操作・場所・保存ワークスペースを検索、⌘Pで場所だけを検索。↑↓で選びReturnで実行、Escで閉じます。日本語名や英語キーワード（例：raw、tiles、workspace）に対応し、絶対パス・`~/`からの移動もできます。ファイルの中身やディスク全体を検索する機能ではありません。
初期は名前/容量の2列。表示メニューで種類/更新日や表示密度を選べます。選択情報の各値は右クリックでコピー、EXIF撮影日は3形式でコピーできます。お気に入りはツールバーの星で追加/解除します。
上部はタブとナビゲーションの2段。場所は幅に応じてパンくず／上位フォルダのメニューになり、⌘Lでパス入力に切り替わります。検索は各ペインの虫眼鏡または⌘Fから開きます。タブの×で個別に閉じ、収まらないタブは横スクロール／一覧メニューから選べます。表示→外観でシステム・ライト・ダークを選べ、次回起動にも引き継ぎます。
移動は通常ファイルのみ。コピーをSHA-256検証してから元をゴミ箱へ入れます。削除は確認付き。コピーUndo、転送途中キャンセル、全Phaseの機能はまだ未実装です。[実装範囲と制約](docs/KNOWN_LIMITATIONS.md)を確認してください。

## CLIと開発
既存のプロジェクト管理CLIとの衝突を避け、ファイル操作CLIは`cove-files`です。
```sh
swift run cove-files list . --search swift
swift run cove-files stats .
swift run cove-files metadata /path/to/photo.ARW
swift run cove-files hash /path/to/file
swift test --package-path Packages/CoveCore
```
CLI `thumbnail`もGUIと同じImageIOの抽出経路を使います。RAWは埋め込みpreviewが取得できる場合だけ出力し、フル現像しません。GUIはAppKit/SwiftUI、共有コアは独立した[Swift Package](Packages/CoveCore/Package.swift)。Xcodeでは`Package.swift`を開けます。ユーザー状態と操作ログは`~/Library/Application Support/Cove/`に保存します。

## 設計・実測
[要件](REQUIREMENTS.md)・[アーキテクチャ](ARCHITECTURE.md)・[技術選定](TECH_STACK.md)・[実装計画](IMPLEMENTATION_PLAN.md)・[開発規約](AGENTS.md)・[検証](docs/VERIFICATION.md)・[性能](docs/BENCHMARKS.md)。
100k列挙の初期メモリ増加をSwift側で改善しました。数字は内部APFS/合成データのコア測定で、RAWやSSD性能を示しません。Phase 2のタイル／サムネイル／上限付きキャッシュを追加済み。関連ファイル／イベント機能は今後追加します。
