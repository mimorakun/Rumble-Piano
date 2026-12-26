# Rumble Piano 4.3 for Mac

Windows 版 Rumble Piano 4.3 を macOS 向けに書き直したアプリです（macOS 12 以降、Apple シリコン / Intel）。

## ビルドと起動

ターミナルでこのフォルダーを開いて実行します。初回は Xcode Command Line Tools が必要です（`xcode-select --install`）。

```bash
./build.sh
open "Rumble Piano.app"
```

`./build.sh --universal` で Apple シリコンと Intel の両対応になります。ビルドの最後に自動テストが走ります。
配布用の公証はしていないため、ほかの Mac でダウンロードして開くと警告が出ます。

## 使い方

1. コントローラーを Mac に接続します。名前と使えるモーターが「01 接続」に表示されます。
2. 「MIDIを開く」で `MIDI-demo.mid` などを選びます。
3. 「パート別設定」で各パートの担当モーターを選び、「適用」を押します。
4. 「演奏」を押します。音と振動がずれるときは「振動の遅延 ms」で調整します。

A S D F G H J K で鍵盤、Esc で停止。入力欄を編集中は、背景をクリックすると鍵盤に戻ります。
別のアプリに切り替えると停止します。

## 対応するコントローラー

- macOS が標準で対応するもの（DualSense、DualShock 4、Microsoft 純正の Xbox パッドなど）
- 他社製の Xbox One / Series 用有線パッド（USB）。macOS は対応していませんが、このアプリが USB で直接動かします。
  ドライバーの追加は不要です。このアプリの起動中だけ使え、ほかのゲームで使えるようにはなりません。

認識されないときは「接続の診断」を押し、表示された内容を確認してください。

## Windows 版との違い

| | Windows 版 | Mac 版 |
|---|---|---|
| 振動 | Windows.Gaming.Input / XInput | GameController + Core Haptics、他社製 Xbox パッドは USB 直結 |
| 方式の選択 | WGI / XInput を手動で選択 | 自動。トリガー振動の有無も表示 |
| MIDI 音源 | Windows の既定音源 | macOS 内蔵の GM 音源 |
| 振動の遅延の初期値 | +130 ms | 0 ms（音源が異なるため。値は保存） |
| 音声波形の更新 | 毎秒 1000 回 | 毎秒 500 回 |
| 追加 | — | 左右トリガーの入れ替え |

楽譜テキストと調整値ファイルの形式は Windows 版と共通です。調整値は
`~/Library/Application Support/RumblePiano/calibration.txt` に保存します。

## 確認状況

楽譜・MIDI 解析・同期・4 モーター割り当て・パルスのテストは、代替出力を使って macOS 上で自動実行しています。
内蔵音源の発音と音声ファイルの読み込みも確認しています。実機のコントローラーでの振動、体感の同期、パルスの音程は未検証です。
トリガーの左右が逆に振動する場合は「左右トリガーを入れ替える」を ON にしてください。
