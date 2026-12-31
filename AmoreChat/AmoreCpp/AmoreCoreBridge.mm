// amore_core Objective-C++ 桥实现（fix51 新增、fix52 扩 Markdown/历史/记忆网）：只做 NSString/Data
// 与核心 UTF-8 字节接口的转换，语义全在 amore_core.cpp。
#import "AmoreCoreBridge.h"
#import "amore_core.h"

#include <cstdint>
#include <functional>
#include <vector>


// ---- fix52：Markdown / 历史搜索 / 记忆网 / 窗口 / 高亮 ----
namespace {
struct PackedTexts {
    std::vector<uint8_t> bytes;
    std::vector<int32_t> lens;
    bool ok = true;
};
PackedTexts packTexts(NSArray<NSString *> *texts) {
    PackedTexts packed;
    for (NSString *text in texts) {
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) { packed.ok = false; return packed; }
        packed.lens.push_back(static_cast<int32_t>(data.length));
        const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
        packed.bytes.insert(packed.bytes.end(), bytes, bytes + data.length);
    }
    return packed;
}
std::vector<int32_t> int32List(NSArray<NSNumber *> *values) {
    std::vector<int32_t> out;
    for (NSNumber *value in values) out.push_back(value.intValue);
    return out;
}
NSString *jsonResult(const std::function<int(uint8_t *, size_t, size_t *)> &fn) {
    size_t need = 0;
    if (fn(nullptr, 0, &need) != 0) return nil;
    std::vector<uint8_t> out(need);
    if (fn(out.data(), need, &need) != 0) return nil;
    return [[NSString alloc] initWithBytes:out.data() length:need
                                  encoding:NSUTF8StringEncoding];
}
NSData *utf8Data(NSString *text) {
    return [text dataUsingEncoding:NSUTF8StringEncoding];
}
}  // namespace


@implementation AmoreCoreBridge

+ (NSArray<NSNumber *> *)tokensBatch:(NSArray<NSString *> *)texts {
    std::vector<uint8_t> packed;
    std::vector<int32_t> lens;
    for (NSString *text in texts) {
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        if (!data) return nil;
        lens.push_back(static_cast<int32_t>(data.length));
        const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
        packed.insert(packed.end(), bytes, bytes + data.length);
    }
    std::vector<int64_t> out(texts.count);
    if (ac_tokens_batch(packed.data(), lens.data(),
                        static_cast<int32_t>(texts.count), out.data()) != 0) return nil;
    NSMutableArray<NSNumber *> *result = [NSMutableArray arrayWithCapacity:texts.count];
    for (int64_t value : out) [result addObject:@(value)];
    return result;
}

+ (NSString *)transformOp:(NSInteger)op text:(NSString *)text {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    size_t outLen = 0;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    if (ac_transform(static_cast<int32_t>(op), AC_MODE_IOS, bytes, data.length,
                     nullptr, 0, &outLen) != 0) return nil;
    std::vector<uint8_t> out(outLen);
    if (ac_transform(static_cast<int32_t>(op), AC_MODE_IOS, bytes, data.length,
                     out.data(), outLen, &outLen) != 0) return nil;
    return [[NSString alloc] initWithBytes:out.data() length:outLen
                                  encoding:NSUTF8StringEncoding];
}

+ (NSArray<NSNumber *> *)lockParse:(NSString *)text {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return nil;
    int32_t kind = 0, minutes = 10;
    if (ac_lock_parse(AC_MODE_IOS, static_cast<const uint8_t *>(data.bytes),
                      data.length, &kind, &minutes) != 0) return nil;
    return @[@(kind), @(minutes)];
}

+ (NSData *)jsonEscape:(NSData *)data {
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    size_t need = ac_json_escape(AC_MODE_IOS, bytes, data.length, nullptr);
    NSMutableData *out = [NSMutableData dataWithLength:need];
    ac_json_escape(AC_MODE_IOS, bytes, data.length,
                   static_cast<uint8_t *>(out.mutableBytes));
    return out;
}

+ (NSNumber *)crc32:(NSData *)data state:(uint32_t)state {
    return @(ac_crc32(static_cast<const uint8_t *>(data.bytes), data.length, state));
}

