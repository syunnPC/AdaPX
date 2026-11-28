// SPDX-License-Identifier: Apache-2.0

#include "IntegerLegalization.h"
#include "BankLegalization.h"
#include "Legalization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/Module.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Scalar/EarlyCSE.h"
#include "llvm/Transforms/Utils/Local.h"

using namespace llvm;

namespace {
using Words = SmallVector<Value *, 4>;

unsigned width(Type *T) {
  auto *IT = dyn_cast<IntegerType>(T);
  return IT ? IT->getBitWidth() : 0;
}

bool needsWords(Type *T) {
  unsigned N = width(T);
  return N && N != 1 && N != 8 && N != 16 && N != 32;
}

unsigned wordCount(unsigned Bits) { return (Bits + 31) / 32; }

bool indirect(Type *T) {
  return needsWords(T) || T->isAggregateType() || isa<FixedVectorType>(T);
}

bool wideSignature(FunctionType *Type) {
  return indirect(Type->getReturnType()) ||
         llvm::any_of(Type->params(), indirect);
}

FunctionType *indirectSignature(FunctionType *FT) {
  LLVMContext &Context = FT->getContext();
  Type *Ptr = PointerType::getUnqual(Context);
  SmallVector<Type *> Params;
  Type *Return = FT->getReturnType();
  if (indirect(Return)) {
    Params.push_back(Ptr);
    Return = Type::getVoidTy(Context);
  }
  for (Type *T : FT->params())
    Params.push_back(indirect(T) ? Ptr : T);
  return FunctionType::get(Return, Params, FT->isVarArg());
}

void lowerCallingConvention(Module &M) {
  SmallVector<Function *> Replace;
  SmallVector<CallInst *> Calls;
  for (Function &F : M) {
    if (!F.isIntrinsic() && wideSignature(F.getFunctionType()))
      Replace.push_back(&F);
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<CallInst>(&I))
        if (wideSignature(Call->getFunctionType()) &&
            !(Call->getCalledFunction() &&
              Call->getCalledFunction()->isIntrinsic()))
          Calls.push_back(Call);
  }
  for (CallInst *Old : Calls) {
    IRBuilder<> Entry(
        &*Old->getFunction()->getEntryBlock().getFirstInsertionPt());
    IRBuilder<> B(Old);
    SmallVector<Value *> Args;
    const bool WideResult = indirect(Old->getType());
    if (WideResult)
      Args.push_back(Entry.CreateAlloca(Old->getType()));
    for (Value *Arg : Old->args()) {
      if (indirect(Arg->getType())) {
        Value *Storage = Entry.CreateAlloca(Arg->getType());
        B.CreateStore(Arg, Storage);
        Args.push_back(Storage);
      } else {
        Args.push_back(Arg);
      }
    }
    auto *New = B.CreateCall(indirectSignature(Old->getFunctionType()),
                             Old->getCalledOperand(), Args);
    New->setCallingConv(Old->getCallingConv());
    if (!Old->getType()->isVoidTy())
      Old->replaceAllUsesWith(WideResult
                                  ? B.CreateLoad(Old->getType(), Args.front())
                                  : static_cast<Value *>(New));
    Old->eraseFromParent();
  }
  for (Function *Old : Replace) {
    Function *New =
        Function::Create(indirectSignature(Old->getFunctionType()),
                         Old->getLinkage(), Old->getAddressSpace(), "", &M);
    New->takeName(Old);
    New->setCallingConv(Old->getCallingConv());
    if (!Old->isDeclaration()) {
      New->splice(New->end(), Old);
      IRBuilder<> Entry(&*New->getEntryBlock().getFirstInsertionPt());
      auto Param = New->arg_begin();
      if (indirect(Old->getReturnType())) {
        Value *Result = &*Param++;
        for (BasicBlock &BB : *New) {
          if (auto *Ret = dyn_cast<ReturnInst>(BB.getTerminator())) {
            IRBuilder<> Exit(Ret);
            Exit.CreateStore(Ret->getReturnValue(), Result);
            Exit.CreateRetVoid();
            Ret->eraseFromParent();
          }
        }
      }
      for (Argument &Arg : Old->args()) {
        Value *V = &*Param++;
        Arg.replaceAllUsesWith(
            indirect(Arg.getType()) ? Entry.CreateLoad(Arg.getType(), V) : V);
      }
    }
    Old->replaceAllUsesWith(New);
    Old->eraseFromParent();
  }
}

