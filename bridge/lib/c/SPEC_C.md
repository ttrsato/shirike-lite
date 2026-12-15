# Shrike-lite Bridge C ライブラリ仕様

RP2040 ↔ SLG47910V ブリッジ（プロトコル v3、`../PROTOCOL.md`）の
C 版ライブラリ。MicroPython 版（`../rp2040/bridge.py`）と対になる
API を Pico SDK 向けに提供し、フレーム間ギャップと呼び出し
オーバーヘッドを削って、線路速度（SCK 上限 8MHz、推奨 6MHz）に
近づけることが目的。

状態: 実装済み。実機テスト全項目合格（2026-12-15）。

## 前提と方針

- 対象は Pico SDK（CMake）。Arduino 版は初版の範囲外。
- プロトコルは v3 のまま変更しない。FPGA 側回路・ビットストリームは
  MicroPython 版と共通。
- 同期 API のみ。非同期（DMA 完了コールバック）は持たない。
- 既定は RP2040 の SPI ペリフェラル。`use_pio` で PIO バックエンドを
  選べる（API とセマンティクスは同じ。「PIO バックエンド」節）。
- バッファは呼び出し側が用意する。ライブラリ内では動的確保しない
  （フレーム用作業バッファは構造体に静的保持）。
- **UART stdio の無効化が必須**。Pico SDK は既定で UART0 の
  stdio が有効で、GP0（TX）/ GP1（RX）を使う。これは bridge の
  MISO / CS と重なり、信号が衝突しうる。アプリの CMakeLists で
  `pico_enable_stdio_uart(<target> 0)` とし、stdio は USB のみ
  使うこと。このボードの C アプリ全般に当てはまる。
- 割り込みハンドラ内では SPI 転送をしない。フラグを立てて
  `bridge_poll()` でメインループ文脈からコールバックする
  （MicroPython 版と同じ方式）。ただし登録時点で割り込み線が
  既に Low の場合は、最初の `bridge_poll()` で dispatch する
  （MicroPython 版は次の立ち下がりまで通知されない。C 版で改善）。

## 配置

```
bridge/lib/c/
  include/bridge.h      公開ヘッダ
  src/bridge.c          初期化と 3 チャネルの API
  src/bridge_frame.c    1 フレームの CS 操作と転送
  src/bridge_irq.c      割り込みと bridge_poll
  src/bridge_load.c     FPGA 読み込み
  src/bridge_pio.c      PIO バックエンド
  src/bridge_spi.pio    PIO プログラム
  sim/                  PIO 波形のテストベンチ
  src/bridge_internal.h 内部共有定義
  CMakeLists.txt        ライブラリ定義（add_subdirectory で取り込む）
  SPEC_C.md             本書
bridge/bridge_loopback/c/
  CMakeLists.txt        実機テスト（UF2 生成）
  main.c                ループバック測定
  gen_bitstream.cmake   .bin から bitstream.h を生成
  build/                出力先（bitstream.h、UF2。git 管理外）
```

## API

