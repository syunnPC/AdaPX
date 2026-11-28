// SPDX-License-Identifier: Apache-2.0

#include "GCLegalization.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/CodeGen/GCMetadata.h"
#include "llvm/CodeGen/ShadowStackGCLowering.h"
#include "llvm/IR/BuiltinGCs.h"
#include "llvm/IR/EHPersonalities.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/InstIterator.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Statepoint.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Transforms/Scalar/RewriteStatepointsForGC.h"
#include "llvm/Transforms/Utils/BasicBlockUtils.h"
#include "llvm/Transforms/Utils/Local.h"
#include <cstdint>

using namespace llvm;

namespace {
constexpr StringLiteral StatepointHead("__adapx_gc_root_chain");
constexpr StringLiteral ShadowHead("llvm_gc_root_chain");
constexpr unsigned Unpaired = UINT32_MAX;

bool statepointStrategy(const Function &F) {
  return F.hasGC() &&
         (F.getGC() == "statepoint-example" || F.getGC() == "coreclr");
}

bool shadowStrategy(const Function &F) {
  return F.hasGC() && F.getGC() == "shadow-stack";
}

Error checkInvokeInputs(Function &F, const TargetLibraryInfoImpl &LibraryImpl) {
  if (!statepointStrategy(F))
    return Error::success();
  const TargetLibraryInfo Library(LibraryImpl, &F);
  for (Instruction &I : instructions(F)) {
    auto *Invoke = dyn_cast<InvokeInst>(&I);
    if (!Invoke || isa<GCStatepointInst>(I) ||
        callsGCLeafFunction(Invoke, Library))
      continue;
    BasicBlock *Unwind = Invoke->getUnwindDest();
    auto *Pad = Unwind->getLandingPadInst();
    if (!Pad || !Pad->getType()->isTokenTy() ||
        Unwind->getUniquePredecessor() != Invoke->getParent())
      return createStringError("automatic LLVM GC statepoint insertion on an "
                               "invoke requires a dedicated token landingpad");
  }
  return Error::success();
}

bool hasRootLayout(Type *Ty, const DataLayout &Layout) {
  auto *Ptr = dyn_cast<PointerType>(Ty);
  if (!Ptr)
    return false;
  unsigned AS = Ptr->getAddressSpace();
  return Layout.getPointerSizeInBits(AS) == Layout.getPointerSizeInBits() &&
         Layout.getPointerABIAlignment(AS) == Layout.getPointerABIAlignment(0);
}

bool validHead(const GlobalVariable &G) {
  return G.getValueType()->isPointerTy() &&
         cast<PointerType>(G.getValueType())->getAddressSpace() == 0 &&
         G.getAddressSpace() == 0 && !G.isConstant() && !G.isThreadLocal() &&
         !G.hasLocalLinkage();
}

void createHeadStorage(GlobalVariable &G) {
  if (G.isDeclaration())
    G.setInitializer(Constant::getNullValue(G.getValueType()));
  G.setSection(".adapx.private");
}

Error initializeLegacyRoots(Function &F, bool &HasRoots) {
  SmallPtrSet<AllocaInst *, 8> Roots;
  for (Instruction &I : instructions(F)) {
    auto *Call = dyn_cast<IntrinsicInst>(&I);
    if (!Call)
      continue;
    if (Call->getIntrinsicID() == Intrinsic::gcread ||
        Call->getIntrinsicID() == Intrinsic::gcwrite)
      return createStringError(
          "LLVM GC read and write barriers require a guest runtime");
    if (Call->getIntrinsicID() != Intrinsic::gcroot)
      continue;
    auto *Slot =
        dyn_cast<AllocaInst>(Call->getArgOperand(0)->stripPointerCasts());
    if (!shadowStrategy(F) || !Slot || !Slot->isStaticAlloca() ||
        Slot->isArrayAllocation() ||
        !hasRootLayout(Slot->getAllocatedType(), F.getDataLayout()))
      return createStringError("LLVM gcroot requires a scalar entry slot and "
                               "the shadow-stack strategy");
    if (!Roots.insert(Slot).second)
      return createStringError("LLVM gcroot registers a slot more than once");
  }
  if (Roots.empty())
    return Error::success();
  HasRoots = true;
  BasicBlock &Entry = F.getEntryBlock();
  SmallVector<AllocaInst *> Ordered;
  for (Instruction &I : Entry)
    if (auto *Slot = dyn_cast<AllocaInst>(&I); Slot && Roots.contains(Slot))
      Ordered.push_back(Slot);
  for (AllocaInst *Slot : reverse(Ordered))
    if (Slot != &Entry.front())
      Slot->moveBefore(Entry, Entry.begin());
  IRBuilder<> B(F.getContext());
  B.SetInsertPointPastAllocas(&F);
  for (AllocaInst *Slot : Ordered)
    B.CreateStore(Constant::getNullValue(Slot->getAllocatedType()), Slot);
  return Error::success();
}

void prepareGC(Module &M, bool Rewrite, bool Legacy) {
  linkAllBuiltinGCs();
  LoopAnalysisManager Loops;
  FunctionAnalysisManager Functions;
  CGSCCAnalysisManager CG;
  ModuleAnalysisManager Modules;
  PassBuilder Builder;
  Builder.registerLoopAnalyses(Loops);
  Builder.registerFunctionAnalyses(Functions);
  Builder.registerCGSCCAnalyses(CG);
  Builder.registerModuleAnalyses(Modules);
  Modules.registerPass([] { return CollectorMetadataAnalysis(); });
  Builder.crossRegisterProxies(Loops, Functions, CG, Modules);
  ModulePassManager Passes;
  if (Rewrite)
    Passes.addPass(RewriteStatepointsForGC());
  if (Legacy)
    Passes.addPass(ShadowStackGCLoweringPass());
  Passes.run(M, Modules);
}

class Statepoints {
  Module &M;
  GlobalVariable &Head;

