// SPDX-License-Identifier: Apache-2.0

#include "ScalableVectorLegalization.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/TargetTransformInfoImpl.h"
#include "llvm/CodeGen/ExpandVectorPredication.h"
#include "llvm/IR/GlobalAlias.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/Verifier.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Scalar/ScalarizeMaskedMemIntrin.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include <algorithm>
#include <limits>

using namespace llvm;

namespace {

class FixedTypes : public ValueMapTypeRemapper, public ValueMaterializer {
  unsigned Scale;
  ValueToValueMapTy &Values;
  DenseMap<Type *, Type *> Mapped;

public:
  FixedTypes(unsigned ChosenScale, ValueToValueMapTy &Mapping)
      : Scale(ChosenScale), Values(Mapping) {}

  Type *remapType(Type *T) override {
    if (auto It = Mapped.find(T); It != Mapped.end())
      return It->second;
    Type *New = T;
    if (auto *V = dyn_cast<ScalableVectorType>(T)) {
      New = FixedVectorType::get(V->getElementType(),
                                 Scale * V->getMinNumElements());
    } else if (auto *A = dyn_cast<ArrayType>(T)) {
      Type *Elt = remapType(A->getElementType());
      if (Elt != A->getElementType())
        New = ArrayType::get(Elt, A->getNumElements());
    } else if (auto *F = dyn_cast<FunctionType>(T)) {
      SmallVector<Type *> Args;
      for (Type *Arg : F->params())
        Args.push_back(remapType(Arg));
      New =
          FunctionType::get(remapType(F->getReturnType()), Args, F->isVarArg());
    } else if (auto *S = dyn_cast<StructType>(T); S && !S->isOpaque()) {
      SmallVector<Type *> Elts;
      for (Type *Elt : S->elements())
        Elts.push_back(remapType(Elt));
      if (ArrayRef(Elts) != S->elements()) {
        if (S->isLiteral()) {
          New = StructType::get(T->getContext(), Elts, S->isPacked());
        } else {
          auto *Named = StructType::create(T->getContext(), S->getName());
          Named->setBody(Elts, S->isPacked());
          New = Named;
        }
      }
    }
    return Mapped[T] = New;
  }

  Value *materialize(Value *V) override {
    auto *C = dyn_cast<Constant>(V);
    if (!C)
      return nullptr;
    if (auto *GEP = dyn_cast<GEPOperator>(C)) {
      Type *Source = GEP->getSourceElementType();
      Type *Fixed = remapType(Source);
      if (Fixed != Source) {
        SmallVector<Constant *> Ops;
        for (Value *Op : C->operands())
          Ops.push_back(
              MapValue(cast<Constant>(Op), Values, RF_None, this, this));
        return ConstantExpr::getGetElementPtr(
            Fixed, Ops.front(), ArrayRef(Ops).drop_front(),
            GEP->getNoWrapFlags(), GEP->getInRange());
      }
    }
    if (isa<ScalableVectorType>(C->getType()))
      if (Constant *Lane = C->getSplatValue())
        return ConstantVector::getSplat(
            cast<VectorType>(remapType(C->getType()))->getElementCount(),
            MapValue(Lane, Values, RF_None, this, this));
    return nullptr;
  }
};

std::optional<Attribute> scaleRange(const Function &F) {
  if (!F.hasFnAttribute(Attribute::VScaleRange))
    return std::nullopt;
  return F.getFnAttribute(Attribute::VScaleRange);
}

class ModuleShape {
  SmallPtrSet<Type *, 32> Seen;
  SmallPtrSet<const Constant *, 32> Constants;
  unsigned LargestMinimum = 1;

public:
  bool RequiresClone = false;
  bool RequiresLowering = false;
  unsigned Scale = 1;
  unsigned Maximum = std::numeric_limits<unsigned>::max();

  void type(Type *T) {
    if (!T || !Seen.insert(T).second)
      return;
    if (auto *V = dyn_cast<ScalableVectorType>(T)) {
      RequiresClone = true;
      LargestMinimum = std::max(LargestMinimum, V->getMinNumElements());
    }
    for (Type *Sub : T->subtypes())
      type(Sub);
  }

