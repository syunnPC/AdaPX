/* SPDX-License-Identifier: Apache-2.0 */

/* 8086 attached processor bootstrap. Segment registers are set by start.s. */
extern void IoWrite8 (unsigned Port, unsigned Value);
extern void IoWrite16 (unsigned Port, unsigned Value);
extern unsigned IoRead8 (unsigned Port);
extern void IoDelay (void);
extern unsigned TestProcLink (void);
extern unsigned TransferEccWord (unsigned Write, unsigned Low, unsigned High);
extern void WriteScratchWord (unsigned Offset, unsigned Value);
extern unsigned ReadScratchWord (unsigned Offset);
extern unsigned ReadPayloadWord (unsigned Offset);
extern unsigned FindBootFile (unsigned Base, unsigned Limit);
extern unsigned FindRawSection (unsigned Cursor, unsigned End);
extern void WriteWindowLiterals (unsigned Offset, unsigned Words);
extern void WriteWindowZeros (unsigned Words);
extern void WriteControlWord (unsigned Offset, unsigned Value);
extern void IssueControlCommand (unsigned Command);
extern unsigned ReadControlStatus (unsigned Offset);
extern unsigned ReceiveSerialPayload (unsigned Offset, unsigned Capacity);
extern void ArmSerialWake (void);
extern unsigned WaitForSerialByte (void);
extern void ServiceConsole (void);
extern unsigned ReadAperture (unsigned Offset);
extern void WriteAperture (unsigned Offset, unsigned Value);

#define RESTART_MAGIC 0x4326U
#define RESTART_VALID 0x00e0U
#define RESTART_GDP_LOW 0x00e2U
#define RESTART_GDP_HIGH 0x00e4U
#define RESTART_IP_LOW 0x00e6U
#define RESTART_IP_HIGH 0x00e8U
#define RESTART_REQUEST 0x00f0U
#define RESTART_SAVED_CONTROL 0x00c0U
#define RESTART_WINDOW 0x7c00U
#define USART_DATA 0xd8U
#define USART_CONTROL 0xdaU
#define TIMER_COUNTER 0xd4U
#define TIMER_CONTROL 0xd6U
#define IP_CONTROL 0xf5U
#define IP_PPI_CONTROL 0xf6U
#define IP_PIC_COMMAND 0xf8U
#define IP_PIC_DATA 0xfaU
#define PIC_POLL 0x0cU
#define PIC_IRQ_PENDING 0x80U
#define PIC_IRQ_MASK 0x07U
#define PIC_EOI 0x20U

#define PAYLOAD_END 0x3ff0U
#define IP_ID_LOW 0x8000U
#define IP_ID_HIGH 0x8001U
#define MC_ERROR_LOW 0x8004U
#define MC_ERROR_HIGH 0x8005U
#define MC_SYNDROME 0x8006U
#define MC_ARRAY_ADDRESS 0x8007U
#define MC_DIAGNOSTIC_CONTROL 0x8008U
#define MC_DIAGNOSTIC_DATA 0x800aU
#define MC_SYSTEM_ID 0x800eU
#define MC_MEMORY_ERROR 2U
#define MC_FULL_WORD 2U
#define ECC_LOW_WORD 0x00ecU
#define ECC_HIGH_WORD 0x00eeU
#define RAM_LOW_APERTURE 0x7b00U
#define RAM_HIGH_APERTURE 0x7c00U
#define WINDOW4_IPC_STATE 2U
#define WINDOW4_PROCESS_SELECTOR 0x0cU
#define WINDOW4_FUNCTION_STATE 0x0eU
#define WINDOW4_RESULT 0x20U
#define WINDOW4_INCOMPLETE 0x0fU
#define WINDOW4_FAULT_LEVEL 0xc0U