class IntegerLowering {
  IRBuilder<> B;
  DenseMap<Value *, Words> Values;
  SmallVector<Instruction *> Retired;
  SmallVector<PHINode *> Phis;
  Instruction *ConstantAnchor = nullptr;

  bool prepareWords(Value *V) {
    if (!needsWords(V->getType()) || isa<ConstantInt, UndefValue>(V) ||
        Values.contains(V))
      return true;
    auto *Expression = dyn_cast<ConstantExpr>(V);
    if (!Expression)
      return false;
    for (Value *Operand : Expression->operands())
      if (!prepareWords(Operand))
        return false;

    // A relocation is constant throughout the function. Entry placement
    // dominates every use, including the incoming edge of a word phi.
    IRBuilderBase::InsertPointGuard Position(B);
    auto *Materialized = Expression->getAsInstruction();
    Materialized->insertBefore(ConstantAnchor->getIterator());
    B.SetInsertPoint(Materialized);
    if (!lower(*Materialized))
      return false;
    Values[V] = Values.lookup(Materialized);
    return true;
  }

  Words words(Value *V) {
    unsigned Bits = width(V->getType());
    if (!needsWords(V->getType()))
      return {B.CreateZExtOrTrunc(V, B.getInt32Ty())};
    if (auto *C = dyn_cast<ConstantInt>(V)) {
      Words R;
      for (unsigned I = 0; I < Bits; I += 32) {
        auto Part =
            C->getValue().extractBitsAsZExtValue(std::min(32U, Bits - I), I);
        R.push_back(B.getInt32(static_cast<uint32_t>(Part)));
      }
      return R;
    }
    if (isa<UndefValue>(V))
      return Words(wordCount(Bits), B.getInt32(0));
    return Values.lookup(V);
  }

  void mask(Words &R, unsigned Bits) {
    if (Bits % 32)
      R.back() = B.CreateAnd(R.back(), UINT32_MAX >> (32 - Bits % 32));
  }

  Value *signWord(Value *Top, unsigned Bits) {
    if (Bits % 32) {
      const unsigned Pad = 32 - Bits % 32;
      Top = B.CreateAShr(B.CreateShl(Top, Pad), Pad);
    }
    return Top;
  }

  Words add(const Words &A, const Words &C, bool Subtract) {
    Words R;
    Value *Carry = B.getFalse();
    for (unsigned I = 0; I < A.size(); ++I) {
      Value *V = Subtract ? B.CreateSub(A[I], C[I]) : B.CreateAdd(A[I], C[I]);
      Value *K = B.CreateZExt(Carry, B.getInt32Ty());
      Value *Sum = Subtract ? B.CreateSub(V, K) : B.CreateAdd(V, K);
      if (I + 1 < A.size()) {
        Value *First =
            Subtract ? B.CreateICmpULT(A[I], C[I]) : B.CreateICmpULT(V, A[I]);
        Value *Second =
            Subtract ? B.CreateICmpULT(V, K) : B.CreateICmpULT(Sum, V);
        Carry = B.CreateOr(First, Second);
      }
      R.push_back(Sum);
    }
    return R;
  }

  Value *highProduct(Value *A, Value *C) {
    Value *AL = B.CreateAnd(A, 65535);
    Value *AH = B.CreateLShr(A, 16);
    Value *CL = B.CreateAnd(C, 65535);
    Value *CH = B.CreateLShr(C, 16);
    Value *T =
        B.CreateAdd(B.CreateMul(AH, CL), B.CreateLShr(B.CreateMul(AL, CL), 16));
    Value *U = B.CreateAdd(B.CreateMul(AL, CH), B.CreateAnd(T, 65535));
    return B.CreateAdd(B.CreateMul(AH, CH),
                       B.CreateAdd(B.CreateLShr(T, 16), B.CreateLShr(U, 16)));
  }

  Words multiply(const Words &A, const Words &C) {
    Words R(A.size(), B.getInt32(0));
    for (size_t I = 0; I < A.size(); ++I)
      for (size_t J = 0; I + J < A.size(); ++J) {
        Words Partial(A.size(), B.getInt32(0));
        Partial[I + J] = B.CreateMul(A[I], C[J]);
        if (I + J + 1 < A.size())
          Partial[I + J + 1] = highProduct(A[I], C[J]);
        R = add(R, Partial, false);
      }
    return R;
  }

