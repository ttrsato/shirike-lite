# Shrike-lite 開発環境（Muse + Claude Code）

対象: Shrike-lite（RP2040 + Renesas ForgeFPGA SLG47910V）
作業場所（Mac）: `<リポジトリ直下>`
公式: https://github.com/vicharak-in/shrike
既存実装: 7セグ駆動（Qiita記事の改良版。このリポジトリには未収録。元の版は `7_seg_disp_drv/`）
記事: https://qiita.com/ttrsato/items/5ca75ded6481e5c57935

## 目的

仕様を1か所に書けば、次が一続きで回るようにする。

1. SLG47910V の RTL を書き、iverilog シミュレーションで検証する
2. Go Configure（ForgeFPGA Workshop）の設定ファイル `.ffpga` を用意する
3. RP2040 の MicroPython（将来 C）コードを用意する
4. 実機で確認し、結果を仕様・テストに還元する

手始めの題材は RP2040 ↔ SLG47910V 高速双方向ブリッジ（`spec/SPEC.md`）。
ブリッジは単体プロジェクトではなく再利用ライブラリとして作る
（FPGA core + MicroPython/C ライブラリ + プロトコル仕様）。
RP2040 側は最初 MicroPython + 割り込み、完成後に C 版を検討する。

## 確認済みの前提（2026-12-12）

- Mac に `iverilog` / `vvp`（/opt/homebrew/bin）と `claude` がある。
  `mpremote` と `gtkwave` は PATH に無い（転送は当面 Thonny、波形は Surfer 等）。
- Muse 側の VM にも Icarus Verilog 12.0 がある（2026-12-12）。
  シミュレーションは Muse 側でも回してよい（たつろー承認済み）。
  ただしトークン節約のため、自己チェック TB の数行出力だけを読み、
  VCD は既定で出さない。波形が要るときは信号と区間を絞って
  タイミング図の画像で渡す。フル VCD の受け渡しはしない。
  Mac 側 Claude Code でも同じ運用で回せる（最終確認用）。
- FPGA クロックは内蔵 OSC 50MHz 一本。分周クロックや SCK クロックドメインを
  作るとビットストリーム生成で複数クロックのエラーになった経験があるため、
  全回路 50MHz 同期、SPI は同期化して受ける（既存 `spi_target.v` 方式）。
- RP2040 ↔ FPGA の接続は SPI 4本 + GPIO 2本のみ。
  | 信号 | RP2040 | FPGAピン | 備考 |
  |---|---|---|---|
  | MISO | GP0 | 6 | 設定時 SPI_SO / CONFIG |
  | CS (SS) | GP1 | 4 | 設定時 SPI_SS |
  | SCK | GP2 | 3 | 設定時 SPI_SCLK |
  | MOSI | GP3 | 5 | 設定時 SPI_SI |
  | GPIO | GP14 | 18 | ヘッダにも出ている（0Ω抵抗） |
  | GPIO | GP15 | 17 | 既存実装では v_sync 割り込み |
  | PWR / EN | GP12 / GP13 | - | FPGA 電源・有効化。転用しない |
- 既存実装の実測（記事）: 割り込み→CS 約250µs、2byte 転送 約150µs
  （SCK 1MHz、線路上は16µs）。つまり小さい転送では MicroPython 側の
  オーバーヘッドが支配的。高速化は「バースト転送＋バッファ事前確保」が先、
  SCK 高速化はその次。
- `.ffpga` は XML（GPDProject）。ソース一覧（modules）と IO Planner の
  接続（record / port-name）がテキストで入っている。
  `tools/gen_ffpga.py` は GP6 の `create_project` で空プロジェクトを作り、
  その XML にソース、ピン割り当て、SDC、合成設定を書き込んで `.ffpga` を
  生成する（雛形は不要。2026-12-13、生成した `.ffpga` のビットストリームが
  実機確認済みのものとバイト一致）。GUI で開く確認は未実施。
  記事の通り、ファイル追加・削除・改名は本来 GUI 操作が前提。
- `.ffpga` は `gen_ffpga.py` で生成する（git 管理外）。生成された
  ファイルには Renesas の法的注記が入るため、リポジトリに含めない。
  クローン後はリポジトリ直下で次を実行してからビルドする。
  `python3 bridge/tools/gen_ffpga.py bridge/bridge_loopback/bridge_loopback.ffpga`
- ビットストリームは `FPGA_bitstream_MCU.bin` だけを使う。
  OTP / FLASH_MEM 用は使わない（OTP は一度きり）。
- Go Configure は Mac 側だけに置く（2026-12-12 決定）。Ubuntu 版もあり
  Muse 側 VM へ入れることは技術的には可能だが、ライセンス文
  （SLA 2.1(b): 第三者への譲渡・開示・利用可能化の禁止）との関係が
  グレーなため、ライセンス優先で入れない。合成・ビットストリーム生成は
  Mac の GUI で行う。
