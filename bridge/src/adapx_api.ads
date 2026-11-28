--  SPDX-License-Identifier: Apache-2.0

with Interfaces;
with System;

package AdaPX_API is
   subtype Word is Interfaces.Unsigned_32;

   function Create (Initial_IP : Word) return System.Address
   with Export, Convention => C, External_Name => "adapx_create";

   function Active_Program (State : System.Address) return Word
   with Export, Convention => C, External_Name => "adapx_active_program";

   procedure Destroy (State : System.Address)
   with Export, Convention => C, External_Name => "adapx_destroy";

   function Step
     (State  : System.Address;
      Data   : System.Address;
      Length : Word;
      IP     : access Word;
      Detail : access Word) return Word
   with Export, Convention => C, External_Name => "adapx_step";

   function Machine_Step
     (State, RAM                                 : System.Address;
      Length, Processor_ID, Entry_AD, Context_AD : Word;
      IP, Detail                                 : access Word) return Word
   with Export, Convention => C, External_Name => "adapx_machine_step";

   function Start_Processor
     (State, RAM               : System.Address;
      Length, Processor_ID     : Word;
      Entry_AD, Context_AD, IP : access Word;
      Overrides                : Word) return Word
   with Export, Convention => C, External_Name => "adapx_start_processor";

   function Inspect
     (Data       : System.Address;
      Length, IP : Word;
      Next_IP    : access Word;
      Name       : System.Address;
      Capacity   : Word) return Word
   with Export, Convention => C, External_Name => "adapx_inspect";

   function Exchange_IPC
     (State                 : System.Address;
      External_ID, Incoming : Word;
      Outgoing               : access Word) return Word
   with Export, Convention => C, External_Name => "adapx_exchange_ipc";

   procedure Set_External_RMW (State : System.Address; Busy : Word)
   with Export, Convention => C, External_Name => "adapx_set_external_rmw";

   function Port_Clock (State : System.Address) return Word
   with Export, Convention => C, External_Name => "adapx_port_clock";

   function Interface_Port
     (RAM                                         : System.Address;
      Length, Processor_Base, Opcode, Port_AD,
      Message_AD, Carrier_AD, Clock, Destination_AD : Word;
      Message, Signal                             : access Word) return Word
   with Export, Convention => C, External_Name => "adapx_ip_port";

   function Locate_Program
     (RAM                            : System.Address;
      Length, Processor_ID, Entry_AD : Word;
      Base, Size                     : access Word) return Word
   with Export, Convention => C, External_Name => "adapx_locate_program";
end AdaPX_API;