  Words shift(const Words &A, unsigned Distance, unsigned Opcode,
              unsigned Bits) {
    const bool Left = Opcode == Instruction::Shl;
    Words Src = A;
    Value *Fill = B.getInt32(0);
    if (Opcode == Instruction::AShr) {
      Src.back() = signWord(Src.back(), Bits);
      Fill = B.CreateAShr(Src.back(), 31);
    }
    auto Get = [&](int64_t Index) -> Value * {
      return Index >= 0 && static_cast<size_t>(Index) < Src.size()
                 ? Src[static_cast<size_t>(Index)]
                 : Fill;
    };
    Words R;
    for (size_t I = 0; I < Src.size(); ++I) {
      int64_t From = static_cast<int64_t>(I) +
                     (Left ? -1 : 1) * static_cast<int64_t>(Distance / 32);
      Value *Part = Get(From);
      unsigned K = Distance % 32;
      if (K) {
        Value *Adjacent = Get(From + (Left ? -1 : 1));
        Part = Left ? B.CreateOr(B.CreateShl(Part, K),
                                 B.CreateLShr(Adjacent, 32 - K))
                    : B.CreateOr(B.CreateLShr(Part, K),
                                 B.CreateShl(Adjacent, 32 - K));
      }
      R.push_back(Part);
    }
    mask(R, Bits);
    return R;
  }

  Words select(Value *Cond, const Words &Then, const Words &Else) {
    Words R;
    for (size_t I = 0; I < Then.size(); ++I)
      R.push_back(B.CreateSelect(Cond, Then[I], Else[I]));
    return R;
  }

  Value *compare(CmpInst::Predicate P, const Words &A, const Words &C,
                 unsigned Bits) {
    if (CmpInst::isEquality(P)) {
      Value *Equal = B.getTrue();
      for (size_t I = 0; I < A.size(); ++I)
        Equal = B.CreateAnd(Equal, B.CreateICmpEQ(A[I], C[I]));
      return P == CmpInst::ICMP_EQ ? Equal : B.CreateNot(Equal);
    }
    Value *Result = B.getInt1(CmpInst::isTrueWhenEqual(P));
    auto Strict = CmpInst::getStrictPredicate(P);
    for (size_t I = 0; I < A.size(); ++I) {
      Value *L = A[I], *R = C[I];
      bool Signed = CmpInst::isSigned(P) && I + 1 == A.size();
      if (Signed) {
        L = signWord(L, Bits);
        R = signWord(R, Bits);
      }
      Value *Higher = B.CreateICmp(
          Signed ? Strict : ICmpInst::getUnsignedPredicate(Strict), L, R);
      Result = B.CreateSelect(B.CreateICmpEQ(L, R), Result, Higher);
    }
    return Result;
  }

  Words memory(Value *Ptr, unsigned Bits, Align Alignment, bool Volatile,
               const Words *Stored) {
    Words R(wordCount(Bits), B.getInt32(0));
    const unsigned Bytes = (Bits + 7) / 8;
    for (unsigned Offset = 0; Offset < Bytes;) {
      const unsigned Left = Bytes - Offset;
      const unsigned Size = Left >= 4 ? 4 : Left >= 2 ? 2 : 1;
      Type *T = B.getIntNTy(Size * 8);
      Value *Addr = B.CreateConstGEP1_32(B.getInt8Ty(), Ptr, Offset);
      Align A = commonAlignment(Alignment, Offset);
      unsigned Shift = Offset % 4 * 8;
      if (Stored) {
        Value *V = B.CreateLShr((*Stored)[Offset / 4], Shift);
        B.CreateAlignedStore(B.CreateTruncOrBitCast(V, T), Addr, A, Volatile);
      } else {
        Value *V = B.CreateZExtOrTrunc(
            B.CreateAlignedLoad(T, Addr, A, Volatile), B.getInt32Ty());
        R[Offset / 4] = B.CreateOr(R[Offset / 4], B.CreateShl(V, Shift));
      }
      Offset += Size;
    }
    mask(R, Bits);
    return R;
  }

