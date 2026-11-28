// SPDX-License-Identifier: Apache-2.0

#include "BankLegalization.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"

using namespace llvm;
using namespace adapx;

unsigned adapx::farHeapBase(const Module &M) {
  if (auto *N = mdconst::dyn_extract_or_null<ConstantInt>(
          M.getModuleFlag("adapx.heap.start")))
    return BankBase + static_cast<unsigned>(N->getZExtValue());
  return 0;
}

unsigned adapx::bankedSize(const Module &M) {
  if (auto *N = mdconst::dyn_extract_or_null<ConstantInt>(
          M.getModuleFlag("adapx.bank.size")))
    return static_cast<unsigned>(N->getZExtValue());
  return 0;
}

unsigned adapx::sharedBankedSize(const Module &M) {
  if (auto *N = mdconst::dyn_extract_or_null<ConstantInt>(
          M.getModuleFlag("adapx.bank.shared.size")))
    return static_cast<unsigned>(N->getZExtValue());
  return 0;
}

std::optional<unsigned> adapx::bankedAddress(const GlobalVariable &G) {
  if (auto *N = G.getMetadata("adapx.bank.offset"))
    return BankBase +
           static_cast<unsigned>(
               mdconst::extract<ConstantInt>(N->getOperand(0))->getZExtValue());
  return std::nullopt;
}

Error adapx::placeBankedGlobals(Module &M) {
  const DataLayout &DL = M.getDataLayout();
  SmallVector<std::pair<GlobalVariable *, uint64_t>> Objects;
  uint64_t Primary = 0;
  const bool Shared = M.getModuleFlag("adapx.bank.shared") != nullptr;
  for (GlobalVariable &G : M.globals()) {
    if (!G.hasInitializer() || !G.getValueType()->isSized() ||
        G.getName() == "__adapx_heap_floor" ||
        G.getName() == "__adapx_far_heap_end" ||
        (Shared && (G.isThreadLocal() || G.getSection() == ".adapx.private" ||
                    G.getName() == "__adapx_pending_exception")))
      continue;
    auto Size = DL.getTypeAllocSize(G.getValueType());
    if (Size.isScalable())
      return createStringError("a global data object requires a fixed size");
    uint64_t N = Size.getFixedValue();
    if (N > (64 - BankSlot) * BankBytes)
      return createStringError(
          "static data exceeds the GDP context's available data descriptors");
    Primary = alignTo(Primary, G.getAlign().valueOrOne()) + N;
    Objects.emplace_back(&G, N);
  }
  const bool Heap = M.getModuleFlag("adapx.heap.expand") &&
                    M.getNamedGlobal("__adapx_far_heap_end");
  if (Primary <= 48 * 1024 && !Heap && !Shared)
    return Error::success();
  llvm::stable_sort(Objects,
                    [](auto L, auto R) { return L.second > R.second; });
  uint64_t Extra = 0;
  IRBuilder<> B(M.getContext());
  for (auto [G, Size] : Objects) {
    if (!Shared && Primary <= 32 * 1024)
      break;
    Extra = alignTo(Extra, std::max(G->getAlign().valueOrOne(),
                                    DL.getABITypeAlign(G->getValueType())));
    if (Extra + Size > (64 - BankSlot) * BankBytes)
      return createStringError(
          "static data exceeds the GDP context's available data descriptors");
    G->setMetadata("adapx.bank.offset",
                   MDNode::get(M.getContext(),
                               ConstantAsMetadata::get(
                                   B.getInt32(static_cast<unsigned>(Extra)))));
    Extra += Size;
    Primary -= Size;
  }
  if (Shared && Extra)
    M.addModuleFlag(Module::Error, "adapx.bank.shared.size",
                    static_cast<uint32_t>(Extra));
  if (Heap) {
    Extra = alignTo(Extra, Shared ? BankBytes : 16);
    if (Extra >= (64 - BankSlot) * BankBytes)
      return createStringError("no GDP descriptor left for a private heap");
    M.addModuleFlag(Module::Error, "adapx.heap.start",
                    static_cast<uint32_t>(Extra));
    Extra =
        std::min<uint64_t>(Extra + 3 * BankBytes, (64 - BankSlot) * BankBytes);
  }
  M.addModuleFlag(Module::Error, "adapx.bank.size",
                  static_cast<uint32_t>(Extra));
  return Error::success();
}

