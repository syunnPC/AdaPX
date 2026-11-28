// SPDX-License-Identifier: Apache-2.0

#include "Lowering.h"
#include "AtomicLegalization.h"
#include "BankLegalization.h"
#include "FloatLegalization.h"
#include "GCLegalization.h"
#include "GDPEmitter.h"
#include "IntegerLegalization.h"
#include "Legalization.h"
#include "NonlocalLegalization.h"
#include "ScalableVectorLegalization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/MapVector.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/ConstantFold.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/Verifier.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include <cassert>
#include <limits>
#include <optional>
#include <string>
#include <utility>

using namespace llvm;

namespace adapx {
namespace {

using Width = GDPEmitter::Width;
using Op = GDPEmitter::Op;

constexpr unsigned ResultOffset = 0;
constexpr unsigned FramePointerOffset = 4;
constexpr unsigned ChildPointerOffset = 6;
constexpr unsigned JumpTargetOffset = 8;
constexpr unsigned JumpResultOffset = 12;

constexpr unsigned PointerOffset = 20;
constexpr unsigned ScratchOffset = 24;
constexpr unsigned ProductOffset = 28;
constexpr unsigned FactorOffset = 32;
constexpr unsigned ShiftCountOffset = 40;
constexpr unsigned ShiftFieldOffset = 42;
constexpr unsigned DevicePointerOffset = 44;
constexpr unsigned DeviceTestOffset = 48;
constexpr unsigned FloatLeftOffset = 52;
constexpr unsigned FloatRightOffset = 60;
constexpr unsigned FloatTestOffset = 68;
constexpr unsigned DynamicTopOffset = 70;
constexpr unsigned AtomicTestOffset = 72;
constexpr unsigned ReturnIndexOffset = 76;
constexpr unsigned ReturnTestOffset = 78;
constexpr unsigned ReturnValueOffset = 80;
constexpr unsigned FirstValueOffset = 96;

constexpr unsigned FloatPrecisionMode = 0x2000;
constexpr unsigned DoublePrecisionMode = 0x1000;
constexpr unsigned RoundTowardZero = 0xc000;
constexpr unsigned StorageLimit = GDPEmitter::DataBytes - 1;

constexpr unsigned ParentField = 0;
constexpr unsigned ReturnIndexField = 2;
constexpr unsigned FirstFrameField = 4;
constexpr unsigned SerialBase = 0x3fe00;
constexpr unsigned SerialSize = 4;

unsigned bitWidth(const Type *Ty) {
  if (auto *Integer = dyn_cast<IntegerType>(Ty))
    return Integer->getBitWidth();
  if (Ty->is16bitFPTy())
    return 16;
  if (Ty->isPointerTy() || Ty->isFloatTy())
    return 32;
  if (Ty->isDoubleTy())
    return 64;
  if (Ty->isX86_FP80Ty())
    return 80;
  return Ty->isFP128Ty() || Ty->isPPC_FP128Ty() ? 128 : 0;
}

bool isSupportedInteger(const Type *Ty) {
  unsigned Bits = bitWidth(Ty);
  return Ty->isIntegerTy() &&
         (Bits == 1 || Bits == 8 || Bits == 16 || Bits == 32);
}

bool isSupportedFloat(const Type *Ty) {
  return Ty->isFloatTy() || Ty->isDoubleTy();
}

bool isSupportedScalar(const Type *Ty) {
  return isSupportedInteger(Ty) || Ty->isIntegerTy(64) || Ty->isPointerTy() ||
         isSupportedFloat(Ty) || Ty->is16bitFPTy() || Ty->isX86_FP80Ty() ||
         Ty->isFP128Ty() || Ty->isPPC_FP128Ty();
}

Width stackWidth(unsigned Bits) {
  assert((Bits == 1 || Bits == 8 || Bits == 16 || Bits == 32 || Bits == 64 ||
          Bits == 80 || Bits == 128) &&
         "unsupported scalar width");
  if (Bits == 128)
    return Width::Quad;
  if (Bits == 80)
    return Width::Extended;
  return Bits == 64 ? Width::Long : Bits == 32 ? Width::Word : Width::Short;
}

Width memoryWidth(const Type *Ty) {
  unsigned Bits = bitWidth(Ty);
  return Bits <= 8 ? Width::Byte : stackWidth(Bits);
}

Width stackWidth(const Value &V) { return stackWidth(bitWidth(V.getType())); }

uint32_t lowMask(unsigned Bits) {
  assert(Bits > 0 && Bits <= 32 && "invalid mask width");
  return std::numeric_limits<uint32_t>::max() >> (32 - Bits);
}

Error unsupported(const Instruction &I, const Twine &Reason) {
  std::string Text;
  raw_string_ostream OS(Text);
  OS << Reason << ':';
  I.print(OS);
  return createStringError(Text);
}

class Lowering {
  struct FunctionLayout {
    unsigned Size = 0;
    unsigned ReturnDispatcher = 0;
    bool Framed = true;
    SmallVector<unsigned, 8> Continuations;
  };

  struct CallSite {
    unsigned ReturnIndex;
    unsigned Continuation;
  };

  GDPEmitter Emitter;
  std::vector<uint8_t> InitialData;
  std::vector<uint8_t> BankInitial;
  const DataLayout &Layout;
  DenseMap<const Value *, unsigned> Slots;
  DenseMap<const Value *, unsigned> Addresses;
  DenseMap<const AllocaInst *, unsigned> FrameAddresses;
  DenseMap<const BasicBlock *, unsigned> Labels;
  DenseMap<const Function *, FunctionLayout> Frames;
  DenseMap<const CallBase *, CallSite> Calls;
  SmallVector<const Function *, 8> Functions;
  MapVector<unsigned, unsigned> JumpSites;
  std::optional<unsigned> JumpDispatcher;
  unsigned NextOffset = FirstValueOffset;
  unsigned NextLabel = 0;
  unsigned FrameStart = 0;
  Align FrameAlignment = Align(4);
  const FunctionLayout *Current = nullptr;
  bool UsesDynamicStack = false;
  const GlobalVariable *HeapFloor = nullptr;
  unsigned StaticStackEnd = 0;
  unsigned LocalDataSize = GDPEmitter::DefaultDataBytes;
  unsigned TaskCapacity = 0;

  void loadSlot(Width W, unsigned Slot) {
    if (Current->Framed)
      Emitter.loadIndirect(W, FramePointerOffset, Slot);
    else
      Emitter.load(W, Slot);
  }

  void storeSlot(Width W, unsigned Slot) {
    if (Current->Framed)
      Emitter.storeIndirect(W, FramePointerOffset, Slot);
    else
      Emitter.store(W, Slot);
  }

  APInt floatingBits(const ConstantFP &Real) const {
    APInt Bits = Real.getValueAPF().bitcastToAPInt();
    if (Real.getType()->isPPC_FP128Ty() && Layout.isBigEndian())
      Bits = Bits.rotl(64);
    return Bits;
  }

  std::optional<APInt> constantBits(const Constant &C) const {
    Type *Ty = C.getType();
    if (!Ty->isIntegerTy() && !Ty->isPointerTy() && !Ty->isFloatingPointTy())
      return std::nullopt;
    unsigned Bits =
        static_cast<unsigned>(Layout.getTypeSizeInBits(Ty).getFixedValue());
    if (auto *Number = dyn_cast<ConstantInt>(&C))
      return Number->getValue();
    if (auto *Real = dyn_cast<ConstantFP>(&C))
      return floatingBits(*Real);
    if (C.isNullValue() || isa<UndefValue>(C))
      return APInt(Bits, 0);
    if (auto Found = Addresses.find(&C); Found != Addresses.end())
      return APInt(Bits, Found->second);
    const auto *Expr = dyn_cast<ConstantExpr>(&C);
    if (!Expr)
      return std::nullopt;
    auto Left = constantBits(*Expr->getOperand(0));
    if (!Left)
      return std::nullopt;
    if (const auto *GEP = dyn_cast<GEPOperator>(Expr)) {
      APInt Offset(Layout.getIndexTypeSizeInBits(Ty), 0);
      if (GEP->accumulateConstantOffset(Layout, Offset))
        return Left->zextOrTrunc(Bits) + Offset.sextOrTrunc(Bits);
      return std::nullopt;
    }
    switch (Expr->getOpcode()) {
    case Instruction::SExt:
      return Left->sextOrTrunc(Bits);
    case Instruction::PtrToInt:
    case Instruction::IntToPtr:
    case Instruction::BitCast:
    case Instruction::AddrSpaceCast:
    case Instruction::Trunc:
    case Instruction::ZExt:
      return Left->zextOrTrunc(Bits);
    default:
      if (!Ty->isIntegerTy() || !Instruction::isBinaryOp(Expr->getOpcode()))
        return std::nullopt;
      auto Right = constantBits(*Expr->getOperand(1));
      if (!Right)
        return std::nullopt;
      auto *Folded = ConstantFoldBinaryInstruction(
          Expr->getOpcode(), ConstantInt::get(C.getContext(), *Left),
          ConstantInt::get(C.getContext(), *Right));
      if (auto *Integer = dyn_cast_or_null<ConstantInt>(Folded))
        return Integer->getValue();
      return std::nullopt;
    }
  }

  std::optional<unsigned> address(const Value &V) const {
    if (auto Found = Addresses.find(&V); Found != Addresses.end())
      return Found->second;
    if (const auto *C = dyn_cast<Constant>(&V))
      if (auto Bits = constantBits(*C))
        return static_cast<unsigned>(Bits->zextOrTrunc(32).getZExtValue());
    return std::nullopt;
  }

  Expected<unsigned> reserve(Type *Ty, uint64_t Count, Align Alignment) {
    if (!Ty->isSized() || Layout.getTypeAllocSize(Ty).isScalable())
      return createStringError("GDP storage requires a fixed-size type");
    uint64_t Size = Layout.getTypeAllocSize(Ty).getFixedValue();
    uint64_t Start = alignTo(static_cast<uint64_t>(NextOffset), Alignment);
    if (Start > StorageLimit || (Size && Count > (StorageLimit - Start) / Size))
      return createStringError("storage exceeds the GDP data object");
    NextOffset = static_cast<unsigned>(Start + Count * Size);
    return static_cast<unsigned>(Start);
  }

  Expected<APInt> initialBits(const Constant &C) const {
    Type *Ty = C.getType();
    unsigned Bits =
        static_cast<unsigned>(Layout.getTypeSizeInBits(Ty).getFixedValue());
    if (C.isNullValue() || isa<UndefValue>(C))
      return APInt(Bits, 0);
    if (auto V = constantBits(C))
      return *V;
    if (const auto *Vector = dyn_cast<FixedVectorType>(Ty)) {
      unsigned N = Vector->getNumElements();
      APInt Value(Bits, 0);
      for (unsigned I = 0; I < N; ++I) {
        auto Lane = initialBits(*C.getAggregateElement(I));
        if (!Lane)
          return Lane.takeError();
        Value.insertBits(*Lane,
                         (Layout.isBigEndian() ? N - I - 1 : I) * (Bits / N));
      }
      return Value;
    }
    return createStringError("unsupported global initializer");
  }