  Words divide(const Words &A, const Words &C, unsigned Bits, unsigned Opcode) {
    Module *M = B.GetInsertBlock()->getModule();
    const bool Signed =
        Opcode == Instruction::SDiv || Opcode == Instruction::SRem;
    const bool Remainder =
        Opcode == Instruction::SRem || Opcode == Instruction::URem;
    auto *Ptr = B.getPtrTy();
    SmallVector<Type *> Params(2 * A.size() + 1, B.getInt32Ty());
    Params[0] = Ptr;
    std::string Name = (Twine("__adapx.") + Instruction::getOpcodeName(Opcode) +
                        ".i" + Twine(Bits))
                           .str();
    Function *Helper = M->getFunction(Name);
    if (!Helper) {
      Helper = Function::Create(FunctionType::get(B.getVoidTy(), Params, false),
                                Function::PrivateLinkage, Name, *M);
      IRBuilderBase::InsertPointGuard Guard(B);
      BasicBlock *Entry = BasicBlock::Create(M->getContext(), "entry", Helper);
      BasicBlock *Loop = BasicBlock::Create(M->getContext(), "divide", Helper);
      BasicBlock *Exit = BasicBlock::Create(M->getContext(), "done", Helper);
      B.SetInsertPoint(Entry);
      auto Arg = Helper->arg_begin();
      Value *Out = &*Arg++;
      Words Dividend, Divisor;
      for (size_t I = 0; I < A.size(); ++I)
        Dividend.push_back(&*Arg++);
      for (size_t I = 0; I < A.size(); ++I)
        Divisor.push_back(&*Arg++);
      Words Zeros(A.size(), B.getInt32(0));
      Value *Negative = B.getFalse();
      if (Signed) {
        Value *L = B.CreateIsNeg(signWord(Dividend.back(), Bits));
        Value *R = B.CreateIsNeg(signWord(Divisor.back(), Bits));
        Dividend = select(L, add(Zeros, Dividend, true), Dividend);
        Divisor = select(R, add(Zeros, Divisor, true), Divisor);
        mask(Dividend, Bits);
        mask(Divisor, Bits);
        Negative = Remainder ? L : B.CreateXor(L, R);
      }
      B.CreateBr(Loop);
      B.SetInsertPoint(Loop);
      PHINode *Count = B.CreatePHI(B.getInt32Ty(), 2);
      Count->addIncoming(B.getInt32(Bits), Entry);
      Words Quot, Rem;
      for (size_t I = 0; I < A.size(); ++I) {
        auto *Q = B.CreatePHI(B.getInt32Ty(), 2);
        Q->addIncoming(Dividend[I], Entry);
        Quot.push_back(Q);
        auto *R = B.CreatePHI(B.getInt32Ty(), 2);
        R->addIncoming(Zeros[I], Entry);
        Rem.push_back(R);
      }
      Value *HighQ = B.CreateLShr(Quot.back(), (Bits - 1) % 32);
      Value *HighR = B.CreateTrunc(B.CreateLShr(Rem.back(), (Bits - 1) % 32),
                                   B.getInt1Ty());
      Words NewQ = shift(Quot, 1, Instruction::Shl, Bits);
      Words NewR = shift(Rem, 1, Instruction::Shl, Bits);
      NewR.front() = B.CreateOr(NewR.front(), HighQ);
      Value *Take =
          B.CreateOr(HighR, compare(CmpInst::ICMP_UGE, NewR, Divisor, Bits));
      NewR = select(Take, add(NewR, Divisor, true), NewR);
      mask(NewR, Bits);
      NewQ.front() =
          B.CreateOr(NewQ.front(), B.CreateZExt(Take, B.getInt32Ty()));
      Value *Next = B.CreateSub(Count, B.getInt32(1));
      for (size_t I = 0; I < A.size(); ++I) {
        cast<PHINode>(Quot[I])->addIncoming(NewQ[I], Loop);
        cast<PHINode>(Rem[I])->addIncoming(NewR[I], Loop);
      }
      Count->addIncoming(Next, Loop);
      B.CreateCondBr(B.CreateIsNull(Next), Exit, Loop);
      B.SetInsertPoint(Exit);
      Words Result = Remainder ? NewR : NewQ;
      if (Signed)
        Result = select(Negative, add(Zeros, Result, true), Result);
      memory(Out, Bits, Align(4), false, &Result);
      B.CreateRetVoid();
    }
    IRBuilder<> Entry(&*B.GetInsertBlock()
                            ->getParent()
                            ->getEntryBlock()
                            .getFirstInsertionPt());
    Value *Tmp = Entry.CreateAlloca(ArrayType::get(B.getInt32Ty(), A.size()));
    SmallVector<Value *> Args{Tmp};
    Args.append(A.begin(), A.end());
    Args.append(C.begin(), C.end());
    B.CreateCall(Helper, Args);
    return memory(Tmp, Bits, Align(4), false, nullptr);
  }

