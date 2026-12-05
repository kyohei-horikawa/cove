# 検証記録

2026-11-25 / M4 Pro 24GB / macOS 27.2.1。

## 自動検証
`swift build`、`swift build -c release`、`swift test --package-path Packages/CoveCore`、`scripts/build-app.sh`。
Swift Testing 12件: 日本語/空白/隠し一覧、regex/不正regex、symlink循環を追わない統計、検証付きdirectoryコピー、衝突と自己内部へのコピー拒否、dangling symlinkへの上書き拒否、リネームUndo/衝突拒否、不正な名前拒否、非空フォルダUndo拒否、キャンセル済みcopyの未公開、既知SHA-256、撮影日時整形、合成JPEGのEXIF日とthumbnail、実FSEvents、ゴミ箱復元と検証付き移動、フォルダ移動拒否。
ベンチマークは1k/10k/100k件数と統計値をassertし、256MiB copyは実manifest照合する。

## 実アプリ検証
専用一時フォルダ（RAW/selected/export/preview/videoと合成テキスト/XMP）を利用。元の写真は変更していない。
AppKit画面の起動、パス入力、左右の独立パス、F5コピーとコピー先表示、日本語+空白への名前変更、削除確認dialog→ゴミ箱→Cmd-Z復元、SpaceでQuick Look本文、新規tab/閉じる/復元、再起動後tab復元、名前検索、隠し項目切替、新規フォルダ作成/Undo、1/2ペイン切替を確認。
さらに専用10,000ファイルで一覧10,000件、DSC009999検索1件、2ペイン切替を確認。表示列を初期2列にして狭い画面の容量切れを修正し、screenshotで確認。
D&Dは自動ツール側エラーで未検証。その他の未検証項目は[制約](KNOWN_LIMITATIONS.md)と[計測](BENCHMARKS.md)を参照。

## UI改善の検証（2026-11-25）

`swift build`、`swift test --package-path Packages/CoveCore`（12件成功）、`scripts/build-app.sh`（release、adhoc署名）を実行。macOS 27.2.1の実アプリを起動し、次を確認した。新しい性能ベンチマークやmacOS 14実機検証は実施していない。

1. 上部2段、個別タブの閉じる／非選択タブを閉じても現在位置を維持／復元／一覧からの選択。8タブと長い日本語・空白のフォルダ名で選択タブへの横スクロールと省略表示を確認。
2. ⌘Lの入力・Returnで移動、⌘Fの連続入力でREADMEだけに絞り込み、Return後のEscで全件へ復帰、ペインごとの検索、0件の検索結果、空フォルダ、存在しないフォルダのエラーを確認。最初の試作で検索の1文字目にフォーカスが移る不具合を検出し、検索アクションと入力確定を分離して修正。
3. 狭いウィンドウとズームした広いウィンドウで、場所メニュー／パンくずの切り替えを確認。場所メニューから上位フォルダへ移動。文字・容量・情報パネルの配置、ライト／ダークの実画面、再起動後のタブ・外観復元を確認。検証後はシステム外観追従に戻した。
4. READMEを選択してファイル情報だけが表示されること、専用一時領域に生成した32×32 JPEGではEXIF `2020:03:04 05:06:07`と画像サイズが表示されることを確認。SpaceでQuick Look本文を開き、閉じることを確認。選択なしではプレビュー／転送ツールバーボタンが無効になる。
5. 一時領域へ外から1ファイル追加し、監視で一覧が19→20件へ自動更新されることを確認。起動停止のsampleでメインスレッドのFSEventStreamCreate→open待機を観測したため、監視作成・停止を別actorへ移し、起動と実操作を再確認。同一フォルダでは監視を作り直さない。

検証用ファイルは専用一時領域のみ。元の写真・カタログは変更していない。検証用タブを閉じ、検証で作った最近のフォルダの項目だけを除去して、CoveプロジェクトとSourcesを開いた状態で終了した。RAW実物・写真プレビュー・グリッド／キャッシュの検証完了を意味しない。

## タイル／サムネイルの検証（2026-11-25、Phase 2部分実装）

`swift build`、release版`./scripts/build-app.sh`、コアテスト14件に成功。追加した2件はサムネイルの寸法制限、原画像不変、再起動相当のディスク再利用、変更時の失効、容量／件数上限、無関係のファイルを削除しないこと、symlink／不正RAW／不正サイズを検証する。RAWの実際の埋め込み対応は、下記の実物サンプルで別途確認した。

専用一時領域に縦横混在の合成JPEG 80枚、壊れたJPEG、未対応RAW、フォルダ、テキストを生成。タイルの画像表示、キーボード／クリック選択、検索、リストとの切替時の選択維持、2ペイン別の表示形式、再起動時の表示形式復元、情報パネルの画像プレビュー、ライト／ダーク表示を実画面で確認。Spaceで画像のQuick Lookを確認。タイルで選択したJPEGをF5で対向ペインへコピーし、両ファイルのSHA-256一致を確認した。書き込みは一時領域のみ。

Sony α1 II実物ARW 1枚（58,654,720 bytes）を読み取り専用CLIから処理し、埋め込みサムネイル342×512px、PNG 140,169 bytesを取得。抽出前後に原ファイルのSHA-256とmtimeが一致。APIオプションでRAWの原画像からの自動生成をfalseにしており、全RAW variantや一括性能を確認した意味ではない。観測条件はBENCHMARKS.mdを参照。

未確認: タイルの実D&D、動画/PDFサムネイル、全画像形式、全RAW variant、macOS 14実機、VoiceOver、RAWバッチの性能とGUIのRSSピーク。開始済み画像処理の強制停止も対象外。

元の写真フォルダ（JPEG 93枚）でもタイルの実画像表示を確認し、その画面でアプリを開いたままにした。原画像に対する書き込み操作は行っていない。検証中に更新された利用状態は巻き戻さず、現在のタブ／場所を保持した。


## 製品比較を受けた機能追加（2026-11-26）

`swift build`、`./scripts/build-app.sh`（release・adhoc署名）、`swift test --package-path Packages/CoveCore`（16件すべて成功）。新規コアテストは種類分類と名前検索の併用・大文字拡張子・symlink除外、旧ペインJSONの互換性、ワークスペースJSON往復、不正なパス／選択タブ／操作対象ペインの拒否。既存の安全なファイル操作・メタデータ・キャッシュのテストも成功した。

実機UIは`--state-directory`でApplication Supportと操作ログを専用一時領域へ分離。source／destination、ARW/JPEG/XMP/MOV/PNGという拡張子の合成テキスト、フォルダ、symlinkを作成し、原写真は検証用に変更していない。この種別テストのファイルは画像デコードの検証用ではない。

