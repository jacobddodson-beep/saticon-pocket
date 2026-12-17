import AVFoundation
import CoreMedia
import Foundation
import NaturalLanguage
import Speech
import UIKit
import WebKit

/// Live subtitle appearance burned onto the bottom of the 4:3 Saticon feed (and 1080p60 YouTube output).
enum SubtitleStyle: Int, CaseIterable, Identifiable {
    case off    = 0
    case yellow = 1   // Classic 35mm / Japanese broadcast Yellow Duru Sans (#F8DC5C + black contour)
    case bw     = 2   // Crisp Black & White cinema subtitle bar in Duru Sans
    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .off:    return "SUB:OFF"
        case .yellow: return "SUB:YLW"
        case .bw:     return "SUB:B&W"
        }
    }
}

enum DirectorPacing: String, CaseIterable, Identifiable {
    case calm  = "CALM"   // ~14s minimum spacing
    case beat  = "BEAT"   // ~7s spacing (default)
    case rapid = "RAPID"  // ~4s spacing
    var id: String { rawValue }
    var minInterval: TimeInterval {
        switch self {
        case .calm:  return 14.0
        case .beat:  return 7.0
        case .rapid: return 4.0
        }
    }
}

enum DirectorMode: String, CaseIterable, Identifiable {
    case autoPilot = "AUTO"
    case coPilot   = "CO-PILOT"
    case pinned    = "PIN"
    var id: String { rawValue }
}

struct DirectorCard: Identifiable, Equatable {
    let id = UUID()
    let kind: String          // "MOLECULE", "ARCHIVE", "PLACE", "DIAGRAM"
    let title: String
    let subtitle: String
    let formulaOrMeta: String
    let imageDataURL: String? // Base64 PNG/JPEG for zero-flash instant transition!
    let customSVG: String?    // Optional custom vector diagram
    let sourceTag: String     // "PUBCHEM", "WIKIMEDIA", "GEMINI SVG"
    let timestamp: Date
}

/// Real-Time Live Speech Captioning (Duru Sans) + Autonomous AI Broadcast Director (`DIR`).
/// Uses Apple's on-device SFSpeechRecognizer fed directly from BroadcastAudioEngine's denoised 48 kHz voice,
/// resolves glowing PubChem molecular structures & Wikimedia archival dossiers, and upgrades to Gemini 2.5 Flash-Lite
/// if the user pastes a free Google AI Studio key!
final class BroadcastDirectorEngine: NSObject, ObservableObject {
    @Published var isListening: Bool = false
    @Published var subtitleStyle: SubtitleStyle = .yellow {
        didSet { pushSubtitleToGPU() }
    }
    @Published var liveCaption: String = ""
    @Published var mode: DirectorMode = .autoPilot
    @Published var pacing: DirectorPacing = .beat
    @Published var statusText: String = "STANDBY • TAP START TO LISTEN"
    @Published var activeCard: DirectorCard? = nil
    @Published var pendingCard: DirectorCard? = nil
    @Published var history: [DirectorCard] = []
    @Published var geminiApiKey: String {
        didSet { UserDefaults.standard.set(geminiApiKey, forKey: "saticon_dir_gemini_key") }
    }
    @Published var manualQuery: String = ""

    /// Dedicated persistent WKWebView rendering styled 2002 SATICON // 83 visual dossier plates!
    let stageWebView: WKWebView

    /// Hook into MetalSaticonEngine to burn crisp Duru Sans captions onto the 4:3 feed & 1080p60 stream!
    weak var metalEngine: MetalSaticonEngine?

    /// Live voice energy (0..1) from BroadcastAudioEngine for beat-synced transitions!
    var currentVoiceEnergy: () -> Float = { 0.0 }

    /// Fires whenever a new visual dossier/molecule plate lands on beat (fallback bell trigger)
    var onCardPresented: (() -> Void)?

    /// Fires when Speech Recognition permission is denied so SaticonStudioModel can release `"director"` mic consumer!
    var onAuthDenied: (() -> Void)?

