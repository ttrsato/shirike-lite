# clk: internal oscillator 50MHz
create_clock -name clk {clk} -period 20.000 -waveform {0 10.000}
# lac0_clk: SPI SCK through Logic-As-Clock 0 (40ns = 25MHz, the SCK_SYNC limit)
create_clock -name lac0_clk {lac0_clk} -period 40.000 -waveform {0 20.000}
# clk <-> lac0_clk: byte-level toggle / quasi-static CDC (see lib/fpga/spi_front_sck.v)
set_clock_groups -asynchronous -group {clk} -group {lac0_clk}
