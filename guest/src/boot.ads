--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;

function Boot return AdaPX_RT.Word
  with Export, Convention => C, External_Name => "main",
       SPARK_Mode, Side_Effects, Always_Terminates => False;