- 環境チェック結果（2026-12-12）:
  Mac の iverilog コンパイルは警告なし、vvp は 34 秒で完走したが
  VCD は約 446MB。自己チェック式 TB ＋ VCD 既定オフが必須。
  同梱 yosys 0.59 で既存 `synth_script.ys` を再実行でき、LUT 等の
  統計が一致した（合成チェックは GUI なしで回せる）。
  GP6 には `--tcl <file.tcl>`（experimental）があり、PnR・ビットストリーム
  生成まで自動化できるか探索した。
- `--tcl` 探索結果（2026-12-12）:
  `open_project` → `synthesize` → `generate_bitstream` →
  `export_bitstream --dir <dir>` → `close_project` で GUI なしに完走
  （雛形の 7seg プロジェクトで全体 58 秒）。生成 `.bin` は GUI 生成とバイト一致し、
  再実行でも同一だった。ラッパーは `bridge/tools/build_bitstream.sh`
  （打ち切りは子プロセスごと、OTP / FLASH 用は削除して MCU 用だけ残す）。
  `--tcl` は experimental なので、Go Configure 更新時は再確認する。
  既存 `.bin`（6.52）は現行版（6.56）の出力と 6372 バイト違う
  （理由未切り分け、実機未確認）。

## 役割分担

| 担当 | やること |
|---|---|
| たつろー | 仕様の決定、Go Configure GUI 操作（開く・合成・IO確認・生成）、実機転送と観測 |
| Muse | 仕様書、RTL/TB/MicroPython のドラフト、`.ffpga` 生成スクリプト、レポートレビュー、次の指示書 |
| Claude Code（Mac） | iverilog 実行と修正、Python 構文確認、git 状態確認、結果をレポートファイルに書く |

受け渡しはファイルで行う。Muse が指示書（`INSTRUCTION_*.md`）を置く →
たつろーが Mac で Claude Code に読ませる → Claude Code が
`REPORT_*.md` を書く → Muse が読んで次を出す。

## プロジェクト構成（新規プロジェクト共通）

```
<project>/
  README.md            # 概要、実機確認手順、結果
  CLAUDE.md            # Claude Code 向け常設ルール
  spec/SPEC.md         # 仕様（唯一の正。ピン、プロトコル、受け入れ条件）
  INSTRUCTION_*.md     # Muse → Claude Code 指示書（git管理外）
  REPORT_*.md          # Claude Code → Muse 報告（git管理外）
  ffpga/
    src/top.v          # トップ（iopad 属性必須）
    src/*.v
    lib/spi_target.v   # 自作 SPI target
    sim/top_tb.vt      # 自己チェック式 TB。VCD は既定で出さない
    timing-constraints/top.sdc
  <project>.ffpga      # Go Configure プロジェクト（gen_ffpga.py で生成、git管理外）
  rp2040/
    bridge.py          # ライブラリ
    main.py            # 実機テスト（ビットストリーム読み込み含む）
  tools/
    gen_ffpga.py       # .ffpga を生成（GP6 の create_project + XML 編集）
                       # gen_ffpga.py [--compiler-version 23|22] <出力.ffpga>
    build_bitstream.sh # .ffpga から .bin を生成
    ffpga_checksum.py  # nvmData を編集したときに crc32 を計算し直す
```

## 開発ループ

1. `spec/SPEC.md` に仕様と受け入れ条件を書く（Muse ドラフト → たつろー確認）
2. RTL + TB を書く。TB は自己チェックで PASS/FAIL とエラー数を出す。
   VCD は必要なときだけ（巨大になるため既定オフ、コミットしない）
3. Claude Code が Mac で iverilog + vvp を実行し、結果を報告する
4. `.ffpga` を用意し、たつろーが Go Configure で合成 → IO Planner 確認 →
   ビットストリーム生成。Utilization とタイミング結果を README に記録する
5. `FPGA_bitstream_MCU.bin` と MicroPython をボードへ転送して実機確認。
   スループット・エラー数を数値で記録する
6. 問題があれば仕様/TB に再現ケースを追加してから直す

## 安全ルール

- OTP / FLASH 用ビットストリームを書き込まない。MCU 用のみ。
- GP12（PWR）/ GP13（EN）を汎用 GPIO に転用しない。
- GP14 / GP15 はヘッダにも出ている。外部回路と競合させない。
- 割り込みハンドラ内では SPI 転送やメモリ確保をしない。
  フラグを立てるだけにして、本処理はメインループで行う
  （既存 `main_int.py` はハンドラ内で転送している。ブリッジでは改める）。
- 生成物（`.ffpga`、`ffpga/build/`、VCD、bitstream）と指示書・レポートは
  `.gitignore` で git 管理外。

## ブリッジ実機確認済み（2026-12-13）

FIFOなし最小コア（プロトコルv3、ストリーム/メールボックス/レジスタの
3チャネル選択式）が実機ループバックで動作。
SCK上限8MHz（推奨6MHz、既定4MHz）、8MHzで102kBエコーエラー0、
メールボックス約265µs/フレーム、レジスタ読み書き・割り込みOK。
CLB 75/140。合成は `enableHardMultiplexerResources=false` と
`-nolutram` が必須（widemux / LUTRAM でネットリストが壊れる）。
詳細は `spec/SPEC.md` 実測結果と `lib/PROTOCOL.md`。
