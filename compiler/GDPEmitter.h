/* SPDX-License-Identifier: Apache-2.0 */

#ifndef ADAPX_GDPEMITTER_H
#define ADAPX_GDPEMITTER_H

#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/Twine.h"
#include "llvm/Support/Error.h"
#include <cstdint>
#include <string>
#include <vector>

namespace llvm {
class raw_ostream;
}

namespace adapx {

class GDPEmitter {
public:
  enum class Width : unsigned {
    Byte = 8,
    Short = 16,
    Word = 32,
    Long = 64,
    Extended = 80,
    Quad = 128
  };

  enum class Op {
    And,
    Or,
    Xor,
    Not,
    Equal,
    NotEqual,
    UnsignedLess,
    UnsignedLessEqual,
    Add,
    UnsignedSubtract,
    Extract,
    Insert,
    SignedMultiply,
    UnsignedMultiply,
    SignedDivide,
    UnsignedDivide,
    SignedRemainder,
    UnsignedRemainder,
    IndivisibleAdd,
    ZeroExtend,
    SignExtend,
    ReadProcessClock,
    DelayProcess,
    Receive,
    CreateObject,
    CreateTypedObject,
    NullAccessDescriptor,
    CopyAccessDescriptor,
    RestrictRights,
    EnterEnvironment1,
    EnterEnvironment2,
    EnterEnvironment3,
    LockObject,
    UnlockObject,
    SendProcess,
    SendToProcessor,
    ConditionalSend,
    ConditionalReceive,
    SetContextMode,
    FloatAdd,
    FloatSubtract,
    FloatMultiply,
    FloatDivide,
    FloatSquareRoot,
    FloatWiden,
    FloatNarrow,
    SignedToFloat,
    UnsignedToFloat,
    FloatToSigned,
    FloatToUnsigned,
  };

  static constexpr unsigned DefaultDataBytes = 16 * 1024;
  static constexpr unsigned DataBytes = 65536;
  static constexpr unsigned StackWords = 136;

  explicit GDPEmitter(llvm::raw_ostream *Listing = nullptr);
  void setInitialData(unsigned Size, std::vector<uint8_t> Initial);

  void setFarHeap(unsigned Start, unsigned LimitOffset);
  void setBankData(unsigned Size, std::vector<uint8_t> Initial,
                   unsigned Shared);
  void setTaskCount(unsigned Count) { TaskCount = Count; }
  void load(Width W, unsigned Offset);
  void store(Width W, unsigned Offset);
  void loadIndirect(Width W, unsigned PointerOffset, unsigned Field = 0);
  void storeIndirect(Width W, unsigned PointerOffset, unsigned Field = 0);
  void atomicAdd(Width W, unsigned Offset, bool Indirect);
  void atomicInsert(Width W, unsigned Offset, bool Indirect);
  void loadContextWord(unsigned Slot);
  void storeContextWord(unsigned Slot);
  void moveStackAddress(bool ToStack, Width W);
  void requireNativeIPC(unsigned Slots = 26);
  void requireNativeStorage();
  void requireNativeAtomics();
  void loadDeviceByte(unsigned Offset);
  void storeDeviceByte(unsigned Offset);
  void loadDeviceByteIndirect(unsigned PointerOffset);
  void storeDeviceByteIndirect(unsigned PointerOffset);
  void constant(Width W, uint64_t Value);

  // Two sources use the GDP stack order (operand 1 at top, operand 2 next).
  void stack(Op Kind, Width W);
  void duplicate(Width W);
  void label(unsigned ID);
  void branch(unsigned ID);
  void branchTrue(unsigned Offset, unsigned ID);
  void branchTrueIndirect(unsigned PointerOffset, unsigned Field, unsigned ID);
  void breakpoint();
  llvm::Expected<std::vector<uint8_t>> finish();

private:
  static constexpr unsigned HeaderBits = 8 * 8;

  struct Fixup {
    unsigned Position;
    unsigned Label;
  };

  struct AssemblyInstruction {
    unsigned OpcodeBits;
    bool HasBranch;
    std::string Operands;
  };

  llvm::raw_ostream *Assembly;
  std::vector<AssemblyInstruction> AssemblyInstructions;
  std::vector<uint8_t> Bytes;
  unsigned DataSize = DefaultDataBytes;
  bool NativeIPC = false;
  bool NativeStorage = false;
  bool NativeAtomics = false;
  std::vector<uint8_t> InitialData;
  unsigned BankSize = 0;
  unsigned SharedBanks = 0;
  unsigned TaskCount = 0;
  unsigned HeapStart = 0;
  unsigned HeapLimitOffset = 0;
  std::vector<uint8_t> BankInitial;
  unsigned Position = HeaderBits;
  llvm::DenseMap<unsigned, unsigned> Labels;
  std::vector<Fixup> Fixups;
  std::vector<unsigned> Instructions;
  llvm::Expected<std::vector<uint8_t>> finishSegmented() const;
  std::string Failure;

  void noteInstruction(unsigned OpcodeBits, llvm::Twine Operands = {},
                       bool HasBranch = false);
  static std::string memoryOperand(unsigned Slot, unsigned Offset,
                                   bool Indirect, unsigned Field);
  void listPreamble() const;
  void listSegment(unsigned Index, const std::vector<uint8_t> &Code,
                   unsigned Begin, unsigned End) const;
  void listInstruction(unsigned Index, const std::vector<uint8_t> &Code,
                       unsigned Start, unsigned End,
                       const AssemblyInstruction &Details) const;
  void listLink(unsigned Index, const std::vector<uint8_t> &Code,
                unsigned Start, unsigned End, unsigned Slot,
                unsigned TableOffset, unsigned TargetSegment,
                unsigned TargetIP) const;
  void listData(const std::vector<uint8_t> &Image, unsigned Size,
                llvm::StringRef Name) const;

  void requireContextSlots(unsigned Count);
  void fail(llvm::Twine Message);
  void put(uint32_t Value, unsigned Bits);
  void write(unsigned At, uint32_t Value, unsigned Bits);
  void reference(Width W, unsigned Offset, unsigned Slot);
  void indirectReference(unsigned PointerOffset, unsigned Field, unsigned Slot);
  void move(Width W, bool ToStack, unsigned Offset, unsigned Slot,
            bool Indirect = false, unsigned Field = 0);
  void emitBranchTrue(unsigned ID, unsigned Offset, bool Indirect,
                      unsigned Field);
  void stackConstant(Width W, bool One);
  void branchTarget(unsigned ID);
};

} // namespace adapx

#endif
