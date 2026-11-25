# 実機性能検証

2026-11-25 / MacBook Pro M4 Pro・14 cores・24GB / macOS 27.2.1 / Swift 6.4.2 / release build。

## 条件
内部APFSの専用一時ディレクトリで実行。元の写真や既存ファイルは変更しない。ファイル列挙のfixtureは1 byteの合成ファイル（ARW/JPGという拡張子のみ）で、画像の取得性能は示さない。ファイル生成直後なのでOSのpage cacheは制御されず、物理的cold cacheとは呼ばない。first-callはアプリの一覧キャッシュを使わない初回、repeatは同一プロセスで同じAPIを再実行した値。統計と検索は各1回、列挙は各2回の探索的計測で、分散やp95を表していない。
RSSは計測プロセス全体の操作終了後スナップショット。ピーク/増分/GUI使用量とは異なる。CPU user+system秒はJSONに収録。256MiBコピーは非sparseの合成データだが、FileManagerのAPFS clone最適化が働く可能性があり、外付けSSDの物理転送速度ではない。

## コア実測
| 操作 | キャッシュ条件 | 時間(ms) | 終了後RSS(MiB) |
|---|---|---:|---:|
| list-1000 | first-call/no-app-cache/OS-uncontrolled | 12.70 | 10.4 |
| list-1000 | repeat/no-app-cache/OS-uncontrolled | 9.83 | 11.0 |
| name-search-1000 | in-memory-snapshot | 3.74 | 12.2 |
| folder-statistics-1000 | OS-uncontrolled | 6.66 | 12.2 |
| list-10000 | first-call/no-app-cache/OS-uncontrolled | 108.97 | 26.7 |
| list-10000 | repeat/no-app-cache/OS-uncontrolled | 105.76 | 32.8 |
| name-search-10000 | in-memory-snapshot | 24.73 | 32.9 |
| folder-statistics-10000 | OS-uncontrolled | 76.56 | 33.0 |
| list-100000 | first-call/no-app-cache/OS-uncontrolled | 1158.83 | 168.5 |
| list-100000 | repeat/no-app-cache/OS-uncontrolled | 1174.44 | 232.2 |
| name-search-100000 | in-memory-snapshot | 225.55 | 232.3 |
| folder-statistics-100000 | OS-uncontrolled | 796.22 | 214.1 |
| sha256-256MiB | first-call/OS-uncontrolled | 93.19 | 215.2 |
| sha256-256MiB | repeat/OS-uncontrolled | 91.29 | 215.2 |
| verified-copy-256MiB | OS-uncontrolled/APFS-clone-possible/three-manifest-reads | 286.22 | 216.6 |

## 計測からの改善
初期計測では100k列挙後のRSSが約1.2GiB、コピー検証後は約1.9GiBまで増加。Foundation由来の一時オブジェクトの寿命、比較時の文字列生成、FileHandleチャンクの寿命が疑わしかったため、autoreleasepool境界、名前/拡張子の事前取得、属性cacheを保持しないURL値、チャンクごとの解放を導入。計測fixture生成にもpoolを追加したため、前後のRSS差はアプリ側変更だけの因果効果とは断定できない。改善後は100k repeat後232MiB、コピー検証後217MiBで、ハッシュの繰返しで256MiB単位の増加は見られなくなった。Rust/FFI導入は不要と判断するが、全負荷に対する性能達成を意味しない。

## GUI実動作
同じMac上でrelease版Cove.appを起動し、10,000件の実ファイル一覧と末尾名DSC009999の検索結果1件を確認。1/2ペイン切替、2ペイン表示、検索、Quick Look、タブ、ファイル操作中にUIの操作が可能。これは手動の機能確認であり応答時間の定量測定ではない。10k表示/検索後のアイドルsnapshotはpsでRSS約187MiB、CPU 0.0%（単発snapshot、時間平均ではない）。

## 未測定
実物Sony α1 II ARWのthumbnail/EXIF一括（単一サンプルの確認は下記）、QuickLookThumbnailingとExifToolの比較、SwiftUIとAppKitの描画比較、EXIF検索、4ペイン、外付けSSD・取り外し・真のcold I/O、GUI起動時間/描画時間/p95応答性、GUIのCPU/RSSピーク。これらは対応fixture/実装とInstruments計測を追加するまで合格扱いしない。

## 再現
`swift build -c release`後、`$(swift build -c release --show-bin-path)/cove-bench > benchmark-local/report.json`。先に`mkdir -p benchmark-local`。ベンチマークは専用一時ディレクトリだけを作成し終了時に除去する。[生データ](benchmark-2026-11-25.json)、[改善前の探索的データ](benchmark-before-memory-fix.json)。

## タイル追加時の単一RAW確認（2026-11-25）
Sony α1 IIのARW 1枚、58,654,720 bytes。ImageIOの埋め込みサムネイル経路で最大512pxを要求し、342×512pxのPNG 140,169 bytesを取得。抽出前後の元ファイルのSHA-256とmtimeが一致した。原画像からの自動生成オプションはfalse。
CLI起動からPNG保存まで1回の観測値は355.64ms。アプリのディスクキャッシュを通さないCLI経路で、OSキャッシュは未制御、抽出前にSHA-256で原ファイルを読んでいる。純粋な画像処理時間・cold I/O・GUIの初回表示時間・平均／p95を示す値ではない。
合成JPEG 80枚（縦／横混在）でタイル／プレビュー／表示切替を機能確認した。これは性能測定ではない。メモリ64MiB／256件とディスク256MiB／2048件はキャッシュ設定上限であり、プロセスRSSの実測上限ではない。RAW一括／スクロール応答時間／RSSピークの比較計測は今後行う。
