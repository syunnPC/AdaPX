// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/TargetParser/Triple.h"

using namespace llvm;

namespace {
FunctionType *explicitSignature(FunctionType *FT) {
  SmallVector<Type *> Params(FT->params());
  Params.push_back(PointerType::getUnqual(FT->getContext()));
  return FunctionType::get(FT->getReturnType(), Params, false);
}

struct ArgumentArea {
  const DataLayout &DL;
  Align Slot;
  bool SystemV;
  bool AArch64;
  bool Win32;
  bool RiscV;

  explicit ArgumentArea(Module &M)
      : DL(M.getDataLayout()), Slot(std::max(4U, DL.getPointerSize())),
        SystemV(M.getTargetTriple().getArch() == Triple::x86_64 &&
                !M.getTargetTriple().isOSWindows()),
        AArch64(M.getTargetTriple().isAArch64() &&
                !M.getTargetTriple().isOSDarwin() &&
                !M.getTargetTriple().isOSWindows()),
        Win32(M.getTargetTriple().getArch() == Triple::x86 &&
              M.getTargetTriple().isOSWindows()),
        RiscV(M.getTargetTriple().isRISCV()) {}

  Align alignment(Type *T) const {
    return Win32 ? Slot : std::max(Slot, DL.getABITypeAlign(T));
  }
  bool indirect(Type *T) const {
    return RiscV && DL.getTypeAllocSize(T).getFixedValue() > 2 * Slot.value();
  }

  uint64_t size(Type *T) const {
    return alignTo(DL.getTypeAllocSize(T).getFixedValue(), Slot);
  }

  void expandCall(CallInst *Old) const {
    IRBuilder<> Entry(
        &*Old->getFunction()->getEntryBlock().getFirstInsertionPt()),
        B(Old);
    const unsigned Fixed = Old->getFunctionType()->getNumParams();
    uint64_t End = 0;
    Align Max = Slot;
    struct EntrySlot {
      Value *Argument;
      Type *ByValue;
      Align Alignment;
      Align SourceAlignment;
      uint64_t Offset;
    };
    SmallVector<EntrySlot> VarArgs;
    SmallVector<Value *> Args;
    for (unsigned I = 0; I < Old->arg_size(); ++I) {
      Value *Arg = Old->getArgOperand(I);
      if (I < Fixed) {
        Args.push_back(Arg);
        continue;
      }
      Type *ByValue = Old->getParamByValType(I);
      if (!ByValue && indirect(Arg->getType())) {
        auto *Copy = Entry.CreateAlloca(Arg->getType());
        B.CreateStore(Arg, Copy);
        Arg = Copy;
      }
      Type *Stored = ByValue ? ByValue : Arg->getType();
      MaybeAlign Source = Old->getParamAlign(I);
      // Clang can cap the calling convention's stack alignment below the
      // object's preferred alignment, for example on i386.
      Align Placement =
          ByValue && Source ? std::max(Slot, *Source) : alignment(Stored);
      Max = std::max(Max, Placement);
      End = alignTo(End, Placement);
      VarArgs.push_back({Arg, ByValue, Placement, Source.valueOrOne(), End});
      End += size(Stored);
    }
    auto *Area = Entry.CreateAlloca(
        ArrayType::get(B.getInt8Ty(), std::max(UINT64_C(1), End)));
    Area->setAlignment(Max);
    for (const EntrySlot &Item : VarArgs) {
      Value *Ptr = B.CreateConstGEP1_64(B.getInt8Ty(), Area, Item.Offset);
      if (Item.ByValue)
        B.CreateMemCpy(Ptr, Item.Alignment, Item.Argument, Item.SourceAlignment,
                       DL.getTypeAllocSize(Item.ByValue).getFixedValue());
      else
        B.CreateAlignedStore(Item.Argument, Ptr, Item.Alignment);
    }
    Args.push_back(Area);
    auto *Call = B.CreateCall(explicitSignature(Old->getFunctionType()),
                              Old->getCalledOperand(), Args);
    Call->setCallingConv(Old->getCallingConv());
    Old->replaceAllUsesWith(Call);
    Old->eraseFromParent();
  }