+ (NSNumber *)utf8Validate:(NSData *)data state:(NSMutableArray<NSNumber *> *)state {
    if (state.count != 3) return nil;
    int32_t remaining = state[0].intValue;
    int32_t lo = state[1].intValue;
    int32_t hi = state[2].intValue;
    int ok = ac_utf8_validate(static_cast<const uint8_t *>(data.bytes), data.length,
                              &remaining, &lo, &hi);
    state[0] = @(remaining);
    state[1] = @(lo);
    state[2] = @(hi);
    return @(ok != 0);
}

+ (NSString *)markdownSplit:(NSString *)text maxBlocks:(int64_t)maxBlocks
           tableCellLimit:(int64_t)tableCellLimit {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_markdown_split_ios(bytes, data.length, maxBlocks, tableCellLimit,
                                    out, cap, outLen);
    });
}

+ (NSString *)markdownMathHTML:(NSString *)text display:(BOOL)display {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_markdown_math_html(bytes, data.length, display ? 1 : 0,
                                        out, cap, outLen);
    });
}

+ (NSString *)markdownStyled:(NSString *)text {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_markdown_styled(bytes, data.length, out, cap, outLen);
    });
}

+ (NSNumber *)markdownContainsInlineMath:(NSString *)text {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    int result = amore_markdown_contains_inline_math(
        static_cast<const uint8_t *>(data.bytes), data.length);
    if (result < 0) return nil;
    return @(result != 0);
}

+ (NSString *)historySearch:(NSString *)term texts:(NSArray<NSString *> *)texts
        sessionTextCounts:(NSArray<NSNumber *> *)sessionTextCounts limit:(int32_t)limit {
    NSData *termData = utf8Data(term);
    PackedTexts packed = packTexts(texts);
    std::vector<int32_t> counts = int32List(sessionTextCounts);
    if (!termData || !packed.ok) return nil;
    const uint8_t *termBytes = static_cast<const uint8_t *>(termData.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_history_search_ios(termBytes, termData.length, packed.bytes.data(),
                                    packed.lens.data(), counts.data(),
                                    static_cast<int32_t>(counts.size()), limit,
                                    out, cap, outLen);
    });
}

+ (NSString *)memoryTopics:(NSString *)text {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_topics(bytes, data.length, out, cap, outLen);
    });
}

+ (NSString *)memoryRecall:(NSString *)query texts:(NSArray<NSString *> *)texts
          sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts
                     roles:(NSData *)roles isCurrent:(NSData *)isCurrent
                     limit:(int32_t)limit {
    NSData *queryData = utf8Data(query);
    PackedTexts packed = packTexts(texts);
    std::vector<int32_t> counts = int32List(sessionMsgCounts);
    if (!queryData || !packed.ok || roles.length != texts.count ||
        isCurrent.length != counts.size()) return nil;
    const uint8_t *queryBytes = static_cast<const uint8_t *>(queryData.bytes);
    const uint8_t *roleBytes = static_cast<const uint8_t *>(roles.bytes);
    const uint8_t *currentBytes = static_cast<const uint8_t *>(isCurrent.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_recall_ios(queryBytes, queryData.length, packed.bytes.data(),
                                   packed.lens.data(), counts.data(),
                                   static_cast<int32_t>(counts.size()), roleBytes,
                                   currentBytes, limit, out, cap, outLen);
    });
}

+ (NSString *)memoryGraphBuild:(NSString *)persona ledger:(NSArray<NSString *> *)ledger
                         texts:(NSArray<NSString *> *)texts
              sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts
                         roles:(NSData *)roles {
    NSData *personaData = utf8Data(persona);
    PackedTexts ledgerPacked = packTexts(ledger);
    PackedTexts packed = packTexts(texts);
    std::vector<int32_t> counts = int32List(sessionMsgCounts);
    if (!personaData || !ledgerPacked.ok || !packed.ok ||
        roles.length != texts.count) return nil;
    const uint8_t *personaBytes = static_cast<const uint8_t *>(personaData.bytes);
    const uint8_t *roleBytes = static_cast<const uint8_t *>(roles.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_graph_build(
            personaBytes, personaData.length, ledgerPacked.bytes.data(),
            ledgerPacked.lens.data(), static_cast<int32_t>(ledger.count),
            packed.bytes.data(), packed.lens.data(), counts.data(),
            static_cast<int32_t>(counts.size()), roleBytes, out, cap, outLen);
    });
}