```c
typedef struct bridge bridge_t;

typedef struct {
    spi_inst_t *spi;        // 既定 spi0
    uint baudrate;          // 既定 4MHz、推奨 6MHz。上限 8MHz
                            // （use_pio では 7.8125MHz）
    uint pin_miso;          // 既定 GP0
    uint pin_cs;            // 既定 GP1
    uint pin_sck;           // 既定 GP2
    uint pin_mosi;          // 既定 GP3
    uint pin_irq;           // 既定 GP15 (irq_n)
    uint pin_irq_fast;      // 既定 GP14 (irq_fast_n)
    bool use_dma;           // ストリーム転送に DMA を使うか（既定 true）
    uint32_t cs_hold_us;    // 各フレーム後に CS High を保つ追加時間（既定 0）
    bool use_pio;           // PIO バックエンドを使う（既定 false）
    bool sck_sync;          // SCK 同期版 FPGA 向け: use_pio の上限を 25MHz に、
                            // REG を 3 バイトフレームに（既定 false）
    bridge_miso_sample_t miso_sample; // use_pio の MISO 取り込み位置
                            // （既定 BRIDGE_MISO_SAMPLE_AUTO）
} bridge_config_t;

#define BRIDGE_CONFIG_DEFAULT { ... }   // 上記の既定値

// 初期化。SPI・GPIO・DMA チャネル（2本）を確保する。
// 戻り値: 0 成功、負値 エラー（DMA チャネル不足など）
int bridge_init(bridge_t *b, const bridge_config_t *cfg);

// 終了処理。SPI・DMA・割り込みを解放し、再初期化できる状態に戻す。
// SCK 掃引や DMA 有効/無効の比較など、設定を変えての再初期化用。
int bridge_deinit(bridge_t *b);

// FPGA へビットストリームを読み込む（MicroPython 版 load_fpga 相当）。
// data/len は .bin の内容そのもの。bridge_init より前に呼ぶこと
// （読み込み中は SPI 設定が異なるため）。詳細は「FPGA 読み込み」節。
int bridge_load_fpga(const uint8_t *data, size_t len);

// --- ストリーム ---
// data を 255byte フレームに分割して送る。FPGA 側が受け取り切れない
// バイトは捨てられ、STATUS bit4（オーバーフロー）が立つ。
int bridge_write(bridge_t *b, const uint8_t *data, size_t len);
// n byte 読む。供給が間に合わない分は 0x00（アンダーラン）。
int bridge_read(bridge_t *b, uint8_t *out, size_t n);
// 全二重。len byte 送り、同数を out に受ける（in/out 同一バッファ可）。
int bridge_xfer(bridge_t *b, const uint8_t *in, uint8_t *out, size_t len);

// STATUS を読む。スティッキービット（オーバーフロー等）をクリアする。
// tx_avail は TX 保持レジスタの占有（0/1）で、残量ではない。
int bridge_status(bridge_t *b, uint8_t *status, uint8_t *tx_avail);

// --- メールボックス ---
// 4byte 往復。応答はフレーム開始前に FPGA 側が提示していた値。
int bridge_mbox(bridge_t *b, const uint8_t in[4], uint8_t out[4]);

// --- レジスタ ---
// addr 0-31。write は旧値を old_out に返す（NULL 可）。
int bridge_reg_write(bridge_t *b, uint addr, uint8_t data, uint8_t *old_out);
int bridge_reg_read(bridge_t *b, uint addr, uint8_t *data_out);

// 直近フレームの STATUS（レジスタフレーム含む全 API で更新）。
uint8_t bridge_last_status(const bridge_t *b);

// bridge_init で実際に設定された SCK 周波数（Hz、指定値以下）。
uint bridge_baudrate(const bridge_t *b);
// 使用中の MISO 取り込み位置（AUTO を解決した LATE / EARLY）。未初期化は AUTO。
bridge_miso_sample_t bridge_miso_sample(const bridge_t *b);

// --- 割り込み ---
typedef void (*bridge_callback_t)(bridge_t *b, void *user);
void bridge_on_rx(bridge_t *b, bridge_callback_t cb, void *user);
void bridge_on_event(bridge_t *b, bridge_callback_t cb, void *user);
// メインループから呼ぶ。保留中のコールバックを dispatch し、
// 割り込みを再アームする。戻り値は dispatch 数。
int bridge_poll(bridge_t *b);
```

MicroPython 版との対応:

| MicroPython | C | 備考 |
|---|---|---|
| `Bridge(baudrate=...)` | `bridge_init` | 設定は構造体 |
| `load_fpga(path)` | `bridge_load_fpga(data, len)` | ファイルでなくメモリ上の .bin |
| `write/read/xfer` | `bridge_write/read/xfer` | read は呼び出し側バッファへ |
| `status()` | `bridge_status` | |
| `mbox(b4)` | `bridge_mbox` | |
| `reg_write/reg_read` | `bridge_reg_write/read` | 範囲外 addr はエラー戻り値 |
| `on_rx/on_event/poll` | `bridge_on_rx/on_event/poll` | user ポインタ追加 |
| `last_status` | `bridge_last_status` | |
| （なし） | `bridge_baudrate` | 実 SCK 周波数 |

## 制限とエラー戻り値

インスタンスは 1 つだけで、`bridge_init` を呼んだコアから使う。
int を返す関数は、成功で 0（`bridge_poll` は dispatch 数）、失敗で
負値を返す。

| 値 | 名前 | 意味 |
|---|---|---|
| -1 | `BRIDGE_ERR_ARG` | 引数・設定の不正（GP12/13 の指定、上限を超える周波数など） |
| -2 | `BRIDGE_ERR_NO_DMA` | DMA チャネル不足 |
| -3 | `BRIDGE_ERR_NOT_INIT` | 未初期化 |
| -4 | `BRIDGE_ERR_BUSY` | 初期化済みのインスタンスがある |
| -5 | `BRIDGE_ERR_NO_PIO` | PIO のステートマシンか命令領域に空きがない |

## 転送方式

- レジスタ（2byte、`sck_sync` では 3byte）・メールボックス（6byte）・STATUS（2byte）は
  `spi_write_read_blocking`。DMA のセットアップ費用の方が大きい。
- ストリームはフレーム長で切り替える。閾値（初期値 32byte）以上は
  DMA（TX/RX 2チャネル、`dma_start_channel_mask` で同時開始、
  RX 完了待ち）、未満はブロッキング転送。閾値は
  `BRIDGE_DMA_THRESHOLD` で変更できる。
