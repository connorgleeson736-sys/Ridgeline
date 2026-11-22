import Foundation

/// The text of a DOC track page (doc.govt.nz, CC BY 4.0): its sections
/// ("Description", "Getting there", "Know before you go") as headings,
/// paragraphs, bullets and the photos in the text (with DOC's captions and
/// credits). Only DOC's text blocks are read. (DocPages.kt)
enum DocPages {
    static let SITE = "https://www.doc.govt.nz/"
    static func isUrl(_ url: String) -> Bool { url.hasPrefix(SITE) }

    enum Block: Equatable {
        case heading(String), paragraph(String), bullet(String)
        /// A photo in DOC's text, with its caption and credit (text).
        case image(url: String, text: String)
        var text: String {
            switch self { case .heading(let t), .paragraph(let t), .bullet(let t): return t; case .image(_, let t): return t }
        }
        var isImage: Bool { if case .image = self { return true }; return false }
        var isHeading: Bool { if case .heading = self { return true }; return false }
        var isParagraph: Bool { if case .paragraph = self { return true }; return false }
    }
    /// The words of [blocks] (photos' captions are not the walk's text).
    static func words(_ blocks: [Block]) -> [Block] { blocks.filter { !$0.isImage } }
    private static let image = JRegex("<img\\b[^>]*?\\bsrc\\s*=\\s*\"?([^\"\\s>]+)\"?[^>]*?(?:\\bwidth\\s*=\\s*\"?(\\d+))?[^>]*>", ignoreCase: true)
    private static let larger = JRegex("<a\\b[^>]*?\\bhref\\s*=\\s*\"?([^\"\\s>]+\\.(?:jpe?g|png|webp))\"?", ignoreCase: true)
    private static let seeLarger = JRegex("\\s*See larger\\s*\\([^)]*\\)\\s*", ignoreCase: true)
    struct Section: Equatable { let title: String; let blocks: [Block] }

