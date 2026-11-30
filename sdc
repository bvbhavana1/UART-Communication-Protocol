# UART DESIGN - SDC CONSTRAINT FILE
# Tool: Cadence Genus
# Design: UART Transmitter and Receiver
# 1. CLOCK DEFINITIONS
# Transmitter clock: 640 ns (1.5625 MHz)
create_clock -name TX_CLK -period 640 [get_ports txclk]
# Receiver clock: 80 ns (12.5 MHz)
create_clock -name RX_CLK -period 80 [get_ports rxclk]
# 2. CLOCK UNCERTAINTY
set_clock_uncertainty 1.0 [get_clocks TX_CLK]
set_clock_uncertainty 0.5 [get_clocks RX_CLK]
# 3. RESET CONSTRAINT
# Asynchronous reset
set_false_path -from [get_ports reset]
# 4. INPUT DELAYS
# Add actual external input timing budgets when known.
# Example:
# set_input_delay -clock TX_CLK -max 10 [get_ports tx_data]
# set_input_delay -clock TX_CLK -max 10 [get_ports ld_tx_data]
# RX serial input is asynchronous and is synchronizedinternally. Constrain its first synchronizer stage separately after identifying the mapped cell.
# 5. OUTPUT DELAYS
# Add actual output timing budgets when known.
# Example:
# set_output_delay -clock TX_CLK -max 10 [get_ports tx_out]
# set_output_delay -clock RX_CLK -max 10 [get_ports rx_data]
# 6. DESIGN CONSTRAINTS
# Maximum transition time
set_max_transition 100 [current_design]
# Maximum fanout
set_max_fanout 16 [current_design]
