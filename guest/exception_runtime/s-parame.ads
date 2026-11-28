--  SPDX-License-Identifier: Apache-2.0

package System.Parameters with Pure is
   type Size_Type is range -(2 ** 31) .. 2 ** 31 - 1;
   Unspecified_Size : constant Size_Type := Size_Type'First;
   Runtime_Default_Sec_Stack_Size : constant Size_Type := 4096;
end System.Parameters;
