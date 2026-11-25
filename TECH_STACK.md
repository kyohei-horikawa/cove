# 技術選定と実現性

調査日: 2026-11-25。実機: MacBook Pro M4 Pro / 24GB / macOS 27.2.1、Xcode 27.2 / Swift 6.4.2。ターゲットmacOS 14以上（下限OSの実機検証は未実施）。

| 技術 | 決定・理由 | 現時点の検証 |
|---|---|---|
| Swift 6 / Concurrency | メイン言語。ネイティブAPI、actor境界、値型で不要な依存を減らす | 実ビルド/コアテストで確認 |
| AppKit + SwiftUI | ウィンドウ/入力/一覧はAppKit、情報表示はSwiftUI | 実起動・UI検証を行う |
| NSTableView | 再利用可能な行とネイティブ選択/キー/DnD | 一覧性能はcore列挙とUI描画を区別 |
| NSCollectionView | FlowLayoutのタイル、可視アイテムの再利用と要求解除 | 合成JPEGで表示／選択／切替／コピー／Quick Look確認。SwiftUI比較未実測 |
| Foundation | shallow listing、属性prefetch、FileManager操作 | 一時領域で検証 |
| FSEvents | 操作中フォルダの変更通知・再走査 | coalescing/root変更を考慮。ネットワーク/外付け取り外しの追加実測必要 |
| ImageIO | 読み取り専用EXIFと縮小画像。RAWでは埋め込みのみ | JPEG/PNGとα1 II ARW 1枚で確認。全variant未検証 |
| QuickLookThumbnailing | 埋め込み画像がないときの候補 | 初版未実装。システムが行うRAW内部処理は未検証、フルデコードなしと断定しない |
| Quick Look UI | Spaceで標準プレビュー | responder chainで所有権管理 |
| ExifTool | ImageIOで不足するメーカータグや埋め込みJPEG用の候補 | optional/未導入。OS付属ではなく配布・ライセンス・プロセス管理の調査が必要 |
| SQLite | 指定範囲索引/メタデータ/キャッシュ。OS同梱libsqlite3を予定 | 初版は契約のみ、DB未実装。UI状態JSONと監査JSONLは別責務 |
| CryptoKit | ストリームSHA-256 | 大容量を1MiBチャンクで処理、定数メモリ |
| Swift Argument Parser | 公式CLI引数処理、GUI/coreと共有 | Package.resolved固定。追加の実行時CLI依存なし |
| Swift Testing / XCTest | コア安全性はSwift Testing、UI自動化は将来XCTest | コアテストと手動/アクセシビリティUI検証 |

## 初期不採用
Electron: macOS専用でWebランタイムを抱える必要がない。Rust/C/C++/FFI: 性能上の根拠が現時点でなく、ビルド/所有権境界を増やす。全面SwiftUIリスト: 不採用は優劣の実測結論ではなく、Finder型AppKit入力/再利用を初期優先する判断。全ストレージ索引/全RAWフルデコード/無制限並列: I/Oとメモリを圧迫するため採用しない。

