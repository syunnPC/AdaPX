--  SPDX-License-Identifier: GPL-3.0-or-later WITH GCC-exception-3.1
--
--  Copyright (C) 2011-2026, Free Software Foundation, Inc.
--
--  Adapted for AdaPX on 2026-11-28 from GCC 16 GNAT's a-undesu.adb.
--  Qualified the subpool finalization call for the AdaPX runtime.
--
--  The GNAT portions are licensed under the GNU General Public License,
--  version 3 or later, with the GCC Runtime Library Exception, version 3.1.
--  See Licenses/gcc-runtime/COPYING3 and COPYING.RUNTIME.

procedure Ada.Unchecked_Deallocate_Subpool
  (Subpool : in out System.Storage_Pools.Subpools.Subpool_Handle)
is
begin
   System.Storage_Pools.Subpools.Finalize_And_Deallocate (Subpool);
end Ada.Unchecked_Deallocate_Subpool;
