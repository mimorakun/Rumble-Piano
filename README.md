# Rumble Piano 4.3

MIDIを再生しながら、パートごとにゲームコントローラーの振動モーターを割り当てられる Windows アプリです。対応機種と Windows.Gaming.Input を使うと、本体の左右に加えて、左右トリガーにも割り当てられます。

## ビルド

64 ビット版の Windows 10 または 11 で、このフォルダーを PowerShell で開き、`./Build.ps1` を実行します。ビルドには Windows の .NET Framework 4.x コンパイラーと WinRT メタデータを使います。生成された `RumblePiano4.3.exe` を起動してください。

## 使い方

1. コントローラーを接続し、「接続を確認」を押します。
2. 「MIDIを開く」で `MIDI-demo.mid` などを選びます。
3. 「パート別設定」で各パートの担当モーターを選び、「適用」を押します。
4. 「演奏」を押します。音声と振動のずれは、振動の遅延設定で調整できます。

詳しい操作と対応機能は [はじめに.txt](はじめに.txt) を参照してください。

## Android 版

スマホ本体の振動モーターで演奏する Android アプリは [android/README.md](android/README.md) を参照してください。
