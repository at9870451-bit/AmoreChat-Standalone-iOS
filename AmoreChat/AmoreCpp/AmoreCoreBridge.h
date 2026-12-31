// amore_core Objective-C++ 桥（fix51 新增、fix52 扩 Markdown/历史/记忆网）：共享 C++17 核心
// （AmoreChat/AmoreCpp/amore_core.*，与安卓 fix38 同一份源码）的
// 薄转发，不含业务逻辑。失败返回 nil，Swift 宿主回退原实现。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AmoreCoreBridge : NSObject

/// 批量 token 估算：texts 一次传入，返回等长 NSNumber 数组；失败 nil。
+ (nullable NSArray<NSNumber *> *)tokensBatch:(NSArray<NSString *> *)texts;

/// 文本 transform（op 见 amore_core.h，mode 固定 iOS 语义）；失败 nil。
+ (nullable NSString *)transformOp:(NSInteger)op text:(NSString *)text;

/// 锁决定解析：返回 @[kind, minutes]（kind 0无/1锁/2解锁）；失败 nil。
+ (nullable NSArray<NSNumber *> *)lockParse:(NSString *)text;

/// ZIP JSON 转义一块字节（iOS 线格式：\b\f 短形式）；失败 nil。
+ (nullable NSData *)jsonEscape:(NSData *)data;

/// CRC32 一块字节，state 为未取反 running 值（初值 0xFFFFFFFF）。
+ (nullable NSNumber *)crc32:(NSData *)data state:(uint32_t)state;

/// 跨块 UTF-8 校验：state 为 @[remaining, lo, hi] 进出（NSMutableArray
/// 三个 NSNumber），返回是否合法；桥失败返回 nil（宿主回退逐字节）。
+ (nullable NSNumber *)utf8Validate:(NSData *)data state:(NSMutableArray<NSNumber *> *)state;

    /// fix52：Markdown 结构切分，返回 JSON（协议见 amore_core.h）；失败 nil。
    + (nullable NSString *)markdownSplit:(NSString *)text maxBlocks:(int64_t)maxBlocks tableCellLimit:(int64_t)tableCellLimit;
    /// 公式 HTML 本体，返回 {"html":...|null} JSON；失败 nil。
    + (nullable NSString *)markdownMathHTML:(NSString *)text display:(BOOL)display;
    /// 样式段解析，返回 {"segments":[...]|null} JSON；失败 nil。
    + (nullable NSString *)markdownStyled:(NSString *)text;
    /// 是否含行内公式；失败 nil。
    + (nullable NSNumber *)markdownContainsInlineMath:(NSString *)text;
    /// 历史搜索：texts 每会话依次 title+消息原文（会话已按更新时间降序），
    /// 返回命中 JSON 数组；失败 nil。
    + (nullable NSString *)historySearch:(NSString *)term texts:(NSArray<NSString *> *)texts sessionTextCounts:(NSArray<NSNumber *> *)sessionTextCounts limit:(int32_t)limit;
    /// 统一 topics，返回 JSON 字符串数组；失败 nil。
    + (nullable NSString *)memoryTopics:(NSString *)text;
    /// 长期记忆召回：texts 各会话消息原文（原顺序），roles/isCurrent 为
    /// uint8 字节（roles 0=user 1=assistant 2=其他）；返回 JSON 数组；失败 nil。
    + (nullable NSString *)memoryRecall:(NSString *)query texts:(NSArray<NSString *> *)texts sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts roles:(NSData *)roles isCurrent:(NSData *)isCurrent limit:(int32_t)limit;
    /// 记忆网建图（sessions 为宿主切好的 12/80 窗口），返回 {"graph":...}；失败 nil。
    + (nullable NSString *)memoryGraphBuild:(NSString *)persona ledger:(NSArray<NSString *> *)ledger texts:(NSArray<NSString *> *)texts sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts roles:(NSData *)roles;
    /// 建图+子图召回注入文本，返回 {"graph":...,"prompt":...|null}；失败 nil。
    + (nullable NSString *)memoryGraphPrompt:(NSString *)persona ledger:(NSArray<NSString *> *)ledger texts:(NSArray<NSString *> *)texts sessionMsgCounts:(NSArray<NSNumber *> *)sessionMsgCounts roles:(NSData *)roles query:(NSString *)query;
    /// 关键记忆条提取（texts 为扫描顺序消息原文），返回 JSON 数组；失败 nil。
    + (nullable NSString *)memoryExtract:(NSArray<NSString *> *)texts limit:(int32_t)limit;
    /// 世界书触发选择：keywords 为各条目关键词展平，flags bit0=enabled
    /// bit1=constant；返回命中下标 JSON 数组；失败 nil。
    + (nullable NSString *)memoryWorldbookSelect:(NSString *)query contents:(NSArray<NSString *> *)contents keywords:(NSArray<NSString *> *)keywords keywordCounts:(NSArray<NSNumber *> *)keywordCounts flags:(NSData *)flags;
    /// 可见文本字节窗口，返回 {"lower":n,"upper":n,"total":n}；失败 nil。
    + (nullable NSString *)windowPage:(NSString *)text offset:(int64_t)offset byteLimit:(int64_t)byteLimit;
    /// 可见消息行窗口 mode 0=ending 1=around，返回 {"lower":n,"upper":n}；失败 nil。
    + (nullable NSString *)windowRange:(NSArray<NSNumber *> *)costs mode:(int32_t)mode anchor:(int64_t)anchor rowLimit:(int64_t)rowLimit textBudget:(int64_t)textBudget;
    /// 代码高亮区间，返回 [[utf16Start,utf16Len,kind],...] JSON；失败 nil。
    + (nullable NSString *)highlightRanges:(NSString *)code language:(NSString *)language;

@end

NS_ASSUME_NONNULL_END
