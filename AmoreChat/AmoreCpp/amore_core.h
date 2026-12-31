// AmoreChat 共享 C++17 核心（amore_core，fix38/fix51 新增）：
// 与农场核心（peachfarm-cpp-core）并列的第二共享核心，双端工程内
// 同步副本逐文件一致（安卓 app/src/main/cpp/amore/、
// iOS AmoreChat/AmoreCpp/）。只下沉纯文本/字节函数，宿主失败回退
// 原 Kotlin/Swift 实现（原实现保留不删）。
//
// 语义定版（读双端原实现后写死，mode 区分已漂移处）：
//  mode 0 = 安卓语义，mode 1 = iOS 语义。
// A. Token 估算：双端公式等价 (6*CJK + other)/4，计数单位 UTF-16
//    code unit（CJK=U+4E00..U+9FFF 计 1.5，代理对计 2 个 other）。
//    estimate 的附加开销双端不同（安卓 +16/条、附件非 localOnly
//    +2048；iOS 无附加），留在宿主求和，核心只批量估文本。
//    fitToCapacity 只有安卓有（iOS 无此函数），核心按安卓实现。
// B. 标记剥离：安卓 [[锁手机:分钟]]/[[解锁手机]]（容忍全角冒号/
//    空格/分钟后缀、独占一行才算决定、剥标记保留段落）；
//    iOS 只有独立行 [[锁手机]]（代码围栏内不算决定、固定 10 分钟）。
//    摘要 clean：安卓 <think|thinking> 大小写不敏感成对剥离，
//    iOS 只有小写 <think>；未闭合不剥（与原正则一致）。
// C. ZIP JSON 转义双端线格式不同：安卓 \b\f 写 \u0008/\u000c，
//    iOS 写 \b/\f 短形式——mode 区分，逐字节与原实现不变。
//    CRC32 为标准 IEEE（poly 0xEDB88320）slicing-by-8，状态为
//    未取反的 running 值（初值 0xFFFFFFFF，结果 ~state）。
// 记忆网：双端语义已漂移（安卓 bigrams 重叠打分 vs iOS topics
//    二元组+英文词），本轮只下沉共用原语（topics/bigrams 重叠/
//    子串命中），宿主主路径暂不切换，待用户定版。
//
// 所有文本接口入参为 UTF-8 字节+长度；非法 UTF-8 返回 -1，
// 宿主据此回退原实现。批量接口一次传打包缓冲+长度数组，
// 避免逐条跨桥。线程：纯函数无状态（CRC 表只读），可并发调用。
#pragma once

#include <cstddef>
#include <cstdint>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    AC_MODE_ANDROID = 0,
    AC_MODE_IOS = 1,
};

// ---- A. Token 估算 + 容量截断 ----
// 单文本估算；非法 UTF-8 返回 -1。
int64_t ac_tokens_utf8(const uint8_t* data, size_t len);
// 批量：packed 为各文本首尾相接，lens[i] 为第 i 段字节数。
// 成功返回 0 并填 out[i]；任一段非法 UTF-8 返回 -1（out 未定义）。
int ac_tokens_batch(const uint8_t* packed, const int32_t* lens,
                    int32_t count, int64_t* out);
// 安卓 ContextCompactor.fitToCapacity 的保留掩码版：costs[i] 为
// 第 i 条 estimate 成本，isAssistant[i]!=0 表示 role==assistant，
// hasHead!=0 表示首条是摘要头。keepOut[i] 填 0/1。恒返回 0。
int ac_fit_capacity(const int64_t* costs, const uint8_t* isAssistant,
                    int32_t count, int32_t hasHead, int64_t capacity,
                    int64_t reserveTokens, uint8_t* keepOut);

// ---- B. 标记剥离 / 摘要 clean ----
// transform 操作码：
enum {
    AC_OP_LOCK_STRIP = 0,       // 锁标记剥离（mode 区分）
    AC_OP_LOCK_VISIBLE = 1,     // 流式可见文本（mode 区分）
    AC_OP_SUMMARY_CLEAN = 2,    // 摘要 think 剥离+trim（mode 区分）
    AC_OP_STRIP_MEMORY = 3,     // <memory>...</memory> 剥离（安卓）
    AC_OP_STRIP_MEMORY_MEDIA = 4, // memory + 历史媒体链接省略（安卓 data 清洗）
    AC_OP_TOPICS_IOS = 5,       // iOS topics，'\n' 连接（记忆原语，未接主路径）
    AC_OP_BIGRAMS_ANDROID = 6,  // 安卓 bigrams 集合，'\n' 连接（同上）
};
// out 为 nullptr 时只算长度。成功返回 0 并填 *outLen；
// outCap 不足返回 1 并填所需长度；非法 UTF-8 返回 -1。
int ac_transform(int32_t op, int32_t mode, const uint8_t* in, size_t inLen,
                 uint8_t* out, size_t outCap, size_t* outLen);