    /// Optional UI black-hole portal transition hook: sucks the current DIR plate into the spinning
    /// Astrolabe wheel (briefly revealing the Astrolabe + botanical background), commits the new HTML
    /// cleanly at the singularity midpoint, and pumps the new plate back out!
    var onTransitionPresentCard: ((_ commitVisual: @escaping () -> Void) -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let speechLock = NSLock()
    private var sessionGeneration: UInt64 = 0
    private var _isListeningAtomic: Bool = false
    private var restartTimer: Timer?
    private var captionClearTimer: Timer?
    private var beatCheckTimer: Timer?
    private var pendingBeatCard: DirectorCard?
    private var pendingBeatQueuedAt: Date = .distantPast

    var isListeningThreadSafe: Bool {
        speechLock.lock()
        defer { speechLock.unlock() }
        return _isListeningAtomic
    }

    deinit {
        restartTimer?.invalidate()
        captionClearTimer?.invalidate()
        beatCheckTimer?.invalidate()
        speechLock.lock()
        sessionGeneration &+= 1
        _isListeningAtomic = false
        let oldReq = recognitionRequest
        let oldTask = recognitionTask
        recognitionRequest = nil
        recognitionTask = nil
        speechLock.unlock()
        // Never hold non-reentrant speechLock across endAudio() / cancel()!
        oldReq?.endAudio()
        oldTask?.cancel()
    }

    private var rollingTranscript: String = ""
    private var lastAnalyzedWordCount: Int = 0
    private var lastCueTime: Date = .distantPast
    private var recentQueries: [String] = []
    private var isResolvingCue: Bool = false

    private static let knownMolecules: Set<String> = [
        "serotonin", "dopamine", "caffeine", "nicotine", "melatonin", "adrenaline", "epinephrine",
        "norepinephrine", "cortisol", "oxytocin", "acetylcholine", "histamine", "glutamate", "gaba",
        "psilocybin", "psilocin", "lsd", "dmt", "mescaline", "mdma", "ketamine", "morphine", "codeine",
        "aspirin", "ibuprofen", "acetaminophen", "paracetamol", "penicillin", "amoxicillin", "insulin",
        "glucose", "fructose", "sucrose", "ethanol", "methanol", "acetone", "benzene", "toluene",
        "chlorophyll", "hemoglobin", "testosterone", "estrogen", "progesterone", "thyroxine",
        "amphetamine", "adderall", "ritalin", "methylphenidate", "modafinil", "prozac", "fluoxetine",
        "xanax", "alprazolam", "diazepam", "valium", "lidocaine", "novocaine", "cocaine", "atropine",
        "scopolamine", "muscimol", "ibogaine", "salvinorin", "thc", "cbd", "cannabidiol", "curcumin",
        "resveratrol", "creatine", "taurine", "theanine", "tryptophan", "tyrosine", "phenylalanine",
        "selenium", "arsenic", "tellurium", "ozone", "ammonia", "methane", "propane", "butane",
        "nitrous", "chloroform", "ether", "formaldehyde", "cyanide", "strychnine", "quinine",
        "vanillin", "menthol", "capsaicin", "eugenol", "limonene", "linalool", "pinene", "myrcene"
    ]

    private static let moleculeSuffixes = [
        "amine", "caine", "mycin", "cillin", "statin", "prazole", "sartan", "olol",
        "zepam", "zolam", "triptan", "cycline", "phen", "nide", "zole", "barbital", "pril"
    ]

    private static let stopWords: Set<String> = [
        "the", "and", "that", "this", "with", "from", "have", "just", "like", "about", "what",
        "when", "where", "they", "them", "there", "their", "really", "actually", "basically",
        "something", "anything", "everything", "nothing", "going", "doing", "talking", "saying",
        "think", "know", "want", "need", "make", "look", "good", "great", "cool", "yeah", "okay",
        "right", "here", "kind", "sort", "pretty", "very", "much", "more", "some", "into", "over",
        "also", "then", "than", "because", "maybe", "probably", "definitely", "literally", "today",
        "tonight", "stream", "camera", "video", "screen", "audio", "people", "person", "thing", "stuff"
    ]

    override init() {
        self.geminiApiKey = UserDefaults.standard.string(forKey: "saticon_dir_gemini_key") ?? ""
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 420, height: 420), configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = UIColor(red: 0.020, green: 0.062, blue: 0.062, alpha: 1.0)
        wv.scrollView.backgroundColor = UIColor(red: 0.020, green: 0.062, blue: 0.062, alpha: 1.0)
        wv.scrollView.bounces = false
        self.stageWebView = wv
        super.init()
        renderStandbyStage()
    }

