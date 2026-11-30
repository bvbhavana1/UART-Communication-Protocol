# UART Communication Protocol — RTL Design, Verification & Synthesis

**An 8-bit UART transceiver in Verilog HDL with independent TX/RX clock domains, a 2-FF RX synchronizer, an 8× oversampling receiver with mid-bit sampling, and start/stop-bit handling. It was verified with a loopback testbench in Cadence NCSim/SimVision and synthesized with timing constraints in Cadence Genus.**

```mermaid
flowchart LR
    A["UART Spec<br/>8-N-1 frame"] --> B["Verilog RTL<br/>TX + RX"]
    B --> C["Loopback Testbench<br/>NCSim"]
    C --> D["Waveform Debug<br/>SimVision"]
    D --> E["SDC Constraints<br/>2 clock domains"]
    E --> F["Synthesis<br/>Cadence Genus"]
    F --> G["Gate-Level Netlist"]
    G --> H["Area · Timing · Power<br/>Analysis"]
```
## ⭐ Key Highlights
* Designed an **8-bit synthesizable UART TX/RX transceiver** (8-N-1, LSB first) in Verilog HDL.
* Implemented **independent TX and RX clock domains** (`txclk`, `rxclk`).
* Implemented a **2-flip-flop synchronizer** (`rx_in → rx_d1 → rx_d2`) for the asynchronous serial input.
* Built an **8× oversampling receiver**: `rxclk` runs at 8× the bit rate and each bit is sampled near the middle of its window.
* Implemented **start-bit detection with false-start (glitch) rejection**, stop-bit validation, and frame-error / overrun detection logic in RTL.
* Verified TX→RX communication with a **self-checking loopback testbench**: `0x7F` transmitted and received correctly, giving **UART LOOPBACK TEST PASSED**.
* Wrote **SDC constraints** for two clock domains: TX_CLK 640 ns, RX_CLK 80 ns, clock uncertainty, and an async-reset false path.
* Synthesized in **Cadence Genus 21.14**: **126 standard cells**, **74/74 timing paths met (0 violations, WNS = 0)**, **≈ 15.75 µW total power**.

## 🔧 Engineering Focus

`Verilog RTL` · `UART Protocol` · `Serial Communication` · `CDC Synchronization` · `Oversampling` · `RTL Verification` · `Waveform Debugging` · `SDC Constraints` · `Logic Synthesis` · `Timing & Power Analysis` · `Cadence NCSim` · `Cadence SimVision` · `Cadence Genus`

## 1. Overview
UART (**Universal Asynchronous Receiver/Transmitter**) is a serial protocol used to connect microcontrollers, processors, FPGAs, SoCs, sensors and peripherals over just two wires:
```text
Device A  TX ───────────────▶ RX  Device B
Device A  RX ◀─────────────── TX  Device B
```
There is **no shared clock** between the two devices. Each side runs from its own local clock and relies on an agreed bit rate. The receiver has to:
1. Safely bring an asynchronous signal into its clock domain, and
2. Decide exactly **when** to sample each bit.
This project addresses both, with a **2-FF synchronizer** and an **8× oversampling, mid-bit sampling receiver**.
## 2. Top-Level Architecture
```mermaid
flowchart LR
    subgraph TXD["TX DOMAIN (txclk)"]
        TXIN["tx_data[7:0]<br/>ld_tx_data<br/>tx_enable"] --> TXR["tx_reg<br/>(load)"]
        TXR --> TXC["tx_cnt<br/>frame counter"]
        TXC --> TXO["tx_out"]
        TXC --> TXE["tx_empty"]
    end

    TXO -. "serial line<br/>(loopback in TB)" .-> RXIN

    subgraph RXD["RX DOMAIN (rxclk = 8x baud)"]
        RXIN["rx_in"] --> S1["rx_d1"] --> S2["rx_d2"]
        S2 --> SD["Start-bit<br/>detect"]
        SD --> SC["rx_sample_cnt<br/>(0..7)"]
        SC --> BC["rx_cnt<br/>bit counter"]
        BC --> RR["rx_reg[7:0]"]
        RR --> RD["rx_data[7:0]<br/>rx_empty"]
    end
```
The design has two independently clocked sections, which models how a real UART link works.

## 3. UART Frame Format
Each byte is sent as a 10-bit frame: **1 start + 8 data (LSB first) + 1 stop**.

