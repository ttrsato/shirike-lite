# RP2040 ↔ SLG47910V 高速双方向ブリッジ

Shrike-lite（RP2040 + Renesas ForgeFPGA SLG47910V）向けの、
再利用できる高速双方向ブリッジライブラリです。
RP2040 と FPGA の接続は SPI 4本 + GPIO 2本だけです。

公式リポジトリ: https://github.com/vicharak-in/shrike

## プロトコル概要

1本の SPI 上で、用途の違う3種類の転送を使い分けます。
詳細は [`lib/PROTOCOL.md`](lib/PROTOCOL.md) を参照してください。

- **ストリーム**: 最大255バイトのバースト転送（大量データ用）。
  コアは FIFO を持たず、1バイト保持レジスタ + valid/ready
  ハンドシェイクでユーザー回路に直接渡します。
  バッファリングはアプリケーション側の責務です。
- **メールボックス**: 固定4バイトの往復（小さい転送の低遅延用）。
- **レジスタ**: 1バイト目がコマンド+アドレス、2バイト目がデータの
  固定2バイト形式。設定レジスタの読み書き用です。

3方式は `ENABLE_STREAM` / `ENABLE_MBOX` / `ENABLE_REG`
パラメータで必要なものだけを有効化でき、使わない回路は
合成で消えます。

ピン接続:

| 信号 | RP2040 | FPGAピン | 備考 |
|---|---|---|---|
| MISO | GP0 | 6 | 設定時 SPI_SO / CONFIG |
| CS (SS) | GP1 | 4 | 設定時 SPI_SS |
| SCK | GP2 | 3 | 設定時 SPI_SCLK |
| MOSI | GP3 | 5 | 設定時 SPI_SI |
| irq_fast_n | GP14 | 18 | メールボックスイベント。ヘッダにも出ている（0Ω抵抗） |
| irq_n | GP15 | 17 | ストリーム受信。ヘッダにも出ている（0Ω抵抗） |
| PWR / EN | GP12 / GP13 | - | FPGA 電源・有効化。転用しない |

## 実測（MicroPython、割り込み使用、実機ループバック）

- SCK 上限 8MHz（推奨 6MHz、ライブラリ既定 4MHz）。これは従来版（`SCK_SYNC=0`）の値で、
  SCK 同期版は 25MHz（下の節）
- 短い掃引測定: 6MHz で約249 kB/s、8MHz で約284 kB/s
- 102kB連続転送（255バイト×400フレーム、内容チェック付き）:
  6MHz で約214〜219 kB/s、8MHz で約227〜244 kB/s、いずれも errors=0
- メールボックス往復: 約265µs/フレーム
  （大半は MicroPython の呼び出しオーバーヘッド）
- ループバック回路の使用量: CLB 75/140

## C ライブラリ（Pico SDK）

`lib/c/` は、MicroPython 版 `lib/rp2040/bridge.py` と対になる API を持つ
RP2040 向け C ライブラリです。FPGA の読み込みも C から行えます。
API は [`lib/c/SPEC_C.md`](lib/c/SPEC_C.md) を参照してください。

```cmake
add_subdirectory(<path>/bridge/lib/c bridge)
target_link_libraries(<app> bridge)
pico_enable_stdio_uart(<app> 0)   # 必須
pico_enable_stdio_usb(<app> 1)
```

**UART stdio は必ず無効にしてください。** Pico SDK の既定の UART0 は
GP0 / GP1 を使い、bridge の MISO / CS と重なって信号が衝突しえます。

実測（2026-12-15、実機ループバック、errors=0、ストリームは
255バイト×400フレーム）:

| 項目 | C 版 | MicroPython 版 |
|---|---|---|
| ストリーム 6MHz指定（実5.68MHz） | 528.6 kB/s | 約214〜219 kB/s |
| ストリーム 8MHz指定（実7.81MHz） | 698.1 kB/s | 約227〜244 kB/s |
| メールボックス往復（実5.68MHz） | 13.1 µs | 約265 µs |
| レジスタ往復（実5.68MHz） | 5.8 µs | 未測定 |

