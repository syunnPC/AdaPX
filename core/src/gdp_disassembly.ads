--  SPDX-License-Identifier: Apache-2.0

with GDP;
with GDP_Operators;

package GDP_Disassembly
  with SPARK_Mode
is
   type Inspect_Status is (Decoded, Truncated_Instruction, Reserved_Encoding);

   --  Next_IP is the first bit after the instruction, even for a branch.
   procedure Inspect
     (Code    : GDP.Byte_Array;
      IP      : GDP.Bit_Address;
      Next_IP : out GDP.Bit_Address;
      Name    : out GDP_Operators.Operator_Id;
      Status  : out Inspect_Status)
   with Pre => Code'Length <= GDP.Max_Code_Bytes;
end GDP_Disassembly;
