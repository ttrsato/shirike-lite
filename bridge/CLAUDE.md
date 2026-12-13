# Claude Code 向け常設ルール（Shrike-lite）

このフォルダは Shrike-lite（RP2040 + SLG47910V）の開発プロジェクト。
仕様の正は `spec/SPEC.md`。指示書 `INSTRUCTION_*.md` の範囲で作業し、
結果は `REPORT_*.md` に書く。

## 守ること

- 仕様にない機能追加・仕様変更をしない。疑問はレポートに書いて止まる。
- RTL を変えたら必ずシミュレーションを実行し、PASS/FAIL と
  エラー数をレポートに書く。実行していない検証を「確認済み」と書かない。
- 全回路 50MHz 同期。分周クロック、SCK クロックドメインを作らない
  （ビットストリーム生成で複数クロックエラーになる）。
- トップモジュールのピンには `(* iopad_external_pin *)`、
  クロック入力には `(* iopad_external_pin, clkbuf_inhibit *)` を付ける。
  GPIO 出力には信号ごとに個別の `_oe` 端子が要る。
- Renesas Module Library のファイルを使う場合はライセンス表記を消さない。
  （bridge の `lib/fpga/spi_target.v` は自作。7seg のものが Renesas 公式）
- ビットストリームは `FPGA_bitstream_MCU.bin` のみ。OTP / FLASH 用を
  書き込む手順・コードを書かない。
- `.ffpga` の `enableHardMultiplexerResources` は `false` にする。
  `true`（合成 `-widemux 5`）だと合成後ネットリストが RTL と違う動作に
  なる実績がある（2026-12-13、ペイロード全ゼロ）。
- 合成の追加引数に `-nolutram` を入れる。`-abc9` 下では分散RAM
  （LUTRAM）の下位ビットが消える実績がある（2026-12-13、
  RAM32X1D 8個中2個が消えレジスタ読出の下位2bitが0）。
- ビルドしたら合成後ネットリスト（`post_synth_results.v`）の
  シミュレーションも実行し、PASS を確認する。RTL TB の PASS だけでは
  合成不良を捕まえられない。
- 出来上がった `.bin`（`FPGA_bitstream_MCU.bin`）と実機で実行する `.py`
  は、`/Volumes/NO NAME/`（RP2040 の USB マスストレージ）にコピーする。
  マウントされていない場合はコピーせず、その旨をレポートに書く。
- GP12（PWR）/ GP13（EN）を汎用 GPIO に使わない。
- MicroPython の割り込みハンドラ内では SPI 転送・メモリ確保をしない。
  フラグを立てるだけにする。バッファは事前に確保して使い回す。
- VCD は既定で出力しない（巨大になる）。必要なときだけ有効化し、
  コミットしない。`ffpga/build/` の生成物もコミットしない。
- `.ffpga` のファイル追加・削除・改名は本来 Go Configure GUI が前提。
  XML を直接編集した場合は、その旨と未検証であることをレポートに明記する。
- git commit / push は指示があるときだけ。作業前後に `git status` を確認し、
  自分の変更と既存の変更を混ぜない。

## シミュレーション実行（標準形）

```
iverilog -o /tmp/top_tb.vvp -s top_tb \
  ffpga/sim/top_tb.vt ffpga/src/*.v ffpga/lib/*.v
vvp /tmp/top_tb.vvp
```

- TB は自己チェック式で、最後に `PASS` / `FAIL errors=<n>` を表示する。
- 波形が要るときは VCD を出して Surfer 等で開く（GTKWave は
  Apple Silicon で問題が出ることがある）。

- MD等の文書に個人情報（ホームの絶対パス `/Users/...` 等）を書かない。
  パスは相対パスか `~`、`<リポジトリ直下>` で書く（公開前提、2026-12-13）。

## レポート形式

```
# REPORT: <指示書名>（YYYY-MM-DD）
## 結果（要約）
## 実行したコマンドと出力（要点）
## 変更したファイル
## 未検証・疑問点
```
