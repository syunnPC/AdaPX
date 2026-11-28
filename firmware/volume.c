/* SPDX-License-Identifier: Apache-2.0 */

extern unsigned ReadPayloadWord (unsigned Offset);
extern unsigned RomByteSum (unsigned Offset, unsigned Length);

#define FILE_RAW 1U
#define FILE_FREEFORM 2U
#define SECTION_RAW 0x19U

static unsigned FileSystem[8] = {
  0xe578U, 0x8c8cU, 0x8a3dU, 0x4f1cU, 0x3599U, 0x6189U, 0xc385U, 0xd32dU
};
static unsigned BootFile[8] = {
  0x1d1cU, 0x6499U, 0xaf15U, 0x4cefU, 0x8284U, 0xab96U, 0x1691U, 0x0b2cU
};

static
unsigned
MatchGuid (
  unsigned Offset,
  unsigned *Guid
  )
{
  unsigned Index;
  for (Index = 0U; Index < 8U; ++Index) {
    if (ReadPayloadWord (Offset + Index * 2U) != Guid[Index]) {
      return 0U;
    }
  }
  return 1U;
}

static
unsigned
ValidBlockMap (
  unsigned Base,
  unsigned Header,
  unsigned Remaining
  )
{
  unsigned Cursor;
  for (Cursor = 56U; Cursor <= Header - 8U; Cursor += 8U) {
    unsigned Count = ReadPayloadWord (Base + Cursor);
    unsigned Size = ReadPayloadWord (Base + Cursor + 4U);
    if ((ReadPayloadWord (Base + Cursor + 2U) | ReadPayloadWord (Base + Cursor + 6U)) != 0U) {
      return 0U;
    }
    if ((Count | Size) == 0U) {
      return Remaining == 0U;
    }
    if ((Count == 0U) || (Size == 0U)) {
      return 0U;
    }
    while (Count-- != 0U) {
      if (Size > Remaining) {
        return 0U;
      }
      Remaining -= Size;
    }
  }
  return 0U;
}

unsigned FindRawSection (unsigned Cursor, unsigned End);

unsigned
FindRawSection (
  unsigned Cursor,
  unsigned End
  )
{
  while ((Cursor <= End) && (End - Cursor >= 4U)) {
    unsigned Size = ReadPayloadWord (Cursor);
    unsigned Type = ReadPayloadWord (Cursor + 2U);
    if (((Type & 0xffU) != 0U) || (Size < 4U) || (Size > End - Cursor)) {
      break;
    }
    if ((Type >> 8) == SECTION_RAW) {
      if ((Size < 16U) || ((Size & 1U) != 0U)) {
        break;
      }
      return Cursor;
    }
    Cursor += (Size + 3U) & 0xfffcU;
  }
  return 0U;
}

unsigned FindBootFile (unsigned Base, unsigned Limit);

unsigned
FindBootFile (
  unsigned Base,
  unsigned Limit
  )
{
  unsigned Length = ReadPayloadWord (Base + 32U);
  unsigned Header = ReadPayloadWord (Base + 48U);
  unsigned Polarity;
  unsigned Cursor;
  unsigned End;
  unsigned Sum = 0U;

  if ((Length > Limit - Base) || (Header < 72U) || (Header > Length) || ((Header & 1U) != 0U)
      || ((ReadPayloadWord (Base + 34U) | ReadPayloadWord (Base + 36U) | ReadPayloadWord (Base + 38U)) != 0U)
      || (ReadPayloadWord (Base + 54U) != 0x0200U) || !MatchGuid (Base + 16U, FileSystem)) {
    return 0U;
  }
  for (Cursor = 0U; Cursor < Header; Cursor += 2U) {
    Sum += ReadPayloadWord (Base + Cursor);
  }
  if (((Sum & 0xffffU) != 0U) || !ValidBlockMap (Base, Header, Length)) {
    return 0U;
  }
  Polarity = (ReadPayloadWord (Base + 44U) & 0x0800U) ? 0xffU : 0U;
  End = Base + Length;
  Cursor = Base + ((Header + 7U) & 0xfff8U);
  while ((Cursor <= End) && (End - Cursor >= 24U)) {
    unsigned Size = ReadPayloadWord (Cursor + 20U);
    unsigned High = ReadPayloadWord (Cursor + 22U);
    unsigned Flags = ReadPayloadWord (Cursor + 18U);
    unsigned Type = Flags & 0xffU;
    unsigned State = (High >> 8) ^ Polarity;
    unsigned Check = ReadPayloadWord (Cursor + 16U) >> 8;
    if (((High & 0xffU) != 0U) || (Size < 24U) || (Size > End - Cursor)
        || ((Flags & 0x0100U) != 0U)) {
      return 0U;
    }
    if (((RomByteSum (Cursor, 24U) - Check - (High >> 8)) & 0xffU) != 0U) {
      return 0U;
    }
    if (((State & 0xfcU) == 4U) && ((Type == FILE_RAW) || (Type == FILE_FREEFORM)) && MatchGuid (Cursor, BootFile)) {
      if ((Flags & 0x4000U) != 0U) {
        if (((RomByteSum (Cursor + 24U, Size - 24U) + Check) & 0xffU) != 0U) {
          return 0U;
        }
      } else if (Check != 0xaaU) {
        return 0U;
      }
      if ((Type == FILE_RAW) && ((Size < 36U) || ((Size & 1U) != 0U))) {
        return 0U;
      }
      return Cursor;
    }
    Cursor += (Size + 7U) & 0xfff8U;
  }
  return 0U;
}
