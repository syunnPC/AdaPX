--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Machine with Preelaborate, SPARK_Mode is
   function Read_Process_Clock return Word
     with Import, Convention => C, Volatile_Function, Global => null,
          External_Name => "adapx_read_process_clock";
end AdaPX_RT.Machine;