  Error initialize(const Constant &C, unsigned At, bool BigEndian) {
    if (C.isNullValue() || isa<UndefValue>(C))
      return Error::success();
    Type *Ty = C.getType();
    if (auto *Struct = dyn_cast<StructType>(Ty)) {
      const auto *Fields = Layout.getStructLayout(Struct);
      for (unsigned I = 0; I < Struct->getNumElements(); ++I)
        if (Error E = initialize(
                *C.getAggregateElement(I),
                At + static_cast<unsigned>(Fields->getElementOffset(I)),
                BigEndian))
          return E;
      return Error::success();
    }
    if (auto *Array = dyn_cast<ArrayType>(Ty)) {
      uint64_t Stride =
          Layout.getTypeAllocSize(Array->getElementType()).getFixedValue();
      for (unsigned I = 0; I < Array->getNumElements(); ++I)
        if (Error E =
                initialize(*C.getAggregateElement(I),
                           At + static_cast<unsigned>(Stride * I), BigEndian))
          return E;
      return Error::success();
    }
    auto Value = initialBits(C);
    if (!Value)
      return Value.takeError();
    const unsigned Bits = Value->getBitWidth();
    for (unsigned Bit = 0; Bit < Bits; Bit += 8) {
      unsigned Byte = At + (BigEndian ? (Bits - 1 - Bit) / 8 : Bit / 8);
      auto &Image = Byte >= BankBase ? BankInitial : InitialData;
      if (Byte >= BankBase)
        Byte -= BankBase;
      if (Image.size() <= Byte)
        Image.resize(Byte + 1);
      Image[Byte] = static_cast<uint8_t>(
          Value->extractBitsAsZExtValue(std::min(8U, Bits - Bit), Bit));
    }
    return Error::success();
  }

  Error emitValue(const Value &V, const Instruction &User) {
    Width W = stackWidth(V);
    if (auto *C = dyn_cast<ConstantInt>(&V)) {
      Emitter.constant(W, C->getZExtValue());
      return Error::success();
    }
    if (const auto *Real = dyn_cast<ConstantFP>(&V)) {
      APInt Bits = floatingBits(*Real);
      if (W == Width::Quad) {
        Emitter.constant(Width::Long, Bits.extractBitsAsZExtValue(64, 0));
        Emitter.constant(Width::Long, Bits.extractBitsAsZExtValue(64, 64));
      } else if (W == Width::Extended) {
        Emitter.constant(Width::Long, Bits.extractBitsAsZExtValue(64, 0));
        Emitter.constant(Width::Short, Bits.extractBitsAsZExtValue(16, 64));
      } else {
        Emitter.constant(W, Bits.getZExtValue());
      }
      return Error::success();
    }
    if (isa<UndefValue>(V)) {
      Emitter.constant(W, 0);
      return Error::success();
    }
    if (auto Address = address(V)) {
      Emitter.constant(W, *Address);
      return Error::success();
    }
    if (const auto *Alloca = dyn_cast<AllocaInst>(&V)) {
      auto Local = FrameAddresses.find(Alloca);
      if (Local != FrameAddresses.end()) {
        Emitter.load(Width::Short, FramePointerOffset);
        if (Local->second != 0) {
          Emitter.constant(Width::Short, Local->second);
          Emitter.stack(Op::Add, Width::Short);
        }
        Emitter.stack(Op::ZeroExtend, Width::Short);
        return Error::success();
      }
    }
    auto Slot = Slots.find(&V);
    if (Slot == Slots.end())
      return unsupported(User, "expected a scalar SSA value or constant");
    loadSlot(W, Slot->second);
    return Error::success();
  }

  void storeValue(const Instruction &I) {
    storeSlot(stackWidth(I), Slots.lookup(&I));
  }

  void maskNarrow(unsigned Bits) {
    if (Bits < 16) {
      Emitter.constant(Width::Short, lowMask(Bits));
      Emitter.stack(Op::And, Width::Short);
    }
  }

  void truncateWord() {
    Emitter.store(Width::Word, ScratchOffset);
    Emitter.load(Width::Short, ScratchOffset);
  }

  void truncateLong() {
    Emitter.store(Width::Long, FactorOffset);
    Emitter.load(Width::Word, FactorOffset);
  }

  void addWrapping(Width W) {
    // The atomic add leaves the old destination above the wrapped sum.
    Emitter.stack(Op::IndivisibleAdd, W);
    Emitter.store(W, ScratchOffset);
  }

  void signExtendOnStack(unsigned From, unsigned To) {
    if (From == 16 && To == 32) {
      Emitter.stack(Op::SignExtend, Width::Short);
      return;
    }
    if (To == 32)
      Emitter.stack(Op::ZeroExtend, Width::Short);
    Width W = stackWidth(To);
    uint32_t Sign = uint32_t{1} << (From - 1);
    Emitter.constant(W, Sign);
    Emitter.stack(Op::Xor, W);
    Emitter.constant(W, (0U - Sign) & lowMask(To));
    addWrapping(W);
  }

  void multiplyWord() {
    Emitter.store(Width::Word, FactorOffset);
    Emitter.store(Width::Word, FactorOffset + 4);

    Emitter.load(Width::Short, FactorOffset);
    Emitter.stack(Op::ZeroExtend, Width::Short);
    Emitter.load(Width::Short, FactorOffset + 4);
    Emitter.stack(Op::ZeroExtend, Width::Short);
    Emitter.stack(Op::UnsignedMultiply, Width::Word);
    Emitter.store(Width::Word, ProductOffset);

    Emitter.load(Width::Short, FactorOffset + 2);
    Emitter.stack(Op::SignExtend, Width::Short);
    Emitter.load(Width::Short, FactorOffset + 4);
    Emitter.stack(Op::SignExtend, Width::Short);
    Emitter.stack(Op::SignedMultiply, Width::Word);
    truncateWord();

    Emitter.load(Width::Short, FactorOffset);
    Emitter.stack(Op::SignExtend, Width::Short);
    Emitter.load(Width::Short, FactorOffset + 6);
    Emitter.stack(Op::SignExtend, Width::Short);
    Emitter.stack(Op::SignedMultiply, Width::Word);
    truncateWord();

    addWrapping(Width::Short);
    Emitter.load(Width::Short, ProductOffset + 2);
    addWrapping(Width::Short);
    Emitter.store(Width::Short, ProductOffset + 2);
    Emitter.load(Width::Word, ProductOffset);
  }

  Error emitDivision(const BinaryOperator &I, Op Operation, bool Signed) {
    Width W = stackWidth(I);
    unsigned Bits = bitWidth(I.getType());
    for (const Value *Operand : I.operands()) {
      if (Error E = emitValue(*Operand, I))
        return E;
      if (Signed && Bits < 16)
        signExtendOnStack(Bits, 16);
    }
    Emitter.stack(Operation, W);
    maskNarrow(Bits);
    storeValue(I);
    return Error::success();
  }

  void shiftOne(unsigned Opcode, unsigned Bits) {
    Width W = stackWidth(Bits);
    if (Opcode == Instruction::Shl) {
      Emitter.duplicate(W);
      addWrapping(W);
      maskNarrow(Bits);
      return;
    }
    if (Opcode == Instruction::AShr) {
      Emitter.duplicate(W);
      Emitter.constant(W, uint32_t{1} << (Bits - 1));
      Emitter.stack(Op::And, W);
      Emitter.store(W, ProductOffset);
    }
    Emitter.constant(W, 2);
    Emitter.stack(Op::UnsignedDivide, W);
    if (Opcode == Instruction::AShr) {
      Emitter.load(W, ProductOffset);
      Emitter.stack(Op::Or, W);
    }
  }

  Error emitShift(const BinaryOperator &I) {
    Width W = stackWidth(I);
    unsigned Bits = bitWidth(I.getType());
    unsigned Opcode = I.getOpcode();
    const Value &Count = *I.getOperand(1);
    const Value &Input = *I.getOperand(0);
    std::optional<unsigned> ConstantField;
    if (const auto *C = dyn_cast<ConstantInt>(&Count)) {
      unsigned Steps = static_cast<unsigned>(C->getZExtValue()) & (Bits - 1);
      if (Steps <= 3) {
        if (Error E = emitValue(Input, I))
          return E;
        for (unsigned Step = 0; Step < Steps; ++Step)
          shiftOne(Opcode, Bits);
        storeValue(I);
        return Error::success();
      }
      ConstantField = ((Bits - 1 - Steps) << 8) | Steps;
    } else {
      if (Error E = emitValue(Count, I))
        return E;
      if (W == Width::Word)
        truncateWord();
      Emitter.constant(Width::Short, Bits - 1);
      Emitter.stack(Op::And, Width::Short);
      Emitter.store(Width::Short, ShiftCountOffset);
      Emitter.constant(Width::Short, Bits - 1);
      Emitter.load(Width::Short, ShiftCountOffset);
      Emitter.stack(Op::UnsignedSubtract, Width::Short);
      Emitter.constant(Width::Short, 256);
      Emitter.stack(Op::UnsignedMultiply, Width::Short);
      Emitter.load(Width::Short, ShiftCountOffset);
      Emitter.stack(Op::Or, Width::Short);
      Emitter.store(Width::Short, ShiftFieldOffset);
    }

    auto EmitField = [&] {
      if (ConstantField)
        Emitter.constant(Width::Short, *ConstantField);
      else
        Emitter.load(Width::Short, ShiftFieldOffset);
    };

    if (Opcode == Instruction::Shl)
      Emitter.constant(W, 0);
    if (Error E = emitValue(Input, I))
      return E;
    uint32_t Sign = uint32_t{1} << (Bits - 1);
    if (Opcode == Instruction::AShr) {
      Emitter.constant(W, Sign);
      Emitter.stack(Op::Xor, W);
    }
    EmitField();
    Emitter.stack(Opcode == Instruction::Shl ? Op::Insert : Op::Extract, W);
    if (Opcode == Instruction::AShr) {
      Emitter.constant(W, Sign);
      EmitField();
      Emitter.stack(Op::Extract, W);
      Emitter.stack(Op::Not, W);
      Emitter.constant(W, 1);
      addWrapping(W);
      addWrapping(W);
      maskNarrow(Bits);
    }
    storeValue(I);
    return Error::success();
  }

  void setContextMode(unsigned Mode) {
    Emitter.constant(Width::Short, Mode);
    Emitter.stack(Op::SetContextMode, Width::Short);
  }

  Error emitFloatBinary(const BinaryOperator &I) {
    if (!isSupportedFloat(I.getType()) && !I.getType()->isX86_FP80Ty())
      return unsupported(I, "unsupported floating-point type");
    Op Operation;
    switch (I.getOpcode()) {
    case Instruction::FAdd:
      Operation = Op::FloatAdd;
      break;
    case Instruction::FSub:
      Operation = Op::FloatSubtract;
      break;
    case Instruction::FMul:
      Operation = Op::FloatMultiply;
      break;
    case Instruction::FDiv:
      Operation = Op::FloatDivide;
      break;
    default:
      return unsupported(I, "unsupported floating-point arithmetic");
    }
    for (const Value *V : I.operands())
      if (Error E = emitValue(*V, I))
        return E;
    Width W = stackWidth(I);
    if (W == Width::Extended) {
      Emitter.stack(Operation, W);
    } else {
      setContextMode(W == Width::Word ? FloatPrecisionMode
                                      : DoublePrecisionMode);
      Emitter.stack(Operation, W);
      Emitter.stack(Op::FloatNarrow, W);
      setContextMode(0);
    }
    storeValue(I);
    return Error::success();
  }

  Error emitSquareRoot(const IntrinsicInst &I) {
    if (!isSupportedFloat(I.getType()))
      return unsupported(I, "unsupported square root type");
    if (Error E = emitValue(*I.getArgOperand(0), I))
      return E;
    Width W = stackWidth(I);
    Emitter.stack(Op::FloatWiden, W);
    setContextMode(W == Width::Word ? FloatPrecisionMode : DoublePrecisionMode);
    Emitter.stack(Op::FloatSquareRoot, W);
    Emitter.stack(Op::FloatNarrow, W);
    setContextMode(0);
    storeValue(I);
    return Error::success();
  }

  Error emitFloatNegation(const UnaryOperator &I) {
    Type *Ty = I.getType();
    if (!isSupportedFloat(Ty) && !Ty->is16bitFPTy() && !Ty->isX86_FP80Ty() &&
        !Ty->isFP128Ty())
      return unsupported(I, "unsupported floating-point type");
    if (Error E = emitValue(*I.getOperand(0), I))
      return E;
    Width W =
        Ty->is16bitFPTy() || Ty->isX86_FP80Ty() ? Width::Short : Width::Word;
    unsigned Bits = static_cast<unsigned>(W);
    Emitter.constant(W, uint32_t{1} << (Bits - 1));
    Emitter.stack(Op::Xor, W);
    storeValue(I);
    return Error::success();
  }