- CS は GPIO 制御。DMA 完了後に CS を上げる。CS の各エッジの前後に
  `BRIDGE_CS_GUARD_CYCLES`（32 サイクル、約 256ns）の待ちを置く。
  FPGA は CS を 50MHz クロックで同期化するため。フレーム間の追加時間は
  `cs_hold_us` で指定できる（実機テストは 0 で合格）。
- DMA 転送中も同期 API としてブロックする（CPU は待つだけ）。
  将来の非同期化に備え、内部は「開始」と「完了待ち」に分けて書く。

## PIO バックエンド

PIO のステートマシン 1 台で SPI mode 0 を生成し、バイト間の隙間を
なくす。CS、DMA、閾値の扱いは SPI ペリフェラル版と同じ。空いている
ステートマシンを使い、`bridge_deinit` で解放する。

- 1 ビット 4 サイクル。分周は指定周波数を超えないように切り上げる。
- MISO は SCK の立ち上がりではなく、High の終わりで取り込む。FPGA は
  SCK を 50MHz で同期化するため、MISO の更新が立ち下がりの 20〜60ns
  後になる（`sim/` を参照）。
- `baudrate` の上限は 7,812,500（`BRIDGE_PIO_MAX_BAUDRATE`）。
  実機で 8.000MHz ちょうどはデータ誤りが出た（255byte×400 フレームで
  133 フレーム、メールボックス 117/1000、レジスタ 46/1000）。分数分周の
  ジッタか FPGA 側の上限かは切り分けていない。

### SCK 同期版 FPGA 向けの設定（`sck_sync`）

FPGA を `SCK_SYNC=1` で生成した場合（プロトコルは `../PROTOCOL.md` の
「SCK 同期版」）は `sck_sync = true` にする。既定のままなら従来の動作。

- **上限 25MHz**: `use_pio` の `baudrate` 上限が
  `BRIDGE_SCK_SYNC_PIO_MAX_BAUDRATE`（25,000,000）になる。実機測定で
  25MHz まで errors=0、31.25MHz は NG だったため。値は PIO の上限
  （clk_sys / 4 = 31.25MHz）ではなく SCK 同期版 FPGA の実測上限で、
  名前は既存コードを壊さないように変えていない。SPI ペリフェラルの上限
  （8MHz）は変えない。25,000,001 以上は `BRIDGE_ERR_ARG`。
- **REG は3バイトフレーム**: `bridge_reg_write` / `bridge_reg_read` が
  `[CMD+ADDR][0][データ]` を送り、3バイト目の応答を値（書き込みでは旧値）
  として返す。2バイト目の応答は STATUS。API は変わらず、従来の FPGA
  （`sck_sync = false`）は2バイトのまま。
- **MISO の取り込み位置**: `miso_sample` は `BRIDGE_MISO_SAMPLE_AUTO`（既定）、
  `_LATE`（High の終わりで取り込む）、`_EARLY`（`out` の直後、立ち上がりの
  前に取り込む。`bridge_spi_early` プログラム、波形と速度は同じ 4 サイクル/ビット）。
  AUTO は、`sck_sync` で**実周波数** `BRIDGE_SCK_SYNC_EARLY_MAX_BAUDRATE`
  （8,000,000）以下なら EARLY、それより上と従来の FPGA は LATE。明示指定が
  優先。実測は 8MHz 以下で EARLY、15.625MHz 以上で LATE が通った。8〜
  15.625MHz の間の境界は未測定（8MHz 超は LATE にしているだけ）。実際の位置は
  `bridge_miso_sample()` で読める。
  EARLY は最後の `in` が最後の立ち上がりより前になるので、最後のバイトの
  受信直後は SCK がまだ動いている。CS を上げる前に、ガード時間（または PIO 3
  サイクル分のうち長いほう）待つ。
- **CS の幅**: SCK 同期版は CS 立ち下がり→最初の立ち上がり 100ns 以上、
  CS High 200ns 以上が要る。既定のガード（32 サイクル、約 256ns）は前後とも
  満たす。`BRIDGE_CS_GUARD_CYCLES` を小さくしないこと。
- SPI ペリフェラル（`use_pio = false`）と SCK 同期版の組み合わせは、REG の
  3バイト化と上限チェックだけ効く。取り込み位置は選べず、実機では未確認。

## FPGA 読み込み

MicroPython 版の `shrike.flash()` 相当。PWR=GP12、EN=GP13 は
読み込み専用で、他用途に転用しない。

手順は、ボードの MicroPython ファームウェアに内蔵された `shrike`
モジュールの `flash()` を、ピン・SPI・待ちを記録用の代用品に
差し替えて実行し、記録した。
SPI 1.6MHz mode 0、PWR/EN を Low にして 500ms、
SS Low、EN/PWR Low のまま 100ms、EN/PWR High で 100ms、
SS High で 2ms、SS Low にして全量を一括送信、SS High、100ms。
公式リポジトリのアーカイブ版 `shrike_fpga.py` に近く、
`utils/shrike-ctl/main.c`（16MHz、64byte ごとに CS、3ms 単位）とは
異なる。記録できるのは明示的な待ちだけで、MicroPython の呼び出し間の
数µsの隙間は含まれないが、C 版はこの順序で読み込めている。