  bool lower(Instruction &I) {
    auto *Op = dyn_cast<BinaryOperator>(&I);
    unsigned Bits = width(I.getType());
    Words R;
    if (auto *L = dyn_cast<LoadInst>(&I)) {
      if (L->isAtomic())
        return false;
      R = memory(L->getPointerOperand(), Bits, L->getAlign(), L->isVolatile(),
                 nullptr);
    } else if (auto *S = dyn_cast<StoreInst>(&I)) {
      if (S->isAtomic())
        return false;
      Words V = words(S->getValueOperand());
      memory(S->getPointerOperand(), width(S->getValueOperand()->getType()),
             S->getAlign(), S->isVolatile(), &V);
    } else if (auto *Comparison = dyn_cast<ICmpInst>(&I)) {
      I.replaceAllUsesWith(
          compare(Comparison->getPredicate(), words(Comparison->getOperand(0)),
                  words(Comparison->getOperand(1)),
                  width(Comparison->getOperand(0)->getType())));
    } else if (auto *Choice = dyn_cast<SelectInst>(&I)) {
      R = select(Choice->getCondition(), words(Choice->getTrueValue()),
                 words(Choice->getFalseValue()));
    } else if (auto *G = dyn_cast<GetElementPtrInst>(&I)) {
      for (Use &Index : G->indices())
        if (needsWords(Index->getType()))
          Index.set(words(Index.get()).front());
      return true;
    } else if (auto *Cast = dyn_cast<CastInst>(&I)) {
      Value *Source = Cast->getOperand(0);
      switch (Cast->getOpcode()) {
      case Instruction::BitCast: {
        if (!Source->getType()->isFloatingPointTy() &&
            !I.getType()->isFloatingPointTy())
          return false;
        Module &M = *I.getModule();
        auto emit = [&](FunctionCallee Callee, ArrayRef<Value *> Args) {
          auto *Call = B.CreateCall(Callee, Args);
          Call->setDoesNotAccessMemory();
          Call->setDoesNotThrow();
          Call->addFnAttr(Attribute::WillReturn);
          return Call;
        };
        if (Bits) {
          Type *FloatType = Source->getType();
          auto *Signature = FunctionType::get(
              B.getInt32Ty(), {FloatType, B.getInt32Ty()}, false);
          auto Extract = M.getOrInsertFunction(
              (Twine("__adapx.float.extract.") + Twine(FloatType->getTypeID()))
                  .str(),
              Signature);
          for (unsigned Word = 0; Word < wordCount(Bits); ++Word)
            R.push_back(emit(Extract, {Source, B.getInt32(Word)}));
        } else {
          Words V = words(Source);
          Type *FloatType = I.getType();
          SmallVector<Type *> Parameters(V.size(), B.getInt32Ty());
          auto *Signature = FunctionType::get(FloatType, Parameters, false);
          auto Pack = M.getOrInsertFunction(
              (Twine("__adapx.float.pack.") + Twine(FloatType->getTypeID()))
                  .str(),
              Signature);
          I.replaceAllUsesWith(emit(Pack, V));
        }
        break;
      }
      case Instruction::PtrToInt:
        R.assign(wordCount(Bits), B.getInt32(0));
        R[0] = B.CreatePtrToInt(Source, B.getInt32Ty());
        break;
      case Instruction::IntToPtr:
        I.replaceAllUsesWith(B.CreateIntToPtr(words(Source)[0], I.getType()));
        break;
      case Instruction::SExt:
      case Instruction::ZExt:
      case Instruction::Trunc: {
        R = words(Source);
        Value *Pad = B.getInt32(0);
        if (Cast->getOpcode() == Instruction::SExt) {
          R.back() = signWord(R.back(), width(Source->getType()));
          Pad = B.CreateAShr(R.back(), 31);
        }
        R.resize(wordCount(Bits), Pad);
        if (!needsWords(I.getType())) {
          I.replaceAllUsesWith(B.CreateTruncOrBitCast(R.front(), I.getType()));
          R.clear();
        }
        break;
      }
      default:
        return false;
      }
    } else if (Op) {
      Words A = words(I.getOperand(0)), C = words(I.getOperand(1));
      switch (I.getOpcode()) {
      case Instruction::Add:
      case Instruction::Sub:
        R = add(A, C, I.getOpcode() == Instruction::Sub);
        break;
      case Instruction::SDiv:
      case Instruction::SRem:
      case Instruction::UDiv:
      case Instruction::URem:
        R = divide(A, C, Bits, I.getOpcode());
        break;
      case Instruction::Mul:
        R = multiply(A, C);
        break;
      case Instruction::Shl:
      case Instruction::LShr:
      case Instruction::AShr:
        if (auto *Distance = dyn_cast<ConstantInt>(I.getOperand(1))) {
          R = shift(A, static_cast<unsigned>(Distance->getLimitedValue(Bits)),
                    I.getOpcode(), Bits);
        } else {
          R = A;
          for (unsigned K = 1; K < Bits; K *= 2) {
            Value *Take =
                B.CreateICmpNE(B.CreateAnd(C.front(), K), B.getInt32(0));
            R = select(Take, shift(R, K, I.getOpcode(), Bits), R);
          }
        }
        break;
      case Instruction::And:
      case Instruction::Or:
      case Instruction::Xor:
        for (size_t J = 0; J < A.size(); ++J)
          R.push_back(B.CreateBinOp(Op->getOpcode(), A[J], C[J]));
        break;
      default:
        return false;
      }
    } else if (auto *Freeze = dyn_cast<FreezeInst>(&I)) {
      R = words(Freeze->getOperand(0));
    } else {
      return false;
    }
    if (!R.empty()) {
      mask(R, Bits);
      Values[&I] = std::move(R);
    }
    Retired.push_back(&I);
    return true;
  }

public:
  explicit IntegerLowering(LLVMContext &C) : B(C) {}