    private static let item = JRegex("<doc-accordion-item\\b[^>]*\\bheader-text=\"([^\"]*)\"[^>]*>(.*?)</doc-accordion-item>", dotAll: true)
    private static let blockStart = JRegex("<div class=\"block\\s+")
    private static let element = JRegex("<(h[2-6]|p|li)\\b[^>]*>(.*?)</\\1>", ignoreCase: true, dotAll: true)
    private static let tag = JRegex("<[^>]+>")
    private static let space = JRegex("[ \\t\\r\\f\\u00a0]+")
    private static let introduction = JRegex("<doc-introduction-text\\b[^>]*>(.*?)</doc-introduction-text>", dotAll: true)
    /// The page's lead paragraph (huts have no other introduction in DOC's data).
    static func intro(_ html: String) -> String { introduction.find(html).map { text($0[1] ?? "") } ?? "" }
    /// A DOC page's own summary: name, introduction, photo, distance, time, difficulty and dog access.
    struct Overview: Equatable { let title: String, intro: String, image: String, distance: String, time: String, difficulty: String, dogs: String }
    private static func meta(_ html: String, _ property: String) -> String {
        JRegex("<meta\\s+property=\"\(NSRegularExpression.escapedPattern(for: property))\"\\s+content=\"([^\"]*)\"").find(html).flatMap { $0[1] }.map(decode)?.ktrim ?? ""
    }
    private static func category(_ html: String, _ name: String) -> String? {
        JRegex("category-name=\"\(NSRegularExpression.escapedPattern(for: name))\"[\\s\\S]*?<template #description>([\\s\\S]*?)</template>").find(html).flatMap { $0[1] }
    }
    static func overview(_ html: String) -> Overview {
        let difficulty = category(html, "Difficulty")
        let time = difficulty.flatMap { JRegex("<span>([\\s\\S]*?)</span>").find($0)?[1] }.map(text) ?? ""
        let level = difficulty.flatMap { JRegex("<a\\b[^>]*>([\\s\\S]*?)</a>").find($0)?[1] }.map(text)?.klines().first { !$0.isBlank }?.ktrim ?? ""
        let dogs = category(html, "DogsAllowed").map(text).map { s -> String in
            if let r = s.range(of: " Other pets") { return String(s[..<r.lowerBound]) }; return s
        }?.ktrim ?? ""
        let i = intro(html)
        return Overview(title: meta(html, "og:title"), intro: i.isBlank ? meta(html, "og:description") : i, image: meta(html, "og:image"),
                        distance: category(html, "DistanceType").map(text) ?? "", time: time, difficulty: level, dogs: dogs)
    }
    /// One leg of a walk as DOC describes it ("Young Hut to Siberia Hut",
    /// "Time: 6 to 8 hr", "Distance: 12 km") with its own text. [stops]: its places in order.
    struct Leg: Equatable {
        let from: String, to: String, title: String, time: String, km: Double?, blocks: [Block], stops: [String]
        init(_ from: String, _ to: String, _ title: String, _ time: String, _ km: Double?, _ blocks: [Block], _ stops: [String]? = nil) {
            self.from = from; self.to = to; self.title = title; self.time = time; self.km = km; self.blocks = blocks; self.stops = stops ?? [from, to]
        }
    }
    private static let legTo = JRegex("\\s+to\\s+", ignoreCase: true)
    private static let legDash = JRegex("\\s+[-–—]\\s+")
    private static let dayPrefix = JRegex("^(day|stage|section|part|leg)\\s*[0-9]+\\s*[:–—-]?\\s*", ignoreCase: true)
    private static let legTime = JRegex("Time:\\s*([^\\n]+?)\\s*(?=Distance:|\\n|$)", ignoreCase: true)
    private static let legDistance = JRegex("Distance:\\s*([^\\n]+)", ignoreCase: true)
    private static let km = JRegex("([0-9]+(?:[.,][0-9]+)?)\\s*km", ignoreCase: true)
    private static let notLeg = JRegex("^(side trip|campsites?|walking options|places to stay|understand|highlights|what to expect|description|getting there|from )", ignoreCase: true)
    private static func description(_ sections: [Section]) -> Section? { sections.first { $0.title.range(of: "description", options: .caseInsensitive) != nil } }
    /// The legs in DOC's description section, in the order DOC describes them:
    /// headings "A to B" or "A - B - C" followed by a time or distance.
    static func legs(_ sections: [Section]) -> [Leg] {
        guard let d = description(sections) else { return [] }
        var out: [Leg] = [], i = 0
        let b = d.blocks
        while i < b.count {
            let h = b[i]; i += 1
            guard case .heading(let ht) = h, !notLeg.containsMatchIn(ht) else { continue }
            // "Day 1 – Glade Wharf to Clinton Hut" (Milford Track): the day is not a place.
            let heading = dayPrefix.replace(ht, "")
            let stops = (legTo.containsMatchIn(heading) ? legTo.split(heading) : legDash.split(heading)).map { $0.ktrim }.filter { !$0.isEmpty }
            if stops.count < 2 { continue }
            var body: [Block] = []
            while i < b.count && !b[i].isHeading { body.append(b[i]); i += 1 }
            let facts = words(body).prefix(3).map { $0.text }.joined(separator: "\n")
            let time = legTime.find(facts)?[1]?.ktrim ?? ""
            // "Distance: 7 km to Cannibal Gorge Hut, 10 km to Ada Pass Hut": the last is to the leg's end.
            let source = legDistance.find(facts)?[1] ?? time
            let distance = km.findAll(source).last.flatMap { $0[1] }.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
            if time.isEmpty && distance == nil { continue }
            let kept = body.filter { blk in !((blk.text.lowercased().hasPrefix("time:") || blk.text.lowercased().hasPrefix("distance:")) && blk.text.utf16.count < 160) }
            out.append(Leg(stops.first!, stops.last!, heading, time, distance, kept, stops))
        }
        return out
    }
    /// A place DOC says the walk can start from, and the track it starts on, if named.
    struct Start: Equatable { let place: String; let track: String? }
    private static let startSentence = JRegex("^(?:(?:you|visitors|walkers|trampers) can |it can |this (?:track|walk) can )?(?:start|starting|begin|beginning)\\b|\\bcan be (?:started|begun|accessed)\\b|\\b(?:start|starting|begin|beginning) (?:at|from|on|outside)\\b", ignoreCase: true)
    private static let startVerb = JRegex("^.*?\\b(?:start(?:ed|ing)?|begin(?:ning|s)?|begun|accessed)\\b", ignoreCase: true)
    private static let onTrack = JRegex("\\bon the ((?:[A-ZĀĒĪŌŪ][\\p{L}'’/-]*\\s+)+?(?:Track|Walk|Walkway|Trail|Route|Circuit))\\b")
    private static let lead = JRegex("^(?:(?:either|at|from|outside|in|near|by|the|this|track|walk|trip|route|trail)\\s+)+", ignoreCase: true)
    private static let tail = JRegex("\\s*(?:,|\\(|\\s[-–—]\\s|\\b(?:to|along|in|on|at the|near|via|and|where|which|then|following|before|after|for)\\b).*$", ignoreCase: true)
    private static let sentenceSplit = JRegex("(?<=[.!?])\\s+")
    private static let orWord = JRegex("\\bor\\b")
    private static let eitherEnd = JRegex("\\beither (?:end|direction|way)\\b|\\bboth ends\\b", ignoreCase: true)
    private static let itemSplit = JRegex(",\\s*|\\s+or\\s+")
    private static let fromWord = JRegex("\\bfrom\\s+", ignoreCase: true)
    /// Places DOC's description says the walk starts from, when it gives a choice.
    /// Empty unless two or more are named.
    static func starts(_ sections: [Section]) -> [Start] {
        guard let d = description(sections) else { return [] }
        for b in d.blocks {
            guard case .paragraph(let p) = b else { continue }
            for sentence in sentenceSplit.split(p) {
                if !startSentence.containsMatchIn(sentence) || !orWord.containsMatchIn(sentence) { continue }
                if eitherEnd.containsMatchIn(sentence) { continue }
                let track = onTrack.find(sentence)?[1]?.ktrim
                var rest = startVerb.replace(sentence, "")
                if track != nil, let r = onTrack.ranges(rest).first { rest = (rest as NSString).replacingCharacters(in: r, with: "") }
                rest = rest.ktrim.trimEnd(["."])
                // "…, B or C, at the end of …": before the last "or" items are separated
                // by commas; after it, the item ends at the first comma.
                guard let last = orWord.ranges(rest).last else { continue }
                let ns = rest as NSString
                let items = itemSplit.split(ns.substring(to: last.location)) + [ns.substring(from: last.location + 2)]
                let places = items.map { raw -> String in
                    let x = raw.ktrim
                    let afterFrom = fromWord.ranges(x).last.map { (x as NSString).substring(from: $0.location + $0.length) } ?? x
                    return tail.replace(lead.replace(afterFrom, ""), "").ktrim
                }.filter { p in
                    guard let f = p.unicodeScalars.first else { return false }
                    return p.utf16.count < 60 && (f.properties.isUppercase || f.properties.generalCategory == .decimalNumber)
                }
                if places.count >= 2 {
                    var seen = Set<String>()
                    return places.filter { seen.insert($0).inserted }.map { Start(place: $0, track: track) }
                }
            }
        }
        return []
    }
    private static let anticlockwise = JRegex("\\b(?:anti-?\\s?clockwise|counter-?\\s?clockwise)\\b", ignoreCase: true)
    private static let clockwiseWord = JRegex("(?<![-\\w])clockwise\\b", ignoreCase: true)
    private static let said = JRegex("\\b(described|recommended|recommend|best|taking|take the)\\b", ignoreCase: true)
    /// The way DOC's description goes round a loop: true clockwise, false
    /// anticlockwise, null when it does not say (or names both without saying which).
    static func clockwise(_ sections: [Section]) -> Bool? {
        guard let d = description(sections) else { return nil }
        let sentences = words(d.blocks).flatMap { sentenceSplit.split($0.text) }
        func way(_ t: String) -> Bool? {
            let anti = anticlockwise.containsMatchIn(t), cw = clockwiseWord.containsMatchIn(anticlockwise.replace(t, ""))
            return anti && !cw ? false : (cw && !anti ? true : nil)
        }
        if let w = way(sentences.joined(separator: " ")) { return w }
        // Both named: the one DOC describes or recommends (the words after "described"…).
        for t in sentences { if let m = said.ranges(t).first, let w = way((t as NSString).substring(from: m.location)) { return w } }
        return nil
    }
    private static let brLines = JRegex("<br\\s*/?>", ignoreCase: true)
    static func parse(_ html: String) -> [Section] {
        var out: [Section] = []
        for m in item.findAll(html) {
            let title = text(m[1] ?? "")
            var blocks: [Block] = []
            // DOC's text blocks; a section written without them is read whole.
            let body = m[2] ?? ""
            var texts = blockStart.split(body).filter { $0.hasPrefix("textblock") }
            if texts.isEmpty { texts = [body] }
            for b in texts {
                for e in element.findAll(b) {
                    let inner = e[2] ?? ""
                    // A photo in the text: the photo, its caption and credit.
                    if let img = image.find(inner), (img[2].flatMap { Int($0) } ?? 400) >= 120 {
                        let src = (larger.find(inner)?[1] ?? img[1] ?? "").ktrim
                        let url = src.hasPrefix("/") ? SITE + String(src.dropFirst()) : src
                        let caption = text(inner).klines().map { seeLarger.replace($0, "").ktrim }.filter { !$0.isEmpty }.joined(separator: "\n")
                        if url.hasPrefix("https://") { blocks.append(.image(url: url, text: caption)) }
                        continue
                    }
                    let value = text(inner)
                    if value.isBlank { continue }
                    switch (e[1] ?? "").lowercased() {
                    case "p":
                        // A paragraph of "<br>&bull; …" lines is a list.
                        if value.klines().contains(where: { $0.drop(while: { $0.isWhitespace }).hasPrefix("•") }) {
                            for line in value.klines() where !line.isBlank {
                                let t = line.ktrim
                                blocks.append(t.hasPrefix("•") ? .bullet(String(t.dropFirst()).ktrim) : .paragraph(t))
                            }
                        } else { blocks.append(.paragraph(value)) }
                    case "li": blocks.append(.bullet(value))
                    default: blocks.append(.heading(value))
                    }
                }
            }
            if !title.isBlank && !blocks.isEmpty { out.append(Section(title: title, blocks: blocks)) }
        }
        return out
    }
    /// Inner HTML to plain text: line breaks kept, tags dropped, entities decoded.
    static func text(_ html: String) -> String {
        let broken = brLines.replace(html, "\n")
        return decode(tag.replace(broken, "")).klines().map { space.replace($0, " ").ktrim }.joined(separator: "\n").ktrim
    }
    /// Every HTML 4 named character reference, and "&apos;" and the macron vowels.
    private static let NAMED = "AElig:c6,Aacute:c1,Acirc:c2,Agrave:c0,Alpha:391,Aring:c5,Atilde:c3,Auml:c4,Beta:392,Ccedil:c7,Chi:3a7,Dagger:2021,Delta:394,ETH:d0,Eacute:c9,Ecirc:ca,Egrave:c8,Epsilon:395,Eta:397,Euml:cb,Gamma:393,Iacute:cd,Icirc:ce,Igrave:cc,Iota:399,Iuml:cf,Kappa:39a,Lambda:39b,Mu:39c,Ntilde:d1,Nu:39d,OElig:152,Oacute:d3,Ocirc:d4,Ograve:d2,Omega:3a9,Omicron:39f,Oslash:d8,Otilde:d5,Ouml:d6,Phi:3a6,Pi:3a0,Prime:2033,Psi:3a8,Rho:3a1,Scaron:160,Sigma:3a3,THORN:de,Tau:3a4,Theta:398,Uacute:da,Ucirc:db,Ugrave:d9,Upsilon:3a5,Uuml:dc,Xi:39e,Yacute:dd,Yuml:178,Zeta:396,aacute:e1,acirc:e2,acute:b4,aelig:e6,agrave:e0,alefsym:2135,alpha:3b1,amp:26,and:2227,ang:2220,aring:e5,asymp:2248,atilde:e3,auml:e4,bdquo:201e,beta:3b2,brvbar:a6,bull:2022,cap:2229,ccedil:e7,cedil:b8,cent:a2,chi:3c7,circ:2c6,clubs:2663,cong:2245,copy:a9,crarr:21b5,cup:222a,curren:a4,dArr:21d3,dagger:2020,darr:2193,deg:b0,delta:3b4,diams:2666,divide:f7,eacute:e9,ecirc:ea,egrave:e8,empty:2205,emsp:2003,ensp:2002,epsilon:3b5,equiv:2261,eta:3b7,eth:f0,euml:eb,euro:20ac,exist:2203,fnof:192,forall:2200,frac12:bd,frac14:bc,frac34:be,frasl:2044,gamma:3b3,ge:2265,gt:3e,hArr:21d4,harr:2194,hearts:2665,hellip:2026,iacute:ed,icirc:ee,iexcl:a1,igrave:ec,image:2111,infin:221e,int:222b,iota:3b9,iquest:bf,isin:2208,iuml:ef,kappa:3ba,lArr:21d0,lambda:3bb,lang:2329,laquo:ab,larr:2190,lceil:2308,ldquo:201c,le:2264,lfloor:230a,lowast:2217,loz:25ca,lrm:200e,lsaquo:2039,lsquo:2018,lt:3c,macr:af,mdash:2014,micro:b5,middot:b7,minus:2212,mu:3bc,nabla:2207,nbsp:a0,ndash:2013,ne:2260,ni:220b,not:ac,notin:2209,nsub:2284,ntilde:f1,nu:3bd,oacute:f3,ocirc:f4,oelig:153,ograve:f2,oline:203e,omega:3c9,omicron:3bf,oplus:2295,or:2228,ordf:aa,ordm:ba,oslash:f8,otilde:f5,otimes:2297,ouml:f6,para:b6,part:2202,permil:2030,perp:22a5,phi:3c6,pi:3c0,piv:3d6,plusmn:b1,pound:a3,prime:2032,prod:220f,prop:221d,psi:3c8,quot:22,rArr:21d2,radic:221a,rang:232a,raquo:bb,rarr:2192,rceil:2309,rdquo:201d,real:211c,reg:ae,rfloor:230b,rho:3c1,rlm:200f,rsaquo:203a,rsquo:2019,sbquo:201a,scaron:161,sdot:22c5,sect:a7,shy:ad,sigma:3c3,sigmaf:3c2,sim:223c,spades:2660,sub:2282,sube:2286,sum:2211,sup:2283,sup1:b9,sup2:b2,sup3:b3,supe:2287,szlig:df,tau:3c4,there4:2234,theta:3b8,thetasym:3d1,thinsp:2009,thorn:fe,tilde:2dc,times:d7,trade:2122,uArr:21d1,uacute:fa,uarr:2191,ucirc:fb,ugrave:f9,uml:a8,upsih:3d2,upsilon:3c5,uuml:fc,weierp:2118,xi:3be,yacute:fd,yen:a5,yuml:ff,zeta:3b6,zwj:200d,zwnj:200c,apos:27,amacr:101,emacr:113,imacr:12b,omacr:14d,umacr:16b,Amacr:100,Emacr:112,Imacr:12a,Omacr:14c,Umacr:16a"
    private static let named: [String: String] = {
        var m: [String: String] = [:]
        for e in NAMED.split(separator: ",") {
            let p = e.split(separator: ":")
            if let v = UInt32(p[1], radix: 16), let u = UnicodeScalar(v) { m[String(p[0])] = String(Character(u)) }
        }
        return m
    }()
    private static let entity = JRegex("&(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);")
    static func decode(_ s: String) -> String {
        entity.replace(s) { g in
            let v = g[1] ?? "", whole = g[0] ?? ""
            func scalar(_ n: UInt32?) -> String? { n.flatMap { UnicodeScalar($0) }.map { String(Character($0)) } }
            if v.hasPrefix("#x") || v.hasPrefix("#X") { return scalar(UInt32(v.dropFirst(2), radix: 16)) ?? whole }
            if v.hasPrefix("#") { return scalar(UInt32(v.dropFirst())) ?? whole }
            return named[v] ?? whole
        }
    }
}
