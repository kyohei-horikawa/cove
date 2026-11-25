# Orca アーキテクチャ

## 境界
`Packages/OrcaCore`はAppKit/SwiftUIをimportしない独立Swift Package。Foundation値型とSendable protocolを公開し、GUI/CLI/計測が共有する。公開境界はDirectoryListing、FileOperating、MetadataReading、FileSearching、ThumbnailProviding、MetadataCaching、TransferManaging。後三者はPhase 2/4向け契約で実装済みを意味しない。将来別言語実装を差し替える際もアプリの責務を混在させない。現在FFIなし。

`Sources/Orca`はAppKitのNSWindow/NSSplitView/NSTableView、メニュー、ドラッグ＆ドロップ、Quick Look、SwiftUI情報パネル。UIはMainActor。コアactorは一覧・ファイル操作を別executorで直列化。各ペインは独立したナビゲーション/タブ/選択/フィルタ、読み込み世代で古い結果を破棄。FSEventsで再走査。隠しファイルやソートはペインごと。

`Sources/OrcaCLI`はArgument ParserからOrcaCoreを呼ぶ読み取り専用CLI。`Sources/OrcaBench`は専用一時領域で合成データを生成し同じAPIを測る。

## 表示とI/O
一覧は浅い列挙と属性一括取得。NSTableViewはセルを再利用、画像の全件生成なし。UIのスナップショット更新後に選択をURLで復元。初版グリッド・ギャラリーは未実装。NSCollectionViewはPhase 2で可視要素の非同期リクエスト/キャンセル/2並列上限を持たせる。
EXIFはImageIOで選択ファイルだけ取得し、撮影日時文字列を保持。ファイル作成日へのフォールバックはしない。RAWデコード禁止。PoCは埋め込みサムネイルのみ許可するImageIO呼び出し。QuickLookThumbnailing/ExifToolは比較検証後に採用実装する。

## 安全な変更
FileOperations actorに操作を集約。名前を単一パス成分に制限、衝突拒否。コピー先は固有のステージ領域に作り、内容manifestをSHA-256で照合後に公開する。移動は当面通常ファイルのみ対応し、検証・元ファイル再確認後に元をゴミ箱へ。ディレクトリはsymlinkを追跡せずmanifestに記録する。操作をJSONL監査ログへ記録（SQLite移行前）。安全なUndoは作成フォルダ/リネーム/ゴミ箱復元に限定、既存パス・変更済みinodeを検査して拒否。外部競合への完全なトランザクション保証はない。

## 永続化と監視
状態はApplication Support/OrcaにJSON保存、お気に入り/最近/タブ/ウィンドウ状態はUI専用。操作ログも同領域。SQLiteは索引/メタデータ/ディスクキャッシュ導入時にOS同梱libsqlite3を利用予定。FSEventsの通知は完全な操作履歴ではなく無効化シグナルとして扱い、監視ルートの再走査を行う。権限拒否・削除・取り外しは表示エラーにする。

## 非採用と拡張
Electron/クロスプラットフォームUIは不要。Rust/C++/C/FFIは測定で必要性を示すまで追加しない。自動スクリプト実行なし。プロセス連携は将来argument配列で実行しshell文字列へのパス展開を避ける。