  Error normalizePad(LandingPadInst *&Pad) {
    if (!Pad->getType()->isTokenTy()) {
      auto *Type = dyn_cast<StructType>(Pad->getType());
      if (!Type || Type->getNumElements() != 2 ||
          Type->getElementType(0) != PointerType::getUnqual(M.getContext()) ||
          !Type->getElementType(1)->isIntegerTy(32))
        return createStringError(
            "LLVM GC requires an Itanium exception record");
      return Error::success();
    }
    SmallVector<ResumeInst *> Resumes;
    for (User *U : Pad->users()) {
      auto *Resume = dyn_cast<ResumeInst>(U);
      if (!Resume)
        return createStringError(
            "unsupported use of an LLVM GC landingpad token");
      Resumes.push_back(Resume);
    }
    IRBuilder<> B(Pad);
    auto *Type = StructType::get(B.getPtrTy(), B.getInt32Ty());
    auto *Record = B.CreateLandingPad(Type, Pad->getNumClauses());
    Record->takeName(Pad);
    Record->setCleanup(Pad->isCleanup());
    for (unsigned I = 0; I < Pad->getNumClauses(); ++I)
      Record->addClause(Pad->getClause(I));
    for (ResumeInst *Resume : Resumes) {
      IRBuilder<>(Resume).CreateResume(Record);
      Resume->eraseFromParent();
    }
    Pad->eraseFromParent();
    Pad = Record;
    return Error::success();
  }

  void restoreRoots(IRBuilder<> &B, ArrayRef<GCRelocateInst *> Relocations,
                    ArrayRef<Value *> Slots, Value *Previous) {
    SmallVector<Value *> Updated(Slots.size(), nullptr);
    for (GCRelocateInst *R : Relocations) {
      unsigned Index = R->getDerivedPtrIndex();
      if (!Updated[Index])
        Updated[Index] = B.CreateLoad(R->getType(), Slots[Index]);
      R->replaceAllUsesWith(Updated[Index]);
      R->eraseFromParent();
    }
    B.CreateStore(Previous, &Head);
  }