```text
 idle   START                 8 DATA BITS (LSB FIRST)                STOP   idle
  1   ┌─────┬─────┬─────┬─────┬─────┬─────┬─────┬─────┬─────┬─────┐   1
──────┤  0  │ D0  │ D1  │ D2  │ D3  │ D4  │ D5  │ D6  │ D7  │  1  ├──────
      └─────┴─────┴─────┴─────┴─────┴─────┴─────┴─────┴─────┴─────┘
tx_cnt:  0     1     2     3     4     5     6     7     8     9
```

Example: `tx_data = 8'b0111_1111` (0x7F) goes out on the line as `0 | 1 1 1 1 1 1 1 0 | 1`.

## 4. TX Path
### 4.1 TX Operation Flow
```mermaid
flowchart TD
    R(["reset"]) --> I["tx_out = 1, tx_empty = 1<br/>tx_cnt = 0"]
    I --> L{"ld_tx_data?"}
    L -- no --> T
    L -- yes --> E{"tx_empty?"}
    E -- "yes" --> LD["tx_reg <= tx_data<br/>tx_empty <= 0"]
    E -- "no" --> OV["tx_over_run <= 1"]
    LD --> T
    OV --> T
    T{"tx_enable &&<br/>!tx_empty?"} -- no --> L
    T -- yes --> C0{"tx_cnt"}
    C0 -- "0" --> SB["tx_out = 0<br/>(start bit)"]
    C0 -- "1..8" --> DB["tx_out = tx_reg[tx_cnt-1]<br/>(data, LSB first)"]
    C0 -- "9" --> STP["tx_out = 1 (stop bit)<br/>tx_cnt = 0, tx_empty = 1"]
    SB --> INC["tx_cnt++"] --> L
    DB --> INC
    STP --> L
```
### 4.2 Description
* `ld_tx_data` loads `tx_data` into `tx_reg` when the transmitter is free (`tx_empty = 1`).
* If the transmitter is busy, the load is rejected and `tx_over_run` is set.
* `tx_cnt` steps through the frame, one bit per `txclk` edge: start → D0…D7 → stop.
* After the stop bit, `tx_empty` returns high and the next byte can be loaded.
---
## 5. RX Path
### 5.1 Asynchronous Input Synchronization (CDC)
`rx_in` comes from outside the RX clock domain. Sampling it directly can cause **metastability**, so it first passes through two flip-flops:
```text
              RX clock domain (rxclk)
                       │
rx_in ──▶ [ FF: rx_d1 ] ──▶ [ FF: rx_d2 ] ──▶ RX logic
  async     may go           settled,
            metastable        safe to use
```

```verilog
rx_d1 <= rx_in;
rx_d2 <= rx_d1;
```

### 5.2 8× Oversampling & Mid-Bit Sampling
`rxclk` runs **8× faster** than the bit clock, so each bit lasts 8 `rxclk` cycles. The receiver counts these with `rx_sample_cnt` and samples once per bit, away from the edges:
```text
 bit window  |<──────────────── 1 bit period ────────────────>|
 rxclk ticks    0     1     2     3     4     5     6     7
                                                        ▲
                                          sample point (rx_sample_cnt == 7)
```
Sampling away from the transition gives **timing margin** against clock mismatch and edge jitter.
### 5.3 RX Operation Flow
```mermaid
flowchart TD
    R(["reset"]) --> IDLE["IDLE<br/>rx_busy = 0, rx_empty = 1"]
    IDLE --> SYN["Synchronize: rx_in → rx_d1 → rx_d2"]
    SYN --> ST{"!rx_busy &&<br/>rx_d2 == 0?"}
    ST -- no --> SYN
    ST -- yes --> BUSY["rx_busy = 1<br/>rx_sample_cnt = 1, rx_cnt = 0"]
    BUSY --> CNT["rx_sample_cnt++ on each rxclk"]
    CNT --> MID{"rx_sample_cnt == 7?<br/>(sample point)"}
    MID -- no --> CNT
    MID -- yes --> POS{"rx_cnt"}
    POS -- "0 and rx_d2 = 1" --> GL["False start (glitch)<br/>rx_busy = 0"] --> SYN
    POS -- "0 and rx_d2 = 0" --> NXT
    POS -- "1..8" --> DATA["rx_reg[rx_cnt-1] <= rx_d2"] --> NXT
    POS -- "9 (stop)" --> STOP{"rx_d2 == 1?"}
    STOP -- yes --> OK["Valid byte<br/>rx_empty = 0"]
    STOP -- no --> FE["rx_frame_err = 1"]
    OK --> ORN["rx_over_run = !rx_empty (previous byte unread)"]
    FE --> ORN
    ORN --> IDLE
    NXT["rx_cnt++, rx_sample_cnt = 0"] --> CNT
```
### 5.4 Error Detection
| Error | Condition | Flag |
|---|---|---|
| **False start** | Line is high again at the start-bit sample point | Reception aborted |
| **Frame error** | Stop bit sampled as `0` | `rx_frame_err` |
| **RX overrun** | New byte completes while previous byte not yet unloaded | `rx_over_run` |
| **TX overrun** | `ld_tx_data` asserted while transmitter busy | `tx_over_run` |