// 锁决定解析：kind 0=无 1=锁 2=解锁；minutes 安卓夹 5..60 缺省 10，
// iOS 固定 10。成功 0，非法 UTF-8 -1。
int ac_lock_parse(int32_t mode, const uint8_t* in, size_t inLen,
                  int32_t* kind, int32_t* minutes);
// 安卓 OperitSummaryPrompt.finish 全量：clean+截 REVIEW_MARKER+
// 可选对话回顾（roles/contents 为打包缓冲，lens 各段字节数，
// isUser[i]!=0 时 head/tail=240/96 否则 280/120，按 UTF-16 长度，
// 切断代理对处以 U+FFFD 代替孤代理）。返回约定同 ac_transform。
int ac_summary_finish_android(
    const uint8_t* text, size_t textLen, int32_t reviewEnabled,
    const uint8_t* title, size_t titleLen,
    const uint8_t* rolesPacked, const int32_t* roleLens,
    const uint8_t* contentsPacked, const int32_t* contentLens,
    const uint8_t* isUser, int32_t count,
    uint8_t* out, size_t outCap, size_t* outLen);

// ---- C. ZIP JSON 转义 + CRC32 + UTF-8 校验 ----
// JSON 字符串内容转义（不含外层引号）。out 为 nullptr 只算长度，
// 返回转义后字节数。mode 区分 \b\f 写法（见头注释）。
size_t ac_json_escape(int32_t mode, const uint8_t* in, size_t inLen,
                      uint8_t* out);
// CRC32 slicing-by-8：state 初值 0xFFFFFFFF，最终值 ~state。
uint32_t ac_crc32(const uint8_t* data, size_t len, uint32_t state);
// 跨块 UTF-8 校验（iOS ZIPWireBody.UTF8State 语义）：
// remaining/lo/hi 为状态进出（初值 0/0x80/0xBF），合法返回 1。
int ac_utf8_validate(const uint8_t* in, size_t inLen,
                     int32_t* remaining, int32_t* lo, int32_t* hi);

// ---- 记忆网原语（未接主路径，待语义定版） ----
// 安卓 bigrams 重叠：query 与每段文本的 distinct bigram 交集大小。
int ac_bigram_overlap_batch(const uint8_t* query, size_t queryLen,
                            const uint8_t* packed, const int32_t* lens,
                            int32_t count, int32_t* out);
// 子串命中打分核：每段 haystack 包含多少个 needle（字节子串，
// 合法 UTF-8 下等价于字符串 contains）。
int ac_substring_hits_batch(const uint8_t* hayPacked, const int32_t* hayLens,
                            int32_t hayCount,
                            const uint8_t* needlePacked,
                            const int32_t* needleLens, int32_t needleCount,
                            int32_t* out);

#ifdef __cplusplus
}  // extern "C"
#endif

#ifdef __cplusplus
extern "C" {
#endif
// ---- fix39 新增：JSON 字符串进出（iOS 按同协议接） ----
// 统一约定：入参为 UTF-8 JSON 对象字节+长度，出参为 UTF-8 JSON
// 对象；out 为 nullptr 只算长度，成功 0 并填 *outLen，outCap
// 不足返回 1 并填所需长度，非法 UTF-8/JSON/字段类型返回 -1，
// 宿主据此回退原实现。字符串长度/截断按 UTF-16 code unit
// （与 Kotlin String / Swift 桥接后的 NSString 语义对齐），
// 切断代理对的孤代理在 JSON 里写 \uXXXX 转义原样保留。
// 字段协议全文见 README「fix39 JSON 协议」。
int amore_markdown_split(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen);
int amore_markdown_latex_prepare(const uint8_t* json, size_t jsonLen,
                                 uint8_t* out, size_t outCap, size_t* outLen);
int amore_markdown_import_split(const uint8_t* json, size_t jsonLen,
                                uint8_t* out, size_t outCap, size_t* outLen);
int amore_history_search(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen);
int amore_history_recall(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen);
int amore_memory_extract(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen);
int amore_memory_recall(const uint8_t* json, size_t jsonLen,
                        uint8_t* out, size_t outCap, size_t* outLen);
int amore_memory_build(const uint8_t* json, size_t jsonLen,
                       uint8_t* out, size_t outCap, size_t* outLen);
int amore_memory_worldbook(const uint8_t* json, size_t jsonLen,
                           uint8_t* out, size_t outCap, size_t* outLen);
#ifdef __cplusplus
}  // extern "C"
#endif