  Error unwind(InvokeInst &Invoke, LandingPadInst *Pad,
               ArrayRef<GCRelocateInst *> Relocations, ArrayRef<Value *> Slots,
               Value *Previous) {
    BasicBlock *From = Invoke.getParent();
    BasicBlock *Landing = Invoke.getUnwindDest();
    if (Landing->getUniquePredecessor() != From) {
      if (Error E = normalizePad(Pad))
        return E;
      SmallVector<BasicBlock *> Edges;
      SplitLandingPadPredecessors(Landing, {From}, ".gc", ".other", Edges);
      Landing = Invoke.getUnwindDest();
      Pad = Landing->getLandingPadInst();
    }
    BasicBlock *Body = Landing->splitBasicBlock(std::next(Pad->getIterator()),
                                                "gc.unwind.body");
    IRBuilder<> Exit(Landing->getTerminator());
    restoreRoots(Exit, Relocations, Slots, Previous);
    if (Error E = normalizePad(Pad))
      return E;
    if (!Pad->isCleanup()) {
      // Capture relocated slots even when none of the source clauses matches.
      Pad->setCleanup(true);
      BasicBlock *Resume = BasicBlock::Create(M.getContext(), "gc.resume",
                                              Invoke.getFunction(), Body);
      Value *Matched = Exit.CreateIsNotNull(Exit.CreateExtractValue(Pad, 1));
      Exit.CreateCondBr(Matched, Body, Resume);
      Landing->getTerminator()->eraseFromParent();
      IRBuilder<>(Resume).CreateResume(Pad);
    }
    return Error::success();
  }

