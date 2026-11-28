--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Storage
  with Preelaborate, SPARK_Mode, Abstract_State => Arena, Initializes => Arena
is
   pragma Unevaluated_Use_Of_Old (Allow);
   type Owner is private;
   type Buffer is private;
   No_Owner : constant Owner;
   No_Buffer : constant Buffer;

   subtype Size is Word range 0 .. 2_048;
   subtype Capacity is Word range 0 .. 4_096;

   function Open_Owner return Owner
     with Global => (In_Out => Arena), Side_Effects;

   --  Total unallocated bytes, including space in separate extents.
   function Available return Capacity with Global => (Input => Arena);
   function Length (Client : Owner; Item : Buffer) return Size
     with Global => (Input => Arena);

   function Allocate (Client : Owner; Bytes : Size) return Buffer
     with Global => (In_Out => Arena), Side_Effects,
          Post => (if Allocate'Result = No_Buffer then
                     Available = Available'Old
                   else Length (Client, Allocate'Result) = Bytes
                     and Available < Available'Old);

   function Release (Client : Owner; Item : Buffer) return Boolean
     with Global => (In_Out => Arena), Side_Effects,
          Post => (if Release'Result then Length (Client, Item) = 0
                     and Available > Available'Old
                   else Available = Available'Old);

   function Write
     (Client : Owner; Item : Buffer; Offset : Word; Value : Word)
      return Boolean
     with Global => (Input => Arena), Side_Effects;
   procedure Read
     (Client : Owner; Item : Buffer; Offset : Word;
      Value : out Word; Success : out Boolean)
     with Global => (Input => Arena),
          Post => (if not Success then Value = 0);
private
   type Owner is new Word;
   type Buffer is new Word;
   No_Owner : constant Owner := 0;
   No_Buffer : constant Buffer := 0;
end AdaPX_RT.Storage;