#ifdef __cplusplus
extern "C" {
#endif
// ---- fix52 iOS 增量：Markdown 切分 / 历史搜索 / 记忆网召回主路径 ----
// 本文件 = 共享核心（fix39 JSON 协议，安卓语义）逐字基底 + 本段 iOS
// 语义增量（纯追加，供协调者同步回共享核心；安卓可不用本段 API）。
// 与共享 JSON API 同名的四项加 _ios 后缀避签名冲突：
// amore_markdown_split_ios / amore_history_search_ios /
// amore_memory_recall_ios / amore_memory_extract_ios。iOS 原行为
// （表格/公式/图片/样式块、标题命中+摘录、topics 图召回注入）与
// 安卓语义不同，故 iOS 主路径走本段，共享 API 原样保留。
// 协议（双端同步核对用）：输入为 UTF-8 文本或打包缓冲（packed+lens，
// 与 ac_tokens_batch 同约定），输出为 UTF-8 JSON（out 为 nullptr 只算
// 长度；成功 0、outCap 不足 1 并填所需长度、非法 UTF-8/入参 -1，
// 宿主据此回退原实现）。语义以原 iOS Swift 实现为准逐项复刻；
// 双端统一口径：中文二元组+英文词 topics、子串匹配打分、topics
// 图召回合并（见 amore_memory_*）。
//
// amore_markdown_split: MessageRenderPipeline 的结构切分。
//   maxBlocks=INT64_MAX 表示不限（原 .max）；tableCellLimit 原 256。
//   输出 {"blocks":[{kind,raw,...}]}，kind=text/blank/code/table/
//   formula/image/styled；text 带 text+verbatim（verbatim=true 时宿主
//   用 AttributedString 原样、false 时走 Markdown 解析）；code 带
//   language+code；table 带 rows[[cell]]+columns；formula 带
//   source+display；image 带 url+alt；styled 带 segments
//   [{text,color(string|null),scale,markdown}]（markdown=true 的段
//   宿主按 Markdown 解析拼接，false 为已解析的样式文本段）。
//   AttributedString/高亮配色/公式 HTML 渲染留宿主（公式 HTML 本体
//   见 amore_markdown_math_html）。
int amore_markdown_split_ios(const uint8_t* in, size_t inLen, int64_t maxBlocks,
                         int64_t tableCellLimit,
                         uint8_t* out, size_t outCap, size_t* outLen);
// MathMarkup.html 本体：输出 {"html":string|null}。
int amore_markdown_math_html(const uint8_t* in, size_t inLen, int32_t display,
                             uint8_t* out, size_t outCap, size_t* outLen);
// MathMarkup.styledInline 解析本体：输出 {"segments":[...]|null}，
// segments 同 split 的 styled 段格式；宿主据此建 AttributedString。
int amore_markdown_styled(const uint8_t* in, size_t inLen,
                          uint8_t* out, size_t outCap, size_t* outLen);
// MathMarkup.containsInlineMath：1/0，非法 UTF-8 -1。
int amore_markdown_contains_inline_math(const uint8_t* in, size_t inLen);

// 历史搜索（HistorySearchView.lookup）：sessions 已由宿主按 updatedAt
// 降序排好；packed 每会话依次为 title + 各消息原文（原顺序），
// sessionTextCounts[i]=1+消息数。大小写+变音符不敏感子串匹配
// （localizedStandardContains 近似折叠），每会话取最后一条命中消息，
// 无消息命中时标题命中才入选；excerpt 为命中处前 24/后 110 字形
// 簇、换行换空格。输出 [{"s":会话下标,"m":消息下标|-1,
// "excerpt":string|null}]，最多 limit 条。空 term 输出 []。
int amore_history_search_ios(const uint8_t* term, size_t termLen,
                         const uint8_t* packed, const int32_t* lens,
                         const int32_t* sessionTextCounts, int32_t sessionCount,
                         int32_t limit,
                         uint8_t* out, size_t outCap, size_t* outLen);

// 统一 topics（中文二元组+英文词，停用词过滤）：输出 JSON 字符串数组。
int amore_memory_topics(const uint8_t* in, size_t inLen,
                        uint8_t* out, size_t outCap, size_t* outLen);
// 长期记忆召回（ContextLibrary.recall）：sessions 为宿主已按人设过滤
// 的会话（原顺序），packed 为各会话消息原文（原顺序），
// sessionMsgCounts/roles(0=user,1=assistant,2=其他)/isCurrent 与之
// 对应。query 分词=整词（标点/空白切分、>=2 字、截 24、去重）+
// topics，截 40；子串大小写不敏感打分，当前会话 -1 分；扫描上限
// 3,000,000 字节（越界条不计分并停扫）；输出 ["用户：..."/"助手：..."]
// 按分数降序、同分文本升序，截 limit 条，正文截 1200 字形簇。
int amore_memory_recall_ios(const uint8_t* query, size_t queryLen,
                        const uint8_t* packed, const int32_t* lens,
                        const int32_t* sessionMsgCounts, int32_t sessionCount,
                        const uint8_t* roles, const uint8_t* isCurrent,
                        int32_t limit,
                        uint8_t* out, size_t outCap, size_t* outLen);
// 记忆网建图（MemoryGraphBuilder.build）：sessions 为宿主已切好的
// 窗口（最近 12 会话、每会话最近 80 条，原顺序；核心内倒序扫描），
// ledger 为关键记忆条打包缓冲。输出 {"graph":{"nodes":[...],
// "edges":[...]}}，节点/边字段与宿主 MemoryGraph Codable 一致。
int amore_memory_graph_build(const uint8_t* persona, size_t personaLen,
                             const uint8_t* ledgerPacked, const int32_t* ledgerLens,
                             int32_t ledgerCount,
                             const uint8_t* packed, const int32_t* lens,
                             const int32_t* sessionMsgCounts, int32_t sessionCount,
                             const uint8_t* roles,
                             uint8_t* out, size_t outCap, size_t* outLen);
// 建图+子图召回注入文本（build+promptText 合并，注入主路径）：
// 输出 {"graph":{...},"prompt":string|null}。prompt 相关性=节点权重
// +label 命中 query topics 20 +detail 含任一 query topic 8 +人设/我
// 5，取前 18 节点、边按权重取前 24，文本截 1600 字形簇。
int amore_memory_graph_prompt(const uint8_t* persona, size_t personaLen,
                              const uint8_t* ledgerPacked, const int32_t* ledgerLens,
                              int32_t ledgerCount,
                              const uint8_t* packed, const int32_t* lens,
                              const int32_t* sessionMsgCounts, int32_t sessionCount,
                              const uint8_t* roles,
                              const uint8_t* query, size_t queryLen,
                              uint8_t* out, size_t outCap, size_t* outLen);
// 关键记忆条提取（PersonaEngine.refreshLedger 的提取核）：packed 为
// 宿主按扫描顺序（会话倒序、消息倒序、仅 user/assistant）给的消息
// 原文；关键词句提取+小写去重，输出 JSON 字符串数组，截 limit 条。
// 落盘/旧账保留留宿主。
int amore_memory_extract_ios(const uint8_t* packed, const int32_t* lens,
                         int32_t count, int32_t limit,
                         uint8_t* out, size_t outCap, size_t* outLen);
// 世界书条目触发选择（WorldBookEntry.isTriggered+注入排序）：
// contents/keywords 打包缓冲，keywordCounts[i] 为第 i 条关键词数，
// flags[i] bit0=enabled bit1=constant。输出命中条目下标 JSON 数组
// （常驻在前、原始关键词命中数多在前、同级保持原序）。
int amore_memory_worldbook_select(const uint8_t* query, size_t queryLen,
                                  const uint8_t* contentsPacked, const int32_t* contentLens,
                                  const uint8_t* keywordsPacked, const int32_t* keywordLens,
                                  const int32_t* keywordCounts, const uint8_t* flags,
                                  int32_t entryCount,
                                  uint8_t* out, size_t outCap, size_t* outLen);

// ---- fix52 审计一并下沉的纯计算 ----
// VisibleTextWindow.page 的字节窗口：输出 {"lower":n,"upper":n,
// "total":n}，宿主按 UTF-8 字节偏移切片（与原实现逐字节一致）。
int amore_window_page(const uint8_t* in, size_t inLen, int64_t offset,
                      int64_t byteLimit,
                      uint8_t* out, size_t outCap, size_t* outLen);
// VisibleMessageWindow.ending/around：mode 0=ending(anchor=proposedEnd)
// 1=around(anchor=index)；costs 为各行成本。输出 {"lower":n,"upper":n}。
int amore_window_range(const int64_t* costs, int32_t count, int32_t mode,
                       int64_t anchor, int64_t rowLimit, int64_t textBudget,
                       uint8_t* out, size_t outCap, size_t* outLen);
// CodeHighlighter 的正则区间核：输出 [[utf16Start,utf16Len,kind],...]
// kind 0=关键词 1=数字 2=字符串，按原配色顺序（关键词→数字→字符串）
// 排列，宿主依次上色即与原实现一致；不支持的语言输出 []。
int amore_highlight_ranges(const uint8_t* in, size_t inLen,
                           const uint8_t* language, size_t languageLen,
                           uint8_t* out, size_t outCap, size_t* outLen);

#ifdef __cplusplus
}  // extern "C"
#endif
