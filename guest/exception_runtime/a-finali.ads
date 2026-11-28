--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's a-finali.ads.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Rewrote warning pragmas and simplified private derived declarations.
--
--  The GCC copyright and license apply to the private part.
--  The public declarations are derived from the Ada Reference Manual.
--
--  Ada Reference Manual - Language and Standard Libraries
--
--  Copyright © 1992, 1993, 1994, 1995, Intermetrics, Inc.
--
--  This copyright is assigned to the U.S. Government. All rights reserved.
--
--  This document may be copied, in whole or in part, in any form or by any
--  means, as is or with alterations, provided that (1) alterations are
--  clearly marked as alterations and (2) this copyright notice is included
--  unmodified in any copy. Compiled copies of standard library units and
--  examples need not contain this copyright notice so long as the notice is
--  included in all copies of source code and documentation.

pragma Warnings (Off, "*wrong categorization*");
pragma Warnings (Off, "pure unit cannot depend on non-pure unit");
with System.Finalization_Root;
pragma Warnings (On, "pure unit cannot depend on non-pure unit");
pragma Warnings (On, "*wrong categorization*");

package Ada.Finalization with Pure is
   type Controlled is abstract tagged private
     with Preelaborable_Initialization;
   procedure Initialize (Object : in out Controlled) is null;
   procedure Adjust (Object : in out Controlled) is null;
   procedure Finalize (Object : in out Controlled) is null;

   type Limited_Controlled is abstract tagged limited private
     with Preelaborable_Initialization;
   procedure Initialize (Object : in out Limited_Controlled) is null;
   procedure Finalize (Object : in out Limited_Controlled) is null;

private
   type Controlled is abstract new System.Finalization_Root.Root_Controlled
     with null record;
   type Limited_Controlled is abstract new
     System.Finalization_Root.Root_Controlled with null record;
end Ada.Finalization;