  Error lower(GCStatepointInst &S) {
    auto *ExplicitInvoke = dyn_cast<InvokeInst>(&S);
    if (!ExplicitInvoke &&
        (!isa<CallInst>(S) || cast<CallInst>(S).isMustTailCall()))
      return createStringError(
          "LLVM GC callbr or musttail statepoints are unsupported");
    LandingPadInst *Pad = nullptr;
    if (ExplicitInvoke) {
      Pad = ExplicitInvoke->getUnwindDest()->getLandingPadInst();
      if (!Pad || isFuncletEHPersonality(classifyEHPersonality(
                      S.getFunction()->getPersonalityFn())))
        return createStringError(
            "LLVM GC exceptional statepoints require an Itanium landingpad");
    }
    if (S.getNumPatchBytes() || S.getFlags() || !S.deopt_operands().empty())
      return createStringError("patchable, deoptimizing or transitioning LLVM "
                               "GC statepoints are unsupported");
    SmallVector<OperandBundleDef> Bundles;
    S.getOperandBundlesAsDefs(Bundles);
    for (const OperandBundleDef &Bundle : Bundles)
      if (Bundle.getTag() != "gc-live" && Bundle.getTag() != "deopt")
        return createStringError(
            "unsupported LLVM GC statepoint operand bundle");

    SmallVector<Value *> Live;
    const DataLayout &Layout = M.getDataLayout();
    for (const Use &Operand : S.gc_live()) {
      if (!hasRootLayout(Operand->getType(), Layout))
        return createStringError("LLVM GC live roots require scalar pointers "
                                 "of guest pointer layout");
      Live.push_back(Operand.get());
    }

    SmallVector<unsigned> Bases(Live.size(), Unpaired);
    SmallVector<GCRelocateInst *> Relocations;
    SmallVector<GCRelocateInst *> Exceptional;
    SmallVector<GCResultInst *> Results;
    auto Record = [&](User *U,
                      SmallVectorImpl<GCRelocateInst *> &Path) -> Error {
      auto *R = dyn_cast<GCRelocateInst>(U);
      if (!R || !R->getType()->isPointerTy())
        return createStringError(
            "unsupported projection of an LLVM GC statepoint");
      unsigned Base = R->getBasePtrIndex();
      unsigned Derived = R->getDerivedPtrIndex();
      if (Base >= Live.size() || Derived >= Live.size())
        return createStringError("invalid LLVM GC live root index");
      if ((Bases[Base] != Unpaired && Bases[Base] != Base) ||
          (Bases[Derived] != Unpaired && Bases[Derived] != Base))
        return createStringError(
            "conflicting base pointers for an LLVM GC live root");
      Bases[Base] = Bases[Derived] = Base;
      Path.push_back(R);
      return Error::success();
    };
    for (User *U : S.users()) {
      if (auto *Projection = dyn_cast<GCResultInst>(U))
        Results.push_back(Projection);
      else if (Error E = Record(U, Relocations))
        return E;
    }
    if (Pad && Pad->getType()->isTokenTy())
      for (User *U : Pad->users())
        if (isa<GCRelocateInst>(U))
          if (Error E = Record(U, Exceptional))
            return E;

    IRBuilder<> B(&S);
    auto *Ptr = B.getPtrTy();
    auto *Entry = StructType::get(Ptr, B.getInt32Ty());
    auto *FrameTy = StructType::get(Ptr, B.getInt32Ty(), B.getInt64Ty(),
                                    ArrayType::get(Entry, Live.size()));
    IRBuilder<> Start(&*S.getFunction()->getEntryBlock().getFirstInsertionPt());
    Value *Frame = Start.CreateAlloca(FrameTy, nullptr, "gc.frame");
    Value *Previous = B.CreateLoad(Ptr, &Head);
    B.CreateStore(Previous, B.CreateStructGEP(FrameTy, Frame, 0));
    B.CreateStore(B.getInt32(static_cast<unsigned>(Live.size())),
                  B.CreateStructGEP(FrameTy, Frame, 1));
    B.CreateStore(B.getInt64(S.getID()), B.CreateStructGEP(FrameTy, Frame, 2));
    SmallVector<Value *> Slots;
    for (unsigned I = 0; I < Live.size(); ++I) {
      Value *Slot = B.CreateInBoundsGEP(
          FrameTy, Frame,
          {B.getInt32(0), B.getInt32(3), B.getInt32(I), B.getInt32(0)});
      Value *Base = B.CreateInBoundsGEP(
          FrameTy, Frame,
          {B.getInt32(0), B.getInt32(3), B.getInt32(I), B.getInt32(1)});
      B.CreateStore(Live[I], Slot);
      B.CreateStore(B.getInt32(Bases[I]), Base);
      Slots.push_back(Slot);
    }
    B.CreateStore(Frame, &Head);

    SmallVector<Value *> Arguments;
    for (const Use &Arg : S.actual_args())
      Arguments.push_back(Arg.get());
    auto *Type = cast<FunctionType>(
        S.getParamElementType(GCStatepointInst::CalledFunctionPos));
    Value *Callee = S.getActualCalledOperand();
    Function *Direct = S.getActualCalledFunction();
    AttributeList Source = S.getAttributes();
    SmallVector<AttributeSet> ParameterAttributes;
    for (unsigned I = 0; I < Arguments.size(); ++I)
      ParameterAttributes.push_back(
          Source.getParamAttrs(GCStatepointInst::CallArgsBeginPos + I));
    AttrBuilder ReturnABI(M.getContext());
    if (!Results.empty()) {
      AttributeSet ReturnAttributes =
          Results.front()->getAttributes().getRetAttrs();
      for (auto Kind : {Attribute::SExt, Attribute::ZExt, Attribute::InReg})
        if (ReturnAttributes.hasAttribute(Kind))
          ReturnABI.addAttribute(Kind);
    }
    CallBase *Call;
    if (ExplicitInvoke) {
      if (Error E = unwind(*ExplicitInvoke, Pad, Exceptional, Slots, Previous))
        return E;
      BasicBlock *From = S.getParent();
      BasicBlock *Dest = ExplicitInvoke->getNormalDest();
      BasicBlock *Edge = BasicBlock::Create(M.getContext(), "gc.normal",
                                            S.getFunction(), Dest);
      for (PHINode &Phi : Dest->phis())
        Phi.replaceIncomingBlockWith(From, Edge);
      Call = B.CreateInvoke(Type, Callee, Edge, ExplicitInvoke->getUnwindDest(),
                            Arguments);
      B.SetInsertPoint(IRBuilder<>(Edge).CreateBr(Dest));
    } else if (!S.doesNotThrow() && !(Direct && Direct->doesNotThrow())) {
      Function *F = S.getFunction();
      if (F->hasPersonalityFn() &&
          isFuncletEHPersonality(classifyEHPersonality(F->getPersonalityFn())))
        return createStringError(
            "LLVM GC statepoint cleanup is unsupported in a funclet");
      if (!F->hasPersonalityFn()) {
        auto *PersonalityTy = FunctionType::get(B.getInt32Ty(), true);
        auto Personality =
            M.getOrInsertFunction("__gxx_personality_v0", PersonalityTy);
        F->setPersonalityFn(cast<Constant>(Personality.getCallee()));
      }
      BasicBlock *From = S.getParent();
      BasicBlock *Continuation =
          From->splitBasicBlock(S.getIterator(), "gc.continue");
      BasicBlock *Cleanup = BasicBlock::Create(M.getContext(), "gc.cleanup", F);
      IRBuilder<> Invoke(From->getTerminator());
      Call =
          Invoke.CreateInvoke(Type, Callee, Continuation, Cleanup, Arguments);
      From->getTerminator()->eraseFromParent();
      IRBuilder<> Exit(Cleanup);
      auto *CleanupPad =
          Exit.CreateLandingPad(StructType::get(Ptr, B.getInt32Ty()), 0);
      CleanupPad->setCleanup(true);
      Exit.CreateStore(Previous, &Head);
      Exit.CreateResume(CleanupPad);
      B.SetInsertPoint(&S);
    } else {
      Call = B.CreateCall(Type, Callee, Arguments);
    }
    Call->setCallingConv(S.getCallingConv());
    Call->setAttributes(AttributeList::get(
        M.getContext(), Source.getFnAttrs(),
        AttributeSet::get(M.getContext(), ReturnABI), ParameterAttributes));
    restoreRoots(B, Relocations, Slots, Previous);
    for (GCResultInst *R : Results) {
      R->replaceAllUsesWith(Call);
      R->eraseFromParent();
    }
    S.eraseFromParent();
    return Error::success();
  }

public:
  Statepoints(Module &Input, GlobalVariable &RootHead)
      : M(Input), Head(RootHead) {}