1. 種類メニューからJPEGを選択し、名前001との併用でDSC001.JPGの1件。RAWはDSC001.ARWの1件で、同拡張子のディレクトリとsymlinkを除外。名前zzzでは0件表示。解除で8件へ戻る。
2. ⇧⌘Pのraw検索→Returnでフィルター適用、filter検索→↓→Returnで解除。↑↓／Return／Esc、複数語AND検索、該当なしの表示を確認。⌘Pで開いているタブのdestinationを検索して移動。直接入力した不存在パスは選択後に既存の一覧エラーを表示。
3. ⇧⌘Sで保存し、場所と表示形式を変えてからパレットで保存名を選択。元のフォルダ・2タブ・RAW・タイルと、対向ペインのリストを復元。メニューから名前変更し、パレットに変更後の名前が反映されることを確認。「直前の配置に戻す」で切替前の上下配置とフィルターへ復帰した。
4. パレットからコンパクト密度を選び、リストの容量順と選択タブ1を保存。別ワークスペースとの切替後に復元し、画面と保存JSONの両方でselectedTab=1、viewMode=list、rowHeight=24、sortKey=size、sortAscending=true、kindFilter=rawが保存スナップショットと一致。再起動後も2ペイン・選択タブ・表示設定が残る。
5. ライト／ダークのパレット、狭い左右2ペインと上下配置の実画面を確認。起動時に旧AppKit分割設定がCoveのペイン数を上書きする例を修正し、再起動で2ペインが表示されることを確認。上下分割では幅用の最小値を高さへ引き継がないよう調整し、最終ビルドで再確認した。

終了時は専用設定のプロセスを閉じ、通常設定で再起動。普段の写真フォルダ93枚のタイルとサムネイル、通常の最近フォルダが表示され、検証用ワークスペースが混入していないことを確認した。保存設定削除の確認dialogとファイル操作中のworkspace無効化はコード実装のみで、その分岐の実操作は未検証。VoiceOver、macOS 14実機、新しい性能ベンチマークは実施していない。


## 作成日時・更新日時の列（2026-11-26）
`swift build`、`./scripts/build-app.sh`、コアテスト17件成功。新規テストは専用一時ファイルの作成日と更新日を異なる順序に設定し、created昇順／降順とmodified昇順を個別に検証。ワークスペース往復テストにもcreatedソートと表示列を追加し、旧JSONのvisibleColumns未指定を確認した。

実アプリで通常の写真フォルダ40項目を読み取り専用で表示し、パレットのcreated検索から日時2列を表示。年月日・時刻が両列に表示され、作成日時見出しで昇順／降順になること、見出し右クリックから作成日時だけを隠せることを確認。表示し直して名前の昇順へ戻し、再起動後にも両列が表示されることを確認した。保存JSONはvisibleColumns=[name,size,modified,created]、sortKey=name、sortAscending=true。写真に日時設定や書き込みは行っていない。ワークスペースの表示列復元はコアJSONと実装の確認で、名前付きワークスペースを切り替える実操作の再検証は未実施。


## ⌘＋／⌘−の表示サイズ変更（2026-11-26）
`swift build`、`./scripts/build-app.sh`、既存コアテスト17件に成功。表示だけの変更で新しい模倣テストは追加していない。

実アプリの写真一覧40項目で⌘＝による拡大、⌘−による縮小と最小段階での停止、⌘0による標準復帰を確認。Shift付きの⌘＋でも拡大できることを確認した。リストの文字と行高、タイルの画像領域・文字サイズが3段階で変わる実画面を確認。選択をURLで保持し、拡縮後にも選択写真が見えるようスクロールする最終修正を両表示で再確認した。終了時はリスト・標準サイズへ戻し、選択写真と並べ替え、日時列を保持。元の写真を書き換えていない。再起動後のサイズ保存は既存rowHeightの経路を利用し、今回のショートカットによる再起動試験は未実施。

最終ビルド起動時に、既知のフォルダ読み取り待ちが再現。sampleでメインスレッドはイベント待ち、DirectoryServiceの列挙とFolderWatcherの作成は別スレッドのopen待ちだった。⌘Oの標準フォルダ選択で同じ写真フォルダを開き直すと40項目が復帰し、その後に最終版の拡縮と選択可視化を確認した。OS側の待機の根本原因を特定・修正した意味ではない。


## ツールバーのアイコン統一（2026-11-26）
`swift build`、`./scripts/build-app.sh`、既存コアテスト17件に成功。視覚変更の模倣テストは追加していない。SF Symbolsを16pt・regular、ボタンを32×28ptに揃え、Quick Lookはviewfinder、コピーはsquare.on.square、情報パネルはinfo.circleへ変更。外観に追従するテンプレート画像と、オン状態の薄いアクセント背景を使用する。

実画面でライト／ダークの表示、写真40項目の一覧とのバランス、ラベルとショートカット付きのアクセシビリティ情報を確認。サイドバーと情報パネルはボタンクリックで非表示になり、キーボードで表示へ戻すとボタンのValueも0→1へ同期することを確認した。選択なしではQuick Lookとコピーが無効、写真選択でQuick Lookが有効になることを確認。コピーの実行、ファイルの変更は行っていない。

ダーク表示の確認後、ユーザーが現在の場所を操作していることを検出したため、その場所を以前の写真フォルダへ巻き戻していない。ツールバーのカスタマイズのドラッグ操作、VoiceOver、macOS 14実機は未検証。


## ／とホームでの件数表示の点滅（2026-11-26）
`swift build`、`./scripts/build-app.sh`、コアテスト20件に成功。追加の3件はroot／homeの通知範囲と祖先集約・欠落・root変更フラグ、同一スナップショット／更新日時変更／ファイル追加、実FSEventsによる深い場所の連続書き込み除外と直下追加の通知を確認する。既存の直接変更の監視テストも成功。

通常設定と操作ログを`--state-directory`で分離し、専用一時フォルダで検証。配下の既存ログに50回書き込む間、16回のAX取得で件数は3項目のみ。その後直下にadded.txtを作ると、手動更新なしで4項目へ増えた。原写真は変更していない。

`/`を表示し、ホームのLibrary/Cachesに作った専用一時領域へ60回連続書き込み。24回のAX取得では「4項目」のみで、「読み込み中…」へ変わらなかった。続けてパス入力の`~`でホームを表示し、同じ専用ログへさらに60回書き込み。24回のAX取得では「21項目」のみで安定。実画面も確認した。サンプリングは無期限の安定性保証やCPU性能測定ではない。

検証用プロセスを閉じ、作成した一時領域だけを削除。通常設定で開き直し、以前のDesktop・15項目と日時列が復元され、検証用の最近フォルダが混入していないことを確認。OS側のopen待ち、通知欠落の実機注入、外付けボリュームの切断は今回の検証対象外。


## フィルター項目がすべて無効になる回帰の修正（2026-11-26）
列見出し用に追加したPaneController.validateMenuItemが、列のrepresentedObjectを持たないフィルター／タブ項目にもfalseを返していた。列のアクションだけを検証し、それ以外の選択メニューを拒否しないよう修正。常時選択可能な種類ポップアップはautoenablesItems=falseを明示した。

`swift build`、`./scripts/build-app.sh`、既存コアテスト20件に成功。専用一時フォルダと隔離した設定で、メニューから全7項目を実際に選択して件数を確認した。RAW=1、JPEG=2、画像=4、動画=1、フォルダ=2、XMP=1、すべて=10。拡張子付きテキストの分類用fixtureであり、画像デコードの試験ではない。非同期反映後のフッターを待って判定した。

タイルでJPEGを選び、名前001と併用してDSC001.JPGの1件になること、Escで検索を解除できることを確認。2タブの一覧が両方有効で、空フォルダのタブへ移って0件になり、元のタブへ戻れることを確認した。列見出しメニューは「名前」だけ無効で、他の列は有効のまま。