#define ZERO_RUN 0x8000U
#define WINDOW_WORDS 0x8000U
#define BANK_WORDS 0x4000U
#define STORAGE_TOP 0x00eaU
#define LAST_ARRAY_HIGH 39U
#define SERIAL_HEADER_BYTES 12U
#define SERIAL_ADDRESS_BYTES 4U
#define SERIAL_DATA_BYTES 0x1000U
#define CENTRAL_LIMIT_LOW 0xfe00U
#define MAP_WINDOW 0U
#define SEND_TO_PROCESSOR 1U
#define MAP_READ_WRITE 0x004dU
#define MAP_BLOCK_WRITE 0x004bU
#define CONSOLE_PROCESS 4U
#define CONSOLE_MAILBOX_SELECTOR 36U
#define GDP_PROCESSOR_SELECTOR 40U
#define MAILBOX_TX_PENDING 0x7d00U
#define MAILBOX_RX_READY 0x7d02U

static
void
WriteConsoleByte (
  unsigned Byte
  )
{
  while ((IoRead8 (USART_CONTROL) & 1U) == 0U) {
  }
  IoWrite8 (USART_DATA, Byte);
}

static
unsigned
TestScratchRam (
  void
  )
{
  unsigned Address;

  for (Address = 0x0100U; Address <= 0x4000U; Address *= 2U) {
    WriteScratchWord (Address, Address ^ 0x55aaU);
  }
  for (Address = 0x0100U; Address <= 0x4000U; Address *= 2U) {
    if (ReadScratchWord (Address) != (Address ^ 0x55aaU)) {
      return 0U;
    }
    WriteScratchWord (Address, Address ^ 0xaa55U);
  }
  for (Address = 0x0100U; Address <= 0x4000U; Address *= 2U) {
    if (ReadScratchWord (Address) != (Address ^ 0xaa55U)) {
      return 0U;
    }
  }
  return 1U;
}

static
unsigned
WaitForInterfaceInterrupt (
  void
  )
{
  unsigned Attempt;
  for (Attempt = 0U; Attempt < 1024U; ++Attempt) {
    unsigned Interrupt;
    IoWrite8 (IP_PIC_COMMAND, PIC_POLL);
    Interrupt = IoRead8 (IP_PIC_COMMAND);
    if ((Interrupt & PIC_IRQ_PENDING) != 0U) {
      IoWrite8 (IP_PIC_COMMAND, PIC_EOI);
      return (Interrupt & PIC_IRQ_MASK) == 0U;
    }
  }
  return 0U;
}

static
void
ConfigureInterfaceInterrupts (
  unsigned Mask
  )
{
  IoWrite8 (IP_PIC_COMMAND, 0x13U);
  IoWrite8 (IP_PIC_DATA, 0x20U);
  IoWrite8 (IP_PIC_DATA, 0x01U);
  IoWrite8 (IP_PIC_DATA, Mask);
}

static
unsigned
InitializeInterfaceProcessor (
  void
  )
{
  IoWrite16 (IP_PPI_CONTROL, 0xc2c2U);

  /* A single edge-triggered 8259A receives CHIP.INT on IR0. */
  ConfigureInterfaceInterrupts (0xfeU);

  IoWrite8 (IP_CONTROL, 5U);
  IoWrite8 (IP_CONTROL, 4U);

  return WaitForInterfaceInterrupt ();
}

static
unsigned
ExecuteControlCommand (
  unsigned Command
  )
{
  unsigned Attempt;

  WriteControlWord (WINDOW4_FUNCTION_STATE, 0U);
  IssueControlCommand (Command);
  for (Attempt = 0U; Attempt < 1024U; ++Attempt) {
    unsigned State = ReadControlStatus (WINDOW4_FUNCTION_STATE);
    if ((State & WINDOW4_INCOMPLETE) == 0U) {
      return (State & WINDOW4_FAULT_LEVEL) == 0U;
    }
  }
  return 0U;
}

static
unsigned
MapWindow (
  unsigned Entry,
  unsigned State,
  unsigned Base,
  unsigned Mask,
  unsigned AddressLow,
  unsigned AddressHigh
  )
{
  WriteControlWord (0x12U, Entry);
  WriteControlWord (0x14U, State);
  WriteControlWord (0x16U, Base);
  WriteControlWord (0x18U, Mask);
  WriteControlWord (0x1aU, AddressLow);
  WriteControlWord (0x1cU, AddressHigh);
  return ExecuteControlCommand (MAP_WINDOW);
}

