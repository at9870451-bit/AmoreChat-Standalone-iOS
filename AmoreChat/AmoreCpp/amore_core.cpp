// amore_core 实现：手写扫描替代正则，边界与双端原实现逐项对齐
// （见 amore_core.h 语义定版注释）。C++17，零外部依赖。
#include "amore_core.h"

#include <algorithm>
#include <cstring>
#include <string>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {

// ---------- UTF-8 / UTF-16 基础 ----------
struct Cp { uint32_t cp; size_t len; bool ok; };
Cp decode(const uint8_t* p, size_t n) {
    if (n == 0) return {0, 0, false};
    uint8_t b = p[0];
    if (b < 0x80) return {b, 1, true};
    auto cont = [&](size_t i) { return i < n && (p[i] & 0xC0) == 0x80; };
    if (b >= 0xC2 && b <= 0xDF && cont(1))
        return {uint32_t(b & 0x1F) << 6 | (p[1] & 0x3F), 2, true};
    if (b >= 0xE0 && b <= 0xEF && cont(1) && cont(2)) {
        uint32_t cp = uint32_t(b & 0x0F) << 12 | uint32_t(p[1] & 0x3F) << 6 | (p[2] & 0x3F);
        if (cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF)) return {0, 0, false};
        if (b == 0xE0 && p[1] < 0xA0) return {0, 0, false};
        if (b == 0xED && p[1] > 0x9F) return {0, 0, false};
        return {cp, 3, true};
    }
    if (b >= 0xF0 && b <= 0xF4 && cont(1) && cont(2) && cont(3)) {
        uint32_t cp = uint32_t(b & 0x07) << 18 | uint32_t(p[1] & 0x3F) << 12 |
                      uint32_t(p[2] & 0x3F) << 6 | (p[3] & 0x3F);
        if (cp < 0x10000 || cp > 0x10FFFF) return {0, 0, false};
        if (b == 0xF0 && p[1] < 0x90) return {0, 0, false};
        if (b == 0xF4 && p[1] > 0x8F) return {0, 0, false};
        return {cp, 4, true};
    }
    return {0, 0, false};
}
bool validUtf8(const uint8_t* p, size_t n) {
    size_t i = 0;
    while (i < n) { Cp c = decode(p + i, n - i); if (!c.ok) return false; i += c.len; }
    return true;
}
void appendCp(std::string& s, uint32_t cp) {
    if (cp < 0x80) s += char(cp);
    else if (cp < 0x800) { s += char(0xC0 | cp >> 6); s += char(0x80 | (cp & 0x3F)); }
    else if (cp < 0x10000) {
        s += char(0xE0 | cp >> 12); s += char(0x80 | ((cp >> 6) & 0x3F)); s += char(0x80 | (cp & 0x3F));
    } else {
        s += char(0xF0 | cp >> 18); s += char(0x80 | ((cp >> 12) & 0x3F));
        s += char(0x80 | ((cp >> 6) & 0x3F)); s += char(0x80 | (cp & 0x3F));
    }
}
struct Decoded { std::vector<uint32_t> cps; std::vector<size_t> offs; bool ok; };
Decoded decodeAll(const uint8_t* p, size_t n) {
    Decoded d; d.ok = true;
    size_t i = 0;
    while (i < n) {
        Cp c = decode(p + i, n - i);
        if (!c.ok) { d.ok = false; return d; }
        d.cps.push_back(c.cp); d.offs.push_back(i); i += c.len;
    }
    d.offs.push_back(n);
    return d;
}
size_t utf16Len(const std::vector<uint32_t>& cps, size_t a, size_t b) {
    size_t t = 0;
    for (size_t i = a; i < b; i++) t += cps[i] > 0xFFFF ? 2 : 1;
    return t;
}

// ---------- 空白定义（双端不同） ----------
// 安卓 Kotlin Char.isWhitespace = Java isWhitespace ∪ isSpaceChar。
bool wsAndroid(uint32_t cp) {
    if (cp >= 0x09 && cp <= 0x0D) return true;
    if (cp >= 0x1C && cp <= 0x1F) return true;
    if (cp == 0x20 || cp == 0xA0 || cp == 0x1680) return true;
    if (cp >= 0x2000 && cp <= 0x200A) return true;
    return cp == 0x2028 || cp == 0x2029 || cp == 0x202F || cp == 0x205F || cp == 0x3000;
}
// iOS CharacterSet.whitespacesAndNewlines / .whitespaces。
bool wsIos(uint32_t cp, bool newlines) {
    if (cp == 0x09 || cp == 0x20 || cp == 0xA0 || cp == 0x1680) return true;
    if (cp >= 0x2000 && cp <= 0x200A) return true;
    if (cp == 0x202F || cp == 0x205F || cp == 0x3000) return true;
    if (!newlines) return false;
    return (cp >= 0x0A && cp <= 0x0D) || cp == 0x85 || cp == 0x2028 || cp == 0x2029;
}
// Java 正则 \s
bool regexWs(uint32_t cp) {
    return cp == 0x20 || cp == 0x09 || cp == 0x0A || cp == 0x0B || cp == 0x0C || cp == 0x0D;
}

// 在 cps[a,b) 上 trim，返回新区间。
std::pair<size_t, size_t> trimRange(const std::vector<uint32_t>& cps, size_t a, size_t b,
                                    int32_t mode, bool iosNewlines = true) {
    auto ws = [&](uint32_t cp) {
        return mode == AC_MODE_IOS ? wsIos(cp, iosNewlines) : wsAndroid(cp);
    };
    while (a < b && ws(cps[a])) a++;
    while (b > a && ws(cps[b - 1])) b--;
    return {a, b};
}
std::string slice(const uint8_t* p, const Decoded& d, size_t a, size_t b) {
    if (a >= b) return std::string();
    return std::string(reinterpret_cast<const char*>(p) + d.offs[a], d.offs[b] - d.offs[a]);
}
std::string trimmed(const uint8_t* p, size_t n, int32_t mode) {
    Decoded d = decodeAll(p, n);
    auto r = trimRange(d.cps, 0, d.cps.size(), mode);
    return slice(p, d, r.first, r.second);
}
bool startsWithUtf8(const std::vector<uint32_t>& cps, size_t at, const char* utf8) {
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(utf8), std::strlen(utf8));
    if (at + d.cps.size() > cps.size()) return false;
    for (size_t i = 0; i < d.cps.size(); i++) if (cps[at + i] != d.cps[i]) return false;
    return true;
}
size_t cpLenOf(const char* utf8) {
    return decodeAll(reinterpret_cast<const uint8_t*>(utf8), std::strlen(utf8)).cps.size();
}

// ---------- A. Token ----------
int64_t tokensOf(const uint8_t* p, size_t n, bool& ok) {
    int64_t cjk = 0, other = 0;
    size_t i = 0;
    while (i < n) {
        Cp c = decode(p + i, n - i);
        if (!c.ok) { ok = false; return -1; }
        if (c.cp >= 0x4E00 && c.cp <= 0x9FFF) cjk += 1;
        else other += c.cp > 0xFFFF ? 2 : 1;
        i += c.len;
    }
    ok = true;
    return (6 * cjk + other) / 4;
}

// ---------- B. 锁标记（安卓正则手写扫描） ----------
// 在 cps 的 pos 处尝试匹配锁/解锁标记，成功返回结束下标（独占），
// minutesOut 为捕获分钟（-1 无捕获）。requireEntire 时须吃满 [pos,end)。
struct MarkerHit { bool ok; size_t end; int minutes; bool lock; };
MarkerHit matchLockMarker(const std::vector<uint32_t>& c, size_t pos, size_t end, bool lock) {
    MarkerHit miss{false, pos, -1, lock};
    size_t i = pos;
    auto eat = [&](uint32_t cp) { if (i < end && c[i] == cp) { i++; return true; } return false; };
    auto skipWs = [&] { while (i < end && regexWs(c[i])) i++; };
    if (!eat('[') || !eat('[')) return miss;
    skipWs();
    const char* word = lock ? "锁手机" : "解锁手机";
    if (!startsWithUtf8(c, i, word) || i + cpLenOf(word) > end) return miss;
    i += cpLenOf(word);
    if (!lock) {
        skipWs();
        if (eat(']') && eat(']')) return {true, i, -1, false};
        return miss;
    }
    size_t afterWord = i;
    // 可选组 ([:：]\s*(\d{1,3})\s*(分钟)?)? 先试有组，再试无组（正则顺序）。
    skipWs();
    if (i < end && (c[i] == ':' || c[i] == 0xFF1A)) {
        i++; skipWs();
        size_t digitStart = i;
        int digits = 0;
        while (i < end && c[i] >= '0' && c[i] <= '9' && digits < 4) { i++; digits++; }
        // \d{1,3} 贪婪回溯：从 min(digits,3) 往下试。
        for (int take = std::min(digits, 3); take >= 1; take--) {
            size_t j = digitStart + size_t(take);
            int minutes = 0;
            for (int k = 0; k < take; k++) minutes = minutes * 10 + int(c[digitStart + k] - '0');
            auto tryTail = [&](size_t j0, bool withSuffix) -> MarkerHit {
                size_t t = j0;
                while (t < end && regexWs(c[t])) t++;
                if (withSuffix) {
                    if (!startsWithUtf8(c, t, "分钟") || t + 2 > end) return miss;
                    t += 2;
                }
                while (t < end && regexWs(c[t])) t++;
                if (t + 1 < end && c[t] == ']' && c[t + 1] == ']')
                    return {true, t + 2, minutes, true};
                return miss;
            };
            // 正则顺序：\s*(分钟)? 中 \s* 贪婪、后缀可选；
            // 先带后缀（\s* 吃完空白后接分钟），再不带。
            MarkerHit h = tryTail(j, true);
            if (h.ok) return h;
            h = tryTail(j, false);
            if (h.ok) return h;
        }
        return miss;
    }
    i = afterWord;
    skipWs();
    if (eat(']') && eat(']')) return {true, i, -1, true};
    return miss;
}
// 全文找所有标记（replace 语义：左到右不重叠，锁优先于解锁？
// 安卓是先 replace(lock) 再 replace(unlock) 两遍；两遍结果等价于
// 先删全部锁标记再删解锁标记——标记互不嵌套含对方完整形态时一致；
// 极端嵌套 [[锁手机[[解锁手机]]]] 第一遍锁不匹配、解锁删后剩
// [[锁手机]] 不再删。两遍实现严格复刻。）
std::string replaceMarkers(const uint8_t* p, size_t n, bool lockPass) {
    Decoded d = decodeAll(p, n);
    std::string out;
    size_t i = 0;
    while (i < d.cps.size()) {
        if (d.cps[i] == '[') {
            MarkerHit h = matchLockMarker(d.cps, i, d.cps.size(), lockPass);
            if (h.ok) { i = h.end; continue; }
        }
        out.append(reinterpret_cast<const char*>(p) + d.offs[i], d.offs[i + 1] - d.offs[i]);
        i++;
    }
    return out;
}
bool containsMarker(const uint8_t* p, size_t n, bool lock) {
    Decoded d = decodeAll(p, n);
    for (size_t i = 0; i < d.cps.size(); i++)
        if (d.cps[i] == '[' && matchLockMarker(d.cps, i, d.cps.size(), lock).ok) return true;
    return false;
}
// Kotlin lines()：\r\n|\r|\n 分隔，尾随分隔符不产生空尾行，"" -> [""]。
std::vector<std::pair<size_t, size_t>> kotlinLines(const std::vector<uint32_t>& c) {
    std::vector<std::pair<size_t, size_t>> lines;
    size_t start = 0, i = 0;
    while (i < c.size()) {
        if (c[i] == '\n' || c[i] == '\r') {
            lines.push_back({start, i});
            if (c[i] == '\r' && i + 1 < c.size() && c[i + 1] == '\n') i++;
            i++; start = i;
        } else i++;
    }
    if (start < c.size() || lines.empty()) lines.push_back({start, c.size()});
    return lines;
}
// Swift split(separator:"\n", omittingEmptySubsequences:false)
std::vector<std::pair<size_t, size_t>> swiftLines(const std::vector<uint32_t>& c) {
    std::vector<std::pair<size_t, size_t>> lines;
    size_t start = 0;
    for (size_t i = 0; i < c.size(); i++)
        if (c[i] == '\n') { lines.push_back({start, i}); start = i + 1; }
    lines.push_back({start, c.size()});
    return lines;
}

std::string lockStripAndroid(const uint8_t* p, size_t n) {
    if (!containsMarker(p, n, true) && !containsMarker(p, n, false))
        return std::string(reinterpret_cast<const char*>(p), n);
    std::string step = replaceMarkers(p, n, true);
    step = replaceMarkers(reinterpret_cast<const uint8_t*>(step.data()), step.size(), false);
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(step.data()), step.size());
    auto lines = kotlinLines(d.cps);
    std::string joined;
    for (size_t li = 0; li < lines.size(); li++) {
        size_t a = lines[li].first, b = lines[li].second;
        while (b > a && wsAndroid(d.cps[b - 1])) b--;  // trimEnd
        if (li) joined += '\n';
        joined += slice(reinterpret_cast<const uint8_t*>(step.data()), d, a, b);
    }
    // replace(Regex("\n{3,}"), "\n\n") 后 trim()
    std::string collapsed;
    for (size_t i = 0; i < joined.size();) {
        if (joined[i] == '\n') {
            size_t j = i;
            while (j < joined.size() && joined[j] == '\n') j++;
            collapsed += (j - i >= 3) ? "\n\n" : joined.substr(i, j - i);
            i = j;
        } else collapsed += joined[i++];
    }
    return trimmed(reinterpret_cast<const uint8_t*>(collapsed.data()), collapsed.size(),
                   AC_MODE_ANDROID);
}
const char* kIosToken = "[[锁手机]]";
std::string lockStripIos(const uint8_t* p, size_t n) {
    std::string text(reinterpret_cast<const char*>(p), n);
    if (text.find(kIosToken) == std::string::npos) return text;
    Decoded d = decodeAll(p, n);
    auto lines = swiftLines(d.cps);
    std::string joined;
    bool first = true;
    for (auto& ln : lines) {
        auto r = trimRange(d.cps, ln.first, ln.second, AC_MODE_IOS, false);
        if (slice(p, d, r.first, r.second) == kIosToken) continue;
        std::string line = slice(p, d, ln.first, ln.second);
        // replacingOccurrences(token, "")
        std::string cleaned;
        for (size_t at = 0;;) {
            size_t f = line.find(kIosToken, at);
            if (f == std::string::npos) { cleaned += line.substr(at); break; }
            cleaned += line.substr(at, f - at);
            at = f + std::strlen(kIosToken);
        }
        if (!first) joined += '\n';
        first = false;
        joined += cleaned;
    }
    return trimmed(reinterpret_cast<const uint8_t*>(joined.data()), joined.size(), AC_MODE_IOS);
}
bool partialMarkerAndroid(const std::vector<uint32_t>& c, size_t a, size_t b) {
    // ^\[\[?(锁|解|锁手|解锁|锁手机|解锁手机)?\s*([:：]\s*\d{0,3}\s*(分|分钟)?)?\]?$
    size_t i = a;
    if (i >= b || c[i] != '[') return false;
    i++;
    if (i < b && c[i] == '[') i++;
    static const char* words[] = {"解锁手机", "锁手机", "解锁", "锁手", "锁", "解"};
    size_t afterBracket = i;
    bool matched = false;
    // 词组可选：逐个候选（含不选）试完整尾巴，任一吃满即真。
    for (int w = -1; w < 6 && !matched; w++) {
        i = afterBracket;
        if (w >= 0) {
            if (!startsWithUtf8(c, i, words[w]) || i + cpLenOf(words[w]) > b) continue;
            i += cpLenOf(words[w]);
        }
        size_t afterWord = i;
        for (int group = 0; group < 2 && !matched; group++) {
            i = afterWord;
            while (i < b && regexWs(c[i])) i++;
            if (group == 0) {
                if (i >= b || (c[i] != ':' && c[i] != 0xFF1A)) continue;
                i++;
                while (i < b && regexWs(c[i])) i++;
                int digits = 0;
                while (i < b && c[i] >= '0' && c[i] <= '9' && digits < 3) { i++; digits++; }
                while (i < b && regexWs(c[i])) i++;
                if (startsWithUtf8(c, i, "分钟") && i + 2 <= b) i += 2;
                else if (i < b && startsWithUtf8(c, i, "分")) i += 1;
            }
            if (i < b && c[i] == ']') i++;
            if (i == b) matched = true;
        }
    }
    return matched;
}
std::string lockVisibleAndroid(const uint8_t* p, size_t n) {
    std::string text = lockStripAndroid(p, n);
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(text.data()), text.size());
    size_t at = d.cps.size();
    for (size_t i = d.cps.size(); i-- > 0;) if (d.cps[i] == '[') { at = i; break; }
    if (at == d.cps.size()) return text;
    if (utf16Len(d.cps, at, d.cps.size()) <= 16 &&
        partialMarkerAndroid(d.cps, at, d.cps.size())) {
        std::string head = slice(reinterpret_cast<const uint8_t*>(text.data()), d, 0, at);
        Decoded hd = decodeAll(reinterpret_cast<const uint8_t*>(head.data()), head.size());
        size_t b = hd.cps.size();
        while (b > 0 && wsAndroid(hd.cps[b - 1])) b--;
        return slice(reinterpret_cast<const uint8_t*>(head.data()), hd, 0, b);
    }
    return text;
}
std::string lockVisibleIos(const uint8_t* p, size_t n) {
    std::string value = lockStripIos(p, n);
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(value.data()), value.size());
    auto tailIsPrefix = [&](size_t a, size_t b) {
        auto r = trimRange(d.cps, a, b, AC_MODE_IOS, false);
        if (r.first >= r.second) return false;
        std::string tail = slice(reinterpret_cast<const uint8_t*>(value.data()), d, r.first, r.second);
        return std::string(kIosToken).rfind(tail, 0) == 0;
    };
    size_t nl = d.cps.size();
    for (size_t i = d.cps.size(); i-- > 0;) if (d.cps[i] == '\n') { nl = i; break; }
    if (nl != d.cps.size()) {
        if (tailIsPrefix(nl + 1, d.cps.size()))
            return slice(reinterpret_cast<const uint8_t*>(value.data()), d, 0, nl);
    } else if (tailIsPrefix(0, d.cps.size())) return std::string();
    return value;
}

// 成对标签剥离：<tag>...</tag> 非贪婪，找不到闭合则该开标签不剥
// 并继续向后找（与正则回溯一致）。caseInsensitive 仅 ASCII 字母。
std::string stripTagPair(const uint8_t* p, size_t n, const char* tag, bool caseInsensitive) {
    Decoded d = decodeAll(p, n);
    std::string open = std::string("<") + tag + ">";
    std::string close = std::string("</") + tag + ">";
    auto matchAt = [&](size_t at, const std::string& pat) {
        if (at + pat.size() > d.cps.size()) return false;
        for (size_t i = 0; i < pat.size(); i++) {
            uint32_t a = d.cps[at + i], b = uint8_t(pat[i]);
            if (caseInsensitive) {
                if (a >= 'A' && a <= 'Z') a += 32;
                if (b >= 'A' && b <= 'Z') b += 32;
            }
            if (a != b) return false;
        }
        return true;
    };
    std::string out;
    size_t i = 0;
    while (i < d.cps.size()) {
        if (d.cps[i] == '<' && matchAt(i, open)) {
            size_t j = i + open.size();
            bool found = false;
            for (; j + close.size() <= d.cps.size(); j++)
                if (matchAt(j, close)) { found = true; break; }
            if (found) { i = j + close.size(); continue; }
        }
        out.append(reinterpret_cast<const char*>(p) + d.offs[i], d.offs[i + 1] - d.offs[i]);
        i++;
    }
    return out;
}
std::string summaryClean(const uint8_t* p, size_t n, int32_t mode) {
    std::string s;
    if (mode == AC_MODE_IOS) {
        s = stripTagPair(p, n, "think", false);
    } else {
        // <(think|thinking)>...</\1>：先试 thinking 再 think 无差别
        // （think 后须紧跟 '>'，thinking 不会被 think 误吃）。
        // 两标签交错嵌套时正则按出现顺序匹配，故单遍扫描：
        Decoded d = decodeAll(p, n);
        auto matchTag = [&](size_t at, const char* tag, bool closing) -> size_t {
            size_t i = at;
            if (i >= d.cps.size() || d.cps[i] != '<') return 0;
            i++;
            if (closing) { if (i >= d.cps.size() || d.cps[i] != '/') return 0; i++; }
            for (size_t k = 0; tag[k]; k++, i++) {
                if (i >= d.cps.size()) return 0;
                uint32_t a = d.cps[i];
                if (a >= 'A' && a <= 'Z') a += 32;
                if (a != uint32_t(uint8_t(tag[k]))) return 0;
            }
            if (i >= d.cps.size() || d.cps[i] != '>') return 0;
            return i + 1 - at;
        };
        size_t i = 0;
        while (i < d.cps.size()) {
            const char* tag = nullptr;
            size_t openLen = 0;
            if (d.cps[i] == '<') {
                if ((openLen = matchTag(i, "thinking", false))) tag = "thinking";
                else if ((openLen = matchTag(i, "think", false))) tag = "think";
            }
            if (tag) {
                size_t j = i + openLen;
                bool found = false;
                size_t closeLen = 0;
                for (; j < d.cps.size(); j++)
                    if ((closeLen = matchTag(j, tag, true))) { found = true; break; }
                if (found) { i = j + closeLen; continue; }
            }
            s.append(reinterpret_cast<const char*>(p) + d.offs[i], d.offs[i + 1] - d.offs[i]);
            i++;
        }
    }
    return trimmed(reinterpret_cast<const uint8_t*>(s.data()), s.size(), mode);
}
std::string stripMemoryMedia(const uint8_t* p, size_t n) {
    std::string s = stripTagPair(p, n, "memory", false);
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(s.data()), s.size());
    std::string out;
    size_t i = 0;
    while (i < d.cps.size()) {
        bool done = false;
        if (d.cps[i] == '!' && i + 1 < d.cps.size() && d.cps[i + 1] == '[') {
            size_t j = i + 2;
            while (j < d.cps.size() && d.cps[j] != ']') j++;
            if (j + 1 < d.cps.size() && d.cps[j] == ']' && d.cps[j + 1] == '(') {
                size_t k = j + 2;
                while (k < d.cps.size() && d.cps[k] != ')') k++;
                if (k < d.cps.size()) {
                    out += "[历史媒体链接省略]";
                    i = k + 1;
                    done = true;
                }
            }
        }
        if (!done) {
            out.append(s.data() + d.offs[i], d.offs[i + 1] - d.offs[i]);
            i++;
        }
    }
    return out;
}

