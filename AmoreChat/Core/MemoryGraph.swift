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
        // fix52：建图下沉 C++（amore_memory_graph_build）；失败回退原实现。
        if let core = AmoreCore.memoryGraphBuild(personaName: personaName,
                                                 sessions: sessions,
                                                 ledger: ledger ?? []) {
            return core
        }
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
        for item in ledger ?? [] { addMemory(item) }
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
        // fix52：统一 topics 下沉 C++（中文二元组+英文词）；失败回退原实现。
        if let core = AmoreCore.memoryTopics(text) { return core }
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

    /// 自包含 HTML 记忆关系图（案件关系图风格）：深色底、彩色圆节点内白字、
    /// 弧线箭头、边上黑底关系标签、左侧图例。力导向布局、拖节点、
    /// 点节点看详情（选中时只亮相连边）、搜索高亮、导出 PNG。
    /// 数据内嵌 JSON，离线可开，可分享发出去。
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
        <title>\(safeTitle) · 记忆关系图</title>
        <style>
        body{margin:0;font-family:-apple-system,'PingFang SC',sans-serif;background:#232b36;color:#f2f5f9;overflow:hidden}
        header{position:fixed;top:0;left:0;right:0;padding:10px 12px 8px;z-index:3;background:linear-gradient(rgba(35,43,54,.96),rgba(35,43,54,.72) 78%,transparent)}
        header h1{margin:0 0 8px;text-align:center;font-size:17px;font-weight:600;letter-spacing:.06em}
        header .row{display:flex;gap:8px;align-items:center}
        input{flex:1;min-width:0;padding:7px 12px;border:1px solid rgba(255,255,255,.22);border-radius:999px;font-size:14px;background:rgba(255,255,255,.08);color:#fff;outline:none}
        input::placeholder{color:rgba(255,255,255,.45)}
        button{padding:7px 12px;border:0;border-radius:999px;background:#1e88ff;color:#fff;font-size:14px;white-space:nowrap}
        #tip{position:fixed;left:12px;right:12px;bottom:12px;background:rgba(16,20,27,.94);border:1px solid rgba(255,255,255,.16);border-radius:14px;padding:10px 12px;font-size:14px;line-height:1.55;display:none;z-index:3;box-shadow:0 6px 24px rgba(0,0,0,.4)}
        #legend{position:fixed;left:14px;top:50%;transform:translateY(-50%);z-index:2;font-size:12px;color:rgba(255,255,255,.85);line-height:2;pointer-events:none;text-shadow:0 1px 4px rgba(0,0,0,.6)}
        .dot{display:inline-block;width:9px;height:9px;border-radius:50%;margin-right:7px;vertical-align:0}
        #hint{position:fixed;right:12px;bottom:12px;font-size:11px;color:rgba(255,255,255,.45);z-index:2}
        canvas{display:block;touch-action:none}
        </style></head><body>
        <header><h1>\(safeTitle) · 记忆关系图</h1><div class="row"><input id="q" placeholder="搜记忆/主题"><button id="png">导出图片</button></div></header>
        <div id="legend">
        <div><span class="dot" style="background:#ff9800"></span>人设</div>
        <div><span class="dot" style="background:#1e88ff"></span>我</div>
        <div><span class="dot" style="background:#c04df9"></span>记忆</div>
        <div><span class="dot" style="background:#22c55e"></span>主题</div>
        </div>
        <canvas id="c"></canvas><div id="tip"></div><div id="hint">拖动节点 · 点节点看详情</div>
        <script>
        const G=\(json);
        const palette=['#ff9800','#1e88ff','#22c55e','#c04df9','#ff3b30','#38bdf8','#f5c518','#fb7185'];
        function hash(s){let h=0;for(let i=0;i<s.length;i++)h=(h*31+s.charCodeAt(i))>>>0;return h}
        function colorFor(n){if(n.kind==='persona')return'#ff9800';if(n.kind==='user')return'#1e88ff';
          if(n.kind==='topic')return'#22c55e';return palette[hash(n.id)%palette.length]}
        const cv=document.getElementById('c'),ctx=cv.getContext('2d'),tip=document.getElementById('tip');
        let W=0,H=0;function resize(){W=cv.width=innerWidth*devicePixelRatio;H=cv.height=innerHeight*devicePixelRatio;cv.style.width=innerWidth+'px';cv.style.height=innerHeight+'px'}resize();addEventListener('resize',resize);
        const nodes=G.nodes.map((n,i)=>({...n,x:innerWidth/2+Math.cos(i*2.4)*(70+i*9),y:innerHeight/2+24+Math.sin(i*2.4)*(70+i*9),vx:0,vy:0,
          r:n.kind==='persona'||n.kind==='user'?36:n.kind==='topic'?25+Math.min(n.weight,9):29,color:colorFor(n)}));
        const byId=Object.fromEntries(nodes.map(n=>[n.id,n]));
        const edges=G.edges.filter(e=>byId[e.source]&&byId[e.target]);
        let drag=null,sel=null,query='';
        document.getElementById('q').addEventListener('input',e=>{query=e.target.value.trim()});
        function pos(e){return{x:e.clientX,y:e.clientY}}
        function pick(p){let best=null,bd=1e18;for(const n of nodes){const d=(n.x-p.x)**2+(n.y-p.y)**2;if(d<bd){bd=d;best=n}}
          return best&&bd<Math.pow(best.r+10,2)?best:null}
        cv.addEventListener('pointerdown',e=>{drag=pick(pos(e));sel=drag?drag.id:null;
          if(drag){tip.style.display='block';tip.textContent=drag.label+'：'+drag.detail}else tip.style.display='none'});
        addEventListener('pointermove',e=>{if(drag){const p=pos(e);drag.x=p.x;drag.y=p.y;drag.vx=drag.vy=0}});
        addEventListener('pointerup',()=>drag=null);
        document.getElementById('png').onclick=()=>{const a=document.createElement('a');a.download='memory-graph.png';a.href=cv.toDataURL('image/png');a.click()};
        function rr(x,y,w,h,r){ctx.beginPath();ctx.moveTo(x+r,y);ctx.arcTo(x+w,y,x+w,y+h,r);ctx.arcTo(x+w,y+h,x,y+h,r);ctx.arcTo(x,y+h,x,y,r);ctx.arcTo(x,y,x+w,y,r);ctx.closePath()}
        function wrapInside(label,r){const per=4,max=per*3;let s=label.replace(/\\s+/g,'');
          if(s.length>max)s=s.slice(0,max-1)+'…';const lines=[];
          for(let i=0;i<s.length;i+=per)lines.push(s.slice(i,i+per));return lines}
        function drawEdge(e){
          const a=byId[e.source],b=byId[e.target];
          const dx=b.x-a.x,dy=b.y-a.y,d=Math.hypot(dx,dy)||1,ux=dx/d,uy=dy/d;
          const bend=Math.min(52,d*0.2)*((hash(e.source+'|'+e.target)%2)?1:-1);
          const cx=(a.x+b.x)/2-uy*bend,cy=(a.y+b.y)/2+ux*bend;
          const sx=a.x+ux*a.r,sy=a.y+uy*a.r,ex=b.x-ux*(b.r+3),ey=b.y-uy*(b.r+3);
          const hot=!sel||e.source===sel||e.target===sel;
          ctx.globalAlpha=hot?1:0.14;
          ctx.strokeStyle='rgba(205,216,228,.62)';ctx.lineWidth=Math.min(0.9+e.weight*0.28,2);
          ctx.beginPath();ctx.moveTo(sx,sy);ctx.quadraticCurveTo(cx,cy,ex,ey);ctx.stroke();
          const ang=Math.atan2(ey-cy,ex-cx),ah=9;
          ctx.fillStyle='rgba(225,233,242,.9)';ctx.beginPath();ctx.moveTo(ex,ey);
          ctx.lineTo(ex-ah*Math.cos(ang-0.42),ey-ah*Math.sin(ang-0.42));
          ctx.lineTo(ex-ah*Math.cos(ang+0.42),ey-ah*Math.sin(ang+0.42));ctx.closePath();ctx.fill();
          if(e.label&&(hot||edges.length<=70)){
            const mx=0.25*sx+0.5*cx+0.25*ex,my=0.25*sy+0.5*cy+0.25*ey;
            let ta=Math.atan2(ey-sy,ex-sx);if(ta>Math.PI/2)ta-=Math.PI;if(ta<-Math.PI/2)ta+=Math.PI;
            ctx.save();ctx.translate(mx,my);ctx.rotate(ta);
            ctx.font='10px sans-serif';const tw=ctx.measureText(e.label).width;
            ctx.fillStyle='rgba(8,10,14,.8)';rr(-tw/2-5,-8,tw+10,16,3);ctx.fill();
            ctx.fillStyle='rgba(255,255,255,.92)';ctx.textAlign='center';ctx.textBaseline='middle';
            ctx.fillText(e.label,0,0.5);ctx.restore();}
          ctx.globalAlpha=1;}
        function tick(){
          for(const n of nodes){if(n===drag)continue;
            let fx=(innerWidth/2-n.x)*0.0016,fy=(innerHeight/2+24-n.y)*0.0016;
            for(const m of nodes){if(m===n)continue;const dx=n.x-m.x,dy=n.y-m.y,d2=dx*dx+dy*dy+60;fx+=dx/d2*640;fy+=dy/d2*640}
            n.vx=(n.vx+fx)*0.82;n.vy=(n.vy+fy)*0.82;n.x+=n.vx;n.y+=n.vy;
            n.x=Math.max(42,Math.min(innerWidth-42,n.x));n.y=Math.max(112,Math.min(innerHeight-42,n.y));}
          for(const e of edges){const a=byId[e.source],b=byId[e.target];const dx=b.x-a.x,dy=b.y-a.y,d=Math.hypot(dx,dy)||1,f=(d-168)*0.0035;
            if(a!==drag){a.x+=dx/d*f;a.y+=dy/d*f} if(b!==drag){b.x-=dx/d*f;b.y-=dy/d*f}}
          ctx.setTransform(devicePixelRatio,0,0,devicePixelRatio,0,0);
          ctx.fillStyle='#232b36';ctx.fillRect(0,0,innerWidth,innerHeight);
          for(const e of edges)drawEdge(e);
          for(const n of nodes){const hit=!query||n.label.includes(query)||n.detail.includes(query);
            const dim=(query&&!hit)||(sel&&n.id!==sel&&!edges.some(e=>(e.source===sel&&e.target===n.id)||(e.target===sel&&e.source===n.id)));
            ctx.globalAlpha=dim?0.22:1;
            ctx.save();ctx.shadowColor=n.color;ctx.shadowBlur=18;
            ctx.fillStyle=n.color;ctx.beginPath();ctx.arc(n.x,n.y,n.r,0,7);ctx.fill();ctx.restore();
            if(n.id===sel){ctx.lineWidth=2;ctx.strokeStyle='rgba(255,255,255,.9)';ctx.beginPath();ctx.arc(n.x,n.y,n.r+3,0,7);ctx.stroke()}
            const lines=wrapInside(n.label,n.r);
            ctx.fillStyle='#fff';ctx.font='600 '+(n.r>=34?13:11.5)+'px sans-serif';
            ctx.textAlign='center';ctx.textBaseline='middle';
            ctx.shadowColor='rgba(0,0,0,.35)';ctx.shadowBlur=3;
            lines.forEach((line,i)=>ctx.fillText(line,n.x,n.y+(i-(lines.length-1)/2)*14));
            ctx.shadowBlur=0;ctx.globalAlpha=1;}
          requestAnimationFrame(tick);}
        tick();
        </script></body></html>
        """
    }
}
