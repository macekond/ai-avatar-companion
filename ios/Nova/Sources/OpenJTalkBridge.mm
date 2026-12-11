#import "OpenJTalkBridge.h"

// Bare-filename includes match open_jtalk's own source convention (see
// NativeCores/open_jtalk/mecab2njd/mecab2njd.c) — header search paths for
// each subdirectory are set in project.yml, mirroring the CMakeLists.txt
// include_directories() list this library was proven to build with.
#include "mecab.h"
#include "njd.h"
#include "mecab2njd.h"
#include "text2mecab.h"
#include "njd_set_pronunciation.h"
#include "njd_set_digit.h"
#include "njd_set_accent_phrase.h"
#include "njd_set_accent_type.h"
#include "njd_set_unvoiced_vowel.h"
#include "njd_set_long_vowel.h"

#include <cstring>
#include <string>
#include <vector>

namespace {
struct NovaOpenJTalkEngine {
    Mecab mecab;
};
}

NovaOpenJTalkHandle nova_openjtalk_load(const char *dictDir) {
    auto *engine = new NovaOpenJTalkEngine();
    if (!Mecab_initialize(&engine->mecab)) {
        delete engine;
        return nullptr;
    }
    if (!Mecab_load(&engine->mecab, dictDir)) {
        Mecab_clear(&engine->mecab);
        delete engine;
        return nullptr;
    }
    return engine;
}

void nova_openjtalk_free(NovaOpenJTalkHandle handle) {
    if (!handle) return;
    auto *engine = static_cast<NovaOpenJTalkEngine *>(handle);
    Mecab_clear(&engine->mecab);
    delete engine;
}

// Port of pyopenjtalk's run_frontend (openjtalk.pyx): text2mecab ->
// Mecab_analysis -> mecab2njd -> the same fixed njd_set_* sequence -> walk
// the NJD linked list emitting one callback per node.
int nova_openjtalk_analyze(
    NovaOpenJTalkHandle handle,
    const char *text,
    void (*onMorpheme)(NovaMorpheme morpheme, void *context),
    void *context
) {
    if (!handle) return -1;
    auto *engine = static_cast<NovaOpenJTalkEngine *>(handle);

    // text2mecab writes with no length argument. ASCII expands to fullwidth
    // UTF-8 (1 byte -> 3), so the output buffer is 4x the input, on the heap.
    // Cap the input so a huge replay string can't force an unbounded alloc
    // or walk off the 1024-byte feature buffers inside open_jtalk.
    const size_t inputLen = std::strlen(text);
    const size_t capIn = 4096;
    size_t useLen = inputLen < capIn ? inputLen : capIn;
    while (useLen > 0 && useLen < inputLen && (static_cast<unsigned char>(text[useLen]) & 0xC0) == 0x80) {
        useLen--;
    }
    std::string clipped(text, useLen);
    std::vector<char> buff(useLen * 4 + 1);
    text2mecab(buff.data(), clipped.c_str());
    if (!Mecab_analysis(&engine->mecab, buff.data())) return -2;

    NJD njd;
    NJD_initialize(&njd);
    mecab2njd(&njd, Mecab_get_feature(&engine->mecab), Mecab_get_size(&engine->mecab));
    njd_set_pronunciation(&njd);
    njd_set_digit(&njd);
    njd_set_accent_phrase(&njd);
    njd_set_accent_type(&njd);
    njd_set_unvoiced_vowel(&njd);
    njd_set_long_vowel(&njd);

    for (NJDNode *node = njd.head; node != nullptr; node = node->next) {
        NovaMorpheme morpheme;
        morpheme.surface = NJDNode_get_string(node);
        const char *reading = NJDNode_get_read(node);
        morpheme.reading = (reading && reading[0] != '\0') ? reading : nullptr;
        onMorpheme(morpheme, context);
    }

    NJD_refresh(&njd);
    NJD_clear(&njd);
    Mecab_refresh(&engine->mecab);
    return 0;
}