// ---------- 记忆原语 ----------
uint32_t lowerCp(uint32_t cp) {
    if (cp >= 'A' && cp <= 'Z') return cp + 32;
    if (cp >= 0xC0 && cp <= 0xDE && cp != 0xD7) return cp + 32;
    if (cp >= 0x391 && cp <= 0x3A1) return cp + 32;
    if (cp >= 0x3A3 && cp <= 0x3AB) return cp + 32;
    if (cp >= 0x410 && cp <= 0x42F) return cp + 32;
    if (cp == 0x130) return 'i';  // 近似（原实现全 Unicode 小写）
    if (cp >= 0xFF21 && cp <= 0xFF3A) return cp + 32;
    return cp;
}
bool isPunct(uint32_t cp) {  // \p{P} 主要区间近似
    if (cp < 0x80)
        return (cp >= 0x21 && cp <= 0x2F) || (cp >= 0x3A && cp <= 0x40) ||
               (cp >= 0x5B && cp <= 0x5E) || cp == 0x5F || (cp >= 0x7B && cp <= 0x7E);
    static const uint32_t ranges[][2] = {
        {0xA1,0xA1},{0xAB,0xAB},{0xB7,0xB7},{0xBB,0xBB},{0xBF,0xBF},{0x37E,0x37E},
        {0x387,0x387},{0x55A,0x55F},{0x589,0x589},{0x5BE,0x5BE},{0x5C0,0x5C0},
        {0x5C3,0x5C3},{0x5C6,0x5C6},{0x5F3,0x5F4},{0x609,0x60D},{0x61B,0x61B},
        {0x61E,0x61F},{0x66A,0x66D},{0x6D4,0x6D4},{0x700,0x70D},{0x7F7,0x7F8},
        {0x830,0x83E},{0x85E,0x85E},{0x964,0x965},{0x970,0x970},{0xDF4,0xDF4},
        {0xE4F,0xE4F},{0xE5A,0xE5B},{0xF04,0xF12},{0xF14,0xF14},{0xF3A,0xF3D},
        {0x104A,0x104F},{0x10FB,0x10FB},{0x1360,0x1368},{0x166D,0x166E},
        {0x169B,0x169C},{0x16EB,0x16ED},{0x1735,0x1736},{0x17D4,0x17D6},
        {0x1800,0x180A},{0x1944,0x1945},{0x19DE,0x19DF},{0x1A1E,0x1A1F},
        {0x1AA0,0x1AA6},{0x1AA8,0x1AAD},{0x1B5A,0x1B60},{0x1BFC,0x1BFF},
        {0x1C3B,0x1C3F},{0x1C7E,0x1C7F},{0x1CC0,0x1CC7},{0x2010,0x2027},
        {0x2030,0x2043},{0x2045,0x2051},{0x2053,0x205E},{0x207D,0x207E},
        {0x208D,0x208E},{0x2308,0x230B},{0x2329,0x232A},{0x2768,0x2775},
        {0x27C5,0x27C6},{0x27E6,0x27EF},{0x2983,0x2998},{0x29D8,0x29DB},
        {0x29FC,0x29FD},{0x2CF9,0x2CFC},{0x2CFE,0x2CFF},{0x2D70,0x2D70},
        {0x2E00,0x2E2E},{0x2E30,0x2E4F},{0x3001,0x3003},{0x3008,0x3011},
        {0x3014,0x301F},{0x3030,0x3030},{0x303D,0x303D},{0x30A0,0x30A0},
        {0x30FB,0x30FB},{0xA4FE,0xA4FF},{0xA60D,0xA60F},{0xA673,0xA673},
        {0xA67E,0xA67E},{0xA6F2,0xA6F7},{0xA874,0xA877},{0xA8CE,0xA8CF},
        {0xA8F8,0xA8FA},{0xA92E,0xA92E},{0xA95F,0xA95F},{0xA9C1,0xA9CD},
        {0xA9DE,0xA9DF},{0xA9F0,0xA9F9},{0xAA5C,0xAA5F},{0xAADE,0xAADF},
        {0xAAF0,0xAAF1},{0xABEB,0xABEB},{0xFD3E,0xFD3F},{0xFE10,0xFE19},
        {0xFE30,0xFE32},{0xFE41,0xFE44},{0xFE47,0xFE48},{0xFE4D,0xFE4F},
        {0xFE50,0xFE57},{0xFE5F,0xFE61},{0xFE63,0xFE63},{0xFE68,0xFE68},
        {0xFE6A,0xFE6B},{0xFF01,0xFF03},{0xFF05,0xFF0A},{0xFF0C,0xFF0F},
        {0xFF1A,0xFF1B},{0xFF1F,0xFF1F},{0xFF20,0xFF20},{0xFF3B,0xFF3D},
        {0xFF3F,0xFF3F},{0xFF5B,0xFF5D},{0xFF5F,0xFF65},{0xFFE8,0xFFEC},
    };
    for (auto& r : ranges) if (cp >= r[0] && cp <= r[1]) return true;
    return false;
}
// 安卓 bigrams 的 UTF-16 unit 序列（小写、去 [\s\p{P}]）。
std::vector<uint16_t> bigramUnits(const uint8_t* p, size_t n, bool& ok) {
    Decoded d = decodeAll(p, n);
    ok = d.ok;
    std::vector<uint16_t> units;
    if (!ok) return units;
    for (uint32_t raw : d.cps) {
        uint32_t cp = lowerCp(raw);
        if (regexWs(cp) || isPunct(cp)) continue;
        if (cp > 0xFFFF) {
            uint32_t v = cp - 0x10000;
            units.push_back(uint16_t(0xD800 + (v >> 10)));
            units.push_back(uint16_t(0xDC00 + (v & 0x3FF)));
        } else units.push_back(uint16_t(cp));
    }
    return units;
}
std::unordered_set<uint32_t> bigramSet(const uint8_t* p, size_t n, bool& ok) {
    auto units = bigramUnits(p, n, ok);
    std::unordered_set<uint32_t> set;
    if (!ok) return set;
    if (units.size() == 1) set.insert(units[0]);
    for (size_t i = 0; i + 1 < units.size(); i++)
        set.insert(uint32_t(units[i]) << 16 | units[i + 1]);
    return set;
}
bool isLetterCp(uint32_t cp) {  // Swift Character.isLetter 近似
    if ((cp >= 'A' && cp <= 'Z') || (cp >= 'a' && cp <= 'z')) return true;
    if (cp >= 0xAA && cp <= 0x2FF && cp != 0xB7 && cp != 0xD7 && cp != 0xF7) return true;
    if (cp >= 0x370 && cp <= 0x167F) return true;
    if (cp >= 0x1681 && cp <= 0x180D) return true;
    if (cp >= 0x18B0 && cp <= 0x1FFF) return true;
    if (cp >= 0x3040 && cp <= 0x30FF) return true;
    if (cp >= 0x3400 && cp <= 0x4DBF) return true;
    if (cp >= 0xAC00 && cp <= 0xD7AF) return true;
    if (cp >= 0xF900 && cp <= 0xFAFF) return true;
    if (cp >= 0xFF66 && cp <= 0xFF9D) return true;
    if (cp >= 0xFF21 && cp <= 0xFF3A) return true;
    if (cp >= 0xFF41 && cp <= 0xFF5A) return true;
    if (cp >= 0x10000 && cp < 0x1F300) return true;
    return false;
}
bool isNumberCp(uint32_t cp) {
    if (cp >= '0' && cp <= '9') return true;
    if (cp == 0xB2 || cp == 0xB3 || (cp >= 0xBC && cp <= 0xBE)) return true;
    if (cp >= 0x660 && cp <= 0x669) return true;
    if (cp >= 0x6F0 && cp <= 0x6F9) return true;
    if (cp >= 0x966 && cp <= 0x96F) return true;
    if (cp >= 0xFF10 && cp <= 0xFF19) return true;
    return false;
}
std::string topicsIos(const uint8_t* p, size_t n) {
    static const char* stop[] = {
        "我们","你们","他们","这个","那个","什么","怎么","可以","不是","没有",
        "就是","还是","已经","一个","一下","现在","今天","明天","昨天","真的",
        "觉得","知道","因为","所以","但是","如果","然后","还有","这样","那样",
        "自己","时候","事情","东西","的话","嗯嗯","哈哈","好的","好吧",
        "the","and","you","that","with","for","this","have","are","was"};
    Decoded d = decodeAll(p, n);
    std::vector<uint32_t> c;
    for (uint32_t cp : d.cps) c.push_back(lowerCp(cp));
    std::vector<std::string> result;
    std::unordered_set<std::string> seen;
    auto isCjk = [](uint32_t cp) { return cp >= 0x4E00 && cp <= 0x9FFF; };
    auto wordOf = [&](size_t a, size_t b) {
        std::string w;
        for (size_t i = a; i < b; i++) appendCp(w, c[i]);
        return w;
    };
    auto isStop = [&](const std::string& w) {
        for (auto s : stop) if (w == s) return true;
        return false;
    };
    size_t i = 0;
    while (i < c.size()) {
        if (isCjk(c[i])) {
            if (i + 1 < c.size() && isCjk(c[i + 1])) {
                std::string w = wordOf(i, i + 2);
                if (!isStop(w) && seen.insert(w).second) result.push_back(w);
            }
            i++;
        } else if (isLetterCp(c[i]) || isNumberCp(c[i])) {
            size_t j = i;
            while (j < c.size() && (isLetterCp(c[j]) || isNumberCp(c[j]))) j++;
            std::string w = wordOf(i, j);
            if (j - i >= 3 && !isStop(w) && seen.insert(w).second) result.push_back(w);
            i = j;
        } else i++;
    }
    std::string out;
    for (size_t k = 0; k < result.size(); k++) { if (k) out += '\n'; out += result[k]; }
    return out;
}
int emit(const std::string& s, uint8_t* out, size_t outCap, size_t* outLen) {
    *outLen = s.size();
    if (!out) return 0;
    if (outCap < s.size()) return 1;
    if (!s.empty()) std::memcpy(out, s.data(), s.size());
    return 0;
}

}  // namespace

namespace {
// 64 位饱和加法：替代 __int128 累加（armeabi-v7a 等 32 位目标不支持 __int128）。
inline int64_t acSatAdd(int64_t a, int64_t b) {
    if (b > 0 && a > INT64_MAX - b) return INT64_MAX;
    if (b < 0 && a < INT64_MIN - b) return INT64_MIN;
    return a + b;
}
}  // namespace

extern "C" {

int64_t ac_tokens_utf8(const uint8_t* data, size_t len) {
    bool ok;
    return tokensOf(data, len, ok);
}
int ac_tokens_batch(const uint8_t* packed, const int32_t* lens, int32_t count, int64_t* out) {
    size_t at = 0;
    for (int32_t i = 0; i < count; i++) {
        if (lens[i] < 0) return -1;
        bool ok;
        out[i] = tokensOf(packed + at, size_t(lens[i]), ok);
        if (!ok) return -1;
        at += size_t(lens[i]);
    }
    return 0;
}
int ac_fit_capacity(const int64_t* costs, const uint8_t* isAssistant, int32_t count,
                    int32_t hasHead, int64_t capacity, int64_t reserveTokens, uint8_t* keepOut) {
    for (int32_t i = 0; i < count; i++) keepOut[i] = 1;
    if (capacity <= 0 || count <= 2) return 0;
    int64_t budget = capacity - reserveTokens;
    if (budget < 1024) budget = 1024;
    // 32 位 ARM（armeabi-v7a）没有 __int128；用饱和加法保持不溢出的语义。
    int64_t total = 0;
    for (int32_t i = 0; i < count; i++) total = acSatAdd(total, costs[i]);
    if (total <= budget) return 0;
    int32_t bodyStart = (hasHead && count > 0) ? 1 : 0;
    int64_t used = bodyStart ? costs[0] : 0;
    int32_t keptFrom = count;  // body 内保留区间 [keptFrom, count)
    for (int32_t i = count - 1; i >= bodyStart; i--) {
        if (keptFrom < count && acSatAdd(used, costs[i]) > budget) break;
        keptFrom = i;
        used += costs[i];
    }
    // tail = kept.dropWhile { assistant }.ifEmpty { kept }
    int32_t tailFrom = keptFrom;
    while (tailFrom < count && isAssistant[tailFrom]) tailFrom++;
    if (tailFrom >= count) tailFrom = keptFrom;
    for (int32_t i = 0; i < count; i++)
        keepOut[i] = (i < bodyStart || i >= tailFrom) ? 1 : 0;
    return 0;
}

int ac_transform(int32_t op, int32_t mode, const uint8_t* in, size_t inLen,
                 uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen)) return -1;
    std::string s;
    switch (op) {
        case AC_OP_LOCK_STRIP:
            s = mode == AC_MODE_IOS ? lockStripIos(in, inLen) : lockStripAndroid(in, inLen);
            break;
        case AC_OP_LOCK_VISIBLE:
            s = mode == AC_MODE_IOS ? lockVisibleIos(in, inLen) : lockVisibleAndroid(in, inLen);
            break;
        case AC_OP_SUMMARY_CLEAN: s = summaryClean(in, inLen, mode); break;
        case AC_OP_STRIP_MEMORY: s = stripTagPair(in, inLen, "memory", false); break;
        case AC_OP_STRIP_MEMORY_MEDIA: s = stripMemoryMedia(in, inLen); break;
        case AC_OP_TOPICS_IOS: s = topicsIos(in, inLen); break;
        case AC_OP_BIGRAMS_ANDROID: {
            bool ok;
            auto units = bigramUnits(in, inLen, ok);
            if (!ok) return -1;
            std::unordered_set<uint32_t> seen;
            std::vector<std::string> parts;
            auto pushUnits = [&](const uint16_t* u, size_t m) {
                std::string w;
                for (size_t k = 0; k < m; k++) {
                    uint16_t unit = u[k];
                    if (unit >= 0xD800 && unit <= 0xDBFF && k + 1 < m &&
                        u[k + 1] >= 0xDC00 && u[k + 1] <= 0xDFFF) {
                        appendCp(w, 0x10000 + (uint32_t(unit - 0xD800) << 10) +
                                        (u[k + 1] - 0xDC00));
                        k++;
                    } else if (unit >= 0xD800 && unit <= 0xDFFF) appendCp(w, 0xFFFD);
                    else appendCp(w, unit);
                }
                parts.push_back(w);
            };
            if (units.size() == 1 && seen.insert(units[0]).second) pushUnits(units.data(), 1);
            for (size_t i = 0; i + 1 < units.size(); i++) {
                uint32_t key = uint32_t(units[i]) << 16 | units[i + 1];
                if (seen.insert(key).second) pushUnits(units.data() + i, 2);
            }
            for (size_t k = 0; k < parts.size(); k++) { if (k) s += '\n'; s += parts[k]; }
            break;
        }
        default: return -1;
    }
    return emit(s, out, outCap, outLen);
}

int ac_lock_parse(int32_t mode, const uint8_t* in, size_t inLen,
                  int32_t* kind, int32_t* minutes) {
    if (!validUtf8(in, inLen)) return -1;
    *kind = 0; *minutes = 10;
    Decoded d = decodeAll(in, inLen);
    if (mode == AC_MODE_IOS) {
        bool inFence = false;
        for (auto& ln : swiftLines(d.cps)) {
            auto r = trimRange(d.cps, ln.first, ln.second, AC_MODE_IOS, false);
            std::string line = slice(in, d, r.first, r.second);
            if (line.rfind("```", 0) == 0 || line.rfind("~~~", 0) == 0) {
                inFence = !inFence;
                continue;
            }
            if (!inFence && line == kIosToken) { *kind = 1; return 0; }
        }
        return 0;
    }
    auto lines = kotlinLines(d.cps);
    int lockAt = -1, unlockAt = -1, lockMinutes = -1;
    for (size_t li = 0; li < lines.size(); li++) {
        auto r = trimRange(d.cps, lines[li].first, lines[li].second, AC_MODE_ANDROID);
        if (r.first >= r.second) continue;
        MarkerHit lock = matchLockMarker(d.cps, r.first, r.second, true);
        if (lock.ok && lock.end == r.second) { lockAt = int(li); lockMinutes = lock.minutes; }
        MarkerHit unlock = matchLockMarker(d.cps, r.first, r.second, false);
        if (unlock.ok && unlock.end == r.second) unlockAt = int(li);
    }
    if (lockAt >= 0 && (unlockAt < 0 || lockAt > unlockAt)) {
        *kind = 1;
        int m = lockMinutes < 0 ? 10 : lockMinutes;
        *minutes = m < 5 ? 5 : (m > 60 ? 60 : m);
    } else if (unlockAt >= 0) *kind = 2;
    return 0;
}

int ac_summary_finish_android(
    const uint8_t* text, size_t textLen, int32_t reviewEnabled,
    const uint8_t* title, size_t titleLen,
    const uint8_t* rolesPacked, const int32_t* roleLens,
    const uint8_t* contentsPacked, const int32_t* contentLens,
    const uint8_t* isUser, int32_t count,
    uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(text, textLen) || !validUtf8(title, titleLen)) return -1;
    static const char* kMarker = "<!-- amore-dialogue-review -->";
    std::string cleaned = summaryClean(text, textLen, AC_MODE_ANDROID);
    size_t at = cleaned.find(kMarker);
    if (at != std::string::npos) cleaned = cleaned.substr(0, at);
    std::string result = trimmed(reinterpret_cast<const uint8_t*>(cleaned.data()),
                                 cleaned.size(), AC_MODE_ANDROID);
    if (reviewEnabled) {
        std::string titleStr(reinterpret_cast<const char*>(title), titleLen);
        Decoded td = decodeAll(title, titleLen);
        bool blank = true;
        for (uint32_t cp : td.cps) if (!wsAndroid(cp)) blank = false;
        result += "\n\n";
        result += kMarker;
        result += "\n【";
        result += blank ? "对话回顾" : titleStr;
        result += "】\n";
        size_t roleAt = 0, contentAt = 0;
        for (int32_t i = 0; i < count; i++) {
            if (roleLens[i] < 0 || contentLens[i] < 0) return -1;
            const uint8_t* role = rolesPacked + roleAt;
            const uint8_t* content = contentsPacked + contentAt;
            roleAt += size_t(roleLens[i]);
            contentAt += size_t(contentLens[i]);
            if (!validUtf8(role, size_t(roleLens[i])) ||
                !validUtf8(content, size_t(contentLens[i]))) return -1;
            std::string s = stripTagPair(content, size_t(contentLens[i]), "memory", false);
            Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(s.data()), s.size());
            size_t head = isUser[i] ? 240 : 280;
            size_t tail = isUser[i] ? 96 : 120;
            std::string excerpt;
            if (utf16Len(d.cps, 0, d.cps.size()) > head + tail) {
                // take(head) / takeLast(tail) 按 UTF-16 unit，切断代理对用 U+FFFD。
                size_t units = 0, headEnd = 0;
                while (headEnd < d.cps.size()) {
                    size_t w = d.cps[headEnd] > 0xFFFF ? 2 : 1;
                    if (units + w > head) break;
                    units += w; headEnd++;
                }
                excerpt = slice(reinterpret_cast<const uint8_t*>(s.data()), d, 0, headEnd);
                if (units < head) appendCp(excerpt, 0xFFFD);
                excerpt += "…[省略]…";
                units = 0;
                size_t tailStart = d.cps.size();
                while (tailStart > 0) {
                    size_t w = d.cps[tailStart - 1] > 0xFFFF ? 2 : 1;
                    if (units + w > tail) break;
                    units += w; tailStart--;
                }
                if (units < tail) appendCp(excerpt, 0xFFFD);
                excerpt += slice(reinterpret_cast<const uint8_t*>(s.data()), d,
                                 tailStart, d.cps.size());
            } else excerpt = s;
            result.append(reinterpret_cast<const char*>(role), size_t(roleLens[i]));
            result += ": ";
            result += excerpt;
            result += '\n';
        }
    }
    return emit(result, out, outCap, outLen);
}

size_t ac_json_escape(int32_t mode, const uint8_t* in, size_t inLen, uint8_t* out) {
    static const char* hex = "0123456789abcdef";
    size_t written = 0;
    auto put = [&](uint8_t b) { if (out) out[written] = b; written++; };
    for (size_t i = 0; i < inLen; i++) {
        uint8_t b = in[i];
        switch (b) {
            case 34: case 92: put(92); put(b); break;
            case 8:
                if (mode == AC_MODE_IOS) { put(92); put('b'); }
                else { put(92); put('u'); put('0'); put('0'); put('0'); put('8'); }
                break;
            case 9: put(92); put('t'); break;
            case 10: put(92); put('n'); break;
            case 12:
                if (mode == AC_MODE_IOS) { put(92); put('f'); }
                else { put(92); put('u'); put('0'); put('0'); put('0'); put('c'); }
                break;
            case 13: put(92); put('r'); break;
            default:
                if (b < 32) {
                    put(92); put('u'); put('0'); put('0');
                    put(uint8_t(hex[b >> 4])); put(uint8_t(hex[b & 15]));
                } else put(b);
        }
    }
    return written;
}

uint32_t ac_crc32(const uint8_t* data, size_t len, uint32_t state) {
    struct Tables {
        uint32_t t[8][256];
        Tables() {
            for (uint32_t i = 0; i < 256; i++) {
                uint32_t c = i;
                for (int k = 0; k < 8; k++) c = (c >> 1) ^ (c & 1 ? 0xEDB88320u : 0);
                t[0][i] = c;
            }
            for (int k = 1; k < 8; k++)
                for (uint32_t i = 0; i < 256; i++)
                    t[k][i] = (t[k - 1][i] >> 8) ^ t[0][t[k - 1][i] & 0xFF];
        }
    };
    static const Tables tables;  // C++11 magic static，线程安全
    const auto& table = tables.t;
    uint32_t crc = state;
    size_t i = 0;
    while (len - i >= 8) {
        uint32_t lo = crc ^ (uint32_t(data[i]) | uint32_t(data[i + 1]) << 8 |
                              uint32_t(data[i + 2]) << 16 | uint32_t(data[i + 3]) << 24);
        uint32_t hi = uint32_t(data[i + 4]) | uint32_t(data[i + 5]) << 8 |
                      uint32_t(data[i + 6]) << 16 | uint32_t(data[i + 7]) << 24;
        crc = table[7][lo & 0xFF] ^ table[6][(lo >> 8) & 0xFF] ^
              table[5][(lo >> 16) & 0xFF] ^ table[4][lo >> 24] ^
              table[3][hi & 0xFF] ^ table[2][(hi >> 8) & 0xFF] ^
              table[1][(hi >> 16) & 0xFF] ^ table[0][hi >> 24];
        i += 8;
    }
    for (; i < len; i++) crc = table[0][(crc ^ data[i]) & 0xFF] ^ (crc >> 8);
    return crc;
}

int ac_utf8_validate(const uint8_t* in, size_t inLen,
                     int32_t* remaining, int32_t* lo, int32_t* hi) {
    int32_t rem = *remaining, loV = *lo, hiV = *hi;
    for (size_t i = 0; i < inLen; i++) {
        uint8_t b = in[i];
        if (rem > 0) {
            if (b < loV || b > hiV) return 0;
            rem--; loV = 0x80; hiV = 0xBF;
        } else if (b <= 0x7F) {
        } else if (b >= 0xC2 && b <= 0xDF) rem = 1;
        else if (b >= 0xE0 && b <= 0xEF) {
            rem = 2; loV = b == 0xE0 ? 0xA0 : 0x80; hiV = b == 0xED ? 0x9F : 0xBF;
        } else if (b >= 0xF0 && b <= 0xF4) {
            rem = 3; loV = b == 0xF0 ? 0x90 : 0x80; hiV = b == 0xF4 ? 0x8F : 0xBF;
        } else return 0;
    }
    *remaining = rem; *lo = loV; *hi = hiV;
    return 1;
}

int ac_bigram_overlap_batch(const uint8_t* query, size_t queryLen,
                            const uint8_t* packed, const int32_t* lens,
                            int32_t count, int32_t* out) {
    bool ok;
    auto q = bigramSet(query, queryLen, ok);
    if (!ok) return -1;
    size_t at = 0;
    for (int32_t i = 0; i < count; i++) {
        if (lens[i] < 0) return -1;
        auto set = bigramSet(packed + at, size_t(lens[i]), ok);
        if (!ok) return -1;
        int32_t hits = 0;
        if (!q.empty()) for (uint32_t key : set) if (q.count(key)) hits++;
        out[i] = hits;
        at += size_t(lens[i]);
    }
    return 0;
}
int ac_substring_hits_batch(const uint8_t* hayPacked, const int32_t* hayLens, int32_t hayCount,
                            const uint8_t* needlePacked, const int32_t* needleLens,
                            int32_t needleCount, int32_t* out) {
    std::vector<std::pair<size_t, size_t>> needles;
    size_t at = 0;
    for (int32_t i = 0; i < needleCount; i++) {
        if (needleLens[i] < 0) return -1;
        needles.push_back({at, size_t(needleLens[i])});
        at += size_t(needleLens[i]);
    }
    at = 0;
    for (int32_t i = 0; i < hayCount; i++) {
        if (hayLens[i] < 0) return -1;
        std::string hay(reinterpret_cast<const char*>(hayPacked + at), size_t(hayLens[i]));
        int32_t hits = 0;
        for (auto& nd : needles) {
            if (nd.second == 0) { hits++; continue; }
            std::string needle(reinterpret_cast<const char*>(needlePacked + nd.first), nd.second);
            if (hay.find(needle) != std::string::npos) hits++;
        }
        out[i] = hits;
        at += size_t(hayLens[i]);
    }
    return 0;
}

}  // extern "C"

// ================= fix39：JSON 进出新 API =================
// 内部字符串一律 UTF-16 code unit（u16string），与 Kotlin String
// 的 length/substring/take/contains 语义逐项对齐；JSON 层负责
// UTF-8 <-> UTF-16，孤代理用 \uXXXX 转义往返不丢。
#include <cmath>
#include <functional>
#include <cstdio>
#include <cstdlib>
#include <map>
#include <set>