static
unsigned
TestMemoryController (
  void
  )
{
  unsigned Id = ReadAperture (IP_ID_LOW);
  unsigned Saved = ReadAperture (MC_DIAGNOSTIC_DATA);
  unsigned Valid;

  if ((Id == 0U) || (Id > 7U) || (ReadAperture (IP_ID_HIGH) != 0xffU)
      || (ReadAperture (MC_SYSTEM_ID) != 1U)) {
    return 0U;
  }
  WriteAperture (MC_DIAGNOSTIC_DATA, 0xa5U);
  Valid = ReadAperture (MC_DIAGNOSTIC_DATA) == 0xa5U;
  WriteAperture (MC_DIAGNOSTIC_DATA, 0x5aU);
  Valid = Valid && (ReadAperture (MC_DIAGNOSTIC_DATA) == 0x5aU);
  WriteAperture (MC_DIAGNOSTIC_DATA, Saved);
  return Valid;
}

static
unsigned
DiscoverStorage (
  void
  )
{
  unsigned Top = 3U;
  while (Top < LAST_ARRAY_HIGH) {
    unsigned Missing;
    if (MapWindow (3U, MAP_READ_WRITE, RAM_HIGH_APERTURE, 0xffffU, 0xfdf0U, Top + 4U) == 0U) {
      return 0U;
    }
    WriteAperture (MC_ERROR_LOW, 0U);
    (void)ReadAperture (RAM_HIGH_APERTURE);
    Missing = ReadAperture (MC_ERROR_HIGH) & MC_MEMORY_ERROR;
    if (MapWindow (3U, 0U, 0U, 0U, 0U, 0U) == 0U) {
      return 0U;
    }
    if (Missing != 0U) {
      WriteAperture (MC_ERROR_LOW, 0U);
      IoWrite8 (IP_PIC_COMMAND, PIC_POLL);
      if ((IoRead8 (IP_PIC_COMMAND) & PIC_IRQ_PENDING) != 0U) {
        IoWrite8 (IP_PIC_COMMAND, PIC_EOI);
      }
      break;
    }
    Top += 4U;
  }
  WriteScratchWord (STORAGE_TOP, Top);
  return 1U;
}

static
unsigned
MapArrayEnd (
  unsigned Array
  )
{
  return MapWindow (3U, MAP_READ_WRITE, RAM_HIGH_APERTURE, 0xffffU, 0xfdf0U, 4U * Array + 3U);
}

static
unsigned
TestCentralRam (
  void
  )
{
  unsigned Saved[(LAST_ARRAY_HIGH + 1U) / 4U];
  unsigned Arrays = (ReadScratchWord (STORAGE_TOP) + 1U) / 4U;
  unsigned Low;
  unsigned Count;
  unsigned Array;
  unsigned Valid;

  if (MapWindow (2U, MAP_READ_WRITE, RAM_LOW_APERTURE, 0xffffU, 0x0200U, 0U) == 0U) {
    return 0U;
  }

  WriteAperture (MC_ERROR_LOW, 0U);
  Low = ReadAperture (RAM_LOW_APERTURE);
  if ((ReadAperture (MC_ERROR_HIGH) & MC_MEMORY_ERROR) != 0U) {
    return 0U;
  }
  WriteAperture (RAM_LOW_APERTURE, 0x55U);
  /* Distinct tags expose aliased Storage Array addresses. */
  for (Count = 0U; Count < Arrays; ++Count) {
    if (MapArrayEnd (Count) == 0U) {
      break;
    }
    Saved[Count] = ReadAperture (RAM_HIGH_APERTURE);
    if ((ReadAperture (MC_ERROR_HIGH) & MC_MEMORY_ERROR) != 0U) {
      break;
    }
    WriteAperture (RAM_HIGH_APERTURE, 0xaaU ^ Count);
  }
  Valid = (Count == Arrays) && (ReadAperture (RAM_LOW_APERTURE) == 0x55U);
  WriteAperture (RAM_LOW_APERTURE, 0xaaU);
  for (Array = 0U; Array < Count; ++Array) {
    if ((MapArrayEnd (Array) == 0U)
        || (ReadAperture (RAM_HIGH_APERTURE) != (0xaaU ^ Array))) {
      Valid = 0U;
    }
  }
  while (Count != 0U) {
    --Count;
    if (MapArrayEnd (Count) == 0U) {
      Valid = 0U;
    } else {
      WriteAperture (RAM_HIGH_APERTURE, 0x55U ^ Count);
      if (ReadAperture (RAM_HIGH_APERTURE) != (0x55U ^ Count)) {
        Valid = 0U;
      }
      WriteAperture (RAM_HIGH_APERTURE, Saved[Count]);
    }
  }
  Valid = Valid && (ReadAperture (RAM_LOW_APERTURE) == 0xaaU)
                && ((ReadAperture (MC_ERROR_HIGH) & MC_MEMORY_ERROR) == 0U);
  WriteAperture (RAM_LOW_APERTURE, Low);
  return (MapWindow (2U, 0U, 0U, 0U, 0U, 0U) != 0U)
         && (MapWindow (3U, 0U, 0U, 0U, 0U, 0U) != 0U) && Valid;
}

