--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT;

package Pipeline is
   function Output return AdaPX_RT.Word;
   procedure Release_Auditor;
end Pipeline;
