// SPDX-License-Identifier: Apache-2.0

#include "GDPEmitter.h"
#include "llvm/ADT/bit.h"
#include <algorithm>

using namespace llvm;

namespace adapx {
namespace {

constexpr unsigned MaxObjectBits = 8192 * 8 - 1;
constexpr unsigned DataObjectSlot = 16;
constexpr unsigned DeviceObjectSlot = 17;
constexpr unsigned DeviceBytes = 4;
constexpr unsigned ContextAccessBytes = (DataObjectSlot + 1) * 4;
constexpr unsigned InitialStackPointer = 16;
constexpr unsigned ContextLengthField =
    InitialStackPointer + 2 * GDPEmitter::StackWords - 1;

struct Encoding {
  unsigned Class;
  unsigned ClassBits;
  unsigned Format;
  unsigned FormatBits;
  unsigned Opcode;
  unsigned OpcodeBits;
};

Encoding ordinal(GDPEmitter::Width W, unsigned ByteOpcode, unsigned ShortOpcode,
                 unsigned WordOpcode, unsigned WordOpcodeBits = 4) {
  switch (W) {
  case GDPEmitter::Width::Byte:
    return {0b011101, 6, 11, 4, ByteOpcode, 3};
  case GDPEmitter::Width::Short:
    return {0b0010, 4, 11, 4, ShortOpcode, 4};
  case GDPEmitter::Width::Word:
    return {0b1010, 4, 11, 4, WordOpcode, WordOpcodeBits};
  case GDPEmitter::Width::Long:
  case GDPEmitter::Width::Extended:
  case GDPEmitter::Width::Quad:
    break;
  }
  llvm_unreachable("invalid GDP operand width");
}

Encoding comparison(GDPEmitter::Width W, unsigned ByteOpcode,
                    unsigned ShortOpcode, unsigned WordOpcode) {
  switch (W) {
  case GDPEmitter::Width::Byte:
    return {0b011101, 6, 11, 4, ByteOpcode, 4};
  case GDPEmitter::Width::Short:
    return {0b111101, 6, 11, 4, ShortOpcode, 3};
  case GDPEmitter::Width::Word:
    return {0b001011, 6, 11, 4, WordOpcode, 3};
  case GDPEmitter::Width::Long:
  case GDPEmitter::Width::Extended:
  case GDPEmitter::Width::Quad:
    break;
  }
  llvm_unreachable("invalid GDP operand width");
}

} // namespace

GDPEmitter::GDPEmitter(raw_ostream *Listing)
    : Assembly(Listing), Bytes{static_cast<uint8_t>(ContextLengthField),
                               static_cast<uint8_t>(ContextLengthField >> 8),
                               ContextAccessBytes - 1,
                               0,
                               InitialStackPointer,
                               0,
                               0,
                               0} {}

void GDPEmitter::setInitialData(unsigned Size, std::vector<uint8_t> Initial) {
  DataSize = Size;
  while (!Initial.empty() && Initial.back() == 0)
    Initial.pop_back();
  InitialData = std::move(Initial);
}

void GDPEmitter::setFarHeap(unsigned Start, unsigned LimitOffset) {
  HeapStart = Start;
  HeapLimitOffset = LimitOffset;
}

void GDPEmitter::setBankData(unsigned Size, std::vector<uint8_t> Initial,
                             unsigned Shared) {
  BankSize = Size;
  SharedBanks = Shared;
  while (!Initial.empty() && Initial.back() == 0)
    Initial.pop_back();
  BankInitial = std::move(Initial);
}

void GDPEmitter::fail(Twine Message) {
  if (Failure.empty())
    Failure = Message.str();
}

void GDPEmitter::write(unsigned At, uint32_t Value, unsigned Bits) {
  for (unsigned I = 0; I < Bits; ++I) {
    const unsigned Index = At + I;
    if ((Value >> I) & 1U)
      Bytes[Index / 8] |= static_cast<uint8_t>(1U << (Index % 8));
  }
}

void GDPEmitter::put(uint32_t Value, unsigned Bits) {
  if (!Failure.empty())
    return;
  if (Bits > (1U << 27) - Position) {
    fail("program exceeds the GDP physical address space");
    return;
  }
  Bytes.resize((Position + Bits + 7) / 8);
  write(Position, Value, Bits);
  Position += Bits;
}

void GDPEmitter::reference(Width W, unsigned Offset, unsigned Slot) {
  const unsigned Size = static_cast<unsigned>(W) / 8;
  const unsigned Length = Slot == DeviceObjectSlot ? DeviceBytes : DataBytes;
  if (Offset > Length - Size) {
    fail(Twine("GDP data displacement out of range: ") + Twine(Offset));
    return;
  }

  // Scalar reference with a long direct selector and a 7- or 16-bit
  // displacement.
  const bool FullDisplacement = Offset >= 128;
  put(0, 2);
  put(2, 2);
  put(FullDisplacement, 1);
  put(Slot * 4, 8); // Zero low bits select ENV0.
  put(Offset, FullDisplacement ? 16 : 7);
}

void GDPEmitter::indirectReference(unsigned PointerOffset, unsigned Field,
                                   unsigned Slot) {
  const bool FullField = Field >= 128;
  const bool FullPointer = PointerOffset >= 128;
  put(1, 2); // Record item
  put(2, 2); // Long direct selector
  put(FullField, 1);
  put(Slot * 4, 8);
  put(Field, FullField ? 16 : 7);
  if (Slot == DataObjectSlot) {
    put(2, 2); // Base from the same object
    put(FullPointer, 1);
  } else {
    put(0, 2); // Base from another object
    put(1, 1);
    put(FullPointer, 1);
    put(DataObjectSlot * 4, 8);
  }
  put(PointerOffset, FullPointer ? 16 : 7);
}

void GDPEmitter::move(Width W, bool ToStack, unsigned Offset, unsigned Slot,
                      bool Indirect, unsigned Field) {
  if (W == Width::Quad) {
    unsigned Low = ToStack ? 0U : 8U;
    unsigned High = 8U - Low;
    if (Indirect) {
      move(Width::Long, ToStack, Offset, Slot, true, Field + Low);
      move(Width::Long, ToStack, Offset, Slot, true, Field + High);
    } else {
      move(Width::Long, ToStack, Offset + Low, Slot);
      move(Width::Long, ToStack, Offset + High, Slot);
    }
    return;
  }
  const unsigned OpcodeBits = W == Width::Short ? 4 : W == Width::Word ? 3 : 2;
  if (Assembly) {
    std::string Address = memoryOperand(Slot, Offset, Indirect, Field);
    noteInstruction(OpcodeBits, ToStack ? Twine(Address) + ", stk"
                                        : Twine("stk, ") + Address);
  } else
    noteInstruction(OpcodeBits);
  switch (W) {
  case Width::Byte:
    put(0b011110, 6);
    break;
  case Width::Short:
    put(0b0100, 4);
    break;
  case Width::Word:
    put(0b1100, 4);
    break;
  case Width::Long:
    put(0b000101, 6);
    break;
  case Width::Extended:
    put(0b101101, 6);
    break;
  case Width::Quad:
    llvm_unreachable("quad move splits into real moves");
  }
  if (ToStack)
    put(1, 2);
  else
    put(3, 3);
  if (Indirect)
    indirectReference(Offset, Field, Slot);
  else
    reference(W, Offset, Slot);
  put(0, OpcodeBits);
}

void GDPEmitter::load(Width W, unsigned Offset) {
  move(W, true, Offset, DataObjectSlot);
}

void GDPEmitter::store(Width W, unsigned Offset) {
  move(W, false, Offset, DataObjectSlot);
}

void GDPEmitter::loadIndirect(Width W, unsigned PointerOffset, unsigned Field) {
  move(W, true, PointerOffset, DataObjectSlot, true, Field);
}

void GDPEmitter::storeIndirect(Width W, unsigned PointerOffset,
                               unsigned Field) {
  move(W, false, PointerOffset, DataObjectSlot, true, Field);
}

void GDPEmitter::atomicAdd(Width W, unsigned Offset, bool Indirect) {
  noteInstruction(4, Assembly
                         ? Twine("stk, ") + memoryOperand(DataObjectSlot,
                                                          Offset, Indirect, 0)
                         : Twine());
  put(W == Width::Short ? 0b0100 : 0b1100, 4);
  put(3, 3);
  if (Indirect)
    indirectReference(Offset, 0, DataObjectSlot);
  else
    reference(W, Offset, DataObjectSlot);
  put(W == Width::Short ? 0b0011 : 0b0111, 4);
}

void GDPEmitter::atomicInsert(Width W, unsigned Offset, bool Indirect) {
  noteInstruction(W == Width::Short ? 5 : 3,
                  Assembly
                      ? Twine("stk, stk, ") +
                            memoryOperand(DataObjectSlot, Offset, Indirect, 0)
                      : Twine());
  put(W == Width::Short ? 0b0010 : 0b100011, W == Width::Short ? 4 : 6);
  put(7, 4);
  if (Indirect)
    indirectReference(Offset, 0, DataObjectSlot);
  else
    reference(W, Offset, DataObjectSlot);
  put(W == Width::Short ? 0b10111 : 0b011, W == Width::Short ? 5 : 3);
}

void GDPEmitter::loadContextWord(unsigned Slot) {
  requireContextSlots(Slot + 1);
  move(Width::Word, true, 0, Slot);
}

void GDPEmitter::storeContextWord(unsigned Slot) {
  requireContextSlots(Slot + 1);
  move(Width::Word, false, 0, Slot);
}

void GDPEmitter::moveStackAddress(bool ToStack, Width W) {
  const unsigned OpcodeBits = W == Width::Byte ? 2 : W == Width::Short ? 4 : 3;
  const StringRef Address = "[selector(stk) + base(stk)]";
  noteInstruction(OpcodeBits, ToStack ? Twine(Address) + ", stk"
                                      : Twine("stk, ") + Address);
  if (W == Width::Byte)
    put(0b011110, 6);
  else
    put(W == Width::Short ? 0b0100 : 0b1100, 4);
  put(ToStack ? 1 : 3, ToStack ? 2 : 3);
  put(1, 2); // Record item
  put(1, 2); // Selector from operand stack
  put(0, 1);
  put(0, 7); // Field offset
  put(1, 1); // Base from operand stack
  put(0, OpcodeBits);
}

void GDPEmitter::requireNativeIPC(unsigned Slots) {
  NativeIPC = true;
  requireContextSlots(Slots);
}

void GDPEmitter::requireNativeStorage() {
  NativeStorage = true;
  requireContextSlots(40);
}

void GDPEmitter::requireNativeAtomics() {
  NativeAtomics = true;
  requireContextSlots(41);
}

void GDPEmitter::requireContextSlots(unsigned Count) {
  unsigned Current =
      static_cast<unsigned>(Bytes[2]) | (static_cast<unsigned>(Bytes[3]) << 8);
  if (!Count || Count > 4096) {
    fail("invalid GDP context selector count");
    return;
  }
  unsigned End = std::max(Current, Count * 4 - 1);
  Bytes[2] = static_cast<uint8_t>(End);
  Bytes[3] = static_cast<uint8_t>(End >> 8);
}

void GDPEmitter::loadDeviceByte(unsigned Offset) {
  requireContextSlots(DeviceObjectSlot + 1);
  move(Width::Byte, true, Offset, DeviceObjectSlot);
}

void GDPEmitter::storeDeviceByte(unsigned Offset) {
  requireContextSlots(DeviceObjectSlot + 1);
  move(Width::Byte, false, Offset, DeviceObjectSlot);
}

void GDPEmitter::loadDeviceByteIndirect(unsigned PointerOffset) {
  requireContextSlots(DeviceObjectSlot + 1);
  move(Width::Byte, true, PointerOffset, DeviceObjectSlot, true);
}

void GDPEmitter::storeDeviceByteIndirect(unsigned PointerOffset) {
  requireContextSlots(DeviceObjectSlot + 1);
  move(Width::Byte, false, PointerOffset, DeviceObjectSlot, true);
}

void GDPEmitter::stackConstant(Width W, bool One) {
  noteInstruction(W == Width::Byte    ? (One ? 2 : 1)
                  : W == Width::Short ? (One ? 4 : 3)
                                      : (One ? 3 : 2));
  switch (W) {
  case Width::Byte:
    put(0b010110, 6);
    put(1, 1);
    put(One ? 1 : 0, One ? 2 : 1);
    break;
  case Width::Short:
    put(0b0000, 4);
    put(1, 1);
    put(One ? 4 : 0, One ? 4 : 3);
    break;
  case Width::Word:
    put(0b110110, 6);
    put(1, 1);
    put(One ? 2 : 0, One ? 3 : 2);
    break;
  case Width::Long:
  case Width::Extended:
  case Width::Quad:
    llvm_unreachable("use word constants for a wide value");
  }
}

void GDPEmitter::duplicate(Width W) {
  noteInstruction(W == Width::Byte    ? 2
                  : W == Width::Short ? 4
                  : W == Width::Word  ? 3
                                      : 1);
  switch (W) {
  case Width::Byte:
    put(0b010110, 6);
    put(1, 1);
    put(0b11, 2);
    break;
  case Width::Short:
    put(0b0000, 4);
    put(1, 1);
    put(0b1100, 4);
    break;
  case Width::Word:
    put(0b110110, 6);
    put(1, 1);
    put(0b110, 3);
    break;
  case Width::Long:
  case Width::Extended:
    put(W == Width::Long ? 0b001110 : 0b101110, 6);
    put(1, 1);
    put(1, 1);
    break;
  case Width::Quad:
    llvm_unreachable("quad duplication is not a GDP stack operation");
  }
}

void GDPEmitter::constant(Width W, uint64_t Raw) {
  if (W == Width::Quad) {
    constant(Width::Long, Raw);
    constant(Width::Long, 0);
    return;
  }
  if (W == Width::Extended) {
    constant(Width::Long, Raw);
    constant(Width::Short, 0);
    return;
  }
  if (W == Width::Long) {
    constant(Width::Word, static_cast<uint32_t>(Raw));
    constant(Width::Word, static_cast<uint32_t>(Raw >> 32));
    return;
  }
  const unsigned Bits = static_cast<unsigned>(W);
  const auto Value = static_cast<uint32_t>(Raw);
  if (Raw > (UINT32_MAX >> (32 - Bits))) {
    fail(Twine("GDP constant does not fit in ") + Twine(Bits) + " bits");
    return;
  }

  const uint32_t Mask = UINT32_MAX >> (32 - Bits);
  const uint32_t Complement = Mask ^ Value;
  if (llvm::bit_width(Complement) + llvm::popcount(Complement) + 1 <
      llvm::bit_width(Value) + llvm::popcount(Value)) {
    constant(W, Complement);
    stack(Op::Not, W);
    return;
  }
  if (Value == 0) {
    stackConstant(W, false);
    return;
  }
  if (W != Width::Byte) {
    unsigned Trailing = static_cast<unsigned>(llvm::countr_zero(Value));
    if (Trailing >= 6) {
      uint32_t Significant = Value >> Trailing;
      unsigned Length = static_cast<unsigned>(llvm::bit_width(Significant));
      uint32_t Field = ((Length - 1) << 8) | Trailing;
      stackConstant(W, false);
      constant(W, Significant);
      constant(Width::Short, Field);
      stack(Op::Insert, W);
      return;
    }
  }
  unsigned Highest = Bits - 1;
  while (((Value >> Highest) & 1U) == 0)
    --Highest;
  stackConstant(W, true);
  while (Highest != 0) {
    --Highest;
    duplicate(W);
    stack(Op::Add, W);
    if ((Value >> Highest) & 1U) {
      stackConstant(W, true);
      stack(Op::Add, W);
    }
  }
}

void GDPEmitter::stack(Op Kind, Width W) {
  Encoding E{};
  switch (Kind) {
  case Op::And:
    E = ordinal(W, 0b000, 0b0000, 0b000, 3);
    break;
  case Op::Or:
    E = ordinal(W, 0b100, 0b1000, 0b0100);
    break;
  case Op::Xor:
    E = ordinal(W, 0b010, 0b0100, 0b1100);
    break;
  case Op::Not:
    if (W == Width::Byte)
      E = {0b011110, 6, 7, 3, 0b10, 2};
    else if (W == Width::Short)
      E = {0b0100, 4, 7, 3, 0b1000, 4};
    else
      E = {0b1100, 4, 7, 3, 0b100, 3};
    break;
  case Op::Equal:
    E = comparison(W, 0b0011, 0b000, 0b000);
    break;
  case Op::NotEqual:
    E = comparison(W, 0b1011, 0b100, 0b100);
    break;
  case Op::UnsignedLess:
    E = comparison(W, 0b0111, 0b010, 0b010);
    break;
  case Op::UnsignedLessEqual:
    E = comparison(W, 0b1111, 0b110, 0b110);
    break;
  case Op::Add:
    E = ordinal(W, 0b001, 0b0110, 0b1010);
    break;
  case Op::UnsignedSubtract:
    E = ordinal(W, 0b101, 0b1110, 0b0110);
    break;
  case Op::Extract:
    E = W == Width::Short ? Encoding{0b0010, 4, 11, 4, 0b0010, 4}
                          : Encoding{0b100011, 6, 11, 4, 0b00, 2};
    break;
  case Op::Insert:
    E = W == Width::Short ? Encoding{0b0010, 4, 11, 4, 0b1010, 4}
                          : Encoding{0b100011, 6, 11, 4, 0b10, 2};
    break;
  case Op::SignedMultiply:
    if (W == Width::Byte) {
      fail("GDP does not have an eight-bit signed multiply");
      return;
    }
    E = ordinal(W, 0, 0b01011, 0b1011);
    if (W == Width::Short)
      E.OpcodeBits = 5;
    break;
  case Op::UnsignedMultiply:
    E = ordinal(W, 0, 0b0001, 0b1110);
    break;
  case Op::SignedDivide:
    E = ordinal(W, 0, 0b11011, 0b0111);
    if (W == Width::Short)
      E.OpcodeBits = 5;
    break;
  case Op::UnsignedDivide:
    E = ordinal(W, 0, 0b1001, 0b0001);
    break;
  case Op::SignedRemainder:
    E = ordinal(W, 0, 0b00111, 0b1111);
    if (W == Width::Short)
      E.OpcodeBits = 5;
    break;
  case Op::UnsignedRemainder:
    E = ordinal(W, 0, 0b0101, 0b1001);
    break;
  case Op::IndivisibleAdd:
    if (W == Width::Byte) {
      fail("GDP does not have an eight-bit indivisible addition");
      return;
    }
    E = {W == Width::Short ? 0b0100U : 0b1100U, 4, 7, 3,
         W == Width::Short ? 0b0011U : 0b0111U, 4};
    break;
  case Op::FloatAdd:
  case Op::FloatSubtract:
  case Op::FloatMultiply:
  case Op::FloatDivide: {
    unsigned Opcode = 0; // Add
    if (Kind == Op::FloatSubtract)
      Opcode = 0b10;
    else if (Kind == Op::FloatMultiply)
      Opcode = 0b01;
    else if (Kind == Op::FloatDivide)
      Opcode = 0b11;
    if (W == Width::Extended)
      E = {0b011111, 6, 11, 4, Opcode, Kind == Op::FloatDivide ? 3U : 2U};
    else
      E = {W == Width::Word ? 0b101011U : 0b100111U, 6, 11, 4, Opcode, 2};
    break;
  }
  case Op::FloatSquareRoot:
    E = {0b101101, 6, 7, 3, 0b01, 2};
    break;
  case Op::FloatWiden:
    E = W == Width::Word ? Encoding{0b011001, 6, 7, 3, 0b11, 2}
                         : Encoding{0b100101, 6, 7, 3, 0, 0};
    break;
  case Op::FloatNarrow:
    E = W == Width::Word ? Encoding{0b110101, 6, 7, 3, 0b11, 2}
                         : Encoding{0b001101, 6, 7, 3, 0, 0};
    break;
  case Op::SignedToFloat:
    E = {0b011001, 6, 7, 3, 0b01, 2};
    break;
  case Op::UnsignedToFloat:
    E = {0b011001, 6, 7, 3, 0b0, 1};
    break;
  case Op::FloatToSigned:
    E = {0b110101, 6, 7, 3, 0b01, 2};
    break;
  case Op::FloatToUnsigned:
    E = {0b110101, 6, 7, 3, 0b0, 1};
    break;
  case Op::SetContextMode:
    E = {0b0000, 4, 1, 1, 0b0101, 4};
    break;
  case Op::CreateObject:
    E = {0b000011, 6, 11, 4, 0b0, 1};
    break;
  case Op::CreateTypedObject:
    E = {0b100011, 6, 11, 4, 0b01, 2};
    break;
  case Op::LockObject:
    E = {0b111101, 6, 11, 4, 0b1011, 4};
    break;
  case Op::UnlockObject:
    E = {0b0100, 4, 7, 3, 0b1101, 4};
    break;
  case Op::RestrictRights:
    E = {0b101001, 6, 7, 3, 0b011, 3};
    break;
  case Op::CopyAccessDescriptor:
    E = {0b0100, 4, 7, 3, 0b0001, 4};
    break;
  case Op::EnterEnvironment1:
    E = {0b0000, 4, 1, 1, 0b0110, 4};
    break;
  case Op::EnterEnvironment2:
    E = {0b0000, 4, 1, 1, 0b1110, 4};
    break;
  case Op::EnterEnvironment3:
    E = {0b0000, 4, 1, 1, 0b0001, 4};
    break;
  case Op::NullAccessDescriptor:
    E = {0b0000, 4, 1, 1, 0b1010, 4};
    break;
  case Op::Receive:
    E = {0b0000, 4, 1, 1, 0b1011, 4};
    break;
  case Op::DelayProcess:
    E = {0b0000, 4, 1, 1, 0b0111, 4};
    break;
  case Op::SendProcess:
    E = {0b0000, 4, 1, 1, 0b1111, 4};
    break;
  case Op::SendToProcessor:
    E = {0b111101, 6, 11, 4, 0b1111, 4};
    break;
  case Op::ConditionalSend:
    E = {0b111101, 6, 11, 4, 0b0111, 4};
    break;
  case Op::ConditionalReceive:
    E = {0b100001, 6, 7, 3, 0b111, 3};
    break;
  case Op::ReadProcessClock:
    E = {0b110110, 6, 1, 1, 0b011, 3};
    break;
  case Op::ZeroExtend:
    if (W == Width::Word) {
      fail("GDP cannot extend an ordinal with this conversion");
      return;
    }
    E = {W == Width::Byte ? 0b111110U : 0b010001U,
         6,
         7,
         3,
         0,
         W == Width::Byte ? 0U : 2U};
    break;
  case Op::SignExtend:
    if (W != Width::Short) {
      fail("GDP sign extension requires a short integer");
      return;
    }
    E = {0b010001, 6, 7, 3, 0b010, 3};
    break;
  }
  noteInstruction(E.OpcodeBits);
  put(E.Class, E.ClassBits);
  put(E.Format, E.FormatBits);
  put(E.Opcode, E.OpcodeBits);
}

void GDPEmitter::label(unsigned ID) {
  if (!Labels.try_emplace(ID, Position).second)
    fail(Twine("duplicate GDP label ") + Twine(ID));
}

void GDPEmitter::branchTarget(unsigned ID) {
  if (!Failure.empty())
    return;
  put(1, 1);
  Fixups.push_back({Position, ID});
  put(0, 16);
}

void GDPEmitter::branch(unsigned ID) {
  noteInstruction(0, {}, true);
  put(0b100110, 6);
  branchTarget(ID);
}

void GDPEmitter::emitBranchTrue(unsigned ID, unsigned Offset, bool Indirect,
                                unsigned Field) {
  noteInstruction(
      1,
      Assembly ? Twine(memoryOperand(DataObjectSlot, Offset, Indirect, Field))
               : Twine(),
      true);
  put(0b1000, 4);
  put(0, 1);
  if (Indirect)
    indirectReference(Offset, Field, DataObjectSlot);
  else
    reference(Width::Byte, Offset, DataObjectSlot);
  branchTarget(ID);
  put(0, 1);
}

void GDPEmitter::branchTrue(unsigned Offset, unsigned ID) {
  emitBranchTrue(ID, Offset, false, 0);
}

void GDPEmitter::branchTrueIndirect(unsigned PointerOffset, unsigned Field,
                                    unsigned ID) {
  emitBranchTrue(ID, PointerOffset, true, Field);
}

void GDPEmitter::breakpoint() {
  noteInstruction(0);
  put(0b111111, 6);
}

Expected<std::vector<uint8_t>> GDPEmitter::finish() {
  if (!Failure.empty())
    return createStringError(inconvertibleErrorCode(), "%s", Failure.c_str());
  if (Position == HeaderBits)
    return createStringError(inconvertibleErrorCode(),
                             "GDP instruction object is empty");

  for (const Fixup &F : Fixups) {
    const auto L = Labels.find(F.Label);
    if (L == Labels.end())
      return createStringError(inconvertibleErrorCode(),
                               "undefined GDP label %u", F.Label);
    if (L->second >= Position)
      return createStringError(inconvertibleErrorCode(),
                               "GDP label %u has no instruction", F.Label);
  }
  if (Position > MaxObjectBits || BankSize || NativeIPC || NativeStorage ||
      NativeAtomics || DataSize != DefaultDataBytes || !InitialData.empty())
    return finishSegmented();
  for (const Fixup &F : Fixups)
    write(F.Position, Labels.lookup(F.Label), 16);
  if (Assembly) {
    listPreamble();
    listSegment(0, Bytes, HeaderBits, Position);
    listData(InitialData, DataSize, ".data");
  }
  return Bytes;
}
} // namespace adapx