> **Note:** The error flags are internal registers in this version and are not output ports. They are not visible at the top level, so synthesis optimizes them out of the netlist. Bringing them out as ports is listed under future improvements.

### 5.5 Status Handshake
```text
TX:  tx_empty = 1 ──ld_tx_data──▶ tx_empty = 0 ──(stop bit sent)──▶ tx_empty = 1
RX:  rx_empty = 1 ──(valid byte)─▶ rx_empty = 0 ──uld_rx_data─────▶ rx_empty = 1
```
## 6. Port Description

| Signal        | Direction | Width | Description                                |
| ------------- | --------- | ----: | ------------------------------------------ |
| `reset`       | Input     |     1 | Active-high asynchronous reset             |
| `txclk`       | Input     |     1 | TX bit clock (baud clock)                  |
| `ld_tx_data`  | Input     |     1 | Load transmit data                         |
| `tx_data`     | Input     |     8 | Parallel transmit data                     |
| `tx_enable`   | Input     |     1 | Enables TX operation                       |
| `tx_out`      | Output    |     1 | Serial TX output                           |
| `tx_empty`    | Output    |     1 | TX register free for new data              |
| `rxclk`       | Input     |     1 | RX oversampling clock (8× baud)            |
| `uld_rx_data` | Input     |     1 | Unload received data                       |
| `rx_data`     | Output    |     8 | Parallel received data                     |
| `rx_enable`   | Input     |     1 | Enables RX operation                       |
| `rx_in`       | Input     |     1 | Serial RX input                            |
| `rx_empty`    | Output    |     1 | 0 = received byte available                |

## 7. Verification
### 7.1 Loopback Testbench Architecture
```mermaid
flowchart LR
    CLK["50 MHz clk<br/>(20 ns)"] --> DTX["÷32 divider"] --> TXCLK["txclk<br/>1.5625 MHz"]
    CLK --> DRX["÷4 divider"] --> RXCLK["rxclk<br/>12.5 MHz (8x)"]
    STIM["Stimulus<br/>tx_data = 0x7F<br/>ld_tx_data"] --> DUT
    TXCLK --> DUT
    RXCLK --> DUT
    subgraph DUT["UART DUT"]
        TX["TX"] -- "tx_out → rx_in<br/>(loopback)" --> RX["RX"]
    end
    DUT --> CHK{"rx_data == tx_data?"}
    CHK -- yes --> P["PASSED ✅"]
    CHK -- no --> F["FAILED ❌"]
```
### 7.2 Clock Generation
| Clock | Derivation | Frequency | Period | Role |
|---|---|---|---|---|
| `clk` | Testbench | 50 MHz | 20 ns | System clock |
| `txclk` | clk ÷ 32 | 1.5625 MHz | 640 ns | 1 bit per cycle (baud) |
| `rxclk` | clk ÷ 4 | 12.5 MHz | 80 ns | 8× oversampling |

`rxclk / txclk = 8`, which matches the receiver's 8-tick bit window.
### 7.3 Test Sequence
```mermaid
flowchart TD
    A["Assert reset (500 ns)<br/>tx_enable = rx_enable = 1"] --> B["Release reset<br/>tx_data = 8'b01111111"]
    B --> C["Wait tx_empty = 1<br/>Pulse ld_tx_data"]
    C --> D["'Data loaded for send'"]
    D --> E["Wait tx_empty = 1<br/>'Data sent'"]
    E --> F["Wait rx_empty = 0<br/>'RX Byte Ready'"]
    F --> G["Assert uld_rx_data<br/>Wait rx_empty = 1"]
    G --> H{"rx_data == tx_data?"}
    H -- yes --> P["UART LOOPBACK TEST PASSED"]
    H -- no --> X["UART LOOPBACK TEST FAILED"]
```

