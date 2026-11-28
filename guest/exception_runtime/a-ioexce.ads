--  SPDX-License-Identifier: LicenseRef-Ada-Reference-Manual
--
--  Ada Reference Manual declaration as used by GCC GNAT's a-ioexce.ads.
--  Adapted for AdaPX on 2026-11-28. Used Ada 2022 Pure aspect syntax and
--  adjusted whitespace.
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

package Ada.IO_Exceptions with Pure is
   Status_Error : exception;
   Mode_Error : exception;
   Name_Error : exception;
   Use_Error : exception;
   Device_Error : exception;
   End_Error : exception;
   Data_Error : exception;
   Layout_Error : exception;
end Ada.IO_Exceptions;
