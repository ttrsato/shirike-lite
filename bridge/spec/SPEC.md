# 高速双方向ブリッジ仕様（案 v0.3、2026-12-12）

状態: v0.2 の方向をユーザーが承認（2026-12-12）。その後、FIFO 提供は
この FPGA に合わない（深さ8でも CLB 110/140 でアプリ回路の余地がない）
というユーザーの判断で、FIFOなし最小コアへ切り替え（v0.3、
プロトコル v2）。未決事項は既定値（フレーム255byte、GP14=irq_fast_n、
rst_n=PIN11、ライブラリは bridge/lib/）で進め、実測後に見直す。
リソース目標: コアは 140 CLB の大半をアプリ回路に残すこと。

## 目的

RP2040 と SLG47910V の間で、バイト列を双方向に高速転送できる
汎用ブリッジを作る。**単体プロジェクトではなく、再利用できる
ライブラリとして作る**（ユーザー指示、2026-12-12）。
今後の FPGA アプリ（表示、信号処理など）は、このライブラリを
組み込んで使う。

- RP2040 側: 最初は MicroPython + 割り込み。完成後に C 版を検討する。
  MicroPython 版と C 版で API の意味を揃える。
- 両取り（ユーザー指示、2026-12-12）: 大量データのスループットと、
  小さいデータの低レイテンシ往復の両方を狙う。チャネルを分ける。
  - ストリーム: 1byte 保持レジスタ＋直接ハンドシェイク＋バースト転送
    （大量データ用。コアに FIFO は持たない）
  - メールボックス: 固定長レジスタ窓（小さい制御・状態・イベント用。
    1フレームで往復が完結する）
- バッファリングはアプリ側の責務。必要ならアプリのデータ用 BRAM と
  兼ねて持つ。ブリッジ側では用意しない。
- FPGA 側: 50MHz 同期回路。SPI target + フレーム処理 + 割り込み出力。
  ピン接続（top）とブリッジ本体（core）を分離し、core は
  アプリ側回路にそのまま組み込める形にする。

## ライブラリ構成（案）

```
lib/
  PROTOCOL.md            # プロトコル仕様（版番号付き。FPGA/RP2040 共通の正）
  fpga/
    bridge_core.v        # 本体。SPI target + 保持レジスタ + IRQ + ユーザ IF
    spi_target.v         # 自作 SPI target（バイト単位、50MHz同期）
    sim/tb_bridge_core.v # core 単体 TB（自己チェック）
  rp2040/
    bridge.py            # MicroPython ライブラリ（Bridge クラス）
    test_bridge_mock.py  # Mac 上でモック SPI によるフレーミング単体テスト
  c/                     # 将来: bridge.c / bridge.h（MicroPython 版と同 API）
  CHANGELOG.md
bridge_loopback/         # ライブラリ利用例 1: エコー（検証用プロジェクト）
```

- ユーザ IF（FPGA 内）: バイトストリーム双方向、valid/ready ハンドシェイク。
  ```
  // RX: RP2040 -> ユーザ回路
  output [7:0] rx_data;  output rx_valid;  input rx_ready;
  // TX: ユーザ回路 -> RP2040
  input  [7:0] tx_data;  input tx_valid;   output tx_ready;
  ```
- パラメータ: なし（最小コア）。
- 版管理: STATUS のプロトコル版と `lib/CHANGELOG.md` を対応させる。
  プロトコルを変えたら版を上げ、FPGA/RP2040 両側を同時に更新する。

## なぜこの形か

- 接続は SPI 4本 + GPIO 2本しかない。SPI は全二重なので、
  1回の転送で送受信を同時に行うのが最も速い。
- FPGA は SPI target なので自分から転送を始められない。
  「送りたいデータがある」を GPIO 割り込みで RP2040 に知らせ、
  RP2040 がクロックを出して吸い出す。
- 既存実装の実測では 2byte 転送に約150µs（線路上16µs）かかっており、
  MicroPython の呼び出し・確保オーバーヘッドが支配的。
  したがって高速化の第一手はフレームを長くすること（バースト）と
  バッファの事前確保。SCK 高速化は第二手。

## ピン割り当て（案）

| 信号 | RP2040 | FPGAピン | 方向 | 備考 |
|---|---|---|---|---|
| spi_miso | GP0 | 6 | FPGA→RP2040 | spi_miso_en で OE 制御 |
| spi_ss_n | GP1 | 4 | RP2040→FPGA | |
| spi_sck | GP2 | 3 | RP2040→FPGA | Mode 0, MSB first |
| spi_mosi | GP3 | 5 | RP2040→FPGA | |
| irq_fast_n | GP14 | 18 | FPGA→RP2040 | メールボックス受信イベント用（v0.2 で方向変更案） |
| irq_n | GP15 | 17 | FPGA→RP2040 | TX 保持レジスタ満杯。アクティブ Low、レベル出力 |
| clk | - | OSC_CLK | - | 内蔵 50MHz |
| clk_en | - | OSC_EN | - | 常時 1 |
| rst_n | - | PIN11 (MISC) | - | 既存実装と同じ。FPGA_CORE_READY 代替は要検討 |

