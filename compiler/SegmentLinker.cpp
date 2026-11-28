// SPDX-License-Identifier: Apache-2.0

#include "BankLegalization.h"
#include "GDPEmitter.h"
#include "llvm/ADT/MapVector.h"
#include <algorithm>

using namespace llvm;

namespace adapx {
namespace {
constexpr unsigned ObjectBits = 65535;
constexpr unsigned JumpBits = 39;
constexpr unsigned DomainStart = 12;
constexpr unsigned LinkSlot = 18;

void setBits(std::vector<uint8_t> &Out, unsigned At, uint32_t Value,
             unsigned Count) {
  for (unsigned I = 0; I < Count; ++I)
    if ((Value >> I) & 1U)
      Out[(At + I) / 8] |= static_cast<uint8_t>(1U << ((At + I) % 8));
}

void append16(std::vector<uint8_t> &Out, unsigned Value) {
  Out.push_back(static_cast<uint8_t>(Value));
  Out.push_back(static_cast<uint8_t>(Value >> 8));
}

struct Segment {
  unsigned Begin;
  unsigned End;
  unsigned Cursor;
  std::vector<uint8_t> Bytes;
  MapVector<unsigned, unsigned> Trampolines;

  unsigned jump(unsigned TableOffset) {
    const unsigned Start = Cursor;
    Bytes.resize((Cursor + JumpBits + 7) / 8);
    auto Put = [&](unsigned Value, unsigned Count) {
      setBits(Bytes, Cursor, Value, Count);
      Cursor += Count;
    };
    Put(0b110110, 6); // BR_ISEG with a scalar reference.
    Put(0, 1);
    Put(0, 2);
    Put(2, 2);
    Put(1, 1);
    Put(LinkSlot * 4, 8);
    Put(TableOffset, 16);
    Put(0b001, 3);
    return Start;
  }
};
} // namespace

Expected<std::vector<uint8_t>> GDPEmitter::finishSegmented() const {
  std::vector<unsigned> Ends;
  unsigned Start = HeaderBits;
  size_t FirstFixup = 0;
  size_t NextFixup = 0;
  for (size_t I = 0; I < Instructions.size(); ++I) {
    const unsigned Next =
        I + 1 == Instructions.size() ? Position : Instructions[I + 1];
    const size_t Before = NextFixup;
    while (NextFixup < Fixups.size() && Fixups[NextFixup].Position < Next)
      ++NextFixup;
    // Reserve room for fallthrough and one far jump per branch.
    if (HeaderBits + Next - Start + (NextFixup - FirstFixup + 1) * JumpBits >
        ObjectBits) {
      Ends.push_back(Instructions[I]);
      Start = Instructions[I];
      FirstFixup = Before;
    }
  }
  Ends.push_back(Position);
  if (Ends.size() > 4096 - DomainStart)
    return createStringError(
        "program needs more instruction objects than fit in its domain");

  std::vector<Segment> Segments;
  Start = HeaderBits;
  for (unsigned End : Ends) {
    const unsigned Size = HeaderBits + End - Start;
    Segment S{Start, End, Size, std::vector<uint8_t>((Size + 7) / 8), {}};
    std::copy_n(Bytes.begin(), HeaderBits / 8, S.Bytes.begin());
    unsigned Access = static_cast<unsigned>(S.Bytes[2]) |
                      (static_cast<unsigned>(S.Bytes[3]) << 8);
    if (BankSize)
      Access = std::max(
          Access, (BankSlot + (BankSize + BankBytes - 1) / BankBytes) * 4 - 1);
    if (Ends.size() > 1)
      Access = std::max(Access, (LinkSlot + 1) * 4 - 1);
    S.Bytes[2] = static_cast<uint8_t>(Access);
    S.Bytes[3] = static_cast<uint8_t>(Access >> 8);
    for (unsigned Bit = Start; Bit < End; ++Bit)
      setBits(S.Bytes, HeaderBits + Bit - Start,
              (static_cast<unsigned>(Bytes[Bit / 8]) >> (Bit % 8)) & 1U, 1);
    Segments.push_back(std::move(S));
    Start = End;
  }

  MapVector<unsigned, unsigned> Targets;
  auto TableOffset = [&](unsigned Target) {
    return Targets.insert({Target, static_cast<unsigned>(Targets.size()) * 4})
        .first->second;
  };
  auto SegmentOf = [&](unsigned Bit) {
    return static_cast<unsigned>(
        std::upper_bound(Ends.begin(), Ends.end(), Bit) - Ends.begin());
  };
  for (Segment &S : Segments)
    if (S.End < Position)
      S.jump(TableOffset(S.End));

  for (const Fixup &F : Fixups) {
    Segment &S = Segments[SegmentOf(F.Position)];
    const unsigned Target = Labels.lookup(F.Label);
    unsigned Local;
    if (Target >= S.Begin && Target < S.End) {
      Local = HeaderBits + Target - S.Begin;
    } else {
      auto [It, Inserted] = S.Trampolines.insert({Target, 0});
      if (Inserted)
        It->second = S.jump(TableOffset(Target));
      Local = It->second;
    }
    setBits(S.Bytes, HeaderBits + F.Position - S.Begin, Local, 16);
  }

  if (Targets.size() > 16383)
    return createStringError("intersegment branch table exceeds 65535 bytes");
  std::vector<uint8_t> Out{0, 0, 'A', 'P', 'X', '4', '3', '2'};
  if (BankSize) {
    append16(Out, 0);
    append16(Out, TaskCount         ? 5
                  : HeapLimitOffset ? (SharedBanks ? 4 : 2)
                                    : (SharedBanks ? 3 : 1));
    append16(Out, (static_cast<unsigned>(Bytes[2]) |
                   (static_cast<unsigned>(Bytes[3]) << 8)) +
                      1);
    append16(Out, BankSize);
    append16(Out, BankSize >> 16);
    append16(Out, static_cast<unsigned>(InitialData.size()));
    append16(Out, static_cast<unsigned>(InitialData.size() >> 16));
    if (HeapLimitOffset || TaskCount) {
      append16(Out, HeapStart);
      append16(Out, HeapStart >> 16);
      append16(Out, HeapLimitOffset);
      if (SharedBanks || TaskCount) {
        append16(Out, SharedBanks);
        append16(Out, SharedBanks >> 16);
      }
      if (TaskCount)
        append16(Out, TaskCount);
    }
  }
  const bool HasData =
      BankSize || DataSize != DefaultDataBytes || !InitialData.empty();
  const unsigned Features =
      (NativeIPC ? 0x8000U : 0U) | (HasData ? 0x4000U : 0U) |
      (NativeStorage ? 0x2000U : 0U) | (NativeAtomics ? 0x1000U : 0U);
  append16(Out, Features | static_cast<unsigned>(Segments.size()));
  append16(Out, static_cast<unsigned>(Targets.size()) * 4);
  if (HasData)
    append16(Out, DataSize - 1);
  for (const Segment &S : Segments)
    append16(Out, static_cast<unsigned>(S.Bytes.size()));
  for (const Segment &S : Segments)
    Out.insert(Out.end(), S.Bytes.begin(), S.Bytes.end());
  for (auto [Target, Offset] : Targets) {
    (void)Offset;
    const unsigned Index = SegmentOf(Target);
    append16(Out, 4 * (DomainStart + Index));
    append16(Out, HeaderBits + Target - Segments[Index].Begin);
  }
  Out.insert(Out.end(), InitialData.begin(), InitialData.end());
  Out.insert(Out.end(), BankInitial.begin(), BankInitial.end());
  if (Assembly) {
    listPreamble();
    for (unsigned Index = 0; Index < Segments.size(); ++Index) {
      const Segment &S = Segments[Index];
      listSegment(Index, S.Bytes, S.Begin, S.End);
      auto ListJump = [&](unsigned Target, unsigned At) {
        const unsigned Destination = SegmentOf(Target);
        listLink(Index, S.Bytes, At, At + JumpBits, LinkSlot,
                 Targets.lookup(Target), Destination,
                 HeaderBits + Target - Segments[Destination].Begin);
      };
      if (S.End < Position)
        ListJump(S.End, HeaderBits + S.End - S.Begin);
      for (auto [Target, At] : S.Trampolines)
        ListJump(Target, At);
    }
    listData(InitialData, DataSize, ".data");
    if (BankSize)
      listData(BankInitial, BankSize, ".bank_data");
  }
  return Out;
}
} // namespace adapx