    // MARK: - Live Speech Recognition Lifecycle
    func toggleListening() {
        if isListening {
            stopListening()
        } else {
            startListening()
        }
    }

    func startListening() {
        SFSpeechRecognizer.requestAuthorization { [weak self] auth in
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard auth == .authorized else {
                    self.statusText = "ALLOW SPEECH RECOGNITION IN iOS SETTINGS"
                    self.onAuthDenied?()
                    return
                }
                self.speechLock.lock()
                self._isListeningAtomic = true
                self.speechLock.unlock()
                self.isListening = true
                self.statusText = self.engineStatusLabel
                self.beginRecognitionSession()
                self.startBeatMonitor()
            }
        }
    }

    func stopListening() {
        speechLock.lock()
        sessionGeneration &+= 1
        _isListeningAtomic = false
        let oldReq = recognitionRequest
        let oldTask = recognitionTask
        recognitionRequest = nil
        recognitionTask = nil
        speechLock.unlock()

        // Unlock BEFORE calling endAudio/cancel to guarantee zero non-reentrant lock deadlock!
        oldReq?.endAudio()
        oldTask?.cancel()

        DispatchQueue.main.async {
            self.isListening = false
            self.restartTimer?.invalidate(); self.restartTimer = nil
            self.captionClearTimer?.invalidate(); self.captionClearTimer = nil
            self.beatCheckTimer?.invalidate(); self.beatCheckTimer = nil
            self.liveCaption = ""
            self.statusText = "STANDBY • TAP START TO LISTEN"
            self.pushSubtitleToGPU()
        }
    }

    private var engineStatusLabel: String {
        let hasGem = !geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasGem ? "LIVE • A19 SPEECH + GEMINI FLASH" : "LIVE • A19 SPEECH + LOCAL ENTITY ENGINE"
    }

    private func beginRecognitionSession() {
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        if recognizer?.supportsOnDeviceRecognition == true {
            req.requiresOnDeviceRecognition = true
        }
        req.taskHint = .dictation

        speechLock.lock()
        sessionGeneration &+= 1
        let myGen = sessionGeneration
        let oldReq = recognitionRequest
        let oldTask = recognitionTask
        self.recognitionRequest = req
        self.recognitionTask = nil
        speechLock.unlock()

        // Teardown prior task & start new task strictly OUTSIDE speechLock!
        oldReq?.endAudio()
        oldTask?.cancel()

        self.lastAnalyzedWordCount = 0
        let task = recognizer?.recognitionTask(with: req) { [weak self] result, error in
            guard let self = self else { return }
            self.speechLock.lock()
            let isCurrent = (self.sessionGeneration == myGen) && self._isListeningAtomic
            self.speechLock.unlock()
            // Ignore stale cancellation errors from previous 50s sessions (eliminates 0.4s restart storm!)
            guard isCurrent else { return }

            if let res = result {
                let full = res.bestTranscription.formattedString
                DispatchQueue.main.async {
                    guard self.isListening else { return }
                    self.handleTranscriptUpdate(full)
                }
            }
            if error != nil {
                // Seamless recovery ONLY if this exact active session failed (not a cancelled old task)!
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.speechLock.lock()
                    let stillCurrent = (self.sessionGeneration == myGen) && self._isListeningAtomic
                    self.speechLock.unlock()
                    if stillCurrent && self.isListening {
                        self.beginRecognitionSession()
                    }
                }
            }
        }

        var shouldCancelLateTask = false
        speechLock.lock()
        if self.sessionGeneration == myGen && self._isListeningAtomic {
            self.recognitionTask = task
        } else {
            shouldCancelLateTask = true
        }
        speechLock.unlock()
        if shouldCancelLateTask {
            task?.cancel()
        }

        DispatchQueue.main.async {
            self.restartTimer?.invalidate()
            self.restartTimer = Timer.scheduledTimer(withTimeInterval: 50.0, repeats: false) { [weak self] _ in
                guard let self = self, self.isListening else { return }
                self.beginRecognitionSession()
            }
        }
    }

    /// Receives denoised 48 kHz mono PCM buffers straight from BroadcastAudioEngine (zero mic contention!).
    func appendAudioSampleBuffer(_ sb: CMSampleBuffer) {
        speechLock.lock()
        let req = recognitionRequest
        speechLock.unlock()
        guard let activeReq = req else { return }
        activeReq.appendAudioSampleBuffer(sb)
    }

    // MARK: - Live Duru Sans Caption Formatting & GPU Burn-In
    private func handleTranscriptUpdate(_ fullText: String) {
        rollingTranscript = fullText
        let words = fullText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty else { return }

        // Display the crisp trailing 11 words (~2 balanced cinema subtitle lines in Duru Sans!)
        let tail = words.suffix(11).joined(separator: " ")
        if tail != liveCaption {
            liveCaption = tail
            pushSubtitleToGPU()
        }

        // Auto-fade caption cleanly after 4.8 seconds of silence
        captionClearTimer?.invalidate()
        captionClearTimer = Timer.scheduledTimer(withTimeInterval: 4.8, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            self.liveCaption = ""
            self.pushSubtitleToGPU()
        }

        // Trigger AI Director cue analysis whenever >= 3 new words have landed & cooldown elapsed
        guard mode != .pinned else { return }
        let now = Date()
        if words.count >= lastAnalyzedWordCount + 3 && now.timeIntervalSince(lastCueTime) >= pacing.minInterval && !isResolvingCue {
            lastAnalyzedWordCount = words.count
            let recentWindow = words.suffix(28).joined(separator: " ")
            analyzeForVisualCue(windowText: recentWindow)
        }
    }

    func pushSubtitleToGPU() {
        metalEngine?.updateSubtitleOverlay(text: liveCaption, style: subtitleStyle.rawValue)
    }

    func cycleSubtitleStyle() {
        let all = SubtitleStyle.allCases
        let next = (subtitleStyle.rawValue + 1) % all.count
        subtitleStyle = all[next]
    }

    // MARK: - Manual Cue & Co-Pilot Controls
    func triggerManualCue(_ raw: String) {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        manualQuery = ""
        let lower = q.lowercased()
        let isMol = Self.knownMolecules.contains(lower) || Self.moleculeSuffixes.contains(where: { lower.hasSuffix($0) && lower.count > 5 })
        resolveVisualAsset(kind: isMol ? "MOLECULE" : "ARCHIVE", query: q, captionHint: nil, customSVG: nil, immediate: true)
    }

    func approvePendingCard() {
        guard let card = pendingCard else { return }
        pendingCard = nil
        presentCardOnStage(card)
    }

    func skipPendingCard() {
        pendingCard = nil
    }

    func selectHistoryCard(_ card: DirectorCard) {
        mode = .pinned
        presentCardOnStage(card)
    }

    // MARK: - Beat-Synced Dissolve Engine (Triggers right on natural vocal pause!)
    private func startBeatMonitor() {
        beatCheckTimer?.invalidate()
        beatCheckTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            guard let self = self, let card = self.pendingBeatCard else { return }
            let energy = self.currentVoiceEnergy()
            let waited = Date().timeIntervalSince(self.pendingBeatQueuedAt)
            // Fire right on a micro-pause (energy < 0.18) OR after 1.1s max wait so it never feels late!
            if energy < 0.18 || waited >= 1.1 {
                self.pendingBeatCard = nil
                self.presentCardOnStage(card)
            }
        }
    }

    // MARK: - Dual Intelligence Director (Gemini 2.5 Flash-Lite OR Local A19 NLTagger)
    private func analyzeForVisualCue(windowText: String) {
        let key = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty {
            analyzeWithGemini(windowText: windowText, apiKey: key)
        } else {
            analyzeLocallyOnA19(windowText: windowText)
        }
    }

    private func analyzeLocallyOnA19(windowText: String) {
        // 1. Check newest words FIRST for known molecules / drugs / chemistry!
        let cleaned = windowText.lowercased().replacingOccurrences(of: "[^a-z0-9\\s-]", with: " ", options: .regularExpression)
        let tokens = cleaned.split(separator: " ").map(String.init)
        for tok in tokens.reversed() {
            guard tok.count >= 3, !Self.stopWords.contains(tok) else { continue }
            if Self.knownMolecules.contains(tok) || Self.moleculeSuffixes.contains(where: { tok.hasSuffix($0) && tok.count >= 6 }) {
                if !wasRecentlyShown(tok) {
                    resolveVisualAsset(kind: "MOLECULE", query: tok, captionHint: nil, customSVG: nil, immediate: false)
                    return
                }
            }
        }

        // 2. Apple NaturalLanguage Named-Entity Recognition (People, Places, Organizations)
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = windowText
        var entities: [(String, String)] = []
        let options: NLTagger.Options = [.omitPunctuation, .omitWhitespace, .joinNames]
        tagger.enumerateTags(in: windowText.startIndex..<windowText.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            if let t = tag, (t == .personalName || t == .placeName || t == .organizationName) {
                let entity = String(windowText[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if entity.count >= 3 && !Self.stopWords.contains(entity.lowercased()) {
                    let kind = (t == .placeName) ? "PLACE" : "ARCHIVE"
                    entities.append((kind, entity))
                }
            }
            return true
        }

        if let latest = entities.last, !wasRecentlyShown(latest.1) {
            resolveVisualAsset(kind: latest.0, query: latest.1, captionHint: nil, customSVG: nil, immediate: false)
        }
    }

    private func analyzeWithGemini(windowText: String, apiKey: String) {
        isResolvingCue = true
        let currentTitle = activeCard?.title ?? "None"
        let recentList = recentQueries.suffix(6).joined(separator: ", ")
        let prompt = """
        You are the live visual director for a 1983 Saticon tube camera broadcast.
        Recent spoken transcript: "\(windowText)"
        Currently displayed visual: "\(currentTitle)"
        Recently shown (do not repeat): [\(recentList)]
        If a concrete molecule/drug/chemical, person, vintage hardware, artwork, film, animal, or place was just mentioned that would make an awesome spontaneous visual card on beat, reply ONLY with compact JSON:
        {"action":"cue","kind":"MOLECULE|ARCHIVE|PLACE","query":"exact Wikipedia or PubChem name","caption":"short 6-word archival broadcast caption"}
        Otherwise if still mid-thought or nothing visual was mentioned, reply ONLY:
        {"action":"hold"}
        """

        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-lite:generateContent?key=\(apiKey)") else {
            isResolvingCue = false
            return
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 4.5
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "contents": [["parts": [["text": prompt]]]],
            "generationConfig": ["temperature": 0.2, "maxOutputTokens": 120]
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            guard let self = self else { return }
            guard err == nil, let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let cands = root["candidates"] as? [[String: Any]],
                  let content = cands.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let rawText = parts.first?["text"] as? String else {
                DispatchQueue.main.async {
                    self.isResolvingCue = false
                    self.analyzeLocallyOnA19(windowText: windowText)
                }
                return
            }

            // Extract JSON object cleanly; check recentQueries strictly on Main Thread!
            if let s = rawText.firstIndex(of: "{"), let e = rawText.lastIndex(of: "}") {
                let jsonStr = String(rawText[s...e])
                if let jData = jsonStr.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: jData) as? [String: Any],
                   (obj["action"] as? String) == "cue",
                   let q = obj["query"] as? String, !q.isEmpty {
                    let kind = (obj["kind"] as? String ?? "ARCHIVE").uppercased()
                    let cap = obj["caption"] as? String
                    DispatchQueue.main.async {
                        if !self.wasRecentlyShown(q) {
                            self.resolveVisualAsset(kind: kind, query: q, captionHint: cap, customSVG: nil, immediate: false)
                        } else {
                            self.isResolvingCue = false
                        }
                    }
                    return
                }
            }
            DispatchQueue.main.async { self.isResolvingCue = false }
        }.resume()
    }

    private func wasRecentlyShown(_ q: String) -> Bool {
        let norm = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return recentQueries.suffix(10).contains(norm)
    }

    // MARK: - Asset Resolvers (PubChem Molecules + Wikipedia/Wikimedia Dossiers)
    private func resolveVisualAsset(kind: String, query: String, captionHint: String?, customSVG: String?, immediate: Bool) {
        isResolvingCue = true
        lastCueTime = Date()
        recentQueries.append(query.lowercased())
        if recentQueries.count > 24 { recentQueries.removeFirst() }

        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? query
        if kind == "MOLECULE" {
            fetchPubChemMolecule(query: query, encoded: encoded, captionHint: captionHint, immediate: immediate)
        } else {
            fetchWikimediaDossier(kind: kind, query: query, encoded: encoded, captionHint: captionHint, immediate: immediate)
        }
    }

    private func fetchPubChemMolecule(query: String, encoded: String, captionHint: String?, immediate: Bool) {
        let propURL = URL(string: "https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/name/\(encoded)/property/MolecularFormula,MolecularWeight,Title/JSON")
        let imgURL  = URL(string: "https://pubchem.ncbi.nlm.nih.gov/rest/pug/compound/name/\(encoded)/PNG?image_size=large")

        let group = DispatchGroup()
        var formula = "MOLECULAR STRUCTURE"
        var weight = ""
        var title = query.capitalized
        var pngData: Data? = nil

        if let u = propURL {
            group.enter()
            URLSession.shared.dataTask(with: u) { data, _, _ in
                defer { group.leave() }
                if let d = data,
                   let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                   let pt = obj["PropertyTable"] as? [String: Any],
                   let props = (pt["Properties"] as? [[String: Any]])?.first {
                    if let f = props["MolecularFormula"] as? String { formula = f }
                    if let w = props["MolecularWeight"] { weight = "\(w) g/mol" }
                    if let t = props["Title"] as? String, !t.isEmpty { title = t }
                }
            }.resume()
        }

        if let u = imgURL {
            group.enter()
            URLSession.shared.dataTask(with: u) { data, resp, _ in
                defer { group.leave() }
                if let http = resp as? HTTPURLResponse, http.statusCode == 200, let d = data, d.count > 200 {
                    pngData = d
                }
            }.resume()
        }

        group.notify(queue: .main) { [weak self] in
            guard let self = self else { return }
            if let png = pngData {
                self.isResolvingCue = false
                let dataURL = "data:image/png;base64," + png.base64EncodedString()
                let meta = weight.isEmpty ? formula : "\(formula)  •  \(weight)"
                let card = DirectorCard(
                    kind: "MOLECULE",
                    title: title,
                    subtitle: captionHint ?? "Chemical structure • PubChem verified",
                    formulaOrMeta: meta,
                    imageDataURL: dataURL,
                    customSVG: nil,
                    sourceTag: "PUBCHEM",
                    timestamp: Date()
                )
                self.dispatchResolvedCard(card, immediate: immediate)
            } else {
                // Keep isResolvingCue = true through fallback to Wikipedia dossier!
                self.fetchWikimediaDossier(kind: "ARCHIVE", query: query, encoded: encoded, captionHint: captionHint, immediate: immediate)
            }
        }
    }

    private func fetchWikimediaDossier(kind: String, query: String, encoded: String, captionHint: String?, immediate: Bool) {
        let cleanTitle = query.replacingOccurrences(of: " ", with: "_")
        let encTitle = cleanTitle.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? encoded
        guard let url = URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encTitle)") else {
            isResolvingCue = false
            return
        }
        var req = URLRequest(url: url)
        req.setValue("SaticonPocket/1.7 (1983 Saticon Broadcast OS)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 4.5

        URLSession.shared.dataTask(with: req) { [weak self] data, resp, _ in
            guard let self = self else { return }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  (obj["type"] as? String) != "disambiguation" else {
                DispatchQueue.main.async { self.isResolvingCue = false }
                return
            }

            let title = (obj["title"] as? String) ?? query.capitalized
            let desc  = captionHint ?? (obj["description"] as? String) ?? (obj["extract"] as? String ?? "")
            let thumbURLStr = ((obj["thumbnail"] as? [String: Any])?["source"] as? String)
                ?? ((obj["originalimage"] as? [String: Any])?["source"] as? String)

            var coordsText = ""
            if let coords = obj["coordinates"] as? [String: Any],
               let lat = coords["lat"] as? Double, let lon = coords["lon"] as? Double {
                coordsText = String(format: "%.2f°, %.2f°", lat, lon)
            }

            guard let imgStr = thumbURLStr, let imgURL = URL(string: imgStr) else {
                DispatchQueue.main.async { self.isResolvingCue = false }
                return
            }

            var imgReq = URLRequest(url: imgURL)
            imgReq.setValue("SaticonPocket/1.7", forHTTPHeaderField: "User-Agent")
            URLSession.shared.dataTask(with: imgReq) { imgData, imgResp, _ in
                DispatchQueue.main.async {
                    self.isResolvingCue = false
                    guard let d = imgData, d.count > 400 else { return }
                    let mime = (imgResp as? HTTPURLResponse)?.mimeType ?? "image/jpeg"
                    let dataURL = "data:\(mime);base64," + d.base64EncodedString()
                    let card = DirectorCard(
                        kind: kind,
                        title: title,
                        subtitle: String(desc.prefix(110)),
                        formulaOrMeta: coordsText.isEmpty ? "WIKIMEDIA ARCHIVE" : "COORD  •  \(coordsText)",
                        imageDataURL: dataURL,
                        customSVG: nil,
                        sourceTag: "WIKIMEDIA",
                        timestamp: Date()
                    )
                    self.dispatchResolvedCard(card, immediate: immediate)
                }
            }.resume()
        }.resume()
    }

    private func dispatchResolvedCard(_ card: DirectorCard, immediate: Bool) {
        if immediate {
            presentCardOnStage(card)
            return
        }
        if mode == .coPilot {
            pendingCard = card
            return
        }
        // Beat-synced transition: queue for the next vocal micro-pause!
        pendingBeatCard = card
        pendingBeatQueuedAt = Date()
    }

    private func presentCardOnStage(_ card: DirectorCard) {
        activeCard = card
        if !history.contains(where: { $0.title == card.title }) {
            history.insert(card, at: 0)
            if history.count > 12 { history.removeLast() }
        }
        if let transition = onTransitionPresentCard {
            transition { [weak self] in
                self?.renderCardHTML(card)
            }
        } else {
            renderCardHTML(card)
            onCardPresented?()
        }
    }

    // MARK: - 2002 SATICON // 83 Viridian-Botanical Visual Stage Renderer
    private func renderStandbyStage() {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        *{box-sizing:border-box;margin:0;padding:0;}
        body{background:#051010;color:#e8faf2;font-family:ui-monospace,Menlo,monospace;height:100vh;display:flex;flex-direction:column;justify-content:center;align-items:center;padding:18px;
          background-image:linear-gradient(rgba(114,242,188,0.05) 1px,transparent 1px),linear-gradient(90deg,rgba(114,242,188,0.05) 1px,transparent 1px);background-size:24px 24px;}
        .ring{width:64px;height:64px;border:1.5px solid #f0b25c;border-radius:50%;display:flex;align-items:center;justify-content:center;margin-bottom:14px;box-shadow:0 0 20px rgba(98,250,178,0.18);}
        .dot{width:10px;height:10px;background:#62fab2;transform:rotate(45deg);}
        .t{font-size:12px;letter-spacing:2px;color:#ffd48e;font-weight:700;margin-bottom:8px;}
        .s{font-size:10px;color:#98c2b4;text-align:center;line-height:1.55;max-width:280px;}
        </style></head><body>
          <div class="ring"><div class="dot"></div></div>
          <div class="t">SATICON // DIR</div>
          <div class="s">Speak naturally about molecules, people, places, or ideas — visual plates will materialize here on the beat of your speech.</div>
        </body></html>
        """
        stageWebView.loadHTMLString(html, baseURL: nil)
    }

    private func renderCardHTML(_ card: DirectorCard) {
        let safeTitle = escapeHTML(card.title)
        let safeSub = escapeHTML(card.subtitle)
        let safeMeta = escapeHTML(card.formulaOrMeta)
        let safeKind = escapeHTML(card.kind)
        let isMol = (card.kind == "MOLECULE")
        // Invert PubChem black-on-white molecule PNG into glowing luminous celadon chemical bonds on pine glass!
        let imgFilter = isMol
            ? "filter:invert(1) hue-rotate(138deg) saturate(1.85) brightness(1.18) contrast(1.15); mix-blend-mode:screen;"
            : "filter:contrast(1.06) saturate(0.92); border:1px solid rgba(240,178,92,0.55);"
        let imgBlock = card.imageDataURL.map { url in
            "<img class='asset' src='\(url)' style='\(imgFilter)' />"
        } ?? ""

        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <style>
        *{box-sizing:border-box;margin:0;padding:0;}
        @keyframes fadeIn{0%{opacity:0.0;}100%{opacity:1;}}
        body{background:#051010;color:#f0faf5;font-family:-apple-system,sans-serif;height:100vh;display:flex;flex-direction:column;padding:10px;overflow:hidden;
          background-image:linear-gradient(rgba(114,242,188,0.055) 1px,transparent 1px),linear-gradient(90deg,rgba(114,242,188,0.055) 1px,transparent 1px);background-size:22px 22px;}
        .wrap{flex:1;display:flex;flex-direction:column;border:1px solid rgba(240,178,92,0.55);background:rgba(6,20,20,0.82);padding:10px;animation:fadeIn 0.14s ease-out;}
        .kicker{font-family:ui-monospace,Menlo,monospace;font-size:9px;letter-spacing:1.4px;color:#ffd48e;font-weight:700;margin-bottom:3px;}
        .title{font-size:17px;font-weight:700;color:#f0faf5;letter-spacing:0.2px;margin-bottom:2px;line-height:1.15;}
        .sub{font-size:11px;color:#a8f8d8;margin-bottom:8px;line-height:1.3;}
        .stage{flex:1;display:flex;align-items:center;justify-content:center;min-height:0;overflow:hidden;position:relative;background:radial-gradient(circle at 50% 50%,rgba(98,250,178,0.09),transparent 72%);}
        .asset{max-width:96%;max-height:96%;object-fit:contain;display:block;}
        .foot{margin-top:8px;padding-top:6px;border-top:1px solid rgba(240,178,92,0.45);display:flex;justify-content:space-between;font-family:ui-monospace,Menlo,monospace;font-size:9px;color:#98c2b4;letter-spacing:0.6px;}
        .meta{color:#62fab2;font-weight:700;}
        </style></head><body>
          <div class="wrap">
            <div class="kicker">\(safeKind) // ON BEAT</div>
            <div class="title">\(safeTitle)</div>
            <div class="sub">\(safeSub)</div>
            <div class="stage">\(imgBlock)</div>
            <div class="foot"><span class="meta">\(safeMeta)</span><span>\(escapeHTML(card.sourceTag))</span></div>
          </div>
        </body></html>
        """
        stageWebView.loadHTMLString(html, baseURL: nil)
    }

    private func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