専用設定のプロセスを閉じてfixtureだけを削除し、通常設定でDownloadsへ復帰。現在のJPEGフィルター・20項目が表示されることを確認した。ユーザーのファイルは変更していない。


## 拡大したタイルの隙間（2026-11-26）
`swift build`、`./scripts/build-app.sh`、既存コアテスト20件に成功。表示調整の模倣テストは追加せず、NSCollectionViewの実画面と操作で確認した。最初のビルドでlayout属性のIndexPathがoptionalであることを検出し、guardで検査するよう修正してからビルド成功。

Desktopの15項目を読み取り専用で利用。同じウィンドウ幅・拡大設定で、従来の2列から3列になり、フォルダ画像の大きさを保ったまま列間が詰まることを確認。標準では4列、コンパクトでは5列。短いフォルダ名、長い名前の中間省略、フォルダ／ファイルの説明行と選択枠を実画面で確認した。

選択なしから右矢印2回でmelonが選ばれ、3列目のScreenshotsの文字をクリックするとそのフォルダが選択されて情報パネルへ反映されることを確認。⌘−／⌘0／⌘＝でサイズ変更しても選択が残る。ウィンドウをズームして広げると拡大で7列になり、余白が均等に引き伸ばされないことを確認後、元の幅と拡大設定へ戻した。原写真やフォルダの内容は変更していない。新配置での実D&D、極端な件数でのUI性能、macOS 14実機は未検証。


## パスコピー・お気に入り追加・上下の余白（2026-11-26）
`swift build`、`./scripts/build-app.sh`（release・adhoc署名）成功。既存コアテスト20件が成功し、その後のシート形式への変更とタブの左右余白調整でもdebug／releaseビルドを確認。表示調整を模倣する単体テストは追加していない。

通常の設定・操作ログと隔離した一時領域を使用し、日本語と空白を含むフォルダ、空フォルダ、テキストファイルを作成。実ファイルを選択したままコピーアイコンを押し、⌘Lの欄を一度別の文字列に置換してから⌘Vすると、選択ファイルではなく現在のフォルダの絶対パスが入ることを確認。対向ペインのコピーアイコンでは操作対象が切り替わり、同じ手順で`/`が入ることを確認した。パス入力はReturnせずEscで戻した。

空のお気に入り見出しと＋が表示され、標準シートから検証用の空フォルダを選んで追加できることを確認。同じフォルダを再選択すると登録済みの通知が表示され、行は増えない。追加した行を押すと0項目のフォルダに移り、星のオン状態も同期した。保存JSONのfavoritesが1件であることも確認。初期のrunModal形式では確定ボタンが無効のままになる現象があり、beginSheetModalへ変更後に上記の実操作を完了した。OS側まで含む原因の断定はしていない。

狭い2ペイン、短いDesktopと`/`、長い日本語タブの中間省略、タブの閉じる操作、フッターの件数とフィルターを確認。常設の「準備完了」行がなく、左右のペインが下端まで伸び、通知の消去後も空の帯を残さない実画面を確認した。追加指摘に合わせ、タブ幅の余分な8ptを取り除き左右8pt・中央揃えとし、通常設定でDesktopの左右余白が揃う最終画面を確認。

検証用プロセスを終了して通常設定で再起動。通常のタブ・日時列・最近の場所が戻り、検証用のお気に入りや履歴が混入していないことを確認した。その後ユーザーが移動した`/`と対向Desktopを保持。原写真には書き込んでいない。複数フォルダの同時追加、再起動後のお気に入りのUI再検証、ファイル操作中の通知、VoiceOver、macOS 14実機は今回未検証。


## ホバー・お気に入りD&D・英語（2026-11-26）
`swift build`、`./scripts/build-app.sh`（release・adhoc署名）、`swift test`の3件、`swift test --package-path Packages/CoveCore`の21件に成功。root側のテストは日英の解決・フォールバック、251件のキー／%@の個数一致、パス内の%を含む引数、名前付きpasteboardからのfileURL取得とサイドバーの受け入れ範囲を確認。ユーザーのクリップボードや設定をテストから書き換えていない。コアの追加テストは専用一時フォルダで通常フォルダ・重複・通常ファイル・フォルダへのsymlink・不存在・非fileURLを検査し、原ファイルが不変であることを確認した。

実機UIは一時設定と4項目のfixtureで日本語からEnglishへ切替。メニュー、サイドバー、タブのツールチップ、AXラベル、日時列、フッター、フィルター全項目、情報パネルのプレビューなし／ImageIO取得不可が英語になることを確認。日本語のフォルダ名はそのまま残る。再起動後もEnglish設定を保持した。最終ビルドではsample.jpgを選択して検索語sampleを入力後に日本語へ戻し、検索語と選択1件、2タブ、場所、表示列が残ることを確認した。

実ドラッグは自動操作ツールがnoWindowsAvailableを返して開始できず、再試行を止めた。疑わしい前提はネイティブ座標dragの対応。ドロップのデータ／対象範囲／背景での属性検証はテスト済みだが、実際のポインターを使うD&Dとホバー中の影の撮影は未検証。Finderからの実ドロップも未検証。標準シートでフォルダを選んでも追加ボタンが無効の例を再観測し、キャンセルした。この実操作をお気に入り追加の成功として数えていない。

通常設定で開き直し、以前のホームと対向Desktop、日時列、最近の場所が復元され、検証用のタブや履歴が混入していないことを確認。OSの優先言語に従い英語表示となり、ユーザーが選択した項目を保持したまま終了。原写真は変更していない。今回のホバー調整後のライト外観、VoiceOver、macOS 14実機、転送中の言語切替ガードの実操作は未検証。


## 項目ホバー・お気に入り解除・Pane 2の列（2026-11-26）
`swift build`、releaseアプリ作成、rootテスト3件、コアテスト21件に成功。専用一時設定のサイドバーへA／日本語名Bを登録して起動し、Aを右クリック→Remove from FavoritesでAだけが消え、Bの行末の×でBも消えることを実操作で確認。表示中のsourceフォルダは変わらず、ファイル一覧の3項目は残った。保存JSONのfavoritesが空であること、元のA／Bディレクトリとテキストファイルが存在することを確認した。

ファイル一覧とタイルの両方を実画面で表示し、キーボードの選択と選択枠が保たれることを確認。ポインター移動の自動操作に制約があり、影そのものがホバーに追随する画面の検証は未完了。独自の影はタブ／ボタンから項目へ移した。

通常のPane 2はvisibleColumnsがnameのみだったため、既存のView→Columns→SizeとShow Created and Modified Datesから3列を追加。再起動後もname,size,modified,createdが保存され、Downloadsの40項目に容量・日時が表示されることを確認。狭いペインでは全列が同時に収まらず、横スクロールを使う。列設定の変更だけで、ユーザーの写真や日時は変更していない。


## 独立した左右・上下分割と確認なしの⌘Delete（2026-11-26）
`swift build`、releaseアプリ作成、`swift test`4件、コアテスト23件に成功。コアの追加2件は分割軸の切替、4個のコピー先番号と循環、4ペインのJSON往復、旧2ペインの復元、不正なペイン数／操作対象の拒否を確認。root追加1件はビュー未作成のPane 3へreloadしてもビューを作らず、元の密度・種類・日時ソート・表示列を保存できることを確認する。