  void value(const Value *V) {
    type(V->getType());
    const auto *C = dyn_cast<Constant>(V);
    if (!C || isa<GlobalValue>(C) || !Constants.insert(C).second)
      return;
    if (const auto *GEP = dyn_cast<GEPOperator>(C))
      type(GEP->getSourceElementType());
    for (const Value *Op : C->operands())
      value(Op);
  }

  explicit ModuleShape(const Module &M) {
    for (const GlobalVariable &G : M.globals()) {
      type(G.getValueType());
      if (G.hasInitializer())
        value(G.getInitializer());
    }
    for (const GlobalAlias &A : M.aliases()) {
      type(A.getValueType());
      value(A.getAliasee());
    }
    for (const Function &F : M) {
      type(F.getFunctionType());
      if (auto Range = scaleRange(F)) {
        Scale = std::max(Scale, Range->getVScaleRangeMin());
        Maximum =
            std::min(Maximum, Range->getVScaleRangeMax().value_or(Maximum));
      }
      for (const Instruction &I : instructions(F)) {
        type(I.getType());
        for (const Value *V : I.operands())
          value(V);
        if (auto *A = dyn_cast<AllocaInst>(&I))
          type(A->getAllocatedType());
        if (auto *G = dyn_cast<GetElementPtrInst>(&I))
          type(G->getSourceElementType());
        if (const auto *Call = dyn_cast<IntrinsicInst>(&I)) {
          RequiresLowering |= needsLowering(Call->getIntrinsicID());
          if (isa<VPIntrinsic>(Call))
            RequiresLowering = true;
        }
      }
    }
  }

  bool fits() const {
    return Scale <= Maximum && uint64_t{Scale} * LargestMinimum <= 65536 * 8;
  }