+ (NSString *)memoryGraphPrompt:(NSString *)persona ledger:(NSArray<NSString *> *)ledger
                          texts:(NSArray<NSString *> *)texts
               sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts
                          roles:(NSData *)roles query:(NSString *)query {
    NSData *personaData = utf8Data(persona);
    NSData *queryData = utf8Data(query);
    PackedTexts ledgerPacked = packTexts(ledger);
    PackedTexts packed = packTexts(texts);
    std::vector<int32_t> counts = int32List(sessionMsgCounts);
    if (!personaData || !queryData || !ledgerPacked.ok || !packed.ok ||
        roles.length != texts.count) return nil;
    const uint8_t *personaBytes = static_cast<const uint8_t *>(personaData.bytes);
    const uint8_t *queryBytes = static_cast<const uint8_t *>(queryData.bytes);
    const uint8_t *roleBytes = static_cast<const uint8_t *>(roles.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_graph_prompt(
            personaBytes, personaData.length, ledgerPacked.bytes.data(),
            ledgerPacked.lens.data(), static_cast<int32_t>(ledger.count),
            packed.bytes.data(), packed.lens.data(), counts.data(),
            static_cast<int32_t>(counts.size()), roleBytes, queryBytes,
            queryData.length, out, cap, outLen);
    });
}

+ (NSString *)memoryExtract:(NSArray<NSString *> *)texts limit:(int32_t)limit {
    PackedTexts packed = packTexts(texts);
    if (!packed.ok) return nil;
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_extract_ios(packed.bytes.data(), packed.lens.data(),
                                    static_cast<int32_t>(texts.count), limit,
                                    out, cap, outLen);
    });
}

+ (NSString *)memoryWorldbookSelect:(NSString *)query
                           contents:(NSArray<NSString *> *)contents
                           keywords:(NSArray<NSString *> *)keywords
                      keywordCounts:(NSArray<NSNumber *> *)keywordCounts
                              flags:(NSData *)flags {
    NSData *queryData = utf8Data(query);
    PackedTexts contentsPacked = packTexts(contents);
    PackedTexts keywordsPacked = packTexts(keywords);
    std::vector<int32_t> counts = int32List(keywordCounts);
    if (!queryData || !contentsPacked.ok || !keywordsPacked.ok ||
        flags.length != contents.count || counts.size() != contents.count) return nil;
    const uint8_t *queryBytes = static_cast<const uint8_t *>(queryData.bytes);
    const uint8_t *flagBytes = static_cast<const uint8_t *>(flags.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_memory_worldbook_select(
            queryBytes, queryData.length, contentsPacked.bytes.data(),
            contentsPacked.lens.data(), keywordsPacked.bytes.data(),
            keywordsPacked.lens.data(), counts.data(), flagBytes,
            static_cast<int32_t>(contents.count), out, cap, outLen);
    });
}

+ (NSString *)windowPage:(NSString *)text offset:(int64_t)offset
               byteLimit:(int64_t)byteLimit {
    NSData *data = utf8Data(text);
    if (!data) return nil;
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_window_page(bytes, data.length, offset, byteLimit,
                                 out, cap, outLen);
    });
}

+ (NSString *)windowRange:(NSArray<NSNumber *> *)costs mode:(int32_t)mode
                   anchor:(int64_t)anchor rowLimit:(int64_t)rowLimit
               textBudget:(int64_t)textBudget {
    std::vector<int64_t> values;
    for (NSNumber *cost in costs) values.push_back(cost.longLongValue);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_window_range(values.data(), static_cast<int32_t>(values.size()),
                                  mode, anchor, rowLimit, textBudget,
                                  out, cap, outLen);
    });
}

+ (NSString *)highlightRanges:(NSString *)code language:(NSString *)language {
    NSData *codeData = utf8Data(code);
    NSData *languageData = utf8Data(language);
    if (!codeData || !languageData) return nil;
    const uint8_t *codeBytes = static_cast<const uint8_t *>(codeData.bytes);
    const uint8_t *languageBytes = static_cast<const uint8_t *>(languageData.bytes);
    return jsonResult([&](uint8_t *out, size_t cap, size_t *outLen) {
        return amore_highlight_ranges(codeBytes, codeData.length, languageBytes,
                                      languageData.length, out, cap, outLen);
    });
}


@end
