// SPDX-License-Identifier: Apache-2.0

#include "NonlocalLegalization.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;

namespace {
bool saves(StringRef Name) { return Name == "setjmp" || Name == "_setjmp"; }

bool restores(StringRef Name) {
  return Name == "longjmp" || Name == "_longjmp";
}
} // namespace

Error adapx::legalizeNonlocalJumps(Module &M) {
  // An address-taken longjmp goes through a normal guest function, so the
  // indirect-call machinery can give it a stable function token.
  for (StringRef Name : {"longjmp", "_longjmp"}) {
    auto *Target = M.getFunction(Name);
    if (!Target || !Target->isDeclaration() || !Target->hasAddressTaken())
      continue;
    FunctionType *Signature = Target->getFunctionType();
    if (Signature->isVarArg() || Signature->getNumParams() != 2 ||
        !Signature->getParamType(0)->isPointerTy() ||
        !Signature->getParamType(1)->isIntegerTy(32) ||
        !Signature->getReturnType()->isVoidTy())
      return createStringError("unsupported indirect longjmp ABI signature");
    auto *Wrapper = Function::Create(Signature, GlobalValue::InternalLinkage,
                                     "__adapx.longjmp.indirect", M);
    Wrapper->setCallingConv(Target->getCallingConv());
    Wrapper->addFnAttr(Attribute::NoReturn);
    Target->replaceAllUsesWith(Wrapper);
    IRBuilder<> B(BasicBlock::Create(M.getContext(), "entry", Wrapper));
    auto *Call = B.CreateCall(Target, {Wrapper->getArg(0), Wrapper->getArg(1)});
    Call->setCallingConv(Target->getCallingConv());
    B.CreateUnreachable();
  }

  SmallVector<CallInst *> Work;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallBase>(&I))
        if (Function *Target = Call->getCalledFunction();
            Target && Target->isDeclaration() &&
            (saves(Target->getName()) || restores(Target->getName()))) {
          if (!isa<CallInst>(Call) || Call->hasOperandBundles())
            return createStringError("unsupported nonlocal jump call form");
          Work.push_back(cast<CallInst>(Call));
        }
  if (Work.empty())
    return Error::success();

  IRBuilder<> B(M.getContext());
  Type *Word = B.getInt32Ty();
  Type *Void = B.getVoidTy();
  Type *Ptr = B.getPtrTy();

  const bool UsesHeapFrames = M.getFunction("__adapx_frame_alloc") != nullptr;
  FunctionCallee Mark, Release;
  if (UsesHeapFrames) {
    Mark = M.getOrInsertFunction("__adapx_frame_mark", Ptr);
    Release = M.getOrInsertFunction("__adapx_frame_release", Void, Ptr);
  }
  auto GetTop = M.getOrInsertFunction("__adapx.stack.get", Word);
  auto GetFrame = M.getOrInsertFunction(JumpFrame, Word);
  auto Resume = M.getOrInsertFunction(JumpResume, Word, Word);
  auto Transfer =
      M.getOrInsertFunction(JumpTransfer, Void, Word, Word, Word, Word);
  cast<Function>(Resume.getCallee())->addFnAttr(Attribute::ReturnsTwice);
  cast<Function>(Transfer.getCallee())->addFnAttr(Attribute::NoReturn);

  unsigned Site = 0;
  for (CallInst *Call : Work) {
    const bool Save = saves(Call->getCalledFunction()->getName());
    if (Save ? Call->arg_size() != 1 || Call->getType() != Word
             : Call->arg_size() != 2 || !Call->getType()->isVoidTy() ||
                   Call->getArgOperand(1)->getType() != Word)
      return createStringError("unsupported nonlocal jump ABI signature");
    Value *Buffer = Call->getArgOperand(0);
    if (!Buffer->getType()->isPointerTy())
      return createStringError("nonlocal jump buffer must be a pointer");
    B.SetInsertPoint(Call);

    // The C library's opaque buffer holds four target-order 32-bit words.
    auto Field = [&](unsigned Offset) {
      return B.CreateConstGEP1_32(B.getInt8Ty(), Buffer, Offset);
    };
    auto Store = [&](Value *Item, unsigned Offset) {
      B.CreateAlignedStore(Item, Field(Offset), Align(1));
    };
    auto Load = [&](unsigned Offset) {
      return B.CreateAlignedLoad(Word, Field(Offset), Align(1));
    };
    if (Save) {
      auto *Tag = B.getInt32(Site++);
      Store(Tag, 0);
      Store(B.CreateCall(GetFrame), 4);
      Store(B.CreateCall(GetTop), 8);
      Store(UsesHeapFrames ? B.CreatePtrToInt(B.CreateCall(Mark), Word)
                           : B.getInt32(0),
            12);
      auto *Point = B.CreateCall(Resume, {Tag});
      // Live values from before the checkpoint must keep their frame slots
      // even after its first return, so make them live across an IR edge.
      Point->getParent()->splitBasicBlock(Point, "setjmp.resume");
      Call->replaceAllUsesWith(Point);
    } else {
      Value *Tag = Load(0);
      Value *Frame = Load(4);
      Value *Top = Load(8);
      if (UsesHeapFrames)
        B.CreateCall(Release, {B.CreateIntToPtr(Load(12), Ptr)});
      Value *Code = Call->getArgOperand(1);
      Code = B.CreateSelect(B.CreateICmpEQ(Code, B.getInt32(0)), B.getInt32(1),
                            Code);
      B.CreateCall(Transfer, {Tag, Frame, Top, Code});
    }
    Call->eraseFromParent();
  }
  return Error::success();
}