  Error emitFloatCast(const CastInst &I) {
    const Value &Input = *I.getOperand(0);
    if (I.getType()->isX86_FP80Ty() || Input.getType()->isX86_FP80Ty() ||
        I.getType()->isFP128Ty() || Input.getType()->isFP128Ty())
      return unsupported(I, "unsupported extended-real conversion");
    if (Error E = emitValue(Input, I))
      return E;
    switch (I.getOpcode()) {
    case Instruction::FPExt:
    case Instruction::FPTrunc:
      Emitter.stack(Op::FloatWiden, stackWidth(Input));
      Emitter.stack(Op::FloatNarrow, stackWidth(I));
      break;
    case Instruction::SIToFP:
    case Instruction::UIToFP: {
      if (!isSupportedInteger(Input.getType()))
        return unsupported(I, "unsupported integer-to-float operand");
      const bool Signed = I.getOpcode() == Instruction::SIToFP;
      unsigned Bits = bitWidth(Input.getType());
      if (Bits < 32) {
        if (Signed)
          signExtendOnStack(Bits, 32);
        else
          Emitter.stack(Op::ZeroExtend, Width::Short);
      }
      Emitter.stack(Signed ? Op::SignedToFloat : Op::UnsignedToFloat,
                    Width::Word);
      Emitter.stack(Op::FloatNarrow, stackWidth(I));
      break;
    }
    case Instruction::FPToSI:
    case Instruction::FPToUI: {
      if (!isSupportedInteger(I.getType()))
        return unsupported(I, "unsupported float-to-integer result");
      const bool Signed = I.getOpcode() == Instruction::FPToSI;
      unsigned Zero = NextLabel++;
      unsigned Join = NextLabel++;
      Width W = stackWidth(Input);
      Emitter.store(W, FloatLeftOffset);
      unsigned High = W == Width::Word ? FloatLeftOffset : FloatLeftOffset + 4;
      constexpr uint32_t Sign = uint32_t{1} << 31;
      const uint32_t One = W == Width::Word ? 0x3f800000U : 0x3ff00000U;
      const uint32_t Infinity = W == Width::Word ? 0x7f800000U : 0x7ff00000U;
      Emitter.load(Width::Word, High);
      Emitter.constant(Width::Word, ~Sign);
      Emitter.stack(Op::And, Width::Word);
      Emitter.store(Width::Word, ProductOffset);
      compareWordImmediate(Op::UnsignedLess, ProductOffset, One);
      compareWordImmediate(Op::UnsignedLess, ProductOffset, Infinity);
      invertCondition();
      Emitter.stack(Op::Or, Width::Short);
      if (!Signed) {
        compareWordImmediate(Op::UnsignedLess, High, Sign);
        invertCondition();
        Emitter.stack(Op::Or, Width::Short);
      }
      Emitter.store(Width::Byte, FloatTestOffset);
      Emitter.branchTrue(FloatTestOffset, Zero);
      Emitter.load(W, FloatLeftOffset);
      Emitter.stack(Op::FloatWiden, W);
      setContextMode(RoundTowardZero);
      Emitter.stack(Signed ? Op::FloatToSigned : Op::FloatToUnsigned,
                    Width::Word);
      setContextMode(0);
      Emitter.branch(Join);
      Emitter.label(Zero);
      Emitter.constant(Width::Word, 0);
      Emitter.label(Join);
      unsigned Bits = bitWidth(I.getType());
      if (Bits < 32)
        truncateWord();
      maskNarrow(Bits);
      break;
    }
    default:
      return unsupported(I, "unsupported floating-point cast");
    }
    storeValue(I);
    return Error::success();
  }

  void invertCondition() {
    Emitter.constant(Width::Short, 1);
    Emitter.stack(Op::Xor, Width::Short);
  }

  void compareWords(Op Operation, unsigned Left, unsigned Right) {
    Emitter.load(Width::Word, Right);
    Emitter.load(Width::Word, Left);
    Emitter.stack(Operation, Width::Word);
  }

  void compareWordImmediate(Op Operation, unsigned Slot, uint32_t Immediate) {
    Emitter.constant(Width::Word, Immediate);
    Emitter.load(Width::Word, Slot);
    Emitter.stack(Operation, Width::Word);
  }

  void floatIsNaN(unsigned At, Width W) {
    unsigned High = W == Width::Word ? At : At + 4;
    const uint32_t Infinity = W == Width::Word ? 0x7f800000U : 0x7ff00000U;
    Emitter.load(Width::Word, High);
    Emitter.constant(Width::Word, 0x7fffffff);
    Emitter.stack(Op::And, Width::Word);
    Emitter.store(Width::Word, ProductOffset);
    Emitter.load(Width::Word, ProductOffset);
    Emitter.constant(Width::Word, Infinity);
    Emitter.stack(Op::UnsignedLess, Width::Word);
    if (W == Width::Long) {
      compareWordImmediate(Op::Equal, ProductOffset, Infinity);
      compareWordImmediate(Op::NotEqual, At, 0);
      Emitter.stack(Op::And, Width::Short);
      Emitter.stack(Op::Or, Width::Short);
    }
  }

  void floatToSortKey(unsigned At, Width W) {
    unsigned High = W == Width::Word ? At : At + 4;
    constexpr uint32_t Sign = uint32_t{1} << 31;
    unsigned NonnegativeOrZero = NextLabel++;
    unsigned Join = NextLabel++;
    compareWordImmediate(Op::UnsignedLess, High, Sign);
    compareWordImmediate(Op::Equal, High, Sign);
    if (W == Width::Long) {
      compareWordImmediate(Op::Equal, At, 0);
      Emitter.stack(Op::And, Width::Short);
    }
    Emitter.stack(Op::Or, Width::Short);
    Emitter.store(Width::Byte, FloatTestOffset);
    Emitter.branchTrue(FloatTestOffset, NonnegativeOrZero);

    Emitter.load(Width::Word, High);
    Emitter.stack(Op::Not, Width::Word);
    Emitter.store(Width::Word, High);
    if (W == Width::Long) {
      Emitter.load(Width::Word, At);
      Emitter.stack(Op::Not, Width::Word);
      Emitter.store(Width::Word, At);
    }
    Emitter.branch(Join);

    Emitter.label(NonnegativeOrZero);
    Emitter.load(Width::Word, High);
    Emitter.constant(Width::Word, Sign);
    Emitter.stack(Op::Or, Width::Word);
    Emitter.store(Width::Word, High);
    Emitter.label(Join);
  }

  Error emitFloatCompare(const FCmpInst &I) {
    const Value *Left = I.getOperand(0);
    const Value *Right = I.getOperand(1);
    if (!isSupportedFloat(Left->getType()))
      return unsupported(I, "unsupported floating-point comparison operands");
    auto Predicate = I.getPredicate();
    if (Predicate == CmpInst::FCMP_FALSE || Predicate == CmpInst::FCMP_TRUE) {
      Emitter.constant(Width::Short, Predicate == CmpInst::FCMP_TRUE);
      storeValue(I);
      return Error::success();
    }
    if (Predicate == CmpInst::FCMP_OGT || Predicate == CmpInst::FCMP_OGE ||
        Predicate == CmpInst::FCMP_UGT || Predicate == CmpInst::FCMP_UGE) {
      Predicate = CmpInst::getSwappedPredicate(Predicate);
      std::swap(Left, Right);
    }
    Width W = stackWidth(*Left);
    if (Error E = emitValue(*Left, I))
      return E;
    Emitter.store(W, FloatLeftOffset);
    if (Error E = emitValue(*Right, I))
      return E;
    Emitter.store(W, FloatRightOffset);
    floatIsNaN(FloatLeftOffset, W);
    floatIsNaN(FloatRightOffset, W);
    Emitter.stack(Op::Or, Width::Short);
    if (Predicate == CmpInst::FCMP_ORD || Predicate == CmpInst::FCMP_UNO) {
      if (Predicate == CmpInst::FCMP_ORD)
        invertCondition();
      storeValue(I);
      return Error::success();
    }
    unsigned Unordered = NextLabel++;
    unsigned Join = NextLabel++;
    Emitter.store(Width::Byte, FloatTestOffset);
    Emitter.branchTrue(FloatTestOffset, Unordered);

    floatToSortKey(FloatLeftOffset, W);
    floatToSortKey(FloatRightOffset, W);
    unsigned LeftHigh =
        W == Width::Word ? FloatLeftOffset : FloatLeftOffset + 4;
    unsigned RightHigh =
        W == Width::Word ? FloatRightOffset : FloatRightOffset + 4;
    const bool Equal =
        Predicate == CmpInst::FCMP_OEQ || Predicate == CmpInst::FCMP_UEQ;
    const bool NotEqual =
        Predicate == CmpInst::FCMP_ONE || Predicate == CmpInst::FCMP_UNE;
    const bool OrEqual =
        Predicate == CmpInst::FCMP_OLE || Predicate == CmpInst::FCMP_ULE;
    if (Equal || NotEqual) {
      compareWords(Op::Equal, LeftHigh, RightHigh);
      if (W == Width::Long) {
        compareWords(Op::Equal, FloatLeftOffset, FloatRightOffset);
        Emitter.stack(Op::And, Width::Short);
      }
      if (NotEqual)
        invertCondition();
    } else {
      Op Compare = OrEqual ? Op::UnsignedLessEqual : Op::UnsignedLess;
      if (W == Width::Word) {
        compareWords(Compare, LeftHigh, RightHigh);
      } else {
        compareWords(Op::UnsignedLess, LeftHigh, RightHigh);
        compareWords(Op::Equal, LeftHigh, RightHigh);
        compareWords(Compare, FloatLeftOffset, FloatRightOffset);
        Emitter.stack(Op::And, Width::Short);
        Emitter.stack(Op::Or, Width::Short);
      }
    }
    Emitter.branch(Join);

    Emitter.label(Unordered);
    Emitter.constant(Width::Short, CmpInst::isUnordered(Predicate));
    Emitter.label(Join);
    storeValue(I);
    return Error::success();
  }

  Error emitBinary(const BinaryOperator &I) {
    if (I.getType()->isFloatingPointTy())
      return emitFloatBinary(I);
    Width W = stackWidth(I);
    unsigned Bits = bitWidth(I.getType());
    if (W == Width::Long)
      return unsupported(I, "unsupported i64 arithmetic");
    switch (I.getOpcode()) {
    case Instruction::Add:
    case Instruction::Sub:
    case Instruction::And:
    case Instruction::Or:
    case Instruction::Xor:
    case Instruction::Mul:
      break;
    case Instruction::SDiv:
      return emitDivision(I, Op::SignedDivide, true);
    case Instruction::UDiv:
      return emitDivision(I, Op::UnsignedDivide, false);
    case Instruction::SRem:
      return emitDivision(I, Op::SignedRemainder, true);
    case Instruction::URem:
      return emitDivision(I, Op::UnsignedRemainder, false);
    case Instruction::Shl:
    case Instruction::LShr:
    case Instruction::AShr:
      return emitShift(I);
    default:
      return unsupported(I, "unsupported integer operation");
    }

    if (Error E = emitValue(*I.getOperand(1), I))
      return E;

    if (I.getOpcode() == Instruction::Sub) {
      // Complement and add one to avoid checked negation overflow.
      Emitter.stack(Op::Not, W);
      Emitter.constant(W, 1);
      addWrapping(W);
    } else if (I.getOpcode() == Instruction::Mul && Bits <= 16) {
      Emitter.stack(Op::SignExtend, Width::Short);
    }

    if (Error E = emitValue(*I.getOperand(0), I))
      return E;

    switch (I.getOpcode()) {
    case Instruction::Add:
    case Instruction::Sub:
      addWrapping(W);
      maskNarrow(Bits);
      break;
    case Instruction::Mul:
      if (Bits == 32) {
        multiplyWord();
      } else {
        // The product of two signed 16-bit values fits in a signed word.
        Emitter.stack(Op::SignExtend, Width::Short);
        Emitter.stack(Op::SignedMultiply, Width::Word);
        truncateWord();
        maskNarrow(Bits);
      }
      break;
    case Instruction::And:
      Emitter.stack(Op::And, W);
      break;
    case Instruction::Or:
      Emitter.stack(Op::Or, W);
      break;
    case Instruction::Xor:
      Emitter.stack(Op::Xor, W);
      break;
    default:
      llvm_unreachable("validated binary opcode");
    }
    storeValue(I);
    return Error::success();
  }