  static bool needsLowering(Intrinsic::ID Id) {
    switch (Id) {
    case Intrinsic::vscale:
    case Intrinsic::stepvector:
    case Intrinsic::get_active_lane_mask:
    case Intrinsic::experimental_get_vector_length:
    case Intrinsic::vector_reverse:
    case Intrinsic::vector_splice:
    case Intrinsic::vector_extract:
    case Intrinsic::vector_insert:
    case Intrinsic::experimental_vector_compress:
    case Intrinsic::masked_load:
    case Intrinsic::masked_store:
    case Intrinsic::masked_gather:
    case Intrinsic::masked_scatter:
    case Intrinsic::masked_expandload:
    case Intrinsic::masked_compressstore:
      return true;
    default:
      return (Id >= Intrinsic::vector_interleave2 &&
              Id <= Intrinsic::vector_interleave8) ||
             (Id >= Intrinsic::vector_deinterleave2 &&
              Id <= Intrinsic::vector_deinterleave8);
    }
  }
};

void copyComdat(GlobalObject &To, const GlobalObject &From) {
  if (const Comdat *Old = From.getComdat()) {
    auto *Group = To.getParent()->getOrInsertComdat(Old->getName());
    Group->setSelectionKind(Old->getSelectionKind());
    To.setComdat(Group);
  }
}

Expected<std::unique_ptr<Module>> cloneFixed(const Module &M, FixedTypes &Types,
                                             ValueToValueMapTy &Map) {
  auto Result =
      std::make_unique<Module>(M.getModuleIdentifier(), M.getContext());
  Result->setSourceFileName(M.getSourceFileName());
  Result->setDataLayout(M.getDataLayout());
  Result->setTargetTriple(M.getTargetTriple());
  Result->setModuleInlineAsm(M.getModuleInlineAsm());
  for (const GlobalVariable &G : M.globals()) {
    auto *New = new GlobalVariable(
        *Result, Types.remapType(G.getValueType()), G.isConstant(),
        G.getLinkage(), nullptr, G.getName(), nullptr, G.getThreadLocalMode(),
        G.getAddressSpace(), G.isExternallyInitialized());
    New->copyAttributesFrom(&G);
    copyComdat(*New, G);
    Map[&G] = New;
  }
  for (const GlobalAlias &A : M.aliases()) {
    auto *New = GlobalAlias::create(Types.remapType(A.getValueType()),
                                    A.getAddressSpace(), A.getLinkage(),
                                    A.getName(), Result.get());
    New->copyAttributesFrom(&A);
    Map[&A] = New;
  }
  for (const Function &F : M) {
    auto *FT = cast<FunctionType>(Types.remapType(F.getFunctionType()));
    Function *New;
    if (F.isIntrinsic()) {
      SmallVector<Type *> Overloads;
      if (!Intrinsic::getIntrinsicSignature(F.getIntrinsicID(),
                                            F.getFunctionType(), Overloads))
        return createStringError("cannot specialize intrinsic " + F.getName());
      for (Type *&Ty : Overloads)
        Ty = Types.remapType(Ty);
      New = Intrinsic::getOrInsertDeclaration(Result.get(), F.getIntrinsicID(),
                                              Overloads);
      if (New->getFunctionType() != FT)
        return createStringError("intrinsic has no fixed-vector form: " +
                                 F.getName());
    } else {
      New = Function::Create(FT, F.getLinkage(), F.getAddressSpace(),
                             F.getName(), Result.get());
      New->copyAttributesFrom(&F);
      copyComdat(*New, F);
    }
    Map[&F] = New;
  }

  for (const Function &F : M) {
    auto &New = *cast<Function>(Map[&F]);
    if (F.isDeclaration()) {
      if (!F.isIntrinsic())
        CloneFunctionAttributesInto(&New, &F, Map, true, &Types, &Types);
      continue;
    }
    for (const Argument &A : F.args()) {
      auto *Arg = New.getArg(A.getArgNo());
      Arg->setName(A.getName());
      Map[&A] = Arg;
    }
    SmallVector<ReturnInst *> Returns;
    CloneFunctionInto(&New, &F, Map, CloneFunctionChangeType::ClonedModule,
                      Returns, "", nullptr, &Types, &Types);
    New.removeFnAttr(Attribute::VScaleRange);
  }
  for (const GlobalVariable &G : M.globals()) {
    auto &New = *cast<GlobalVariable>(Map[&G]);
    if (G.hasInitializer())
      New.setInitializer(
          MapValue(G.getInitializer(), Map, RF_None, &Types, &Types));
    SmallVector<std::pair<unsigned, MDNode *>> Metadata;
    G.getAllMetadata(Metadata);
    for (auto [Kind, MD] : Metadata)
      New.addMetadata(Kind, *MapMetadata(MD, Map, RF_None, &Types, &Types));
  }
  for (const GlobalAlias &A : M.aliases())
    cast<GlobalAlias>(Map[&A])->setAliasee(
        MapValue(A.getAliasee(), Map, RF_None, &Types, &Types));
  for (const NamedMDNode &N : M.named_metadata()) {
    auto *Dest = Result->getOrInsertNamedMetadata(N.getName());
    for (const MDNode *MD : N.operands())
      Dest->addOperand(MapMetadata(MD, Map, RF_None, &Types, &Types));
  }
  return Result;
}

Value *laneMask(IRBuilder<> &B, IntrinsicInst &I) {
  auto *Mask = cast<FixedVectorType>(I.getType());
  Value *Start = I.getArgOperand(0);
  Value *Stop = I.getArgOperand(1);
  auto *Index = cast<IntegerType>(Start->getType());
  Value *Forward = B.CreateICmpULT(Start, Stop);
  Value *Count = B.CreateSub(Stop, Start);
  Value *Out = PoisonValue::get(Mask);
  for (unsigned Lane = 0; Lane < Mask->getNumElements(); ++Lane) {
    APInt Exact(64, Lane);
    Value *Active = B.getFalse();
    if (Exact.getActiveBits() <= Index->getBitWidth())
      Active = B.CreateAnd(
          Forward, B.CreateICmpULT(ConstantInt::get(Index, Lane), Count));
    Out = B.CreateInsertElement(Out, Active, Lane);
  }
  return Out;
}

Value *vectorLength(IRBuilder<> &B, IntrinsicInst &I, unsigned Scale) {
  Value *Trip = I.getArgOperand(0);
  auto *Ty = cast<IntegerType>(Trip->getType());
  uint64_t VF = cast<ConstantInt>(I.getArgOperand(1))->getZExtValue();
  bool Scalable = cast<ConstantInt>(I.getArgOperand(2))->isOne();
  uint64_t Lanes = VF * (Scalable ? Scale : 1U);
  if (Lanes > std::numeric_limits<int32_t>::max())
    return PoisonValue::get(I.getType());
  if (APInt(64, Lanes).getActiveBits() > Ty->getBitWidth())
    return B.CreateZExtOrTrunc(Trip, I.getType());
  auto *Limit = ConstantInt::get(Ty, Lanes);
  return B.CreateZExtOrTrunc(
      B.CreateSelect(B.CreateICmpULT(Trip, Limit), Trip, Limit), I.getType());
}

Value *subvector(IRBuilder<> &B, IntrinsicInst &I, unsigned Scale,
                 const Instruction *Original) {
  const bool Insert = I.getIntrinsicID() == Intrinsic::vector_insert;
  Value *Outer = I.getArgOperand(0);
  Type *Sub = Insert ? I.getArgOperand(1)->getType() : I.getType();
  unsigned OuterCount =
      cast<FixedVectorType>(Outer->getType())->getNumElements();
  unsigned Count = cast<FixedVectorType>(Sub)->getNumElements();
  uint64_t Offset =
      cast<ConstantInt>(I.getArgOperand(Insert ? 2 : 1))->getZExtValue();
  unsigned Factor = 1;
  if (const auto *Old = dyn_cast_or_null<IntrinsicInst>(Original)) {
    Type *OldSub = Insert ? Old->getArgOperand(1)->getType() : Old->getType();
    if (isa<ScalableVectorType>(OldSub))
      Factor = Scale;
  }
  if (Offset > OuterCount / Factor || Count > OuterCount - Offset * Factor)
    return PoisonValue::get(I.getType());
  unsigned Base = static_cast<unsigned>(Offset * Factor);
  Value *Out = Insert ? Outer : PoisonValue::get(Sub);
  Value *From = Insert ? I.getArgOperand(1) : Outer;
  for (unsigned Lane = 0; Lane < Count; ++Lane)
    Out = B.CreateInsertElement(
        Out, B.CreateExtractElement(From, Insert ? Lane : Base + Lane),
        Insert ? Base + Lane : Lane);
  return Out;
}

Value *interleave(IRBuilder<> &B, IntrinsicInst &I) {
  auto *Ty = cast<FixedVectorType>(I.getType());
  unsigned Inputs = I.arg_size();
  Value *Out = PoisonValue::get(Ty);
  for (unsigned Lane = 0; Lane < Ty->getNumElements(); ++Lane)
    Out = B.CreateInsertElement(
        Out,
        B.CreateExtractElement(I.getArgOperand(Lane % Inputs), Lane / Inputs),
        Lane);
  return Out;
}

Value *deinterleave(IRBuilder<> &B, IntrinsicInst &I) {
  auto *Ty = cast<StructType>(I.getType());
  Value *Out = PoisonValue::get(Ty);
  for (unsigned Field = 0; Field < Ty->getNumElements(); ++Field) {
    auto *FieldType = cast<FixedVectorType>(Ty->getElementType(Field));
    Value *Vector = PoisonValue::get(FieldType);
    for (unsigned Lane = 0; Lane < FieldType->getNumElements(); ++Lane)
      Vector = B.CreateInsertElement(
          Vector,
          B.CreateExtractElement(I.getArgOperand(0),
                                 Lane * Ty->getNumElements() + Field),
          Lane);
    Out = B.CreateInsertValue(Out, Vector, Field);
  }
  return Out;
}

Value *compress(IRBuilder<> &B, IntrinsicInst &I) {
  auto *Ty = cast<FixedVectorType>(I.getType());
  Value *Source = I.getArgOperand(0);
  Value *Mask = I.getArgOperand(1);
  Value *Result = I.getArgOperand(2);
  Value *WriteIndex = B.getInt32(0);
  for (unsigned Lane = 0; Lane < Ty->getNumElements(); ++Lane) {
    Value *Take = B.CreateExtractElement(Mask, Lane);
    Value *Entry = B.CreateExtractElement(Source, Lane);
    Value *Packed = B.CreateInsertElement(Result, Entry, WriteIndex);
    Result = B.CreateSelect(Take, Packed, Result);
    WriteIndex = B.CreateAdd(WriteIndex, B.CreateZExt(Take, B.getInt32Ty()));
  }
  return Result;
}

Value *lowerQuery(IntrinsicInst &I, unsigned Scale,
                  const Instruction *Original) {
  IRBuilder<> B(&I);
  auto ID = I.getIntrinsicID();
  switch (ID) {
  case Intrinsic::vscale:
    return ConstantInt::get(I.getType(), Scale);
  case Intrinsic::get_active_lane_mask:
    return laneMask(B, I);
  case Intrinsic::experimental_get_vector_length:
    return vectorLength(B, I, Scale);
  case Intrinsic::vector_extract:
  case Intrinsic::vector_insert:
    return subvector(B, I, Scale, Original);
  case Intrinsic::stepvector: {
    auto *Vector = cast<FixedVectorType>(I.getType());
    SmallVector<Constant *> Lanes;
    for (unsigned Lane = 0; Lane < Vector->getNumElements(); ++Lane)
      Lanes.push_back(ConstantInt::get(Vector->getElementType(), Lane));
    return ConstantVector::get(Lanes);
  }
  case Intrinsic::experimental_vector_compress:
    return compress(B, I);
  case Intrinsic::vector_reverse:
  case Intrinsic::vector_splice: {
    auto *Vector = cast<FixedVectorType>(I.getType());
    const unsigned Count = Vector->getNumElements();
    unsigned Start = 0;
    if (ID == Intrinsic::vector_splice) {
      int64_t N = Count;
      int64_t Offset = cast<ConstantInt>(I.getArgOperand(2))->getSExtValue();
      Start = static_cast<unsigned>((Offset % N + N) % N);
    }
    SmallVector<int> Mask;
    for (unsigned Lane = 0; Lane < Count; ++Lane)
      Mask.push_back(static_cast<int>(
          ID == Intrinsic::vector_reverse ? Count - Lane - 1 : Start + Lane));
    return B.CreateShuffleVector(I.getArgOperand(0),
                                 ID == Intrinsic::vector_splice
                                     ? I.getArgOperand(1)
                                     : PoisonValue::get(Vector),
                                 Mask);
  }
  default:
    if (ID >= Intrinsic::vector_interleave2 &&
        ID <= Intrinsic::vector_interleave8)
      return interleave(B, I);
    if (ID >= Intrinsic::vector_deinterleave2 &&
        ID <= Intrinsic::vector_deinterleave8)
      return deinterleave(B, I);
    return nullptr;
  }
}

class ScalarVPInfo : public TargetTransformInfoImplBase {
public:
  explicit ScalarVPInfo(const DataLayout &Layout)
      : TargetTransformInfoImplBase(Layout) {}
  TargetTransformInfo::VPLegalization
  getVPLegalizationStrategy(const VPIntrinsic &) const override {
    using Strategy = TargetTransformInfo::VPLegalization;
    return {Strategy::Convert, Strategy::Convert};
  }
};

Value *activeVPLanes(IRBuilder<> &B, Value *Mask, Value *Length) {
  unsigned Count = cast<FixedVectorType>(Mask->getType())->getNumElements();
  SmallVector<Constant *> Lanes;
  for (unsigned I = 0; I < Count; ++I)
    Lanes.push_back(B.getInt32(I));
  auto *InLength = B.CreateICmpULT(ConstantVector::get(Lanes),
                                   B.CreateVectorSplat(Count, Length));
  // The mask of an out-of-length lane need not have a defined value.
  return B.CreateSelect(InLength, Mask,
                        Constant::getNullValue(Mask->getType()));
}

Value *permuteVP(IRBuilder<> &B, VPIntrinsic &I) {
  auto *Ty = cast<FixedVectorType>(I.getType());
  Value *Length = I.getVectorLengthParam();
  Value *Active = activeVPLanes(B, I.getMaskParam(), Length);
  auto ID = I.getIntrinsicID();
  Value *First = I.getArgOperand(0);
  if (ID == Intrinsic::experimental_vp_splat)
    return B.CreateSelect(Active,
                          B.CreateVectorSplat(Ty->getNumElements(), First),
                          PoisonValue::get(Ty));

  const bool Splice = ID == Intrinsic::experimental_vp_splice;
  Value *Start = nullptr, *FirstLength = nullptr;
  if (Splice) {
    FirstLength = I.getArgOperand(4);
    auto *Immediate = cast<ConstantInt>(I.getArgOperand(2));
    Start = Immediate->isNegative() ? B.CreateAdd(FirstLength, Immediate)
                                    : Immediate;
  }
  Value *Result = PoisonValue::get(Ty);
  for (unsigned Lane = 0; Lane < Ty->getNumElements(); ++Lane) {
    Value *ValueAt;
    if (Splice) {
      Value *Index = B.CreateAdd(Start, B.getInt32(Lane));
      Value *FromFirst = B.CreateICmpULT(Index, FirstLength);
      Value *A = B.CreateExtractElement(First, Index);
      Value *C = B.CreateExtractElement(I.getArgOperand(1),
                                        B.CreateSub(Index, FirstLength));
      ValueAt = B.CreateSelect(FromFirst, A, C);
    } else {
      Value *Index = B.CreateSub(Length, B.getInt32(Lane + 1));
      ValueAt = B.CreateExtractElement(First, Index);
    }
    Result = B.CreateInsertElement(Result, ValueAt, Lane);
  }
  return B.CreateSelect(Active, Result, PoisonValue::get(Ty));
}

Intrinsic::ID fpReduction(Intrinsic::ID ID) {
  switch (ID) {
  case Intrinsic::vp_reduce_fmin:
    return Intrinsic::minnum;
  case Intrinsic::vp_reduce_fmax:
    return Intrinsic::maxnum;
  case Intrinsic::vp_reduce_fminimum:
    return Intrinsic::minimum;
  case Intrinsic::vp_reduce_fmaximum:
    return Intrinsic::maximum;
  default:
    return Intrinsic::not_intrinsic;
  }
}

Value *reduceVPFP(IRBuilder<> &B, VPIntrinsic &I, Intrinsic::ID Operator) {
  Value *Result = I.getArgOperand(0);
  Value *Input = I.getArgOperand(1);
  Type *Ty = Result->getType();
  auto *Zero = Constant::getNullValue(Ty);
  Value *Active = activeVPLanes(B, I.getMaskParam(), I.getVectorLengthParam());
  const auto Count = cast<FixedVectorType>(Input->getType())->getNumElements();
  for (unsigned Lane = 0; Lane < Count; ++Lane) {
    Value *Take = B.CreateExtractElement(Active, Lane);
    Value *A = B.CreateSelect(Take, Result, Zero);
    Value *V = B.CreateSelect(Take, B.CreateExtractElement(Input, Lane), Zero);
    Value *Combined = B.CreateIntrinsic(Operator, {Ty}, {A, V}, &I);
    Result = B.CreateSelect(Take, Combined, Result);
  }
  return Result;
}

VPIntrinsic *expandStridedVP(IRBuilder<> &B, VPIntrinsic &I) {
  Value *Base = I.getMemoryPointerParam();
  Value *Data = I.getMemoryDataParam();
  auto *Ty = cast<FixedVectorType>(Data ? Data->getType() : I.getType());
  auto *Index = I.getDataLayout().getIndexType(Base->getType());
  Value *Stride = B.CreateSExtOrTrunc(I.getArgOperand(Data ? 2 : 1), Index);
  SmallVector<Constant *> Lanes;
  for (unsigned N = 0; N < Ty->getNumElements(); ++N)
    Lanes.push_back(ConstantInt::get(Index, N));
  Value *Offsets =
      B.CreateMul(B.CreateVectorSplat(Ty->getNumElements(), Stride),
                  ConstantVector::get(Lanes));
  Value *Pointers = B.CreateGEP(B.getInt8Ty(), Base, Offsets);
  SmallVector<Value *> Args;
  if (Data)
    Args.push_back(Data);
  Args.append({Pointers, I.getMaskParam(), I.getVectorLengthParam()});
  auto *Call =
      B.CreateIntrinsic(Data ? Intrinsic::vp_scatter : Intrinsic::vp_gather,
                        {Ty, Pointers->getType()}, Args);
  // Alignment of the base alone does not align every strided address.
  Call->addParamAttr(Data ? 1 : 0,
                     Attribute::getWithAlignment(B.getContext(), Align(1)));
  I.replaceAllUsesWith(Call);
  I.eraseFromParent();
  return cast<VPIntrinsic>(Call);
}

void protectInactiveFP(IRBuilder<> &B, VPIntrinsic &I, Value *Active) {
  if (I.getMemoryPointerParam() || isa<VPReductionIntrinsic>(I) ||
      (!I.getType()->isFPOrFPVectorTy() &&
       !I.getArgOperand(0)->getType()->isFPOrFPVectorTy()))
    return;
  unsigned MaskIndex = *I.getMaskParamPos(I.getIntrinsicID());
  for (unsigned N = 0; N < MaskIndex; ++N) {
    Value *ValueToProtect = I.getArgOperand(N);
    Type *Ty = ValueToProtect->getType();
    if (!Ty->isVectorTy())
      continue;
    Constant *Safe = Constant::getNullValue(Ty);
    if (N == 1 && (I.getIntrinsicID() == Intrinsic::vp_fdiv ||
                   I.getIntrinsicID() == Intrinsic::vp_frem))
      Safe = ConstantFP::get(Ty, 1.0);
    I.setArgOperand(N, B.CreateSelect(Active, ValueToProtect, Safe));
  }
}

Error expandVP(VPIntrinsic *I, const TargetTransformInfo &TTI) {
  IRBuilder<> B(I);
  const auto ID = I->getIntrinsicID();
  Value *Special = nullptr;
  switch (ID) {
  case Intrinsic::experimental_vp_reverse:
  case Intrinsic::experimental_vp_splice:
  case Intrinsic::experimental_vp_splat:
    Special = permuteVP(B, *I);
    break;
  default:
    if (auto Operator = fpReduction(ID); Operator != Intrinsic::not_intrinsic)
      Special = reduceVPFP(B, *I, Operator);
    break;
  }
  if (Special) {
    I->replaceAllUsesWith(Special);
    I->eraseFromParent();
    return Error::success();
  }

  if (ID == Intrinsic::vp_select || ID == Intrinsic::vp_merge) {
    Value *Condition = I->getArgOperand(0);
    if (ID == Intrinsic::vp_merge)
      Condition = activeVPLanes(B, Condition, I->getVectorLengthParam());
    Value *Result =
        B.CreateSelect(Condition, I->getArgOperand(1), I->getArgOperand(2));
    if (auto *Inst = dyn_cast<Instruction>(Result);
        Inst && isa<FPMathOperator>(Inst))
      Inst->copyFastMathFlags(I);
    I->replaceAllUsesWith(Result);
    I->eraseFromParent();
    return Error::success();
  }
  if (ID == Intrinsic::experimental_vp_strided_load ||
      ID == Intrinsic::experimental_vp_strided_store)
    I = expandStridedVP(B, *I);
  if (Value *Mask = I->getMaskParam()) {
    B.SetInsertPoint(I);
    auto *Ty = cast<FixedVectorType>(Mask->getType());
    Value *Active = activeVPLanes(B, Mask, I->getVectorLengthParam());
    I->setMaskParam(Active);
    I->setVectorLengthParam(B.getInt32(Ty->getNumElements()));
    protectInactiveFP(B, *I, Active);
    if (auto Position = I->getMemoryPointerParamPos(I->getIntrinsicID());
        Position && !I->getPointerAlignment())
      I->addParamAttr(*Position,
                      Attribute::getWithAlignment(B.getContext(), Align(1)));
  }
  // LLVM 21 leaves these functional intrinsics unexpanded. Emit one
  // ordinary scalar call per lane so the later backend need not lower a
  // vector call to the floating-point library.
  switch (ID) {
  case Intrinsic::vp_copysign:
  case Intrinsic::vp_minimum:
  case Intrinsic::vp_maximum:
  case Intrinsic::vp_ceil:
  case Intrinsic::vp_floor:
  case Intrinsic::vp_round:
  case Intrinsic::vp_roundeven:
  case Intrinsic::vp_roundtozero:
  case Intrinsic::vp_rint:
  case Intrinsic::vp_nearbyint:
  case Intrinsic::vp_lrint:
  case Intrinsic::vp_llrint:
  case Intrinsic::vp_is_fpclass: {
    unsigned Mask = *I->getMaskParamPos(ID);
    auto *Ty = cast<FixedVectorType>(I->getType());
    Value *Result = PoisonValue::get(Ty);
    for (unsigned Lane = 0; Lane < Ty->getNumElements(); ++Lane) {
      SmallVector<Value *> Args;
      for (unsigned N = 0; N < Mask; ++N) {
        Value *Arg = I->getArgOperand(N);
        Args.push_back(Arg->getType()->isVectorTy()
                           ? B.CreateExtractElement(Arg, Lane)
                           : Arg);
      }
      SmallVector<Type *> Overloads{Ty->getElementType()};
      if (ID == Intrinsic::vp_lrint || ID == Intrinsic::vp_llrint)
        Overloads.push_back(Args[0]->getType());
      else if (ID == Intrinsic::vp_is_fpclass)
        Overloads[0] = Args[0]->getType();
      auto *Scalar =
          B.CreateIntrinsic(*I->getFunctionalIntrinsicID(), Overloads, Args, I);
      Result = B.CreateInsertElement(Result, Scalar, Lane);
    }
    I->replaceAllUsesWith(Result);
    I->eraseFromParent();
    return Error::success();
  }
  default:
    if (expandVectorPredicationIntrinsic(*I, TTI) ==
        VPExpansionDetails::IntrinsicReplaced)
      return Error::success();
    return createStringError("unsupported vector-predicated intrinsic " +
                             I->getCalledFunction()->getName());
  }
}

Error lowerVectorOperations(
    Module &M, unsigned Scale,
    const DenseMap<const Instruction *, const Instruction *> &Old) {
  TargetTransformInfo TTI{std::make_unique<ScalarVPInfo>(M.getDataLayout())};
  for (Function &F : M) {
    if (F.isDeclaration())
      continue;
    SmallVector<IntrinsicInst *> Work;
    for (Instruction &I : instructions(F))
      if (auto *Call = dyn_cast<IntrinsicInst>(&I))
        Work.push_back(Call);
    for (IntrinsicInst *I : Work) {
      if (auto *VP = dyn_cast<VPIntrinsic>(I)) {
        if (Error E = expandVP(VP, TTI))
          return E;
      } else if (Value *V = lowerQuery(*I, Scale, Old.lookup(I))) {
        I->replaceAllUsesWith(V);
        I->eraseFromParent();
      }
    }
  }

  FunctionAnalysisManager FAM;
  PassBuilder Builder;
  Builder.registerFunctionAnalyses(FAM);
  FunctionPassManager Passes;
  Passes.addPass(ScalarizeMaskedMemIntrinPass());
  for (Function &F : M)
    if (!F.isDeclaration())
      Passes.run(F, FAM);
  return Error::success();
}

} // namespace