  void lowerList(Function &F, Argument *Area) const {
    SmallVector<Instruction *> List;
    for (Instruction &I : instructions(F)) {
      if (isa<VAArgInst>(I))
        List.push_back(&I);
      else if (auto *Call = dyn_cast<IntrinsicInst>(&I)) {
        switch (Call->getIntrinsicID()) {
        case Intrinsic::vastart:
        case Intrinsic::vaend:
        case Intrinsic::vacopy:
          List.push_back(Call);
          break;
        default:
          break;
        }
      }
    }
    for (Instruction *I : List) {
      IRBuilder<> B(I);
      Value *Cursor = I->getOperand(0);
      auto At = [&](unsigned Offset) {
        return B.CreateConstGEP1_32(B.getInt8Ty(), Cursor, Offset);
      };
      if (auto *Arg = dyn_cast<VAArgInst>(I)) {
        Value *Field = SystemV ? At(8) : Cursor;
        Value *Base = B.CreateLoad(B.getPtrTy(), Field);
        Type *Stored = indirect(Arg->getType()) ? B.getPtrTy() : Arg->getType();
        uint64_t A = alignment(Stored).value();
        Value *Address = B.CreatePtrToInt(Base, B.getInt32Ty());
        Address = B.CreateAnd(
            B.CreateAdd(Address, B.getInt32(static_cast<uint32_t>(A - 1))),
            static_cast<uint32_t>(-A));
        Value *P = B.CreateIntToPtr(Address, B.getPtrTy());
        B.CreateStore(B.CreateConstGEP1_64(B.getInt8Ty(), P, size(Stored)),
                      Field);
        if (indirect(Arg->getType())) {
          P = B.CreateAlignedLoad(B.getPtrTy(), P, Align(A));
          A = DL.getABITypeAlign(Arg->getType()).value();
        }
        I->replaceAllUsesWith(B.CreateAlignedLoad(Arg->getType(), P, Align(A)));
      } else {
        auto *Call = cast<IntrinsicInst>(I);
        if (Call->getIntrinsicID() == Intrinsic::vastart) {
          if (!Area)
            continue;
          if (SystemV) {
            B.CreateStore(B.getInt32(48), Cursor);
            B.CreateStore(B.getInt32(304), At(4));
            B.CreateStore(Area, At(8));
            B.CreateStore(ConstantPointerNull::get(B.getPtrTy()), At(16));
          } else {
            if (AArch64)
              B.CreateMemSet(Cursor, B.getInt8(0), 32, Align(1));
            B.CreateStore(Area, Cursor);
          }
        } else if (Call->getIntrinsicID() == Intrinsic::vacopy) {
          B.CreateMemCpy(Cursor, Align(1), Call->getArgOperand(1), Align(1),
                         SystemV   ? 24U
                         : AArch64 ? 32U
                                   : DL.getPointerSize());
        }
      }
      I->eraseFromParent();
    }
  }
};
} // namespace

void adapx::legalizeArguments(Module &M) {
  ArgumentArea ABI(M);
  SmallVector<Function *> Variadic;
  SmallVector<CallInst *> Calls;
  for (Function &F : M) {
    if (F.isVarArg() && !F.isIntrinsic())
      Variadic.push_back(&F);
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallInst>(&I))
        if (Call->getFunctionType()->isVarArg() &&
            !(Call->getCalledFunction() &&
              Call->getCalledFunction()->isIntrinsic()))
          Calls.push_back(Call);
  }
  for (CallInst *Call : Calls)
    ABI.expandCall(Call);
  for (Function *Old : Variadic) {
    auto *New =
        Function::Create(explicitSignature(Old->getFunctionType()),
                         Old->getLinkage(), Old->getAddressSpace(), "", &M);
    New->takeName(Old);
    New->setCallingConv(Old->getCallingConv());
    if (!Old->isDeclaration()) {
      New->splice(New->end(), Old);
      for (Argument &Arg : Old->args())
        Arg.replaceAllUsesWith(New->getArg(Arg.getArgNo()));
      ABI.lowerList(*New,
                    New->getArg(static_cast<unsigned>(New->arg_size() - 1)));
    }
    Old->replaceAllUsesWith(New);
    Old->eraseFromParent();
  }
  for (Function &F : M)
    if (!F.isDeclaration())
      ABI.lowerList(F, nullptr);
}
