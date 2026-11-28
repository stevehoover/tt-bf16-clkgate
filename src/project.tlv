\m5_TLV_version 1d --inlineGen --debugSigsGtkwave --fmtFlatSignals --clkAlways: tl-x.org
\m5
   /**
   This template is for developing Tiny Tapeout designs using Makerchip.
   Verilog, SystemVerilog, and/or TL-Verilog can be used.
   Use of Tiny Tapeout Demo Boards (as virtualized in the VIZ tab) is supported.
   See the corresponding Git repository for build instructions.
   **/

   use(m5-1.0)  // See M5 docs in Makerchip IDE Learn menu.

   // ---SETTINGS---
   var(my_design, tt_um_stevehoover_bf16_clkgate)  /// Change tt_um_example to tt_um_<your-github-username>_<name-of-your-project>. (See README.md.)
   var(target, ASIC) /// Use "FPGA" for TT03 Demo Boards (without bidirectional I/Os).
   var(in_fpga, 1)   /// 1 to include the demo board visualization. (Note: Logic will be under /fpga_pins/fpga.)
   var(vga, 0)       /// 1 for a VGA design on the Tiny VGA Pmod (uo_out): drive R, G and B (all [1:0]; see tt_vga() in tiny_tapeout_lib.tlv)
                     /// Enables VGA features in Makerchip.
   var(vga_makerchip_scale, 1)
                     /// In Makerchip only, divide the VGA timing by this (e.g. 8 for 80x60), so whole frames fit in the
                     /// simulation (and its VIZ). Makerchip's TT VGA view then shows the small frame too.
   var(gamepad, 0)   /// 1 or 2: controllers on the Gamepad Pmod (ui_in[6:4]); read gamepad_up, etc. (see tt_gamepad()).
   var(debounce_inputs, 0)
                     /// Legal values:
                     ///   1: Provide synchronization and debouncing on all input signals.
                     ///   0: Don't provide synchronization and debouncing.
                     ///   m5_if_defined_as(MAKERCHIP, 1, 0, 1): Debounce unless in Makerchip.
   // --------------

   // If debouncing, your top module is wrapped within a debouncing module, so it has a different name.
   var(user_module_name, m5_if(m5_debounce_inputs, my_design, m5_my_design))
   var(debounce_cnt, m5_if_defined_as(MAKERCHIP, 1, 8'h03, 8'hff))
   // No TT lab outside of Makerchip.
   if_defined_as(MAKERCHIP, 1, [''], ['m5_set(in_fpga, 0)'])
   var(vga_scale, m5_if_defined_as(MAKERCHIP, 1, m5_vga_makerchip_scale, 1))  // (Read by the library.)

\SV
   // Include Tiny Tapeout Lab.
   m4_include_lib(['https://raw.githubusercontent.com/os-fpga/Virtual-FPGA-Lab/f18361f1ebbf39c6a910cfcee7b40bc1979360fd/tlv_lib/tiny_tapeout_lib.tlv'])

`ifndef MAKERCHIP  // (Makerchip provides its own.)
// The clock gate that SandPiper's --clkGate instantiates: sky130's integrated clock gate cell, or its behavior.
module clk_gate (output wire gated_clk, input wire free_clk, func_en, pwr_en, gating_override);
   wire en = func_en && (pwr_en || gating_override);
`ifdef SYNTHESIS
   sky130_fd_sc_hd__dlclkp_1 icg (.GCLK(gated_clk), .CLK(free_clk), .GATE(en));