  Error emitCompare(const ICmpInst &I) {
    const Value *Left = I.getOperand(0);
    const Value *Right = I.getOperand(1);
    if (!isSupportedInteger(Left->getType()) && !Left->getType()->isPointerTy())
      return unsupported(I, "unsupported comparison operands");

    CmpInst::Predicate Predicate = I.getPredicate();
    switch (Predicate) {
    case CmpInst::ICMP_UGT:
    case CmpInst::ICMP_UGE:
    case CmpInst::ICMP_SGT:
    case CmpInst::ICMP_SGE:
      std::swap(Left, Right);
      Predicate = CmpInst::getSwappedPredicate(Predicate);
      break;
    default:
      break;
    }

    Op Operation;
    switch (Predicate) {
    case CmpInst::ICMP_EQ:
      Operation = Op::Equal;
      break;
    case CmpInst::ICMP_NE:
      Operation = Op::NotEqual;
      break;
    case CmpInst::ICMP_ULT:
    case CmpInst::ICMP_SLT:
      Operation = Op::UnsignedLess;
      break;
    case CmpInst::ICMP_ULE:
    case CmpInst::ICMP_SLE:
      Operation = Op::UnsignedLessEqual;
      break;
    default:
      return unsupported(I, "unsupported integer predicate");
    }

    Width W = stackWidth(*Left);
    unsigned Bits = bitWidth(Left->getType());
    // Flip the LLVM sign bit to compare signed values as unsigned.
    for (const Value *V : {Right, Left}) {
      if (Error E = emitValue(*V, I))
        return E;
      if (CmpInst::isSigned(Predicate)) {
        Emitter.constant(W, uint32_t{1} << (Bits - 1));
        Emitter.stack(Op::Xor, W);
      }
    }
    Emitter.stack(Operation, W);
    storeValue(I);
    return Error::success();
  }

  Error emitCast(const CastInst &I) {
    const Value &Input = *I.getOperand(0);
    unsigned From = bitWidth(Input.getType());
    unsigned To = bitWidth(I.getType());
    if (!isSupportedScalar(Input.getType()))
      return unsupported(I, "unsupported cast operand");

    if (I.getOpcode() != Instruction::BitCast &&
        (I.getType()->isFloatingPointTy() ||
         Input.getType()->isFloatingPointTy()))
      return emitFloatCast(I);

    switch (I.getOpcode()) {
    case Instruction::Trunc:
    case Instruction::ZExt:
    case Instruction::SExt:
    case Instruction::PtrToInt:
    case Instruction::IntToPtr:
    case Instruction::BitCast:
      break;
    default:
      return unsupported(I, "unsupported cast");
    }

    if (Error E = emitValue(Input, I))
      return E;
    if (To < From) {
      if (From == 64)
        truncateLong();
      if (From >= 32 && To < 32)
        truncateWord();
      maskNarrow(To);
    } else if (To > From) {
      unsigned Destination = std::min(To, 32U);
      if (I.getOpcode() != Instruction::SExt) {
        if (From < 32 && Destination == 32)
          Emitter.stack(Op::ZeroExtend, Width::Short);
      } else if (From < 32) {
        signExtendOnStack(From, Destination == 32 ? 32 : 16);
        maskNarrow(To);
      }
      if (To == 64) {
        if (I.getOpcode() == Instruction::SExt) {
          Emitter.duplicate(Width::Word);
          Emitter.constant(Width::Word, uint32_t{1} << 31);
          Emitter.stack(Op::And, Width::Word);
          Emitter.constant(Width::Word, 0);
          Emitter.stack(Op::NotEqual, Width::Word);
          Emitter.stack(Op::ZeroExtend, Width::Short);
          Emitter.stack(Op::Not, Width::Word);
          Emitter.constant(Width::Word, 1);
          addWrapping(Width::Word);
        } else {
          Emitter.constant(Width::Word, 0);
        }
      }
    }
    storeValue(I);
    return Error::success();
  }

  Error branchTrue(const Value &Condition, unsigned Target,
                   const Instruction &I) {
    if (auto *C = dyn_cast<ConstantInt>(&Condition)) {
      if (C->isOne())
        Emitter.branch(Target);
    } else {
      auto Slot = Slots.find(&Condition);
      if (Slot == Slots.end())
        return unsupported(I, "expected an SSA i1 or i1 constant");
      if (Current->Framed)
        Emitter.branchTrueIndirect(FramePointerOffset, Slot->second, Target);
      else
        Emitter.branchTrue(Slot->second, Target);
    }
    return Error::success();
  }

  Error emitSelect(const SelectInst &I) {
    unsigned TrueArm = NextLabel++;
    unsigned Join = NextLabel++;
    if (Error E = branchTrue(*I.getCondition(), TrueArm, I))
      return E;
    if (Error E = emitValue(*I.getFalseValue(), I))
      return E;
    storeValue(I);
    Emitter.branch(Join);

    Emitter.label(TrueArm);
    if (Error E = emitValue(*I.getTrueValue(), I))
      return E;
    storeValue(I);
    Emitter.label(Join);
    return Error::success();
  }

  Error emitEdge(const BasicBlock &From, const BasicBlock &To) {
    DenseMap<const PHINode *, const Value *> Copies;
    DenseMap<const Value *, unsigned> Readers;
    for (const PHINode &Phi : To.phis()) {
      const Value *Input = Phi.getIncomingValueForBlock(&From);
      if (Input != &Phi) {
        Copies.try_emplace(&Phi, Input);
        ++Readers[Input];
      }
    }

    SmallVector<const PHINode *> Ready;
    for (const PHINode &Phi : To.phis())
      if (Copies.contains(&Phi) && !Readers.lookup(&Phi))
        Ready.push_back(&Phi);
    while (!Ready.empty()) {
      const PHINode *Phi = Ready.pop_back_val();
      const Value *Input = Copies.lookup(Phi);
      if (Error E = emitValue(*Input, *Phi))
        return E;
      storeValue(*Phi);
      Copies.erase(Phi);
      if (!--Readers[Input])
        if (auto *Other = dyn_cast<PHINode>(Input);
            Other && Copies.contains(Other))
          Ready.push_back(Other);
    }

    // Each remaining cycle needs one saved value on the operand stack.
    for (const PHINode &First : To.phis()) {
      if (!Copies.contains(&First))
        continue;
      if (Error E = emitValue(First, First))
        return E;
      const PHINode *Phi = &First;
      do {
        auto *Next = cast<PHINode>(Copies.lookup(Phi));
        Copies.erase(Phi);
        if (Next != &First)
          if (Error E = emitValue(*Next, *Phi))
            return E;
        storeValue(*Phi);
        Phi = Next;
      } while (Phi != &First);
    }
    Emitter.branch(Labels.lookup(&To));
    return Error::success();
  }

  Error emitBranch(const BranchInst &I) {
    const BasicBlock &From = *I.getParent();
    if (I.isUnconditional())
      return emitEdge(From, *I.getSuccessor(0));

    unsigned TrueEdge = NextLabel++;
    if (Error E = branchTrue(*I.getCondition(), TrueEdge, I))
      return E;
    if (Error E = emitEdge(From, *I.getSuccessor(1)))
      return E;
    Emitter.label(TrueEdge);
    return emitEdge(From, *I.getSuccessor(0));
  }

  void finishMain(Type *Ty) {
    if (!Ty->isVoidTy()) {
      Emitter.load(stackWidth(bitWidth(Ty)), ReturnValueOffset);
      Emitter.store(memoryWidth(Ty), ResultOffset);
    }
    Emitter.breakpoint();
  }

  Error emitReturn(const ReturnInst &I) {
    if (const Value *V = I.getReturnValue()) {
      if (Error E = emitValue(*V, I))
        return E;
      if (Current->Framed)
        Emitter.store(stackWidth(*V), ReturnValueOffset);
      else
        Emitter.store(memoryWidth(V->getType()), ResultOffset);
    }
    if (!Current->Framed) {
      Emitter.breakpoint();
      return Error::success();
    }
    if (Current->Continuations.size() > 1) {
      Emitter.loadIndirect(Width::Short, FramePointerOffset, ReturnIndexField);
      Emitter.store(Width::Short, ReturnIndexOffset);
    }
    if (UsesDynamicStack) {
      Emitter.load(Width::Short, FramePointerOffset);
      Emitter.store(Width::Short, DynamicTopOffset);
    }
    Emitter.loadIndirect(Width::Short, FramePointerOffset, ParentField);
    Emitter.store(Width::Short, FramePointerOffset);
    Emitter.branch(Current->ReturnDispatcher);
    return Error::success();
  }

  void emitReturnDispatcher(const FunctionLayout &Frame) {
    Emitter.label(Frame.ReturnDispatcher);
    const auto &Continuations = Frame.Continuations;
    assert(!Continuations.empty() && "every function has a continuation");
    for (unsigned Index = 0; Index + 1 < Continuations.size(); ++Index) {
      Emitter.constant(Width::Short, Index);
      Emitter.load(Width::Short, ReturnIndexOffset);
      Emitter.stack(Op::Equal, Width::Short);
      Emitter.store(Width::Byte, ReturnTestOffset);
      Emitter.branchTrue(ReturnTestOffset, Continuations[Index]);
    }
    Emitter.branch(Continuations.back());
  }

  Error emitAtomicLock(const CallInst &I, bool Acquire) {
    if (!I.getType()->isVoidTy() || !I.arg_empty() || I.hasOperandBundles())
      return unsupported(I, "invalid GDP atomic lock intrinsic signature");
    constexpr unsigned SharedLockSelector = 40 * 4;
    Emitter.requireNativeAtomics();
    unsigned Retry = NextLabel++;
    if (Acquire)
      Emitter.label(Retry);
    Emitter.constant(Width::Short, 0);
    Emitter.constant(Width::Short, SharedLockSelector);
    Emitter.stack(Acquire ? Op::LockObject : Op::UnlockObject, Width::Short);
    if (Acquire) {
      unsigned Acquired = NextLabel++;
      Emitter.store(Width::Byte, AtomicTestOffset);
      Emitter.branchTrue(AtomicTestOffset, Acquired);
      Emitter.branch(Retry);
      Emitter.label(Acquired);
    }
    return Error::success();
  }

  Error emitStorageAccess(const CallInst &I, bool Load, bool Shared) {
    constexpr unsigned SharedSlot = 41;
    unsigned OffsetArg = Shared ? 0U : 1U;
    unsigned ValueArg = OffsetArg + 1;
    if (I.arg_size() != ValueArg + (Load ? 0U : 1U) ||
        (!Shared && !I.getArgOperand(0)->getType()->isIntegerTy(16)) ||
        !I.getArgOperand(OffsetArg)->getType()->isIntegerTy(16) ||
        (Load && !I.getType()->isIntegerTy(32)) ||
        (!Load && (!I.getType()->isVoidTy() ||
                   !I.getArgOperand(ValueArg)->getType()->isIntegerTy(32))))
      return unsupported(I, "invalid GDP storage intrinsic signature");

    if (Shared) {
      Emitter.requireNativeIPC(42);
      Emitter.constant(Width::Short, SharedSlot * 4);
    } else {
      Emitter.requireNativeStorage();
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.constant(Width::Short, 4);
      Emitter.stack(Op::UnsignedMultiply, Width::Short);
    }
    if (Error E = emitValue(*I.getArgOperand(OffsetArg), I))
      return E;
    if (!Load)
      if (Error E = emitValue(*I.getArgOperand(ValueArg), I))
        return E;
    Emitter.moveStackAddress(Load, Width::Word);
    if (Load)
      storeValue(I);
    return Error::success();
  }

