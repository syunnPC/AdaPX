--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Processes; use AdaPX_RT.Processes;

package AdaPX_RT.Module_Control
  with Preelaborate, SPARK_Mode,
       Abstract_State =>
         (Machine_Image with External => (Async_Readers, Async_Writers)),
       Initializes => null
is
   pragma Elaborate_Body;

   procedure Create (SRO : Selector; Configuration, Description : Word)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_sto_create_typed";
   procedure Allocate (SRO, Target : Selector; Description : Word)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_sto_create";
   procedure Clear (Target : Selector)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_sto_null";
   function Load (Slot, Offset : Selector) return Word
     with Import, Convention => C, Global => (Input => Machine_Image),
          Volatile_Function, External_Name => "adapx_sto_load";
   procedure Store (Slot, Offset : Selector; Value : Word)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_sto_store";
   procedure Enter (Environment, Source : Selector)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True,
          External_Name => "adapx_enter_module_environment";
   procedure Restrict (Mask : Word; Target : Selector)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_restrict_ad";
   procedure Copy (Source, Target : Selector)
     with Import, Convention => C, Global => (In_Out => Machine_Image),
          Always_Terminates => True, External_Name => "adapx_copy_ad";
end AdaPX_RT.Module_Control;