専用一時フォルダA／B／C／Dと隔離した設定を利用。初回の⌘Deleteで検証ファイルをゴミ箱へ移した後、未表示ペインのreloadが未作成のcopyPathButtonを参照してクラッシュした。診断レポートのnil参照を特定してisViewLoadedの検査を追加し、未作成ペインの保存と初期化中の保存抑止も修正した。初回試験の30byteの一時ファイル1件はゴミ箱に残している。シェルからの復元試行はTCCで拒否されたため、それ以上アクセスせず、次の試験には別の専用ファイルを作成した。ユーザーの写真を検証用に削除していない。

修正後のリストとタイルで⌘Deleteを押すと、確認ダイアログを挟まず件数が減り、Done: Moving to Trashが表示された。⌘Zで同じファイルが戻り、クラッシュせず全ペインが更新された。最終版の隠しキー項目でも同じ動作を再確認。Fileメニューと右クリックのMove to Trash…は確認画面が出て、Cancelで残る。ファイル選択後に⌘Lへ入力して⌘Deleteを押すと入力文字が消え、ファイルは残ることを確認した。

旧2ペインのJSONから起動し、上段のタイル38pt設定と名前／容量列が追加ペインへ引き継がれることを確認。左右＋上下をオンにして4分割、左右をオフにして上下2分割、再び左右をオンにして4分割へ戻した。4個のヘッダー、一覧、フッターが実画面に表示される。高さ680ptで拡大タイルの画像・名前・容量が収まることを確認。

Pane 3をC、Pane 4をDへ変更し、Ctrl＋TabでA→B→C→Dの順に移動することを確認。Cの専用c.txtをF5でDへコピーし、Dの件数が1→2になり、両ファイルのSHA-256が一致。four-qaとして保存後、⌘2で1ペインへ変えてからワークスペースを選ぶと、A／B／C／D、4分割、各表示形式と密度、操作対象Pane 4が復元された。再起動でも同じ構成と対象番号が戻った。保存JSONでlayout=grid、4個分のvisibleColumns、rowHeightを確認した。

通常設定で起動し直し、Documents／Downloadsと追加した容量・日時列を維持して4分割にした。検証用の場所やワークスペースが通常設定に混入していないことを確認。通常画面のファイル行に影が描画される画面も確認したが、連続したポインター追随とタイルの影の実機操作は未検証。実D&D、転送中の分割無効化、VoiceOver、macOS 14実機、4ペインの性能ベンチマークは今回未検証。

## 空白の右クリックとペイン番号ショートカット（2026-11-26）
`swift build`、`swift test`4件、コアテスト23件、releaseアプリ作成に成功。専用一時フォルダで、リスト／タイルの空白を右クリックし、New Folderから名前を入力してそれぞれ作成できることを実画面とファイルシステムで確認。既存の検証用テキスト2件は内容を維持した。ファイル上の右クリックでは従来のOpen／Copy／Rename／Move to Trashメニューが表示された。

Pane 1を操作中に、空のPane 4に重なるThis folder is emptyを右クリックして作成し、Pane 4の場所にだけ作成されたことを確認。背景メニューは各ペインに紐づけ、実行時にそのペインを操作対象とする。最終版では名前入力後に戻るキーボードフォーカスもそのファイルビューに合わせる。

Control＋1／2／3／4を実際に押し、フォーカスがそれぞれFile List Pane 1／File Icons Pane 2／File List Pane 3／File List Pane 4へ移ることを確認。⌘2で1ペイン表示へ変更すると、GoのFocus Pane 2〜4は無効になり、Control＋4でも非表示ペインへ移らなかった。4ペインへ戻した後、検証用タブを閉じ、通常のDocuments／Downloads、ユーザーが設定したPane 2のタイル表示・情報パネルを維持して最終版を再起動した。

## 左下の新規フォルダ・Ghosttyボタン（2026-11-26）
`swift test`4件、コアテスト23件、releaseアプリ作成に成功。専用一時フォルダ「日本語 space ' $()」を使用。Pane 1を操作中にPane 4の新規フォルダボタンを押し、created-by-footerがPane 4の場所に作成され、操作対象・フォーカスもPane 4へ切り替わった。既存の検証用テキストは維持した。

4ペインに2個ずつボタンが存在することをAXツリーで確認。初期実装ではフッター自体が内容幅へ縮んで右寄せになったため、内部グループの固定だけでは解決しなかった。最終版ではフッター左右をペインに直接固定し、1ペインの実画面で左端の新規フォルダ／Ghosttyボタン、右端のフィルター、件数表示が同じ28pt行に収まることを確認。最終版の4ペインでの位置の再撮影は未実施。

当初のmacOS Terminal実装ではボタン／背景／フォルダ項目の3経路で起動したシェルのcwdを確認。その後のユーザー指定により実装と文言をGhosttyへ変更した。インストール済みGhostty 1.4.0のbundle identifierとフォルダ型の受け入れをInfo.plistで確認し、ボタンで親フォルダ、フォルダ項目のOpen in Ghosttyでchild folder、空フォルダの背景メニューでcreated-by-footerが開くことを、Ghosttyの子シェルのcwdでそれぞれ確認した。最初の親フォルダのシェルは後の再確認時には終了済みだったため、同時に3件存在することを条件にした検証スクリプトのassertは失敗した。各経路の起動先は個別の観測で確認済み。

Terminal画面への操作ツールアクセスは拒否されたため、別のUI自動化は使わず、ps／lsofの読み取りで作業ディレクトリを確認。検証用に開いた端末セッションと一時フォルダは残しており、既存の端末を終了させていない。Coveの検証用タブは閉じ、ユーザーが作業中に変更した最新のdevelopped・タイル表示・1ペイン構成・情報パネルを維持した。ユーザーの写真を検証用に作成／移動／削除していない。

## Material Icon組み込み・パス補完・Finder連携・CLI（2026-11-26）
`swift build`、コアテスト25件（`PathOpeningTests`含む）、GUIテスト9件（`MaterialIconThemeTests` 4件・`FileViewerEventsTests`含む）、`./scripts/build-app.sh`によるrelease版`build/Cove.app`生成に成功。

- **Material Icon Theme v5.40.0（MIT）**: 参照される全910種（ダーク＋ライト専用50種）のSVGを128×128 RGBA PNGへ変換（合計2.96 MiB、エラー0件・欠損0件）し、`Sources/Cove/MaterialIcons/`にマニフェスト・`LICENSE`と同梱、`THIRD_PARTY_LICENSES.md`と「Coveについて」パネルに著作権・MIT表示を追加。配布用`build/Cove.app/Contents/Resources/Cove_Cove.bundle`からの実ロードおよび合成PNGによる写真サムネイル差し替え維持を自動テストと検証スクリプトで確認した。
- **Finder連携（標準ファイルブラウザ）**: 実機（macOS 27.2.1）で`LSRegisterURL`の成功（`rc=0`）および`NSFileViewer`の設定（`dev.kyohei.cove`）と元状態（`nil`）への復元を確認。一方、`LSSetDefaultRoleHandlerForContentType`は`public.folder`に対して`.viewer`/`.editor`/`.all`および`com.apple.finder`指定のいずれも`-50 (paramErr)`を返すことを確認したため、`DefaultFileBrowser`は`public.folder`変更をベストエフォートとし`NSFileViewer`を確実に設定・復元して結果を正確に通知するよう修正した。
- **CLIランチャーと独立起動**: 専用一時ディレクトリで`scripts/install-cli.sh`の新規リンク作成・再実行時の冪等性・既存ファイル非上書き保護と`cove --help`を確認。独立`--state-directory`と専用一時サンプルフォルダを指定して`build/Cove.app`がウィンドウ1枚で正常起動・終了することを確認した。`screencapture`は画面収録権限の制約で失敗したため実画面撮影は未実施、また他アプリからの「Finderで表示」実操作は未検証。ユーザーのライブ設定・写真は変更していない。