## 公式資料
- [NSTableView](https://developer.apple.com/documentation/appkit/nstableview): data sourceとdelegateで行/カラムを提供。
- [NSCollectionView](https://developer.apple.com/documentation/appkit/nscollectionview): レイアウトと表示中のアイテムを管理。
- [FSEventsガイド](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html): 通知の集約/欠落時は再走査が必要。
- [ImageIO source](https://developer.apple.com/documentation/imageio/cgimagesource): metadataとthumbnail API。
- [thumbnail options](https://developer.apple.com/documentation/imageio/cgimagesourcecreatethumbnailatindex(_:_:_:)): 自動生成オプションは原画像からの生成を許す。RAW経路ではfalseを明示し、埋め込みが取れなければ未対応として返す。
- [QuickLookThumbnailing](https://developer.apple.com/documentation/quicklookthumbnailing/qlthumbnailrepresentation): CGImageとして結果を提供。
- [QLPreviewPanel](https://developer.apple.com/documentation/quicklookui/qlpreviewpanel): responder chainと所有権に従ってdatasourceを設定。
- [CryptoKit](https://developer.apple.com/documentation/cryptokit)、[FileHandle](https://developer.apple.com/documentation/foundation/filehandle/read(uptocount:)): 増分ハッシュとチャンク読み込み。
- [Swift Argument Parser](https://github.com/apple/swift-argument-parser)、[Swift Testing](https://developer.apple.com/documentation/testing/definingtests)。

## 初回検証結果
2026-11-25、release core列挙は1k初回12.70ms、10k108.97ms、100k1158.83ms。repeatでは100k1174.44ms、プロセスRSS232.2MiB。1MiBチャンクのSHA-256は256MiBでrepeat91.29ms、検証copy286.22ms（APFS cloneの可能性あり）。OS cache未制御、GUI描画と区別する。Foundation一時値のpool境界とURL cache寿命を改善し、別言語導入は見送った。GUIで10k一覧/検索、2ペイン、Quick Look、基本操作を確認。raw実物・4ペイン・SwiftUI描画比較は未検証。詳細と生データは[計測記録](docs/BENCHMARKS.md)、[制約](docs/KNOWN_LIMITATIONS.md)。

## 計測方針
1k/10k/100k列挙、60MB ARW、EXIFバッチ、再帰容量、コピー、ハッシュ、名前/EXIF検索、4ペイン、RSS/CPU/起動/応答を実機で測る。初版で測っていない項目を未測定と明記する。アプリキャッシュなしの初回と同一プロセス再実行を区別するが、OS page cacheはpurgeしないため真のcold I/Oとはしない。結果は[docs/BENCHMARKS.md](docs/BENCHMARKS.md)へ。

## タイル／サムネイル追加時の確認
NSCollectionViewのwillDisplay／didEndDisplayingで可視画像要求を管理。処理は全体で2件まで、選択画像を優先。メモリ64MiB／256件、ディスク256MiB／2048件のLRUを導入。リスト／タイル／情報パネルが同じ経路を利用する。Sony α1 II実物ARW（58,654,720 bytes）から342×512 PNG（140,169 bytes）を取得し、元ファイルのSHA-256とmtimeが不変であることを確認。QuickLookThumbnailing／ExifTool／SQLiteは追加していない。計測条件はdocs/BENCHMARKS.mdを参照。


## 類似製品の比較と採用判断（2026-11-25〜26）

公式の機能紹介・マニュアルを比較した。各製品を購入・インストールして性能を比較した意味ではない。Coveで既存機能と組み合わせやすく、写真の内容を変更せず使えるものから選んだ。

| 製品・公式資料 | 参考になった機能 | Coveでの判断 |
|---|---|---|
| [ForkLift](https://www.binarynights.com/manual) | 2ペイン、検索・フィルター、保存プリセット | 名前検索に種類フィルターを追加。転送プリセットは後続 |
| [QSpace](https://qspace.awehunt.com/en-us/guide/workspace.html) | レイアウト・フォルダ・表示設定を保存するワークスペース | 名前付きワークスペースとして採用。Coveは現在1/2ペイン |
| [Path Finder](https://cocoatech.io/features/) | Drop Stack、フォルダ比較、モジュール、バッチ改名 | 一時的なファイル置き場は候補。コピーキューとの整理が必要で今回は保留 |
| [Bloom](https://bloomapp.club/user-guide) | ワークスペース、種類などのフィルター、情報パネル | フィルターをペイン単位に配置。既存情報パネルと併用 |
| [Fileside](https://www.fileside.app/) | 保存した配置、場所パレット、お気に入り・最近への移動 | ⌘Pの場所パレットに採用。多数ペインは保留 |
| [Marta](https://marta.sh/docs/core/actions/) | ⇧⌘PのActionsパネル、文字入力で操作を選ぶ | ⇧⌘Pのコマンドと場所パレットに採用。既存操作を呼ぶ |
| [Nimble Commander](https://magnumbytes.com/) | キーボード中心の操作、名前のフィルター、クイックリスト | 矢印・Return・Escとキーワード検索で操作を統一 |

Cove独自の実装範囲: ワークスペースはフォルダの内容を変更せず、設定スナップショットだけをJSONへ保存する。切替前の配置も起動中に1件保持する。種類分類はDirectoryService actorで名前検索と合成し、一覧の既存結果を再利用する。パレットはNSPanel + NSTableViewを用い、候補は既存状態から作る。ディスク全体の新規走査や外部サービスは追加していない。複数条件のEXIF検索、Drop Stack、バッチ改名、転送キューは、プレビュー・衝突検査・進捗と復旧設計を含めて今後検討する。