  Error emitStorageCall(const CallInst &I, const Function &Callee) {
    auto Name = Callee.getName();
    if (Callee.isVarArg() || I.hasOperandBundles())
      return unsupported(I, "invalid GDP storage intrinsic signature");
    if (Name == "adapx_sto_load" || Name == "adapx_sto_store")
      return emitStorageAccess(I, Name == "adapx_sto_load", false);
    if (Name == "adapx_shared_load" || Name == "adapx_shared_store")
      return emitStorageAccess(I, Name == "adapx_shared_load", true);

    Op Kind;
    SmallVector<unsigned, 3> Bits;
    if (Name == "adapx_sto_create") {
      Kind = Op::CreateObject;
      Bits = {16, 16, 32};
    } else if (Name == "adapx_sto_create_typed") {
      Kind = Op::CreateTypedObject;
      Bits = {16, 32, 32};
    } else if (Name == "adapx_sto_null") {
      Kind = Op::NullAccessDescriptor;
      Bits = {16};
    } else {
      return unsupported(I, "unsupported GDP storage intrinsic");
    }

    if (!I.getType()->isVoidTy() || I.arg_size() != Bits.size())
      return unsupported(I, "invalid GDP storage intrinsic signature");
    Emitter.requireNativeStorage();
    for (unsigned Index = static_cast<unsigned>(Bits.size()); Index != 0;
         --Index) {
      const Value &Value = *I.getArgOperand(Index - 1);
      if (!Value.getType()->isIntegerTy(Bits[Index - 1]))
        return unsupported(I, "invalid GDP storage intrinsic argument");
      if (Error E = emitValue(Value, I))
        return E;
    }
    Emitter.stack(Kind, Width::Short);
    return Error::success();
  }

  Error emitContextCall(const CallInst &I, const Function &Callee) {
    const bool Restrict = Callee.getName() == "adapx_restrict_ad";
    if (!I.getType()->isVoidTy() || I.arg_size() != 2 || Callee.isVarArg() ||
        I.hasOperandBundles() ||
        !I.getArgOperand(0)->getType()->isIntegerTy(Restrict ? 32 : 16) ||
        !I.getArgOperand(1)->getType()->isIntegerTy(16))
      return unsupported(I, "invalid GDP context intrinsic signature");

    Emitter.requireNativeIPC(
        Callee.getName() == "adapx_enter_module_environment" ? 76 : 51);
    if (Error E = emitValue(*I.getArgOperand(1), I))
      return E;
    if (Restrict || Callee.getName() == "adapx_copy_ad") {
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.stack(Restrict ? Op::RestrictRights : Op::CopyAccessDescriptor,
                    Restrict ? Width::Word : Width::Short);
    } else {
      constexpr Op Environments[] = {
          Op::EnterEnvironment1, Op::EnterEnvironment2, Op::EnterEnvironment3};
      const auto *Number = dyn_cast<ConstantInt>(I.getArgOperand(0));
      unsigned Env = Number ? static_cast<unsigned>(Number->getZExtValue()) : 0;
      if (Env < 1 || Env > 3)
        return unsupported(I, "expected a constant GDP environment in 1..3");
      Emitter.stack(Environments[Env - 1], Width::Short);
    }
    return Error::success();
  }

  Error emitProcessCall(const CallInst &I, const Function &Callee) {
    if (Callee.getName() == "adapx_read_scheduler_clock") {
      if (I.arg_size() != 1 || !I.getType()->isIntegerTy(32) ||
          !I.getArgOperand(0)->getType()->isIntegerTy(16))
        return unsupported(I, "invalid GDP scheduler clock intrinsic");
      Emitter.requireNativeIPC();
      Emitter.constant(Width::Short, 15 * 4);
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.moveStackAddress(true, Width::Word);
      storeValue(I);
      return Error::success();
    }
    if (Callee.getName() == "adapx_task_set_priority") {
      if (I.arg_size() != 2 || !I.getType()->isVoidTy() ||
          !I.getArgOperand(0)->getType()->isIntegerTy(16) ||
          !I.getArgOperand(1)->getType()->isIntegerTy(32))
        return unsupported(I, "invalid GDP task priority intrinsic");
      Emitter.requireNativeIPC(TaskCapacity ? 76 + TaskCapacity : 40);
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.constant(Width::Short, 4);
      Emitter.stack(Op::UnsignedMultiply, Width::Short);
      Emitter.constant(Width::Short, (TaskCapacity ? 75 : 37) * 4);
      Emitter.stack(Op::Add, Width::Short);
      Emitter.constant(Width::Short, 0);
      if (Error E = emitValue(*I.getArgOperand(1), I))
        return E;
      Emitter.moveStackAddress(false, Width::Word);
      return Error::success();
    }
    constexpr unsigned ProcessRoleSlot = 19;
    constexpr unsigned ReceivedMessageSlot = 13;
    if (Callee.getName() == "adapx_write_message_word") {
      constexpr unsigned OutgoingMessageSlot = 22;
      if (!I.getType()->isVoidTy() || I.arg_size() != 1 || Callee.isVarArg() ||
          I.hasOperandBundles() ||
          !I.getArgOperand(0)->getType()->isIntegerTy(32))
        return unsupported(I, "invalid GDP intrinsic signature");
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.requireNativeIPC();
      Emitter.storeContextWord(OutgoingMessageSlot);
      return Error::success();
    }
    if (Callee.getName() == "adapx_process_role" ||
        Callee.getName() == "adapx_received_word") {
      if (!I.getType()->isIntegerTy(32) || !I.arg_empty() ||
          Callee.isVarArg() || I.hasOperandBundles())
        return unsupported(I, "invalid GDP intrinsic signature");
      Emitter.requireNativeIPC();
      unsigned Slot = Callee.getName() == "adapx_process_role"
                          ? ProcessRoleSlot
                          : ReceivedMessageSlot;
      Emitter.loadContextWord(Slot);
      storeValue(I);
      return Error::success();
    }
    if (Callee.getName() == "adapx_install_diagnostic") {
      if (!I.arg_empty() || !I.getType()->isVoidTy() || Callee.isVarArg() ||
          I.hasOperandBundles())
        return unsupported(I, "invalid GDP diagnostic capability request");
      Emitter.requireNativeIPC(77);
      return Error::success();
    }
    if (Callee.getName() == "adapx_resume_normal_dispatch") {
      if (!I.arg_empty() || !I.getType()->isIntegerTy(8) || Callee.isVarArg() ||
          I.hasOperandBundles())
        return unsupported(I, "invalid GDP dispatch recovery signature");
      Emitter.requireNativeIPC(22);
      Emitter.constant(Width::Short, 11);
      Emitter.constant(Width::Short, 21 * 4);
      Emitter.stack(Op::SendToProcessor, Width::Short);
      storeValue(I);
      return Error::success();
    }
    static constexpr struct {
      StringLiteral Name;
      Op Operation;
      unsigned Arity;
      unsigned ResultBits;
    } Operations[] = {
        {"adapx_read_process_clock", Op::ReadProcessClock, 0, 32},
        {"adapx_delay_process", Op::DelayProcess, 1, 0},
        {"adapx_send_process", Op::SendProcess, 1, 0},
        {"adapx_receive", Op::Receive, 1, 0},
        {"adapx_conditional_send", Op::ConditionalSend, 2, 8},
        {"adapx_conditional_receive", Op::ConditionalReceive, 1, 8},
    };
    for (const auto &Target : Operations) {
      if (Callee.getName() != Target.Name)
        continue;
      bool ValidResult = Target.ResultBits == 0
                             ? I.getType()->isVoidTy()
                             : I.getType()->isIntegerTy(Target.ResultBits);
      if (Target.ResultBits == 8 && I.getType()->isIntegerTy(1))
        ValidResult = true;
      if (!ValidResult || Callee.isVarArg() || I.hasOperandBundles() ||
          I.arg_size() != Target.Arity)
        return unsupported(I, "invalid GDP intrinsic signature");
      for (unsigned Index = Target.Arity; Index != 0; --Index) {
        const Value &Arg = *I.getArgOperand(Index - 1);
        if (!Arg.getType()->isIntegerTy(16))
          return unsupported(I, "expected an i16 GDP intrinsic argument");
        if (Error E = emitValue(Arg, I))
          return E;
      }
      if (Target.Operation != Op::ReadProcessClock)
        Emitter.requireNativeIPC();
      Emitter.stack(Target.Operation,
                    Target.ResultBits == 32 ? Width::Word : Width::Short);
      if (Target.ResultBits != 0)
        storeValue(I);
      return Error::success();
    }
    return unsupported(I, "unsupported external call");
  }

  Error emitFloatBits(const CallInst &I, bool Extract) {
    Type *Ty =
        Extract && I.arg_size() ? I.getArgOperand(0)->getType() : I.getType();
    unsigned Bits = bitWidth(Ty);
    if (!Ty->isFloatingPointTy() || Bits < 64)
      return unsupported(I, "invalid floating-point word type");
    if (Extract) {
      if (I.arg_size() != 2 || !I.getType()->isIntegerTy(32))
        return unsupported(I, "invalid floating-point word extraction");
      auto *Index = dyn_cast<ConstantInt>(I.getArgOperand(1));
      if (!Index || !Index->getType()->isIntegerTy(32) ||
          Index->getZExtValue() >= (Bits + 31) / 32)
        return unsupported(I, "invalid floating-point word number");
      unsigned Position = static_cast<unsigned>(Index->getZExtValue()) * 32;
      const Value &Value = *I.getArgOperand(0);
      if (auto *C = dyn_cast<Constant>(&Value)) {
        auto Raw = constantBits(*C);
        if (!Raw)
          return unsupported(I, "invalid floating-point constant");
        Emitter.constant(Width::Word,
                         Raw->extractBitsAsZExtValue(
                             std::min(32U, Bits - Position), Position));
      } else {
        auto Slot = Slots.find(&Value);
        if (Slot == Slots.end())
          return unsupported(I, "expected a stored floating-point value");
        bool Partial = Bits - Position < 32;
        loadSlot(Partial ? Width::Short : Width::Word,
                 Slot->second + Position / 8);
        if (Partial)
          Emitter.stack(Op::ZeroExtend, Width::Short);
      }
    } else {
      if (I.arg_size() != (Bits + 31) / 32)
        return unsupported(I, "invalid floating-point word count");
      for (Value *Word : I.args()) {
        if (!Word->getType()->isIntegerTy(32))
          return unsupported(I, "invalid floating-point word argument");
        if (Error E = emitValue(*Word, I))
          return E;
      }
      if (Bits % 32)
        truncateWord();
    }
    storeValue(I);
    return Error::success();
  }