static
unsigned
TestStorageCorrection (
  void
  )
{
  unsigned Control = ReadAperture (MC_DIAGNOSTIC_CONTROL);
  unsigned Diagnostic = ReadAperture (MC_DIAGNOSTIC_DATA);
  unsigned Valid = 0U;

  if ((ReadAperture (MC_ERROR_HIGH) & 7U) != 0U) {
    return 0U;
  }
  WriteAperture (MC_DIAGNOSTIC_CONTROL, MC_FULL_WORD);
  if (TransferEccWord (0U, 0U, 0U) != 0U) {
    unsigned Low = ReadScratchWord (ECC_LOW_WORD);
    unsigned High = ReadScratchWord (ECC_HIGH_WORD);
    unsigned Check = ReadAperture (MC_SYNDROME);

    /* Zero has zero check bits. On the 432/205, data bit 0 alone
       changes check bits 3, 4, and 6 (syndrome 58h). */
    WriteAperture (MC_DIAGNOSTIC_DATA, 0U);
    Valid = TransferEccWord (1U, 1U, 0U);
    WriteAperture (MC_DIAGNOSTIC_CONTROL, 0U);
    Valid = Valid && (TransferEccWord (0U, 0U, 0U) != 0U)
            && ((ReadScratchWord (ECC_LOW_WORD) | ReadScratchWord (ECC_HIGH_WORD)) == 0U)
            && ((ReadAperture (MC_ERROR_HIGH) & 7U) == MC_MEMORY_ERROR)
            && (ReadAperture (MC_ERROR_LOW) == 0xbfU)
            && (ReadAperture (MC_SYNDROME) == 0x58U)
            && (ReadAperture (MC_ARRAY_ADDRESS) == 0U);
    WriteAperture (MC_DIAGNOSTIC_CONTROL, MC_FULL_WORD);
    WriteAperture (MC_DIAGNOSTIC_DATA, Check);
    if (TransferEccWord (1U, Low, High) == 0U) {
      Valid = 0U;
    }
    WriteAperture (MC_ERROR_LOW, 0U);
  }
  WriteAperture (MC_DIAGNOSTIC_CONTROL, Control);
  WriteAperture (MC_DIAGNOSTIC_DATA, Diagnostic);
  return Valid;
}

static
unsigned
PrepareBoard (
  void
  )
{
  unsigned LinkStage = TestProcLink ();
  if (LinkStage != 0U) {
    return LinkStage;
  }
  if (InitializeInterfaceProcessor () == 0U) {
    return 'I';
  }
  if (TestMemoryController () == 0U) {
    return 'C';
  }
  if ((DiscoverStorage () == 0U) || (TestCentralRam () == 0U)) {
    return 'M';
  }
  if (TestStorageCorrection () == 0U) {
    return 'D';
  }
  if (MapWindow (4U, MAP_READ_WRITE, 0x7f00U, 0xff00U, 0xff00U, ReadScratchWord (STORAGE_TOP)) == 0U) {
    return 'W';
  }
  return 0U;
}

static
void
ReportFailure (
  unsigned Stage
  )
{
  WriteConsoleByte ('!');
  WriteConsoleByte (Stage);
}

