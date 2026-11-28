// SPDX-License-Identifier: Apache-2.0

#include "Lowering.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Verifier.h"
#include "llvm/IRReader/IRReader.h"
#include "llvm/Linker/Linker.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Error.h"
#include "llvm/Support/FileSystem.h"
#include "llvm/Support/InitLLVM.h"
#include "llvm/Support/SourceMgr.h"
#include "llvm/Support/raw_ostream.h"
#include <cstdint>
#include <string>
#include <system_error>
#include <utility>

using namespace llvm;

namespace {
cl::OptionCategory CompilerOptions("AdaPX compiler options");
cl::list<std::string> Inputs(cl::Positional, cl::OneOrMore,
                             cl::desc("<LLVM assembly or bitcode files>"),
                             cl::cat(CompilerOptions));
cl::opt<std::string> Entry("entry", cl::init("main"), cl::value_desc("symbol"),
                           cl::desc("Program entry function"),
                           cl::cat(CompilerOptions));
cl::opt<std::string> Output("o", cl::Required, cl::value_desc("file"),
                            cl::desc("Output file"), cl::cat(CompilerOptions));
cl::opt<bool> Assembly("S", cl::desc("Write an AdaPX GDP assembly listing"),
                       cl::cat(CompilerOptions));
cl::opt<bool> SharedStatics("shared-statics",
                            cl::desc("Share static data across GDP processes"),
                            cl::cat(CompilerOptions));
cl::opt<bool>
    CompactData("compact-data",
                cl::desc("Size private data objects to fit the program"),
                cl::cat(CompilerOptions));
cl::opt<unsigned>
    Tasks("tasks", cl::init(0), cl::value_desc("count"),
          cl::desc("Reserve GDP contexts for restricted Ada tasks"),
          cl::cat(CompilerOptions));

Error selectEntry(Module &M) {
  Function *F = M.getFunction(Entry);
  if (!F || F->isDeclaration())
    return createStringError(Twine("undefined entry function ") + Entry);
  if (F->getName() != "main")
    if (Function *Previous = M.getFunction("main"))
      Previous->setName("__adapx.original.main");
  if (F->arg_empty()) {
    F->setName("main");
    return Error::success();
  }
  FunctionType *FT = F->getFunctionType();
  if (FT->isVarArg() || (FT->getNumParams() != 2 && FT->getNumParams() != 3) ||
      !FT->getParamType(0)->isIntegerTy(32) ||
      !FT->getParamType(1)->isPointerTy() ||
      (FT->getNumParams() == 3 && !FT->getParamType(2)->isPointerTy()))
    return createStringError(
        "entry arguments must be empty or use the argc/argv convention");
  F->setName("__adapx.entry");
  auto &C = M.getContext();
  IRBuilder<> B(C);
  Function *Start =
      Function::Create(FunctionType::get(F->getReturnType(), false),
                       Function::ExternalLinkage, "main", M);
  B.SetInsertPoint(BasicBlock::Create(C, "entry", Start));
  ArrayType *List = ArrayType::get(B.getPtrTy(), 1);
  auto *Empty = new GlobalVariable(M, List, true, GlobalValue::PrivateLinkage,
                                   ConstantAggregateZero::get(List),
                                   "__adapx.empty.argv");
  SmallVector<Value *> Args{B.getInt32(0), Empty};
  if (FT->getNumParams() == 3)
    Args.push_back(Empty);
  CallInst *Result = B.CreateCall(F, Args);
  Result->setCallingConv(F->getCallingConv());
  if (F->getReturnType()->isVoidTy())
    B.CreateRetVoid();
  else
    B.CreateRet(Result);
  return Error::success();
}

Error writeOutput(StringRef Path, StringRef Contents) {
  // Create the temporary file beside the destination for an atomic rename.
  auto File = sys::fs::TempFile::create(Path + ".tmp-%%%%%%");
  if (!File)
    return File.takeError();
  {
    raw_fd_ostream Stream(File->FD, /*shouldClose=*/false);
    Stream << Contents;
    Stream.flush();
    if (std::error_code EC = Stream.error()) {
      Stream.clear_error();
      return joinErrors(errorCodeToError(EC), File->discard());
    }
  }
  return File->keep(Path);
}
} // namespace

int main(int Argc, char **Argv) {
  InitLLVM Init(Argc, Argv);
  cl::HideUnrelatedOptions(CompilerOptions);
  cl::ParseCommandLineOptions(Argc, Argv, "Compile LLVM IR to iAPX 432 GDP\n");

  LLVMContext Context;
  SMDiagnostic Diagnostic;
  std::unique_ptr<Module> Linked;
  for (const std::string &Path : Inputs) {
    auto Input = parseIRFile(Path, Diagnostic, Context);
    if (!Input) {
      Diagnostic.print(Argv[0], errs());
      return 1;
    }
    if (verifyModule(*Input, &errs()))
      return 1;
    if (!Linked) {
      Linked = std::move(Input);
    } else if (Linker::linkModules(*Linked, std::move(Input))) {
      return 1;
    }
  }
  if (Error Err = selectEntry(*Linked)) {
    logAllUnhandledErrors(std::move(Err), errs(), "adapx-llc: ");
    return 1;
  }
  if (SharedStatics)
    Linked->addModuleFlag(Module::Error, "adapx.bank.shared", 1);
  if (CompactData)
    Linked->addModuleFlag(Module::Error, "adapx.compact.data", 1);
  if (Tasks) {
    if (!SharedStatics || Tasks > 8) {
      errs()
          << "adapx-llc: task count requires shared statics and 1..8 tasks\n";
      return 1;
    }
    Linked->addModuleFlag(Module::Error, "adapx.tasks",
                          static_cast<uint32_t>(Tasks));
  }
  std::string Listing;
  raw_string_ostream AssemblyStream(Listing);
  auto Object =
      adapx::compileModule(*Linked, Assembly ? &AssemblyStream : nullptr);
  if (!Object) {
    logAllUnhandledErrors(Object.takeError(), errs(), "adapx-llc: ");
    return 1;
  }
  auto Contents =
      Assembly ? StringRef(Listing)
               : StringRef(reinterpret_cast<const char *>(Object->data()),
                           Object->size());
  if (Error Err = writeOutput(Output, Contents)) {
    errs() << "adapx-llc: could not write " << Output << ": ";
    logAllUnhandledErrors(std::move(Err), errs());
    return 1;
  }

  return 0;
}