  Error emitNonlocalCall(const CallInst &I, StringRef Name) {
    if (Name == JumpFrame && I.arg_empty() && I.getType()->isIntegerTy(32)) {
      Emitter.load(Width::Short, FramePointerOffset);
      Emitter.stack(Op::ZeroExtend, Width::Short);
      storeValue(I);
      return Error::success();
    }
    if (Name == JumpResume && I.arg_size() == 1 &&
        I.getType()->isIntegerTy(32)) {
      const auto *Tag = dyn_cast<ConstantInt>(I.getArgOperand(0));
      if (!Tag || !Tag->getType()->isIntegerTy(32))
        return unsupported(I, "invalid nonlocal continuation tag");
      unsigned Site = static_cast<unsigned>(Tag->getZExtValue());
      auto [Entry, Inserted] = JumpSites.try_emplace(Site, NextLabel);
      if (!Inserted)
        return unsupported(I, "duplicate nonlocal continuation tag");
      ++NextLabel;
      Emitter.constant(Width::Word, 0);
      Emitter.store(Width::Word, JumpResultOffset);
      Emitter.label(Entry->second);
      Emitter.load(Width::Word, JumpResultOffset);
      storeValue(I);
      return Error::success();
    }
    if (Name == JumpTransfer && I.arg_size() == 4 && I.getType()->isVoidTy() &&
        llvm::all_of(I.args(), [](const Use &Arg) {
          return Arg->getType()->isIntegerTy(32);
        })) {
      if (!JumpDispatcher)
        JumpDispatcher = NextLabel++;
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      Emitter.store(Width::Word, JumpTargetOffset);
      if (Error E = emitValue(*I.getArgOperand(3), I))
        return E;
      Emitter.store(Width::Word, JumpResultOffset);
      if (Error E = emitValue(*I.getArgOperand(2), I))
        return E;
      truncateWord();
      Emitter.store(Width::Short, DynamicTopOffset);
      if (Error E = emitValue(*I.getArgOperand(1), I))
        return E;
      truncateWord();
      Emitter.store(Width::Short, FramePointerOffset);
      Emitter.branch(*JumpDispatcher);
      return Error::success();
    }
    return unsupported(I, "invalid nonlocal jump operation");
  }

  void emitJumpDispatcher() {
    Emitter.label(*JumpDispatcher);
    for (auto [Site, Target] : JumpSites) {
      compareWordImmediate(Op::Equal, JumpTargetOffset, Site);
      Emitter.store(Width::Byte, ReturnTestOffset);
      Emitter.branchTrue(ReturnTestOffset, Target);
    }
    Emitter.breakpoint();
  }

  Error emitCall(const CallInst &I) {
    const Function *Callee = I.getCalledFunction();
    if (Callee && Callee->isDeclaration()) {
      if (Callee->getName().starts_with("__adapx.jump."))
        return emitNonlocalCall(I, Callee->getName());
      if (Callee->getName().starts_with("__adapx.float.extract."))
        return emitFloatBits(I, true);
      if (Callee->getName().starts_with("__adapx.float.pack."))
        return emitFloatBits(I, false);
    }
    if (Callee && Callee->getName() == "__adapx.heap.near.base" &&
        I.arg_empty() && I.getType()->isIntegerTy(32)) {
      Emitter.constant(Width::Word, StaticStackEnd);
      storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.heap.near.end" &&
        I.arg_empty() && I.getType()->isIntegerTy(32)) {
      Emitter.constant(Width::Word, LocalDataSize);
      storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.heap.far.base" &&
        I.arg_empty() && I.getType()->isIntegerTy(32)) {
      Emitter.constant(Width::Word, farHeapBase(*I.getModule()));
      storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.compiler.barrier" &&
        I.arg_empty() && I.getType()->isVoidTy())
      return Error::success();
    if (Callee && Callee->getName().starts_with("__adapx.bank.")) {
      StringRef Name =
          Callee->getName().drop_front(StringRef("__adapx.bank.").size());
      bool Read = Name.consume_front("read");
      if (!Read && !Name.consume_front("write"))
        return unsupported(I, "unknown bank access");
      unsigned Bits;
      if (Name.getAsInteger(10, Bits) ||
          (Bits != 8 && Bits != 16 && Bits != 32) ||
          I.arg_size() != (Read ? 2U : 3U) ||
          !I.getArgOperand(0)->getType()->isIntegerTy(16) ||
          !I.getArgOperand(1)->getType()->isIntegerTy(16) ||
          (Read ? !I.getType()->isIntegerTy(Bits)
                : !I.getType()->isVoidTy() ||
                      !I.getArgOperand(2)->getType()->isIntegerTy(Bits)))
        return unsupported(I, "invalid bank access signature");
      for (Value *Arg : I.args())
        if (Error E = emitValue(*Arg, I))
          return E;
      Emitter.moveStackAddress(Read, static_cast<Width>(Bits));
      if (Read)
        storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.heap.limit" && I.arg_empty() &&
        I.getType()->isIntegerTy(32)) {
      if (HeapFloor)
        Emitter.load(Width::Word, Addresses.lookup(HeapFloor));
      else
        Emitter.constant(Width::Word, GDPEmitter::DataBytes);
      storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.stack.get" && I.arg_empty() &&
        I.getType()->isIntegerTy(32)) {
      Emitter.load(Width::Short, DynamicTopOffset);
      Emitter.stack(Op::ZeroExtend, Width::Short);
      storeValue(I);
      return Error::success();
    }
    if (Callee && Callee->getName() == "__adapx.stack.set" &&
        I.arg_size() == 1 && I.getArgOperand(0)->getType()->isIntegerTy(32)) {
      if (Error E = emitValue(*I.getArgOperand(0), I))
        return E;
      truncateWord();
      Emitter.store(Width::Short, DynamicTopOffset);
      return Error::success();
    }
    if (Callee && Callee->isDeclaration()) {
      if (Callee->getName() == "_Exit" || Callee->getName() == "_exit") {
        if (I.arg_size() != 1 ||
            !I.getArgOperand(0)->getType()->isIntegerTy(32))
          return unsupported(I, "invalid exit status");
        if (Error E = emitValue(*I.getArgOperand(0), I))
          return E;
        Emitter.store(Width::Word, ResultOffset);
        Emitter.breakpoint();
        return Error::success();
      }
      if (Callee->getName() == "adapx_copy_ad" ||
          Callee->getName() == "adapx_restrict_ad" ||
          Callee->getName() == "adapx_enter_environment" ||
          Callee->getName() == "adapx_enter_module_environment")
        return emitContextCall(I, *Callee);
      if (Callee->getName() == AcquireAtomicLock ||
          Callee->getName() == ReleaseAtomicLock)
        return emitAtomicLock(I, Callee->getName() == AcquireAtomicLock);
      if (Callee->getName().starts_with("adapx_sto_") ||
          Callee->getName().starts_with("adapx_shared_"))
        return emitStorageCall(I, *Callee);
      return emitProcessCall(I, *Callee);
    }
    auto Call = Calls.find(&I);
    if (!Callee || Call == Calls.end())
      return unsupported(I, "unsupported external or indirect call");
    const FunctionLayout &Destination = Frames.find(Callee)->second;
    if (UsesDynamicStack) {
      Emitter.load(Width::Short, DynamicTopOffset);
    } else if (Current->Framed) {
      Emitter.load(Width::Short, FramePointerOffset);
      Emitter.constant(Width::Short, Current->Size);
      Emitter.stack(Op::Add, Width::Short);
    } else {
      Emitter.constant(Width::Short, FrameStart);
    }
    Emitter.store(Width::Short, ChildPointerOffset);
    if (UsesDynamicStack) {
      unsigned Room = NextLabel++;
      if (HeapFloor) {
        Emitter.load(Width::Word, Addresses.lookup(HeapFloor));
        Emitter.load(Width::Short, ChildPointerOffset);
        Emitter.stack(Op::ZeroExtend, Width::Short);
        Emitter.constant(Width::Word, Destination.Size);
        Emitter.stack(Op::Add, Width::Word);
        Emitter.stack(Op::UnsignedLessEqual, Width::Word);
      } else {
        Emitter.constant(Width::Short, StorageLimit - Destination.Size);
        Emitter.load(Width::Short, ChildPointerOffset);
        Emitter.stack(Op::UnsignedLessEqual, Width::Short);
      }
      Emitter.store(Width::Byte, ReturnTestOffset);
      Emitter.branchTrue(ReturnTestOffset, Room);
      Emitter.constant(Width::Short, 0);
      Emitter.constant(Width::Short, 0);
      Emitter.stack(Op::UnsignedDivide, Width::Short);
      Emitter.label(Room);
      Emitter.load(Width::Short, ChildPointerOffset);
      Emitter.constant(Width::Short, Destination.Size);
      Emitter.stack(Op::Add, Width::Short);
      Emitter.store(Width::Short, DynamicTopOffset);
    }
    Emitter.load(Width::Short, FramePointerOffset);
    Emitter.storeIndirect(Width::Short, ChildPointerOffset, ParentField);
    if (Destination.Continuations.size() > 1) {
      Emitter.constant(Width::Short, Call->second.ReturnIndex);
      Emitter.storeIndirect(Width::Short, ChildPointerOffset, ReturnIndexField);
    }
    for (const Argument &Arg : Callee->args()) {
      if (Error E = emitValue(*I.getArgOperand(Arg.getArgNo()), I))
        return E;
      Emitter.storeIndirect(stackWidth(Arg), ChildPointerOffset,
                            Slots.lookup(&Arg));
    }
    Emitter.load(Width::Short, ChildPointerOffset);
    Emitter.store(Width::Short, FramePointerOffset);
    Emitter.branch(Labels.lookup(&Callee->getEntryBlock()));

    Emitter.label(Call->second.Continuation);
    if (!I.getType()->isVoidTy()) {
      Emitter.load(stackWidth(I), ReturnValueOffset);
      storeValue(I);
    }
    return Error::success();
  }

  Error emitGEP(const GetElementPtrInst &I) {
    unsigned IndexBits = Layout.getIndexTypeSizeInBits(I.getType());
    APInt ConstantOffset(IndexBits, 0);
    SmallMapVector<Value *, APInt, 4> Scales;
    if (!I.collectOffset(Layout, IndexBits, Scales, ConstantOffset))
      return unsupported(I, "unsupported getelementptr layout");
    if (auto At = address(I)) {
      Emitter.constant(Width::Word, *At);
      storeValue(I);
      return Error::success();
    }
    if (Error E = emitValue(*I.getPointerOperand(), I))
      return E;
    unsigned Offset =
        static_cast<unsigned>(ConstantOffset.sextOrTrunc(32).getZExtValue());
    if (Offset) {
      Emitter.constant(Width::Word, Offset);
      addWrapping(Width::Word);
    }
    for (const auto &Term : Scales) {
      const Value &Index = *Term.first;
      if (!isSupportedInteger(Index.getType()) &&
          !Index.getType()->isIntegerTy(64))
        return unsupported(I, "unsupported getelementptr index type");
      if (Error E = emitValue(Index, I))
        return E;
      unsigned Bits = bitWidth(Index.getType());
      if (Bits < 32)
        signExtendOnStack(Bits, 32);
      else if (Bits == 64)
        truncateLong();
      uint32_t Scale =
          static_cast<uint32_t>(Term.second.sextOrTrunc(32).getZExtValue());
      if (isPowerOf2_32(Scale)) {
        for (unsigned Bit = 1; Scale > Bit; Bit <<= 1) {
          Emitter.duplicate(Width::Word);
          addWrapping(Width::Word);
        }
      } else {
        Emitter.constant(Width::Word, Scale);
        multiplyWord();
      }
      addWrapping(Width::Word);
    }
    storeValue(I);
    return Error::success();
  }

  Error emitDynamicByte(const Instruction &I, unsigned Indirect,
                        const Value *Stored) {
    unsigned Device = NextLabel++;
    unsigned Join = NextLabel++;
    Emitter.constant(Width::Word, 0U - SerialBase);
    Emitter.load(Width::Word, Indirect);
    addWrapping(Width::Word);
    Emitter.store(Width::Word, DevicePointerOffset);
    Emitter.constant(Width::Word, SerialSize);
    Emitter.load(Width::Word, DevicePointerOffset);
    Emitter.stack(Op::UnsignedLess, Width::Word);
    Emitter.store(Width::Byte, DeviceTestOffset);
    if (Stored)
      if (Error E = emitValue(*Stored, I))
        return E;
    Emitter.branchTrue(DeviceTestOffset, Device);
    if (Stored)
      Emitter.storeIndirect(Width::Byte, Indirect);
    else
      Emitter.loadIndirect(Width::Byte, Indirect);
    Emitter.branch(Join);

    Emitter.label(Device);
    if (Stored)
      Emitter.storeDeviceByteIndirect(DevicePointerOffset);
    else
      Emitter.loadDeviceByteIndirect(DevicePointerOffset);
    Emitter.label(Join);
    if (!Stored)
      storeValue(I);
    return Error::success();
  }