static
unsigned
PrepareWarmBoard (
  void
  )
{
  unsigned Offset;
  unsigned Lo;
  unsigned Hi;

  if (InitializeInterfaceProcessor () == 0U) {
    return 'I';
  }
  if (TestMemoryController () == 0U) {
    return 'C';
  }

  /* RESET opens Window 4 at physical zero, where the resident OTD lives. */
  for (Offset = 0x0eU; Offset < 0x20U; Offset += 2U) {
    Lo = ReadAperture (0x7f00U + Offset);
    Hi = ReadAperture (0x7f01U + Offset);
    WriteScratchWord (RESTART_SAVED_CONTROL + Offset - 0x0eU, Lo | (Hi << 8));
  }
  if ((MapWindow (4U, MAP_READ_WRITE, 0x7f00U, 0xff00U, 0xff00U, ReadScratchWord (STORAGE_TOP)) == 0U)
      || (MapWindow (3U, MAP_READ_WRITE, RESTART_WINDOW, 0xff00U, 0U, 0U) == 0U)) {
    return 'W';
  }
  for (Offset = 0x0eU; Offset < 0x20U; Offset += 2U) {
    Lo = ReadScratchWord (RESTART_SAVED_CONTROL + Offset - 0x0eU);
    WriteAperture (RESTART_WINDOW + Offset, Lo & 0xffU);
    WriteAperture (RESTART_WINDOW + Offset + 1U, Lo >> 8);
  }
  return 0U;
}

static
unsigned
ResetMailbox (
  unsigned AddressLow,
  unsigned AddressHigh
  )
{
  if (MapWindow (3U, MAP_READ_WRITE, RESTART_WINDOW, 0xfff0U, AddressLow, AddressHigh) == 0U) {
    return 0U;
  }
  WriteAperture (RESTART_WINDOW, 0U);
  WriteAperture (RESTART_WINDOW + 1U, 0U);
  WriteAperture (RESTART_WINDOW + 4U, 0U);
  WriteAperture (RESTART_WINDOW + 5U, 0U);
  return 1U;
}

static
unsigned
EndWindowTransfer (
  void
  )
{
  WriteControlWord (0x12U, 0U);
  WriteControlWord (0x14U, 0x20U);
  return ExecuteControlCommand (MAP_WINDOW);
}

static
unsigned
WriteBlock (
  unsigned Source,
  unsigned Bytes,
  unsigned AddressLow,
  unsigned AddressHigh
  )
{
  WriteControlWord (0x1eU, Bytes - 1U);
  if (MapWindow (0U, MAP_BLOCK_WRITE, 0x7e00U, 0xff00U, AddressLow, AddressHigh) == 0U) {
    return 0U;
  }
  WriteWindowLiterals (Source, Bytes / 2U);
  return 1U;
}

static
unsigned
LoadBanks (
  unsigned Cursor,
  unsigned End
  )
{
  unsigned LastBank = ReadScratchWord (STORAGE_TOP) * 2U + 1U;
  while (Cursor <= End - 2U) {
    unsigned Count = ReadPayloadWord (Cursor);
    unsigned Bank;
    unsigned Offset;
    Cursor += 2U;
    if (Count == 0U) {
      return 1U;
    }
    if (Cursor > End - 4U) {
      return 0U;
    }
    Bank = ReadPayloadWord (Cursor);
    Offset = ReadPayloadWord (Cursor + 2U);
    Cursor += 4U;
    if ((Bank - 1U) >= LastBank) {
      return 0U;
    }
    if ((Offset >= BANK_WORDS) || (Count > BANK_WORDS - Offset)) {
      return 0U;
    }
    if ((Bank == LastBank) && (Offset + Count > BANK_WORDS - 256U)) {
      return 0U;
    }
    if (Count > (End - Cursor) / 2U) {
      return 0U;
    }
    if (WriteBlock (Cursor, Count * 2U,
                     ((Bank & 1U) << 15) + Offset * 2U, Bank >> 1) == 0U) {
      return 0U;
    }
    Cursor += 2U * Count;
  }
  return 0U;
}

