# 実装計画

1. Phase 0 — 環境/公式API確認、独立コア、合成1k/10k/100k一覧・ハッシュ/コピー・監視PoC。RAW実物/SSDは専用の実測記録を別途作る。
2. Phase 1 — NSTableView、2ペイン、タブ、場所/ボリューム、ナビゲーション、検索、実ファイル操作、安全ガード、Undo、Quick Look、DnD、状態復元。テストは一時ディレクトリ。初回納品はこの縦断版。
3. Phase 2 — NSCollectionView/ギャラリー、可視範囲制限/上限キャッシュ、ImageIO/QuickLookThumbnailing/ExifTool検証、SQLite、グループ、詳細統計、イベントテンプレート。
4. Phase 3/4 — 4ペイン/ワークスペース/タブ強化、承認制アクション/パレット/一括改名、指定範囲索引/EXIF検索/比較/転送キュー/差分バックアップ。各破壊操作は実行前計画確認。
5. Phase 5 — コールド/ウォーム実測、RSS/CPU/応答/起動時間、AppKitとSwiftUIの比較、最適化、アクセシビリティ/英語、署名/配布。アルゴリズム/I/O/キャッシュ/並列化でも不足したときだけ別言語の部分導入を検討。

## 完了基準
`swift build`とコアテスト成功。`scripts/build-app.sh`でCove.appを生成・起動。一時サンプルでナビゲーション/複数選択/コピー/リネーム/ゴミ箱/Undo/監視/Quick Lookを検証。docs/KNOWN_LIMITATIONS.mdとdocs/BENCHMARKS.mdに結果・未実装・制約を記録。実物RAW未計測を合格扱いしない。

## 2026-11-25進捗
Phase 0部分完了: 公式API調査、コア実ビルド/テスト、1k/10k/100k core計測とメモリ改善、安全copy、EXIF合成JPEG、FSEvents、Quick Look。RAW実物/SwiftUI比較/実D&D/SSDは保留。Phase 1は起動可能な初期版として基本操作を実装、全項目完了とはしない。次の作業は実物Sony ARWを使った読み取り専用検証とPhase 2のthumbnail/cache/gridの実装。

Phase 1のUI改善: ペイン上部2段化、個別タブ閉じる／オーバーフロー対応、切替式の場所／パス／検索、文字と余白の統一、容量の右寄せ、アクティブペインの強調、情報パネルの整列、アプリ内の外観切替を実装。フォルダ監視の開始・停止もUIスレッドから分離。写真プレビュー・グリッド・サムネイルキャッシュは今回の範囲に含めずPhase 2に残す。

Phase 2部分完了（タイル／サムネイル）: NSCollectionView、リストとの切替、選択維持・状態保存、可視範囲優先の2並列画像取得、上限付きメモリ／ディスクキャッシュ、情報パネルの画像プレビューを実装。合成JPEG群と実物Sony α1 II ARW 1枚を確認。ギャラリー／関連ファイル／イベント／SQLite／RAWバッチ計測は未完了。