## Open With固定（2026-11-26）
`swift build`、コアテスト25件、GUIテスト12件（`OpenWithTests` 3件・日英`LocalizationTests`含む）、`./scripts/build-app.sh`による`build/Cove.app`再ビルドに成功。`OpenWithPreferences`の正規化・重複排除・ピン留め／解除・拡張子別バッチ起動・欠損アプリ時のフォールバック・旧`state.json`後方互換・壊れたsymlinkに対するおすすめアプリ取得安全性を自動テストで確認した。最新`build/Cove.app`を再起動してプロセス更新を確認。右クリックサブメニューと`NSOpenPanel`チェックボックスのGUI実操作は未検証。

## バグ修正・UI改善パス（2026-11-26）
`swift test --package-path Packages/CoveCore`（30件成功）、`swift test`（24件成功）、`swift build`、`./scripts/build-app.sh release`（警告0件、adhoc署名）に成功。

- **CoveCoreバグ修正**: `FileOperations.duplicate(_:)`の非上書き連番命名（ファイル／ドット付きフォルダ／ドットファイル）、case-insensitive APFS上での安全な2段階`RENAME_EXCL`による大文字・小文字リネームとUndo、symlinkコピー時の誤った自己内包拒否修正、`FileKindFilter.rawExtensions`（14拡張子）を`MetadataService`・`ThumbnailPipeline`へ統一、ソート時の決定的な昇順名前タイブレーク、EXIF数値／露出時間整形、`OpenLocation`のパス正規化による同一フォルダ統合を単体テストで検証した。
- **GUI入力・ショートカット・メモリ修正**: `PaneController`の`hasMarkedText()`による日本語IME変換保護、⌘Zのレスポンダーチェーン分離（テキスト編集中は`NSWindow`のテキストUndo、ファイル一覧／タイルではファイルUndo）、修飾キーの厳密判定（`Opt+Space`や`Shift+⌘↓`等の誤奪取防止）、一覧ヘッダー／タイル余白ダブルクリックの誤起動防止、メニュー項目・コピー／ペーストのバリデーション、Quick Lookの非選択時トグルとペイン切替同期、`FileRowView.prepareForReuse()`のホバー残留修正、`BrowserWindowController.deinit`でのボリューム監視解除、言語切替・ワークスペース復元時の非表示ペイン遅延維持とUndo履歴保持を実装・テストした。
- **UI・操作性改善**: 親フォルダ移動時の元フォルダ自動選択、作成／リネーム／複製／コピー／復元項目の自動選択表示、ファイル名変更時の拡張子除外選択、リスト／タイルのタイプ選択、タブ前後切替（⇧⌘[／⇧⌘]）・中クリック閉じ・右クリックメニュー、サブフォルダD&Dと自己フォルダドロップ拒否、サイドバーのReturn移動・フォーカス復帰・右クリックメニュー、情報パネルの複数選択集計（合計容量・内訳）と非表示時I/O抑止・シンボリックリンク先表示、フォルダ統計の容量順ソート・コピー対応、操作履歴の新しい順整形表示／JSONL切替、コマンドパレットの関連度ランキングと操作拡充、タイル対応の「並べ替え」メニュー、フォルダの「新しいタブ／対向ペインで開く」、ホバー／アクティブペイン／フッター／空状態／等幅数字日付／お気に入り塗りつぶし星の調整を実装し、全`L("...")`リテラルの日英翻訳網羅を自動テストで検証した。
- **実機スモーク検証**: 専用一時ディレクトリと隔離`--state-directory`でrelease版`build/Cove.app/Contents/MacOS/cove-files`（`list`/`stats`/`hash`）および`Cove.app`の起動・`--folder`オープン・`state.json`保存・終了を確認。ユーザーの写真およびライブ設定には一切書き込んでいない。画面収録・実ポインターD&D・VoiceOverの目視操作は未検証。

## パンくずの Option+←→ 移動（2026-11-26）
`swift test`（26件成功、うち新規2件は`BreadcrumbTrail`の階層移動・枝切替リセット・`NSPathControl`の`.standard`配下トレイル保持と`.popUp`現在フォルダ表示を検証）、`swift build`、`./scripts/build-app.sh release`（警告0件）に成功。テキスト編集中は`validateMenuItem`で無効化し、単語単位カーソル移動（⌥←／⌥→）を妨げない構成とした。実キーボード操作の目視確認は未実施。

## ネスト可能なタグシステム（2026-11-26）
`swift test --package-path Packages/CoveCore`（32件成功）、`swift test`（28件成功）、`swift build`、`./scripts/build-app.sh release`（警告0件、adhoc署名）に成功。

- **CoveCore自動検証（新規2件）**: `TagCatalog`の任意深度ネスト、兄弟レベルの重複名拒否と異なる親での同名許可、自身・子孫配下への循環移動防止、`includeSubtagItems`オン時の重複排除カウントとオフ時の直下カウント、リネーム／移動時のパス移行、親タグ削除時の子孫・紐付け一括掃除、JSON往復永続化、および`DirectoryService.taggedEntries(forPaths:)`による非同期解決と未検出パス件数の算出を確認した。
- **GUI自動検証（新規2件＋翻訳監査）**: 隔離した一時ディレクトリ上の`TagStore`の永続化往復、`SidebarController.tagDropTarget`のタグ行ドロップ受け入れ／見出し・行間拒否、`PaneController`のネストタグ表示・`⌥←`/`⌥→`での親子タグ階層移動・`.standard`/`.popUp`両パンくず表示・非同期タグ項目読み込み・`SavedPane`の絶対パス互換、および追加した日英59組を含む全`L("...")`リテラルの翻訳キー・`%@`個数一致を確認した。
- **隔離スモークテスト**: 専用一時ディレクトリと`--state-directory`へネスト済み`tags.json`（`仕事 → 進行中／レビュー`）と一時サンプルファイル2件を配置し、release版`build/Cove.app`の起動・`state.json`保存・`tags.json`保持・正常終了を確認した。ライブの`~/Library/Application Support/Cove/`およびユーザー写真には一切変更を加えていない。
- **未検証**: 画面収録によるサイドバー／パンくず／タグチップの目視確認、実ポインターによるサイドバーおよびタグペインへのD&D、タグ作成・編集ダイアログと右クリックメニューのGUI実操作、VoiceOver。

## ⌘L パス入力フォーカスの回帰修正（2026-11-26）
`PaneController.focusPath()`内で`view.window?.makeFirstResponder(pathField)`の直後に`pathField.selectText(nil)`を呼んでいたため、AppKitが一度編集を終了して`controlTextDidEndEditing`を発火し、`locationMode == .path`の解除処理が直後に`pathField`を隠してパンくずへ戻す回帰が発生していた。`currentEditor()?.selectAll(nil)`へ切り替え（`focusSearch()`も同様に整理）、既に編集中に再度⌘Lを押した場合も現在パスで全選択状態を維持するよう修正した。`swift test`（29件成功、新規1件で⌘L初回／再実行／⌘F→⌘L切替／フォーカス離脱でのパンくず復帰を検証）、`swift build`、`./scripts/build-app.sh release`（警告0件）を確認済み。

