# PIO 波形テストベンチ

`src/bridge_spi.pio` が出す SPI 波形（バイト間の隙間なし、分数分周の
揺れ、RP2040 の入力同期の遅れ）を再現し、ループバック回路の FPGA 側に
当てるシミュレーションです。

PIO が **MISO を SCK の立ち上がりではなく High の終わりで取り込む**
根拠を確認できます。FPGA は SCK を 50MHz で同期化するため、MISO の
更新は立ち下がりの 20〜60ns 後です。8MHz では立ち上がりの取り込みは
失敗し、High の終わりの取り込みは成功します。

## 実行

必要なもの: Icarus Verilog（`iverilog` / `vvp`）。

```sh
sh bridge/lib/c/sim/run_tb_pio.sh        # RTL
sh bridge/lib/c/sim/run_tb_pio.sh net    # 合成後ネットリスト
```

`net` はビルド済みの `bridge_loopback/ffpga/build/post_synth_results.v`
と、Go Configure 同梱の `cells_sim.v`（場所は `CELLS_SIM` で指定可）を
使います。全条件の実行には数分以上かかります。

## 限界

ゲート遅延と配線遅延を含みません。このテストベンチは 8.000MHz でも
成功しますが、**実機の 8.000MHz（PIO）はデータ誤りが出ました**（原因は
未切り分け）。周波数の上限を示すものではありません。
