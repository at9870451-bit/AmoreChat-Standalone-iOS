import Foundation

/// 记忆网：把本机关键记忆条 + 近期对话里的高频主题织成节点/关系图。
/// 只在本机规则提取，不请求服务器；图可视化走自包含 HTML（WebView），
/// 聊天时只把与当前话题相关的子图以紧凑文本随内置提示词发送。
struct MemoryGraph: Codable, Sendable, Equatable {
    struct Node: Codable, Sendable, Equatable, Identifiable {
        var id: String
        var label: String
        /// persona / user / memory / topic
        var kind: String
        var weight: Int
        var detail: String
    }
    struct Edge: Codable, Sendable, Equatable {
        var source: String
        var target: String
        var label: String
        var weight: Int
    }
    var nodes: [Node] = []
    var edges: [Edge] = []
    var isEmpty: Bool { nodes.count <= 2 }
}

enum MemoryGraphBuilder {
    private static let stopwords: Set<String> = [
        "我们", "你们", "他们", "这个", "那个", "什么", "怎么", "可以", "不是", "没有",
        "就是", "还是", "已经", "一个", "一下", "现在", "今天", "明天", "昨天", "真的",
        "觉得", "知道", "因为", "所以", "但是", "如果", "然后", "还有", "这样", "那样",
        "自己", "时候", "事情", "东西", "的话", "的话", "嗯嗯", "哈哈", "好的", "好吧",
        "the", "and", "you", "that", "with", "for", "this", "have", "are", "was",
    ]
    private static let memoryKeywords = [
        "答应", "承诺", "保证", "说好了", "约定", "欠", "借", "还你", "还我", "帮过",
        "救", "坑", "放鸽子", "爽约", "叫我", "称呼", "以后叫", "选择", "选了", "决定",
        "不要了", "分手", "原谅", "对不起", "谢谢你", "生日", "过敏", "害怕", "讨厌",
        "喜欢", "不喜欢", "住在", "工作", "名字叫", "我叫", "计划", "打算", "以后",
        "永远", "记住", "别忘", "重要", "秘密", "家人", "朋友", "猫", "狗",
    ]