### 7.4 Simulation Result (NCSim console)
```text
Data loaded for send
Data sent
RX Byte Ready
RX Byte Unloaded = 01111111

===================================
 UART LOOPBACK TEST PASSED
===================================
Simulation complete via $finish(1) at time 8790 NS + 0
```

### 7.5 SimVision Waveforms
**Reset phase:** all registers at their reset values, `tx_out = 1` (idle line), `tx_empty = rx_empty = 1`.
Reset waveform
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/e48b5f553ca0e7193dcf1960ed05627afefd174f/results/Reset%20waveform.png)
**Byte received:** `rx_data` updates from `00` to **`7F`**, matching `tx_data`.

RX data waveform
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/a6dd533a49077df302a217b8d29e3dfa943bae24/results/RX%20data%20waveform.png)

Simulation console
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/7e23f8bfaafec1b4012766c745ba685ff7e262e5/results/UART_CONSOLE%20(1).png)
---

## 8. Synthesis Using Cadence Genus
### 8.1 Synthesis Flow
```mermaid
flowchart TD
    A["read_libs slow.lib"] --> B["read_hdl uart.v"]
    B --> C["elaborate uart"]
    C --> D["read_sdc uart.sdc"]
    D --> E["syn_generic<br/>(generic gates)"]
    E --> F["syn_map<br/>(map to std cells)"]
    F --> G["syn_opt<br/>(optimize)"]
    G --> H["report_area / report_gates"]
    G --> I["report_timing"]
    G --> J["report_power"]
    G --> K["write_hdl → netlist"]
    G --> L["GUI: schematic + Timing Debug"]
```

```tcl
read_libs   <path>/slow.lib
read_hdl    rtl/uart.v
elaborate   uart
read_sdc    constraints/uart.sdc
syn_generic
syn_map
syn_opt
report_area   > reports/area.rpt
report_gates  > reports/gates.rpt
report_timing > reports/timing.rpt
report_power  > reports/power.rpt
write_hdl     > reports/uart_netlist.v
```
### 8.2 Timing Constraints (SDC)
| Constraint | Value | Purpose |
|---|---|---|
| `create_clock TX_CLK` | 640 ns (1.5625 MHz) on `txclk` | Bit clock |
| `create_clock RX_CLK` | 80 ns (12.5 MHz) on `rxclk` | 8× oversampling clock |
| `set_clock_uncertainty` | 1.0 ns (TX), 0.5 ns (RX) | Jitter / skew margin |
| `set_false_path -from reset` | — | Asynchronous reset not timed |
| `set_max_transition` | 100 | Slew limit |
| `set_max_fanout` | 16 | Fanout limit |

### 8.3 Synthesis Results (constrained run)
| Parameter | Result |
|---|---|
| Tool | Cadence Genus 21.14-s082_1 |
| Library / corner | `slow` |
| Wireload mode | enclosed (`balanced_tree`) |
| Standard cells | **126 leaf cells** |
| Timing paths analyzed | **74** |
| Failing paths | **0** |
| WNS / TNS | **0.000 / 0.000** |
| Worst reg-to-reg slack (RX_CLK) | **77.764 ns** (of 80 ns period) |

### 8.4 Power Report
| Component | Power |
|---|---:|
| Leakage | 7.130 µW |
| Internal | 7.670 µW |
| Net | 0.950 µW |
| Switching (internal + net) | 8.620 µW |
| **Total (leakage + switching)** | **≈ 15.75 µW** |

```text
Leakage    █████████████████████████████████            45.3%
Switching  ████████████████████████████████████████     54.7%
```

### 8.5 Area / Cell Statistics (initial mapping run, before SDC)
| Cell Type  | Instances |   Area (µm²) |   Area % |
| ---------- | --------: | -----------: | -------: |
| Sequential |        41 |      973.373 |   72.53% |
| Logic      |        72 |      343.633 |   25.61% |
| Inverter   |        11 |       24.978 |    1.86% |
| **Total**  |   **124** | **1341.984** | **100%** |

Totals: 27 terminals, 148 nets.
```text
Sequential  ████████████████████████████████████  72.53%
Logic       █████████████                         25.61%
Inverter    █                                      1.86%
```

