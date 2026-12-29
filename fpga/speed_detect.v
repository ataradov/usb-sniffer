// SPDX-License-Identifier: BSD-3-Clause
// Copyright (c) 2023, Alex Taradov <alex@taradov.com>. All rights reserved.

`timescale 1ns / 1ps

module speed_detect (
  input         clk_i,

  input   [1:0] dm_i,
  input   [1:0] dp_i,
  input         vbus_i,
  input         rx_active_i,

  output  [1:0] speed_o
);

//-----------------------------------------------------------------------------
// This is a qick and dirty bus speed detector for switching the transciever
// to the right speed. The actual protocol verification and decoding happens
// on the host side. This algorithm may get confused by non-compliant behaviour,
// but it is fine, since when debugging a misbehaving target device, speed
// negotiation must be debugged first and the correct reception of the frames
// does not matter as much. There is always an option for manual speed
// selection as well.

//-----------------------------------------------------------------------------
localparam
  USB_SPEED_LS    = 2'b00,
  USB_SPEED_FS    = 2'b01,
  USB_SPEED_HS    = 2'b10,
  USB_SPEED_RESET = 2'b11;

localparam
  ST_IDLE    = 2'd0,
  ST_WAIT    = 2'd1,
  ST_DETECT  = 2'd2,
  ST_HS_WAIT = 2'd3;

//-----------------------------------------------------------------------------
reg [1:0] dmp_r, dpp_r;
reg [1:0] dm_r, dp_r;
reg [5:0] holdoff_r;

always @(posedge clk_i) begin
  { dmp_r, dpp_r } <= { dm_i, dp_i };
end

always @(posedge clk_i) begin
  if ({ dmp_r, dpp_r } != { dm_i, dp_i })
    holdoff_r <= 6'd0;
  else if (holdoff_r == 6'd63) // ~1 us
    { dm_r, dp_r } <= { dm_i, dp_i };
  else
    holdoff_r <= holdoff_r + 6'd1;
end

//-----------------------------------------------------------------------------
reg [1:0] speed_r = USB_SPEED_RESET;

//-----------------------------------------------------------------------------
// An idle HS bus looks like SE0, so a reset can only be told apart from it by
// waiting for much longer than a microframe. An idle LS/FS bus is never in SE0,
// and the longest legitimate SE0 there is about 1.3 us (LS EOP / keep-alive), so
// a much shorter time is enough. This is needed to catch HS devices that chirp
// soon after the start of the reset, and buses that resume into HS.
localparam
  RESET_TIME_HS    = 18'd65535, // 1.09 ms
  RESET_TIME_LS_FS = 18'd180;   // 3 us

reg [17:0] reset_timer_r;

wire ls_fs_w = (speed_r == USB_SPEED_LS) || (speed_r == USB_SPEED_FS);

wire reset_w = (reset_timer_r == RESET_TIME_HS) ||
    (ls_fs_w && (reset_timer_r >= RESET_TIME_LS_FS));

always @(posedge clk_i) begin
  if ((dm_i != 2'd0) || (dp_i != 2'd0) || rx_active_i)
    reset_timer_r <= 18'd0;
  else if (!reset_w)
    reset_timer_r <= reset_timer_r + 18'd1;
end

//-----------------------------------------------------------------------------
reg [1:0] state_r = ST_IDLE;

// FS idle is normally above the top comparator threshold (about 2.67 V), but a
// weak pull-up may leave it just below that. Host chirps can also reach the middle
// level, but only for up to 60 us at a time, so waiting for longer is safe.
localparam WEAK_J_TIME = 14'd12000; // 200 us

reg [13:0] weak_j_timer_r;

wire weak_j_w = (weak_j_timer_r == WEAK_J_TIME);

always @(posedge clk_i) begin
  if ((dm_r != 2'd0) || (dp_r != 2'd2))
    weak_j_timer_r <= 14'd0;
  else if (!weak_j_w)
    weak_j_timer_r <= weak_j_timer_r + 14'd1;
end

always @(posedge clk_i) begin
  if (reset_w || !vbus_i) begin
    speed_r <= USB_SPEED_RESET;
    state_r <= ST_WAIT;
  end else if (ST_WAIT == state_r) begin
    if ((dm_r != 2'd0) || (dp_r != 2'd0))
      state_r <= ST_DETECT;
  end else if (ST_DETECT == state_r) begin
    if ((dm_r == 2'd3) && (dp_r == 2'd0)) begin
      speed_r <= USB_SPEED_LS;
      state_r <= ST_IDLE;
    end else if (((dm_r == 2'd0) && (dp_r == 2'd3)) || weak_j_w) begin
      speed_r <= USB_SPEED_FS;
      state_r <= ST_IDLE;
    end else if ((dm_r == 2'd2) && (dp_r == 2'd0)) begin
      state_r <= ST_HS_WAIT;
    end
    // Otherwise the lines are still settling, so keep looking

  end else if (ST_HS_WAIT == state_r) begin
    if ((dm_r == 2'd1) || (dp_r == 2'd1)) begin
      speed_r <= USB_SPEED_HS;
      state_r <= ST_IDLE;
    end else if ((dm_r == 2'd3) || (dp_r == 2'd3)) begin
      state_r <= ST_DETECT; // LS/FS level, so it was not a chirp
    end
  end
end

//-----------------------------------------------------------------------------
assign speed_o = speed_r;

endmodule