    /// 构建记忆网。扫描有上限（最近 12 个会话、每会话最近 80 条），
    /// 避免长历史拖慢每轮注入。
    static func build(personaName: String, sessions: [ChatSession],
                      ledger: [String]? = nil) -> MemoryGraph {
        let personaLabel = personaName.trimmingCharacters(in: .whitespacesAndNewlines)
        var graph = MemoryGraph()
        graph.nodes.append(.init(id: "persona", label: personaLabel.isEmpty ? "TA" : personaLabel,
                                 kind: "persona", weight: 10, detail: "当前人设"))
        graph.nodes.append(.init(id: "user", label: "我", kind: "user", weight: 10, detail: "主人"))
        graph.edges.append(.init(source: "persona", target: "user", label: "陪伴", weight: 5))

        // 记忆条：关键账本优先，再从近期对话补规则命中的句子，去重上限 40。
        var memories: [String] = []
        var seen = Set<String>()
        func addMemory(_ raw: String) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count >= 4, memories.count < 40 else { return }
            let key = text.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
            guard seen.insert(key).inserted else { return }
            memories.append(String(text.prefix(90)))
        }
        for item in ledger ?? PersonaEngine.storedLedger() { addMemory(item) }
        var topicCounts: [String: Int] = [:]
        var scannedTexts: [String] = []
        for session in sessions.prefix(12) {
            for message in session.messages.suffix(80).reversed() {
                guard message.role == .user || message.role == .assistant else { continue }
                let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text.count <= 4_000 else { continue }
                scannedTexts.append(text)
                for sentence in text.components(separatedBy: CharacterSet(charactersIn: "。！？!?\n")) {
                    let line = sentence.trimmingCharacters(in: .whitespaces)
                    guard line.count >= 4, line.count <= 90,
                          memoryKeywords.contains(where: { line.contains($0) }) else { continue }
                    addMemory(line)
                }
                for topic in topics(in: text) { topicCounts[topic, default: 0] += 1 }
            }
        }
        for memory in memories {
            for topic in topics(in: memory) { topicCounts[topic, default: 0] += 2 }
        }
        let topTopics = topicCounts
            .filter { $0.value >= 2 }
            .sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(24)
        let topicIDs = Dictionary(uniqueKeysWithValues: topTopics.enumerated().map {
            ($0.element.key, "topic-\($0.offset)")
        })
        for (index, memory) in memories.enumerated() {
            let id = "memory-\(index)"
            graph.nodes.append(.init(id: id, label: String(memory.prefix(22)),
                                     kind: "memory", weight: 4, detail: memory))
            graph.edges.append(.init(source: "persona", target: id, label: "记得", weight: 3))
            graph.edges.append(.init(source: "user", target: id, label: "经历", weight: 2))
            for topic in topics(in: memory) {
                if let topicID = topicIDs[topic] {
                    graph.edges.append(.init(source: id, target: topicID, label: "提到", weight: 2))
                }
            }
        }
        for topic in topTopics {
            guard let id = topicIDs[topic.key] else { continue }
            graph.nodes.append(.init(id: id, label: topic.key, kind: "topic",
                                     weight: min(3 + topic.value, 9),
                                     detail: "近期对话出现 \(topic.value) 次"))
        }
        // 主题共现：同一条记忆/消息里一起出现 >=2 次连边，关系才有意义。
        var pairCounts: [String: Int] = [:]
        for text in memories + scannedTexts.prefix(120) {
            let present = Array(Set(topics(in: text).compactMap { topicIDs[$0] })).sorted()
            for i in present.indices {
                for j in present.indices where j > i {
                    pairCounts["\(present[i])|\(present[j])", default: 0] += 1
                }
            }
        }
        for (pair, count) in pairCounts where count >= 2 {
            let parts = pair.split(separator: "|").map(String.init)
            guard parts.count == 2 else { continue }
            graph.edges.append(.init(source: parts[0], target: parts[1],
                                     label: "常一起出现", weight: min(count, 6)))
        }
        return graph
    }

    /// 主题词：中文二元组 + 英文词，过滤停用词。供建图与相关性排序共用。
    static func topics(in text: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let chars = Array(text.lowercased())
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if ("一"..."鿿").contains(c) {
                if i + 1 < chars.count, ("一"..."鿿").contains(chars[i + 1]) {
                    let word = String(chars[i...(i + 1)])
                    if !stopwords.contains(word), seen.insert(word).inserted { result.append(word) }
                }
                i += 1
            } else if c.isLetter || c.isNumber {
                var j = i
                while j < chars.count, chars[j].isLetter || chars[j].isNumber { j += 1 }
                let word = String(chars[i..<j])
                if word.count >= 3, !stopwords.contains(word), seen.insert(word).inserted {
                    result.append(word)
                }
                i = j
            } else { i += 1 }
        }
        return result
    }

    /// 内置提示词用：只发送与当前话题相关的子图（节点+关系紧凑行），
    /// 不整图塞入，省 token；明确要求模型按图回忆、不编造图外旧事。
    static func promptText(graph: MemoryGraph, query: String) -> String? {
        guard !graph.isEmpty else { return nil }
        let queryTopics = Set(topics(in: query))
        func relevance(_ node: MemoryGraph.Node) -> Int {
            var score = node.weight
            if queryTopics.contains(node.label) { score += 20 }
            if queryTopics.contains(where: { node.detail.contains($0) }) { score += 8 }
            if node.kind == "persona" || node.kind == "user" { score += 5 }
            return score
        }
        let picked = graph.nodes.sorted { relevance($0) > relevance($1) }.prefix(18)
        let pickedIDs = Set(picked.map(\.id))
        let labelByID = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0.label) })
        var lines = ["【记忆网（本机节点关系图，与当前话题相关的部分）】",
                     "按下面的关系回忆旧事：节点是人/记忆/主题，箭头是关系；只用图里有的细节翻旧账，图里没有的不要编。"]
        for node in picked where node.kind == "memory" {
            lines.append("- 记忆：\(node.detail)")
        }
        let edges = graph.edges
            .filter { pickedIDs.contains($0.source) && pickedIDs.contains($0.target) }
            .sorted { $0.weight > $1.weight }.prefix(24)
        for edge in edges {
            guard let a = labelByID[edge.source], let b = labelByID[edge.target] else { continue }
            lines.append("- \(a) —\(edge.label)→ \(b)")
        }
        let text = lines.joined(separator: "\n")
        return text.count > 1_600 ? String(text.prefix(1_600)) : text
    }

    /// 自包含 HTML 记忆网图：力导向布局、拖节点、点节点看详情、搜索高亮、
    /// 导出 PNG。数据内嵌 JSON，离线可开，可分享发出去。
    static func html(graph: MemoryGraph, title: String) -> String {
        let data = (try? JSONEncoder().encode(graph)) ?? Data("{}".utf8)
        let json = (String(data: data, encoding: .utf8) ?? "{}")
            .replacingOccurrences(of: "</", with: "<\\/")
        let safeTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
        <title>\(safeTitle) · 记忆网</title>
        <style>
        body{margin:0;font-family:-apple-system,'PingFang SC',sans-serif;background:#fff7fa;color:#3a2b33;overflow:hidden}
        header{position:fixed;top:0;left:0;right:0;padding:10px 12px;display:flex;gap:8px;align-items:center;background:rgba(255,247,250,.92);z-index:2}
        header b{font-size:16px;white-space:nowrap} input{flex:1;min-width:0;padding:7px 10px;border:1px solid #f3c6d8;border-radius:999px;font-size:14px}
        button{padding:7px 12px;border:0;border-radius:999px;background:#ff7aa8;color:#fff;font-size:14px;white-space:nowrap}
        #tip{position:fixed;left:12px;right:12px;bottom:12px;background:#fff;border:1px solid #f3c6d8;border-radius:14px;padding:10px 12px;font-size:14px;display:none;z-index:2;box-shadow:0 4px 18px rgba(255,122,168,.18)}
        #legend{position:fixed;top:52px;left:12px;font-size:12px;color:#8a6b78;z-index:2}
        canvas{display:block;touch-action:none}
        </style></head><body>
        <header><b>\(safeTitle) · 记忆网</b><input id="q" placeholder="搜记忆/主题"><button id="png">导出图片</button></header>
        <div id="legend">粉=人设 蓝=我 紫=记忆 橙=主题 · 拖动节点 · 点节点看详情</div>
        <canvas id="c"></canvas><div id="tip"></div>
        <script>
        const G=\(json);
        const colors={persona:'#ff7aa8',user:'#5aa7ff',memory:'#9b7bff',topic:'#ffb020'};
        const cv=document.getElementById('c'),ctx=cv.getContext('2d'),tip=document.getElementById('tip');
        let W=0,H=0;function resize(){W=cv.width=innerWidth*devicePixelRatio;H=cv.height=innerHeight*devicePixelRatio;cv.style.width=innerWidth+'px';cv.style.height=innerHeight+'px'}resize();addEventListener('resize',resize);
        const nodes=G.nodes.map((n,i)=>({...n,x:innerWidth/2+Math.cos(i*2.4)*(60+i*7),y:innerHeight/2+Math.sin(i*2.4)*(60+i*7),vx:0,vy:0,r:9+n.weight*1.6}));
        const byId=Object.fromEntries(nodes.map(n=>[n.id,n]));
        const edges=G.edges.filter(e=>byId[e.source]&&byId[e.target]);
        let drag=null,query='';
        document.getElementById('q').addEventListener('input',e=>{query=e.target.value.trim()});
        function pos(e){const t=e.touches?e.touches[0]:e;return{x:t.clientX,y:t.clientY}}
        function pick(p){return nodes.find(n=>Math.hypot(n.x-p.x,n.y-p.y)<n.r+8)}
        cv.addEventListener('pointerdown',e=>{drag=pick(pos(e));if(drag){tip.style.display='block';tip.textContent=drag.label+'：'+drag.detail}});
        addEventListener('pointermove',e=>{if(drag){const p=pos(e);drag.x=p.x;drag.y=p.y;drag.vx=drag.vy=0}});
        addEventListener('pointerup',()=>drag=null);
        document.getElementById('png').onclick=()=>{const a=document.createElement('a');a.download='memory-graph.png';a.href=cv.toDataURL('image/png');a.click()};
        function tick(){
          for(const n of nodes){if(n===drag)continue;
            let fx=(innerWidth/2-n.x)*0.002,fy=(innerHeight/2-n.y)*0.002;
            for(const m of nodes){if(m===n)continue;const dx=n.x-m.x,dy=n.y-m.y,d2=dx*dx+dy*dy+40;fx+=dx/d2*260;fy+=dy/d2*260}
            n.vx=(n.vx+fx)*0.82;n.vy=(n.vy+fy)*0.82;n.x+=n.vx;n.y+=n.vy;
            n.x=Math.max(30,Math.min(innerWidth-30,n.x));n.y=Math.max(80,Math.min(innerHeight-30,n.y));}
          for(const e of edges){const a=byId[e.source],b=byId[e.target];const dx=b.x-a.x,dy=b.y-a.y,d=Math.hypot(dx,dy)||1,f=(d-130)*0.004;
            if(a!==drag){a.x+=dx/d*f;a.y+=dy/d*f} if(b!==drag){b.x-=dx/d*f;b.y-=dy/d*f}}
          ctx.setTransform(devicePixelRatio,0,0,devicePixelRatio,0,0);
          ctx.fillStyle='#fff7fa';ctx.fillRect(0,0,innerWidth,innerHeight);
          ctx.font='11px sans-serif';
          for(const e of edges){const a=byId[e.source],b=byId[e.target];
            ctx.strokeStyle='rgba(180,130,155,.45)';ctx.lineWidth=Math.min(e.weight,4);
            ctx.beginPath();ctx.moveTo(a.x,a.y);ctx.lineTo(b.x,b.y);ctx.stroke();
            ctx.fillStyle='#a07c8d';ctx.fillText(e.label,(a.x+b.x)/2+3,(a.y+b.y)/2-3);}
          for(const n of nodes){const hit=!query||n.label.includes(query)||n.detail.includes(query);
            ctx.globalAlpha=hit?1:0.25;ctx.fillStyle=colors[n.kind]||'#999';
            ctx.beginPath();ctx.arc(n.x,n.y,n.r,0,7);ctx.fill();
            ctx.fillStyle='#3a2b33';ctx.font=(n.kind==='memory'?'11px':'13px')+' sans-serif';
            ctx.textAlign='center';ctx.fillText(n.label,n.x,n.y+n.r+14);ctx.globalAlpha=1;}
          requestAnimationFrame(tick);}
        tick();
        </script></body></html>
        """
    }
}