読み込み後、PWR / EN と CS は High のまま、SPI は解放する。
成否を示す信号は読まないので、`bridge_init` 後に STATUS の版数（=3）で
確認する。

ビットストリームの埋め込みは、ビルド時に `.bin` から C 配列
（`bitstream.h`）を生成する CMake カスタムコマンド方式とする。
生成物は git 管理外。`.bin` の出所（どのビルドか）は SHA-1 で
記録する（サイズは全バージョン 46408byte で区別できない）。

読み込みは約 1.08 秒（ほとんどが手順の待ちと 1.6MHz の転送）。
SPI クロックを上げる短縮は試していない。

## 性能（2026-12-15 実機測定）

ループバック回路、255byte×400フレーム照合 errors=0。

### SPI ペリフェラル（既定）

実 SCK は分周のため指定値より低い（6MHz 指定→5.68MHz、
8MHz 指定→7.81MHz）。

| 項目 | MicroPython 実測 | C 版実測 | 目標 |
|---|---|---|---|
| ストリーム 6MHz指定 | 約214〜219kB/s | 528.6kB/s | 600kB/s 以上（未達） |
| ストリーム 8MHz指定 | 約227〜244kB/s | 698.1kB/s | 800kB/s 以上（未達） |
| メールボックス往復 | 約265µs | 13.1µs@5.68MHz、10.4µs@7.81MHz | 15µs 以下（達成） |
| レジスタ往復 | （未測定） | 5.8µs@5.68MHz、5.0µs@7.81MHz | 10µs 以下（達成） |

ストリームは線路上限（255/257×SCK/8）の 7 割強にとどまる
（実効約11bit時間/byte）。DMA 有効／無効で差がなく
（528.6 vs 528.7kB/s）、CPU は律速ではないので、RP2040 の SPI
ペリフェラル（PL022）がバイト間に入れる隙間が原因と考えられる。
PIO バックエンドで隙間をなくすと、同じ 7.81MHz で 698.1 → 807.1kB/s に
なる。

### PIO バックエンド

| 指定（実 SCK） | ストリーム | メールボックス往復 | レジスタ往復 |
|---|---|---|---|
| 4MHz（4.000MHz） | 449.9kB/s | - | - |
| 6MHz（5.997MHz） | 644.5kB/s | 11.48µs | 5.54µs |
| 7.8125MHz | 807.1kB/s | - | - |

（- は記録なし。）線路上限（7.8125MHz で約 969kB/s）には届かない。
残りの差の内訳は調べていない。

前提: FPGA 側ユーザー回路がバイト間隔（8MHz で 1µs、50MHz で
50サイクル）以内に受け取り・補充できること。ループバック回路は
即時接続なので満たすはずだが、オーバーフロー／アンダーランの
スティッキービットで毎回確認する。

## 実機テスト

ループバック回路（`bridge_loopback` のビットストリーム）を使い、
`bridge_loopback/c/` のプログラムで次を確認する。

1. 読み込み時間と、読み込み直後の STATUS 版数（=3）。
2. メールボックス素通し、レジスタ読み書き、割り込み（irq_n /
   irq_fast_n）。
3. SCK 掃引 1/2/4/6/8MHz、255byte×400フレーム照合（エコーの 2byte
   遅延を考慮）。
4. メールボックスとレジスタの往復時間（各 1000 回平均）。
5. DMA 有効／無効の比較。

結果は USB シリアル（stdio）にテキストで出る。`r` で再実行する。
UF2 は BOOTSEL で書き込む。書き込むと MicroPython は置き換わるので、
戻すには公式リリースの `shrike-lite-micropython.uf2` を BOOTSEL で
書き戻す。デバイス上のファイルは事前にバックアップしておく。

## ビルド環境

- Pico SDK 2.3.1（環境変数 `PICO_SDK_PATH` を設定）
- Arm GNU Toolchain 16.2.Rel1（macOS では Homebrew cask
  `gcc-arm-embedded`。formula 版 `arm-none-eabi-gcc` は newlib が
  含まれず、リンクできない）
- CMake と Ninja
- picotool は未導入ならビルド時に取得される。
  `PICOTOOL_FETCH_FROM_GIT_PATH` を共通の場所にすると再利用できる。

## 未決事項

- 非同期 API を入れるか。
- DMA 閾値の既定値（32byte。比較したのは 255byte フレームでの
  DMA 有効／無効のみ）。
- PIO の 8.000MHz で誤りが出る原因。
