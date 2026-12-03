import Foundation

// Word-level transcript written by the PipTranscribe helper.
struct TWord: Codable { var w: String; var s: Double; var e: Double; var who: String }
struct TFile: Codable { var engine: String; var duration: Double; var words: [TWord]; var names: [String: String]? }   // names: "Speaker 2" -> "Dan"
struct Turn { var who: String; var label: String; var start: Double; var text: String }

enum Transcript {
    /// Name shown for a speaker: the rename if the rep set one, otherwise the detected label.
    static func label(_ who: String, _ f: TFile) -> String {
        let n = f.names?[who]?.trimmingCharacters(in: .whitespaces) ?? ""
        return n.isEmpty ? who : n
    }

    /// Speakers in order of first appearance ("You", "Speaker 1", ...).
    static func speakers(_ f: TFile) -> [String] {
        var seen: [String] = []
        for w in f.words where !seen.contains(w.who) { seen.append(w.who) }
        return seen
    }

    private static func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    /// 0...1 similarity of two short words (1 = same).
    private static func similarity(_ a: String, _ b: String) -> Double {
        let x = Array(norm(a)), y = Array(norm(b))
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 1 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// Tidies a raw transcript for reading. The raw file is not changed.
    ///  1. Words stretched over silence (a 12 s "from.") are shortened to a believable length.
    ///  2. Echo: when the call audio leaks into the mic, the same speech shows up under "You" and under "Them" at the same moment.
    ///     A "You" word that matches an overlapping "Them" word is the echo, so it is dropped.
    ///  3. A one- or two-word flip to another speaker between two stretches of the same speaker is folded back in.
    static func cleaned(_ f: TFile) -> TFile {
        var w = f.words.sorted { $0.s < $1.s }
        for i in w.indices {
            let maxD = 0.35 + 0.07 * Double(w[i].w.count)
            if w[i].e - w[i].s > maxD { w[i].e = w[i].s + maxD }
        }
        let others = w.filter { $0.who != "You" }
        w = w.filter { m in
            guard m.who == "You" else { return true }
            return !others.contains { o in o.s < m.e + 0.6 && o.e > m.s - 0.6 && similarity(o.w, m.w) >= 0.6 }
        }
        // fold short flips: A A [B] A A  ->  A A A A A  (up to 2 words, under 1.2 s)
        var i = 0
        while i < w.count {
            var j = i
            while j < w.count && w[j].who == w[i].who { j += 1 }
            if i > 0, j < w.count, j - i <= 2, w[j - 1].e - w[i].s < 1.2, w[i - 1].who == w[j].who {
                for k in i..<j { w[k].who = w[i - 1].who }
            }
            i = j
        }
        var out = f; out.words = w; return out
    }

    /// Merge consecutive words from the same speaker into turns (a pause of 2s+ starts a new turn).
    static func turns(_ f: TFile) -> [Turn] {
        var out: [Turn] = []
        var lastEnd = 0.0
        for w in f.words {
            if let last = out.last, last.who == w.who, w.s - lastEnd < 2.0 {
                out[out.count - 1].text += " " + w.w
            } else {
                out.append(Turn(who: w.who, label: label(w.who, f), start: w.s, text: w.w))
            }
            lastEnd = w.e
        }
        return out
    }

    static func stamp(_ t: Double) -> String {
        let s = max(0, Int(t))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }

    /// Plain-text transcript: "[00:12] You: ..." per turn.
    static func text(_ f: TFile, title: String) -> String {
        "\(title)\n\n" + turns(f).map { "[\(stamp($0.start))] \($0.label): \($0.text)" }.joined(separator: "\n\n") + "\n"
    }

    /// Pip, inline, for the page header.
    private static let birdSVG = """
    <svg viewBox="0 0 100 100" aria-hidden="true"><defs><linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#55BC80"/><stop offset="1" stop-color="#2B7A4F"/></linearGradient><linearGradient id="bw" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#2F8A58"/><stop offset="1" stop-color="#1B5B3A"/></linearGradient></defs><g stroke="#F2A63B" stroke-width="2.6" stroke-linecap="round" fill="none"><path d="M43 83v6M40.5 89.5h5M57 83v6M54.5 89.5h5"/></g><g fill="#2B7A4F"><ellipse cx="50" cy="24" rx="3.4" ry="8.5"/><ellipse cx="43.5" cy="26.5" rx="3.2" ry="7.5" transform="rotate(-28 43.5 26.5)"/><ellipse cx="56.5" cy="26.5" rx="3.2" ry="7.5" transform="rotate(28 56.5 26.5)"/></g><ellipse cx="21" cy="58" rx="8" ry="15" fill="url(#bw)" transform="rotate(14 21 58)"/><ellipse cx="79" cy="58" rx="8" ry="15" fill="url(#bw)" transform="rotate(-14 79 58)"/><ellipse cx="50" cy="55" rx="31" ry="29" fill="url(#bg)"/><ellipse cx="50" cy="66" rx="19" ry="15" fill="#DDF0E1"/><ellipse cx="30.5" cy="58" rx="5.2" ry="3.3" fill="#F7A1A8"/><ellipse cx="69.5" cy="58" rx="5.2" ry="3.3" fill="#F7A1A8"/><circle cx="39" cy="49" r="6.4" fill="#16201A"/><circle cx="61" cy="49" r="6.4" fill="#16201A"/><circle cx="41.2" cy="46.6" r="2.4" fill="#fff"/><circle cx="63.2" cy="46.6" r="2.4" fill="#fff"/><path d="M45.8 56Q50 53.8 54.2 56Q53.4 61.6 50 63Q46.6 61.6 45.8 56Z" fill="#F2A63B"/></svg>
    """

    /// Self-contained replay page: video + searchable transcript + basic chapters. Only the video (and a web font) load from outside.
    static func html(title: String, subtitle: String, transcript: TFile?, videoURL: String, expires: String? = nil, notes: Notes? = nil) -> String {
        let notesBlock = notes.map { $0.html(attendees: transcript.map { t in speakers(t).map { label($0, t) } } ?? []) } ?? ""
        var json = "null"
        if let transcript, let d = try? JSONEncoder().encode(transcript), let s = String(data: d, encoding: .utf8) {
            json = s.replacingOccurrences(of: "</", with: "<\\/")   // can't close the <script> early
        }
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let expiryChip = expires.map { "<span class=\"exp\">\(esc($0))</span>" } ?? ""
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(esc(title)) · Pip</title>
        <link rel="preconnect" href="https://fonts.googleapis.com"><link href="https://fonts.googleapis.com/css2?family=Geist:wght@400;500;600;700&family=Geist+Mono:wght@400;500&display=swap" rel="stylesheet">
        <style>
        :root{--bg:#F8F7F1;--card:#FDFDF9;--line:#DEDCCD;--ink:#16201A;--soft:#596257;--green:#2B7A4F;--deep:#174A31;--tint:#E1EEE4;--tint2:#CFE3D5}
        *{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--ink);font:15px/1.5 "Geist",-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;-webkit-font-smoothing:antialiased}
        header{display:flex;gap:14px;align-items:center;padding:18px 40px;border-bottom:1px solid #E1DFD0}
        .logo{width:34px;height:34px;border-radius:10px;background:linear-gradient(#FDFDF9,#E8E4D0);display:grid;place-items:center;box-shadow:0 1px 2px rgba(40,50,30,.2),inset 0 0 0 1px rgba(255,255,255,.7)}.logo svg{width:30px;height:30px}
        .brand{font-size:17px;font-weight:650;letter-spacing:-.35px}.sp{flex:1}
        .exp{display:inline-flex;align-items:center;height:28px;padding:0 12px;border-radius:999px;background:#F4E8CF;color:#8A5A0C;font-size:12.5px;font-weight:600}
        main{display:flex;flex-wrap:wrap;gap:32px;padding:32px 40px 28px;align-items:flex-start;max-width:1440px;margin:0 auto}
        .player{flex:1 1 640px;min-width:0}h1{margin:0;font-size:30px;font-weight:650;letter-spacing:-1px;line-height:1.15}.sub{margin-top:8px;font-size:14px;color:var(--soft)}
        video{width:100%;aspect-ratio:16/10;margin-top:22px;border-radius:18px;background:#16201A;box-shadow:0 2px 4px rgba(40,50,30,.12),0 26px 56px rgba(23,40,30,.26)}
        #chapters{display:flex;gap:8px;flex-wrap:wrap;margin-top:20px}
        .ch{display:flex;align-items:center;gap:10px;padding:0 14px;height:38px;border-radius:999px;border:0;background:var(--card);box-shadow:inset 0 0 0 1px var(--line);font:500 13px "Geist",sans-serif;color:var(--ink);cursor:pointer;white-space:nowrap}
        .ch:hover{background:var(--tint)}.ch b{font:500 12px "Geist Mono",ui-monospace,monospace;color:var(--soft)}
        .tx{flex:1 1 400px;min-width:300px;max-width:560px;border-radius:18px;background:var(--card);box-shadow:inset 0 0 0 1px var(--line),0 10px 30px rgba(60,55,30,.07);display:flex;flex-direction:column;overflow:hidden;height:640px;max-height:80vh}
        .bar{display:flex;align-items:center;gap:12px;padding:16px 16px 12px}
        #q{flex:1;height:38px;padding:0 12px;border:0;border-radius:10px;background:var(--bg);box-shadow:inset 0 0 0 1px var(--line);font:14px "Geist",sans-serif;color:var(--ink)}
        #q:focus{outline:2px solid var(--green)}
        .legend{display:flex}.legend .av{box-shadow:0 0 0 2px var(--card);margin-left:-6px}.legend .av:first-child{margin-left:0}
        #list{overflow:auto;padding:0 10px 10px;flex:1}
        .t{display:flex;gap:14px;padding:13px 14px;border-radius:12px}.t.on{background:var(--tint)}
        .av{width:28px;height:28px;border-radius:50%;display:grid;place-items:center;font-size:10.5px;font-weight:700;flex:none}
        .who{font-size:13.5px;font-weight:650}.ts{border:0;background:none;color:var(--soft);cursor:pointer;font:12px "Geist Mono",ui-monospace,monospace;padding:0 0 0 6px}.ts:hover{color:var(--green)}
        .t p{margin:3px 0 0;font-size:15px;line-height:1.55;max-width:58ch}mark{background:var(--tint2);color:inherit;border-radius:3px;padding:0 2px}
        .notes{max-width:1440px;margin:28px auto 0;padding:22px 40px;background:var(--card);border-radius:18px;box-shadow:inset 0 0 0 1px var(--line);width:calc(100% - 80px)}
        .nh{display:flex;align-items:baseline;gap:14px;flex-wrap:wrap}.nh h2{margin:0;font-size:19px;font-weight:650;letter-spacing:-.4px}.ai{font-size:12.5px;color:var(--soft)}
        .att{margin-top:8px;font-size:13.5px;color:var(--soft)}.sum{margin:12px 0 0;font-size:15.5px;line-height:1.6;max-width:80ch}
        .cols{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:22px;margin-top:16px}.cols h3{margin:0 0 6px;font-size:12.5px;font-weight:650;color:var(--soft);text-transform:uppercase;letter-spacing:.4px}
        .cols ul{margin:0 0 10px;padding-left:18px}.cols li{margin:3px 0;font-size:14.5px}.cols .who{font-size:14px;font-weight:650;margin-top:6px}
        @media (max-width:720px){.notes{width:calc(100% - 36px);padding:18px}}
        .none{color:var(--soft);padding:14px}footer{color:var(--soft);font-size:12.5px;text-align:center;padding:18px 40px 26px}
        @media (max-width:720px){header,main{padding-left:18px;padding-right:18px}.tx{height:520px}}
        </style></head><body>
        <header><div class="logo">\(birdSVG)</div><span class="brand">Pip</span><span class="sp"></span>\(expiryChip)</header>
        \(notesBlock)
        <main><section class="player"><h1>\(esc(title))</h1><div class="sub">\(esc(subtitle))</div>
        <video id="v" controls preload="metadata" src="\(esc(videoURL))"></video><div id="chapters"></div></section>
        <section class="tx" id="tx"><div class="bar"><input id="q" placeholder="Search what was said" aria-label="Search what was said"><div class="legend" id="legend"></div></div><div id="list"></div></section></main>
        <footer>Recorded and transcribed on the sender's Mac. No bots joined this call.</footer>
        <script id="data" type="application/json">\(json)</script>
        <script>
        const T=JSON.parse(document.getElementById('data').textContent),v=document.getElementById('v'),list=document.getElementById('list');
        const fmt=t=>{t=Math.max(0,Math.floor(t));const h=Math.floor(t/3600),m=Math.floor(t%3600/60),s=t%60,p=n=>String(n).padStart(2,'0');return h?h+':'+p(m)+':'+p(s):p(m)+':'+p(s)};
        function seek(t){v.currentTime=t;v.play()}
        if(!T||!T.words||!T.words.length){document.getElementById('tx').innerHTML='<div class="none">No transcript for this recording.</div>'}
        else{
          const nm=T.names||{},order=[...new Set(T.words.map(w=>w.who))].filter(x=>x!=='You');
          const pal=[['#E1E8F2','#3B5F8F'],['#F2E1D9','#9A4E34'],['#EBE2F0','#6B4A7A']];
          const col=who=>who==='You'?['#2B7A4F','#fff']:pal[order.indexOf(who)%pal.length];
          const label=who=>nm[who]||who, ini=who=>label(who).split(' ').slice(0,2).map(s=>s[0]).join('').toUpperCase();
          const mkav=who=>{const a=document.createElement('div');a.className='av';a.textContent=ini(who);const c=col(who);a.style.background=c[0];a.style.color=c[1];return a};
          [...new Set(T.words.map(w=>w.who))].forEach(w=>document.getElementById('legend').append(mkav(w)));
          const turns=[];let lastEnd=0;
          for(const w of T.words){const l=turns[turns.length-1];if(l&&l.who===w.who&&w.s-lastEnd<2){l.text+=' '+w.w}else{turns.push({who:w.who,start:w.s,text:w.w})}lastEnd=w.e}
          const els=turns.map(t=>{const d=document.createElement('div');d.className='t';
            const body=document.createElement('div');const head=document.createElement('div');
            const n=document.createElement('span');n.className='who';n.textContent=label(t.who);
            const b=document.createElement('button');b.className='ts';b.textContent=fmt(t.start);b.onclick=()=>seek(t.start);
            const p=document.createElement('p');p.textContent=t.text;head.append(n,b);body.append(head,p);d.append(mkav(t.who),body);list.append(d);return d});
          document.getElementById('q').oninput=e=>{const q=e.target.value.toLowerCase();els.forEach((d,i)=>d.style.display=!q||turns[i].text.toLowerCase().includes(q)?'':'none')};
          let cur=-1;v.ontimeupdate=()=>{let i=turns.findIndex((t,k)=>t.start<=v.currentTime&&(k===turns.length-1||turns[k+1].start>v.currentTime));
            if(i!==cur){if(cur>=0)els[cur].classList.remove('on');if(i>=0){els[i].classList.add('on');els[i].scrollIntoView({block:'nearest',behavior:'smooth'})}cur=i}};
          // basic chapters: a new one roughly every 3+ minutes at the next pause, labelled with the first words spoken
          let start=-1e9;const ch=document.getElementById('chapters');
          turns.forEach((t,i)=>{const gap=i?t.start-(turns[i-1].start):99;if(t.start-start>=180&&(gap>=3||t.start-start>=300)||start<0){start=t.start;
            const b=document.createElement('button');b.className='ch';const s1=document.createElement('b');s1.textContent=fmt(t.start);
            b.append(s1,document.createTextNode(t.text.split(' ').slice(0,6).join(' ')+'…'));b.onclick=()=>seek(t.start);ch.append(b)}});
        }
        </script></body></html>
        """
    }
}
