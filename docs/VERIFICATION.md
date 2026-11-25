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
