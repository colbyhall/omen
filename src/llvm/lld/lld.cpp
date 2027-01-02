// The only C++ in Omen: calls LLVM's linker as a function. src/with_lld.omen uses it.

#include "lld/Common/Driver.h"
#include "llvm/Support/raw_ostream.h"
#include <string>
#include <vector>

#ifdef __linux__
#include <sys/mman.h>
#include <unistd.h>
#else
#include "MachO/InputFiles.h"
#endif

LLD_HAS_DRIVER(elf)
LLD_HAS_DRIVER(macho)

// What the linker should read from memory. `path` is how the arguments call it. There is a
// zero after `bytes`, which isn't part of `size`.
struct File {
    const char *path;
    const char *bytes;
    size_t size;
};

#ifdef __linux__
// Makes a file that is only in memory, and returns its path. It is gone when omen ends.
static std::string path_in_memory(const File &file) {
    int handle = memfd_create(file.path, MFD_CLOEXEC);
    if (handle < 0) return "";
    for (size_t at = 0; at < file.size;) {
        ssize_t count = write(handle, file.bytes + at, file.size - at);
        if (count <= 0) return "";
        at += count;
    }
    return "/proc/self/fd/" + std::to_string(handle);
}
#endif

// The first argument is the name of the linker, `ld64.lld` or `ld.lld`. Returns 0 if it
// worked.
extern "C" int omen_lld(const char *const *given, size_t count, const File *files, size_t file_count) {
    std::vector<const char *> arguments(given, given + count);
#ifdef __linux__
    std::vector<std::string> paths(file_count);
    for (size_t i = 0; i < file_count; i++) {
        paths[i] = path_in_memory(files[i]);
        if (paths[i].empty()) {
            llvm::errs() << "can't keep " << files[i].path << " in memory\n";
            return 1;
        }
        for (const char *&argument : arguments)
            if (llvm::StringRef(argument) == files[i].path) argument = paths[i].c_str();
    }
#else
    // The linker looks here before it opens a file.
    for (size_t i = 0; i < file_count; i++) {
        llvm::StringRef path = files[i].path;
        lld::macho::cachedReads[llvm::CachedHashStringRef(path)] =
            llvm::MemoryBufferRef(llvm::StringRef(files[i].bytes, files[i].size), path);
    }
#endif
    lld::Result result = lld::lldMain(arguments, llvm::outs(), llvm::errs(),
        {{lld::Gnu, &lld::elf::link}, {lld::Darwin, &lld::macho::link}});
    llvm::outs().flush();
    return result.retCode;
}
