# shrike-lite

RP2040 + Renesas ForgeFPGA SLG47910V（Shrike-lite）向けの実験・ライブラリ置き場です。
公式リポジトリ: https://github.com/vicharak-in/shrike

## 内容

- `bridge/` — RP2040 ↔ SLG47910V 高速双方向ブリッジライブラリ。
  SPI 上にストリーム / メールボックス / レジスタの3チャネルを持ち、
  必要なチャネルだけを回路に組み込めます。FPGA core（Verilog）と
  RP2040 側 MicroPython ライブラリ、プロトコル仕様、実機テストを含みます。
  SCK 上限は従来版が 8MHz（推奨 6MHz、既定 4MHz）、SCK 同期版（生成時
  パラメータ `SCK_SYNC=1`）が 25MHz で、どちらも実機検証済みです。
  詳しくは [`bridge/README.md`](bridge/README.md) を参照してください。
- `7_seg_disp_drv/` — 7セグメントLED駆動の既存実装。

## 記事

- [Muse + Claude Code で SLG47910V の開発環境を整えた話](https://qiita.com/ttrsato/items/4e0319263fc7198e2164)
  — このリポジトリの `bridge/` を題材に、仕様から RTL・シミュレーション・
  合成・実機確認までを AI と回した開発環境の記録です。