namespace {

class BankAccess {
  Module &M;
  Function *Helpers[2][2][3] = {};

  Function *helper(unsigned Bytes, bool Writing, bool Volatile) {
    unsigned Index = Bytes == 1 ? 0 : Bytes == 2 ? 1 : 2;
    Function *&F = Helpers[Writing][Volatile][Index];
    if (F)
      return F;
    IRBuilder<> B(M.getContext());
    Type *Int = B.getIntNTy(Bytes * 8), *Word = B.getInt32Ty(),
         *Short = B.getInt16Ty();
    SmallVector<Type *> Params{Word};
    if (Writing)
      Params.push_back(Int);
    Type *Return = Writing ? B.getVoidTy() : Int;
    F = Function::Create(FunctionType::get(Return, Params, false),
                         GlobalValue::InternalLinkage,
                         Writing ? "bank.write" : "bank.read", M);
    auto Block = [&](StringRef N) {
      return BasicBlock::Create(M.getContext(), N, F);
    };
    BasicBlock *Entry = Block("entry"), *Local = Block("local"),
               *Check = Block("check");
    BasicBlock *Far = Block("far"), *Invalid = Block("invalid");
    B.SetInsertPoint(Entry);
    Value *Addr = F->getArg(0);
    Value *Near = B.CreateICmpULE(Addr, B.getInt32(BankBytes - Bytes));
    if (Volatile && Bytes == 1)
      Near = B.CreateOr(Near,
                        B.CreateICmpULT(B.CreateSub(Addr, B.getInt32(0x3fe00)),
                                        B.getInt32(4)));
    B.CreateCondBr(Near, Local, Check);
    B.SetInsertPoint(Local);
    Value *Ptr = B.CreateIntToPtr(Addr, B.getPtrTy());
    if (Writing) {
      B.CreateAlignedStore(F->getArg(1), Ptr, Align(1), Volatile);
      B.CreateRetVoid();
    } else
      B.CreateRet(B.CreateAlignedLoad(Int, Ptr, Align(1), Volatile));

    B.SetInsertPoint(Invalid);
    B.CreateCall(Intrinsic::getOrInsertDeclaration(&M, Intrinsic::trap));
    B.CreateUnreachable();
    B.SetInsertPoint(Check);
    Value *Offset = B.CreateSub(Addr, B.getInt32(BankBase));
    unsigned Total = bankedSize(M);
    Value *Fits = Total >= Bytes
                      ? B.CreateICmpULE(Offset, B.getInt32(Total - Bytes))
                      : B.getFalse();
    B.CreateCondBr(Fits, Far, Invalid);
    B.SetInsertPoint(Far);
    if (Bytes > 1) {
      BasicBlock *Same = Block("same.bank"), *Cross = Block("crossing");
      B.CreateCondBr(B.CreateICmpULE(B.CreateAnd(Offset, 65535),
                                     B.getInt32(BankBytes - Bytes)),
                     Same, Cross);
      B.SetInsertPoint(Cross);
      auto *Single = helper(1, Writing, Volatile);
      Value *V = ConstantInt::get(Int, 0);
      for (unsigned I = 0; I < Bytes; ++I) {
        Value *At = B.CreateAdd(Addr, B.getInt32(I));
        if (Writing)
          B.CreateCall(Single,
                       {At, B.CreateTrunc(B.CreateLShr(F->getArg(1), I * 8),
                                          B.getInt8Ty())});
        else
          V = B.CreateOr(
              V, B.CreateShl(B.CreateZExt(B.CreateCall(Single, {At}), Int),
                             I * 8));
      }
      if (Writing)
        B.CreateRetVoid();
      else
        B.CreateRet(V);
      B.SetInsertPoint(Same);
    }
    Value *Slot = B.CreateShl(
        B.CreateAdd(B.CreateLShr(Offset, 16), B.getInt32(BankSlot)), 2);
    SmallVector<Type *> Types{Short, Short};
    SmallVector<Value *> Args{B.CreateTrunc(Slot, Short),
                              B.CreateTrunc(Offset, Short)};
    if (Writing) {
      Types.push_back(Int);
      Args.push_back(F->getArg(1));
    }
    std::string Name =
        (Twine(Writing ? "__adapx.bank.write" : "__adapx.bank.read") +
         Twine(Bytes * 8))
            .str();
    Value *Result = B.CreateCall(
        M.getOrInsertFunction(Name, FunctionType::get(Return, Types, false)),
        Args);
    if (Writing)
      B.CreateRetVoid();
    else
      B.CreateRet(Result);
    return F;
  }

public:
  explicit BankAccess(Module &Mod) : M(Mod) {}