namespace {

using U16 = std::u16string;
U16 u16Of(const char* utf8) {
    Decoded d = decodeAll(reinterpret_cast<const uint8_t*>(utf8), std::strlen(utf8));
    U16 out;
    for (uint32_t cp : d.cps) {
        if (cp > 0xFFFF) {
            uint32_t v = cp - 0x10000;
            out += char16_t(0xD800 + (v >> 10));
            out += char16_t(0xDC00 + (v & 0x3FF));
        } else out += char16_t(cp);
    }
    return out;
}
std::string utf8Of(const U16& s) {
    std::string out;
    for (size_t i = 0; i < s.size(); i++) {
        uint32_t u = s[i];
        if (u >= 0xD800 && u <= 0xDBFF && i + 1 < s.size() &&
            s[i + 1] >= 0xDC00 && s[i + 1] <= 0xDFFF) {
            appendCp(out, 0x10000 + ((u - 0xD800) << 10) + (s[i + 1] - 0xDC00));
            i++;
        } else if (u >= 0xD800 && u <= 0xDFFF) appendCp(out, 0xFFFD);
        else appendCp(out, u);
    }
    return out;
}

// ---- 极简 JSON 值 ----
struct JVal {
    enum Type { Null, Bool, Num, Str, Arr, Obj } type = Null;
    bool b = false;
    double num = 0;
    bool isInt = false;
    int64_t inum = 0;
    U16 str;
    std::vector<JVal> arr;
    std::vector<std::pair<U16, JVal>> obj;
    static JVal boolean(bool v) { JVal j; j.type = Bool; j.b = v; return j; }
    static JVal integer(int64_t v) { JVal j; j.type = Num; j.isInt = true; j.inum = v; j.num = double(v); return j; }
    static JVal real(double v) { JVal j; j.type = Num; j.num = v; return j; }
    static JVal string(const U16& v) { JVal j; j.type = Str; j.str = v; return j; }
    static JVal string(const char* v) { return string(u16Of(v)); }
    static JVal array() { JVal j; j.type = Arr; return j; }
    static JVal object() { JVal j; j.type = Obj; return j; }
    const JVal* get(const char* key) const {
        if (type != Obj) return nullptr;
        U16 k = u16Of(key);
        for (auto& kv : obj) if (kv.first == k) return &kv.second;
        return nullptr;
    }
    void put(const char* key, JVal v) { obj.push_back({u16Of(key), std::move(v)}); }
};
bool jStr(const JVal& root, const char* key, U16& out, const U16& dflt = U16()) {
    const JVal* v = root.get(key);
    if (!v) { out = dflt; return true; }
    if (v->type == JVal::Null) { out = dflt; return true; }
    if (v->type != JVal::Str) return false;
    out = v->str;
    return true;
}
bool jBool(const JVal& root, const char* key, bool& out, bool dflt = false) {
    const JVal* v = root.get(key);
    if (!v || v->type == JVal::Null) { out = dflt; return true; }
    if (v->type != JVal::Bool) return false;
    out = v->b;
    return true;
}
bool jInt(const JVal& root, const char* key, int64_t& out, int64_t dflt = 0) {
    const JVal* v = root.get(key);
    if (!v || v->type == JVal::Null) { out = dflt; return true; }
    if (v->type != JVal::Num) return false;
    out = v->isInt ? v->inum : int64_t(v->num);
    return true;
}
const JVal* jArr(const JVal& root, const char* key) {
    const JVal* v = root.get(key);
    if (!v) return nullptr;
    return v->type == JVal::Arr ? v : nullptr;
}

struct JParser {
    U16 s;
    size_t i = 0;
    bool ok = true;
    void ws() { while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r')) i++; }
    bool eat(char16_t c) { ws(); if (i < s.size() && s[i] == c) { i++; return true; } return false; }
    JVal value(int depth) {
        if (depth > 100) { ok = false; return JVal(); }
        ws();
        if (i >= s.size()) { ok = false; return JVal(); }
        char16_t c = s[i];
        if (c == '{') {
            i++;
            JVal out = JVal::object();
            if (eat('}')) return out;
            while (true) {
                ws();
                if (i >= s.size() || s[i] != '"') { ok = false; return JVal(); }
                U16 key = stringRaw();
                if (!ok || !eat(':')) { ok = false; return JVal(); }
                JVal v = value(depth + 1);
                if (!ok) return JVal();
                out.obj.push_back({key, std::move(v)});
                if (eat(',')) continue;
                if (eat('}')) return out;
                ok = false; return JVal();
            }
        }
        if (c == '[') {
            i++;
            JVal out = JVal::array();
            if (eat(']')) return out;
            while (true) {
                JVal v = value(depth + 1);
                if (!ok) return JVal();
                out.arr.push_back(std::move(v));
                if (eat(',')) continue;
                if (eat(']')) return out;
                ok = false; return JVal();
            }
        }
        if (c == '"') { U16 v = stringRaw(); if (!ok) return JVal(); return JVal::string(v); }
        if (s.compare(i, 4, u"true") == 0) { i += 4; return JVal::boolean(true); }
        if (s.compare(i, 5, u"false") == 0) { i += 5; return JVal::boolean(false); }
        if (s.compare(i, 4, u"null") == 0) { i += 4; return JVal(); }
        // 数字
        size_t start = i;
        if (i < s.size() && s[i] == '-') i++;
        bool anyDigit = false, isInt = true;
        while (i < s.size() && s[i] >= '0' && s[i] <= '9') { i++; anyDigit = true; }
        if (i < s.size() && s[i] == '.') {
            isInt = false; i++;
            bool frac = false;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') { i++; frac = true; }
            if (!frac) { ok = false; return JVal(); }
        }
        if (i < s.size() && (s[i] == 'e' || s[i] == 'E')) {
            isInt = false; i++;
            if (i < s.size() && (s[i] == '+' || s[i] == '-')) i++;
            bool exp = false;
            while (i < s.size() && s[i] >= '0' && s[i] <= '9') { i++; exp = true; }
            if (!exp) { ok = false; return JVal(); }
        }
        if (!anyDigit) { ok = false; return JVal(); }
        std::string ascii;
        for (size_t k = start; k < i; k++) ascii += char(s[k]);
        JVal out;
        out.type = JVal::Num;
        out.num = std::strtod(ascii.c_str(), nullptr);
        out.isInt = isInt;
        if (isInt) out.inum = std::strtoll(ascii.c_str(), nullptr, 10);
        return out;
    }
    U16 stringRaw() {
        // s[i] == '"'
        i++;
        U16 out;
        while (i < s.size()) {
            char16_t c = s[i++];
            if (c == '"') return out;
            if (c == '\\') {
                if (i >= s.size()) { ok = false; return out; }
                char16_t e = s[i++];
                switch (e) {
                    case '"': out += u'"'; break;
                    case '\\': out += u'\\'; break;
                    case '/': out += u'/'; break;
                    case 'b': out += char16_t(8); break;
                    case 'f': out += char16_t(12); break;
                    case 'n': out += u'\n'; break;
                    case 'r': out += u'\r'; break;
                    case 't': out += u'\t'; break;
                    case 'u': {
                        if (i + 4 > s.size()) { ok = false; return out; }
                        uint32_t v = 0;
                        for (int k = 0; k < 4; k++) {
                            char16_t h = s[i++];
                            v <<= 4;
                            if (h >= '0' && h <= '9') v |= uint32_t(h - '0');
                            else if (h >= 'a' && h <= 'f') v |= uint32_t(h - 'a' + 10);
                            else if (h >= 'A' && h <= 'F') v |= uint32_t(h - 'A' + 10);
                            else { ok = false; return out; }
                        }
                        out += char16_t(v);
                        break;
                    }
                    default: ok = false; return out;
                }
            } else if (c < 0x20) { ok = false; return out; }
            else out += c;
        }
        ok = false;
        return out;
    }
};
bool parseJson(const uint8_t* p, size_t n, JVal& out) {
    if (!validUtf8(p, n)) return false;
    Decoded d = decodeAll(p, n);
    JParser parser;
    for (uint32_t cp : d.cps) {
        if (cp > 0xFFFF) {
            uint32_t v = cp - 0x10000;
            parser.s += char16_t(0xD800 + (v >> 10));
            parser.s += char16_t(0xDC00 + (v & 0x3FF));
        } else parser.s += char16_t(cp);
    }
    out = parser.value(0);
    parser.ws();
    return parser.ok && parser.i == parser.s.size() && out.type == JVal::Obj;
}
void writeJsonString(const U16& s, std::string& out) {
    static const char* hex = "0123456789abcdef";
    out += '"';
    for (size_t i = 0; i < s.size(); i++) {
        uint32_t u = s[i];
        switch (u) {
            case '"': out += "\\\""; continue;
            case '\\': out += "\\\\"; continue;
            case 8: out += "\\b"; continue;
            case 12: out += "\\f"; continue;
            case '\n': out += "\\n"; continue;
            case '\r': out += "\\r"; continue;
            case '\t': out += "\\t"; continue;
            default: break;
        }
        if (u < 0x20 || (u >= 0xD800 && u <= 0xDFFF &&
                         !(u <= 0xDBFF && i + 1 < s.size() &&
                           s[i + 1] >= 0xDC00 && s[i + 1] <= 0xDFFF))) {
            out += "\\u";
            out += hex[(u >> 12) & 15]; out += hex[(u >> 8) & 15];
            out += hex[(u >> 4) & 15]; out += hex[u & 15];
        } else if (u >= 0xD800 && u <= 0xDBFF) {
            appendCp(out, 0x10000 + ((u - 0xD800) << 10) + (s[i + 1] - 0xDC00));
            i++;
        } else appendCp(out, u);
    }
    out += '"';
}
void writeJson(const JVal& v, std::string& out) {
    switch (v.type) {
        case JVal::Null: out += "null"; break;
        case JVal::Bool: out += v.b ? "true" : "false"; break;
        case JVal::Num: {
            if (v.isInt) { out += std::to_string(v.inum); break; }
            if (!std::isfinite(v.num)) { out += "0"; break; }
            char buf[64];
            std::snprintf(buf, sizeof(buf), "%.17g", v.num);
            out += buf;
            break;
        }
        case JVal::Str: writeJsonString(v.str, out); break;
        case JVal::Arr: {
            out += '[';
            for (size_t i = 0; i < v.arr.size(); i++) {
                if (i) out += ',';
                writeJson(v.arr[i], out);
            }
            out += ']';
            break;
        }
        case JVal::Obj: {
            out += '{';
            for (size_t i = 0; i < v.obj.size(); i++) {
                if (i) out += ',';
                writeJsonString(v.obj[i].first, out);
                out += ':';
                writeJson(v.obj[i].second, out);
            }
            out += '}';
            break;
        }
    }
}
int emitJson(const JVal& v, uint8_t* out, size_t outCap, size_t* outLen) {
    std::string s;
    writeJson(v, s);
    return emit(s, out, outCap, outLen);
}

// ---- U16 文本工具（Kotlin 语义） ----
bool isWsUnit(uint16_t u) { return wsAndroid(u); }
U16 trimKotlin(const U16& s) {
    size_t a = 0, b = s.size();
    while (a < b && isWsUnit(s[a])) a++;
    while (b > a && isWsUnit(s[b - 1])) b--;
    return s.substr(a, b - a);
}
bool isBlankKotlin(const U16& s) {
    for (uint16_t u : s) if (!isWsUnit(u)) return false;
    return true;
}
uint32_t upperUnit(uint32_t cp) {
    if (cp >= 'a' && cp <= 'z') return cp - 32;
    if (cp >= 0xE0 && cp <= 0xFE && cp != 0xF7) return cp - 32;
    if (cp == 0xFF) return 0x178;
    if (cp >= 0x3B1 && cp <= 0x3C1) return cp - 32;
    if (cp >= 0x3C3 && cp <= 0x3CB) return cp - 32;
    if (cp == 0x3C2) return 0x3A3;
    if (cp >= 0x430 && cp <= 0x44F) return cp - 32;
    if (cp >= 0xFF41 && cp <= 0xFF5A) return cp - 32;
    if (cp == 0x131) return 'I';
    return cp;
}
// Java regionMatches(ignoreCase)：逐 char 比 upper 再比 lower。
bool unitEqIgnoreCase(uint16_t a, uint16_t b) {
    if (a == b) return true;
    if (upperUnit(a) == upperUnit(b)) return true;
    return lowerCp(a) == lowerCp(b);
}
bool containsIgnoreCase(const U16& hay, const U16& needle) {
    if (needle.empty()) return true;
    if (needle.size() > hay.size()) return false;
    for (size_t i = 0; i + needle.size() <= hay.size(); i++) {
        bool match = true;
        for (size_t k = 0; k < needle.size(); k++)
            if (!unitEqIgnoreCase(hay[i + k], needle[k])) { match = false; break; }
        if (match) return true;
    }
    return false;
}
bool containsStr(const U16& hay, const U16& needle) {
    return needle.empty() || hay.find(needle) != U16::npos;
}
U16 lowerFull(const U16& s) {
    U16 out;
    for (size_t i = 0; i < s.size(); i++) {
        uint32_t cp = s[i];
        if (cp == 0x130) { out += u'i'; out += char16_t(0x307); continue; }
        if (cp == 0x3A3) {  // Σ 词尾 ς
            bool tail = true;
            for (size_t j = i + 1; j < s.size(); j++) {
                if (isLetterCp(s[j])) { tail = false; break; }
                if (!isWsUnit(s[j]) && !isPunct(s[j])) break;
            }
            out += char16_t(tail ? 0x3C2 : 0x3C3);
            continue;
        }
        out += char16_t(lowerCp(cp));
    }
    return out;
}
U16 takeUnits(const U16& s, size_t n) { return s.substr(0, std::min(n, s.size())); }

}  // namespace

namespace {

// ---- Markdown 代码围栏切分：```([^\n`]*)\n([\s\S]*?)``` ----
struct Fence { size_t start, end; U16 language, code; };
std::vector<Fence> findFences(const U16& s) {
    std::vector<Fence> out;
    size_t i = 0;
    while (i + 2 < s.size()) {
        size_t at = s.find(u"```", i);
        if (at == U16::npos) break;
        size_t langStart = at + 3, j = langStart;
        while (j < s.size() && s[j] != '\n' && s[j] != '`') j++;
        if (j >= s.size() || s[j] != '\n') { i = at + 1; continue; }
        size_t codeStart = j + 1;
        size_t close = s.find(u"```", codeStart);
        if (close == U16::npos) { i = at + 1; continue; }
        out.push_back({at, close + 3, s.substr(langStart, j - langStart),
                       s.substr(codeStart, close - codeStart)});
        i = close + 3;
    }
    return out;
}

// ---- LaTeX 糖 prepare（LatexTextSugar.parse 复刻） ----
struct LatexStyle { U16 text; bool hasColor = false; int32_t color = 0; float scale = 1.0f; };
bool latexParseColor(const U16& raw, int32_t& out) {
    U16 value = trimKotlin(raw);
    if (!value.empty() && value[0] == '#') value = value.substr(1);
    if (value.size() != 3 && value.size() != 6 && value.size() != 8) return false;
    for (uint16_t u : value) {
        bool hex = (u >= '0' && u <= '9') || (u >= 'a' && u <= 'f') || (u >= 'A' && u <= 'F');
        if (!hex) return false;
    }
    auto hexVal = [](const U16& v, size_t a, size_t b) {
        int64_t r = 0;
        for (size_t i = a; i < b; i++) {
            uint16_t u = v[i];
            r = r * 16 + (u <= '9' ? u - '0' : (u <= 'F' ? u - 'A' + 10 : u - 'a' + 10));
        }
        return r;
    };
    int64_t rgb;
    if (value.size() == 3) {
        U16 doubled;
        for (uint16_t u : value) { doubled += u; doubled += u; }
        rgb = hexVal(doubled, 0, 6);
    } else rgb = hexVal(value, 0, 6);
    out = int32_t(uint32_t(0xFF000000u | uint32_t(rgb)));
    return true;
}
U16 latexUnescape(const U16& value) {
    U16 out;
    size_t i = 0;
    while (i < value.size()) {
        if (value[i] == '\\' && i + 1 < value.size()) {
            uint16_t next = value[i + 1];
            if (next == '\\' || next == '{' || next == '}' || next == '%' ||
                next == '_' || next == '&' || next == '#' || next == '$') {
                out += next; i += 2; continue;
            }
        }
        out += value[i++];
    }
    return out;
}
bool latexParse(const U16& input, LatexStyle& result, int depth = 0) {
    if (depth > 64) return false;
    size_t index = 0;
    bool hasColor = false;
    int32_t color = 0;
    float scale = 1.0f;
    U16 out;
    bool sawCommand = false;
    auto skipSpace = [&] { while (index < input.size() && isWsUnit(input[index])) index++; };
    std::function<bool(U16&)> group = [&](U16& value) -> bool {
        skipSpace();
        if (index >= input.size() || input[index] != '{') return false;
        size_t from = ++index;
        int d = 1;
        while (index < input.size()) {
            if (input[index] == '{') d++;
            else if (input[index] == '}' && --d == 0) {
                value = input.substr(from, index - from);
                index++;
                return true;
            }
            index++;
        }
        return false;
    };
    while (index < input.size()) {
        uint16_t c = input[index];
        if (c == '\\') {
            index++;
            size_t commandStart = index;
            while (index < input.size() && isLetterCp(input[index])) index++;
            U16 command = input.substr(commandStart, index - commandStart);
            if (command == u"textcolor") {
                U16 value, body;
                if (!group(value) || !group(body)) return false;
                LatexStyle nested;
                if (!latexParse(body, nested, depth + 1)) return false;
                int32_t parsed = 0;
                if (!latexParseColor(trimKotlin(value), parsed)) return false;
                color = parsed; hasColor = true;
                if (nested.hasColor) { color = nested.color; hasColor = true; }
                scale = nested.scale;
                out += nested.text;
                sawCommand = true;
            } else if (command == u"scriptsize") { scale = 0.75f; sawCommand = true; }
            else if (command == u"tiny") { scale = 0.55f; sawCommand = true; }
            else if (command == u"footnotesize") { scale = 0.85f; sawCommand = true; }
            else if (command == u"small") { scale = 0.9f; sawCommand = true; }
            else if (command == u"normalsize") { scale = 1.0f; sawCommand = true; }
            else if (command == u"large") { scale = 1.2f; sawCommand = true; }
            else if (command == u"Large") { scale = 1.44f; sawCommand = true; }
            else if (command == u"text") {
                U16 body;
                if (!group(body)) return false;
                out += latexUnescape(body);
                sawCommand = true;
            } else return false;
        } else if (c == '{') {
            U16 body;
            if (!group(body)) return false;
            LatexStyle nested;
            if (!latexParse(body, nested, depth + 1)) return false;
            out += nested.text;
            if (nested.hasColor) { color = nested.color; hasColor = true; }
            scale = nested.scale;
        } else if (c == '}') return false;
        else if (c == ' ') { out += u' '; index++; }
        else { out += c; index++; }
    }
    if (!sawCommand) return false;
    U16 value = trimKotlin(out);
    if (value.empty()) return false;
    result.text = value;
    result.hasColor = hasColor;
    result.color = color;
    result.scale = scale;
    return true;
}

// ---- Markdown 历史导入切分（MarkdownHistory.session 复刻） ----
bool isJavaWs(uint16_t u) { return regexWs(u); }
// marker 正则 matchEntire：返回 speaker 下标组与 inline。
bool matchSpeaker(const U16& line, U16& speaker, U16& inlineText) {
    static const char* speakers[] = {
        "user", "human", "you", "用户", "我", "提问", "问题",
        "assistant", "ai", "chatgpt", "deepseek", "助手", "回答"};
    // 枚举可选前缀的回溯顺序：#{1,6}\s+（贪婪回溯）-> (** | __)? -> speaker
    struct Prefix { size_t at; };
    std::vector<Prefix> starts;
    // 先有 heading 的各种吃法，再无 heading（正则可选组先试有）。
    if (!line.empty() && line[0] == '#') {
        size_t hashes = 0;
        while (hashes < line.size() && line[hashes] == '#' && hashes < 7) hashes++;
        for (size_t take = std::min<size_t>(hashes, 6); take >= 1; take--) {
            size_t j = take, ws = 0;
            while (j < line.size() && isJavaWs(line[j])) { j++; ws++; }
            if (ws == 0) continue;
            for (size_t give = 0; give < ws; give++) starts.push_back({j - give});
            // \s+ 至少留 1 个：上面 give<ws 保证
        }
    }
    starts.push_back({0});
    for (auto start : starts) {
        // bold 前缀先试有（** 再 __），再无
        std::vector<size_t> boldStarts;
        if (line.compare(start.at, 2, u"**") == 0) boldStarts.push_back(start.at + 2);
        if (line.compare(start.at, 2, u"__") == 0) boldStarts.push_back(start.at + 2);
        boldStarts.push_back(start.at);
        for (size_t at : boldStarts) {
            for (const char* name : speakers) {
                U16 word = u16Of(name);
                if (at + word.size() > line.size()) continue;
                bool match = true;
                for (size_t k = 0; k < word.size(); k++)
                    if (!unitEqIgnoreCase(line[at + k], word[k])) { match = false; break; }
                if (!match) continue;
                size_t after = at + word.size();
                // 尾巴三选一（正则顺序），之后 \s*(.*)$
                std::vector<size_t> tails;
                {
                    size_t j = after;
                    if (j < line.size() && (line[j] == ':' || line[j] == 0xFF1A)) j++;
                    if (line.compare(j, 2, u"**") == 0 || line.compare(j, 2, u"__") == 0) {
                        size_t k = j + 2;
                        if (k < line.size() && (line[k] == ':' || line[k] == 0xFF1A)) k++;
                        tails.push_back(k);
                        // [:：]? 可回退：若先吃了冒号，试不吃冒号接 bold 不可能
                        // （冒号不是 * / _），故只有这一条。
                    }
                }
                if (after < line.size() && (line[after] == ':' || line[after] == 0xFF1A))
                    tails.push_back(after + 1);
                {
                    bool restWs = true;
                    for (size_t k = after; k < line.size(); k++)
                        if (!isJavaWs(line[k])) { restWs = false; break; }
                    if (restWs) tails.push_back(after);
                }
                for (size_t tail : tails) {
                    size_t j = tail;
                    while (j < line.size() && isJavaWs(line[j])) j++;
                    // (.*) 不能含行终止符；line 已去 \r\n，仍可能含
                    // U+0085/U+2028/U+2029，Java . 排除之。
                    bool bad = false;
                    for (size_t k = j; k < line.size(); k++)
                        if (line[k] == 0x85 || line[k] == 0x2028 || line[k] == 0x2029)
                            bad = true;
                    if (bad) continue;
                    speaker = line.substr(at, word.size());
                    inlineText = line.substr(j);
                    return true;
                }
            }
        }
    }
    return false;
}

}  // namespace

extern "C" {

int amore_markdown_split(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 text;
    if (!jStr(root, "text", text)) return -1;
    JVal result = JVal::object();
    JVal blocks = JVal::array();
    JVal segments = JVal::array();
    size_t cursor = 0;
    for (auto& fence : findFences(text)) {
        JVal block = JVal::object();
        block.put("language", JVal::string(fence.language));
        block.put("code", JVal::string(fence.code));
        blocks.arr.push_back(block);
        if (fence.start > cursor) {
            JVal seg = JVal::object();
            seg.put("type", JVal::string("text"));
            seg.put("text", JVal::string(text.substr(cursor, fence.start - cursor)));
            segments.arr.push_back(seg);
        }
        JVal seg = JVal::object();
        seg.put("type", JVal::string("code"));
        seg.put("language", JVal::string(fence.language));
        seg.put("code", JVal::string(fence.code));
        seg.put("text", JVal::string(text.substr(fence.start, fence.end - fence.start)));
        segments.arr.push_back(seg);
        cursor = fence.end;
    }
    if (cursor < text.size()) {
        JVal seg = JVal::object();
        seg.put("type", JVal::string("text"));
        seg.put("text", JVal::string(text.substr(cursor)));
        segments.arr.push_back(seg);
    }
    result.put("codeBlocks", std::move(blocks));
    result.put("segments", std::move(segments));
    return emitJson(result, out, outCap, outLen);
}

int amore_markdown_latex_prepare(const uint8_t* json, size_t jsonLen,
                                 uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 input;
    if (!jStr(root, "text", input)) return -1;
    JVal result = JVal::object();
    JVal segments = JVal::array();
    if (input.find(u"\\(") == U16::npos) {
        result.put("source", JVal::string(input));
        result.put("segments", std::move(segments));
        return emitJson(result, out, outCap, outLen);
    }
    U16 output;
    size_t cursor = 0, search = 0;
    int serial = 0;
    bool any = false;
    auto isLineTerm = [](uint16_t u) {
        return u == '\n' || u == '\r' || u == 0x85 || u == 0x2028 || u == 0x2029;
    };
    while (search < input.size()) {
        size_t open = input.find(u"\\(", search);
        if (open == U16::npos) break;
        // \\\((.+?)\\\)：内容至少 1 char、无行终止符，最短匹配。
        size_t contentStart = open + 2, close = U16::npos;
        for (size_t k = contentStart; k + 1 < input.size(); k++) {
            if (isLineTerm(input[k])) break;
            if (input[k] == '\\' && input[k + 1] == ')' && k > contentStart) {
                close = k;
                break;
            }
        }
        if (close == U16::npos) { search = open + 1; continue; }
        size_t matchEnd = close + 2;
        search = matchEnd;  // findAll 不重叠
        LatexStyle parsed;
        if (!latexParse(input.substr(contentStart, close - contentStart), parsed)) continue;
        if (open < cursor) continue;
        output += input.substr(cursor, open - cursor);
        // token = \uE000 + serial.toString(36) + \uE001
        U16 token;
        token += char16_t(0xE000);
        {
            int v = serial;
            std::string digits;
            if (v == 0) digits = "0";
            while (v > 0) {
                int d = v % 36;
                digits = char(d < 10 ? '0' + d : 'a' + d - 10) + digits;
                v /= 36;
            }
            for (char c : digits) token += char16_t(c);
        }
        token += char16_t(0xE001);
        JVal seg = JVal::object();
        seg.put("token", JVal::string(token));
        seg.put("text", JVal::string(parsed.text));
        seg.put("color", parsed.hasColor ? JVal::integer(parsed.color) : JVal());
        seg.put("scale", JVal::real(double(parsed.scale)));
        segments.arr.push_back(std::move(seg));
        output += token;
        cursor = matchEnd;
        serial++;
        any = true;
    }
    if (!any) {
        result.put("source", JVal::string(input));
        result.put("segments", JVal::array());
        return emitJson(result, out, outCap, outLen);
    }
    output += input.substr(cursor);
    result.put("source", JVal::string(output));
    result.put("segments", std::move(segments));
    return emitJson(result, out, outCap, outLen);
}

int amore_markdown_import_split(const uint8_t* json, size_t jsonLen,
                                uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 source, filename;
    if (!jStr(root, "text", source) || !jStr(root, "filename", filename)) return -1;
    U16 text = source;
    if (!text.empty() && text[0] == 0xFEFF) text = text.substr(1);
    auto fail = [&] {
        JVal r = JVal::object();
        r.put("error", JVal::string("import_unsupported"));
        return emitJson(r, out, outCap, outLen);
    };
    if (isBlankKotlin(text) || text.find(char16_t(0)) != U16::npos) return fail();
    std::vector<std::pair<U16, U16>> turns;
    bool hasRole = false;
    U16 role;
    U16 title;
    {
        size_t dot = filename.rfind(u'.');
        title = dot == U16::npos ? filename : filename.substr(0, dot);
        if (isBlankKotlin(title)) title = u16Of("Markdown 聊天记录");
    }
    U16 body;
    auto finish = [&] {
        size_t a = 0, b = body.size();
        while (a < b && (body[a] == '\r' || body[a] == '\n')) a++;
        while (b > a && (body[b - 1] == '\r' || body[b - 1] == '\n')) b--;
        U16 part = body.substr(a, b - a);
        if (!isBlankKotlin(part)) {
            bool singleLine = part.find(u'\r') == U16::npos &&
                              part.find(u'\n') == U16::npos;
            if (!hasRole && part.compare(0, 2, u"# ") == 0 && singleLine)
                title = trimKotlin(part.substr(2));
            else turns.push_back({hasRole ? role : u16Of("user"), part});
        }
        body.clear();
    };
    uint16_t fence = ' ';
    size_t fenceLength = 0;
    size_t pos = 0;
    while (true) {
        // lines 正则 [^\r\n]*(?:\r\n|\n|\r|$)
        size_t lineEnd = pos;
        while (lineEnd < text.size() && text[lineEnd] != '\r' && text[lineEnd] != '\n')
            lineEnd++;
        U16 line = text.substr(pos, lineEnd - pos);
        U16 ending;
        size_t next = lineEnd;
        if (lineEnd < text.size()) {
            if (text[lineEnd] == '\r' && lineEnd + 1 < text.size() &&
                text[lineEnd + 1] == '\n') {
                ending = u"\r\n";
                next = lineEnd + 2;
            } else {
                ending = text.substr(lineEnd, 1);
                next = lineEnd + 1;
            }
        }
        U16 whole = line + ending;
        size_t lead = 0;
        while (lead < line.size() && line[lead] == ' ') lead++;
        U16 trimmed = line.substr(lead);
        bool consumed = false;
        if (lead < 4 && !trimmed.empty() && (trimmed[0] == '`' || trimmed[0] == '~')) {
            uint16_t first = trimmed[0];
            size_t run = 0;
            while (run < trimmed.size() && trimmed[run] == first) run++;
            if (fenceLength == 0 && run >= 3) { fence = first; fenceLength = run; }
            else if (first == fence && run >= fenceLength &&
                     isBlankKotlin(trimmed.substr(run))) fenceLength = 0;
        } else if (fenceLength == 0 && lead < 4 &&
                   (!trimmed.empty() && (trimmed[0] == '#' ||
                    trimmed.compare(0, 2, u"**") == 0 ||
                    trimmed.compare(0, 2, u"__") == 0 ||
                    trimmed.find(u':') != U16::npos ||
                    trimmed.find(char16_t(0xFF1A)) != U16::npos))) {
            U16 speaker, inlineText;
            if (matchSpeaker(trimmed, speaker, inlineText)) {
                finish();
                U16 lower = lowerFull(speaker);
                bool user = lower == u"user" || lower == u"human" || lower == u"you" ||
                            lower == u16Of("用户") || lower == u16Of("我") ||
                            lower == u16Of("提问") || lower == u16Of("问题");
                role = user ? u16Of("user") : u16Of("assistant");
                hasRole = true;
                if (!inlineText.empty()) { body += inlineText; body += ending; }
                consumed = true;
            }
        }
        if (!consumed) body += whole;
        if (next >= text.size()) {
            // findAll 在结尾还会给一个空匹配，无副作用，略过。
            break;
        }
        pos = next;
    }
    if (!hasRole) turns.push_back({u16Of("user"), text});
    else finish();
    if (turns.empty()) return fail();
    JVal result = JVal::object();
    result.put("title", JVal::string(takeUnits(title, 100)));
    JVal arr = JVal::array();
    for (auto& turn : turns) {
        JVal t = JVal::object();
        t.put("role", JVal::string(turn.first));
        t.put("content", JVal::string(turn.second));
        arr.arr.push_back(std::move(t));
    }
    result.put("turns", std::move(arr));
    return emitJson(result, out, outCap, outLen);
}

int amore_history_search(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 query;
    int64_t now = 0;
    if (!jStr(root, "query", query) || !jInt(root, "now", now)) return -1;
    const JVal* sessions = jArr(root, "sessions");
    if (!sessions) return -1;
    struct Hit { int64_t session, message, createdAt; };
    std::vector<Hit> hits;
    for (size_t si = 0; si < sessions->arr.size(); si++) {
        const JVal& session = sessions->arr[si];
        if (session.type != JVal::Obj) return -1;
        U16 title;
        if (!jStr(session, "title", title)) return -1;
        const JVal* messages = jArr(session, "messages");
        if (!messages) return -1;
        int64_t match = -1, matchAt = 0, lastAt = 0;
        for (size_t mi = 0; mi < messages->arr.size(); mi++) {
            const JVal& message = messages->arr[mi];
            if (message.type != JVal::Obj) return -1;
            U16 content, reasoning;
            int64_t createdAt = 0;
            if (!jStr(message, "content", content) ||
                !jStr(message, "reasoning", reasoning) ||
                !jInt(message, "createdAt", createdAt)) return -1;
            lastAt = createdAt;
            if (containsIgnoreCase(content, query) ||
                containsIgnoreCase(reasoning, query)) {
                match = int64_t(mi);
                matchAt = createdAt;
            }
        }
        if (containsIgnoreCase(title, query) && match < 0) {
            // 标题命中无消息命中：取最后一条消息，没有则合成消息
            // （message=-1，createdAt 用入参 now，与宿主合成
            // ChatMessage 的默认当前时间对齐参与排序）。
            int64_t message = messages->arr.empty() ? -1
                              : int64_t(messages->arr.size() - 1);
            hits.push_back({int64_t(si), message,
                            messages->arr.empty() ? now : lastAt});
        } else if (match >= 0) {
            hits.push_back({int64_t(si), match, matchAt});
        }
    }
    std::stable_sort(hits.begin(), hits.end(),
                     [](const Hit& a, const Hit& b) { return a.createdAt > b.createdAt; });
    JVal result = JVal::object();
    JVal arr = JVal::array();
    for (auto& hit : hits) {
        JVal h = JVal::object();
        h.put("session", JVal::integer(hit.session));
        h.put("message", JVal::integer(hit.message));
        h.put("createdAt", JVal::integer(hit.createdAt));
        arr.arr.push_back(std::move(h));
    }
    result.put("results", std::move(arr));
    return emitJson(result, out, outCap, outLen);
}

// ---- ContextLibrary.recall + tokens 复刻 ----
// static：extern "C" 区块内的内部辅助函数，C 链接无法返回 C++ 类型
// （Xcode clang 默认 -Werror=return-type-c-linkage）。
static std::vector<U16> recallTokens(const U16& text) {
    U16 lowered = lowerFull(text);
    U16 cleaned;
    bool inSep = false;
    for (uint16_t u : lowered) {
        if (isPunct(u) || regexWs(u)) {
            if (!inSep) { cleaned += u' '; inSep = true; }
        } else { cleaned += u; inSep = false; }
    }
    cleaned = trimKotlin(cleaned);
    std::vector<U16> out;
    if (cleaned.empty()) return out;
    std::set<U16> seen;
    size_t pos = 0;
    int taken = 0;
    while (pos <= cleaned.size() && taken < 30) {
        size_t sp = cleaned.find(u' ', pos);
        U16 part = cleaned.substr(pos, sp == U16::npos ? U16::npos : sp - pos);
        if (part.size() >= 2) {
            taken++;  // take(30) 在 filter 后、distinct 前
            U16 token = takeUnits(part, 24);
            if (seen.insert(token).second) out.push_back(token);
        }
        if (sp == U16::npos) break;
        pos = sp + 1;
    }
    if (out.empty() && cleaned.size() == 1) out.push_back(cleaned);
    if (out.empty()) {
        for (size_t i = 0; i + 1 < cleaned.size(); i++) {
            U16 token = cleaned.substr(i, 2);
            if (seen.insert(token).second) out.push_back(token);
        }
    }
    if (out.size() > 30) out.resize(30);
    return out;
}

int amore_history_recall(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 query, currentId;
    int64_t count = 0;
    if (!jStr(root, "query", query) || !jStr(root, "currentId", currentId) ||
        !jInt(root, "count", count)) return -1;
    const JVal* sessions = jArr(root, "sessions");
    if (!sessions) return -1;
    JVal result = JVal::object();
    JVal arr = JVal::array();
    std::vector<U16> words = recallTokens(query);
    if (!words.empty() && count > 0) {
        struct Hit { int64_t score; U16 text; };
        std::vector<Hit> hits;
        int64_t scanned = 0;
        bool stopAll = false;
        for (size_t si = 0; si < sessions->arr.size() && !stopAll; si++) {
            const JVal& session = sessions->arr[si];
            if (session.type != JVal::Obj) return -1;
            U16 id;
            bool snapshot = false;
            if (!jStr(session, "id", id) || !jBool(session, "isEditSnapshot", snapshot))
                return -1;
            if (snapshot) continue;
            const JVal* messages = jArr(session, "messages");
            if (!messages) return -1;
            for (size_t mi = messages->arr.size(); mi-- > 0;) {
                const JVal& message = messages->arr[mi];
                if (message.type != JVal::Obj) return -1;
                U16 role, content;
                if (!jStr(message, "role", role) || !jStr(message, "content", content))
                    return -1;
                if (role != u"user" && role != u"assistant") continue;
                if (isBlankKotlin(content)) continue;
                U16 text = trimKotlin(content);
                if (text.size() > 12000) continue;
                scanned += int64_t(text.size());
                if (scanned > 3000000) break;
                int64_t score = 0;
                for (auto& word : words)
                    if (containsIgnoreCase(text, word)) score++;
                if (score == 0) continue;
                if (id == currentId) score -= 1;
                if (score <= 0) continue;
                U16 label = role == u"user" ? u16Of("用户：") : u16Of("助手：");
                hits.push_back({score, label + takeUnits(text, 1200)});
            }
            if (scanned > 3000000) stopAll = true;
        }
        std::stable_sort(hits.begin(), hits.end(), [](const Hit& a, const Hit& b) {
            if (a.score != b.score) return a.score > b.score;
            return a.text < b.text;
        });
        for (size_t i = 0; i < hits.size() && int64_t(i) < count; i++)
            arr.arr.push_back(JVal::string(hits[i].text));
    }
    result.put("hits", std::move(arr));
    return emitJson(result, out, outCap, outLen);
}

}  // extern "C"

namespace {

// ---- 记忆类别规则（MemoryNet / PersonaEngine 正则复刻） ----
// 模式 = 字面段 + 段间 .{0,maxGap}（. 不含行终止符）。
struct CatPattern { std::vector<U16> segments; std::vector<int> gaps; };
CatPattern pat(const char* literal) { return {{u16Of(literal)}, {}}; }
CatPattern patGap(const char* a, int gap, const char* b) {
    return {{u16Of(a), u16Of(b)}, {gap}};
}
struct Category { const char* name; std::vector<CatPattern> patterns; double importance; };
const std::vector<Category>& netCategories() {
    static const std::vector<Category> cats = {
        {"承诺", {pat("答应"), pat("保证"), pat("承诺"), pat("说好了"), pat("一定会"),
                  pat("下次给你"), pat("明天给你"), pat("回头给你"), pat("记得提醒"),
                  pat("我会记得"), pat("约好"), pat("说定")}, 3.0},
        {"欠债", {pat("欠你"), pat("欠我"), pat("欠了"), pat("还你"), pat("还我"),
                  pat("借了"), pat("借我"), patGap("欠", 4, "钱"), pat("人情"),
                  pat("赔你"), pat("补给你")}, 3.0},
        {"恩怨", {pat("谢谢你"), pat("帮了我"), pat("救了"), pat("坑我"), pat("坑了"),
                  patGap("放", 3, "鸽子"), pat("对不起"), pat("原谅"), pat("记仇"),
                  pat("恩情"), pat("吵架"), pat("生气"), pat("道歉")}, 2.6},
        {"称呼", {pat("叫我"), pat("以后叫"), pat("别叫我"), pat("称呼"), pat("喊我"),
                  pat("小名"), pat("外号")}, 2.2},
        {"选择", {pat("我选"), pat("就选"), pat("决定了"), pat("就这么定"), pat("我决定"),
                  pat("选了"), pat("不要了"), pat("换成")}, 2.0},
        {"喜好", {pat("喜欢"), pat("爱吃"), pat("爱喝"), pat("最爱"), pat("讨厌"),
                  pat("不喜欢"), pat("受不了"), pat("忌口"), pat("过敏"), pat("害怕"),
                  pat("怕黑"), pat("怕疼")}, 2.0},
        {"身份", {pat("我是"), pat("我叫"), pat("生日"), pat("住在"), pat("老家"),
                  pat("工作"), pat("学校"), pat("职业"), pat("家人"), pat("妈妈"),
                  pat("爸爸"), pat("哥哥"), pat("姐姐"), pat("弟弟"), pat("妹妹")}, 1.8},
        {"事件", {pat("昨天"), pat("上次"), pat("那天"), pat("刚才"), pat("刚刚"),
                  pat("去了"), pat("回来"), pat("发生"), pat("出事"), pat("住院"),
                  pat("考试"), pat("面试"), pat("搬家"), pat("分手"), pat("在一起")}, 1.4},
    };
    return cats;
}
const std::vector<Category>& personaCategories() {
    static const std::vector<Category> cats = {
        {"承诺", {pat("答应"), pat("保证"), pat("承诺"), pat("说好了"), pat("一定会"),
                  pat("下次给你"), pat("明天给你"), pat("回头给你"), pat("记得提醒"),
                  pat("我会记得")}, 3.0},
        {"欠债", {pat("欠你"), pat("欠我"), pat("欠了"), pat("还你"), pat("还我"),
                  pat("借了"), pat("借我"), patGap("欠", 4, "钱"), pat("人情")}, 3.0},
        {"恩怨", {pat("谢谢你"), pat("帮了我"), pat("救了"), pat("坑我"), pat("坑了"),
                  patGap("放", 3, "鸽子"), pat("对不起"), pat("原谅"), pat("记仇"),
                  pat("恩情")}, 2.6},
        {"称呼", {pat("叫我"), pat("以后叫"), pat("别叫我"), pat("称呼"), pat("喊我")}, 2.2},
        {"选择", {pat("我选"), pat("就选"), pat("决定了"), pat("就这么定"), pat("我决定"),
                  pat("选了")}, 2.0},
    };
    return cats;
}
bool patternMatches(const U16& text, const CatPattern& pattern) {
    // 段间 .{0,gap}：. 不匹配行终止符。
    auto isLineTerm = [](uint16_t u) {
        return u == '\n' || u == '\r' || u == 0x85 || u == 0x2028 || u == 0x2029;
    };
    std::function<bool(size_t, size_t)> go = [&](size_t seg, size_t from) -> bool {
        const U16& literal = pattern.segments[seg];
        size_t at = text.find(literal, from);
        while (at != U16::npos) {
            if (seg + 1 == pattern.segments.size()) return true;
            size_t after = at + literal.size();
            for (int gap = 0; gap <= pattern.gaps[seg]; gap++) {
                size_t nextFrom = after + size_t(gap);
                if (nextFrom > text.size()) break;
                bool gapOk = true;
                for (size_t k = after; k < nextFrom; k++)
                    if (isLineTerm(text[k])) gapOk = false;
                if (gapOk && text.compare(nextFrom, pattern.segments[seg + 1].size(),
                                          pattern.segments[seg + 1]) == 0 &&
                    go(seg + 1, nextFrom)) return true;
            }
            at = text.find(literal, at + 1);
        }
        return false;
    };
    return go(0, 0);
}
const Category* matchCategory(const U16& sentence, const std::vector<Category>& cats) {
    for (auto& cat : cats)
        for (auto& pattern : cat.patterns)
            if (patternMatches(sentence, pattern)) return &cat;
    return nullptr;
}
double importanceOf(const U16& category) {
    for (auto& cat : netCategories())
        if (category == u16Of(cat.name)) return cat.importance;
    return 1.0;
}
std::vector<U16> splitSentences(const U16& clean) {
    std::vector<U16> out;
    size_t start = 0;
    for (size_t i = 0; i <= clean.size(); i++) {
        bool sep = i == clean.size() || clean[i] == 0x3002 || clean[i] == 0xFF01 ||
                   clean[i] == 0xFF1F || clean[i] == '!' || clean[i] == '?' ||
                   clean[i] == '\n';
        if (sep) {
            out.push_back(clean.substr(start, i - start));
            start = i + 1;
        }
    }
    return out;
}
U16 stripWhitespaceRuns(const U16& s) {
    // replace(Regex("\\s+"), "")
    U16 out;
    for (uint16_t u : s) if (!regexWs(u)) out += u;
    return out;
}
struct MemoryRow { U16 category, who, text; int64_t at = 0; };

std::vector<U16> keywordsOf(const U16& text) {
    // [「『"“]([^」』"”]{2,12})[」』"”] findAll + trim + 去重保序
    auto isOpen = [](uint16_t u) {
        return u == 0x300C || u == 0x300E || u == '"' || u == 0x201C;
    };
    auto isClose = [](uint16_t u) {
        return u == 0x300D || u == 0x300F || u == '"' || u == 0x201D;
    };
    std::vector<U16> out;
    std::set<U16> seen;
    size_t i = 0;
    while (i < text.size()) {
        if (!isOpen(text[i])) { i++; continue; }
        size_t j = i + 1;
        while (j < text.size() && !isClose(text[j])) j++;
        size_t run = j - (i + 1);
        if (j < text.size() && run >= 2 && run <= 12) {
            U16 word = trimKotlin(text.substr(i + 1, run));
            if (seen.insert(word).second) out.push_back(word);
            i = j + 1;
        } else i++;
    }
    return out;
}
std::vector<U16> topicsList(const U16& text) {
    std::string joined = topicsIos(reinterpret_cast<const uint8_t*>(utf8Of(text).data()),
                                   utf8Of(text).size());
    std::vector<U16> out;
    size_t pos = 0;
    while (pos < joined.size()) {
        size_t nl = joined.find('\n', pos);
        std::string part = joined.substr(pos, nl == std::string::npos
                                              ? std::string::npos : nl - pos);
        if (!part.empty()) out.push_back(u16Of(part.c_str()));
        if (nl == std::string::npos) break;
        pos = nl + 1;
    }
    return out;
}

}  // namespace

extern "C" {

int amore_memory_extract(const uint8_t* json, size_t jsonLen,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 profile, excludeSessionId;
    if (!jStr(root, "profile", profile, u16Of("net")) ||
        !jStr(root, "excludeSessionId", excludeSessionId)) return -1;
    bool persona = profile == u"persona";
    if (!persona && profile != u"net") return -1;
    const JVal* personaIdVal = root.get("personaId");
    bool hasPersonaId = personaIdVal && personaIdVal->type == JVal::Str;
    U16 personaId = hasPersonaId ? personaIdVal->str : U16();
    const JVal* sessions = jArr(root, "sessions");
    if (!sessions) return -1;
    struct SessionRow { const JVal* v; int64_t updatedAt; size_t index; };
    std::vector<SessionRow> recent;
    for (size_t i = 0; i < sessions->arr.size(); i++) {
        const JVal& session = sessions->arr[i];
        if (session.type != JVal::Obj) return -1;
        U16 id, sessionPersona;
        bool snapshot = false;
        int64_t updatedAt = 0;
        if (!jStr(session, "id", id) || !jStr(session, "personaId", sessionPersona) ||
            !jBool(session, "isEditSnapshot", snapshot) ||
            !jInt(session, "updatedAt", updatedAt)) return -1;
        if (persona) {
            if (snapshot) continue;
        } else {
            if (snapshot || id == excludeSessionId) continue;
            if (hasPersonaId && sessionPersona != personaId) continue;
        }
        recent.push_back({&session, updatedAt, i});
    }
    std::stable_sort(recent.begin(), recent.end(),
                     [](const SessionRow& a, const SessionRow& b) {
                         return a.updatedAt > b.updatedAt;
                     });
    size_t sessionCap = persona ? 40 : 60;
    if (recent.size() > sessionCap) recent.resize(sessionCap);
    const auto& cats = persona ? personaCategories() : netCategories();
    int64_t scanned = 0;
    int64_t scanCap = persona ? 4000 : 6000;
    size_t messageCap = persona ? 300 : 400;
    struct Found { U16 category, who, text; int64_t at; };
    std::vector<Found> found;
    for (auto& row : recent) {
        const JVal* messages = jArr(*row.v, "messages");
        if (!messages) return -1;
        size_t start = messages->arr.size() > messageCap
                           ? messages->arr.size() - messageCap : 0;
        for (size_t mi = start; mi < messages->arr.size(); mi++) {
            const JVal& message = messages->arr[mi];
            if (message.type != JVal::Obj) return -1;
            U16 role, status, content;
            int64_t createdAt = 0;
            if (!jStr(message, "role", role) || !jStr(message, "status", status) ||
                !jStr(message, "content", content) ||
                !jInt(message, "createdAt", createdAt)) return -1;
            if (role != u"user" && role != u"assistant") continue;
            if (!persona && status != u"done") continue;
            if (isBlankKotlin(content) || content.size() > 4000) continue;
            if (++scanned > scanCap) break;
            U16 clean = content;
            if (!persona) {
                U16 marker = u16Of("[[记忆网]]");
                U16 stripped;
                size_t pos = 0;
                while (true) {
                    size_t at = clean.find(marker, pos);
                    if (at == U16::npos) { stripped += clean.substr(pos); break; }
                    stripped += clean.substr(pos, at - pos);
                    pos = at + marker.size();
                }
                clean = stripped;
            }
            for (U16 sentence : splitSentences(clean)) {
                sentence = trimKotlin(sentence);
                if (!persona) {
                    size_t a = 0, b = sentence.size();
                    auto trimChar = [](uint16_t u) {
                        return u == 0xFF0C || u == ',' || u == 0x3001;
                    };
                    while (a < b && trimChar(sentence[a])) a++;
                    while (b > a && trimChar(sentence[b - 1])) b--;
                    sentence = sentence.substr(a, b - a);
                }
                if (sentence.size() < 4 || sentence.size() > 120) continue;
                const Category* cat = matchCategory(sentence, cats);
                if (!cat) continue;
                found.push_back({u16Of(cat->name),
                                 role == u"user" ? u16Of("主人") : u16Of("你"),
                                 sentence, createdAt});
            }
        }
        if (scanned > scanCap) break;
    }
    std::stable_sort(found.begin(), found.end(),
                     [](const Found& a, const Found& b) { return a.at < b.at; });
    std::vector<Found> deduped;
    std::set<U16> seen;
    for (auto& item : found) {
        U16 key = persona
            ? stripWhitespaceRuns(u16Of("【") + item.category + u16Of("】") +
                                  item.who + u16Of("说：") + item.text)
            : stripWhitespaceRuns(item.text);
        if (seen.insert(key).second) deduped.push_back(item);
    }
    size_t keep = persona ? 20 : 120;
    if (deduped.size() > keep)
        deduped.erase(deduped.begin(), deduped.end() - int64_t(keep));
    JVal result = JVal::object();
    if (persona) {
        JVal items = JVal::array();
        for (auto& item : deduped)
            items.arr.push_back(JVal::string(u16Of("【") + item.category +
                u16Of("】") + item.who + u16Of("说：") + item.text));
        result.put("items", std::move(items));
    } else {
        JVal memories = JVal::array();
        for (auto& item : deduped) {
            JVal m = JVal::object();
            m.put("category", JVal::string(item.category));
            m.put("who", JVal::string(item.who));
            m.put("text", JVal::string(item.text));
            m.put("at", JVal::integer(item.at));
            memories.arr.push_back(std::move(m));
        }
        result.put("memories", std::move(memories));
    }
    return emitJson(result, out, outCap, outLen);
}

int amore_memory_recall(const uint8_t* json, size_t jsonLen,
                        uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 query;
    int64_t limit = 18;
    if (!jStr(root, "query", query) || !jInt(root, "limit", limit)) return -1;
    const JVal* memories = jArr(root, "memories");
    if (!memories) return -1;
    struct Row {
        size_t index;
        U16 category, text;
        int64_t at;
        double importance;
        double base = 0, direct = 0, score = 0;
        int64_t overlap = 0, substringHits = 0, topicHits = 0, graphHits = 0;
        std::vector<U16> topics;
    };
    std::vector<Row> rows;
    int64_t now = 1;
    for (size_t i = 0; i < memories->arr.size(); i++) {
        const JVal& m = memories->arr[i];
        if (m.type != JVal::Obj) return -1;
        Row row;
        row.index = i;
        if (!jStr(m, "category", row.category) || !jStr(m, "text", row.text) ||
            !jInt(m, "at", row.at)) return -1;
        const JVal* imp = m.get("importance");
        row.importance = imp && imp->type == JVal::Num ? imp->num
                                                       : importanceOf(row.category);
        now = std::max(now, row.at);
        rows.push_back(std::move(row));
    }
    JVal result = JVal::object();
    JVal picked = JVal::array();
    if (!rows.empty() && limit > 0) {
        std::string queryUtf8 = utf8Of(query);
        bool ok = true;
        auto qBigrams = bigramSet(reinterpret_cast<const uint8_t*>(queryUtf8.data()),
                                  queryUtf8.size(), ok);
        if (!ok) return -1;
        std::vector<U16> qTopics = topicsList(query);
        std::set<U16> qTopicSet(qTopics.begin(), qTopics.end());
        for (auto& row : rows) {
            std::string textUtf8 = utf8Of(row.text);
            auto set = bigramSet(reinterpret_cast<const uint8_t*>(textUtf8.data()),
                                 textUtf8.size(), ok);
            if (!ok) return -1;
            if (!qBigrams.empty())
                for (uint32_t key : set) if (qBigrams.count(key)) row.overlap++;
            double fresh = std::exp(-double(now - row.at) / 86400000.0 / 21.0);
            row.base = double(row.overlap) * 2.0 + row.importance + fresh * 1.5;
            row.topics = topicsList(row.text);
            std::set<U16> topicSet(row.topics.begin(), row.topics.end());
            U16 lowerText = lowerFull(row.text);
            for (auto& topic : qTopics) {
                if (containsStr(lowerText, topic)) row.substringHits++;
                if (topicSet.count(topic)) row.topicHits++;
            }
            row.direct = row.base + double(row.substringHits) * 1.0 +
                         double(row.topicHits) * 0.5;
            row.score = row.direct;
        }
        // 图召回合并：direct 前 limit 条为种子，其 topics（去掉
        // query topics）构成邻居图；非种子记忆与种子共享 topic
        // 得加分后与 direct 分合并重排。
        std::vector<size_t> order(rows.size());
        for (size_t i = 0; i < rows.size(); i++) order[i] = i;
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
            return rows[a].direct > rows[b].direct;
        });
        size_t seedCount = std::min<size_t>(size_t(limit), rows.size());
        std::set<U16> seedTopics;
        std::set<size_t> seeds;
        for (size_t i = 0; i < seedCount; i++) {
            seeds.insert(order[i]);
            for (auto& topic : rows[order[i]].topics)
                if (!qTopicSet.count(topic)) seedTopics.insert(topic);
        }
        for (size_t i = 0; i < rows.size(); i++) {
            if (seeds.count(i)) continue;
            std::set<U16> topicSet(rows[i].topics.begin(), rows[i].topics.end());
            for (auto& topic : topicSet)
                if (seedTopics.count(topic)) rows[i].graphHits++;
            rows[i].score = rows[i].direct +
                            0.75 * double(std::min<int64_t>(rows[i].graphHits, 4));
        }
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
            return rows[a].score > rows[b].score;
        });
        if (order.size() > size_t(limit)) order.resize(size_t(limit));
        std::stable_sort(order.begin(), order.end(), [&](size_t a, size_t b) {
            return rows[a].at < rows[b].at;
        });
        for (size_t i : order) {
            JVal p = JVal::object();
            p.put("index", JVal::integer(int64_t(rows[i].index)));
            p.put("score", JVal::real(rows[i].score));
            p.put("baseScore", JVal::real(rows[i].base));
            p.put("overlap", JVal::integer(rows[i].overlap));
            p.put("substringHits", JVal::integer(rows[i].substringHits));
            p.put("topicHits", JVal::integer(rows[i].topicHits));
            p.put("graphHits", JVal::integer(rows[i].graphHits));
            picked.arr.push_back(std::move(p));
        }
    }
    result.put("picked", std::move(picked));
    return emitJson(result, out, outCap, outLen);
}

