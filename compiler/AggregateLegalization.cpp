// SPDX-License-Identifier: Apache-2.0

#include "Legalization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Module.h"
#include "llvm/Transforms/Utils/Local.h"

using namespace llvm;

namespace {
using Fields = SmallVector<Value *, 8>;

struct Field {
  Type *Ty;
  uint64_t Offset;
};

void layout(Type *Ty, uint64_t Base, const DataLayout &DL,
            SmallVectorImpl<Field> &Result) {
  if (auto *S = dyn_cast<StructType>(Ty)) {
    const StructLayout *Offsets = DL.getStructLayout(S);
    for (unsigned I = 0; I < S->getNumElements(); ++I)
      layout(S->getElementType(I), Base + Offsets->getElementOffset(I), DL,
             Result);
  } else if (auto *A = dyn_cast<ArrayType>(Ty)) {
    const uint64_t Stride =
        DL.getTypeAllocSize(A->getElementType()).getFixedValue();
    for (uint64_t I = 0; I < A->getNumElements(); ++I)
      layout(A->getElementType(), Base + I * Stride, DL, Result);
  } else {
    Result.push_back({Ty, Base});
  }
}

void flatten(Constant *C, Fields &Out) {
  Type *Ty = C->getType();
  if (!Ty->isAggregateType()) {
    Out.push_back(isa<UndefValue>(C) ? Constant::getNullValue(Ty) : C);
    return;
  }
  uint64_t Count = Ty->isStructTy() ? cast<StructType>(Ty)->getNumElements()
                                    : cast<ArrayType>(Ty)->getNumElements();
  for (uint64_t I = 0; I < Count; ++I)
    flatten(C->getAggregateElement(static_cast<unsigned>(I)), Out);
}

class ScalarAggregates {
  DenseMap<Value *, Fields> Values;
  DenseMap<Type *, SmallVector<Field, 8>> Layouts;
  const DataLayout &DL;
  IRBuilder<> B;

  const SmallVector<Field, 8> &fields(Type *Ty) {
    auto [It, New] = Layouts.try_emplace(Ty);
    if (New)
      layout(Ty, 0, DL, It->second);
    return It->second;
  }

  Fields get(Value *V) {
    if (!V->getType()->isAggregateType())
      return {V};
    if (auto *C = dyn_cast<Constant>(V)) {
      Fields Out;
      flatten(C, Out);
      return Out;
    }
    return Values.lookup(V);
  }

  size_t firstField(Type *Ty, ArrayRef<unsigned> Indices) {
    size_t First = 0;
    for (unsigned I : Indices) {
      if (auto *S = dyn_cast<StructType>(Ty)) {
        for (unsigned J = 0; J < I; ++J)
          First += fields(S->getElementType(J)).size();
        Ty = S->getElementType(I);
      } else {
        Ty = cast<ArrayType>(Ty)->getElementType();
        First += fields(Ty).size() * I;
      }
    }
    return First;
  }

public:
  ScalarAggregates(const DataLayout &Layout, LLVMContext &C)
      : DL(Layout), B(C) {}

