// The only C++ in Omen: calls LLVM's linker as a function. src/with_lld.omen uses it.

#include "lld/Common/Driver.h"
#include "llvm/Support/raw_ostream.h"

LLD_HAS_DRIVER(elf)
LLD_HAS_DRIVER(macho)

// The first argument is the name of the linker, `ld64.lld` or `ld.lld`. Returns 0 if it
// worked.
extern "C" int omen_lld(const char *const *arguments, size_t count) {
    lld::Result result = lld::lldMain({arguments, count}, llvm::outs(), llvm::errs(),
        {{lld::Gnu, &lld::elf::link}, {lld::Darwin, &lld::macho::link}});
    llvm::outs().flush();
    return result.retCode;
}
