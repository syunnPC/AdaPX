// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/IR/GlobalIFunc.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"

using namespace llvm;

namespace {

void lowerTypeTests(Module &M) {
  SmallVector<IntrinsicInst *> Checks;
  for (Function &F : M)
    switch (F.getIntrinsicID()) {
    case Intrinsic::type_test:
    case Intrinsic::public_type_test:
    case Intrinsic::type_checked_load:
    case Intrinsic::type_checked_load_relative:
      for (User *U : F.users())
        if (auto *I = dyn_cast<IntrinsicInst>(U))
          Checks.push_back(I);
      break;
    default:
      break;
    }
  if (Checks.empty())
    return;

  DenseMap<Metadata *, SmallVector<Constant *>> Members;
  for (GlobalObject &G : M.global_objects()) {
    if (G.isDeclaration())
      continue;
    SmallVector<MDNode *> Types;
    G.getMetadata(LLVMContext::MD_type, Types);
    for (MDNode *Type : Types) {
      auto *Offset = mdconst::extract<ConstantInt>(Type->getOperand(0));
      auto *Address = ConstantExpr::getGetElementPtr(
          Type::getInt8Ty(M.getContext()), &G, Offset);
      Members[Type->getOperand(1)].push_back(Address);
    }
  }
  for (IntrinsicInst *I : Checks) {
    IRBuilder<> B(I);
    Value *Base = I->getArgOperand(0);
    auto *Id = cast<MetadataAsValue>(I->getArgOperand(I->arg_size() - 1));
    Value *Pass = B.getFalse();
    for (Constant *Address : Members[Id->getMetadata()])
      if (Address->getType() == Base->getType())
        Pass = B.CreateOr(Pass, B.CreateICmpEQ(Base, Address));
    Value *Result = Pass;
    if (auto *Pair = dyn_cast<StructType>(I->getType())) {
      BasicBlock *Before = I->getParent();
      Instruction *Jump = SplitBlockAndInsertIfThen(Pass, I, false);
      IRBuilder<> Load(Jump);
      Value *Offset = I->getArgOperand(1);
      Value *Callee;
      if (I->getIntrinsicID() == Intrinsic::type_checked_load_relative)
        Callee = Load.CreateIntrinsic(Intrinsic::load_relative,
                                      {Offset->getType()}, {Base, Offset});
      else
        Callee = Load.CreateAlignedLoad(
            Pair->getElementType(0),
            Load.CreateGEP(Load.getInt8Ty(), Base, Offset), Align(1));
      B.SetInsertPoint(I);
      auto *Target = B.CreatePHI(Callee->getType(), 2);
      Target->addIncoming(PoisonValue::get(Callee->getType()), Before);
      Target->addIncoming(Callee, Jump->getParent());
      Result = B.CreateInsertValue(PoisonValue::get(Pair), Target, 0);
      Result = B.CreateInsertValue(Result, Pass, 1);
    }
    I->replaceAllUsesWith(Result);
    I->eraseFromParent();
  }
}

void lowerBlockAddresses(Module &M) {
  DenseMap<BasicBlock *, ConstantInt *> Tokens;
  SmallVector<IndirectBrInst *> Branches;
  IRBuilder<> B(M.getContext());
  for (Function &F : M)
    for (BasicBlock &Block : F) {
      if (BlockAddress *Address = BlockAddress::lookup(&Block)) {
        auto *Token =
            B.getInt32(0x40000000U + static_cast<uint32_t>(Tokens.size()));
        Tokens[&Block] = Token;
        Address->replaceAllUsesWith(
            ConstantExpr::getIntToPtr(Token, Address->getType()));
        Address->destroyConstant();
      }
      if (auto *Branch = dyn_cast<IndirectBrInst>(Block.getTerminator()))
        Branches.push_back(Branch);
    }
  for (IndirectBrInst *Branch : Branches) {
    BasicBlock *Invalid = BasicBlock::Create(M.getContext(), "invalid.label",
                                             Branch->getFunction());
    B.SetInsertPoint(Invalid);
    B.CreateUnreachable();
    B.SetInsertPoint(Branch);
    auto *Value = B.CreatePtrToInt(Branch->getAddress(), B.getInt32Ty());
    auto *Switch = B.CreateSwitch(Value, Invalid);
    SmallPtrSet<BasicBlock *, 8> Seen;
    for (unsigned I = 0; I < Branch->getNumDestinations(); ++I) {
      BasicBlock *Dest = Branch->getDestination(I);
      if (auto *Token = Tokens.lookup(Dest); Token && Seen.insert(Dest).second)
        Switch->addCase(Token, Dest);
      else
        for (PHINode &Phi : Dest->phis())
          Phi.removeIncomingValue(Branch->getParent(), false);
    }
    Branch->eraseFromParent();
  }
}

class Resolvers {
  Module &M;
  DenseMap<const GlobalIFunc *, GlobalVariable *> Slots;