  void lower(Instruction &I) {
    auto *S = dyn_cast<StoreInst>(&I);
    auto *L = dyn_cast<LoadInst>(&I);
    Value *Ptr = S ? S->getPointerOperand() : L->getPointerOperand();
    const Value *Root = getUnderlyingObject(Ptr);
    if (isa<AllocaInst>(Root))
      return;
    if (const auto *G = dyn_cast<GlobalVariable>(Root); G && !bankedAddress(*G))
      return;
    Type *Ty = S ? S->getValueOperand()->getType() : L->getType();
    bool Volatile = S ? S->isVolatile() : L->isVolatile();
    unsigned Bits = static_cast<unsigned>(
        M.getDataLayout().getTypeSizeInBits(Ty).getFixedValue());
    unsigned Bytes = (Bits + 7) / 8;
    IRBuilder<> B(&I);
    Type *Int = B.getIntNTy(Bits);
    Value *Addr = B.CreatePtrToInt(Ptr, B.getInt32Ty());
    Value *V = ConstantInt::get(Int, 0);
    if (S)
      V = Ty->isPointerTy() ? B.CreatePtrToInt(S->getValueOperand(), Int)
                            : B.CreateBitCast(S->getValueOperand(), Int);
    for (unsigned IByte = 0; IByte < Bytes;) {
      unsigned Remaining = Bytes - IByte;
      unsigned N = Remaining >= 4 ? 4 : Remaining >= 2 ? 2 : 1;
      Type *Chunk = B.getIntNTy(8 * N);
      auto *Access = helper(N, S != nullptr, Volatile);
      Value *At = B.CreateAdd(Addr, B.getInt32(IByte));
      if (S)
        B.CreateCall(Access, {At, B.CreateZExtOrTrunc(
                                      B.CreateLShr(V, IByte * 8), Chunk)});
      else
        V = B.CreateOr(
            V, B.CreateShl(B.CreateZExtOrTrunc(B.CreateCall(Access, {At}), Int),
                           IByte * 8));
      IByte += N;
    }
    if (L)
      L->replaceAllUsesWith(Ty->isPointerTy() ? B.CreateIntToPtr(V, Ty)
                                              : B.CreateBitCast(V, Ty));
    I.eraseFromParent();
  }
};

} // namespace

Error adapx::legalizeBankAccesses(Module &M) {
  if (!bankedSize(M))
    return Error::success();
  SmallVector<Instruction *> Work;
  for (Function &F : M)
    for (Instruction &I : instructions(F))
      if (isa<LoadInst, StoreInst>(I))
        Work.push_back(&I);
  BankAccess Access(M);
  for (auto *I : Work)
    Access.lower(*I);
  return Error::success();
}