  Error run() {
    SmallVector<GCStatepointInst *> Points;
    for (Function &F : M)
      for (Instruction &I : instructions(F))
        if (auto *Point = dyn_cast<GCStatepointInst>(&I))
          Points.push_back(Point);
    for (auto *Point : Points)
      if (Error E = lower(*Point))
        return E;
    for (Function &F : M) {
      if (!statepointStrategy(F))
        continue;
      for (Instruction &I : make_early_inc_range(instructions(F))) {
        auto *Pad = dyn_cast<LandingPadInst>(&I);
        if (Pad && Pad->getType()->isTokenTy())
          if (Error E = normalizePad(Pad))
            return E;
      }
      for (Instruction &I : instructions(F))
        if (auto *Resume = dyn_cast<ResumeInst>(&I);
            Resume && Resume->getValue()->getType()->isTokenTy())
          return createStringError("unresolved LLVM GC landingpad token");
    }
    return Error::success();
  }
};
} // namespace

Error adapx::legalizeGarbageCollection(Module &M) {
  bool Rewrite = false;
  bool Legacy = false;
  const TargetLibraryInfoImpl LibraryImpl(M.getTargetTriple());
  for (Function &F : M) {
    if (F.hasGC() && !statepointStrategy(F) && !shadowStrategy(F))
      return createStringError(
          "unsupported LLVM garbage collection strategy: " + F.getGC());
    Rewrite |= statepointStrategy(F);
    if (Error E = checkInvokeInputs(F, LibraryImpl))
      return E;
    if (Error E = initializeLegacyRoots(F, Legacy))
      return E;
  }
  if (!Rewrite && !Legacy)
    return Error::success();
  GlobalVariable *Head = M.getNamedGlobal(StatepointHead);
  if (Rewrite) {
    if (!Head || !validHead(*Head))
      return createStringError(
          "LLVM GC statepoints require the guest __adapx_gc_root_chain ABI");
    createHeadStorage(*Head);
  }
  if (Legacy)
    if (GlobalVariable *Shadow = M.getNamedGlobal(ShadowHead);
        Shadow && !validHead(*Shadow))
      return createStringError("invalid LLVM shadow-stack root-chain global");
  prepareGC(M, Rewrite, Legacy);
  if (Legacy)
    createHeadStorage(*M.getNamedGlobal(ShadowHead));
  if (Rewrite)
    if (Error E = Statepoints(M, *Head).run())
      return E;
  for (Function &F : M)
    if (F.hasGC())
      F.clearGC();
  return Error::success();
}