int amore_memory_build(const uint8_t* json, size_t jsonLen,
                       uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 personaName;
    if (!jStr(root, "personaName", personaName)) return -1;
    const JVal* memories = jArr(root, "memories");
    const JVal* worldBooks = jArr(root, "worldBooks");
    if (!memories) return -1;
    struct Mem { U16 category, who, text; int64_t at; };
    std::vector<Mem> pool;
    int64_t now = 1;
    for (auto& m : memories->arr) {
        if (m.type != JVal::Obj) return -1;
        Mem mem;
        if (!jStr(m, "category", mem.category) || !jStr(m, "who", mem.who) ||
            !jStr(m, "text", mem.text) || !jInt(m, "at", mem.at)) return -1;
        now = std::max(now, mem.at);
        pool.push_back(std::move(mem));
    }
    std::vector<U16> bookNames;
    if (worldBooks) {
        std::set<U16> seen;
        for (auto& book : worldBooks->arr) {
            if (book.type != JVal::Obj) return -1;
            U16 name;
            bool enabled = true;
            if (!jStr(book, "name", name) || !jBool(book, "enabled", enabled, true))
                return -1;
            if (!enabled || isBlankKotlin(name)) continue;
            U16 trimmed = trimKotlin(name);
            if (seen.insert(trimmed).second) bookNames.push_back(trimmed);
            if (bookNames.size() >= 12) break;
        }
    }
    struct Node { U16 id, label, kind, detail; int64_t at; double weight; };
    struct Edge { U16 from, to, label; };
    std::vector<Node> nodes;
    std::map<U16, size_t> nodeIndex;
    auto addNode = [&](Node node) -> U16 {
        auto it = nodeIndex.find(node.id);
        if (it != nodeIndex.end()) return node.id;
        nodeIndex[node.id] = nodes.size();
        U16 id = node.id;
        nodes.push_back(std::move(node));
        return id;
    };
    std::vector<Edge> edges;
    std::set<std::tuple<U16, U16, U16>> edgeSeen;
    auto addEdge = [&](const U16& from, const U16& to, const U16& label) {
        if (edgeSeen.insert({from, to, label}).second)
            edges.push_back({from, to, label});
    };
    U16 me = addNode({u16Of("who:主人"), u16Of("主人"), u"who", U16(), 0, 3.0});
    U16 you = addNode({u16Of("who:你"),
                       isBlankKotlin(personaName) ? u16Of("你") : personaName,
                       u"who", U16(), 0, 3.0});
    addEdge(me, you, u16Of("关系"));
    std::vector<Mem> kept = pool;
    std::stable_sort(kept.begin(), kept.end(), [&](const Mem& a, const Mem& b) {
        double sa = importanceOf(a.category) +
                    std::exp(-double(now - a.at) / 86400000.0 / 30.0);
        double sb = importanceOf(b.category) +
                    std::exp(-double(now - b.at) / 86400000.0 / 30.0);
        return sa > sb;
    });
    if (kept.size() > 70) kept.resize(70);  // MAX_NODES - 20
    std::stable_sort(kept.begin(), kept.end(),
                     [](const Mem& a, const Mem& b) { return a.at < b.at; });
    std::vector<std::pair<Mem, U16>> memoryIds;
    for (size_t i = 0; i < kept.size(); i++) {
        const Mem& m = kept[i];
        U16 catId = addNode({u"cat:" + m.category, m.category, u"category",
                             U16(), 0, importanceOf(m.category)});
        U16 id = addNode({u"mem:" + u16Of(std::to_string(i).c_str()),
                          takeUnits(m.text, 26), u"memory",
                          u16Of("【") + m.category + u16Of("】") + m.who +
                              u16Of("说：") + m.text,
                          m.at, importanceOf(m.category)});
        addEdge(m.who == u16Of("主人") ? me : you, id, m.category);
        addEdge(id, catId, u16Of("属于"));
        memoryIds.push_back({m, id});
        auto keywords = keywordsOf(m.text);
        for (size_t k = 0; k < keywords.size() && k < 3; k++) {
            U16 kwId = addNode({u"kw:" + keywords[k], keywords[k], u"keyword",
                                U16(), 0, 0.8});
            addEdge(id, kwId, u16Of("提到"));
        }
        size_t bookCount = 0;
        for (auto& name : bookNames) {
            if (bookCount >= 2) break;
            if (!containsStr(m.text, name)) continue;
            U16 bookId = addNode({u"book:" + name, name, u"worldbook",
                                  U16(), 0, 1.2});
            addEdge(id, bookId, u16Of("关联世界书"));
            bookCount++;
        }
    }
    for (size_t i = 0; i < memoryIds.size(); i++) {
        for (size_t j = i + 1; j < memoryIds.size(); j++) {
            auto aKeys = keywordsOf(memoryIds[i].first.text);
            auto bKeys = keywordsOf(memoryIds[j].first.text);
            std::set<U16> bSet(bKeys.begin(), bKeys.end());
            for (auto& key : aKeys) {
                if (bSet.count(key)) {
                    addEdge(memoryIds[i].second, memoryIds[j].second, key);
                    break;
                }
            }
        }
    }
    JVal result = JVal::object();
    JVal nodeArr = JVal::array();
    for (size_t i = 0; i < nodes.size() && i < 90; i++) {
        JVal n = JVal::object();
        n.put("id", JVal::string(nodes[i].id));
        n.put("label", JVal::string(nodes[i].label));
        n.put("kind", JVal::string(nodes[i].kind));
        n.put("detail", JVal::string(nodes[i].detail));
        n.put("at", JVal::integer(nodes[i].at));
        n.put("weight", JVal::real(nodes[i].weight));
        nodeArr.arr.push_back(std::move(n));
    }
    JVal edgeArr = JVal::array();
    for (auto& edge : edges) {
        if (!nodeIndex.count(edge.from) || !nodeIndex.count(edge.to)) continue;
        JVal e = JVal::object();
        e.put("from", JVal::string(edge.from));
        e.put("to", JVal::string(edge.to));
        e.put("label", JVal::string(edge.label));
        edgeArr.arr.push_back(std::move(e));
    }
    result.put("nodes", std::move(nodeArr));
    result.put("edges", std::move(edgeArr));
    return emitJson(result, out, outCap, outLen);
}

