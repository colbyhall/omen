// A library in C++, for static_cpp.omen.
#include <stdexcept>
#include <string>
#include <vector>

extern "C" int letters(const char *text, int times) {
    std::vector<std::string> all;
    try {
        for (int i = 0; i < times; i++) { all.push_back(text); }
        if (times > 3) { throw std::runtime_error("too many"); }
    } catch (const std::exception &problem) {
        return -(int)std::string(problem.what()).size();
    }
    int count = 0;
    for (const auto &one : all) { count += one.size(); }
    return count;
}
