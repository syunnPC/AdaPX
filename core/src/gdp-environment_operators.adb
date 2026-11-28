--  SPDX-License-Identifier: Apache-2.0

with GDP_Disassembly; use GDP_Disassembly;
with GDP_Operators;   use GDP_Operators;
with GDP.Memory_Execution;

package body GDP.Environment_Operators
  with SPARK_Mode
is
   procedure Step
     (RAM                                                      :
        in out Byte_Array;
      Code_Base, Code_Length, Context_Fence, Context_AP_Length : Natural;
      State                                                    :
        in out Machine;
      Result                                                   :
        out Step_Result)
   is
      Name             : Operator_Id;
      Unused_Following : Bit_Address;
      Status           : Inspect_Status;
   begin
      Inspect
        (RAM (Code_Base .. Code_Base + Code_Length - 1),
         State.IP,
         Unused_Following,
         Name,
         Status);
      if Status = Decoded
        and then Name
                 in Inspect_Access_Descriptor | Equal_Access | Restrict_Rights
      then
         Memory_Execution.Step
           (RAM,
            Code_Base,
            Code_Length,
            Context_Fence,
            Context_AP_Length,
            State,
            Result);
      else
         Result := Unsupported_Instruction;
      end if;
   end Step;
end GDP.Environment_Operators;