static
unsigned
LoadPayload (
  unsigned Source,
  unsigned End
  )
{
  /* The little-endian GDP and IP PCO addresses precede the stream. */
  unsigned Cursor = Source + 8U;
  unsigned Remaining = WINDOW_WORDS;

  while (Cursor <= End - 2U) {
    unsigned Header = ReadPayloadWord (Cursor);
    unsigned Count = Header & (ZERO_RUN - 1U);
    Cursor += 2U;

    if (Header == 0U) {
      if (Remaining == WINDOW_WORDS) {
        return 0U;
      }
      if (Remaining != 0U) {
        /* Force termination commits the final partial FIFO. */
        if (EndWindowTransfer () == 0U) {
          return 0U;
        }
      }
      return LoadBanks (Cursor, End);
    }
    if ((Count == 0U) || (Count > Remaining)) {
      return 0U;
    }
    Remaining -= Count;
    if ((Header & ZERO_RUN) != 0U) {
      WriteWindowZeros (Count);
    } else {
      if (Count > (End - Cursor) / 2U) {
        return 0U;
      }
      WriteWindowLiterals (Cursor, Count);
      Cursor += Count * 2U;
    }
  }
  return 0U;
}

static
unsigned
AddressAfter (
  unsigned Low,
  unsigned High,
  unsigned LimitLow,
  unsigned LimitHigh
  )
{
  return (High > LimitHigh) || ((High == LimitHigh) && (Low > LimitLow));
}

static
unsigned
LoadSerialImage (
  unsigned EndLow,
  unsigned EndHigh
  )
{
  unsigned Low = 0U;
  unsigned High = 0U;

  if (EndWindowTransfer () == 0U) {
    return 0U;
  }
  while ((Low != EndLow) || (High != EndHigh)) {
    unsigned Bytes;
    unsigned NextLow;
    unsigned NextHigh;
    unsigned Length = ReceiveSerialPayload (PAYLOAD_START, SERIAL_DATA_BYTES + SERIAL_ADDRESS_BYTES);
    if (Length <= SERIAL_ADDRESS_BYTES) {
      return 0U;
    }
    if ((ReadPayloadWord (PAYLOAD_START) != Low)
        || (ReadPayloadWord (PAYLOAD_START + 2U) != High)) {
      return 0U;
    }
    Bytes = Length - SERIAL_ADDRESS_BYTES;
    NextLow = Low + Bytes;
    NextHigh = High + (NextLow < Low);
    if ((AddressAfter (NextLow, NextHigh, EndLow, EndHigh) != 0U)
        || (WriteBlock (PAYLOAD_START + SERIAL_ADDRESS_BYTES, Bytes, Low, High) == 0U)) {
      return 0U;
    }
    Low = NextLow;
    High = NextHigh;
  }
  return 1U;
}

static
unsigned
SendStart (
  unsigned TargetLow,
  unsigned TargetHigh
  )
{
  WriteControlWord (0x12U, 1U);
  WriteControlWord (0x14U, TargetLow);
  WriteControlWord (0x16U, TargetHigh);
  return ExecuteControlCommand (SEND_TO_PROCESSOR);
}

static
unsigned
EnterLogicalMode (
  unsigned PcoLow,
  unsigned PcoHigh
  )
{
  if ((SendStart (PcoLow, PcoHigh) == 0U) || ((ReadControlStatus (WINDOW4_IPC_STATE) & 1U) == 0U)) {
    return 0U;
  }

  if (WaitForInterfaceInterrupt () == 0U) {
    return 0U;
  }

  /* The selected IP process owns the console mailbox AD. */
  WriteControlWord (WINDOW4_PROCESS_SELECTOR, CONSOLE_PROCESS);
  return MapWindow (2U, MAP_READ_WRITE, 0x7d00U, 0xff00U, CONSOLE_MAILBOX_SELECTOR, 0U);
}

static
unsigned
MailboxOutsideImage (
  unsigned MailboxLow,
  unsigned MailboxHigh,
  unsigned EndLow,
  unsigned EndHigh
  )
{
  unsigned MailboxEnd = MailboxLow + 10U;
  return (MailboxHigh > ReadScratchWord (STORAGE_TOP))
         || AddressAfter (MailboxEnd, MailboxHigh + (MailboxEnd < MailboxLow), EndLow, EndHigh);
}