`else
   logic latched_en;
   always_latch if (! free_clk) latched_en = en;
   assign gated_clk = free_clk && latched_en;
`endif
endmodule
`endif

// The fields of bfloat16 operand $_bits, in /_op. Subnormals are treated as zero.
\TLV unpack(/_op, $_bits)
   /_op
      $sign = $_bits[15];
      $exp[7:0] = $_bits[14:7];
      $zero = $exp == 8'h00;
      $inf = $exp == 8'hFF && $_bits[6:0] == 7'b0;
      $nan = $exp == 8'hFF && ! $inf;
      $man[7:0] = $zero ? 8'b0 : {1'b1, $_bits[6:0]};  // The significand, with its hidden bit.

// Checks |fpu's results against a reference model (in Makerchip), via double-precision reals. (The result of adding
// or multiplying two bfloat16s is exact in double precision, or close enough to round the same.)
\TLV bf16_check()
   \SV_plus
      logic fpu_error;  // (Read by the test bench.)
      // A bfloat16 as a real, with subnormals as zero.
      function automatic real bf16_to_real(input logic [15:0] x);
         logic [10:0] exp = x[14:7] == 8'h00 ? 11'h000 : x[14:7] == 8'hFF ? 11'h7FF : {3'b0, x[14:7]} + 11'd896;
         return \$bitstoreal({x[15], exp, exp == 11'h000 ? 7'b0 : x[6:0], 45'b0});
      endfunction
      // A real as a bfloat16, rounded to nearest, ties to even, with values below the normal range flushed to zero.
      function automatic logic [15:0] bf16_from_real(input real r);
         logic [63:0] d = \$realtobits(r);
         int exp = int'(d[62:52]) - 896;  // (Before rounding.)
         logic [8:0] sig = {1'b1, d[51:45]} + {8'b0, d[44] && (d[45] || d[43:0] != 44'b0)};
         int r_exp = exp + int'(sig[8]);
         return r != r ? 16'h7FC0 :
                exp <= 0 ? {d[63], 15'b0} :
                r_exp >= 255 ? {d[63], 8'hFF, 7'b0} :  // (Including infinity.)
                {d[63], r_exp[7:0], sig[6:0]};
      endfunction
      function automatic logic [15:0] bf16_op(input logic [15:0] a, b, input logic mul);
         return bf16_from_real(mul ? bf16_to_real(a) * bf16_to_real(b) : bf16_to_real(a) + bf16_to_real(b));
      endfunction
   |fpu
      @5
         ?$valid
            $expected[15:0] = bf16_op($a, $b, $mul);
            $error = $res != $expected;
            \SV_plus
               always @(posedge clk) if ($valid && $error)
                  \$display("FPU error: \%h \%s \%h = \%h, expected \%h", $a, $mul ? "*" : "+", $b, $res, $expected);
         *fpu_error = $valid && $error;

// Your design, in scope /_top (/fpga, in the TT demo board's FPGA, or /top), with the VGA and gamepad support its
// settings ask for.
\TLV my_design(/_top)
   m5_if(m5_vga, ['m5+tt_vga(0)'])  // 0: the pixel latency (see tt_vga()).
   m5_if(m5_gamepad, ['m5+tt_gamepad(/_top, m5_gamepad)'])

   //   #####  #            #   #      #   #  #####  ####   #####
   //     #    #            #   #      #   #  #      #   #  #
   //     #    #      ###   #   #      #####  ####   ####   ####
   //     #    #             # #       #   #  #      #  #   #
   //     #    #####          #        #   #  #####  #   #  #####
   //
   // Your TL-Verilog logic, if any, and optionally \viz_js (for TL-Verilog or Verilog logic), which overlays the
   // demo board's FPGA chip. Inputs: *ui_in[7:0], *uio_in[7:0] (the bits where uio_oe[7:0] is 0). From deeper
   // scopes, reach this one's signals as /_top$sig.

   // =====================================================================================================
   // A pipelined bfloat16 adder/multiplier (see docs/info.md for its interface). Its add and multiply paths
   // are separate pipelines (stages @1-@4) that share a rounding stage (@5), and each stage's logic is under a
   // when condition (?$active), so SandPiper's --clk* option (line 1) sets how idle stages are clocked.
   // Subnormal operands are treated as zero, and results below the normal range are flushed to zero.
   // =====================================================================================================
   |fpu
      @1
         // Operand registers: A is bytes [1:0]; B is bytes [3:2].
         /in_byte[3:0]
            $wr = *uio_in[2] && *uio_in[1:0] == #in_byte;
            ?$wr
               $Byte[7:0] <= *ui_in;
         // Self-test (uio_in[7]): random operations and operands, from an LFSR, rather than the pins', in a random
         // ui_in[1:0] + 1 quarters of the cycles.
         $selftest = *uio_in[7];
         $lfsr_en = $selftest || *reset;
         ?$lfsr_en
            $Lfsr[31:0] <= *reset ? 32'hACE11234 : {$Lfsr[30:0], $Lfsr[31] ^ $Lfsr[21] ^ $Lfsr[1] ^ $Lfsr[0]};
         $valid = $selftest ? $Lfsr[25:24] <= *ui_in[1:0] : *uio_in[5];
         $mul = $selftest ? $Lfsr[26] : *uio_in[4];
         // When to clock the stages: when they hold an operation, or always, in self-test with ui_in[2], to compare
         // with gating off in a clock-gated build. ($valid still gates the result, and the display.)
         $ungated = $selftest && *ui_in[2];
         $active = $valid || $ungated;
         ?$active
            $a[15:0] = $selftest ? $Lfsr[15:0] : {/in_byte[1]$Byte, /in_byte[0]$Byte};
            $b[15:0] = ($selftest ? $Lfsr[31:16] : {/in_byte[3]$Byte, /in_byte[2]$Byte}) ^
                       {*uio_in[3], 15'b0};  // (uio_in[3] negates B.)
            m5+unpack(/op_a, |fpu$a)
            m5+unpack(/op_b, |fpu$b)
            // Special results.
            $nan = /op_a$nan || /op_b$nan ||
                   ($mul ? (/op_a$inf && /op_b$zero) || (/op_a$zero && /op_b$inf)
                         : /op_a$inf && /op_b$inf && /op_a$sign != /op_b$sign);
            $inf = /op_a$inf || /op_b$inf;
            $inf_sign = $mul ? /op_a$sign ^ /op_b$sign : /op_a$inf ? /op_a$sign : /op_b$sign;

         // Each path produces a normalized result: $n_sign, $n_exp (biased, signed), and $n_sig, the significand,
         // {hidden bit, 7 fraction bits, guard, round, sticky}, or 0 for a zero result.
         /add
            $valid = |fpu$valid && ! |fpu$mul;
            $active = $valid || |fpu$ungated;
            ?$active
               // Order the operands by magnitude.
               $swap = {|fpu/op_b$exp, |fpu/op_b$man} > {|fpu/op_a$exp, |fpu/op_a$man};
               $big_sign = $swap ? |fpu/op_b$sign : |fpu/op_a$sign;
               $big_exp[7:0] = $swap ? |fpu/op_b$exp : |fpu/op_a$exp;
               $big_man[7:0] = $swap ? |fpu/op_b$man : |fpu/op_a$man;
               $small_man[7:0] = $swap ? |fpu/op_a$man : |fpu/op_b$man;
               $exp_diff[7:0] = $big_exp - ($swap ? |fpu/op_a$exp : |fpu/op_b$exp);
               $sub = |fpu/op_a$sign != |fpu/op_b$sign;
         /mul
            $valid = |fpu$valid && |fpu$mul;
            $active = $valid || |fpu$ungated;
            ?$active
               $n_sign = |fpu/op_a$sign ^ |fpu/op_b$sign;
               $exp_sum[9:0] = {2'b0, |fpu/op_a$exp} + {2'b0, |fpu/op_b$exp} - 10'd127;
      @2
         /add
            ?$active
               // Align the smaller significand, with guard, round and sticky bits.
               $shifted[21:0] = {$small_man, 14'b0} >> ($exp_diff > 8'd11 ? 4'd11 : $exp_diff[3:0]);
               $aligned[10:0] = {$shifted[21:12], $shifted[11:0] != 12'b0};
         /mul
            ?$active
               // Multiply the significands, in two halves.
               $prod_lo[11:0] = |fpu/op_a$man * |fpu/op_b$man[3:0];
               $prod_hi[11:0] = |fpu/op_a$man * |fpu/op_b$man[7:4];
      @3
         /add
            ?$active
               $sum[11:0] = $sub ? {1'b0, $big_man, 3'b0} - {1'b0, $aligned}
                                 : {1'b0, $big_man, 3'b0} + {1'b0, $aligned};
         /mul
            ?$active
               $prod[15:0] = {4'b0, $prod_lo} + {$prod_hi, 4'b0};
      @4
         /add
            ?$active
               // Normalize: right on a carry out, or left past leading zeros after cancellation.
               $lz[3:0] = $sum[10] ? 4'd0 : $sum[9] ? 4'd1 : $sum[8] ? 4'd2 : $sum[7] ? 4'd3 : $sum[6] ? 4'd4 :
                          $sum[5] ? 4'd5 : $sum[4] ? 4'd6 : $sum[3] ? 4'd7 : $sum[2] ? 4'd8 : $sum[1] ? 4'd9 :
                          $sum[0] ? 4'd10 : 4'd11;
               $n_sig[10:0] = $sum[11] ? {$sum[11:2], $sum[1:0] != 2'b0} : $sum[10:0] << $lz;
               $n_exp[9:0] = {2'b0, $big_exp} + ($sum[11] ? 10'd1 : - {6'b0, $lz});
               $n_sign = $big_sign && ! ($sub && $sum == 12'b0);  // x - x = +0.
         /mul
            ?$active
               // Normalize: the product of significands in [1, 2) is in [1, 4).
               $n_sig[10:0] = $prod[15] ? {$prod[15:6], $prod[5:0] != 6'b0} : {$prod[14:5], $prod[4:0] != 5'b0};
               $n_exp[9:0] = $exp_sum + {9'b0, $prod[15]};
         ?$active
            $n_sign = $mul ? /mul$n_sign : /add$n_sign;
            $n_exp[9:0] = $mul ? /mul$n_exp : /add$n_exp;
            $n_sig[10:0] = $mul ? /mul$n_sig : /add$n_sig;
      @5
         ?$active
            // Round to nearest, ties to even.
            $round_up = $n_sig[2] && ($n_sig[3] || $n_sig[1] || $n_sig[0]);
            $r_sig[8:0] = {1'b0, $n_sig[10:3]} + {8'b0, $round_up};
            $r_exp[9:0] = $n_exp + {9'b0, $r_sig[8]};  // (On a carry out, $r_sig[6:0] is 0, as needed.)
            $res[15:0] =
               $nan ? 16'h7FC0 :
               $inf ? {$inf_sign, 8'hFF, 7'b0} :
               ! $n_sig[10] || $n_exp[9] || $n_exp == 10'b0
                    ? {$n_sign, 15'b0} :                // Zero, or underflow, flushed to zero.
               ! $r_exp[9] && $r_exp[8:0] >= 9'd255
                    ? {$n_sign, 8'hFF, 7'b0} :          // Overflow to infinity.
                      {$n_sign, $r_exp[7:0], $r_sig[6:0]};
         ?$valid
            $Result[15:0] <= $res;
         // The latest result's selected byte, or, in self-test, on the seven-segment display (segments a-g on uo_out[0]
         // to [6]), the stages holding an operation: from the top (@1), down the left for an add or the right for a
         // multiply (@2, @4), through the middle (@3), to the bottom (@5).
         *uo_out = ! *uio_in[7] ? (*uio_in[6] ? $Result[15:8] : $Result[7:0]) :
                   {1'b0, <<2$valid, /add<<3$valid, /add<<1$valid, $valid, /mul<<1$valid, /mul<<3$valid, <<4$valid};
   m5_if_defined_as(MAKERCHIP, 1, ['m5+bf16_check()'])


// Set up the Tiny Tapeout lab environment.
\TLV tt_lab()
   /* verilator lint_off UNOPTFLAT */
   // Connect Tiny Tapeout I/Os to Virtual FPGA Lab.
   m5+tt_connections()

   // Instantiate the Virtual FPGA Lab.
   m5+board(/top, /fpga, 7, $, , my_design)
   // Label the switch inputs [0..7] (1..8 on the physical switch panel) (bottom-to-top).
   m5+tt_input_labels_viz(['"D0", "D1", "D2", "D3", "D4", "D5", "D6", "D7"'])

\SV


// ================================================
// A simple Makerchip Verilog test bench driving random stimulus.
// Modify the module contents to your needs.
// Only Makerchip's simulation defines MAKERCHIP, so other tools compiling this file (e.g. VGA Playground) skip it.
// ================================================

`ifdef MAKERCHIP
module top(input logic clk, input logic reset, input logic [31:0] cyc_cnt, output logic passed, output logic failed);
   // Tiny tapeout I/O signals.
   logic [7:0] ui_in, uio_in, uo_out, uio_out, uio_oe;
   logic [31:0] r;
   always @(posedge clk) r <= m5_if_defined_as(MAKERCHIP, 1, ['$urandom()'], ['0']);
   // Random writes and operations, with operand exponents mostly near 127, so results are mostly in range.
   assign uio_in = r[15:8];
   assign ui_in = uio_in[0] && r[18:16] != 3'b0 ? {r[7], 7'd60 + 7'(r[2:0])} : r[7:0];
   wire ena = 1'b1;  // High while the design is selected.
   wire rst_n = ! reset;

   /*
   // Or, to provide specific inputs at specific times...
   // BE SURE TO COMMENT THE ASSIGNMENT OF INPUTS ABOVE.
   // BE SURE TO DRIVE THESE ON THE B-PHASE OF THE CLOCK (ODD STEPS).
   // Driving on the rising clock edge creates a race with the clock that has unpredictable simulation behavior.
   initial begin
      #1  // Drive inputs on the B-phase.
         ui_in = 8'h0;
      #10 // Step past reset.
         ui_in = 8'hFF;
      // ...etc.
   end
   */

   // Instantiate the Tiny Tapeout module.
   m5_my_design tt(.*);

   assign passed = m5_if(m5_vga, ['cyc_cnt > m5_vga_sim_cycles'], ['cyc_cnt > 100']);
   assign failed = tt.fpu_error;