Expected<std::unique_ptr<Module>>
adapx::specializeScalableVectors(const Module &M) {
  ModuleShape Shape(M);
  if (!Shape.RequiresClone && !Shape.RequiresLowering)
    return CloneModule(M);
  if (!Shape.fits())
    return createStringError("no GDP vector scale satisfies the LLVM module");

  DenseMap<const Instruction *, const Instruction *> Old;
  if (!Shape.RequiresClone) {
    auto Fixed = CloneModule(M);
    if (Error E = lowerVectorOperations(*Fixed, Shape.Scale, Old))
      return E;
    return Fixed;
  }

  ValueToValueMapTy Mapping;
  FixedTypes Types(Shape.Scale, Mapping);
  auto Fixed = cloneFixed(M, Types, Mapping);
  if (!Fixed)
    return Fixed.takeError();
  for (const Function &F : M)
    for (const Instruction &I : instructions(F)) {
      auto *New = dyn_cast_or_null<Instruction>(Mapping.lookup(&I));
      if (!New)
        continue;
      Old.try_emplace(New, &I);
      if (auto *Shuffle = dyn_cast<ShuffleVectorInst>(New)) {
        auto *Ty = cast<FixedVectorType>(Shuffle->getType());
        if (Shuffle->getShuffleMask().size() != Ty->getNumElements())
          Shuffle->setShuffleMask(SmallVector<int>(
              Ty->getNumElements(), Shuffle->getShuffleMask()[0]));
      }
    }
  if (Error E = lowerVectorOperations(**Fixed, Shape.Scale, Old))
    return E;
  std::string Message;
  raw_string_ostream Diagnostic(Message);
  if (verifyModule(**Fixed, &Diagnostic))
    return createStringError("invalid specialized vector module: " + Message);
  return Fixed;
}