上の表は既定の SPI ペリフェラルです。ストリームは線路上限の 7 割強で、
DMA の有無で速度が変わらないため、ペリフェラルがバイト間に入れる隙間が
原因と考えられます。

### PIO バックエンド（任意）

`cfg.use_pio = true` にすると、PIO がバイト間の隙間なしで SPI を
生成します（API は同じ）。

| 実 SCK | ストリーム |
|---|---|
| 4.000MHz | 449.9 kB/s |
| 5.997MHz（6MHz指定） | 644.5 kB/s |
| 7.8125MHz | 807.1 kB/s（SPI ペリフェラルは同じ周波数で 698.1 kB/s） |

5.997MHz での往復は、メールボックス 11.48 µs、レジスタ 5.54 µs です。
それでも線路上限（7.8125MHz で約969 kB/s）には届きません。

PIO の上限は 7.8125MHz です。8.000MHz ちょうどは実機でデータ誤りが
出たため、初期化でエラーにしています（原因は未切り分け）。

実機テストプログラムは `bridge_loopback/c/` にあります。下の手順で
生成した `export/FPGA_bitstream_MCU.bin` を、ビルド時に UF2 へ
埋め込みます（`PICO_SDK_PATH` が必要）。

```sh
cmake -S bridge/bridge_loopback/c -B bridge/bridge_loopback/c/build -G Ninja
cmake --build bridge/bridge_loopback/c/build
```

`build/bridge_hwtest.uf2` を BOOTSEL で書き込み、USB シリアルを開くと
測定が始まります。書き込むと MicroPython は置き換わるので、戻すには
公式リリースの `shrike-lite-micropython.uf2` を書き戻してください。

### SCK 同期版（`SCK_SYNC=1`、任意）

コアの生成時パラメータ `SCK_SYNC=1` にすると、シフトレジスタを SCK の立ち上がりで
動かします（SCK は Logic-As-Clock 経由のクロックになります）。stream / メールボックス /
レジスタ / STATUS がすべて使え、ポートとハンドシェイクは従来版と同じです。
違いは次のとおりです（詳細は [`lib/PROTOCOL.md`](lib/PROTOCOL.md)）。

- **SCK 上限 25MHz**（PIO バックエンドで使う。31.25MHz は不可）。MISO の取り込み位置は
  `sck_sync = true` のとき周波数で自動切り替えします（実周波数 8MHz 以下は EARLY、
  それより上は LATE。明示指定も可）。
- **レジスタは 3 バイトフレーム**（cmd+addr、ダミー、データ。従来版は 2 バイト）。
  ライブラリが吸収するので API は変わりません。
- 使うチャネルによっては CLB が増えます（全チャネル + レジスタ 32 本 × 6bit で 111/140、
  従来版は 99/140。ループバック用トップでの比較）。

実測（実機ループバック、25MHz・LATE、255バイト×400フレーム、failures=0）:

| 項目 | 値 |
|---|---|
| ストリーム（転送のみの計時） | 2227.8 kB/s |
| ストリーム（照合込みの計時） | 1878.8 kB/s |
| メールボックス往復 | 5.46 µs |
| レジスタ読み出し往復 | 3.98 µs |

ループバック回路と測定プログラムは `sck_sync/integ/` にあります。

```sh
sh bridge/sck_sync/integ/build.sh all_sck 1 1 1 1 40 5 6   # FPGA（.bin）
cmake -S bridge/sck_sync/integ/c -B bridge/sck_sync/integ/c/build -G Ninja   # UF2
```

## 構成