int amore_memory_worldbook(const uint8_t* json, size_t jsonLen,
                           uint8_t* out, size_t outCap, size_t* outLen) {
    JVal root;
    if (!parseJson(json, jsonLen, root)) return -1;
    U16 query;
    if (!jStr(root, "query", query)) return -1;
    const JVal* books = jArr(root, "books");
    if (!books) return -1;
    struct Book {
        U16 name, description, content, keywords;
        bool enabled = true, constant = true;
        size_t index = 0;
        int64_t score = 0;
    };
    std::vector<Book> enabled;
    for (size_t i = 0; i < books->arr.size(); i++) {
        const JVal& b = books->arr[i];
        if (b.type != JVal::Obj) return -1;
        Book book;
        book.index = i;
        if (!jStr(b, "name", book.name) || !jStr(b, "description", book.description) ||
            !jStr(b, "content", book.content) || !jStr(b, "keywords", book.keywords) ||
            !jBool(b, "enabled", book.enabled, true) ||
            !jBool(b, "constant", book.constant, true)) return -1;
        if (!book.enabled || isBlankKotlin(book.content)) continue;
        int64_t score = book.constant ? 1000 : 0;
        // keywords.split(Regex("[,，、\\s]+")) -> trim -> length>=2
        std::vector<U16> keys;
        size_t start = 0;
        auto isSep = [](uint16_t u) {
            return u == ',' || u == 0xFF0C || u == 0x3001 || regexWs(u);
        };
        for (size_t k = 0; k <= book.keywords.size(); k++) {
            if (k == book.keywords.size() || isSep(book.keywords[k])) {
                if (k > start) {
                    U16 key = trimKotlin(book.keywords.substr(start, k - start));
                    if (key.size() >= 2) keys.push_back(key);
                }
                start = k + 1;
            }
        }
        for (auto& key : keys)
            if (containsIgnoreCase(query, key)) score += 10;
        if (!isBlankKotlin(book.name) && containsStr(query, trimKotlin(book.name)))
            score += 5;
        book.score = score;
        enabled.push_back(std::move(book));
    }
    std::stable_sort(enabled.begin(), enabled.end(), [](const Book& a, const Book& b) {
        if (a.score != b.score) return a.score > b.score;
        return a.index < b.index;
    });
    std::vector<U16> parts, omitted;
    int64_t used = 0;
    const int64_t cap = 8000;
    for (auto& book : enabled) {
        U16 head = isBlankKotlin(book.name) ? u16Of("世界书")
                                            : u16Of("世界书：") + trimKotlin(book.name);
        U16 desc = isBlankKotlin(book.description)
                       ? U16() : u16Of("简介：") + trimKotlin(book.description) + u"\n";
        U16 kind = book.constant ? u16Of("常驻")
            : u16Of("关键词：") + (isBlankKotlin(book.keywords)
                                       ? u16Of("（未填）") : trimKotlin(book.keywords));
        U16 body = trimKotlin(book.content);
        int64_t remaining = cap - used;
        if (int64_t(body.size()) <= remaining) {
            parts.push_back(u16Of("【") + head + u16Of(" · ") + kind + u16Of("】\n") +
                            desc + body);
            used += int64_t(body.size());
        } else if (remaining >= 400) {
            parts.push_back(u16Of("【") + head + u16Of(" · ") + kind + u16Of("】\n") +
                            desc + takeUnits(body, size_t(remaining)) +
                            u16Of("…（本条较长，已按上限截断）"));
            used = cap;
        } else {
            omitted.push_back(isBlankKotlin(book.name) ? u16Of("未命名世界书")
                                                       : trimKotlin(book.name));
        }
    }
    if (!omitted.empty()) {
        U16 joined;
        for (size_t i = 0; i < omitted.size(); i++) {
            if (i) joined += u16Of("、");
            joined += omitted[i];
        }
        parts.push_back(u16Of("【世界书索引】还有这些已启用的世界书本轮未注入全文"
                              "（相关性排序后超上限）：") + joined +
                        u16Of("。不要编造其中细节；话题涉及它们时按已有信息自然应对。"));
    }
    U16 text;
    for (size_t i = 0; i < parts.size(); i++) {
        if (i) text += u"\n\n";
        text += parts[i];
    }
    JVal result = JVal::object();
    result.put("text", isBlankKotlin(text) ? JVal() : JVal::string(text));
    return emitJson(result, out, outCap, outLen);
}

}  // extern "C"

// ---------- fix52 iOS 增量：Markdown 切分 / 历史搜索 / 记忆网召回 ----------
// 本文件 = 共享核心逐字基底 + 本段 iOS 语义增量（纯追加，见头文件说明）。
// 语义以原 iOS Swift 实现为准（MessageRenderPipeline / MathMarkup /
// HistorySearchView.lookup / ContextLibrary.recall / MemoryGraphBuilder /
// PersonaEngine.extract / WorldBookEntry / Visible*Window /
// CodeHighlighter），逐项复刻；JSON 输出协议见 amore_core.h 文件尾。
#include <cctype>
#include <cstdio>
#include <map>
#include <set>
#include <unordered_map>