  Expected<unsigned> emitPointerSlot(const Value &Pointer,
                                     const Instruction &I) {
    auto Slot = Slots.find(&Pointer);
    if (!Current->Framed && Slot != Slots.end())
      return Slot->second;
    if (Error E = emitValue(Pointer, I))
      return E;
    Emitter.store(Width::Word, PointerOffset);
    return PointerOffset;
  }

  Error emitAtomicRMW(const AtomicRMWInst &I) {
    auto Kind = I.getOperation();
    Type *Ty = I.getType();
    if (!isSupportedScalar(Ty))
      return unsupported(I, "unsupported atomic read-modify-write type");
    Width W = memoryWidth(Ty);
    if ((W != Width::Short && W != Width::Word) ||
        Layout.getTypeStoreSize(Ty).getFixedValue() > 4)
      return unsupported(
          I, "native atomic read-modify-write requires 16 or 32 bits");

    const Value &Pointer = *I.getPointerOperand();
    auto At = address(Pointer);
    unsigned Offset;
    if (At) {
      Offset = *At;
    } else {
      auto Indirect = emitPointerSlot(Pointer, I);
      if (!Indirect)
        return Indirect.takeError();
      Offset = *Indirect;
    }
    unsigned Bits = static_cast<unsigned>(W);
    const Value &Operand = *I.getValOperand();
    switch (Kind) {
    case AtomicRMWInst::Add:
    case AtomicRMWInst::Sub:
      if (Error E = emitValue(Operand, I))
        return E;
      if (Kind == AtomicRMWInst::Sub) {
        Emitter.stack(Op::Not, W);
        Emitter.constant(W, 1);
        addWrapping(W);
      }
      Emitter.atomicAdd(W, Offset, !At);
      break;
    case AtomicRMWInst::Xchg:
      if (Error E = emitValue(Operand, I))
        return E;
      Emitter.constant(Width::Short, (Bits - 1) << 8);
      Emitter.atomicInsert(W, Offset, !At);
      break;
    case AtomicRMWInst::And:
    case AtomicRMWInst::Or: {
      const auto *Mask = dyn_cast<ConstantInt>(&Operand);
      if (!Mask)
        return unsupported(I,
                           "GDP atomic bit updates require a constant field");
      uint32_t Changed = static_cast<uint32_t>(Mask->getZExtValue());
      if (Kind == AtomicRMWInst::And)
        Changed ^= lowMask(Bits);
      if (!Changed) {
        Emitter.constant(W, 0);
        Emitter.atomicAdd(W, Offset, !At);
        break;
      }
      unsigned Start = static_cast<unsigned>(llvm::countr_zero(Changed));
      uint32_t Field = Changed >> Start;
      unsigned Length = static_cast<unsigned>(llvm::bit_width(Field));
      if (Field != lowMask(Length))
        return unsupported(I,
                           "GDP atomic bit updates require a contiguous field");
      Emitter.constant(W, Kind == AtomicRMWInst::And ? 0U : Field);
      Emitter.constant(Width::Short, ((Length - 1) << 8) | Start);
      Emitter.atomicInsert(W, Offset, !At);
      break;
    }
    default:
      return unsupported(I, "unsupported atomic read-modify-write operation");
    }
    storeValue(I);
    return Error::success();
  }

  Error emitMemory(const Instruction &I, const Value &Pointer,
                   const Value *Stored) {
    Type *Ty = Stored ? Stored->getType() : I.getType();
    if (!isSupportedScalar(Ty))
      return unsupported(I, "unsupported memory value type");
    auto At = address(Pointer);
    const bool Volatile = Stored ? cast<StoreInst>(I).isVolatile()
                                 : cast<LoadInst>(I).isVolatile();
    if (At && *At >= SerialBase && *At < SerialBase + SerialSize) {
      if (!Ty->isIntegerTy(8) || !Volatile)
        return unsupported(I, "serial registers require volatile i8 access");
      if (Stored) {
        if (Error E = emitValue(*Stored, I))
          return E;
        Emitter.storeDeviceByte(*At - SerialBase);
      } else {
        Emitter.loadDeviceByte(*At - SerialBase);
        storeValue(I);
      }
      return Error::success();
    }
    unsigned Indirect = 0;
    if (!At) {
      auto Slot = emitPointerSlot(Pointer, I);
      if (!Slot)
        return Slot.takeError();
      Indirect = *Slot;
    }

    if (!At && Volatile && Ty->isIntegerTy(8) &&
        !isa<AllocaInst, GlobalVariable>(getUnderlyingObject(&Pointer)))
      return emitDynamicByte(I, Indirect, Stored);

    const bool WidePointer =
        Ty->isPointerTy() && Layout.getTypeStoreSize(Ty).getFixedValue() == 8;
    Width W = WidePointer ? Width::Long : memoryWidth(Ty);
    if (Stored) {
      if (Error E = emitValue(*Stored, I))
        return E;
      if (WidePointer)
        Emitter.constant(Width::Word, 0);
      if (At)
        Emitter.store(W, *At);
      else
        Emitter.storeIndirect(W, Indirect);
    } else {
      if (At)
        Emitter.load(W, *At);
      else
        Emitter.loadIndirect(W, Indirect);
      if (WidePointer)
        truncateLong();
      if (Ty->isIntegerTy(1))
        maskNarrow(1);
      storeValue(I);
    }
    return Error::success();
  }

  void emitTrap() {
    Emitter.constant(Width::Short, 1);
    Emitter.constant(Width::Short, 0);
    Emitter.stack(Op::UnsignedDivide, Width::Short);
  }

  Error emitInstruction(const Instruction &I) {
    if (auto *RMW = dyn_cast<AtomicRMWInst>(&I))
      return emitAtomicRMW(*RMW);
    if (auto *Load = dyn_cast<LoadInst>(&I))
      return emitMemory(I, *Load->getPointerOperand(), nullptr);
    if (auto *Store = dyn_cast<StoreInst>(&I))
      return emitMemory(I, *Store->getPointerOperand(),
                        Store->getValueOperand());
    if (auto *GEP = dyn_cast<GetElementPtrInst>(&I))
      return emitGEP(*GEP);
    if (isa<AllocaInst>(I))
      return Error::success();
    if (const auto *Builtin = dyn_cast<IntrinsicInst>(&I)) {
      if (Builtin->getIntrinsicID() == Intrinsic::assume ||
          Builtin->getIntrinsicID() ==
              Intrinsic::experimental_noalias_scope_decl)
        return Error::success();
      if (Builtin->getIntrinsicID() == Intrinsic::sqrt)
        return emitSquareRoot(*Builtin);
      if (Builtin->getIntrinsicID() == Intrinsic::trap ||
          Builtin->getIntrinsicID() == Intrinsic::ubsantrap) {
        emitTrap();
        return Error::success();
      }
      if (Builtin->getIntrinsicID() == Intrinsic::debugtrap) {
        Emitter.breakpoint();
        return Error::success();
      }
    }
    if (auto *Call = dyn_cast<CallInst>(&I))
      return emitCall(*Call);
    if (isa<UnreachableInst>(I)) {
      emitTrap();
      return Error::success();
    }
    if (const auto *Freeze = dyn_cast<FreezeInst>(&I)) {
      if (Error E = emitValue(*Freeze->getOperand(0), I))
        return E;
      storeValue(I);
      return Error::success();
    }
    if (auto *Binary = dyn_cast<BinaryOperator>(&I))
      return emitBinary(*Binary);
    if (auto *Unary = dyn_cast<UnaryOperator>(&I))
      return emitFloatNegation(*Unary);
    if (auto *Compare = dyn_cast<FCmpInst>(&I))
      return emitFloatCompare(*Compare);
    if (auto *Compare = dyn_cast<ICmpInst>(&I))
      return emitCompare(*Compare);
    if (auto *Cast = dyn_cast<CastInst>(&I))
      return emitCast(*Cast);
    if (auto *Select = dyn_cast<SelectInst>(&I))
      return emitSelect(*Select);
    if (isa<PHINode>(I))
      return Error::success();
    if (auto *Branch = dyn_cast<BranchInst>(&I))
      return emitBranch(*Branch);
    if (auto *Return = dyn_cast<ReturnInst>(&I))
      return emitReturn(*Return);
    return unsupported(I, "unsupported LLVM instruction");
  }

  Error discoverFunctions(const Function &Main) {
    Functions.push_back(&Main);
    Frames.try_emplace(&Main);
    for (unsigned Index = 0; Index < Functions.size(); ++Index) {
      const Function &F = *Functions[Index];
      for (const BasicBlock &BB : F) {
        Labels.try_emplace(&BB, NextLabel++);
        for (const Instruction &I : BB) {
          if (const auto *Alloca = dyn_cast<AllocaInst>(&I))
            FrameAlignment = std::max(FrameAlignment, Alloca->getAlign());
          if (const auto *Call = dyn_cast<CallInst>(&I)) {
            const Function *Callee = Call->getCalledFunction();
            if (!Callee || Callee->isDeclaration())
              continue;
            if (Callee->isVarArg() || Call->hasOperandBundles())
              return unsupported(I, "unsupported call signature");
            if (Callee->getFunctionType() != Call->getFunctionType())
              return unsupported(I, "unsupported call signature");
            auto [Entry, Inserted] = Frames.try_emplace(Callee);
            if (Inserted)
              Functions.push_back(Callee);
            auto &Continuations = Entry->second.Continuations;
            unsigned ReturnIndex = static_cast<unsigned>(Continuations.size());
            unsigned Continuation = NextLabel++;
            Calls.try_emplace(Call, CallSite{ReturnIndex, Continuation});
            Continuations.push_back(Continuation);
            for (const Argument &Arg : Callee->args()) {
              unsigned Ordinal = Arg.getArgNo();
              if (Arg.hasByValAttr() || Arg.hasInAllocaAttr() ||
                  Arg.hasPreallocatedAttr() ||
                  Call->paramHasAttr(Ordinal, Attribute::ByVal) ||
                  Call->paramHasAttr(Ordinal, Attribute::InAlloca) ||
                  Call->paramHasAttr(Ordinal, Attribute::Preallocated))
                return unsupported(I, "unsupported memory argument attribute");
            }
          }
        }
      }
    }
    if (FrameAlignment.value() > StorageLimit)
      return createStringError("frame alignment exceeds the GDP data object");
    return Error::success();
  }