**Why sequential logic dominates:** a UART is **register- and counter-heavy, not datapath-heavy**. Most of the hardware is `tx_reg`, `rx_reg`, `rx_data`, the synchronizer flops, `tx_cnt`, `rx_cnt`, `rx_sample_cnt` and the status registers. The combinational part is mostly counter-increment logic, comparators and bit-select muxes.

> After SDC constraints were applied, the mapped design came to **126 cells**. Genus added 2 cells while optimizing to meet the constrained clocks.

### 8.6 Gate-Level Schematic & Timing Debug

Genus schematic
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/22fcf971ee47d150841827202715a73fc9dae6a2/results/uart_schematic.png)

Genus timing debug
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/f21c7f029bea488e19bb1046059f4c62373fe47d/results/uart_timing.png)

Genus power report
 ![image alt](https://github.com/bvbhavana1/UART-Communication-Protocol/blob/d1d76cf165b652ae6a7aa5bf2fdedf91291303c9/results/uart_power.png)
---

## 9. Repository Structure
```text
├── rtl/
│   └── uart.v              # UART TX + RX RTL
├── tb/
│   └── uart_tb.v           # Self-checking loopback testbench
├── constraints/
│   └── uart.sdc            # Genus timing constraints
├── reports/                # area / gates / timing / power reports, netlist
├── images/                 # SimVision + Genus screenshots
└── README.md
```

## 10. Tools Used
| Purpose            | Tool / Technology                          |
| ------------------ | ------------------------------------------ |
| RTL Design         | Verilog HDL                                |
| RTL Simulation     | Cadence NCLaunch / ncvlog / ncelab / ncsim |
| Waveform Analysis  | Cadence SimVision                          |
| Constraints        | SDC                                        |
| RTL Synthesis      | Cadence Genus 21.14-s082_1                 |
| Analysis           | Genus area, gate, timing (Timing Debug) & power reports |
| Verification       | Self-checking TX→RX loopback               |

## 11. Key Design Observations
1. **UART is control-dominated.** About 73% of cell area is sequential, because the design is mostly registers and counters.
2. **Synchronization is still needed.** UART is asynchronous, but the receiver is synchronous logic, so the 2-FF synchronizer is required.
3. **Sampling position matters.** 8× oversampling lets the receiver sample away from bit edges, which gives margin.
4. **Clock ratio is a design contract.** The receiver only works if `rxclk = 8 × txclk`, so this is set in both the testbench and the SDC.
5. **Synthesis removes unobservable logic.** Registers that drive no output (the internal error flags) are optimized away, which is a practical lesson in how synthesis treats RTL.
6. **Verification and synthesis are complementary.** Simulation proves the function; synthesis shows the real cost in cells, timing and power.

## 12. Limitations
* No programmable baud-rate generator; TX/RX clocks are supplied externally
* No parity or configurable frame format
* No TX/RX FIFOs
* Error flags are internal and not exported as ports
* Single-pattern directed test (0x7F); no randomized tests or coverage
* No input/output delays in the SDC yet, so only reg-to-reg paths are timed
* Single (slow) corner analysis

## 13. Key Learning Outcomes
* **Digital design:** counter-based control, parallel↔serial conversion, reset handling
* **Protocol:** UART framing, LSB-first transfer, start/stop bits
* **CDC:** asynchronous inputs, 2-FF synchronizers, independent clock domains
* **Verification:** clock dividers, loopback, self-checking testbenches, SimVision debugging
* **Synthesis:** SDC writing, technology mapping, and reading area, timing and power reports in Genus

## 📌 Summary

| Category              | Implementation                      |
| --------------------- | ----------------------------------- |
| Protocol              | UART, 8-N-1, LSB first              |
| Data Width            | 8-bit                               |
| Clock Domains         | Independent `txclk` / `rxclk`       |
| RX Synchronization    | 2-FF                                |
| RX Sampling           | 8× oversampling, mid-bit            |
| Error Detection (RTL) | False start, frame error, overrun   |
| Verification          | Self-checking TX→RX loopback        |
| Simulation            | Cadence NCSim + SimVision           |
| Synthesis             | Cadence Genus 21.14 (with SDC)      |
| Cells (constrained)   | 126                                 |
| Timing                | 74/74 paths met, WNS = 0            |
| Total Power           | ≈ 15.75 µW                          |
| Area (initial run)    | 1341.984 µm² (124 cells, 72.5% sequential) |
