// SPDX-License-Identifier: Apache-2.0
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

module usb_and_icg (
  input  logic clk,
  input  logic clk_disable,
  input  logic te,
  output logic clk_cg
);
`ifdef USB_USER_AND_ICG
  `USB_USER_AND_ICG u_icg (.clk(clk), .clk_disable(clk_disable), .te(te), .clk_cg(clk_cg));
`else
  logic en_latched;

  // te forces the clock enabled for DFT, overriding clk_disable.
  always_latch begin
    if (!clk) begin
      en_latched = !clk_disable || te;
    end
  end

  assign clk_cg = clk & en_latched;
`endif
endmodule