  bool references(const Constant *C) const {
    if (isa<GlobalIFunc>(C))
      return true;
    if (isa<GlobalValue, BlockAddress>(C))
      return false;
    return llvm::any_of(C->operand_values(), [&](const Value *V) {
      const auto *Child = dyn_cast<Constant>(V);
      return Child && references(Child);
    });
  }

  Value *materialize(IRBuilder<> &B, Constant *C) {
    if (auto *IF = dyn_cast<GlobalIFunc>(C))
      return B.CreateLoad(IF->getType(), Slots.lookup(IF));
    if (!references(C))
      return C;
    if (auto *Expr = dyn_cast<ConstantExpr>(C)) {
      Instruction *Inst = Expr->getAsInstruction();
      for (Use &U : Inst->operands())
        U.set(materialize(B, cast<Constant>(U.get())));
      return B.Insert(Inst);
    }
    Value *Result = PoisonValue::get(C->getType());
    for (unsigned I = 0; I < C->getNumOperands(); ++I) {
      Value *Item = materialize(B, cast<Constant>(C->getOperand(I)));
      Result = C->getType()->isVectorTy()
                   ? B.CreateInsertElement(Result, Item, I)
                   : B.CreateInsertValue(Result, Item, I);
    }
    return Result;
  }

  void relocate(IRBuilder<> &B, Constant *C, Value *Address) {
    if (!references(C))
      return;
    if (C->getType()->isAggregateType()) {
      for (unsigned I = 0; I < C->getNumOperands(); ++I)
        if (auto *Child = cast<Constant>(C->getOperand(I)); references(Child))
          relocate(B, Child, B.CreateConstGEP2_32(C->getType(), Address, 0, I));
    } else
      B.CreateStore(materialize(B, C), Address);
  }

public:
  explicit Resolvers(Module &Mod) : M(Mod) {}

  Error run() {
    IRBuilder<> B(
        &*M.getFunction("main")->getEntryBlock().getFirstInsertionPt());
    SmallVector<Instruction *> Original;
    for (Function &F : M)
      for (Instruction &I : instructions(F))
        Original.push_back(&I);
    for (GlobalIFunc &IF : M.ifuncs()) {
      Function *Resolver = IF.getResolverFunction();
      if (!Resolver || Resolver->isDeclaration() || !Resolver->arg_empty())
        return createStringError(
            "a GDP indirect function needs a defined, parameterless resolver");
      auto *Slot = new GlobalVariable(
          M, IF.getType(), false, GlobalValue::InternalLinkage,
          ConstantPointerNull::get(IF.getType()), IF.getName() + ".address");
      Slots[&IF] = Slot;
      auto *Address = B.CreateCall(Resolver);
      Address->setCallingConv(Resolver->getCallingConv());
      B.CreateStore(Address, Slot);
    }
    for (GlobalVariable &G : M.globals())
      if (G.hasInitializer() && references(G.getInitializer())) {
        G.setConstant(false);
        relocate(B, G.getInitializer(), &G);
      }
    for (Instruction *I : Original)
      for (Use &U : I->operands())
        if (auto *C = dyn_cast<Constant>(U.get()); C && references(C)) {
          if (auto *Phi = dyn_cast<PHINode>(I))
            B.SetInsertPoint(Phi->getIncomingBlock(U)->getTerminator());
          else
            B.SetInsertPoint(I);
          U.set(materialize(B, C));
        }
    for (GlobalIFunc &IF : make_early_inc_range(M.ifuncs())) {
      IF.replaceAllUsesWith(ConstantPointerNull::get(IF.getType()));
      IF.eraseFromParent();
    }
    return Error::success();
  }
};

} // namespace

llvm::Error adapx::legalizeDispatch(Module &M) {
  lowerTypeTests(M);
  lowerBlockAddresses(M);
  if (!M.ifunc_empty())
    return Resolvers(M).run();
  return Error::success();
}