```
bridge/
  lib/
    fpga/bridge_core.v    # ブリッジコア（Verilog、SCK_SYNC で下の 2 つを選ぶ）
    fpga/bridge_core_std.v / bridge_core_sck.v / spi_front_sck.v   # 従来版 / SCK 同期版
    fpga/spi_target.v     # SPI target（自作）
    fpga/sim/             # 自己チェック式テストベンチ
    rp2040/bridge.py      # RP2040 側 MicroPython ライブラリ
    c/                    # RP2040 側 C ライブラリ（Pico SDK、sim/ あり）
    PROTOCOL.md           # プロトコル仕様
    CHANGELOG.md
  bridge_loopback/        # 実機ループバック確認用の回路とテスト
  sck_sync/integ/         # SCK 同期版のループバック回路、テストベンチ、測定プログラム
    c/                    # C ライブラリの実機テストプログラム
  spec/SPEC.md            # 設計仕様と実測結果
  tools/
    gen_ffpga.py          # Go Configure プロジェクト (.ffpga) を生成
    build_bitstream.sh    # .ffpga から .bin を生成（GUI なし）
    ffpga_checksum.py     # .ffpga の nvmData チェックサム再計算
    run_hw_test.sh        # mpremote で実機テストを実行
```

## ビルドと実機テスト

前提: Go Configure Software Hub、Icarus Verilog（`iverilog` / `vvp`）、
mpremote。スクリプトは macOS を想定しています
（Go Configure の場所は環境変数 `GP6` で変更できます）。

`.ffpga` は生成物なのでリポジトリに含めていません。
クローン後、リポジトリ直下で次を実行して生成してください。

```sh
python3 bridge/tools/gen_ffpga.py bridge/bridge_loopback/bridge_loopback.ffpga
sh bridge/tools/build_bitstream.sh \
  bridge/bridge_loopback/bridge_loopback.ffpga bridge/bridge_loopback/export
```

生成された `FPGA_bitstream_MCU.bin` と実機で実行する `.py` を
RP2040 の USB マスストレージ（`/Volumes/NO NAME/`）にコピーするか、
mpremote で実行します。

```sh
sh bridge/tools/run_hw_test.sh
```

RTL のシミュレーションは自己チェック式テストベンチで
PASS/FAIL を表示します。VCD は既定で出しません（巨大になるため）。

## 合成時の注意

- `.ffpga` の `enableHardMultiplexerResources` は `false` にすること。
  `true`（合成 `-widemux 5`）では合成後ネットリストが RTL と違う
  動作になる実績があります（ペイロード全ゼロ）。
- 合成の追加引数に `-nolutram` を入れること。`-abc9` 下では
  分散RAM（LUTRAM）の下位ビットが消える実績があります。
- ビルドしたら合成後ネットリスト（`post_synth_results.v`）の
  シミュレーションも実行すること。RTL テストベンチの PASS だけでは
  合成不良を捕まえられません。
- クロック: 従来版（`SCK_SYNC=0`）は全回路 50MHz 同期（内蔵 OSC）です。
  SCK 同期版（`SCK_SYNC=1`）は、OSC 50MHz と SCK の立ち上がり
  （Logic-As-Clock 経由）の 2 本のクロックツリーで動かし、両者は
  `set_clock_groups -asynchronous` で非同期扱いにします。SCK の
  立ち上がりと立ち下がりの両方を使う構成はクロックツリーが 3 本になり、
  配置に失敗します。分周クロックも作らないこと。
- トップモジュールのピンには `(* iopad_external_pin *)`、
  クロック入力には `(* iopad_external_pin, clkbuf_inhibit *)` を付け、
  GPIO 出力には信号ごとに個別の `_oe` 端子を用意すること。

## 安全ルール

- ビットストリームは `FPGA_bitstream_MCU.bin` のみ使うこと。
  OTP / FLASH 用は書き込まないこと（OTP は一度きり）。
- GP12（PWR）/ GP13（EN）を汎用 GPIO に転用しないこと。
- GP14 / GP15 はヘッダにも出ているので、外部回路と競合させないこと。
- MicroPython の割り込みハンドラ内では SPI 転送やメモリ確保を
  しないこと。フラグを立てるだけにして、本処理はメインループで
  行い、バッファは事前に確保して使い回すこと。

## 記事

- [Muse + Claude Code で SLG47910V の開発環境を整えた話](https://qiita.com/ttrsato/items/4e0319263fc7198e2164)
  — このブリッジを題材に、仕様から実機確認までを AI と回した開発環境の記録
- [6桁7セグメントLEDを Shrike-lite で駆動してみる](https://qiita.com/ttrsato/items/5ca75ded6481e5c57935)
  — 前作（`../7_seg_disp_drv/`）