## プロトコル（案）

1フレーム = CS Low の間の連続転送。ヘッダ2byte + ペイロード最大255byte。

```
MOSI: [CMD] [LEN] [payload LEN byte]
MISO: [STATUS] [TX_AVAIL] [TX data LEN byte（不足分は 0x00）]
```

- CMD: 0x01 = XFER（payload を RX 保持レジスタへ、同時に TX 保持レジスタから出す）
       0x02 = READ（payload はダミー。RX へ入れない）
       0x03 = WRITE（MISO 側を無視し、TX から出さない）
       0x00 = STATUS（LEN=0。状態だけ読む）
       0x10 = MBOX（メールボックス。LEN=4 固定。payload 4byte を
              ユーザ回路のメールボックスレジスタへ書き、同時に
              MISO 側で応答レジスタ 4byte を返す）
- LEN: ペイロード長 0〜255
- STATUS bit: [7] TX 保持レジスタにデータあり（= irq 要因）
              [6] RX 保持レジスタ空き
              [5] 予約（0）
              [4] RX オーバーフロー（スティッキー、STATUS 読みでクリア）
              [3] 前フレームで TX アンダーラン
              [2:0] プロトコル版（=2）
- TX_AVAIL: TX 保持レジスタの占有（0 か 1）

### メールボックス（低レイテンシ用、v0.2 追加）

- 固定長 4byte レジスタ窓。フレームはヘッダ2byte + 4byte = 6byte で、
  送信と応答受信が1フレームで完結する（全二重）。
- FPGA ユーザ IF: `mbox_rx_data[31:0]` + `mbox_rx_valid`（受信パルス）、
  `mbox_tx_data[31:0]`（応答。ユーザ回路が常時提示しておく）。
  応答は前フレームまでに用意された値が返る（読み出しに1フレーム遅延が
  ある場合は STATUS で示すか、仕様で固定する。実装時に決める）。
- FPGA → RP2040 の小さいイベント通知は `irq_fast_n`（GP14）。
  ストリーム用 `irq_n` と分けることで、大量転送中でも小さいイベントを
  優先して拾える。RP2040 側は MBOX フレームで内容を読む。
- 用途例: 制御レジスタ設定、状態取得、トリガ、エラー通知。
  大量データはストリーム側を使うこと（メールボックスで代用しない）。

### ストリームのセマンティクス（v0.3、FIFO廃止）

- 経緯: FIFO 64byte×2 は FF 化して CLB 402/140 で超過。深さ8でも
  CLB 110/140 でアプリ回路の余地がないため、FIFO 提供自体をやめた。
  BRAM FIFO 版もシミュレーションまでは作ったが不採用。
- RX: ペイロードバイトは1byte保持レジスタに入り、ユーザー回路が
  受け取るまで `rx_valid`。次バイト到着時に満杯で未受取なら捨てて
  オーバーフロービットを立てる。
- TX: `tx_ready` は保持レジスタ空の間 High。前バイト完了直後に
  保持バイトが MISO へ確定してレジスタが空くので、ユーザー回路は
  転送中に次を補充できる。確定時点で空なら 0x00＋アンダーラン。
- 折り返しエコーは2byte遅延（先頭2byteアンダーラン、末尾2byteは
  保持レジスタに残り追加 READ で回収）。
- 検証用プロジェクト `bridge_loopback` はユーザ IF 折り返しエコー。

### RP2040 ライブラリ API（MicroPython 案）

```python
from bridge import Bridge
br = Bridge(baudrate=4_000_000)   # ピンは既定値（GP0-3, irq=GP15）
br.write(data)                    # bytes を送る（内部でフレーム分割）
data = br.read(n)                 # 最大 n byte 受信
rx = br.xfer(tx)                  # 全二重。送りながら受ける
st = br.status()                  # STATUS / TX_AVAIL
br.on_rx(callback)                # IRQ 経由の受信通知（コールバックは
                                  # メインループ文脈で呼ばれる）
resp = br.mbox(data4)             # メールボックス往復（4byte → 4byte）
br.on_event(callback)             # irq_fast_n 経由の小さいイベント通知
```

- バッファはライブラリ内部で事前確保し、呼び出しごとの確保を避ける。
- C 版も同じ意味の API（`bridge_write` / `bridge_read` / `bridge_xfer` /
  `bridge_status` / IRQ コールバック）にする。

### 割り込み

- irq_n は TX 保持レジスタ満杯の間 Low（レベル）。バースト中は
  確定と補充で切り替わるので、データ待ち判定はフレーム外で行う。
- RP2040 側ハンドラはフラグを立てて割り込みを止めるだけ。
  メインループが READ/XFER で吸い出し、空になったら
  ピンのレベルを確認して割り込みを再開する。

## 伝送方式の検討（2026-12-12）

接続は SPI 4本 + GPIO 2本しかない前提で比較した。

