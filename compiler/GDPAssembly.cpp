// SPDX-License-Identifier: Apache-2.0

#include "GDPEmitter.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/Support/Format.h"
#include "llvm/Support/raw_ostream.h"
#include <algorithm>
#include <cassert>

using namespace llvm;

namespace adapx {
namespace {
struct Opcode {
  unsigned ClassBits;
  unsigned Class;
  unsigned Code;
  unsigned Length;
  unsigned Operands;
  const char *Mnemonic;
};

constexpr Opcode Opcodes[] = {
#include "GDPMnemonics.inc"
};

unsigned bits(ArrayRef<uint8_t> Code, unsigned At, unsigned Count) {
  unsigned Value = 0;
  for (unsigned I = 0; I < Count; ++I) {
    unsigned Bit = At + I;
    Value |= ((static_cast<unsigned>(Code[Bit / 8]) >> (Bit % 8)) & 1U) << I;
  }
  return Value;
}

const Opcode &opcode(ArrayRef<uint8_t> Code, unsigned Start, unsigned End,
                     unsigned OpcodeBits) {
  const unsigned Tail = bits(Code, End - OpcodeBits, OpcodeBits);
  for (const auto &Op : Opcodes) {
    if (Op.Length == OpcodeBits && Op.Code == Tail &&
        bits(Code, Start, Op.ClassBits) == Op.Class)
      return Op;
  }
  llvm_unreachable("emission has no matching GDP opcode");
}

void address(raw_ostream &OS, unsigned Segment, unsigned IP) {
  OS << 's' << Segment << ':' << format("%05u", IP);
}
} // namespace

void GDPEmitter::noteInstruction(unsigned OpcodeBits, Twine Operands,
                                 bool HasBranch) {
  Instructions.push_back(Position);
  if (Assembly)
    AssemblyInstructions.push_back({OpcodeBits, HasBranch, Operands.str()});
}

std::string GDPEmitter::memoryOperand(unsigned Slot, unsigned Offset,
                                      bool Indirect, unsigned Field) {
  if (!Indirect)
    return (Twine("[ENV0:") + Twine(Slot) + " + " + Twine(Offset) + "]").str();
  return (Twine("[ENV0:") + Twine(Slot) + " + u16[ENV0:16 + " + Twine(Offset) +
          "] + " + Twine(Field) + "]")
      .str();
}

void GDPEmitter::listPreamble() const {
  *Assembly << "# iAPX 432 GDP assembly listing (AdaPX notation)\n"
               "# sN:IP gives segment and bit offset. stk is an operand-stack "
               "reference.\n";
}

void GDPEmitter::listInstruction(unsigned Index,
                                 const std::vector<uint8_t> &Code,
                                 unsigned Start, unsigned End,
                                 const AssemblyInstruction &Details) const {
  const auto &Decoded = opcode(Code, Start, End, Details.OpcodeBits);
  auto &OS = *Assembly;
  address(OS, Index, Start);
  OS << "  " << Decoded.Mnemonic;
  if (!Details.Operands.empty())
    OS << ' ' << Details.Operands;
  else
    for (unsigned I = 0; I < Decoded.Operands; ++I)
      OS << (I ? ", stk" : " stk");
  if (Details.HasBranch) {
    OS << (Details.Operands.empty() ? " " : ", ");
    address(OS, Index, bits(Code, End - Details.OpcodeBits - 16, 16));
  }
}

void GDPEmitter::listSegment(unsigned Index, const std::vector<uint8_t> &Code,
                             unsigned Begin, unsigned End) const {
  auto &OS = *Assembly;
  OS << "\n.segment " << Index << "\n.context "
     << "dp=" << bits(Code, 0, 16) + 1 << " ap=" << bits(Code, 16, 16) + 1
     << " sp=" << bits(Code, 32, 16) << " constants=" << bits(Code, 48, 16)
     << '\n';
  auto Start =
      std::lower_bound(Instructions.begin(), Instructions.end(), Begin);
  for (auto At = Start; At != Instructions.end() && *At < End; ++At) {
    unsigned Next = std::next(At) == Instructions.end() ? End : *std::next(At);
    assert(Next <= End);
    const auto Offset = static_cast<size_t>(At - Instructions.begin());
    listInstruction(Index, Code, HeaderBits + *At - Begin,
                    HeaderBits + Next - Begin, AssemblyInstructions[Offset]);
    OS << '\n';
  }
}

void GDPEmitter::listLink(unsigned Index, const std::vector<uint8_t> &Code,
                          unsigned Start, unsigned End, unsigned Slot,
                          unsigned TableOffset, unsigned TargetSegment,
                          unsigned TargetIP) const {
  listInstruction(Index, Code, Start, End,
                  {3, false, memoryOperand(Slot, TableOffset, false, 0)});
  *Assembly << "  # -> ";
  address(*Assembly, TargetSegment, TargetIP);
  *Assembly << '\n';
}

void GDPEmitter::listData(const std::vector<uint8_t> &Image, unsigned Size,
                          StringRef Name) const {
  auto &OS = *Assembly;
  OS << '\n' << Name << ' ' << Size << '\n';
  for (size_t I = 0; I < Image.size(); I += 16) {
    OS << "  .init " << I;
    for (uint8_t Byte : ArrayRef<uint8_t>(Image).slice(
             I, std::min<size_t>(16, Image.size() - I)))
      OS << format(" %02x", static_cast<unsigned>(Byte));
    OS << '\n';
  }
}
} // namespace adapx