## ビルドスクリプトの安定コード署名対応（2026-11-26）
`scripts/build-app.sh`が`COVE_CODESIGN_IDENTITY`未指定時にキーチェーンの有効な`Apple Development`証明書を自動選択し（未検出時は`-`へフォールバック）、`Contents/MacOS/cove-files`と`Cove.app`本体を署名するよう更新した。`./scripts/build-app.sh release`後に`codesign --verify --deep --strict`の成功、および`codesign --display -r -`で`cdhash`に依存しない安定したDesignated Requirement（`identifier "dev.kyohei.cove"`＋Apple証明書チェーン）が付与されることを確認した。再ビルドを挟んだTCCダイアログ非再表示の実運用確認は次回再ビルド起動時に確認する。

## 全体監査・ハードニングとUI改善パス（2026-11-26）
`CoveCore`全13ファイル・`Sources/Cove`全20ファイル・`Sources/CoveCLI`を精査し、検出したP0〜P2のバグとUI課題を修正して検証した。`swift test --package-path Packages/CoveCore`（37件成功、新規5件）、`swift test`（30件成功、新規1件＋既存拡張）、`swift build`、`./scripts/build-app.sh release`（警告0件）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **CoveCoreハードニング（`e9f28f6`）**: `FolderWatcher`の`FSEventStreamCreate`周囲への`withExtendedLifetime`追加（Release最適化でのUAF防止）・`/private/{tmp,var,etc}`削除イベントの純粋文字列正規化・`kFSEventStreamEventFlagUnmount`検知・`deinit`デッドロック回避、`MetadataService`の極端EXIF数値オーバーフロー防止・symlink/非通常ファイル拒否、`PhotoMetadata.formattedCaptureDate`のグレゴリオ暦明示、`FileEntry`のsymlink容量0正規化、`FileOperations`の`identity`欠損拒否・`exclusiveRename`の`errno`即捕捉と`ENOTSUP`明確化・`O_NOFOLLOW|O_NONBLOCK`による`sha256`と`O_APPEND|O_NOFOLLOW`ジャーナル・`done`ログ非致命化による`undoStack`詰まり防止・読取専用フォルダのステージング掃除、`ThumbnailCache`の並行再入保護と`renamex_np`原子キャッシュ公開、`TagCatalog`の破損JSON修復／循環解除／`Int.max`オーバーフロー防止／$O(T \log T + A)$最適化／パス移行修正、`DirectoryService`の`url.path`タイブレークと`statistics`の反復`autoreleasepool`・通常ファイル検証、`OpenLocation`のフォルダsymlinkオープン対応を実装・単体テストで検証した。
- **GUI・CLI修正とUI改善（`b2045ba`＋本パス）**: コマンドパレット／操作履歴ウィンドウ表示中に背景ペインへ`⌘⌫`・`⌥←`/`⌥→`・`⌘↑`/`⌘↓`等が誤発火する重大バグを`window?.isKeyWindow`厳密検査で修正、`⌘W`のフロントウィンドウ優先、`BrowserWindowController.activate`での不可視ペイン防御、`PaneFolderMonitor.stop()`によるタグ切替／折りたたみ／終了時のFSEvents確実停止、検索欄（`⌘F`）フォーカス中の右クリックフォーカス移行、`applyFilter`の`await`後選択復元によるクリック上書き防止、スプリット仕切りドラッグ時のインスペクタ／ツールバー同期、`SidebarController`のボリューム一覧非同期キャッシュ化とグループ見出し誤遷移修正・キーボード展開時の選択維持、`InspectorModel`のタグ一覧即時公開と変更なし時の再読込抑止、タグタブの色ドットと非選択タブコントラスト改善、タイル表示のサブフォルダD&Dとハイライト、タグタブの`⇧⌘T`復元・タグモード時のペースト／パスコピー／Ghostty／コマンドパレット整合、Quick Look矢印移動と再表示更新、生JSONL履歴の1,000行上限、`--folder ~/`展開、`cove-files`のJSON失敗時エラー伝播を実装・単体テストで検証した。
- **隔離スモーク検証**: 専用一時ディレクトリと`--state-directory`でrelease版`build/Cove.app/Contents/MacOS/cove-files`（`list`/`stats`/`hash`）および`Cove.app`の起動・`state.json`保存・正常終了を確認。ライブ設定とユーザー写真は変更していない。
- **未検証**: 画面収録による外観確認、実マウスでのD&D／スプリット仕切りドラッグ操作、Quick Look実パネル上の矢印移動、exFAT／FAT32実ボリューム上の`ENOTSUP`動作、VoiceOver。

## ペイン・フォルダのプリセット機能（2026-11-26）
`swift test --package-path Packages/CoveCore`（39件成功、新規2件）、`swift test`（31件成功、新規1件＋日英翻訳46組網羅確認）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **CoveCore自動検証（新規2件）**: `PanePresetCatalog`の作成・更新・重複名拒否・ペイン数不一致／相対パス拒否・複製連番命名・上下並べ替え・フォルダリネーム時のパス移行・JSON往復永続化、および重複ID／不正パス／ペイン数不一致を含む破損JSONの安全サニタイズを確認した。
- **GUI自動検証（新規1件＋翻訳監査）**: 隔離一時ファイル上の`PresetStore`永続化、`BrowserWindowController.applyPreset`による4ペイン／左右2ペインのレイアウト切替と全ペインのフォルダ一括オープン・新規タブオープン、`PresetMenuDelegate`による上位9件への`⌃⇧1〜9`ショートカット付与、およびサイドバーへのプリセット行反映を確認した。
- **隔離スモーク検証**: 専用一時ディレクトリと`--state-directory`へ`presets.json`を配置したrelease版`build/Cove.app`の起動・`presets.json`保持・`state.json`保存・正常終了を確認。ライブの`~/Library/Application Support/Cove/`およびユーザー写真は変更していない。
- **未検証**: プリセット編集ダイアログ（レイアウト切替・`NSOpenPanel`フォルダ選択）・サイドバー右クリックメニュー・`⌃⌘S`／`⌃⇧1〜9`の実GUI操作、画面収録による外観目視、VoiceOver。

## バグ修正・UI改善パス2（2026-11-26）
`swift test --package-path Packages/CoveCore`（39件成功）、`swift test`（33件成功）、`swift build`に成功し、2コミット（`40d6e98`、`51ee01b`）で反映した。