static
unsigned
StartLoadedImage (
  unsigned PcoLow,
  unsigned PcoHigh,
  unsigned IpPcoLow,
  unsigned IpPcoHigh
  )
{
  WriteScratchWord (RESTART_GDP_LOW, PcoLow);
  WriteScratchWord (RESTART_GDP_HIGH, PcoHigh);
  WriteScratchWord (RESTART_IP_LOW, IpPcoLow);
  WriteScratchWord (RESTART_IP_HIGH, IpPcoHigh);
  WriteScratchWord (RESTART_VALID, RESTART_MAGIC);

  if ((IpPcoLow != 0U) || (IpPcoHigh != 0U)) {
    if (EnterLogicalMode (IpPcoLow, IpPcoHigh) == 0U) {
      return 'P';
    }
    PcoLow = GDP_PROCESSOR_SELECTOR;
    PcoHigh = 0U;
  } else if (MapWindow (2U, MAP_READ_WRITE, 0x7d00U, 0xff00U, 0xfe00U, ReadScratchWord (STORAGE_TOP)) == 0U) {
    return 'W';
  }

  WriteAperture (MAILBOX_TX_PENDING, 0U);
  WriteAperture (MAILBOX_RX_READY, 0U);
  if ((SendStart (PcoLow, PcoHigh) == 0U) || ((ReadControlStatus (WINDOW4_RESULT) & 1U) == 0U)) {
    return 'S';
  }
  return 0U;
}

static
unsigned
RestartResidentImage (
  void
  )
{
  unsigned Stage;
  unsigned PcoLow;
  unsigned PcoHigh;
  unsigned IpPcoLow;
  unsigned IpPcoHigh;

  WriteScratchWord (RESTART_REQUEST, 0U);
  if (ReadScratchWord (RESTART_VALID) != RESTART_MAGIC) {
    return 'N';
  }
  Stage = PrepareWarmBoard ();
  if (Stage != 0U) {
    return Stage;
  }

  PcoLow = ReadScratchWord (RESTART_GDP_LOW);
  PcoHigh = ReadScratchWord (RESTART_GDP_HIGH);
  IpPcoLow = ReadScratchWord (RESTART_IP_LOW);
  IpPcoHigh = ReadScratchWord (RESTART_IP_HIGH);
  if (ResetMailbox (PcoLow, PcoHigh) == 0U) {
    return 'W';
  }
  if ((IpPcoLow | IpPcoHigh) != 0U) {
    if (ResetMailbox (IpPcoLow, IpPcoHigh) == 0U) {
      return 'W';
    }
  }
  if (MapWindow (3U, 0U, 0U, 0U, 0U, 0U) == 0U) {
    return 'W';
  }
  return StartLoadedImage (PcoLow, PcoHigh, IpPcoLow, IpPcoHigh);
}

static
unsigned
LoadSerialBoot (
  void
  )
{
  unsigned EndLow;
  unsigned EndHigh;
  unsigned PcoLow;
  unsigned PcoHigh;
  unsigned IpPcoLow;
  unsigned IpPcoHigh;

  WriteConsoleByte ('?');
  if (ReceiveSerialPayload (PAYLOAD_START, SERIAL_HEADER_BYTES) != SERIAL_HEADER_BYTES) {
    return 'L';
  }
  EndLow = ReadPayloadWord (PAYLOAD_START);
  EndHigh = ReadPayloadWord (PAYLOAD_START + 2U);
  PcoLow = ReadPayloadWord (PAYLOAD_START + 4U);
  PcoHigh = ReadPayloadWord (PAYLOAD_START + 6U);
  IpPcoLow = ReadPayloadWord (PAYLOAD_START + 8U);
  IpPcoHigh = ReadPayloadWord (PAYLOAD_START + 10U);
  if ((EndLow & 1U) != 0U
      || (AddressAfter (EndLow, EndHigh, CENTRAL_LIMIT_LOW, ReadScratchWord (STORAGE_TOP)) != 0U)
      || (MailboxOutsideImage (PcoLow, PcoHigh, EndLow, EndHigh) != 0U)) {
    return 'L';
  }
  if ((IpPcoLow != 0U) || (IpPcoHigh != 0U)) {
    if (MailboxOutsideImage (IpPcoLow, IpPcoHigh, EndLow, EndHigh) != 0U) {
      return 'L';
    }
  }
  if (LoadSerialImage (EndLow, EndHigh) == 0U) {
    return 'L';
  }
  return StartLoadedImage (PcoLow, PcoHigh, IpPcoLow, IpPcoHigh);
}

