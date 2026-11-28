--  SPDX-License-Identifier: Apache-2.0

package AdaPX_RT.Shared with Preelaborate, SPARK_Mode is
   type Cell is range 0 .. 3;

   function Read (Item : Cell) return Word with Side_Effects;
   function Publish (Item : Cell; Value : Word) return Boolean
     with Side_Effects;
end AdaPX_RT.Shared;
