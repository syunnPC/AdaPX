--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;         use AdaPX_RT;
with AdaPX_RT.Console; use AdaPX_RT.Console;
with Inventory;

procedure Inventory_Main is
   Total, Available, Low : Word := 0;
   Value : Word;
begin
   for Product in Inventory.Stock'Range loop
      Value := Inventory.Stock (Product);
      if Value /= 0 then
         Available := Available + 1;
         Total := Total + Value;
         if Value < 20 then
            Low := Low + 1;
         end if;
      end if;
   end loop;

   if Available = 3 and Total = 141 and Low = 1
     and Inventory.Stock (4_127) = 0
   then
      Put ("Stock total ");
      Put_Hex (Total);
      Put (ASCII.LF);
      Put ("Low-stock products ");
      Put_Hex (Low);
      Put (ASCII.LF);
      Inventory.Stock (4_127) := 150;
      Put ("Units received ");
      Put_Hex (Inventory.Stock (4_127));
      Put (ASCII.LF);
   else
      Put_Line ("Inventory image invalid");
   end if;
end Inventory_Main;