namespace {

// ----- 字形簇（Swift Character 近似，UAX #29 常用规则）-----
bool isExtendCp(uint32_t cp) {
    if (cp >= 0x300 && cp <= 0x36F) return true;
    if (cp >= 0x483 && cp <= 0x489) return true;
    if (cp >= 0x591 && cp <= 0x5BD) return true;
    if (cp == 0x5BF || (cp >= 0x5C1 && cp <= 0x5C2) ||
        (cp >= 0x5C4 && cp <= 0x5C7)) return true;
    if (cp >= 0x610 && cp <= 0x61A) return true;
    if (cp >= 0x64B && cp <= 0x65F) return true;
    if (cp == 0x670 || (cp >= 0x6D6 && cp <= 0x6DC) ||
        (cp >= 0x6DF && cp <= 0x6E4) || (cp >= 0x6E7 && cp <= 0x6E8) ||
        (cp >= 0x6EA && cp <= 0x6ED)) return true;
    if (cp >= 0x711 && cp <= 0x74A) return true;
    if (cp >= 0x7A6 && cp <= 0x7B0) return true;
    if (cp >= 0x816 && cp <= 0x82D) return true;
    if (cp >= 0x859 && cp <= 0x85B) return true;
    if (cp >= 0x8D4 && cp <= 0x902) return true;
    if (cp >= 0x93A && cp <= 0x94D) return true;
    if (cp >= 0x951 && cp <= 0x963) return true;
    if (cp >= 0x981 && cp <= 0x9CD) return true;
    if (cp >= 0xE31 && cp <= 0xE4E) return true;  // 泰文组合符（近似整段）
    if (cp >= 0xEB1 && cp <= 0xECD) return true;
    if (cp >= 0x180B && cp <= 0x180E) return true;
    if (cp >= 0x1AB0 && cp <= 0x1ABE) return true;
    if (cp >= 0x1B00 && cp <= 0x1B03) return true;
    if (cp >= 0x1CD0 && cp <= 0x1CF9) return true;
    if (cp >= 0x1DC0 && cp <= 0x1DFF) return true;
    if (cp >= 0x20D0 && cp <= 0x20F0) return true;
    if (cp >= 0x2CEF && cp <= 0x2CF1) return true;
    if (cp >= 0x2DE0 && cp <= 0x2DFF) return true;
    if (cp >= 0x302A && cp <= 0x302D) return true;
    if (cp == 0x3099 || cp == 0x309A) return true;
    if (cp >= 0xA66F && cp <= 0xA67D) return true;
    if (cp >= 0xA69E && cp <= 0xA69F) return true;
    if (cp >= 0xA6F0 && cp <= 0xA6F1) return true;
    if (cp >= 0xA8E0 && cp <= 0xA8F1) return true;
    if (cp >= 0xA926 && cp <= 0xA92D) return true;
    if (cp >= 0xFB1E && cp <= 0xFB1E) return true;
    if (cp >= 0xFE00 && cp <= 0xFE0F) return true;  // 变体选择符
    if (cp >= 0xFE20 && cp <= 0xFE2F) return true;
    if (cp >= 0x101FD && cp <= 0x102E0) return true;
    if (cp >= 0x10376 && cp <= 0x1037A) return true;
    if (cp >= 0x10A01 && cp <= 0x10A0F) return true;
    if (cp >= 0x11001 && cp <= 0x11046) return true;
    if (cp >= 0x11100 && cp <= 0x11134) return true;
    if (cp >= 0x1D167 && cp <= 0x1D169) return true;
    if (cp >= 0x1D173 && cp <= 0x1D182) return true;
    if (cp >= 0x1D185 && cp <= 0x1D18B) return true;
    if (cp >= 0x1D1AA && cp <= 0x1D1AD) return true;
    if (cp >= 0x1D242 && cp <= 0x1D244) return true;
    if (cp >= 0x1DA00 && cp <= 0x1DAAF) return true;
    if (cp >= 0x1F3FB && cp <= 0x1F3FF) return true;  // 肤色修饰符
    if (cp >= 0xE0020 && cp <= 0xE007F) return true;  // tag 字符
    if (cp >= 0xE0100 && cp <= 0xE01EF) return true;
    return false;
}
bool isRegionalCp(uint32_t cp) { return cp >= 0x1F1E6 && cp <= 0x1F1FF; }
// 返回每个字形簇在 cps 中的起始下标，末尾附 cps.size()。
std::vector<size_t> graphemeStarts(const std::vector<uint32_t>& c) {
    std::vector<size_t> starts;
    if (c.empty()) { starts.push_back(0); return starts; }
    starts.push_back(0);
    size_t riRun = isRegionalCp(c[0]) ? 1 : 0;
    for (size_t i = 1; i < c.size(); i++) {
        uint32_t prev = c[i - 1], cur = c[i];
        bool brk = true;
        if (prev == '\r' && cur == '\n') brk = false;
        else if (isExtendCp(cur) || cur == 0x200D) brk = false;
        else if (prev == 0x200D) brk = false;
        else if (isRegionalCp(prev) && isRegionalCp(cur) && riRun % 2 == 1) brk = false;
        if (brk) starts.push_back(i);
        riRun = isRegionalCp(cur) ? (isRegionalCp(prev) && !brk ? riRun + 1 : 1) : 0;
        if (isRegionalCp(cur) && brk) riRun = 1;
    }
    starts.push_back(c.size());
    return starts;
}
Decoded decodeStr(const std::string& s) {
    return decodeAll(reinterpret_cast<const uint8_t*>(s.data()), s.size());
}
size_t graphemeCount(const std::string& s) {
    Decoded d = decodeStr(s);
    if (!d.ok) return s.size();
    return graphemeStarts(d.cps).size() - 1;
}
std::string prefixGraphemes(const std::string& s, size_t n) {
    Decoded d = decodeStr(s);
    if (!d.ok) return s.substr(0, n);
    auto starts = graphemeStarts(d.cps);
    if (starts.size() - 1 <= n) return s;
    return s.substr(0, d.offs[starts[n]]);
}
std::string suffixGraphemes(const std::string& s, size_t n) {
    Decoded d = decodeStr(s);
    if (!d.ok) return s.size() <= n ? s : s.substr(s.size() - n);
    auto starts = graphemeStarts(d.cps);
    size_t total = starts.size() - 1;
    if (total <= n) return s;
    return s.substr(d.offs[starts[total - n]]);
}
// Character.isWhitespace 近似（与 wsIos(newlines=true) 基本同集）。
bool isWsChar(uint32_t cp) { return wsIos(cp, true); }
std::string trimIosStr(const std::string& s, bool newlines) {
    Decoded d = decodeStr(s);
    if (!d.ok) return s;
    auto r = trimRange(d.cps, 0, d.cps.size(), AC_MODE_IOS, newlines);
    return slice(reinterpret_cast<const uint8_t*>(s.data()), d, r.first, r.second);
}
std::string lowerStr(const std::string& s) {
    Decoded d = decodeStr(s);
    if (!d.ok) return s;
    std::string out;
    for (uint32_t cp : d.cps) appendCp(out, lowerCp(cp));
    return out;
}
bool containsBytes(const std::string& hay, const std::string& needle) {
    return hay.find(needle) != std::string::npos;
}
std::vector<std::string> splitBytes(const std::string& s, char sep) {
    // Swift components(separatedBy: String) / split(omittingEmpty:false)
    std::vector<std::string> parts;
    size_t at = 0;
    for (;;) {
        size_t f = s.find(sep, at);
        if (f == std::string::npos) { parts.push_back(s.substr(at)); break; }
        parts.push_back(s.substr(at, f - at));
        at = f + 1;
    }
    return parts;
}
std::string joinBytes(const std::vector<std::string>& parts, size_t a, size_t b,
                      const char* sep) {
    std::string out;
    for (size_t i = a; i < b; i++) {
        if (i > a) out += sep;
        out += parts[i];
    }
    return out;
}

// ----- JSON 输出 -----
std::string jsonStr(const std::string& s) {
    std::string out = "\"";
    size_t need = ac_json_escape(AC_MODE_IOS,
                                 reinterpret_cast<const uint8_t*>(s.data()), s.size(),
                                 nullptr);
    std::vector<uint8_t> buf(need);
    ac_json_escape(AC_MODE_IOS, reinterpret_cast<const uint8_t*>(s.data()), s.size(),
                   buf.data());
    out.append(reinterpret_cast<const char*>(buf.data()), need);
    out += '"';
    return out;
}
std::string jsonNum(double v) {
    // scale 只取固定档位（0.55/0.75/0.85/0.9/1/1.2/1.44），短写即可。
    char buf[32];
    if (v == 1.0) return "1";
    std::snprintf(buf, sizeof(buf), "%.10g", v);
    return buf;
}

// ----- 搜索折叠（大小写+变音符不敏感近似）-----
uint32_t stripDiacritic(uint32_t cp, std::vector<uint32_t>& out) {
    auto one = [&](uint32_t v) { out.push_back(v); };
    if (cp >= 0x300 && cp <= 0x36F) return 0;  // 组合变音符去掉
    if (cp >= 0x1AB0 && cp <= 0x1AFF) return 0;
    if (cp >= 0x1DC0 && cp <= 0x1DFF) return 0;
    if (cp >= 0x20D0 && cp <= 0x20FF) return 0;
    if (cp >= 0xFE20 && cp <= 0xFE2F) return 0;
    if (cp >= 0xE0 && cp <= 0xE5) { one('a'); return 1; }
    if (cp == 0xE7) { one('c'); return 1; }
    if (cp >= 0xE8 && cp <= 0xEB) { one('e'); return 1; }
    if (cp >= 0xEC && cp <= 0xEF) { one('i'); return 1; }
    if (cp == 0xF1) { one('n'); return 1; }
    if ((cp >= 0xF2 && cp <= 0xF6) || cp == 0xF8) { one('o'); return 1; }
    if (cp >= 0xF9 && cp <= 0xFC) { one('u'); return 1; }
    if (cp == 0xFD || cp == 0xFF) { one('y'); return 1; }
    if (cp >= 0x100 && cp <= 0x105) { one('a'); return 1; }
    if (cp >= 0x106 && cp <= 0x10D) { one('c'); return 1; }
    if (cp == 0x10E || cp == 0x10F || cp == 0x110 || cp == 0x111) { one('d'); return 1; }
    if (cp >= 0x112 && cp <= 0x11B) { one('e'); return 1; }
    if (cp >= 0x11C && cp <= 0x123) { one('g'); return 1; }
    if (cp == 0x124 || cp == 0x125 || cp == 0x126 || cp == 0x127) { one('h'); return 1; }
    if (cp >= 0x128 && cp <= 0x131) { one('i'); return 1; }
    if (cp == 0x134 || cp == 0x135) { one('j'); return 1; }
    if (cp == 0x136 || cp == 0x137 || cp == 0x138) { one('k'); return 1; }
    if (cp >= 0x139 && cp <= 0x142) { one('l'); return 1; }
    if (cp >= 0x143 && cp <= 0x14B) { one('n'); return 1; }
    if (cp >= 0x14C && cp <= 0x151) { one('o'); return 1; }
    if (cp >= 0x154 && cp <= 0x159) { one('r'); return 1; }
    if (cp >= 0x15A && cp <= 0x161) { one('s'); return 1; }
    if (cp >= 0x162 && cp <= 0x167) { one('t'); return 1; }
    if (cp >= 0x168 && cp <= 0x173) { one('u'); return 1; }
    if (cp == 0x174 || cp == 0x175) { one('w'); return 1; }
    if (cp == 0x176 || cp == 0x177 || cp == 0x178) { one('y'); return 1; }
    if (cp >= 0x179 && cp <= 0x17E) { one('z'); return 1; }
    if (cp == 0x17F) { one('s'); return 1; }
    if (cp >= 0x1A0 && cp <= 0x1A1) { one('o'); return 1; }
    if (cp >= 0x1AF && cp <= 0x1B0) { one('u'); return 1; }
    if (cp >= 0x1CD && cp <= 0x1CE) { one('a'); return 1; }
    if (cp >= 0x1CF && cp <= 0x1D0) { one('i'); return 1; }
    if (cp >= 0x1D1 && cp <= 0x1D2) { one('o'); return 1; }
    if (cp >= 0x1D3 && cp <= 0x1DC) { one('u'); return 1; }
    if (cp >= 0x1DE && cp <= 0x1E1) { one('a'); return 1; }
    if (cp >= 0x1E2 && cp <= 0x1E3) { one(0xE6); return 1; }
    if (cp == 0x1E4 || cp == 0x1E5) { one('g'); return 1; }
    if (cp >= 0x1E6 && cp <= 0x1E7) { one('k'); return 1; }
    if (cp >= 0x1E8 && cp <= 0x1E9) { one('o'); return 1; }
    if (cp >= 0x1EA && cp <= 0x1ED) { one('o'); return 1; }
    if (cp == 0x1EE || cp == 0x1EF) { one('y'); return 1; }
    if (cp >= 0x1F0 && cp <= 0x1F0) { one('j'); return 1; }
    if (cp >= 0x1F4 && cp <= 0x1F5) { one('g'); return 1; }
    if (cp >= 0x1F8 && cp <= 0x1F9) { one('n'); return 1; }
    if (cp >= 0x1FA && cp <= 0x1FB) { one('a'); return 1; }
    if (cp >= 0x1FC && cp <= 0x1FD) { one(0xE6); return 1; }
    if (cp >= 0x1FE && cp <= 0x1FF) { one(0xF8); return 1; }
    if (cp >= 0x200 && cp <= 0x203) { one('a'); return 1; }
    if (cp >= 0x204 && cp <= 0x207) { one('e'); return 1; }
    if (cp >= 0x208 && cp <= 0x20B) { one('i'); return 1; }
    if (cp >= 0x20C && cp <= 0x20F) { one('o'); return 1; }
    if (cp >= 0x210 && cp <= 0x213) { one('r'); return 1; }
    if (cp >= 0x214 && cp <= 0x217) { one('u'); return 1; }
    if (cp >= 0x218 && cp <= 0x21B) { one(cp <= 0x219 ? 's' : 't'); return 1; }
    if (cp >= 0x21E && cp <= 0x21F) { one('h'); return 1; }
    if (cp >= 0x226 && cp <= 0x227) { one('a'); return 1; }
    if (cp >= 0x228 && cp <= 0x229) { one('e'); return 1; }
    if (cp >= 0x22A && cp <= 0x231) { one('o'); return 1; }
    if (cp >= 0x232 && cp <= 0x233) { one('y'); return 1; }
    if (cp >= 0x300 && cp <= 0x36F) return 0;
    // 希腊语带调号
    if (cp == 0x3AC) { one(0x3B1); return 1; }
    if (cp == 0x3AD) { one(0x3B5); return 1; }
    if (cp == 0x3AE) { one(0x3B7); return 1; }
    if (cp == 0x3AF || cp == 0x390) { one(0x3B9); return 1; }
    if (cp == 0x3CC) { one(0x3BF); return 1; }
    if (cp == 0x3CD || cp == 0x3B0) { one(0x3C5); return 1; }
    if (cp == 0x3CE) { one(0x3C9); return 1; }
    if (cp == 0x451) { one(0x435); return 1; }  // ё->е
    // 越南语/拉丁扩展附加区按基字母区间粗分
    if (cp >= 0x1E00 && cp <= 0x1E9F) {
        static const char bases[] = "aaaaaabbbccddddeeeeeeeeefggh...";
        (void)bases;
        // 逐段映射（1E00-1E9F 顺序为 a,b,c,d,e,f,g,h,i,k,l,m,n,o,p,r,s,t,u,v,w,x,y,z）
        struct Seg { uint32_t lo, hi; char b; };
        static const Seg segs[] = {
            {0x1E00,0x1E07,'a'},{0x1E08,0x1E0F,'b'},{0x1E10,0x1E13,'c'},
            {0x1E14,0x1E1D,'d'},{0x1E1E,0x1E2B,'e'},{0x1E2C,0x1E2F,'f'},
            {0x1E30,0x1E33,'g'},{0x1E34,0x1E3B,'h'},{0x1E3C,0x1E43,'i'},
            {0x1E44,0x1E47,'k'},{0x1E48,0x1E4F,'l'},{0x1E50,0x1E57,'m'},
            {0x1E58,0x1E5F,'n'},{0x1E60,0x1E6D,'o'},{0x1E6E,0x1E71,'p'},
            {0x1E72,0x1E7B,'r'},{0x1E7C,0x1E85,'s'},{0x1E86,0x1E8D,'t'},
            {0x1E8E,0x1E97,'u'},{0x1E98,0x1E9B,'v'},{0x1E9C,0x1E9D,'w'},
            {0x1E9E,0x1E9F,'s'}};
        for (auto& sg : segs) if (cp >= sg.lo && cp <= sg.hi) { one(uint32_t(sg.b)); return 1; }
    }
    if (cp >= 0x1EA0 && cp <= 0x1EB7) { one('a'); return 1; }
    if (cp >= 0x1EB8 && cp <= 0x1EC7) { one('e'); return 1; }
    if (cp >= 0x1EC8 && cp <= 0x1ECB) { one('i'); return 1; }
    if (cp >= 0x1ECC && cp <= 0x1EE3) { one('o'); return 1; }
    if (cp >= 0x1EE4 && cp <= 0x1EF1) { one('u'); return 1; }
    if (cp >= 0x1EF2 && cp <= 0x1EF9) { one('y'); return 1; }
    one(cp);
    return 1;
}
struct Folded {
    std::vector<uint32_t> cps;
    std::vector<size_t> origCp;  // 每个折叠 cp 对应的原 cp 下标
};
Folded foldSearch(const std::string& s, bool diacritic) {
    Decoded d = decodeStr(s);
    Folded f;
    for (size_t i = 0; i < d.cps.size(); i++) {
        uint32_t cp = lowerCp(d.cps[i]);
        if (diacritic) {
            std::vector<uint32_t> out;
            stripDiacritic(cp, out);
            for (uint32_t v : out) { f.cps.push_back(v); f.origCp.push_back(i); }
        } else {
            f.cps.push_back(cp);
            f.origCp.push_back(i);
        }
    }
    return f;
}
// 在 hay 中找 needle（cp 序列），返回 hay 下标或 npos。
size_t findCps(const std::vector<uint32_t>& hay, const std::vector<uint32_t>& needle) {
    if (needle.empty()) return 0;
    if (needle.size() > hay.size()) return std::string::npos;
    for (size_t i = 0; i + needle.size() <= hay.size(); i++) {
        bool ok = true;
        for (size_t j = 0; j < needle.size(); j++)
            if (hay[i + j] != needle[j]) { ok = false; break; }
        if (ok) return i;
    }
    return std::string::npos;
}
// 打包缓冲读取：校验长度并切出各段字符串；失败返回 false。
bool unpackTexts(const uint8_t* packed, const int32_t* lens, int32_t count,
                 std::vector<std::string>& out) {
    if (count < 0) return false;
    size_t at = 0;
    for (int32_t i = 0; i < count; i++) {
        if (lens[i] < 0) return false;
        if (!validUtf8(packed + at, size_t(lens[i]))) return false;
        if (lens[i] == 0) out.emplace_back();
        else out.emplace_back(reinterpret_cast<const char*>(packed + at),
                              size_t(lens[i]));
        at += size_t(lens[i]);
    }
    return true;
}
std::string strOf(const uint8_t* p, size_t n) {
    if (n == 0) return std::string();
    return std::string(reinterpret_cast<const char*>(p), n);
}
std::vector<uint8_t> byteVec(const uint8_t* p, size_t n) {
    if (n == 0) return {};
    return std::vector<uint8_t>(p, p + n);
}

// ----- MathMarkup 本体（公式 HTML / 样式段 / 行内公式判定）-----
bool isLineTermCp(uint32_t cp) {
    return cp == '\n' || cp == '\r' || cp == 0x85 || cp == 0x2028 || cp == 0x2029;
}
struct InlineMatch {
    size_t begin, end;        // cp 区间 [begin,end)
    size_t exprBegin, exprEnd;
    bool dollar;
};
// 正则 (?<!\\)\$([^$\n]+)\$|\\\((.+?)\\\) 的左到右不重叠匹配。
std::vector<InlineMatch> inlineMathMatches(const std::vector<uint32_t>& c) {
    std::vector<InlineMatch> out;
    size_t i = 0;
    while (i < c.size()) {
        bool matched = false;
        if (c[i] == '$' && (i == 0 || c[i - 1] != '\\')) {
            size_t j = i + 1;
            while (j < c.size() && c[j] != '$' && c[j] != '\n') j++;
            if (j > i + 1 && j < c.size() && c[j] == '$') {
                out.push_back({i, j + 1, i + 1, j, true});
                i = j + 1;
                matched = true;
            }
        } else if (c[i] == '\\' && i + 1 < c.size() && c[i + 1] == '(') {
            // .+? 懒惰：最短内文（>=1、无行终止符）后接 \)
            for (size_t j = i + 3; j + 1 < c.size() + 1 && j < c.size(); j++) {
                if (isLineTermCp(c[j - 1])) break;
                if (c[j] == '\\' && j + 1 < c.size() && c[j + 1] == ')') {
                    // 内文 c[i+2..j) 须无行终止符（上面逐个查过尾字符，
                    // 首字符 i+2 需单独查）
                    bool bad = false;
                    for (size_t k = i + 2; k < j; k++) if (isLineTermCp(c[k])) bad = true;
                    if (!bad) {
                        out.push_back({i, j + 2, i + 2, j, false});
                        i = j + 2;
                        matched = true;
                    }
                    break;
                }
            }
        }
        if (!matched) i++;
    }
    return out;
}
bool containsInlineMathStr(const std::string& s) {
    if (!containsBytes(s, "$") && !containsBytes(s, "\\(")) return false;
    Decoded d = decodeStr(s);
    return !inlineMathMatches(d.cps).empty();
}
std::string mathEscape(const std::string& v) {
    std::string out;
    for (char ch : v) {
        switch (ch) {
            case '&': out += "&amp;"; break;
            case '<': out += "&lt;"; break;
            case '>': out += "&gt;"; break;
            case '"': out += "&quot;"; break;
            case '\'': out += "&#39;"; break;
            default: out += ch;
        }
    }
    return out;
}
// MathMarkup.Parser：字符按字形簇近似为 cp（公式内文以 ASCII 为主）。
struct MathParser {
    std::vector<uint32_t> chars;
    std::string src;
    Decoded dec;
    size_t index = 0;
    int depth = 0;
    explicit MathParser(const std::string& s) : src(s) {
        dec = decodeStr(s);
        chars = dec.cps;
    }
    std::string sliceCp(size_t a, size_t b) {
        if (a >= b) return std::string();
        return src.substr(dec.offs[a], dec.offs[b] - dec.offs[a]);
    }
    bool parse(std::string& out) {
        if (chars.empty() || graphemeCount(src) > 300) return false;
        if (!sequence(0, out)) return false;
        return index == chars.size();
    }
    // close=0 表示无闭合符
    bool sequence(uint32_t close, std::string& out) {
        depth++;
        struct Guard { MathParser* p; ~Guard() { p->depth--; } } guard{this};
        if (depth > 12) return false;
        std::string result;
        while (index < chars.size() && chars[index] != close) {
            std::string atom;
            if (!element(atom)) return false;
            std::string sub, sup;
            bool hasSub = false, hasSup = false;
            while (index < chars.size() && (chars[index] == '_' || chars[index] == '^')) {
                uint32_t script = chars[index++];
                std::string value;
                if (!argument(value)) return false;
                if (script == '_') { sub = value; hasSub = true; }
                else { sup = value; hasSup = true; }
            }
            if (hasSub && hasSup) atom = "<msubsup>" + atom + sub + sup + "</msubsup>";
            else if (hasSub) atom = "<msub>" + atom + sub + "</msub>";
            else if (hasSup) atom = "<msup>" + atom + sup + "</msup>";
            result += atom;
        }
        if (close) {
            if (index >= chars.size() || chars[index] != close) return false;
            index++;
        }
        out = "<mrow>" + result + "</mrow>";
        return true;
    }
    bool argument(std::string& out) {
        if (index >= chars.size()) return false;
        if (chars[index] == '{') { index++; return sequence('}', out); }
        return element(out);
    }
    bool element(std::string& out) {
        if (index >= chars.size()) return false;
        uint32_t ch = chars[index++];
        if (ch == '{') return sequence('}', out);
        if (ch == '\\') {
            size_t start = index;
            while (index < chars.size() && isLetterCp(chars[index])) index++;
            std::string command = sliceCp(start, index);
            if (command == "frac") {
                std::string a, b;
                if (argument(a) && argument(b)) {
                    out = "<mfrac>" + a + b + "</mfrac>";
                    return true;
                }
                return false;
            }
            if (command == "sqrt") {
                std::string a;
                if (argument(a)) { out = "<msqrt>" + a + "</msqrt>"; return true; }
                return false;
            }
            static const std::pair<const char*, const char*> symbols[] = {
                {"alpha","α"},{"beta","β"},{"gamma","γ"},{"theta","θ"},
                {"lambda","λ"},{"mu","μ"},{"sigma","σ"},{"omega","ω"},
                {"pi","π"},{"infty","∞"},{"times","×"},{"cdot","·"},
                {"pm","±"},{"leq","≤"},{"geq","≥"},{"neq","≠"},
                {"sum","∑"},{"int","∫"}};
            for (auto& kv : symbols)
                if (command == kv.first) {
                    out = std::string("<mo>") + kv.second + "</mo>";
                    return true;
                }
            return false;
        }
        if (ch == '}' || ch == '^' || ch == '_' || ch == '$') return false;
        if (isWsChar(ch)) { out = "<mspace width='0.3em'/>"; return true; }
        const char* tag = isNumberCp(ch) ? "mn" : isLetterCp(ch) ? "mi" : "mo";
        std::string one;
        appendCp(one, ch);
        out = std::string("<") + tag + ">" + mathEscape(one) + "</" + tag + ">";
        return true;
    }
};
bool mathHtmlStr(const std::string& input, bool display, std::string& out) {
    std::string rendered;
    if (display) {
        MathParser parser(input);
        std::string math;
        if (!parser.parse(math)) return false;
        rendered = "<math display='block' xmlns='http://www.w3.org/1998/Math/MathML'>" +
                   math + "</math>";
    } else {
        Decoded d = decodeStr(input);
        auto matches = inlineMathMatches(d.cps);
        if (matches.empty()) return false;
        std::string output;
        size_t start = 0;
        for (auto& m : matches) {
            output += mathEscape(input.substr(d.offs[start], d.offs[m.begin] - d.offs[start]));
            std::string expr = input.substr(d.offs[m.exprBegin],
                                            d.offs[m.exprEnd] - d.offs[m.exprBegin]);
            MathParser parser(expr);
            std::string math;
            if (!parser.parse(math)) return false;
            output += "<math xmlns='http://www.w3.org/1998/Math/MathML'>" + math + "</math>";
            start = m.end;
        }
        output += mathEscape(input.substr(d.offs[start]));
        rendered = output;
    }
    out = "<!doctype html><html><head><meta name='viewport' content='width=device-width,initial-scale=1'>\n"
          "<meta http-equiv='Content-Security-Policy' content=\"default-src 'none'; style-src 'unsafe-inline'\">\n"
          "<style>html,body{margin:0;background:transparent;color:#29262a;font:17px -apple-system,BlinkMacSystemFont,sans-serif}\n"
          "@media(prefers-color-scheme:dark){html,body{color:#f3eff1}}body{padding:7px 2px}math{vertical-align:middle}</style>\n"
          "</head><body>" + rendered + "</body></html>";
    return true;
}
// StyledLatexParser
struct StyledParsed {
    std::string text;
    bool hasColor = false;
    std::string color;
    double scale = 1;
};
struct StyledParser {
    std::vector<uint32_t> chars;
    std::string src;
    Decoded dec;
    size_t index = 0;
    explicit StyledParser(const std::string& s) : src(s) {
        dec = decodeStr(s);
        chars = dec.cps;
    }
    std::string sliceCp(size_t a, size_t b) {
        if (a >= b) return std::string();
        return src.substr(dec.offs[a], dec.offs[b] - dec.offs[a]);
    }
    bool group(std::string& out) {
        while (index < chars.size() && isWsChar(chars[index])) index++;
        if (index >= chars.size() || chars[index] != '{') return false;
        index++;
        size_t start = index;
        int depth = 1;
        while (index < chars.size()) {
            if (chars[index] == '{') depth++;
            else if (chars[index] == '}') {
                depth--;
                if (depth == 0) {
                    out = sliceCp(start, index);
                    index++;
                    return true;
                }
            }
            index++;
        }
        return false;
    }
    std::string unescapeStr(const std::string& value) {
        Decoded d = decodeStr(value);
        std::string out;
        size_t i = 0;
        const char* escapable = "\\{}%_&#$";
        while (i < d.cps.size()) {
            if (d.cps[i] == '\\' && i + 1 < d.cps.size() && d.cps[i + 1] < 0x80 &&
                std::strchr(escapable, char(d.cps[i + 1]))) {
                appendCp(out, d.cps[i + 1]);
                i += 2;
                continue;
            }
            appendCp(out, d.cps[i]);
            i++;
        }
        return out;
    }
    bool parse(StyledParsed& result) {
        std::string output;
        bool sawCommand = false;
        double scale = 1;
        bool hasColor = false;
        std::string color;
        while (index < chars.size()) {
            uint32_t ch = chars[index];
            if (ch == '\\') {
                index++;
                size_t start = index;
                while (index < chars.size() && isLetterCp(chars[index])) index++;
                if (start >= index) return false;
                std::string command = sliceCp(start, index);
                if (command == "textcolor") {
                    std::string value, body;
                    if (!group(value) || !group(body)) return false;
                    StyledParser nested(body);
                    StyledParsed np;
                    if (!nested.parse(np)) return false;
                    color = trimIosStr(value, true);
                    hasColor = true;
                    scale = np.scale;
                    output += np.text;
                    sawCommand = true;
                } else if (command == "scriptsize") { scale = 0.75; sawCommand = true; }
                else if (command == "tiny") { scale = 0.55; sawCommand = true; }
                else if (command == "footnotesize") { scale = 0.85; sawCommand = true; }
                else if (command == "small") { scale = 0.9; sawCommand = true; }
                else if (command == "normalsize") { scale = 1; sawCommand = true; }
                else if (command == "large") { scale = 1.2; sawCommand = true; }
                else if (command == "Large") { scale = 1.44; sawCommand = true; }
                else if (command == "text") {
                    std::string body;
                    if (!group(body)) return false;
                    output += unescapeStr(body);
                    sawCommand = true;
                } else return false;
            } else if (ch == '{') {
                std::string body;
                if (!group(body)) return false;
                StyledParser nested(body);
                StyledParsed np;
                if (!nested.parse(np)) return false;
                output += np.text;
                if (np.hasColor) { color = np.color; hasColor = true; }
                scale = np.scale;
            } else if (ch == '}') {
                return false;
            } else {
                appendCp(output, ch);
                index++;
            }
        }
        std::string visible = trimIosStr(output, true);
        if (!sawCommand || visible.empty()) return false;
        result.text = visible;
        result.hasColor = hasColor;
        result.color = color;
        result.scale = scale;
        return true;
    }
};
struct StyledSegment {
    std::string text;
    bool markdown;
    bool hasColor = false;
    std::string color;
    double scale = 1;
};
// MathMarkup.styledInline 的解析核；失败返回 false（原返回 nil）。
bool styledSegments(const std::string& input, std::vector<StyledSegment>& out) {
    if (!containsBytes(input, "\\(")) return false;
    Decoded d = decodeStr(input);
    // 正则 \\\((.+?)\\\)
    struct M { size_t begin, end, innerBegin, innerEnd; };
    std::vector<M> matches;
    size_t i = 0;
    while (i < d.cps.size()) {
        bool matched = false;
        if (d.cps[i] == '\\' && i + 1 < d.cps.size() && d.cps[i + 1] == '(') {
            for (size_t j = i + 3; j < d.cps.size(); j++) {
                if (isLineTermCp(d.cps[j - 1])) break;
                if (d.cps[j] == '\\' && j + 1 < d.cps.size() && d.cps[j + 1] == ')') {
                    bool bad = false;
                    for (size_t k = i + 2; k < j; k++) if (isLineTermCp(d.cps[k])) bad = true;
                    if (!bad) {
                        matches.push_back({i, j + 2, i + 2, j});
                        i = j + 2;
                        matched = true;
                    }
                    break;
                }
            }
        }
        if (!matched) i++;
    }
    if (matches.empty()) return false;
    size_t cursor = 0;
    for (auto& m : matches) {
        std::string inner = input.substr(d.offs[m.innerBegin],
                                         d.offs[m.innerEnd] - d.offs[m.innerBegin]);
        StyledParser parser(inner);
        StyledParsed parsed;
        if (!parser.parse(parsed)) return false;
        std::string before = input.substr(d.offs[cursor], d.offs[m.begin] - d.offs[cursor]);
        out.push_back({before, true, false, "", 1});
        out.push_back({parsed.text, false, parsed.hasColor, parsed.color, parsed.scale});
        cursor = m.end;
    }
    out.push_back({input.substr(d.offs[cursor]), true, false, "", 1});
    return true;
}
std::string segmentsJson(const std::vector<StyledSegment>& segs) {
    std::string out = "[";
    for (size_t i = 0; i < segs.size(); i++) {
        if (i) out += ",";
        out += "{\"text\":" + jsonStr(segs[i].text);
        out += ",\"markdown\":";
        out += segs[i].markdown ? "true" : "false";
        out += ",\"color\":";
        out += segs[i].hasColor ? jsonStr(segs[i].color) : "null";
        out += ",\"scale\":" + jsonNum(segs[i].scale) + "}";
    }
    out += "]";
    return out;
}

// ----- Markdown 结构切分（MessageRenderPipeline.render 核）-----
bool closesFenceStr(const std::string& line, const std::string& fence) {
    std::string value = trimIosStr(line, false);
    if (fence.empty()) return false;
    char marker = fence[0];
    if (value.rfind(fence, 0) != 0) return false;
    Decoded d = decodeStr(value.substr(fence.size()));
    for (uint32_t cp : d.cps)
        if (cp != uint32_t(uint8_t(marker)) && !isWsChar(cp)) return false;
    return true;
}
std::vector<std::string> tableCells(const std::string& line) {
    std::string text = trimIosStr(line, false);
    if (!text.empty() && text[0] == '|') text.erase(text.begin());
    if (!text.empty() && text.back() == '|') text.pop_back();
    auto parts = splitBytes(text, '|');
    for (auto& p : parts) p = trimIosStr(p, false);
    return parts;
}
bool isTableRule(const std::string& line) {
    auto columns = tableCells(line);
    if (columns.empty()) return false;
    for (auto& col : columns) {
        std::string value;
        for (char ch : col) if (ch != ':' && ch != ' ') value += ch;
        if (graphemeCount(value) < 3) return false;
        for (char ch : value) if (ch != '-') return false;
    }
    return true;
}
bool isImageUrlStr(const std::string& raw, bool allowExtensionless) {
    // Foundation URL(string:) 近似：scheme 合法、无空格/控制符，
    // path 取 authority 后至 ?/# 前，百分号解码后查扩展名。
    Decoded d = decodeStr(raw);
    for (uint32_t cp : d.cps) {
        if (cp <= 0x20 || cp == 0x7F) return false;
        if (cp < 0x80 && std::strchr("<>\"^`{|}\\", char(cp))) return false;
    }
    size_t colon = raw.find(':');
    if (colon == std::string::npos || colon == 0) return false;
    std::string scheme = lowerStr(raw.substr(0, colon));
    for (size_t i = 0; i < scheme.size(); i++) {
        char ch = scheme[i];
        bool ok = (ch >= 'a' && ch <= 'z') ||
                  (i > 0 && ((ch >= '0' && ch <= '9') || ch == '+' || ch == '-' || ch == '.'));
        if (!ok) return false;
    }
    if (scheme != "https" && scheme != "file") return false;
    std::string rest = raw.substr(colon + 1);
    std::string path;
    if (rest.rfind("//", 0) == 0) {
        size_t slash = rest.find('/', 2);
        size_t q = rest.find_first_of("?#", 2);
        if (slash == std::string::npos || (q != std::string::npos && q < slash)) path = "";
        else path = rest.substr(slash);
    } else path = rest;
    size_t q = path.find_first_of("?#");
    if (q != std::string::npos) path = path.substr(0, q);
    // 百分号解码（url.path 语义近似）
    std::string decoded;
    for (size_t i = 0; i < path.size(); i++) {
        if (path[i] == '%' && i + 2 < path.size() &&
            std::isxdigit(uint8_t(path[i + 1])) && std::isxdigit(uint8_t(path[i + 2]))) {
            auto hexv = [](char ch) {
                if (ch >= '0' && ch <= '9') return ch - '0';
                if (ch >= 'a' && ch <= 'f') return ch - 'a' + 10;
                return ch - 'A' + 10;
            };
            decoded += char(hexv(path[i + 1]) * 16 + hexv(path[i + 2]));
            i += 2;
        } else decoded += path[i];
    }
    std::string lower = lowerStr(decoded);
    static const char* exts[] = {".png", ".jpg", ".jpeg", ".webp", ".gif", ".heic"};
    for (auto ext : exts) {
        size_t n = std::strlen(ext);
        if (lower.size() >= n && lower.compare(lower.size() - n, n, ext) == 0) return true;
    }
    return allowExtensionless;
}
struct ImageRef { std::string url, alt, markdown; };
bool imageReferenceStr(const std::string& line, ImageRef& out) {
    size_t open = line.find("![");
    if (open != std::string::npos) {
        size_t closeAlt = line.find("](", open + 2);
        if (closeAlt != std::string::npos) {
            size_t closeUrl = line.find(')', closeAlt + 2);
            if (closeUrl != std::string::npos) {
                std::string alt = line.substr(open + 2, closeAlt - (open + 2));
                std::string url = trimIosStr(
                    line.substr(closeAlt + 2, closeUrl - (closeAlt + 2)), false);
                size_t space = url.find(' ');
                if (space != std::string::npos) url = url.substr(0, space);
                // trimmingCharacters(in: "<>")
                size_t a = 0, b = url.size();
                while (a < b && (url[a] == '<' || url[a] == '>')) a++;
                while (b > a && (url[b - 1] == '<' || url[b - 1] == '>')) b--;
                url = url.substr(a, b - a);
                if (isImageUrlStr(url, true)) {
                    out = {url, alt, line.substr(open, closeUrl + 1 - open)};
                    return true;
                }
            }
        }
    }
    size_t a = 0, b = line.size();
    auto trimmable = [](char ch) { return ch == '<' || ch == '>' || ch == ' ' || ch == '\t'; };
    while (a < b && trimmable(line[a])) a++;
    while (b > a && trimmable(line[b - 1])) b--;
    std::string bare = line.substr(a, b - a);
    if (isImageUrlStr(bare, false) && bare.find(' ') == std::string::npos) {
        out = {bare, "", line};
        return true;
    }
    return false;
}
std::string replaceAllBytes(std::string s, const std::string& from, const std::string& to) {
    if (from.empty()) return s;
    std::string out;
    size_t at = 0;
    for (;;) {
        size_t f = s.find(from, at);
        if (f == std::string::npos) { out += s.substr(at); break; }
        out += s.substr(at, f - at);
        out += to;
        at = f + from.size();
    }
    return out;
}
std::string markdownSplitJson(const std::string& source, int64_t maxBlocks,
                              int64_t tableCellLimit) {
    auto lines = splitBytes(source, '\n');
    std::vector<std::string> blocks;
    auto textBlock = [&](const std::string& raw, const std::string& text, bool verbatim) {
        blocks.push_back("{\"kind\":\"text\",\"raw\":" + jsonStr(raw) +
                         ",\"text\":" + jsonStr(text) +
                         ",\"verbatim\":" + (verbatim ? "true" : "false") + "}");
    };
    size_t index = 0;
    while (index < lines.size()) {
        int64_t budget = std::max<int64_t>(1, maxBlocks) - 1;
        if (int64_t(blocks.size()) >= budget) {
            std::string remainder = joinBytes(lines, index, lines.size(), "\n");
            textBlock(remainder, remainder, true);
            break;
        }
        size_t start = index;
        const std::string& line = lines[index];
        std::string trimmed = trimIosStr(line, false);
        if (trimmed.rfind("```", 0) == 0 || trimmed.rfind("~~~", 0) == 0) {
            char marker = trimmed[0];
            size_t fenceLen = 0;
            while (fenceLen < trimmed.size() && trimmed[fenceLen] == marker) fenceLen++;
            std::string fence = trimmed.substr(0, fenceLen);
            std::string language = trimIosStr(trimmed.substr(fenceLen), false);
            index++;
            size_t codeStart = index;
            while (index < lines.size() && !closesFenceStr(lines[index], fence)) index++;
            std::string code = joinBytes(lines, codeStart, index, "\n");
            if (index < lines.size()) index++;
            std::string raw = joinBytes(lines, start, index, "\n");
            blocks.push_back("{\"kind\":\"code\",\"raw\":" + jsonStr(raw) +
                             ",\"language\":" + jsonStr(language) +
                             ",\"code\":" + jsonStr(code) + "}");
        } else if (index + 1 < lines.size() && containsBytes(line, "|") &&
                   isTableRule(lines[index + 1])) {
            std::vector<std::vector<std::string>> rows;
            rows.push_back(tableCells(line));
            index += 2;
            while (index < lines.size() && containsBytes(lines[index], "|")) {
                rows.push_back(tableCells(lines[index]));
                index++;
            }
            std::string raw = joinBytes(lines, start, index, "\n");
            size_t columns = 0;
            for (auto& r : rows) columns = std::max(columns, r.size());
            if (maxBlocks != INT64_MAX &&
                int64_t(columns) * int64_t(rows.size()) > tableCellLimit) {
                textBlock(raw, raw, true);
            } else {
                std::string out = "{\"kind\":\"table\",\"raw\":" + jsonStr(raw) +
                                  ",\"columns\":" + std::to_string(columns) + ",\"rows\":[";
                for (size_t i = 0; i < rows.size(); i++) {
                    if (i) out += ",";
                    out += "[";
                    for (size_t j = 0; j < rows[i].size(); j++) {
                        if (j) out += ",";
                        out += jsonStr(rows[i][j]);
                    }
                    out += "]";
                }
                out += "]}";
                blocks.push_back(out);
            }
        } else if (trimmed.rfind("$$", 0) == 0 || trimmed.rfind("\\[", 0) == 0) {
            std::string opener = trimmed.rfind("$$", 0) == 0 ? "$$" : "\\[";
            std::string closer = opener == "$$" ? "$$" : "\\]";
            std::string formula = trimmed.substr(opener.size());
            index++;
            auto endsWithCloser = [&]() {
                std::string t = trimIosStr(formula, false);
                return t.size() >= closer.size() &&
                       t.compare(t.size() - closer.size(), closer.size(), closer) == 0;
            };
            while (!endsWithCloser() && index < lines.size()) {
                formula += "\n" + lines[index];
                index++;
            }
            formula = trimIosStr(formula, true);
            if (formula.size() >= closer.size() &&
                formula.compare(formula.size() - closer.size(), closer.size(), closer) == 0)
                formula = formula.substr(0, formula.size() - closer.size());
            std::string input = trimIosStr(formula, true);
            std::string raw = joinBytes(lines, start, index, "\n");
            blocks.push_back("{\"kind\":\"formula\",\"raw\":" + jsonStr(raw) +
                             ",\"source\":" + jsonStr(input) + ",\"display\":true}");
        } else {
            index++;
            ImageRef image;
            if (imageReferenceStr(trimmed, image)) {
                std::string rest = trimIosStr(
                    replaceAllBytes(trimmed, image.markdown, ""), false);
                if (!rest.empty()) textBlock(line + "\x01text", rest, false);
                blocks.push_back("{\"kind\":\"image\",\"raw\":" + jsonStr(line) +
                                 ",\"url\":" + jsonStr(image.url) +
                                 ",\"alt\":" + jsonStr(image.alt) + "}");
            } else if (line.empty()) {
                blocks.push_back("{\"kind\":\"blank\",\"raw\":" + jsonStr(line) + "}");
            } else {
                std::vector<StyledSegment> segs;
                if (styledSegments(line, segs)) {
                    blocks.push_back("{\"kind\":\"styled\",\"raw\":" + jsonStr(line) +
                                     ",\"segments\":" + segmentsJson(segs) + "}");
                } else if (containsInlineMathStr(line)) {
                    blocks.push_back("{\"kind\":\"formula\",\"raw\":" + jsonStr(line) +
                                     ",\"source\":" + jsonStr(line) +
                                     ",\"display\":false}");
                } else {
                    textBlock(line, line, false);
                }
            }
        }
    }
    std::string out = "{\"blocks\":[";
    for (size_t i = 0; i < blocks.size(); i++) {
        if (i) out += ",";
        out += blocks[i];
    }
    out += "]}";
    return out;
}

// ----- 历史搜索 -----
std::string historySearchJson(const std::string& term,
                              const std::vector<std::string>& texts,
                              const std::vector<int32_t>& sessionTextCounts,
                              int32_t limit) {
    std::string out = "[";
    if (term.empty() || limit <= 0) return "[]";
    Folded needle = foldSearch(term, true);
    if (needle.cps.empty()) return "[]";
    size_t at = 0;
    int32_t hits = 0;
    for (size_t s = 0; s < sessionTextCounts.size() && hits < limit; s++) {
        int32_t count = sessionTextCounts[s];
        if (count <= 0) continue;
        const std::string& title = texts[at];
        int32_t foundMsg = -1;
        size_t foundCp = 0;
        for (int32_t m = count - 2; m >= 0; m--) {
            const std::string& content = texts[at + 1 + size_t(m)];
            Folded hay = foldSearch(content, true);
            size_t pos = findCps(hay.cps, needle.cps);
            if (pos != std::string::npos) {
                foundMsg = m;
                foundCp = hay.origCp[pos];
                break;
            }
        }
        bool titleHit = false;
        if (foundMsg < 0) {
            Folded hay = foldSearch(title, true);
            titleHit = findCps(hay.cps, needle.cps) != std::string::npos;
        }
        if (foundMsg >= 0 || titleHit) {
            if (hits) out += ",";
            out += "{\"s\":" + std::to_string(s) +
                   ",\"m\":" + std::to_string(foundMsg) + ",\"excerpt\":";
            if (foundMsg >= 0) {
                const std::string& content = texts[at + 1 + size_t(foundMsg)];
                Decoded d = decodeStr(content);
                std::string before = suffixGraphemes(
                    content.substr(0, d.offs[foundCp]), 24);
                std::string after = prefixGraphemes(
                    content.substr(d.offs[foundCp]), 110);
                std::string excerpt = replaceAllBytes(before + after, "\n", " ");
                out += jsonStr(excerpt);
            } else out += "null";
            out += "}";
            hits++;
        }
        at += size_t(count);
    }
    out += "]";
    return out;
}

// ----- 记忆网 -----
std::vector<std::string> topicsVec(const std::string& text) {
    std::string joined = topicsIos(reinterpret_cast<const uint8_t*>(text.data()),
                                   text.size());
    if (joined.empty()) return {};
    return splitBytes(joined, '\n');
}
std::vector<std::string> recallTokens(const std::string& query) {
    std::vector<std::string> result;
    std::set<std::string> seen;
    std::string lowered = lowerStr(query);
    Decoded d = decodeStr(lowered);
    std::vector<std::string> cleaned;
    size_t segStart = 0;
    for (size_t i = 0; i <= d.cps.size(); i++) {
        bool sep = i == d.cps.size() || isPunct(d.cps[i]) || isWsChar(d.cps[i]);
        if (sep) {
            if (i > segStart)
                cleaned.push_back(lowered.substr(d.offs[segStart],
                                                 d.offs[i] - d.offs[segStart]));
            segStart = i + 1;
        }
    }
    for (auto& word : cleaned) {
        if (graphemeCount(word) < 2) continue;
        std::string key = prefixGraphemes(word, 24);
        if (seen.insert(key).second) result.push_back(key);
    }
    for (auto& topic : topicsVec(query))
        if (seen.insert(topic).second) result.push_back(topic);
    if (result.size() > 40) result.resize(40);
    return result;
}
std::string memoryRecallJson(const std::string& query,
                             const std::vector<std::string>& texts,
                             const std::vector<int32_t>& sessionMsgCounts,
                             const std::vector<uint8_t>& roles,
                             const std::vector<uint8_t>& isCurrent,
                             int32_t limit) {
    auto words = recallTokens(query);
    if (words.empty() || limit <= 0) return "[]";
    std::vector<Folded> needles;
    for (auto& w : words) needles.push_back(foldSearch(w, false));
    struct Hit { int64_t score; std::string text; };
    std::vector<Hit> hits;
    int64_t scanned = 0;
    bool stop = false;
    size_t at = 0;
    for (size_t s = 0; s < sessionMsgCounts.size() && !stop; s++) {
        int32_t count = sessionMsgCounts[s];
        for (int32_t m = count - 1; m >= 0; m--) {
            size_t idx = at + size_t(m);
            uint8_t role = idx < roles.size() ? roles[idx] : 2;
            if (role > 1) continue;
            std::string text = trimIosStr(texts[idx], true);
            if (text.empty() || graphemeCount(text) > 12000) continue;
            scanned += int64_t(text.size());
            if (scanned > 3000000) { stop = true; break; }
            Folded hay = foldSearch(text, false);
            int64_t score = 0;
            for (auto& nd : needles)
                if (findCps(hay.cps, nd.cps) != std::string::npos) score++;
            if (s < isCurrent.size() && isCurrent[s]) score -= 1;
            if (score <= 0) continue;
            std::string label = role == 0 ? "用户" : "助手";
            hits.push_back({score, label + "：" + prefixGraphemes(text, 1200)});
        }
        at += size_t(count);
    }
    std::stable_sort(hits.begin(), hits.end(), [](const Hit& a, const Hit& b) {
        if (a.score != b.score) return a.score > b.score;
        return a.text < b.text;
    });
    std::string out = "[";
    size_t n = std::min<size_t>(hits.size(), size_t(limit));
    for (size_t i = 0; i < n; i++) {
        if (i) out += ",";
        out += jsonStr(hits[i].text);
    }
    out += "]";
    return out;
}
const char* kMemoryKeywords[] = {
    "答应","承诺","保证","说好了","约定","欠","借","还你","还我","帮过",
    "救","坑","放鸽子","爽约","叫我","称呼","以后叫","选择","选了","决定",
    "不要了","分手","原谅","对不起","谢谢你","生日","过敏","害怕","讨厌",
    "喜欢","不喜欢","住在","工作","名字叫","我叫","计划","打算","以后",
    "永远","记住","别忘","重要","秘密","家人","朋友","猫","狗"};
bool containsAnyKeyword(const std::string& line, const char* const* keywords,
                        size_t count) {
    for (size_t i = 0; i < count; i++)
        if (containsBytes(line, keywords[i])) return true;
    return false;
}
std::vector<std::string> sentenceSplit(const std::string& text) {
    // components(separatedBy: CharacterSet(charactersIn: "。！？!?\n"))
    std::vector<std::string> parts;
    Decoded d = decodeStr(text);
    size_t segStart = 0;
    for (size_t i = 0; i <= d.cps.size(); i++) {
        bool sep = i == d.cps.size() || d.cps[i] == 0x3002 || d.cps[i] == 0xFF01 ||
                   d.cps[i] == 0xFF1F || d.cps[i] == '!' || d.cps[i] == '?' ||
                   d.cps[i] == '\n';
        if (sep) {
            parts.push_back(text.substr(d.offs[segStart],
                                        d.offs[i] - d.offs[segStart]));
            segStart = i + 1;
        }
    }
    return parts;
}
struct GraphNode { std::string id, label, kind; int64_t weight; std::string detail; };
struct GraphEdge { std::string source, target, label; int64_t weight; };
struct GraphData {
    std::vector<GraphNode> nodes;
    std::vector<GraphEdge> edges;
};
GraphData buildGraph(const std::string& personaName,
                     const std::vector<std::string>& ledger,
                     const std::vector<std::string>& texts,
                     const std::vector<int32_t>& sessionMsgCounts,
                     const std::vector<uint8_t>& roles) {
    GraphData graph;
    std::string personaLabel = trimIosStr(personaName, true);
    graph.nodes.push_back({"persona", personaLabel.empty() ? "TA" : personaLabel,
                           "persona", 10, "当前人设"});
    graph.nodes.push_back({"user", "我", "user", 10, "主人"});
    graph.edges.push_back({"persona", "user", "陪伴", 5});

    std::vector<std::string> memories;
    std::set<std::string> seen;
    auto addMemory = [&](const std::string& raw) {
        std::string text = trimIosStr(raw, true);
        if (graphemeCount(text) < 4 || memories.size() >= 40) return;
        std::string lowered = lowerStr(text);
        Decoded d = decodeStr(lowered);
        std::string key;
        for (uint32_t cp : d.cps)
            if (!isWsChar(cp) && !isPunct(cp)) appendCp(key, cp);
        if (!seen.insert(key).second) return;
        memories.push_back(prefixGraphemes(text, 90));
    };
    for (auto& item : ledger) addMemory(item);

    std::map<std::string, int64_t> topicCounts;
    std::vector<std::string> scannedTexts;
    size_t at = 0;
    for (size_t s = 0; s < sessionMsgCounts.size(); s++) {
        int32_t count = sessionMsgCounts[s];
        for (int32_t m = count - 1; m >= 0; m--) {
            size_t idx = at + size_t(m);
            uint8_t role = idx < roles.size() ? roles[idx] : 2;
            if (role > 1) continue;
            std::string text = trimIosStr(texts[idx], true);
            if (text.empty() || graphemeCount(text) > 4000) continue;
            scannedTexts.push_back(text);
            for (auto& sentence : sentenceSplit(text)) {
                std::string line = trimIosStr(sentence, false);
                size_t gc = graphemeCount(line);
                if (gc < 4 || gc > 90) continue;
                if (!containsAnyKeyword(line, kMemoryKeywords,
                                        sizeof(kMemoryKeywords) / sizeof(char*)))
                    continue;
                addMemory(line);
            }
            for (auto& topic : topicsVec(text)) topicCounts[topic]++;
        }
        at += size_t(count);
    }
    for (auto& memory : memories)
        for (auto& topic : topicsVec(memory)) topicCounts[topic] += 2;

    std::vector<std::pair<std::string, int64_t>> topTopics;
    for (auto& kv : topicCounts)
        if (kv.second >= 2) topTopics.push_back(kv);
    std::stable_sort(topTopics.begin(), topTopics.end(),
                     [](const std::pair<std::string, int64_t>& a,
                        const std::pair<std::string, int64_t>& b) {
                         if (a.second != b.second) return a.second > b.second;
                         return a.first < b.first;
                     });
    if (topTopics.size() > 24) topTopics.resize(24);
    std::map<std::string, std::string> topicIDs;
    for (size_t i = 0; i < topTopics.size(); i++)
        topicIDs[topTopics[i].first] = "topic-" + std::to_string(i);

    for (size_t i = 0; i < memories.size(); i++) {
        std::string id = "memory-" + std::to_string(i);
        graph.nodes.push_back({id, prefixGraphemes(memories[i], 22), "memory", 4,
                               memories[i]});
        graph.edges.push_back({"persona", id, "记得", 3});
        graph.edges.push_back({"user", id, "经历", 2});
        for (auto& topic : topicsVec(memories[i])) {
            auto it = topicIDs.find(topic);
            if (it != topicIDs.end())
                graph.edges.push_back({id, it->second, "提到", 2});
        }
    }
    for (auto& topic : topTopics) {
        auto it = topicIDs.find(topic.first);
        if (it == topicIDs.end()) continue;
        graph.nodes.push_back({it->second, topic.first, "topic",
                               std::min<int64_t>(3 + topic.second, 9),
                               "近期对话出现 " + std::to_string(topic.second) + " 次"});
    }
    // 主题共现：原实现 Dictionary 迭代序未定，这里用首次出现序（确定性）。
    std::vector<std::pair<std::string, int64_t>> pairCounts;
    std::unordered_map<std::string, size_t> pairIndex;
    std::vector<std::string> pairTexts = memories;
    for (size_t i = 0; i < scannedTexts.size() && i < 120; i++)
        pairTexts.push_back(scannedTexts[i]);
    for (auto& text : pairTexts) {
        std::set<std::string> presentSet;
        for (auto& topic : topicsVec(text)) {
            auto it = topicIDs.find(topic);
            if (it != topicIDs.end()) presentSet.insert(it->second);
        }
        std::vector<std::string> present(presentSet.begin(), presentSet.end());
        for (size_t i = 0; i < present.size(); i++)
            for (size_t j = i + 1; j < present.size(); j++) {
                std::string key = present[i] + "|" + present[j];
                auto it = pairIndex.find(key);
                if (it == pairIndex.end()) {
                    pairIndex[key] = pairCounts.size();
                    pairCounts.push_back({key, 1});
                } else pairCounts[it->second].second++;
            }
    }
    for (auto& kv : pairCounts) {
        if (kv.second < 2) continue;
        size_t bar = kv.first.find('|');
        graph.edges.push_back({kv.first.substr(0, bar), kv.first.substr(bar + 1),
                               "常一起出现", std::min<int64_t>(kv.second, 6)});
    }
    return graph;
}
std::string graphJson(const GraphData& graph) {
    std::string out = "{\"nodes\":[";
    for (size_t i = 0; i < graph.nodes.size(); i++) {
        auto& n = graph.nodes[i];
        if (i) out += ",";
        out += "{\"id\":" + jsonStr(n.id) + ",\"label\":" + jsonStr(n.label) +
               ",\"kind\":" + jsonStr(n.kind) +
               ",\"weight\":" + std::to_string(n.weight) +
               ",\"detail\":" + jsonStr(n.detail) + "}";
    }
    out += "],\"edges\":[";
    for (size_t i = 0; i < graph.edges.size(); i++) {
        auto& e = graph.edges[i];
        if (i) out += ",";
        out += "{\"source\":" + jsonStr(e.source) +
               ",\"target\":" + jsonStr(e.target) +
               ",\"label\":" + jsonStr(e.label) +
               ",\"weight\":" + std::to_string(e.weight) + "}";
    }
    out += "]}";
    return out;
}
bool graphPromptText(const GraphData& graph, const std::string& query,
                     std::string& out) {
    if (graph.nodes.size() <= 2) return false;
    auto qt = topicsVec(query);
    std::set<std::string> queryTopics(qt.begin(), qt.end());
    auto relevance = [&](const GraphNode& node) {
        int64_t score = node.weight;
        if (queryTopics.count(node.label)) score += 20;
        for (auto& t : queryTopics)
            if (containsBytes(node.detail, t)) { score += 8; break; }
        if (node.kind == "persona" || node.kind == "user") score += 5;
        return score;
    };
    std::vector<const GraphNode*> sorted;
    for (auto& n : graph.nodes) sorted.push_back(&n);
    std::stable_sort(sorted.begin(), sorted.end(),
                     [&](const GraphNode* a, const GraphNode* b) {
                         return relevance(*a) > relevance(*b);
                     });
    if (sorted.size() > 18) sorted.resize(18);
    std::set<std::string> pickedIDs;
    for (auto* n : sorted) pickedIDs.insert(n->id);
    std::map<std::string, std::string> labelByID;
    for (auto& n : graph.nodes) labelByID[n.id] = n.label;
    std::vector<std::string> lines = {
        "【记忆网（本机节点关系图，与当前话题相关的部分）】",
        "按下面的关系回忆旧事：节点是人/记忆/主题，箭头是关系；只用图里有的细节翻旧账，图里没有的不要编。"};
    for (auto* node : sorted)
        if (node->kind == "memory") lines.push_back("- 记忆：" + node->detail);
    std::vector<const GraphEdge*> edges;
    for (auto& e : graph.edges)
        if (pickedIDs.count(e.source) && pickedIDs.count(e.target))
            edges.push_back(&e);
    std::stable_sort(edges.begin(), edges.end(),
                     [](const GraphEdge* a, const GraphEdge* b) {
                         return a->weight > b->weight;
                     });
    if (edges.size() > 24) edges.resize(24);
    for (auto* e : edges) {
        auto a = labelByID.find(e->source), b = labelByID.find(e->target);
        if (a == labelByID.end() || b == labelByID.end()) continue;
        lines.push_back("- " + a->second + " —" + e->label + "→ " + b->second);
    }
    std::string text = joinBytes(lines, 0, lines.size(), "\n");
    out = graphemeCount(text) > 1600 ? prefixGraphemes(text, 1600) : text;
    return true;
}
const char* kPersonaKeywords[] = {
    "答应","承诺","保证","说好了","约定","欠","借","还你","还我",
    "帮过","救","坑","放鸽子","爽约","叫我","称呼","以后叫",
    "选择","选了","决定","不要了","分手","原谅","对不起","谢谢你",
    "生日","过敏","害怕","讨厌","喜欢吃","住在","工作是",
    "喜欢","不喜欢","名字叫","我叫","计划","打算","记住","别忘",
    "重要","秘密","家人","朋友","以后","永远","第一次","上次"};
std::string memoryExtractJson(const std::vector<std::string>& texts, int32_t limit) {
    std::vector<std::string> found;
    std::set<std::string> seen;
    if (limit <= 0) return "[]";
    for (auto& raw : texts) {
        std::string trimmed = trimIosStr(raw, true);
        if (trimmed.empty() || graphemeCount(trimmed) > 4000) continue;
        int items = 0;
        for (auto& sentence : sentenceSplit(trimmed)) {
            std::string line = trimIosStr(sentence, false);
            size_t gc = graphemeCount(line);
            if (gc < 4 || gc > 100) continue;
            if (!containsAnyKeyword(line, kPersonaKeywords,
                                    sizeof(kPersonaKeywords) / sizeof(char*)))
                continue;
            std::string item = prefixGraphemes(line, 90);
            items++;
            if (seen.insert(lowerStr(item)).second) {
                found.push_back(item);
                if (int32_t(found.size()) >= limit) break;
            }
            if (items >= 4) break;
        }
        if (int32_t(found.size()) >= limit) break;
    }
    std::string out = "[";
    for (size_t i = 0; i < found.size(); i++) {
        if (i) out += ",";
        out += jsonStr(found[i]);
    }
    out += "]";
    return out;
}
std::string worldbookSelectJson(const std::string& query,
                                const std::vector<std::string>& contents,
                                const std::vector<std::vector<std::string>>& keywords,
                                const std::vector<uint8_t>& flags) {
    std::string haystack = lowerStr(query);
    struct Hit { size_t index; bool constant; int64_t hits; };
    std::vector<Hit> hits;
    for (size_t i = 0; i < contents.size(); i++) {
        bool enabled = flags[i] & 1;
        bool constant = flags[i] & 2;
        if (!enabled || trimIosStr(contents[i], true).empty()) continue;
        bool triggered = constant;
        if (!triggered) {
            for (auto& kw : keywords[i]) {
                std::string key = lowerStr(trimIosStr(kw, true));
                if (!key.empty() && containsBytes(haystack, key)) {
                    triggered = true;
                    break;
                }
            }
        }
        if (!triggered) continue;
        int64_t count = 0;
        for (auto& kw : keywords[i])
            if (kw.empty() || containsBytes(query, kw)) count++;
        hits.push_back({i, constant, count});
    }
    std::stable_sort(hits.begin(), hits.end(), [](const Hit& a, const Hit& b) {
        if (a.constant != b.constant) return a.constant;
        return a.hits > b.hits;
    });
    std::string out = "[";
    for (size_t i = 0; i < hits.size(); i++) {
        if (i) out += ",";
        out += std::to_string(hits[i].index);
    }
    out += "]";
    return out;
}

// ----- 窗口 / 高亮 -----
std::string windowPageJson(const uint8_t* in, size_t inLen, int64_t offset,
                           int64_t byteLimit) {
    int64_t total = int64_t(inLen);
    int64_t lower = std::min(std::max<int64_t>(0, offset), total);
    if (total > 0 && lower == total) lower = std::max<int64_t>(0, total - byteLimit);
    while (lower < total && (in[lower] & 0xC0) == 0x80) lower++;
    int64_t upper = std::min(total, lower + byteLimit);
    while (upper < total && (in[upper] & 0xC0) == 0x80) upper--;
    return "{\"lower\":" + std::to_string(lower) +
           ",\"upper\":" + std::to_string(upper) +
           ",\"total\":" + std::to_string(total) + "}";
}
std::string windowRangeJson(const int64_t* costs, int32_t count, int32_t mode,
                            int64_t anchor, int64_t rowLimit, int64_t textBudget) {
    int64_t lower = 0, upper = 0;
    auto costAt = [&](int64_t i) {
        return std::min(textBudget, std::max<int64_t>(1, costs[i]));
    };
    if (mode == 0) {
        int64_t end = std::min(std::max<int64_t>(0, anchor), int64_t(count));
        int64_t start = end;
        int64_t remaining = textBudget;
        while (start > 0 && end - start < rowLimit) {
            int64_t value = costAt(start - 1);
            if (start < end && value > remaining) break;
            start--;
            remaining -= value;
        }
        lower = start; upper = end;
    } else {
        if (count <= 0) return "{\"lower\":0,\"upper\":0}";
        int64_t target = std::min(std::max<int64_t>(0, anchor), int64_t(count) - 1);
        lower = target; upper = target + 1;
        int64_t remaining = textBudget - costAt(target);
        while (upper - lower < rowLimit) {
            bool changed = false;
            if (lower > 0) {
                int64_t value = costAt(lower - 1);
                if (value <= remaining) { lower--; remaining -= value; changed = true; }
            }
            if (upper - lower < rowLimit && upper < count) {
                int64_t value = costAt(upper);
                if (value <= remaining) { upper++; remaining -= value; changed = true; }
            }
            if (!changed) break;
        }
    }
    return "{\"lower\":" + std::to_string(lower) +
           ",\"upper\":" + std::to_string(upper) + "}";
}
bool isWordCp(uint32_t cp) {
    return cp == '_' || isLetterCp(cp) || isNumberCp(cp) || isExtendCp(cp);
}
std::string highlightRangesJson(const std::string& code, const std::string& language) {
    std::string lang = lowerStr(trimIosStr(language, true));
    static const char* langs[] = {"swift","python","py","javascript","js",
                                  "typescript","ts","json"};
    bool supported = false;
    for (auto l : langs) if (lang == l) supported = true;
    if (!supported) return "[]";
    Decoded d = decodeStr(code);
    const auto& c = d.cps;
    // UTF-16 偏移表
    std::vector<size_t> u16(c.size() + 1, 0);
    for (size_t i = 0; i < c.size(); i++) u16[i + 1] = u16[i] + (c[i] > 0xFFFF ? 2 : 1);
    struct Range { size_t begin, end; int kind; };
    std::vector<Range> ranges;
    auto boundaryBefore = [&](size_t i) {
        bool before = i > 0 && isWordCp(c[i - 1]);
        bool at = i < c.size() && isWordCp(c[i]);
        return before != at;
    };
    // 关键词 \b(let|var|...)\b（交替顺序与原正则一致）
    static const char* keywords[] = {
        "let","var","func","class","struct","enum","actor","import","return",
        "if","else","for","while","guard","async","await","throws","try",
        "def","from","with","yield","const","function","export","default",
        "true","false","null","nil","None","True","False"};
    for (size_t i = 0; i < c.size();) {
        bool matched = false;
        if (boundaryBefore(i)) {
            for (auto kw : keywords) {
                size_t n = std::strlen(kw);
                if (i + n > c.size()) continue;
                bool ok = true;
                for (size_t k = 0; k < n; k++)
                    if (c[i + k] != uint32_t(uint8_t(kw[k]))) { ok = false; break; }
                if (ok && boundaryBefore(i + n)) {
                    ranges.push_back({i, i + n, 0});
                    i += n;
                    matched = true;
                    break;
                }
            }
        }
        if (!matched) i++;
    }
    // 数字 \b\d+(\.\d+)?\b
    for (size_t i = 0; i < c.size();) {
        bool matched = false;
        if (c[i] >= '0' && c[i] <= '9' && boundaryBefore(i)) {
            size_t j = i;
            while (j < c.size() && c[j] >= '0' && c[j] <= '9') j++;
            // 先试带小数，再试纯整数（正则贪婪+回溯）；尾界须成立
            size_t end = 0;
            if (j + 1 < c.size() && c[j] == '.' &&
                c[j + 1] >= '0' && c[j + 1] <= '9') {
                size_t k = j + 1;
                while (k < c.size() && c[k] >= '0' && c[k] <= '9') k++;
                if (boundaryBefore(k)) end = k;
            }
            if (!end && boundaryBefore(j)) end = j;
            if (end) {
                ranges.push_back({i, end, 1});
                i = end;
                matched = true;
            }
        }
        if (!matched) i++;
    }
    // 字符串 "(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'
    for (size_t i = 0; i < c.size();) {
        bool matched = false;
        if (c[i] == '"' || c[i] == '\'') {
            uint32_t quote = c[i];
            size_t j = i + 1;
            bool ok = false;
            while (j < c.size()) {
                if (c[j] == '\\') {
                    if (j + 1 < c.size() && !isLineTermCp(c[j + 1])) { j += 2; continue; }
                    break;
                }
                if (c[j] == quote) { ok = true; break; }
                j++;
            }
            if (ok) {
                ranges.push_back({i, j + 1, 2});
                i = j + 1;
                matched = true;
            }
        }
        if (!matched) i++;
    }
    std::string out = "[";
    for (size_t i = 0; i < ranges.size(); i++) {
        if (i) out += ",";
        out += "[" + std::to_string(u16[ranges[i].begin]) + "," +
               std::to_string(u16[ranges[i].end] - u16[ranges[i].begin]) + "," +
               std::to_string(ranges[i].kind) + "]";
    }
    out += "]";
    return out;
}

}  // namespace