endmodule
`endif

// Provide a wrapper module to debounce input signals if requested.
// TODO: The debounce module is conditioned for TT03.
m5_if(m5_debounce_inputs, ['m5_tt_top(m5_my_design)'])
// The above macro expands to multiple lines. We enter a new \SV block to reset line tracking.
\SV



// The Tiny Tapeout module.
module m5_user_module_name (
    input  wire [7:0] ui_in,    // Dedicated inputs - connected to the input switches
    output wire [7:0] uo_out,   // Dedicated outputs - connected to the 7 segment display
    input  wire [7:0] uio_in,   // IOs: Bidirectional Input path
    output wire [7:0] uio_out,  // IOs: Bidirectional Output path
    output wire [7:0] uio_oe,   // IOs: Bidirectional Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // will go high when the design is enabled
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

   wire reset = ! rst_n;

   // List all potentially-unused inputs to prevent warnings
   (* keep *) wire _unused = &{ena, clk, reset, ui_in, uio_in, 1'b1};

\TLV
   m5_if(m5_in_fpga, ['m5+tt_lab()'], ['m5+my_design(/top)'])
   m5_if(m5_vga, ['m5+tt_vga_viz()'])

\SV_plus

   //   #   #  #####  ####   ###  #       ###    ####      #   #  #####  ####   #####
   //   #   #  #      #   #   #   #      #   #  #          #   #  #      #   #  #
   //   #   #  ####   ####    #   #      #   #  #  ##      #####  ####   ####   ####
   //    # #   #      #  #    #   #      #   #  #   #      #   #  #      #  #   #
   //     #    #####  #   #  ###  #####   ###    ####      #   #  #####  #   #  #####
   //
   // Your (System)Verilog logic, if any. (Module interface above.)



   // Connect Tiny Tapeout outputs
   assign uio_out = 8'b0;
   assign uio_oe = 8'b0;

endmodule