- **CoveCore・ビルド修正（`40d6e98`）**: `DirectoryService.entries(at:)`で`/tmp`・`/var`配下など親にシンボリックリンクを含むフォルダの一覧で`FileEntry.url`が`/private/...`へ乖離し、ファイル選択復元・親フォルダ戻り選択・同一フォルダD&D拒否が一致しなくなる不具合を修正（プリフェッチ済み属性を保ったまま要求フォルダ基準のパスを維持）。`PathCompletion`で先頭空白／改行をトリムしつつ末尾空白（名前に空白を含むフォルダ補完）を保持。`scripts/build-app.sh`で`public.item`（`LSHandlerRank = None`）を`Info.plist`へ追加して`cove <ファイル>`のLaunchServices受け入れに対応し、再ビルド時に旧バイナリと旧`Cove_Cove.bundle`を削除してからコピーするよう修正。
- **GUI修正とUI改善（`51ee01b`）**: プリセット編集ダイアログの4ペイン初期計測・英語幅拡張と入力値保持リトライループ、タグ作成／編集のエラー時入力保持、`NSPathControl`の`isEditable = false`・タグモード時の`url = nil`・狭い`.popUp`時のタグ階層メニュー構築、`BrowserWindow`によるサイドバー／インスペクタ／パンくずフォーカス時の`⌘Z`ファイルUndo委譲（テキスト編集中は既存テキストUndo維持）、`FileTable`／`FileGrid`からの`Esc`検索解除、タブ／ナビゲーション時のフォーカス復帰、`validateMenuItem`の`mainWindowKey && attachedSheet == nil`統一、ワークスペース復元／言語切替時の非表示ペイン監視停止とリソース解放、サイドバー選択強調時のアイコン・補助ラベル反転コントラストとタグ深さインデント上限、`⌘L`／`⌘P`の直接ファイルパス選択表示（検索クリア含む）、`showStatistics`世代管理とスピナー同期、`applyPreset`状態通知キャンセル保護、タグ未検出のみ時の空表示メッセージ、`ファイル > タグ`無選択時プレースホルダ、タブクリック死角解消と初期ホバー同期、タイル表示の可視項目ジャンプ抑止、Quick Look矢印修飾キー除外、`DefaultFileBrowser`自己復元ガードを実装し単体テストで検証した。