extern "C" {

int amore_markdown_split_ios(const uint8_t* in, size_t inLen, int64_t maxBlocks,
                         int64_t tableCellLimit,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen)) return -1;
    return emit(markdownSplitJson(strOf(in, inLen), maxBlocks, tableCellLimit),
                out, outCap, outLen);
}
int amore_markdown_math_html(const uint8_t* in, size_t inLen, int32_t display,
                             uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen)) return -1;
    std::string html;
    std::string json = mathHtmlStr(strOf(in, inLen), display != 0, html)
                           ? "{\"html\":" + jsonStr(html) + "}"
                           : "{\"html\":null}";
    return emit(json, out, outCap, outLen);
}
int amore_markdown_styled(const uint8_t* in, size_t inLen,
                          uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen)) return -1;
    std::vector<StyledSegment> segs;
    std::string json = styledSegments(strOf(in, inLen), segs)
                           ? "{\"segments\":" + segmentsJson(segs) + "}"
                           : "{\"segments\":null}";
    return emit(json, out, outCap, outLen);
}
int amore_markdown_contains_inline_math(const uint8_t* in, size_t inLen) {
    if (!validUtf8(in, inLen)) return -1;
    return containsInlineMathStr(strOf(in, inLen)) ? 1 : 0;
}
int amore_history_search_ios(const uint8_t* term, size_t termLen,
                         const uint8_t* packed, const int32_t* lens,
                         const int32_t* sessionTextCounts, int32_t sessionCount,
                         int32_t limit,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(term, termLen) || sessionCount < 0) return -1;
    int64_t total = 0;
    std::vector<int32_t> counts;
    for (int32_t i = 0; i < sessionCount; i++) {
        if (sessionTextCounts[i] < 0) return -1;
        counts.push_back(sessionTextCounts[i]);
        total += sessionTextCounts[i];
    }
    std::vector<std::string> texts;
    if (!unpackTexts(packed, lens, int32_t(total), texts)) return -1;
    return emit(historySearchJson(strOf(term, termLen), texts, counts, limit),
                out, outCap, outLen);
}
int amore_memory_topics(const uint8_t* in, size_t inLen,
                        uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen)) return -1;
    auto topics = topicsVec(strOf(in, inLen));
    std::string json = "[";
    for (size_t i = 0; i < topics.size(); i++) {
        if (i) json += ",";
        json += jsonStr(topics[i]);
    }
    json += "]";
    return emit(json, out, outCap, outLen);
}
namespace {
bool unpackSessions(const uint8_t* packed, const int32_t* lens,
                    const int32_t* sessionMsgCounts, int32_t sessionCount,
                    std::vector<std::string>& texts,
                    std::vector<int32_t>& counts) {
    if (sessionCount < 0) return false;
    int64_t total = 0;
    for (int32_t i = 0; i < sessionCount; i++) {
        if (sessionMsgCounts[i] < 0) return false;
        counts.push_back(sessionMsgCounts[i]);
        total += sessionMsgCounts[i];
    }
    return unpackTexts(packed, lens, int32_t(total), texts);
}
}  // namespace
int amore_memory_recall_ios(const uint8_t* query, size_t queryLen,
                        const uint8_t* packed, const int32_t* lens,
                        const int32_t* sessionMsgCounts, int32_t sessionCount,
                        const uint8_t* roles, const uint8_t* isCurrent,
                        int32_t limit,
                        uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(query, queryLen)) return -1;
    std::vector<std::string> texts;
    std::vector<int32_t> counts;
    if (!unpackSessions(packed, lens, sessionMsgCounts, sessionCount, texts, counts))
        return -1;
    std::vector<uint8_t> roleVec = byteVec(roles, texts.size());
    std::vector<uint8_t> currentVec = byteVec(isCurrent, size_t(sessionCount));
    return emit(memoryRecallJson(strOf(query, queryLen), texts, counts, roleVec,
                                 currentVec, limit),
                out, outCap, outLen);
}
int amore_memory_graph_build(const uint8_t* persona, size_t personaLen,
                             const uint8_t* ledgerPacked, const int32_t* ledgerLens,
                             int32_t ledgerCount,
                             const uint8_t* packed, const int32_t* lens,
                             const int32_t* sessionMsgCounts, int32_t sessionCount,
                             const uint8_t* roles,
                             uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(persona, personaLen)) return -1;
    std::vector<std::string> ledger, texts;
    std::vector<int32_t> counts;
    if (!unpackTexts(ledgerPacked, ledgerLens, ledgerCount, ledger)) return -1;
    if (!unpackSessions(packed, lens, sessionMsgCounts, sessionCount, texts, counts))
        return -1;
    std::vector<uint8_t> roleVec = byteVec(roles, texts.size());
    GraphData graph = buildGraph(strOf(persona, personaLen), ledger, texts, counts,
                                 roleVec);
    return emit("{\"graph\":" + graphJson(graph) + "}", out, outCap, outLen);
}
int amore_memory_graph_prompt(const uint8_t* persona, size_t personaLen,
                              const uint8_t* ledgerPacked, const int32_t* ledgerLens,
                              int32_t ledgerCount,
                              const uint8_t* packed, const int32_t* lens,
                              const int32_t* sessionMsgCounts, int32_t sessionCount,
                              const uint8_t* roles,
                              const uint8_t* query, size_t queryLen,
                              uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(persona, personaLen) || !validUtf8(query, queryLen)) return -1;
    std::vector<std::string> ledger, texts;
    std::vector<int32_t> counts;
    if (!unpackTexts(ledgerPacked, ledgerLens, ledgerCount, ledger)) return -1;
    if (!unpackSessions(packed, lens, sessionMsgCounts, sessionCount, texts, counts))
        return -1;
    std::vector<uint8_t> roleVec = byteVec(roles, texts.size());
    GraphData graph = buildGraph(strOf(persona, personaLen), ledger, texts, counts,
                                 roleVec);
    std::string prompt;
    bool hasPrompt = graphPromptText(graph, strOf(query, queryLen), prompt);
    std::string json = "{\"graph\":" + graphJson(graph) + ",\"prompt\":" +
                       (hasPrompt ? jsonStr(prompt) : "null") + "}";
    return emit(json, out, outCap, outLen);
}
int amore_memory_extract_ios(const uint8_t* packed, const int32_t* lens,
                         int32_t count, int32_t limit,
                         uint8_t* out, size_t outCap, size_t* outLen) {
    std::vector<std::string> texts;
    if (!unpackTexts(packed, lens, count, texts)) return -1;
    return emit(memoryExtractJson(texts, limit), out, outCap, outLen);
}
int amore_memory_worldbook_select(const uint8_t* query, size_t queryLen,
                                  const uint8_t* contentsPacked, const int32_t* contentLens,
                                  const uint8_t* keywordsPacked, const int32_t* keywordLens,
                                  const int32_t* keywordCounts, const uint8_t* flags,
                                  int32_t entryCount,
                                  uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(query, queryLen) || entryCount < 0) return -1;
    std::vector<std::string> contents, flatKeywords;
    if (!unpackTexts(contentsPacked, contentLens, entryCount, contents)) return -1;
    int64_t totalKeywords = 0;
    for (int32_t i = 0; i < entryCount; i++) {
        if (keywordCounts[i] < 0) return -1;
        totalKeywords += keywordCounts[i];
    }
    if (!unpackTexts(keywordsPacked, keywordLens, int32_t(totalKeywords),
                     flatKeywords))
        return -1;
    std::vector<std::vector<std::string>> keywords;
    size_t at = 0;
    for (int32_t i = 0; i < entryCount; i++) {
        std::vector<std::string> entry;
        for (int32_t k = 0; k < keywordCounts[i]; k++)
            entry.push_back(flatKeywords[at++]);
        keywords.push_back(entry);
    }
    std::vector<uint8_t> flagVec = byteVec(flags, size_t(entryCount));
    return emit(worldbookSelectJson(strOf(query, queryLen), contents, keywords,
                                    flagVec),
                out, outCap, outLen);
}
int amore_window_page(const uint8_t* in, size_t inLen, int64_t offset,
                      int64_t byteLimit,
                      uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen) || byteLimit < 0) return -1;
    return emit(windowPageJson(in, inLen, offset, byteLimit), out, outCap, outLen);
}
int amore_window_range(const int64_t* costs, int32_t count, int32_t mode,
                       int64_t anchor, int64_t rowLimit, int64_t textBudget,
                       uint8_t* out, size_t outCap, size_t* outLen) {
    if (count < 0 || (mode != 0 && mode != 1)) return -1;
    return emit(windowRangeJson(costs, count, mode, anchor, rowLimit, textBudget),
                out, outCap, outLen);
}
int amore_highlight_ranges(const uint8_t* in, size_t inLen,
                           const uint8_t* language, size_t languageLen,
                           uint8_t* out, size_t outCap, size_t* outLen) {
    if (!validUtf8(in, inLen) || !validUtf8(language, languageLen)) return -1;
    return emit(highlightRangesJson(strOf(in, inLen), strOf(language, languageLen)),
                out, outCap, outLen);
}

}  // extern "C"
