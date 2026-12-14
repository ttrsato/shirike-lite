# 6桁7セグメントLED駆動（Shrike-lite）

Shrike-lite（RP2040 + Renesas ForgeFPGA SLG47910V）で
6桁7セグメントLED（74HC595 経由）を駆動する実装です。
表示メモリを FPGA 内蔵 BRAM に持ち、RP2040 から SPI で
表示データを書き換えます。

記事: [6桁7セグメントLEDを Shrike-lite で駆動してみる](https://qiita.com/ttrsato/items/5ca75ded6481e5c57935)

## 構成

```
7_seg_disp_drv/
  ffpga/src/     # FPGA 側 Verilog（top、セグメント/コモン駆動、クロック分周）
  ffpga/lib/     # Renesas 公式 spi_target（WIDTH=16）
  ffpga/sim/     # テストベンチ
  RP2040/        # MicroPython 側（表示データ送信、デモ）
```

## ビルド

Go Configure プロジェクト（`.ffpga`）とビットストリームは
生成物のためリポジトリに含めていません。
Go Configure で SLG47910V のプロジェクトを作り、
`ffpga/src/` と `ffpga/lib/` のソースを登録して
ピン割り当て（記事参照）を行い、`FPGA_bitstream_MCU.bin` を
生成してください。OTP / FLASH 用ビットストリームは
書き込まないでください（OTP は一度きり）。

生成した `.bin` と `RP2040/` の `.py` を RP2040 の
USB マスストレージにコピーして実行します。

RP2040 ↔ FPGA の SPI は Mode 0、MSB first、16bit 転送、
MicroPython 側 SPI0 1MHz で動作確認しています。