| 方式 | 概要 | 評価 |
|---|---|---|
| ハードウェア SPI（採用） | RP2040 SPI0 + FPGA 同期化ターゲット | 全二重、既存実績あり。MicroPython でも使える。v1 はこれ |
| SPI + PIO/DMA（オプション） | RP2040 PIO で SPI を生成し DMA で流す | CPU オーバーヘッドとフレーム間ギャップを削れる。C 版で本命。MicroPython でも PIO は使えるが DMA 連携は要確認 |
| 4bit 並列バス（将来実験） | MOSI/MISO/GP14/GP15 をデータ4本、SCK/CS を制御に転用し PIO 駆動 | 線路速度は最大（半二重ニブル転送）。ただし IRQ 線を失い、ヘッダ競合と検証負担が大きい。v1 ではやらない |
| UART / I2C | GPIO 2本で非同期/バス | 速度・全二重性で SPI に劣る。採用しない |
| SCK を FPGA クロックにする | SPI スレーブを SCK ドメインで動かす | 複数クロックでビットストリーム生成エラーになった経験あり。50MHz 同期化を維持する |

結論: v1 はハードウェア SPI + ストリーム/メールボックスの2チャネル。
速度が不足したら、まず PIO/DMA オプション、それでも不足したら
4bit 並列を別プロジェクトで実験する。

## 速度目標（案、実測で確定）

- SCK: 1 / 2 / 4 / 6 / 8 / 10 MHz をシミュレーションと実機で掃引し、
  エラーゼロの上限を決める。50MHz 同期化方式では半周期が
  3クロック（約8MHz）あたりが目安で、それ以上は保証しない。
- スループット: 255byte フレーム連続転送で実効 byte/s を測る。
  既存方式（2byte/約150µs ≒ 13kB/s）に対して桁違いを目指す。
- 割り込みレイテンシ: irq_n Low → CS Low までをオシロ/タイマで測る
  （既存実測 約250µs。ハンドラ軽量化でどこまで縮むか見る）。
- メールボックス往復レイテンシ: `br.mbox()` 呼び出しから応答が
  返るまでを測る。MicroPython では呼び出しオーバーヘッドが下限に
  なる見込みで、まず実測値を記録する（目標値は実測後に決める）。

## 実測結果（2026-12-13、実機ループバック）

- SCK掃引: 1MHz 80.2kB/s、2MHz 131.8kB/s、4MHz 191.1kB/s、
  **6MHz 231.9kB/s（OK）**、8MHz以上はビット化け。
  推奨SCKは6MHz、余裕を見れば4MHz。ライブラリ既定値は4MHz。
- 長時間: 6MHzで255byte×400フレーム（102kB）エコー照合 errors=0
  （照合込み208.3kB/s）。
- メールボックス: 6MHzで約275.6µs/フレーム
  （MicroPython呼び出しオーバーヘッドが支配的）。
- リソース: CLB 57/140、LUT5 254/1120、FF 190/1120、BRAM 0、
  WNS +6467ps（50MHz SDC）。
- 注意: 合成 `-widemux 5`（enableHardMultiplexerResources=true）だと
  ネットリストが壊れる。false固定＋合成後シミュレーション必須。
- v3（2026-12-13）: レジスタチャネル追加（2byte cmd+addr/データ、
  0x20-0x3F書込/0x40-0x5F読出、addr 0-31、コア内にレジスタファイル
  なし）。チャネル選択 ENABLE_STREAM/MBOX/REG パラメータ。
  合成は `-nolutram` も必須（-abc9で分散RAMセルが消える）。
  コンパクトspi_targetでコア117 LUT/158 FF、ループバックCLB 71/140。
  実機: 6MHz 241.5kB/s、REG/MBOX/エコーOK。

## 受け入れ条件（案）

シミュレーション（iverilog、自己チェック TB）:
- [ ] XFER / READ / WRITE / STATUS の各フレームが仕様通り動く
- [ ] 255byte フレーム、LEN=0、連続フレーム（CS 間隔最小）で化けない
- [ ] RX 保持満杯時のオーバーフロー、TX 空時のアンダーランが STATUS に出る
- [ ] irq_n が TX 保持満杯で Low、空で High に戻る
- [ ] SCK 掃引（TB パラメータ）で上限周波数を記録する
- [ ] TB は PASS/FAIL とエラー数を表示し、終了コードに反映する

実機（MicroPython）:
- [x] インクリメントパターン 100kB 以上を送受信してエラーゼロ（2026-12-13、6MHz）
- [x] SCK 掃引でエラーゼロ上限と実効スループットを記録する（6MHz、231.9kB/s）
- [x] 割り込み経由で FPGA→RP2040 方向の受信ができる（on_rx/on_event、2026-12-13）
- [x] Go Configure の Utilization / タイミング結果を記録する（CLB 57/140、WNS +6467ps）

## 未決事項

1. フレーム最大長 255byte でよいか（バッファは 257byte）
2. （解決済み）FIFO は持たない最小コアに切り替え（2026-12-12）
3. GP14 を irq_fast_n（FPGA→RP2040、メールボックスイベント用）に
   してよいか（v0.2 案。旧 attn 予備案から変更）
4. rst_n は PIN11 のままか、FPGA_CORE_READY に変えるか
5. `.ffpga` の XML 編集生成を試すか、GUI 手順書方式にするか
6. ライブラリ置き場はリポジトリ直下 `lib/` でよいか