  Error assignSlots(const Function &F, FunctionLayout &Frame) {
    if (Frame.Framed)
      NextOffset = FirstFrameField;
    SmallPtrSet<const Instruction *, 32> Local;
    for (const Argument &Arg : F.args()) {
      if (!isSupportedScalar(Arg.getType()))
        return createStringError("unsupported argument type in " + F.getName());
      unsigned Size = static_cast<unsigned>(stackWidth(Arg)) / 8;
      if (NextOffset + Size > StorageLimit)
        return createStringError("arguments exceed the GDP data object");
      Slots.try_emplace(&Arg, NextOffset);
      NextOffset += Size;
    }
    for (const BasicBlock &BB : F) {
      for (const Instruction &I : BB) {
        if (auto *Alloca = dyn_cast<AllocaInst>(&I)) {
          if (!Alloca->isStaticAlloca())
            return unsupported(I, "unsupported dynamic allocation");
          auto Count = cast<ConstantInt>(Alloca->getArraySize())
                           ->getValue()
                           .getLimitedValue();
          auto At =
              reserve(Alloca->getAllocatedType(), Count, Alloca->getAlign());
          if (!At)
            return At.takeError();
          if (Frame.Framed)
            FrameAddresses.try_emplace(Alloca, *At);
          else
            Addresses.try_emplace(Alloca, *At);
          continue;
        }
        if (I.getType()->isVoidTy())
          continue;
        if (!isSupportedScalar(I.getType()))
          return unsupported(I, "unsupported result type");
        if (!isa<PHINode>(I) && all_of(I.users(), [&](const User *U) {
              auto *Use = dyn_cast<Instruction>(U);
              return Use && Use->getParent() == &BB && !isa<PHINode>(Use);
            })) {
          Local.insert(&I);
          continue;
        }
        unsigned Size = static_cast<unsigned>(stackWidth(I)) / 8;
        if (NextOffset + Size > StorageLimit)
          return createStringError("SSA values exceed the GDP data object");
        Slots.try_emplace(&I, NextOffset);
        NextOffset += Size;
      }
    }
    // Block-local values can share frame space once their last use is past.
    unsigned LocalBase = NextOffset, FrameEnd = NextOffset;
    for (const BasicBlock &BB : F) {
      NextOffset = LocalBase;
      DenseMap<unsigned, SmallVector<unsigned>> Free;
      auto AssignLocal = [&](const Value *V) -> Error {
        const auto *I = dyn_cast<Instruction>(V);
        if (!I || !Local.contains(I) || Slots.contains(I))
          return Error::success();
        unsigned Size = static_cast<unsigned>(stackWidth(*I)) / 8;
        auto &Available = Free[Size];
        if (Available.empty()) {
          if (NextOffset + Size > StorageLimit)
            return createStringError(
                "live SSA values exceed the GDP data object");
          Slots[I] = NextOffset;
          NextOffset += Size;
        } else {
          Slots[I] = Available.pop_back_val();
        }
        return Error::success();
      };
      for (const Instruction &I : reverse(BB)) {
        if (Error E = AssignLocal(&I))
          return E;
        for (const Value *V : I.operand_values())
          if (Error E = AssignLocal(V))
            return E;
        if (Local.contains(&I))
          Free[static_cast<unsigned>(stackWidth(I)) / 8].push_back(Slots[&I]);
      }
      FrameEnd = std::max(FrameEnd, NextOffset);
    }
    NextOffset = FrameEnd;
    if (Frame.Framed) {
      Frame.ReturnDispatcher = NextLabel++;
      Frame.Size = static_cast<unsigned>(alignTo(NextOffset, FrameAlignment));
    } else {
      FrameStart = static_cast<unsigned>(alignTo(NextOffset, FrameAlignment));
    }
    return Error::success();
  }

public:
  explicit Lowering(const DataLayout &DL, raw_ostream *Listing)
      : Emitter(Listing), Layout(DL) {}

  Expected<std::vector<uint8_t>> run(const Function &Main) {
    HeapFloor = Main.getParent()->getNamedGlobal("__adapx_heap_floor");
    UsesDynamicStack =
        Main.getParent()->getFunction("__adapx.stack.get") != nullptr;
    if (Error E = discoverFunctions(Main))
      return E;
    for (const GlobalVariable &Global : Main.getParent()->globals()) {
      if (!Global.hasInitializer())
        continue;
      Type *Ty = Global.getValueType();
      if (!Ty->isSized())
        return createStringError("unsized global storage");
      Align Alignment =
          std::max(Global.getAlign().valueOrOne(), Layout.getABITypeAlign(Ty));
      if (auto Bank = bankedAddress(Global)) {
        Addresses.try_emplace(&Global, *Bank);
        continue;
      }
      auto At = reserve(Ty, 1, Alignment);
      if (!At)
        return At.takeError();
      Addresses.try_emplace(&Global, *At);
    }

    auto &MainFrame = Frames.find(&Main)->second;
    unsigned Finish = 0;
    if (MainFrame.Continuations.empty()) {
      MainFrame.Framed = false;
    } else {
      Finish = NextLabel++;
      FrameStart = static_cast<unsigned>(alignTo(NextOffset, FrameAlignment));
    }
    unsigned MainReturnIndex =
        static_cast<unsigned>(MainFrame.Continuations.size());
    if (MainFrame.Framed)
      MainFrame.Continuations.push_back(Finish);
    for (const Function *F : Functions)
      if (Error E = assignSlots(*F, Frames.find(F)->second))
        return E;

    DenseMap<const Function *, unsigned> Depth;
    bool Recursive = false;
    auto FrameDepth = [&](auto &&Self, const Function *F) -> unsigned {
      if (auto Found = Depth.find(F); Found != Depth.end()) {
        if (Found->second == UINT_MAX) {
          Recursive = true;
          return 0;
        }
        return Found->second;
      }
      Depth[F] = UINT_MAX;
      unsigned Children = 0;
      for (const BasicBlock &BB : *F) {
        for (const Instruction &I : BB) {
          if (auto *Call = dyn_cast<CallInst>(&I))
            if (auto *Target = Call->getCalledFunction();
                Target && Frames.contains(Target))
              Children = std::max(Children, Self(Self, Target));
        }
      }
      return Depth[F] = std::min(GDPEmitter::DataBytes,
                                 Frames.lookup(F).Size + Children);
    };
    const Module &M = *Main.getParent();
    StaticStackEnd = std::min(GDPEmitter::DataBytes,
                              FrameStart + FrameDepth(FrameDepth, &Main));
    const bool UseCompactHeap = UsesDynamicStack && sharedBankedSize(M);
    unsigned Minimum = M.getModuleFlag("adapx.compact.data")
                           ? 1
                           : GDPEmitter::DefaultDataBytes;
    LocalDataSize =
        Recursive || (UsesDynamicStack && !UseCompactHeap)
            ? GDPEmitter::DataBytes
            : std::clamp(StaticStackEnd + (UseCompactHeap ? 4096U : 0U),
                         Minimum, GDPEmitter::DataBytes);
    for (const GlobalVariable &Global : Main.getParent()->globals())
      if (Global.hasInitializer()) {
        const Constant *Initial = Global.getInitializer();
        if (&Global == HeapFloor && UseCompactHeap)
          Initial = ConstantInt::get(cast<IntegerType>(Global.getValueType()),
                                     LocalDataSize);
        if (Error E = initialize(*Initial, Addresses.lookup(&Global),
                                 Layout.isBigEndian() &&
                                     Global.getName() != "__adapx_heap_floor"))
          return E;
      }

    Emitter.setInitialData(LocalDataSize, std::move(InitialData));
    Emitter.setBankData(bankedSize(M), std::move(BankInitial),
                        sharedBankedSize(M));
    if (const auto *Count = mdconst::dyn_extract_or_null<ConstantInt>(
            M.getModuleFlag("adapx.tasks"))) {
      if (!sharedBankedSize(M))
        return createStringError("GDP tasks require shared partition state");
      if (Count->isZero() || Count->getValue().ugt(8))
        return createStringError("GDP task capacity must be in 1..8");
      TaskCapacity = static_cast<unsigned>(Count->getZExtValue());
      Emitter.setTaskCount(TaskCapacity);
      Emitter.requireNativeIPC(76 + TaskCapacity);
    }
    if (unsigned Start = farHeapBase(M))
      Emitter.setFarHeap(Start - BankBase, Addresses.lookup(M.getNamedGlobal(
                                               "__adapx_far_heap_end")));

    if (UsesDynamicStack) {
      if (FrameStart + MainFrame.Size > StorageLimit)
        return createStringError("initial GDP stack exceeds its data object");
      Emitter.constant(Width::Short, FrameStart + MainFrame.Size);
      Emitter.store(Width::Short, DynamicTopOffset);
    }

    if (MainFrame.Framed) {
      Emitter.constant(Width::Short, FrameStart);
      Emitter.store(Width::Short, FramePointerOffset);
      Emitter.constant(Width::Short, 0);
      Emitter.storeIndirect(Width::Short, FramePointerOffset, ParentField);
      Emitter.constant(Width::Short, MainReturnIndex);
      Emitter.storeIndirect(Width::Short, FramePointerOffset, ReturnIndexField);
    }

    for (const Function *F : Functions) {
      Current = &Frames.find(F)->second;
      for (const BasicBlock &BB : *F) {
        Emitter.label(Labels.lookup(&BB));
        for (const Instruction &I : BB)
          if (Error E = emitInstruction(I))
            return E;
      }
      if (Current->Framed)
        emitReturnDispatcher(*Current);
    }
    if (MainFrame.Framed) {
      Emitter.label(Finish);
      finishMain(Main.getReturnType());
    }
    if (JumpDispatcher)
      emitJumpDispatcher();
    return Emitter.finish();
  }
};

} // namespace

Expected<std::vector<uint8_t>> compileModule(const Module &M,
                                             raw_ostream *Listing) {
  std::string Message;
  raw_string_ostream OS(Message);
  if (verifyModule(M, &OS))
    return createStringError("invalid LLVM IR: " + Message);
  if (!M.getModuleInlineAsm().empty())
    return createStringError("module-level inline assembly is unsupported");

  const Function *Main = M.getFunction("main");
  if (!Main || Main->isDeclaration() || !Main->arg_empty() ||
      Main->isVarArg() ||
      (!Main->getReturnType()->isVoidTy() &&
       !isSupportedInteger(Main->getReturnType())))
    return createStringError("expected a defined main() returning void, i1, "
                             "i8, i16, or i32");

  auto Specialized = specializeScalableVectors(M);
  if (!Specialized)
    return Specialized.takeError();
  auto Copy = std::move(*Specialized);
  if (Error E = linkFormatRuntime(*Copy))
    return E;
  if (Error E = linkCxxRuntime(*Copy))
    return E;
  prepareFrontendIR(*Copy);
  if (Error E = lowerInlineAssembly(*Copy))
    return E;
  if (Error E = legalizeGarbageCollection(*Copy))
    return E;
  preparePreallocatedArguments(*Copy);
  prepareCalls(*Copy);
  if (Error E = legalizeDispatch(*Copy))
    return E;
  if (Error E = lowerExceptions(*Copy))
    return E;
  lowerTailCalls(*Copy);
  prepareMemoryArguments(*Copy);
  lowerHeapAllocas(*Copy);
  if (Error E = legalizeNonlocalJumps(*Copy))
    return E;
  for (StringRef Name : {"malloc", "calloc", "realloc", "__adapx_frame_alloc",
                         "__adapx_win_throw", "__adapx_win_allocate"}) {
    if (auto *Fn = Copy->getFunction(Name);
        Fn && Fn->isDeclaration() && !Fn->use_empty()) {
      Copy->addModuleFlag(Module::Error, "adapx.heap.expand", 1);
      break;
    }
  }
  if (Error E = linkGuestRuntime(*Copy))
    return E;
  const StringRef Registers[] = {"__adapx_serial_tx_flag", "__adapx_serial_tx",
                                 "__adapx_serial_rx_flag", "__adapx_serial_rx"};
  static_assert(std::size(Registers) == SerialSize);
  for (unsigned I = 0; I < SerialSize; ++I) {
    auto *G = Copy->getNamedGlobal(Registers[I]);
    if (G && G->isDeclaration()) {
      auto *Address =
          ConstantInt::get(Type::getInt32Ty(M.getContext()), SerialBase + I);
      G->replaceAllUsesWith(ConstantExpr::getIntToPtr(Address, G->getType()));
      G->eraseFromParent();
    }
  }
  if (GlobalVariable *Pending =
          Copy->getNamedGlobal("__adapx_pending_exception");
      Pending && Pending->isDeclaration())
    Pending->setInitializer(Constant::getNullValue(Pending->getValueType()));
  if (Error E = placeBankedGlobals(*Copy))
    return E;
  if (Error E = legalizeAtomics(*Copy))
    return E;
  legalizeModule(*Copy);
  auto FloatRuntime = legalizeFloats(*Copy);
  if (!FloatRuntime)
    return FloatRuntime.takeError();
  if (*FloatRuntime)
    legalizeModule(*Copy);
  if (Error E = legalizeIntegers(*Copy))
    return E;
  Function &Entry = *Copy->getFunction("main");
  return Lowering(Copy->getDataLayout(), Listing).run(Entry);
}

} // namespace adapx