static
void
WaitForRetry (
  void
  )
{
  unsigned Position = 0U;
  for (;;) {
    unsigned Byte = WaitForSerialByte ();
    if (Byte == 'A') {
      Position = 1U;
    } else if (((Position == 1U) && (Byte == 'P')) || ((Position == 2U) && (Byte == 'X'))) {
      ++Position;
    } else if ((Position == 3U) && (Byte == '!')) {
      return;
    } else {
      Position = 0U;
    }
  }
}

static
void
RecoverSerialBoot (
  unsigned Stage
  )
{
  ArmSerialWake ();
  while (Stage != 0U) {
    ConfigureInterfaceInterrupts (0xffU);
    ReportFailure (Stage);
    WaitForRetry ();
    Stage = PrepareBoard ();
    if (Stage == 0U) {
      Stage = LoadSerialBoot ();
    }
  }
}

void Boot (void);
void
Boot (
  void
  )
{
  unsigned Stage;
  unsigned Source = PAYLOAD_START;
  unsigned End = PAYLOAD_END;
  unsigned PcoLow;
  unsigned PcoHigh;
  unsigned IpPcoLow;
  unsigned IpPcoHigh;

  IoWrite8 (TIMER_CONTROL, 0xb6U);
  IoWrite8 (TIMER_COUNTER, 8U);
  IoWrite8 (TIMER_COUNTER, 0U);
  IoWrite8 (USART_CONTROL, 0x4eU);
  IoDelay ();
  IoWrite8 (USART_CONTROL, 0x37U);
  WriteConsoleByte ('>');

  if (TestScratchRam () == 0U) {
    ReportFailure ('R');
    return;
  }

  if (ReadScratchWord (RESTART_REQUEST) == RESTART_MAGIC) {
    Stage = RestartResidentImage ();
    if (Stage != 0U) {
      RecoverSerialBoot (Stage);
    }
    ServiceConsole ();
    return;
  }

  Stage = PrepareBoard ();
  if (Stage != 0U) {
    RecoverSerialBoot (Stage);
    ServiceConsole ();
    return;
  }

  if ((ReadPayloadWord (Source + 40U) == 0x465fU) && (ReadPayloadWord (Source + 42U) == 0x4856U)) {
    unsigned File = FindBootFile (Source, End);
    Source = 0U;
    if (File != 0U) {
      End = File + ReadPayloadWord (File + 20U);
      Source = File + 24U;
      if ((ReadPayloadWord (File + 18U) & 0xffU) == 2U) {
        unsigned Section = FindRawSection (Source, End);
        Source = 0U;
        if (Section != 0U) {
          End = Section + ReadPayloadWord (Section);
          Source = Section + 4U;
        }
      }
    }
  }
  PcoLow = ReadPayloadWord (Source);
  PcoHigh = ReadPayloadWord (Source + 2U);
  IpPcoLow = ReadPayloadWord (Source + 4U);
  IpPcoHigh = ReadPayloadWord (Source + 6U);
  if ((Source != 0U) && ((PcoLow | PcoHigh | IpPcoLow | IpPcoHigh | ReadPayloadWord (Source + 8U)) == 0U)) {
    Stage = ((IoRead8 (USART_CONTROL) & 2U) != 0U) ? LoadSerialBoot () : 'N';
  } else if ((Source != 0U) && (LoadPayload (Source, End) != 0U)) {
    Stage = StartLoadedImage (PcoLow, PcoHigh, IpPcoLow, IpPcoHigh);
  } else if ((IoRead8 (USART_CONTROL) & 2U) != 0U) {
    ReportFailure ('L');
    Stage = PrepareBoard ();
    if (Stage == 0U) {
      Stage = LoadSerialBoot ();
    }
  } else {
    Stage = 'L';
  }

  if (Stage != 0U) {
    RecoverSerialBoot (Stage);
  }
  ServiceConsole ();
}
