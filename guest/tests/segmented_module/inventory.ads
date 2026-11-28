--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;

package Inventory is
   subtype Word is AdaPX_RT.Word;
   type Products is array (Word range 0 .. 4_127) of Word
     with Volatile_Components;
   Stock : Products :=
     [0 => 12, 1 => 27, 63 => 102, others => 0];
end Inventory;
