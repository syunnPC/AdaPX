--  SPDX-License-Identifier: Apache-2.0

with AdaPX_RT.Console;
with AdaPX_RT.Serial;

package body Ada.Text_IO is
   use type AdaPX_RT.Word;

   Std_In : aliased constant File_Type := (Kind => Input);
   Std_Out : aliased constant File_Type := (Kind => Output);
   Std_Err : aliased constant File_Type := (Kind => Error);
   Cur_Out : File_Access := Std_Out'Access;
   Cur_Err : File_Access := Std_Err'Access;

   type Position is record
      Column, Line, Page : Positive_Count := 1;
      Columns, Lines : Count := Unbounded;
   end record;
   Where : array (Input .. Error) of Position := [others => <>];

   Pending : AdaPX_RT.Word := AdaPX_RT.Console.No_Input;
   Skip_LF : Boolean := False;
   End_Marker : constant Character := ASCII.EOT;

   procedure Check_Input (File : File_Type);
   procedure Check_Output (File : File_Type);
   procedure Check_Open (File : File_Type);
   procedure Fill (Blocking : Boolean);
   function Peek return Character;
   function Take return Character;
   procedure Track (Kind : Stream; Item : Character);
   procedure Emit (Kind : Stream; Item : Character);
   function Read_Line (File : File_Type) return String;

   procedure Check_Open (File : File_Type) is
   begin
      if not Is_Open (File) then
         raise Status_Error;
      end if;
   end Check_Open;

   procedure Check_Input (File : File_Type) is
   begin
      Check_Open (File);
      if File.Kind /= Input then
         raise Mode_Error;
      end if;
   end Check_Input;

   procedure Check_Output (File : File_Type) is
   begin
      Check_Open (File);
      if File.Kind = Input then
         raise Mode_Error;
      end if;
   end Check_Output;

   procedure Create
     (File : in out File_Type; Mode : File_Mode := Out_File;
      Name : String := ""; Form : String := "")
   is
      pragma Unreferenced (Mode, Name, Form);
   begin
      if Is_Open (File) then
         raise Status_Error;
      end if;
      raise Use_Error;
   end Create;

   procedure Open
     (File : in out File_Type; Mode : File_Mode;
      Name : String; Form : String := "")
   is
   begin
      Create (File, Mode, Name, Form);
   end Open;

   procedure Close (File : in out File_Type) is
   begin
      Check_Open (File);
      raise Use_Error;
   end Close;

   procedure Delete (File : in out File_Type) is
   begin
      Close (File);
   end Delete;

   procedure Reset (File : in out File_Type; Mode : File_Mode) is
      pragma Unreferenced (Mode);
   begin
      Close (File);
   end Reset;

   procedure Reset (File : in out File_Type) is
   begin
      Close (File);
   end Reset;

   function Mode (File : File_Type) return File_Mode is
   begin
      Check_Open (File);
      return (if File.Kind = Input then In_File else Out_File);
   end Mode;

   function Name (File : File_Type) return String is
   begin
      Check_Open (File);
      return (case File.Kind is
              when Input => "stdin", when Output => "stdout",
              when Error => "stderr", when Closed => "");
   end Name;

   function Form (File : File_Type) return String is
   begin
      Check_Open (File);
      return "";
   end Form;

   function Is_Open (File : File_Type) return Boolean is (File.Kind /= Closed);

   procedure Set_Input (File : File_Type) is
   begin
      Check_Input (File);
   end Set_Input;

   procedure Set_Output (File : File_Type) is
   begin
      Check_Output (File);
      Cur_Out := (if File.Kind = Output then Std_Out'Access else Std_Err'Access);
   end Set_Output;

   procedure Set_Error (File : File_Type) is
   begin
      Check_Output (File);
      Cur_Err := (if File.Kind = Output then Std_Out'Access else Std_Err'Access);
   end Set_Error;

   function Standard_Input return File_Type is ((Kind => Input));
   function Standard_Output return File_Type is ((Kind => Output));
   function Standard_Error return File_Type is ((Kind => Error));
   function Current_Input return File_Type is ((Kind => Input));
   function Current_Output return File_Type is ((Kind => Cur_Out.Kind));
   function Current_Error return File_Type is ((Kind => Cur_Err.Kind));
   function Standard_Input return File_Access is (Std_In'Access);
   function Standard_Output return File_Access is (Std_Out'Access);
   function Standard_Error return File_Access is (Std_Err'Access);
   function Current_Input return File_Access is (Std_In'Access);
   function Current_Output return File_Access is (Cur_Out);
   function Current_Error return File_Access is (Cur_Err);

   procedure Flush (File : File_Type) is
   begin
      Check_Output (File);
      AdaPX_RT.Serial.Flush;
   end Flush;

   procedure Flush is
   begin
      Flush (Cur_Out.all);
   end Flush;

   procedure Track (Kind : Stream; Item : Character) is
      Pos : Position renames Where (Kind);
   begin
      case Item is
         when ASCII.LF =>
            Pos.Line := Pos.Line + 1;
            Pos.Column := 1;
         when ASCII.FF =>
            Pos.Page := Pos.Page + 1;
            Pos.Line := 1;
            Pos.Column := 1;
         when others =>
            Pos.Column := Pos.Column + 1;
      end case;
   exception
      when Constraint_Error =>
         raise Layout_Error;
   end Track;

   procedure Emit (Kind : Stream; Item : Character) is
   begin
      AdaPX_RT.Console.Put (Item);
      Track (Kind, Item);
   end Emit;

   procedure Fill (Blocking : Boolean) is
      C : Character;
   begin
      while Pending = AdaPX_RT.Console.No_Input loop
         if Blocking then
            C := AdaPX_RT.Console.Read;
         else
            Pending := AdaPX_RT.Console.Try_Read;
            if Pending = AdaPX_RT.Console.No_Input then
               return;
            end if;
            C := Character'Val (Pending);
         end if;
         if Skip_LF and then C = ASCII.LF then
            Skip_LF := False;
            Pending := AdaPX_RT.Console.No_Input;
         else
            Skip_LF := C = ASCII.CR;
            Pending := Character'Pos (if Skip_LF then ASCII.LF else C);
         end if;
      end loop;
   end Fill;

   function Peek return Character is
   begin
      Fill (True);
      return Character'Val (Pending);
   end Peek;

   function Take return Character is
      Item : constant Character := Peek;
   begin
      if Item = End_Marker then
         raise End_Error;
      end if;
      Pending := AdaPX_RT.Console.No_Input;
      Track (Input, Item);
      return Item;
   end Take;

   procedure Set_Line_Length (File : File_Type; To : Count) is
   begin
      Check_Output (File);
      Where (File.Kind).Columns := To;
   end Set_Line_Length;

   procedure Set_Page_Length (File : File_Type; To : Count) is
   begin
      Check_Output (File);
      Where (File.Kind).Lines := To;
   end Set_Page_Length;

   function Line_Length (File : File_Type) return Count is
   begin
      Check_Output (File);
      return Where (File.Kind).Columns;
   end Line_Length;

   function Page_Length (File : File_Type) return Count is
   begin
      Check_Output (File);
      return Where (File.Kind).Lines;
   end Page_Length;

   procedure New_Line (File : File_Type; Spacing : Positive_Count := 1) is
      Pos : Position renames Where (File.Kind);
   begin
      Check_Output (File);
      for Line_Index in 1 .. Spacing loop
         Emit (File.Kind, ASCII.LF);
         if Pos.Lines /= Unbounded and then Pos.Line > Pos.Lines then
            Emit (File.Kind, ASCII.FF);
         end if;
      end loop;
   end New_Line;

   procedure Skip_Line (File : File_Type; Spacing : Positive_Count := 1) is
      Item : Character;
   begin
      Check_Input (File);
      for Line_Index in 1 .. Spacing loop
         loop
            Item := Take;
            exit when Item = ASCII.LF;
         end loop;
      end loop;
   end Skip_Line;

   function End_Of_Line (File : File_Type) return Boolean is
   begin
      Check_Input (File);
      return Peek in ASCII.LF | ASCII.FF | End_Marker;
   end End_Of_Line;

   procedure New_Page (File : File_Type) is
   begin
      Check_Output (File);
      if Where (File.Kind).Column /= 1 then
         Emit (File.Kind, ASCII.LF);
      end if;
      Emit (File.Kind, ASCII.FF);
   end New_Page;

   procedure Skip_Page (File : File_Type) is
      Item : Character;
   begin
      Check_Input (File);
      loop
         Item := Take;
         exit when Item = ASCII.FF;
      end loop;
   end Skip_Page;

   function End_Of_Page (File : File_Type) return Boolean is
   begin
      Check_Input (File);
      return Peek in ASCII.FF | End_Marker;
   end End_Of_Page;

   function End_Of_File (File : File_Type) return Boolean is
   begin
      Check_Input (File);
      return Peek = End_Marker;
   end End_Of_File;

   procedure Set_Col (File : File_Type; To : Positive_Count) is
      Item : Character;
   begin
      Check_Open (File);
      if File.Kind = Input then
         if To < Col (File) then
            Skip_Line (File);
         end if;
         while Col (File) < To loop
            Item := Take;
            pragma Unreferenced (Item);
         end loop;
      else
         if Line_Length (File) /= Unbounded and then To > Line_Length (File)
         then
            raise Layout_Error;
         end if;
         if To < Col (File) then
            New_Line (File);
         end if;
         while Col (File) < To loop
            Put (File, ' ');
         end loop;
      end if;
   end Set_Col;

   procedure Set_Line (File : File_Type; To : Positive_Count) is
   begin
      Check_Open (File);
      if File.Kind = Input then
         if To < Line (File) then
            Skip_Page (File);
         end if;
         while Line (File) < To loop
            Skip_Line (File);
         end loop;
      else
         if Page_Length (File) /= Unbounded and then To > Page_Length (File)
         then
            raise Layout_Error;
         end if;
         if To < Line (File) then
            New_Page (File);
         end if;
         while Line (File) < To loop
            New_Line (File);
         end loop;
      end if;
   end Set_Line;

   function Col (File : File_Type) return Positive_Count is
   begin
      Check_Open (File);
      return Where (File.Kind).Column;
   end Col;

   function Line (File : File_Type) return Positive_Count is
   begin
      Check_Open (File);
      return Where (File.Kind).Line;
   end Line;

   function Page (File : File_Type) return Positive_Count is
   begin
      Check_Open (File);
      return Where (File.Kind).Page;
   end Page;

   procedure Get (File : File_Type; Item : out Character) is
   begin
      Check_Input (File);
      loop
         Item := Take;
         exit when Item not in ASCII.LF | ASCII.FF;
      end loop;
   end Get;

   procedure Put (File : File_Type; Item : Character) is
      Pos : Position renames Where (File.Kind);
   begin
      Check_Output (File);
      if Pos.Columns /= Unbounded and then Pos.Column > Pos.Columns then
         New_Line (File);
      end if;
      Emit (File.Kind, Item);
   end Put;

   procedure Look_Ahead
     (File : File_Type; Item : out Character; End_Of_Line : out Boolean)
   is
   begin
      Check_Input (File);
      Item := Peek;
      End_Of_Line := Item in ASCII.LF | ASCII.FF | End_Marker;
      if End_Of_Line then
         Item := ASCII.NUL;
      end if;
   end Look_Ahead;

   procedure Look_Ahead (Item : out Character; End_Of_Line : out Boolean) is
   begin
      Look_Ahead (Std_In, Item, End_Of_Line);
   end Look_Ahead;

   procedure Get_Immediate (File : File_Type; Item : out Character) is
   begin
      Check_Input (File);
      Item := Take;
   end Get_Immediate;

   procedure Get_Immediate
     (File : File_Type; Item : out Character; Available : out Boolean)
   is
   begin
      Check_Input (File);
      Fill (False);
      Available := Pending /= AdaPX_RT.Console.No_Input;
      Item := (if Available then Take else ASCII.NUL);
   end Get_Immediate;

   procedure Get_Immediate (Item : out Character; Available : out Boolean) is
   begin
      Get_Immediate (Std_In, Item, Available);
   end Get_Immediate;

   procedure Get (File : File_Type; Item : out String) is
   begin
      Check_Input (File);
      for Element of Item loop
         Get (File, Element);
      end loop;
   end Get;

   procedure Put (File : File_Type; Item : String) is
   begin
      Check_Output (File);
      for Element of Item loop
         Put (File, Element);
      end loop;
   end Put;

   procedure Get_Line (File : File_Type; Item : out String; Last : out Natural)
   is
      Next : Character;
   begin
      Check_Input (File);
      Last := Item'First - 1;
      if Item'Length > 0 and then End_Of_File (File) then
         raise End_Error;
      end if;
      for Index in Item'Range loop
         Next := Peek;
         if Next = End_Marker then
            return;
         end if;
         Next := Take;
         exit when Next in ASCII.LF | ASCII.FF;
         Item (Index) := Next;
         Last := Index;
      end loop;
   end Get_Line;

   procedure Get_Line (Item : out String; Last : out Natural) is
   begin
      Get_Line (Std_In, Item, Last);
   end Get_Line;

   function Read_Line (File : File_Type) return String is
      Buffer : String (1 .. 128);
      Last : Natural;
   begin
      Get_Line (File, Buffer, Last);
      if Last < Buffer'Last or else End_Of_File (File) then
         return Buffer (1 .. Last);
      end if;
      return Buffer & Read_Line (File);
   end Read_Line;

   function Get_Line (File : File_Type) return String is (Read_Line (File));
   function Get_Line return String is (Get_Line (Std_In));

   procedure Put_Line (File : File_Type; Item : String) is
   begin
      Put (File, Item);
      New_Line (File);
   end Put_Line;

   function Line_Length return Count is (Line_Length (Cur_Out.all));

   function Page_Length return Count is (Page_Length (Cur_Out.all));

   function End_Of_Line return Boolean is (End_Of_Line (Std_In));

   function End_Of_Page return Boolean is (End_Of_Page (Std_In));

   function End_Of_File return Boolean is (End_Of_File (Std_In));

   function Col return Positive_Count is (Col (Cur_Out.all));

   function Line return Positive_Count is (Line (Cur_Out.all));

   function Page return Positive_Count is (Page (Cur_Out.all));

   procedure Set_Line_Length (To : Count) is
   begin
      Set_Line_Length (Cur_Out.all, To);
   end Set_Line_Length;

   procedure Set_Page_Length (To : Count) is
   begin
      Set_Page_Length (Cur_Out.all, To);
   end Set_Page_Length;

   procedure New_Line (Spacing : Positive_Count := 1) is
   begin
      New_Line (Cur_Out.all, Spacing);
   end New_Line;

   procedure Skip_Line (Spacing : Positive_Count := 1) is
   begin
      Skip_Line (Std_In, Spacing);
   end Skip_Line;

   procedure New_Page is
   begin
      New_Page (Cur_Out.all);
   end New_Page;

   procedure Skip_Page is
   begin
      Skip_Page (Std_In);
   end Skip_Page;

   procedure Set_Col (To : Positive_Count) is
   begin
      Set_Col (Cur_Out.all, To);
   end Set_Col;

   procedure Set_Line (To : Positive_Count) is
   begin
      Set_Line (Cur_Out.all, To);
   end Set_Line;

   procedure Get (Item : out Character) is
   begin
      Get (Std_In, Item);
   end Get;

   procedure Get (Item : out String) is
   begin
      Get (Std_In, Item);
   end Get;

   procedure Put (Item : Character) is
   begin
      Put (Cur_Out.all, Item);
   end Put;

   procedure Put (Item : String) is
   begin
      Put (Cur_Out.all, Item);
   end Put;

   procedure Put_Line (Item : String) is
   begin
      Put_Line (Cur_Out.all, Item);
   end Put_Line;

   procedure Get_Immediate (Item : out Character) is
   begin
      Get_Immediate (Std_In, Item);
   end Get_Immediate;
end Ada.Text_IO;
