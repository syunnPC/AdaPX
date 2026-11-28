--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 1992-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's s-finroo.ads.
--  GCC source: https://gcc.gnu.org/git/ (releases/gcc-16.1.0).
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.
--  Made the root finalization operations null procedures.

package System.Finalization_Root with Preelaborate is
   type Root_Controlled is abstract tagged null record
     with Finalizable => (Initialize => Initialize,
                          Adjust => Adjust,
                          Finalize => Finalize,
                          Relaxed_Finalization => Standard.False);

   procedure Initialize (Object : in out Root_Controlled) is null;
   procedure Adjust (Object : in out Root_Controlled) is null;
   procedure Finalize (Object : in out Root_Controlled) is null;
end System.Finalization_Root;