  Error run(Function &F) {
    removeUnreachableBlocks(F);
    SmallVector<Instruction *> Work, Retire;
    SmallVector<PHINode *> Phis;
    for (BasicBlock *BB : ReversePostOrderTraversal<Function *>(&F)) {
      for (Instruction &I : *BB) {
        if (!(I.getType()->isAggregateType() ||
              llvm::any_of(I.operands(), [](Value *V) {
                return V->getType()->isAggregateType();
              })))
          continue;
        if (auto *P = dyn_cast<PHINode>(&I)) {
          B.SetInsertPoint(P);
          for (const Field &Leaf : fields(P->getType()))
            Values[P].push_back(
                B.CreatePHI(Leaf.Ty, P->getNumIncomingValues()));
          Phis.push_back(P);
        } else {
          Work.push_back(&I);
        }
        Retire.push_back(&I);
      }
    }
    for (Instruction *I : Work) {
      B.SetInsertPoint(I);
      Fields Out;
      if (auto *Load = dyn_cast<LoadInst>(I)) {
        for (const Field &Leaf : fields(I->getType())) {
          Value *Ptr =
              B.CreateConstGEP1_32(B.getInt8Ty(), Load->getPointerOperand(),
                                   static_cast<unsigned>(Leaf.Offset));
          Out.push_back(B.CreateAlignedLoad(
              Leaf.Ty, Ptr, commonAlignment(Load->getAlign(), Leaf.Offset),
              Load->isVolatile()));
        }
      } else if (auto *Store = dyn_cast<StoreInst>(I)) {
        Value *Aggregate = Store->getValueOperand();
        Fields Operands = get(Aggregate);
        const auto &Leaves = fields(Aggregate->getType());
        if (Operands.size() != Leaves.size())
          return createStringError("cannot expand aggregate store");
        for (size_t J = 0; J < Leaves.size(); ++J) {
          Value *Ptr =
              B.CreateConstGEP1_32(B.getInt8Ty(), Store->getPointerOperand(),
                                   static_cast<unsigned>(Leaves[J].Offset));
          B.CreateAlignedStore(
              Operands[J], Ptr,
              commonAlignment(Store->getAlign(), Leaves[J].Offset),
              Store->isVolatile());
        }
      } else if (auto *Insert = dyn_cast<InsertValueInst>(I)) {
        Out = get(Insert->getAggregateOperand());
        Fields Part = get(Insert->getInsertedValueOperand());
        size_t At = firstField(I->getType(), Insert->getIndices());
        if (At + Part.size() > Out.size())
          return createStringError("cannot expand inserted aggregate");
        llvm::copy(Part, Out.begin() + static_cast<ptrdiff_t>(At));
      } else if (auto *Extract = dyn_cast<ExtractValueInst>(I)) {
        Value *Src = Extract->getAggregateOperand();
        Fields All = get(Src);
        size_t At = firstField(Src->getType(), Extract->getIndices());
        size_t Count = fields(I->getType()).size();
        if (At + Count > All.size())
          return createStringError("cannot expand extracted aggregate");
        if (I->getType()->isAggregateType()) {
          auto Part = ArrayRef(All).slice(At, Count);
          Out.append(Part.begin(), Part.end());
        } else {
          I->replaceAllUsesWith(All[At]);
        }
      } else if (auto *Choice = dyn_cast<SelectInst>(I)) {
        Fields Then = get(Choice->getTrueValue()),
               Else = get(Choice->getFalseValue());
        if (Then.size() != Else.size())
          return createStringError("cannot expand aggregate selection");
        for (size_t J = 0; J < Then.size(); ++J)
          Out.push_back(
              B.CreateSelect(Choice->getCondition(), Then[J], Else[J]));
      } else if (auto *Freeze = dyn_cast<FreezeInst>(I)) {
        for (Value *V : get(Freeze->getOperand(0)))
          Out.push_back(B.CreateFreeze(V));
      } else {
        return createStringError("unsupported aggregate instruction: %s",
                                 I->getOpcodeName());
      }
      if (I->getType()->isAggregateType())
        Values[I] = std::move(Out);
    }
    for (PHINode *P : Phis) {
      for (unsigned I = 0; I < P->getNumIncomingValues(); ++I) {
        Fields V = get(P->getIncomingValue(I));
        if (V.size() != Values[P].size())
          return createStringError("cannot expand aggregate phi");
        for (size_t J = 0; J < V.size(); ++J)
          cast<PHINode>(Values[P][J])
              ->addIncoming(V[J], P->getIncomingBlock(I));
      }
    }
    for (Instruction *I : Retire)
      I->dropAllReferences();
    for (Instruction *I : Retire)
      I->eraseFromParent();
    return Error::success();
  }
};
} // namespace

Error adapx::legalizeAggregates(Module &M) {
  for (Function &F : M)
    if (!F.isDeclaration())
      if (Error E = ScalarAggregates(M.getDataLayout(), M.getContext()).run(F))
        return E;
  return Error::success();
}