## ⌘I ディスク・フォルダ・項目の「情報を見る」（2026-11-26）
`swift test --package-path Packages/CoveCore`（41件成功、新規2件）、`swift test`（34件成功、新規1件＋共有ストアテストの直列化＋日英翻訳38組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`、`plutil -lint build/Cove.app/Contents/Info.plist`に成功。

- **実機ボリュームAPI検証**: 実機（macOS 27.2.1）のマウント済みボリューム（APFS内蔵 `/`、APFS外付け `/Volumes/ExternalHDD`、ExFAT外付け `/Volumes/ExternalSSD`）に対し、`URLResourceValues`と`statfs`の返り値を実測確認。ExFATで`volumeAvailableCapacityForImportantUsage`が`nil`ではなく`0`を返す挙動を確認し、`importantAvailable > rawAvailable`の場合のみパージ可能領域として加算する計算（`VolumeInfo.computeCapacities`）を実装した。
- **CoveCore自動検証（新規2件）**: ExFAT／APFS容量・パージ可能領域・使用済みバイト数計算、`DirectoryService.volumeInfo(at:)`・`itemInfo(at:)`による実ボリューム`/`および一時フォルダ・通常ファイル・ルート指しシンボリックリンク（リンク先をボリューム解決しない）の読み取り専用取得、非fileURL拒否を検証した。
- **GUI自動検証（新規1件）**: `BrowserWindowController.getInfoTargets()`によるサイドバー選択ボリューム・ペイン選択項目・無選択時カレントフォルダ／ボリューム・タグ空状態の解決、`GetInfoModel`のボリューム情報非同期取得、フォルダおよびフォルダ含む複数選択の再帰容量・項目数・拡張子別内訳計算（シンボリックリンク循環を追跡しない）、ExFAT／APFS表示整形、および`GetInfoWindow`の`Esc`クローズを検証した。
- **隔離スモーク検証**: 専用一時`--state-directory`でrelease版`build/Cove.app`を起動・`state.json`保存・正常終了すること、およびライブの`~/Library/Application Support/Cove/`が未変更であることを確認した。
- **未検証**: `⌘I`ウィンドウの実画面目視（ライト／ダーク外観、外付けExFAT SSDの実画面レイアウト、右クリック「情報を見る」実操作）、`cove <ファイル>`の実LaunchServices起動、VoiceOver。

## ゴミ箱表示（2026-11-26）
`swift test --package-path Packages/CoveCore`（42件成功、新規1件）、`swift test`（35件成功、新規1件＋日英翻訳10組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **実機API・TCC挙動確認**: macOS 27.2.1 実機で `FileManager.urls(for: .trashDirectory, in: .userDomainMask)` が `~/.Trash` を返し、外付けボリューム上の `.Trashes/501` を含めフルディスクアクセス未許可時は `NSCocoaErrorDomain Code=257`（`EPERM`）となること、また `com.apple.finder`（`/System/Library/CoreServices/Finder.app`）および `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`（`/System/Applications/System Settings.app`）の URL ハンドラ解決を確認した。
- **CoveCore自動検証（新規1件）**: 隔離一時ディレクトリで `DirectoryService.trashDirectories` のホーム＋外付け `.Trashes/<uid>` 収集、`trashEntries` の統合一覧・隠しファイル切替・権限拒否（`chmod 000`）時の `permissionDenied` 判定・部分読取時の不可件数報告、`isPathInTrash` の判定を検証した。
- **GUI自動検証（新規1件）**: サイドバーのゴミ箱行表示とドロップ検証（通常ファイル受け入れ・ゴミ箱内パス拒否）、ゴミ箱ビューのタブ／パンくず／`SavedPane`互換、ゴミ箱内でのペースト／フォルダパスコピー／二重ゴミ箱無効化、`⇧⌘T`でのゴミ箱タブ復元、`⌘I`ターゲット解決を検証した。
- **隔離スモーク検証**: 専用一時 `--state-directory` で release 版 `build/Cove.app` の起動・終了および `~/Library/Application Support/Cove/` 未変更を確認した。
- **未検証**: フルディスクアクセス許可後の実 `~/.Trash` / `.Trashes/<uid>` 一覧表示、サイドバー「ゴミ箱」への実ポインターD&D、「フルディスクアクセスを開く…」「Finderでゴミ箱を開く」ボタンの実クリック操作、画面収録による外観目視、VoiceOver。

## ゴミ箱を空にする・フルディスクアクセス案内改善（2026-11-26）
`swift test --package-path Packages/CoveCore`（43件成功、新規1件）、`swift test`（35件成功、既存ゴミ箱テスト拡張＋日英翻訳11組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **CoveCore自動検証（新規1件）**: 隔離一時ディレクトリで `FileOperations.emptyTrash` がゴミ箱外ディレクトリを `CoveError.unsupported` で拒否すること、検証済みゴミ箱（ホーム＋外付け `.Trashes/501`）直下の通常ファイル・読取専用サブフォルダ・シンボリックリンクを削除しつつゴミ箱ディレクトリ本体とシンボリックリンク先の実ファイル（ゴミ箱外）を保持すること、`operations.jsonl` に `begin:empty-trash`／`done:empty-trash` を記録し、削除済みの `.trash` Undo 項目のみ自動で掃除すること、および `.DS_Store` 単独時に 0 件扱いとなること・実ファイル 1 件またはユーザー隠しファイル 1 件＋`.DS_Store` の削除が 1 件として正確に数えられることを確認した。
- **GUI自動検証**: ゴミ箱バナー（`trashBar`）の通常フォルダ非表示、`emptyTrash(_:)` の `validateMenuItem`（メインウィンドウ非キー時無効）ガード、および日英翻訳キー・置換個数一致を確認した。
- **隔離スモーク検証**: 専用一時 `--state-directory` で release 版 `build/Cove.app` の起動・`state.json` 保存・終了およびライブ `~/Library/Application Support/Cove/` 未変更を確認した。
- **未検証**: 実 `~/.Trash` / `.Trashes/<uid>` を対象にした「ゴミ箱を空にする…」の実実行、クリティカル確認ダイアログ・ゴミ箱バナー・「Cove.appを表示」ボタンの GUI 実クリック操作、画面収録による外観目視、VoiceOver。

## フォルダサイズの一覧・タイル表示と容量ソート（2026-11-26）
`swift test --package-path Packages/CoveCore`（45件成功、新規2件）、`swift test`（36件成功、新規1件＋日英翻訳7組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **CoveCore自動検証（新規2件）**: `FolderSizeService` が POSIX `fts_open`（`FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV`）で再帰サイズを算出し `DirectoryService.statistics` と一致すること、シンボリックリンク循環・外部ディレクトリへのシンボリックリンク・通常ファイル・ボリュームルート `/` を安全に除外／拒否すること、読取不可サブフォルダ（`chmod 000`）で親走査を止めず `isPartial == true` を返すこと、更新日時ベースのキャッシュ一致／不一致と配下パス指定での祖先キャッシュ無効化、および `DirectoryService.sorted(..., by: "size", folderSizes:)` が算出済みフォルダを昇順／降順で並べ未算出フォルダを末尾へ配置することを確認した。
- **GUI自動検証（新規1件）**: `PaneController` が非同期にフォルダサイズを算出して容量列セルへ反映すること、外部リンクフォルダを「—」のまま保持すること、容量降順ソートで大きいフォルダが先頭に来ること、設定オフ時に「—」へ戻ること、および日英翻訳キー・置換個数一致を確認した。
- **隔離スモーク検証**: 専用一時 `--state-directory` で release 版 `build/Cove.app` の起動・`state.json` 保存・終了およびライブ `~/Library/Application Support/Cove/` 未変更を確認した。
- **未検証**: 大容量外付けストレージ上の実画面表示・スクロール追従・タイル表示目視、列見出し右クリックメニューと表示メニューの GUI 実操作、VoiceOver。

## ゴミ箱からの復元（元の場所に戻す・対向ペインへ復元・指定フォルダへ復元）（2026-11-27）
`swift test --package-path Packages/CoveCore`（46件成功、新規1件）、`swift test`（36件成功、ゴミ箱復元メニュー・ボタン検証追加＋日英翻訳18組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **実機 API・バイナリ形式確認**: macOS 27.2.1 実機で `getattrlist`（読み取り専用）により `/`（APFS）と `/Volumes/ExternalHDD`（APFS）が `VOL_CAP_INT_RENAME_EXCL` 対応、`/Volumes/ExternalSSD`（ExFAT）が非対応であることを確認。また実機の `~/Desktop/.DS_Store` が `Bud1` 形式であり、読み取り専用パーサー `DSStorePutBackReader.readRecords` が実データからレコードをクラッシュなく抽出できることを確認した。
- **CoveCore自動検証（新規1件）**: 隔離一時ディレクトリで `FileOperations` の再起動後相当（空の `undoStack`）からの `operations.jsonl` 参照による `putBackFromTrash`、同名ファイル既存時の非上書き拒否、`done:restore-trash` 監査ログ記録、元の場所不明のフォルダの任意フォルダ復元（`restoreFromTrash`）、ゴミ箱外元パスおよびゴミ箱内復元先の拒否、および合成 `Bud1` B-tree からの `ptbL`/`ptbN` 復元先解決を検証した。
- **GUI自動検証**: ゴミ箱バナーの復元ボタン状態、`putBackSelected`／`restoreSelectedToOtherPane`／`restoreSelectedToFolder` の `validateMenuItem` ガード、および日英翻訳キー・置換個数一致を確認した。
- **隔離スモーク検証**: 専用一時 `--state-directory` で release 版 `build/Cove.app` の起動・終了およびライブ `~/Library/Application Support/Cove/` 未変更を確認した。
- **未検証**: 実 `~/.Trash/.DS_Store` に含まれる Finder 削除項目の `ptbL`/`ptbN` 読み取り実機確認、異ボリューム間復元の実ストレージ試験、右クリックメニュー・ゴミ箱バナーボタン・`NSOpenPanel` の GUI 実操作、画面目視、VoiceOver。

## 外付けボリュームの取り出し（Eject）ボタン・メニュー（2026-11-27）
`swift test --package-path Packages/CoveCore`（46件成功、取り出し判定テスト拡張）、`swift test`（37件成功、新規1件＋日英翻訳6組追加網羅）、`swift build`、`./scripts/build-app.sh release`（警告0件、`Apple Development`署名）、`codesign --verify --deep --strict build/Cove.app`に成功。

- **実機ボリューム属性確認（読み取り専用）**: macOS 27.2.1 実機で `/`（`rootFS=true, internal=true`）、`/Volumes/ExternalHDD`（`rootFS=false, ejectable=false, removable=false, internal=false`）、`/Volumes/ExternalSSD`（`rootFS=false, ejectable=false, removable=false, internal=false`）の `URLResourceValues` を実測確認し、USB 外付け SSD／HDD でも確実に取り出しボタンが表示される `VolumeInfo.canEject` 判定を実装・単体テストした。
- **GUI自動検証（新規1件）**: サイドバーセルが起動ボリューム `/` には取り出しボタンを出さず、外付けボリューム行にのみ取り出しボタンを配置すること、選択行からの取り出し対象解決、`validateMenuItem` ガード、および日英翻訳キー・置換個数一致を確認した（ユーザーの接続中ドライブをテスト中にアンマウントしていない）。
- **隔離スモーク検証**: 専用一時 `--state-directory` で release 版 `build/Cove.app` の起動・終了およびライブ `~/Library/Application Support/Cove/` 未変更を確認した。
- **未検証**: 実外付けドライブに対する `NSWorkspace.unmountAndEjectDevice(at:)` の実アンマウント実行・使用中エラー時の表示、サイドバー取り出しボタンの画面目視と実クリック操作、VoiceOver。

### 詳細リストの行間とフォルダ展開（2026-11-27）

詳細リストの行送りをコンパクト26→22 pt（15.4%減）、標準32→26 pt（18.8%減）、大40→33 pt（17.5%減）に調整した。変更前は実アプリの行座標、変更後はAppKitの行座標と標準設定の実画面で確認した。回帰テストで既存の保存値、文字とアイコンのサイズ、タイル寸法の維持も確認した。

通常版と同じApple Development署名・指定要件の検証用アプリを `--state-directory` で起動し、一覧幅約1,000 ptと約600 ptで、薄い交互背景、選択色、同階層のアイコン位置、2段のインデント、容量と更新・作成日時の表示を確認した。幅に収まらない名前は中央を省略し、ツールチップとアクセシビリティには全名が残る。クリックと左右キーでの開閉、親を閉じたときの選択の移動、空・読取不可フォルダの表示、名前降順、⌘R、展開中の子フォルダへの外部書き込みの自動反映、子ファイルの改名・複製と操作後の選択、タイルへの切替を使い捨てデータで確認した。