  Error run(Function &F) {
    removeUnreachableBlocks(F);
    ConstantAnchor = &*F.getEntryBlock().getFirstInsertionPt();
    SmallVector<Instruction *> Work;
    for (BasicBlock *BB : ReversePostOrderTraversal<Function *>(&F))
      for (Instruction &I : *BB) {
        if (!needsWords(I.getType()) &&
            !llvm::any_of(I.operands(),
                          [](Value *V) { return needsWords(V->getType()); }))
          continue;
        if (auto *P = dyn_cast<PHINode>(&I)) {
          B.SetInsertPoint(P);
          Words &R = Values[P];
          for (unsigned J = 0; J < wordCount(width(P->getType())); ++J)
            R.push_back(B.CreatePHI(B.getInt32Ty(), P->getNumIncomingValues()));
          Phis.push_back(P);
          Retired.push_back(P);
        } else {
          Work.push_back(&I);
        }
      }
    for (Instruction *I : Work) {
      B.SetInsertPoint(I);
      for (Value *V : I->operands())
        if (!prepareWords(V))
          return createStringError("cannot split integer operand in %s",
                                   I->getOpcodeName());
      if (!lower(*I))
        return createStringError(
            "unsupported multiword integer instruction: %s",
            I->getOpcodeName());
    }
    for (PHINode *P : Phis)
      for (unsigned J = 0; J < P->getNumIncomingValues(); ++J) {
        BasicBlock *Pred = P->getIncomingBlock(J);
        B.SetInsertPoint(Pred->getTerminator());
        if (!prepareWords(P->getIncomingValue(J)))
          return createStringError("unsupported integer phi input");
        Words R = words(P->getIncomingValue(J));
        if (R.empty())
          return createStringError("unsupported integer phi input");
        for (size_t K = 0; K < R.size(); ++K)
          cast<PHINode>(Values[P][K])->addIncoming(R[K], Pred);
      }
    for (Instruction *I : Retired)
      I->dropAllReferences();
    for (Instruction *I : Retired)
      I->eraseFromParent();
    return Error::success();
  }
};
} // namespace

void adapx::legalizeValueArguments(Module &M) { lowerCallingConvention(M); }

Error adapx::legalizeIntegers(Module &M) {
  if (Error E = legalizeAggregates(M))
    return E;
  if (Error E = legalizeByteOrder(M))
    return E;
  if (Error E = legalizeBankAccesses(M))
    return E;
  PassBuilder Builder;
  FunctionAnalysisManager Analyses;
  Builder.registerFunctionAnalyses(Analyses);
  EarlyCSEPass RemoveDuplicates;
  for (Function &F : M) {
    if (F.isDeclaration())
      continue;
    if (Error E = IntegerLowering(M.getContext()).run(F))
      return E;
    for (BasicBlock &Block : F)
      SimplifyInstructionsInBlock(&Block);
    RemoveDuplicates.run(F, Analyses);
  }
  return Error::success();
}
