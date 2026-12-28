// AI 사용량 창 — Claude·ChatGPT(Codex)·Gemini(Antigravity) 사용 한도를 화면 위에 계속 띄워 두는 작은 창
//
// 값의 출처
//   Claude  : Claude Code 상태 표시줄이 세션마다 남기는 ~/.cache/ai-usage/claude/<세션>.json
//             (이 앱을 `AIUsagePet --statusline` 으로 상태 표시줄에 걸거나, 직접 만든 statusline.sh 에서 같은 파일을 남긴다)
//             + Claude 데스크톱 앱이 남기는 plan-usage-history.json(초기화 시각 없음). 둘 중 나중 값을 쓴다
//             (Claude Code 로그인 토큰은 읽지 않는다)
//   ChatGPT : `codex app-server` 의 account/rateLimits/read(5분마다) + ~/.codex/sessions 기록에 찍히는 최신 한도
//   Gemini  : Antigravity CLI `agy -p /quota --output-format json`(5분마다, 모델을 부르지 않는 명령) → ~/.cache/ai-usage/gemini.json
//             (agy 가 없거나 로그인 전이면 묻지 않는다. 로그인 확인은 키체인 항목 gemini/antigravity 가 있는지만 본다)
//   세션    : Claude Code 가 실행 중인 세션마다 남기는 ~/.claude/sessions/<pid>.json(+ 대화 기록 끝),
//             Codex 의 ~/.codex/sessions rollout 기록 마지막 표시(+ 그 파일을 연 codex 프로세스가 있는지),
//             Antigravity(Gemini)의 대화 요약 ~/.gemini/antigravity{,-cli}/*_summaries_proto.pb 의 상태, 3초마다
//
// 실행 옵션: --print (값만 출력), --snapshot <png> (창 모양을 그림으로 저장), --connect (Claude Code 상태 표시줄에 연결),
//           --statusline (Claude Code 상태 표시줄: 한도를 남기고 상태 표시줄 글자를 낸다),
//           --version, --check-update (올라온 새 판 보기), --update (새 판으로 바꾸기)
//
// 자동 업데이트: 켠 뒤 1분, 그 뒤 6시간마다 GitHub Releases 의 mac-v<버전> 을 보고 높으면 받아 바꾼 뒤 다시 띄운다(Updater)

import AppKit
import CryptoKit
import Security
import ServiceManagement
import SwiftUI
import UserNotifications

/// 홈 폴더. 시험할 때는 AIUSAGE_HOME 으로 바꾼다(윈도우 판과 같다)
let homeDir: String = {
    if let home = ProcessInfo.processInfo.environment["AIUSAGE_HOME"], !home.isEmpty { return home }
    return NSHomeDirectory()
}()

// MARK: - 언어

/// 화면 글자의 언어. 처음엔 시스템 언어(선호 언어 목록에서 한국어·영어·일본어·중국어 가운데 먼저 나오는 것, 없으면 영어)를 따르고,
/// 메뉴 「언어」로 고르면 기억한다(앱 설정 language). 상태 표시줄(--statusline)도 같은 설정을 본다.
/// 번역은 앱 안 Resources/strings.json(저장소 i18n/strings.json, 윈도우 판과 같은 파일): 한국어 문장이 열쇠, {0} {1} 은 끼워 넣을 값.
/// 시험: AIUSAGE_LANG=en 으로 언어를, AIUSAGE_STRINGS=<경로> 로 번역 파일을 정한다.
enum L10n {
    static let codes = ["ko", "en", "ja", "zh-Hans"]
    static let nativeNames = ["ko": "한국어", "en": "English", "ja": "日本語", "zh-Hans": "简体中文"]
    static let key = "language"
    private static let lock = NSLock()
    private static var resolved: String?

    /// 고른 값: "auto"(시스템 언어) 또는 언어 코드
    static var choice: String {
        if let forced = ProcessInfo.processInfo.environment["AIUSAGE_LANG"], codes.contains(forced) { return forced }
        let saved = UserDefaults.standard.string(forKey: key) ?? "auto"
        return codes.contains(saved) ? saved : "auto"
    }

    static var current: String {
        lock.lock()
        defer { lock.unlock() }
        if let resolved { return resolved }
        let value = choice == "auto" ? system : choice
        resolved = value
        return value
    }

    static func choose(_ value: String) {
        UserDefaults.standard.set(value, forKey: key)
        lock.lock()
        resolved = nil
        lock.unlock()
    }

    static var system: String {
        for id in Locale.preferredLanguages.map({ $0.lowercased() }) {
            if id.hasPrefix("ko") { return "ko" }
            if id.hasPrefix("ja") { return "ja" }
            if id.hasPrefix("zh") { return "zh-Hans" }
            if id.hasPrefix("en") { return "en" }
        }
        return "en"
    }

    static var locale: Locale {
        Locale(identifier: ["ko": "ko_KR", "ja": "ja_JP", "zh-Hans": "zh_Hans_CN"][current] ?? "en_US")
    }

    static let table: [String: [String: String]] = {
        let path = ProcessInfo.processInfo.environment["AIUSAGE_STRINGS"] ?? Bundle.main.path(forResource: "strings", ofType: "json")
        guard let path, let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        return root.compactMapValues { $0 as? [String: String] }
    }()
}

/// 한국어 문장 → 고른 언어(번역이 없으면 영어, 그것도 없으면 한국어 그대로). {0} {1} … 에 값을 차례로 넣는다.
func T(_ korean: String, _ values: Any...) -> String {
    let language = L10n.current
    var text = language == "ko" ? korean : (L10n.table[korean]?[language] ?? L10n.table[korean]?["en"] ?? korean)
    for (index, value) in values.enumerated() { text = text.replacingOccurrences(of: "{\(index)}", with: "\(value)") }
    return text
}

// MARK: - 값

struct LimitWindow: Identifiable {
    let id: String
    let minutes: Int
    let usedPercent: Double
    let resetsAt: Date?
    /// 있으면 모델별 한도(예: Claude 의 「Fable」 주간) — 그 이름을 칸 이름으로 쓴다(Windows 판과 같다)
    var name: String? = nil
    /// 모델별 한도에 창 길이도 붙여 보일지(Gemini 의 「Claude·GPT 5시간」「Claude·GPT 주간」처럼 같은 모델 묶음에 창이 둘일 때)
    var qualify = false

    /// 「5시간」「주간」 — 고른 언어로. 모델별 한도는 모델 이름(qualify 면 「이름 창」)
    var label: String {
        guard let name else { return windowLabel(minutes: minutes) }
        return qualify ? "\(name) \(windowLabel(minutes: minutes))" : name
    }

    /// 상태 표시줄과 같은 계산(100 - 사용률 내림). 초기화 시각이 지났으면 100.
    func leftPercent(now: Date) -> Int {
        if let resetsAt, resetsAt <= now { return 100 }
        return max(0, min(100, 100 - Int(usedPercent.rounded(.down))))
    }
}

struct ProviderSnapshot {
    fileprivate var observations: [UsageEvent] = []
    /// 모델별 한도의 가장 새 관측(「모델별 한도도 알림」에만 쓴다 — 사용 추이·기록에는 넣지 않는다)
    fileprivate var modelObservations: [ModelRow] = []
    var windows: [LimitWindow] = []
    /// 모델별 줄을 뺄지 고려한 보일 줄
    func visibleWindows(showModels: Bool) -> [LimitWindow] { windows.filter { showModels || $0.name == nil } }
    var observedAt: Date?
    var plan: String?
    var message: String?
    var source: String?  // 오른쪽 클릭 메뉴에 보일 값의 출처
}

private let isoWithFraction: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()
private let isoPlain = ISO8601DateFormatter()

func parseDate(_ s: String) -> Date? { isoWithFraction.date(from: s) ?? isoPlain.date(from: s) }

/// 숫자 또는 숫자 문자열 → Double (시각이 ISO 문자열이면 epoch 초로)
func number(_ value: Any?) -> Double? {
    switch value {
    case let n as NSNumber: return n.doubleValue
    case let s as String: return Double(s) ?? parseDate(s)?.timeIntervalSince1970
    default: return nil
    }
}

func windowLabel(minutes: Int) -> String {
    switch minutes {
    case 300: return T("5시간")
    case 10_080: return T("주간")
    case let m where m > 0 && m % 1_440 == 0: return T("{0}일", m / 1_440)
    case let m where m > 0 && m % 60 == 0: return T("{0}시간", m / 60)
    case let m where m > 0: return T("{0}분", m)
    default: return T("한도")
    }
}

func planName(_ raw: String?) -> String? {
    guard let raw, !raw.isEmpty, raw != "unknown" else { return nil }
    let known = ["free": "Free", "go": "Go", "plus": "Plus", "pro": "Pro", "prolite": "Pro Lite",
                 "promax": "Pro Max", "team": "Team", "business": "Business", "enterprise": "Enterprise", "edu": "Edu"]
    return known[raw] ?? raw
}

// MARK: - Claude

/// 세션마다 마지막으로 받은 한도를 모아, 가장 최근 창(초기화 시각이 가장 늦은 것)에서 가장 많이 쓴 값을 쓴다.
/// 같은 창 안에서 사용률은 줄지 않으므로, 오래 쉬던 세션이 옛 값을 다시 써도 표시가 뒤로 가지 않는다.
/// 다만 한도가 예정보다 일찍 초기화되면 서버가 주는 초기화 시각은 그대로라, 초기화 전 값이 같은 창에 남아 이긴다
/// (대화 없이 열려 있는 세션도 상태 표시줄을 다시 그릴 때 옛 값을 새로 쓴다). 그래서 서버에 직접 물은 `/usage` 값이
/// 10분 안 것이면 그 값을 기준으로, 같은 창에서 그보다 5포인트 넘게 높은 세션 기록은 낡은 값으로 보고 뺀다.
/// 지금 로그인한 계정 값만 쓴다: 기록에 적힌 계정(account)이 다르면 빼고, 계정이 안 적힌 옛 기록은 계정을 바꾼 뒤 쓰인 것만.
final class ClaudeReader {
    private let dir = homeDir + "/.cache/ai-usage/claude"
    private var cache: [String: (mtime: Date, limits: [String: Any])] = [:]

    /// 모델별 주간 한도의 열쇠 앞머리(「seven_day:Fable」) — Windows 판과 같다
    static let modelPrefix = "seven_day:"
    /// 이만큼 안에 받은 /usage 값이면 세션 기록보다 믿는다(/usage 는 5분마다, 대화 뒤에는 1분 만에도 묻는다) — Windows 판과 같다
    static let commandFresh: TimeInterval = 600
    /// /usage 값보다 이만큼 넘게 높은 세션 기록은 낡은 값(/usage 뒤에 실제로 늘어난 몫은 이 안에 든다고 본다)
    static let staleMargin = 5.0

    /// 10분 안에 받은 /usage 값으로 볼 때 낡은 세션 기록인지(같은 창에서 그보다 5포인트 넘게 높음)
    static func isStale(used: Double, reset: Double, command: (used: Double, reset: Double)?) -> Bool {
        guard let command else { return false }
        return abs(reset - command.reset) <= Double(resetTolerance)/1000 && used > command.used + staleMargin
    }

    func read(now: Date) -> ProviderSnapshot {
        let fm = FileManager.default
        var entries: [(mtime: Date, limits: [String: Any], command: Bool)] = []
        var alive = Set<String>()
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".json") && !name.hasPrefix(".") {
            let path = dir + "/" + name
            guard let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if now.timeIntervalSince(mtime) > 8 * 86_400 {  // 주간 창보다 오래된 세션 파일은 정리
                try? fm.removeItem(atPath: path)
                continue
            }
            alive.insert(path)
            let command = name == ClaudeUsageCommand.fileName  // `claude /usage` 로 받은 값(같은 모양으로 남는다)
            if let hit = cache[path], hit.mtime == mtime {
                entries.append((hit.mtime, hit.limits, command))
                continue
            }
            guard let data = fm.contents(atPath: path),
                  let limits = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date == mtime else { continue }  // 읽는 동안 바뀌면 다음에
            cache[path] = (mtime, limits)
            entries.append((mtime, limits, command))
        }
        cache = cache.filter { alive.contains($0.key) }
        let me = ClaudeCodeAccount.identity()
        let since = AccountSwitch.since("claude", id: me, now: now)
        // 지금 계정이 적힌 기록이 있으면 계정이 안 적힌 옛 기록(이 판 전에 쓰인 것)은 쓰지 않는다
        let tagged = me != nil && entries.contains { $0.limits["account"] as? String == me }
        entries = entries.filter { entry in
            if let account = entry.limits["account"] as? String { return account == me }  // 로그아웃이면 어느 계정 것도 아니다
            return !entry.command && !tagged && entry.mtime >= since  // /usage 기록은 계정이 꼭 적혀 있어야 한다
        }
        // 기준으로 삼을 /usage 값(10분 안에 받은 것만): 창마다 사용률과 초기화 시각
        var fresh: [String: (used: Double, reset: Double)] = [:]
        if let command = entries.filter({ $0.command }).max(by: { $0.mtime < $1.mtime }),
           now.timeIntervalSince(command.mtime) <= Self.commandFresh {
            for key in ["five_hour", "seven_day"] {
                guard let w = command.limits[key] as? [String: Any], let used = number(w["used_percentage"]),
                      let reset = number(w["resets_at"]), reset > 0 else { continue }
                fresh[key] = (used, reset)
            }
        }

        var sourceRows: [UsageEvent] = []
        for entry in entries {
            for (name, minutes) in [("five_hour", 300), ("seven_day", 10080)] {
                guard let w = entry.limits[name] as? [String: Any], let used = number(w["used_percentage"]) else { continue }
                if !entry.command, Self.isStale(used: used, reset: number(w["resets_at"]) ?? 0, command: fresh[name]) { continue }
                let window = LimitWindow(id: name, minutes: minutes, usedPercent: used,
                                         resetsAt: number(w["resets_at"]).map(Date.init(timeIntervalSince1970:)))
                sourceRows += UsageEvent.windows([window], at: entry.mtime, provider: "claude", id: me,
                                                 source: entry.command ? ClaudeUsageCommand.historySource : "claude-session")
            }
        }
        // Claude Code 를 안 쓰는 동안에는 데스크톱 앱 기록이 더 새것일 수 있다(같은 계정일 때만)
        let statusAt = entries.map { $0.mtime }.max()
        let desktop = ClaudeDesktopUsage.latest(org: ClaudeCodeAccount.organization(), now: now)
        var snap = ProviderSnapshot()
        if let d = desktop, let org = d.org, org == ClaudeCodeAccount.organization(), d.at >= since {
            for (name, minutes) in [("five_hour", 300), ("seven_day", 10080)] {
                if let used = d.used[name] {
                    let w = LimitWindow(id: name, minutes: minutes, usedPercent: used, resetsAt: nil)
                    sourceRows += UsageEvent.windows([w], at: d.at, provider: "claude", id: me, source: "claude-desktop")
                }
            }
        }
        snap.observations = sourceRows
        var usedStatus = false, usedDesktop = false
        for (key, minutes) in [("five_hour", 300), ("seven_day", 10_080)] {
            let found = entries.compactMap { entry -> (used: Double, reset: Double)? in
                guard let w = entry.limits[key] as? [String: Any], let used = number(w["used_percentage"]) else { return nil }
                let reset = number(w["resets_at"]) ?? 0
                if !entry.command, Self.isStale(used: used, reset: reset, command: fresh[key]) { return nil }
                return (used, reset)
            }
            var used: Double?
            var reset: Double = 0
            if let latest = found.map({ $0.reset }).max() {
                used = found.filter { $0.reset >= latest - Double(resetTolerance)/1000 }.map { $0.used }.max() ?? 0
                reset = latest
            }
            var fromDesktop = false
            if let desktop, let value = desktop.used[key], used == nil || desktop.at > statusAt ?? .distantPast {
                if let current = used, reset > desktop.at.timeIntervalSince1970 {
                    used = max(current, value)  // 상태 표시줄이 본 창이 그때도 열려 있었다: 같은 창이라 초기화 시각을 이어 쓴다
                } else {
                    // 데스크톱 앱 기록에는 초기화 시각이 없다. 창 길이보다 오래된 기록이면 그 창은 이미 끝났다.
                    used = now.timeIntervalSince(desktop.at) >= Double(minutes * 60) ? 0 : value
                    reset = 0
                }
                fromDesktop = true
            }
            guard let used else { continue }
            if fromDesktop { usedDesktop = true } else { usedStatus = true }
            snap.windows.append(LimitWindow(id: key, minutes: minutes, usedPercent: used,
                                            resetsAt: reset > 0 ? Date(timeIntervalSince1970: reset) : nil))
        }
        var seen = [usedStatus ? statusAt : nil, usedDesktop ? desktop?.at : nil].compactMap { $0 }
        // 모델별 주간 한도(예: Fable)는 `claude /usage` 에만 있다: 1시간 안에 받은 가장 새 /usage 기록의 것을 주간 아래에 붙인다
        if let latest = entries.filter({ $0.command }).max(by: { $0.mtime < $1.mtime }), latest.mtime <= now,
           let models = latest.limits["models"] as? [String: Any] {
            var shown = false
            for name in models.keys.sorted() where !name.isEmpty {
                guard let w = models[name] as? [String: Any], let used = number(w["used_percentage"]) else { continue }
                let reset = number(w["resets_at"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                let window = LimitWindow(id: Self.modelPrefix + name, minutes: 10_080, usedPercent: used, resetsAt: reset, name: name)
                if let event = UsageEvent.windows([window], at: latest.mtime, provider: "claude", id: me,
                                                  source: ClaudeUsageCommand.historySource).first {
                    snap.modelObservations.append(ModelRow(model: name, event: event))
                }
                if now.timeIntervalSince(latest.mtime) <= 3_600 { snap.windows.append(window); shown = true }
            }
            if shown { seen.append(latest.mtime) }
        }
        snap.observedAt = seen.max()
        // 가장 새 기록이 `claude /usage` 로 받은 것이면 그렇게 적는다
        let statusName = entries.max(by: { $0.mtime < $1.mtime })?.command == true ? T("Claude Code /usage") : T("Claude Code 상태 표시줄")
        snap.source = usedStatus && usedDesktop ? T("Claude Code·데스크톱 앱") : usedDesktop ? T("Claude 데스크톱 앱 기록") : statusName
        if snap.windows.isEmpty { snap.message = ClaudeCodeLink.emptyMessage() }
        return snap
    }
}

/// Claude 데스크톱 앱이 사용량을 서버에서 받을 때마다 남기는 기록(로그인 정보 없이 읽는다).
/// 앱을 쓰는 동안(창을 열고 대화할 때 등)에만 쌓이고, 4.5분에 한 번까지만 남으며, 초기화 시각은 없다.
/// 공식 문서에 없는 파일이라 앱 업데이트로 바뀔 수 있다 — 못 읽으면 상태 표시줄 값만 쓴다.
enum ClaudeDesktopUsage {
    static let fileName = "plan-usage-history.json"

    /// 기록 후보(있는 파일만). 앱의 데이터 폴더 이름은 Claude-Data·Claude·Claude-3p 이고, Claude-Data 는 설치마다
    /// 하위 폴더(claude_<id>)를 둔다(Windows 판과 같은 규칙). 지금 맥 판 앱은 ~/Library/Application Support/Claude 에 둔다.
    static func paths() -> [String] {
        let fm = FileManager.default
        let base = homeDir + "/Library/Application Support"
        var result: [String] = []
        for folder in ["Claude-Data", "Claude", "Claude-3p"] {
            let dir = base + "/" + folder
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { continue }
            result.append(dir + "/" + fileName)
            for sub in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).sorted() { result.append(dir + "/" + sub + "/" + fileName) }
        }
        return result.filter { fm.fileExists(atPath: $0) }
    }

    struct Sample {
        let org: String?
        let at: Date
        let used: [String: Double]  // five_hour·seven_day 사용률
    }

    /// 가장 최근 기록. Claude Code 계정(조직)을 알면 그 조직 것만, 8일보다 오래된 것은 뺀다.
    /// 후보가 여럿이면(옛 자리에 남은 파일, 여러 설치) 모두 보고 가장 새 기록을 쓴다
    static func latest(org: String?, now: Date) -> Sample? {
        var best: Sample?
        for path in paths() {
            guard let data = FileManager.default.contents(atPath: path),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let samples = root["samples"] as? [[String: Any]] else { continue }
            for sample in samples {
                guard let t = number(sample["t"]) else { continue }
                let at = Date(timeIntervalSince1970: t / 1000)
                guard now.timeIntervalSince(at) < 8 * 86_400, at > best?.at ?? .distantPast else { continue }
                if let org, let sampleOrg = sample["org"] as? String, sampleOrg != org { continue }
                let u = sample["u"] as? [String: Any] ?? sample  // 1판은 fh·sd 가 바로 밑에 있다
                var used: [String: Double] = [:]
                if let v = number(u["fh"]) { used["five_hour"] = v }
                if let v = number(u["sd"]) { used["seven_day"] = v }
                if !used.isEmpty { best = Sample(org: sample["org"] as? String, at: at, used: used) }
            }
        }
        return best
    }

    /// 가장 최근에 쓰인 기록 파일과 그 시각(값이 왜 멈췄는지 알리려고). 없으면 nil
    static func lastWrite() -> (path: String, at: Date)? {
        paths().compactMap { path -> (String, Date)? in
            ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date).map { (path, $0) }
        }.max { $0.1 < $1.1 }
    }

    /// 데스크톱 앱은 트레이(메뉴 막대) 아이콘을 누른 뒤 하루 동안만 사용량을 계속 받고, 그 밖에는 앱을 켤 때 한 번만 받아 기록이 멈춘다.
    /// 기록이 이보다 오래 안 바뀌었으면 그렇게 알린다(Windows 판과 같다)
    static let staleAfter: TimeInterval = 3_600

    static func staleHint(now: Date) -> String? {
        guard let last = lastWrite(), now.timeIntervalSince(last.at) >= staleAfter else { return nil }
        return T("Claude 데스크톱 앱 기록이 {0} 뒤로 멈춤 — 메뉴 막대의 Claude 아이콘을 누르면 그 뒤 하루 동안 다시 받습니다", fullTime(last.at))
    }
}

// MARK: - Claude Code /usage

/// `claude -p "/usage"` 로 지금 한도를 묻는다(Windows 판과 같은 규칙). Codex 의 app-server 처럼 인증은 Claude Code 가 알아서 한다(로그인 토큰을 읽지 않는다).
/// /usage 는 모델을 부르지 않는 Claude Code 안의 명령(local_command)이라 한도를 쓰지 않는다. 혹시 모델을 불렀으면(num_turns·비용 > 0)
/// 다시는 부르지 않게 끄고(~/.cache/ai-usage/claude-usage-disabled) 기록한다.
/// 받은 값은 상태 표시줄 기록과 같은 모양으로 ~/.cache/ai-usage/claude/usage-command.json 에 남겨 같은 규칙(계정·창)으로 합친다.
/// 대화 기록을 남기지 않게 --no-session-persistence 로, 늘 같은 폴더(~/.cache/ai-usage/claude-usage)에서 띄운다.
/// 결과는 사람이 읽는 영어 문장이라 Claude Code 업데이트로 바뀔 수 있다 — 못 읽으면 이 출처만 건너뛰고 claude-usage.log 에 남긴다.
/// 끄기: `defaults write com.local.ai-usage-pet claudeUsage -bool false` 또는 AIUSAGE_CLAUDE_USAGE=0
enum ClaudeUsageCommand {
    static let fileName = "usage-command.json"
    static let historySource = "claude-usage"
    static let settingKey = "claudeUsage"
    static var cacheDir: String { homeDir + "/.cache/ai-usage" }
    static var resultPath: String { cacheDir + "/claude/" + fileName }
    static var logPath: String { cacheDir + "/claude-usage.log" }
    static var disabledPath: String { cacheDir + "/claude-usage-disabled" }
    static var workDir: String { cacheDir + "/claude-usage" }

    /// 대화가 이어질 때 너무 자주 묻지 않게: 두 번 사이 최소 간격
    static let minInterval: TimeInterval = 60
    /// 이 맥 밖(claude.ai 웹·모바일·데스크톱 앱 Chat)에서 쓴 것은 알 길이 없어 이만큼마다 묻는다
    static let fallbackInterval: TimeInterval = 300
    private static let timeout: TimeInterval = 60

    private static let lock = NSLock()
    private static var running = false
    private static var processStopReason: String?
    private static var lastLoggedError: String?
    private static var lastLoggedLimits: [String: (used: Double, reset: Double)]?
    private(set) static var lastCheckedAt: Date?
    private(set) static var lastError: String?
    private(set) static var lastSeconds: Double?

    /// 꺼져 있으면 그 이유. 설정·환경 변수로 껐거나, /usage 가 모델을 부른 적이 있어 스스로 껐을 때
    static func disabledReason() -> String? {
        if let reason = lock.withLock({ processStopReason }) { return reason }
        if ProcessInfo.processInfo.environment["AIUSAGE_CLAUDE_USAGE"] == "0" { return T("꺼 둠(AIUSAGE_CLAUDE_USAGE=0)") }
        if UserDefaults.standard.object(forKey: settingKey) as? Bool == false { return T("꺼 둠(claudeUsage=false)") }
        if FileManager.default.fileExists(atPath: disabledPath) {
            return T("꺼짐 — /usage 가 모델을 불러 멈췄습니다({0} 를 지우면 다시 켜짐)", disabledPath)
        }
        return nil
    }

    static func findClaude() -> String? { findClaudeCLI() ?? desktopBundled() }

    /// 따로 깐 Claude Code CLI(네이티브·Homebrew·npm·PATH). 데스크톱 앱이 품은 claude 는 빼는데, 그것은 앱이 직접 업데이트한다
    static func findClaudeCLI() -> String? {
        let fm = FileManager.default
        var candidates = [homeDir + "/.local/bin/claude", homeDir + "/.claude/local/claude",
                          "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        for dir in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") { candidates.append(String(dir) + "/claude") }
        return candidates.first(where: { fm.isExecutableFile(atPath: $0) })
    }

    /// Claude 데스크톱 앱이 Code 탭용으로 품고 있는 Claude Code(claude-code/<버전>/<id>/claude.app) 중 가장 높은 버전.
    /// Claude Code CLI 를 따로 깔지 않고 데스크톱 앱만 쓰는 사람도 /usage 를 물을 수 있게.
    private static func desktopBundled() -> String? {
        let fm = FileManager.default
        var found: [(version: [Int], path: String)] = []
        let base = homeDir + "/Library/Application Support"
        var roots = ["Claude", "Claude-3p"].map { base + "/" + $0 }
        roots += ((try? fm.contentsOfDirectory(atPath: base + "/Claude-Data")) ?? []).map { base + "/Claude-Data/" + $0 }
        for root in roots.map({ $0 + "/claude-code" }) {
            for name in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
                let parts = name.split(separator: ".").compactMap { Int($0) }
                guard parts.count >= 2, parts.count == name.split(separator: ".").count else { continue }
                let dir = root + "/" + name
                var paths = [dir + "/claude"]
                for build in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] {
                    paths += [dir + "/" + build + "/claude", dir + "/" + build + "/claude.app/Contents/MacOS/claude"]
                }
                for path in paths where fm.isExecutableFile(atPath: path) { found.append((parts, path)) }
            }
        }
        return found.max { $0.version.lexicographicallyPrecedes($1.version) }?.path
    }

    /// 묻고 결과를 남긴다(호출한 스레드에서 끝날 때까지 — 창은 뒤에서 부른다). 성공하면 nil, 아니면 이유. 이미 묻는 중이면 nil.
    /// reason 은 기록(claude-usage.log)에 남길 계기(시작·활동·5분·새로고침 등).
    @discardableResult
    static func fetch(reason: String) -> String? {
        if let off = disabledReason() { lock.withLock { lastError = off }; return off }
        let busy = lock.withLock { () -> Bool in
            if running { return true }
            running = true
            return false
        }
        if busy { return nil }
        defer { lock.withLock { running = false } }
        if let stopped = disabledReason() { lock.withLock { lastError = stopped }; return stopped }
        cleanOldTemps()
        let started = Date()
        let before = ClaudeCodeAccount.identity()
        let result = run()
        var error = result.error
        if result.modelCalled {
            do {
                try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
                let stamp = formatterPOSIX("yyyy-MM-dd HH:mm:ss").string(from: Date())
                try Data("\(stamp) /usage 가 모델을 불렀다(num_turns·비용 > 0). 이 파일을 지우면 다시 묻는다.\n".utf8)
                    .write(to: URL(fileURLWithPath: disabledPath))
            } catch let e {
                let message = T("/usage 가 모델을 불러 이 실행에서 중지했습니다. 중지 파일을 저장하지 못했습니다: {0}", e.localizedDescription)
                error = message
                lock.withLock { processStopReason = message }
            }
        } else if error == nil, let limits = result.limits {
            let after = ClaudeCodeAccount.identity()
            if after == nil { error = T("Claude Code 에 로그인되어 있지 않습니다") }
            else if after != before { error = T("묻는 동안 계정이 바뀌었습니다") }
            else { error = save(limits, account: after!) }
        }
        let seconds = Date().timeIntervalSince(started)
        lock.withLock { lastCheckedAt = Date(); lastError = error; lastSeconds = seconds }
        log(reason: reason, limits: result.limits, error: error, seconds: seconds)
        return error
    }

    private struct RunResult {
        var limits: [String: (used: Double, reset: Double)]?
        var error: String?
        var modelCalled = false
    }

    private static func run() -> RunResult {
        guard let exe = findClaude() else { return RunResult(error: T("claude 명령을 찾지 못했습니다(Claude Code 또는 Claude 데스크톱 앱 필요)")) }
        do { try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true) }
        catch { return RunResult(error: T("claude 를 실행하지 못했습니다")) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        // --strict-mcp-config: MCP 서버(사용자가 설정한 ssh·node 등)를 띄우지 않는다 — /usage 에는 필요 없다(Windows 판과 같다)
        process.arguments = ["-p", "/usage", "--output-format", "json", "--no-session-persistence", "--strict-mcp-config"]
        process.currentDirectoryURL = URL(fileURLWithPath: workDir)
        var env = ProcessInfo.processInfo.environment
        // npm 판 claude 는 node 스크립트라 그 폴더(node 가 같이 있는 곳)를 PATH 앞에 붙인다
        let exeDir = (exe as NSString).deletingLastPathComponent
        env["PATH"] = ([exeDir] + (env["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
            .joined(separator: ":")
        // 이 앱이 쉬는 틈에 `claude update` 를 하므로, 값을 물을 때마다 claude 가 스스로 업데이트하지 않게 한다(Windows 판과 같다)
        env["DISABLE_AUTOUPDATER"] = "1"
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice  // 입력을 기다리지 않게
        do { try process.run() } catch { return RunResult(error: T("claude 를 실행하지 못했습니다")) }
        var output = Data()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .utility).async {
            output = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if reading.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            kill(process.processIdentifier, SIGKILL)
            _ = reading.wait(timeout: .now() + 2)
            return RunResult(error: T("claude 가 응답하지 않습니다"))
        }
        process.waitUntilExit()
        return parse(String(decoding: output, as: UTF8.self), now: Date())
    }

    /// `claude -p "/usage" --output-format json` 의 출력을 읽는다(시험할 수 있게 따로 둔다)
    private static func parse(_ output: String, now: Date) -> RunResult {
        var root: [String: Any]?
        for raw in output.split(separator: "\n").reversed() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("{"), let obj = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            root = obj
            break
        }
        guard let root else { return RunResult(error: T("claude 의 답을 읽지 못했습니다")) }
        // 모델을 불렀다면(한도를 썼다면) 값이 맞아도 쓰지 않고 멈춘다
        if (number(root["num_turns"]) ?? 0) > 0 || (number(root["total_cost_usd"]) ?? 0) > 0 {
            return RunResult(error: T("/usage 가 모델을 불렀습니다 — 한도를 쓰지 않도록 멈춥니다"), modelCalled: true)
        }
        if root["is_error"] as? Bool == true || root["local_command"] as? String != "usage" {
            return RunResult(error: T("claude 가 /usage 를 실행하지 못했습니다"))
        }
        let text = root["result"] as? String ?? ""
        let limits = parseText(text, now: now)
        if !limits.isEmpty { return RunResult(limits: limits) }
        return RunResult(error: text.contains("Current ")
            ? T("/usage 결과 형식을 읽지 못했습니다(Claude Code 업데이트로 바뀌었을 수 있음)")
            : T("/usage 에 한도가 없습니다 — Claude 구독(Pro·Max·Team)으로 로그인했는지 확인"))
    }

    // 「Current session: 8% used · resets Nov 20, 3:10pm (Asia/Seoul)」「Current week (all models): 70% used · resets …」
    // 「Current week (Fable): 89% used · resets …」(모델별 주간 — 옛 판은 「(Sonnet only)」)
    // 2.1.347 부터는 「Current session: 37% used · 3h 16m of 5h · resets …」「… 64% used · day 3 of 7 · resets …」처럼 사이에 칸이 더 붙는다(건너뛴다)
    private static let usageLine = try! NSRegularExpression(
        pattern: #"^Current (?:(?<session>session)|week \((?<scope>[^)]+)\))\s*:\s*(?<used>\d+(?:\.\d+)?)\s*%\s*used(?:\s*·(?!\s*resets\s)[^·]*)*(?:\s*·\s*resets\s+(?<reset>.+?))?\s*$"#,
        options: [.caseInsensitive])

    /// 열쇠: five_hour, seven_day, 모델별 주간은 「seven_day:<모델>」(ClaudeReader.modelPrefix)
    static func parseText(_ text: String, now: Date) -> [String: (used: Double, reset: Double)] {
        var result: [String: (used: Double, reset: Double)] = [:]
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            let ns = line as NSString
            guard let m = usageLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            func group(_ name: String) -> String? {
                let r = m.range(withName: name)
                return r.location == NSNotFound ? nil : ns.substring(with: r)
            }
            let key: String
            if group("session") != nil { key = "five_hour" }
            else {
                var scope = (group("scope") ?? "").trimmingCharacters(in: .whitespaces)
                if scope.caseInsensitiveCompare("all models") == .orderedSame { key = "seven_day" }
                else {
                    if scope.lowercased().hasSuffix(" only") { scope = String(scope.dropLast(5)).trimmingCharacters(in: .whitespaces) }
                    guard !scope.isEmpty else { continue }
                    key = ClaudeReader.modelPrefix + scope
                }
            }
            guard let usedText = group("used"), let used = Double(usedText), used.isFinite else { continue }
            let reset = group("reset").flatMap { parseReset($0, now: now) } ?? 0
            result[key] = (used, reset)
        }
        return result
    }

    // 「Nov 20, 3:10pm (Asia/Seoul)」「Nov 22, 10am (Asia/Seoul)」「3:10pm」「Dec 1, 2027, 9:00am」
    private static let resetText = try! NSRegularExpression(
        pattern: #"^(?:(?<mon>[A-Za-z]{3})[A-Za-z]*\.?\s+(?<day>\d{1,2})(?:,\s*(?<year>\d{4}))?,?\s+(?:at\s+)?)?(?<h>\d{1,2})(?::(?<m>\d{2}))?\s*(?<ap>[ap]\.?m\.?)?\s*(?:\((?<tz>[^)]+)\))?$"#,
        options: [.caseInsensitive])

    /// 초기화 시각 글을 유닉스 초로. 해가 없으면 지금에 가장 가까운 앞날로, 날짜가 없으면 오늘(지났으면 내일)로 본다. 못 읽으면 nil.
    static func parseReset(_ text: String, now: Date) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let ns = trimmed as NSString
        guard let m = resetText.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ name: String) -> String? {
            let r = m.range(withName: name)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let zone = group("tz").flatMap { TimeZone(identifier: $0.trimmingCharacters(in: .whitespaces)) } ?? .current
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let local = calendar.dateComponents([.year, .month, .day], from: now)
        guard var hour = group("h").flatMap({ Int($0) }) else { return nil }
        let minute = group("m").flatMap { Int($0) } ?? 0
        if let ap = group("ap") {
            guard (1...12).contains(hour) else { return nil }
            hour = hour % 12 + (ap.lowercased().hasPrefix("p") ? 12 : 0)
        }
        guard hour <= 23, minute <= 59 else { return nil }
        var year = local.year ?? 2000, month = local.month ?? 1, day = local.day ?? 1
        let hasDate = group("mon") != nil
        if let mon = group("mon") {
            let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            guard let index = months.firstIndex(of: mon.lowercased()) else { return nil }
            month = index + 1
            guard let d = group("day").flatMap({ Int($0) }) else { return nil }
            day = d
        }
        let hasYear = group("year") != nil
        if let y = group("year").flatMap({ Int($0) }) { year = y }
        func at(_ y: Int, _ mo: Int, _ d: Int) -> Date? {
            var c = DateComponents(year: y, month: mo, day: d, hour: hour, minute: minute)
            c.timeZone = zone
            guard let date = calendar.date(from: c), calendar.component(.day, from: date) == d else { return nil }
            return date
        }
        guard var result = at(year, month, day) else { return nil }
        if !hasDate && result < now { result = result.addingTimeInterval(86_400) }  // 시각만 있으면 다음에 오는 그 시각
        else if hasDate && !hasYear && result < now.addingTimeInterval(-86_400), let next = at(year + 1, month, day) { result = next }  // 12월 → 1월
        return result.timeIntervalSince1970.rounded(.down)
    }

    /// 상태 표시줄 기록과 같은 모양으로 남긴다(바꿔치기로 써서 읽는 쪽이 반쯤 쓴 파일을 보지 않게)
    private static func save(_ limits: [String: (used: Double, reset: Double)], account: String) -> String? {
        let dir = cacheDir + "/claude"
        let temp = dir + "/.usage-command.\(getpid()).\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp"
        defer { try? FileManager.default.removeItem(atPath: temp) }
        do {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            var node: [String: Any] = [:], models: [String: Any] = [:]
            for (key, value) in limits {
                let window: [String: Any] = ["used_percentage": value.used, "resets_at": value.reset]
                if key.hasPrefix(ClaudeReader.modelPrefix) { models[String(key.dropFirst(ClaudeReader.modelPrefix.count))] = window }
                else { node[key] = window }
            }
            if !models.isEmpty { node["models"] = models }
            node["account"] = account
            node["source"] = "usage"
            try JSONSerialization.data(withJSONObject: node).write(to: URL(fileURLWithPath: temp))
            if ClaudeCodeAccount.identity() != account { return T("묻는 동안 계정이 바뀌었습니다") }
            guard rename(temp, resultPath) == 0 else { throw POSIXError(.EIO) }
            return nil
        } catch {
            return T("결과를 남기지 못했습니다: {0}", error.localizedDescription)
        }
    }

    private static func cleanOldTemps() {
        let dir = cacheDir + "/claude"
        let cutoff = Date().addingTimeInterval(-86_400)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        where name.hasPrefix(".usage-command.") && name.hasSuffix(".tmp") {
            let path = dir + "/" + name
            if let m = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date, m < cutoff {
                try? FileManager.default.removeItem(atPath: path)
            }
        }
    }

    /// 두 결과가 같은 값인지. 서버가 주는 초기화 시각은 같은 창이어도 1분쯤 오가므로 2분 안의 차이는 같은 것으로 본다.
    private static func sameLimits(_ a: [String: (used: Double, reset: Double)]?, _ b: [String: (used: Double, reset: Double)]?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        guard a.count == b.count else { return false }
        for (key, x) in a {
            guard let y = b[key], x.used == y.used, abs(x.reset - y.reset) <= 120 else { return false }
        }
        return true
    }

    /// 값이 바뀌었거나 실패했을 때만 한 줄 남긴다(같은 값·같은 실패가 이어지면 남기지 않는다). 256KB 를 넘으면 뒤쪽 절반만 남긴다.
    private static func log(reason: String, limits: [String: (used: Double, reset: Double)]?, error: String?, seconds: Double) {
        let skip = lock.withLock { () -> Bool in
            if error != nil ? error == lastLoggedError : (lastLoggedError == nil && sameLimits(limits, lastLoggedLimits)) { return true }
            lastLoggedError = error
            lastLoggedLimits = error == nil ? limits : nil
            return false
        }
        if skip { return }
        func name(_ key: String) -> String {
            key == "five_hour" ? "5시간" : key == "seven_day" ? "주간" : key.replacingOccurrences(of: ClaudeReader.modelPrefix, with: "주간 ")
        }
        func order(_ key: String) -> Int { key == "five_hour" ? 0 : key == "seven_day" ? 1 : 2 }
        let summary = error ?? (limits ?? [:]).sorted { (order($0.key), $0.key) < (order($1.key), $1.key) }.map { key, value -> String in
            var s = "\(name(key)) \(value.used.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never)))%"
            if value.reset > 0 { s += "(초기화 \(formatterPOSIX("MM-dd HH:mm").string(from: Date(timeIntervalSince1970: value.reset))))" }
            return s
        }.joined(separator: " · ")
        let line = "\(formatterPOSIX("yyyy-MM-dd HH:mm:ss").string(from: Date())) [\(reason)] \(summary) (\(String(format: "%.1f", seconds))초)\n"
        try? FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        if let size = (try? FileManager.default.attributesOfItem(atPath: logPath))?[.size] as? NSNumber, size.intValue > 256 * 1024,
           let text = try? String(contentsOfFile: logPath, encoding: .utf8) {
            let half = text.index(text.startIndex, offsetBy: text.count / 2)
            let rest = text[half...].firstIndex(of: "\n").map { String(text[text.index(after: $0)...]) } ?? ""
            try? rest.write(toFile: logPath, atomically: true, encoding: .utf8)
        }
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
        } else {
            try? Data(line.utf8).write(to: URL(fileURLWithPath: logPath))
        }
    }
}

/// 날짜를 늘 같은 모양으로(기록 파일용 — 고른 언어와 상관없이)
private func formatterPOSIX(_ format: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = format
    return f
}

/// Claude Code 가 응답할 때마다 대화 기록(~/.claude/projects/…/*.jsonl)에 바로 쓰는 것을 지켜본다 — CLI·데스크톱 앱 Code 탭 모두.
/// 바뀐 때만 적어 두고, 받는 쪽(창의 타이머)이 take() 로 가져가 /usage 를 묻는다. 폴더가 아직 없으면 ensure() 가 나중에 다시 건다.
final class ClaudeActivityWatcher {
    private var stream: FSEventStreamRef?
    private let lock = NSLock()
    private var first: Date?, last: Date?
    private let queue = DispatchQueue(label: "ai-usage.claude-activity")

    func ensure() {
        guard stream == nil else { return }
        let dir = homeDir + "/.claude/projects"
        guard FileManager.default.fileExists(atPath: dir) else { return }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<ClaudeActivityWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if list.contains(where: { $0.hasSuffix(".jsonl") }) || count == 0 { watcher.mark() }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let s = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [dir] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { return }
        FSEventStreamSetDispatchQueue(s, queue)
        if FSEventStreamStart(s) { stream = s } else { FSEventStreamInvalidate(s); FSEventStreamRelease(s) }
    }

    private func mark() {
        let now = Date()
        lock.withLock { if first == nil { first = now }; last = now }
    }

    /// 아직 가져가지 않은 활동(처음·마지막). 없으면 nil
    func pending() -> (first: Date, last: Date)? {
        lock.withLock { first.flatMap { f in last.map { (f, $0) } } }
    }

    /// 활동을 가져갔다(이제 /usage 를 묻는다)
    func take() { lock.withLock { first = nil; last = nil } }

    /// 지금 /usage 를 물을 때인지와 그 계기. 처음, 5분이 지났을 때, 또는 활동이 있었고 1분이 지났으며
    /// 활동이 5초 잠잠하거나(응답이 끝남) 30초 넘게 이어질 때(긴 작업 중에도 갱신)
    static func due(now: Date, lastAsked: Date?, pending: (first: Date, last: Date)?) -> String? {
        guard let asked = lastAsked else { return "시작" }
        if now.timeIntervalSince(asked) >= ClaudeUsageCommand.fallbackInterval { return "5분" }
        if let p = pending, now.timeIntervalSince(asked) >= ClaudeUsageCommand.minInterval,
           now.timeIntervalSince(p.last) >= 5 || now.timeIntervalSince(p.first) >= 30 { return "활동" }
        return nil
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}

/// Claude Code 가 로그인한 조직(~/.claude.json 의 oauthAccount.organizationUuid, 비밀값 아님).
/// 데스크톱 앱이 다른 계정이면 그 기록은 쓰지 않으려고 본다. 파일이 바뀔 때만 다시 읽는다.
enum ClaudeCodeAccount {
    private static var cached: (mtime: Date, org: String?, identity: String?)?

    /// Claude Code 에 로그인한 조직(데스크톱 앱 기록을 고를 때)
    static func organization() -> String? { read()?.org }

    /// Claude Code 에 로그인한 계정 — 「사용자 id|조직 id」. 한도는 계정마다 따로라 이것으로 값을 가른다(로그인 정보가 없으면 nil)
    static func identity() -> String? { read()?.identity }

    private static func read() -> (org: String?, identity: String?)? {
        let path = homeDir + "/.claude.json"
        guard let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { return nil }
        if let cached, cached.mtime == mtime { return (cached.org, cached.identity) }
        var org: String?, identity: String?
        if let data = FileManager.default.contents(atPath: path),
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let account = root["oauthAccount"] as? [String: Any] {
            org = account["organizationUuid"] as? String
            let user = account["accountUuid"] as? String
            if user != nil || org != nil { identity = "\(user ?? "")|\(org ?? "")" }
        }
        cached = (mtime, org, identity)
        return (org, identity)
    }
}

/// 계정을 바꾼 때를 기억한다(~/.cache/ai-usage/accounts.json). 어느 계정 값인지 적혀 있지 않은 기록은
/// 마지막으로 계정이 바뀐 뒤에 쓰인 것만 지금 계정 값으로 본다. 처음 보는 계정이면 바뀐 때를 모르니 다 쓴다.
enum AccountSwitch {
    static let path = homeDir + "/.cache/ai-usage/accounts.json"
    private static let lock = NSLock()

    /// kind(claude·codex)의 지금 계정이 id 일 때, 그 계정으로 바뀐 시각
    static func since(_ kind: String, id: String?, now: Date = Date()) -> Date {
        guard let id else { return .distantPast }
        lock.lock()
        defer { lock.unlock() }
        var root = (FileManager.default.contents(atPath: path)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        let saved = root[kind] as? [String: Any]
        if let saved, saved["id"] as? String == id { return Date(timeIntervalSince1970: number(saved["since"]) ?? 0) }
        let since = saved == nil ? Date.distantPast : now  // 처음이면 바뀐 때를 모른다
        root[kind] = ["id": id, "since": saved == nil ? 0 : now.timeIntervalSince1970]
        if let data = try? JSONSerialization.data(withJSONObject: root) {
            try? FileManager.default.createDirectory(atPath: homeDir + "/.cache/ai-usage", withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return since
    }
}

/// Claude Code 상태 표시줄이 이 앱에 걸려 있는지 보고, 안 걸렸거나 끊겼으면 건다(설치.sh 와 같은 claude-settings.js 로).
enum ClaudeCodeLink {
    enum State { case noClaudeCode, notConnected, broken, connected }

    static let claudeDir = homeDir + "/.claude"
    static let settingsPath = claudeDir + "/settings.json"
    static let wrapperPath = claudeDir + "/ai-usage-statusline.sh"
    static let originalPath = claudeDir + "/ai-usage-statusline.original.json"
    /// 상태 표시줄이 마지막으로 돈 때와 한도 값(rate_limits)이 왔는지 — 값이 안 나올 때 이유를 말하려고 남긴다
    static let seenPath = homeDir + "/.cache/ai-usage/claude-statusline.json"

    static func command() -> String? {
        guard let data = FileManager.default.contents(atPath: settingsPath),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (root["statusLine"] as? [String: Any])?["command"] as? String
    }

    static func state() -> State {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: claudeDir, isDirectory: &isDir), isDir.boolValue else { return .noClaudeCode }
        guard let command = command(), !command.isEmpty else { return .notConnected }
        let fm = FileManager.default
        if command.contains("ai-usage-statusline.sh") {  // 쓰던 상태 표시줄을 감싼 경우
            guard fm.isExecutableFile(atPath: wrapperPath),
                  let script = try? String(contentsOfFile: wrapperPath, encoding: .utf8),
                  let bin = appPath(in: script) else { return .broken }
            return appExists(bin) ? .connected : .broken
        }
        if command.contains("AIUsagePet") {
            guard let bin = appPath(in: command) else { return .broken }
            return appExists(bin) ? .connected : .broken
        }
        // 직접 만든 상태 표시줄 스크립트가 같은 곳(~/.cache/ai-usage)에 남기면 연결된 것으로 본다
        if let script = scriptPath(command), let text = try? String(contentsOfFile: script, encoding: .utf8),
           text.contains("ai-usage") {
            return .connected
        }
        return .notConnected
    }

    /// `"…/AIUsagePet" --statusline` 의 경로. 직접 다른 명령과 이어 쓴 것도 알아보게 셸이 한 낱말로 보는 부분(따옴표·`\ ` 섞임)을 통째로 읽는다
    /// (claude-settings.js 의 appToken 과 같은 규칙)
    static func appPath(in text: String) -> String? {
        let token = #"("[^"\n]*"|'[^'\n]*'|\\.|[^\s"'\\|;&<>()])+(?=[ \t]+--statusline)"#
        guard let range = text.range(of: token, options: .regularExpression), text[range].contains("AIUsagePet") else { return nil }
        var path = text[range].replacingOccurrences(of: #""([^"\n]*)"|'([^'\n]*)'|\\(.)"#, with: "$1$2$3", options: .regularExpression)
        if path.hasPrefix("~/") { path = homeDir + path.dropFirst(1) }
        if path.hasPrefix("$HOME/") { path = homeDir + path.dropFirst(5) }
        return path
    }

    /// 그 경로에 앱이 있는지. `/` 로 시작하지 않으면(PATH 나 다른 변수로 적음) 확인할 수 없으니 있는 것으로 보고 고치지 않는다
    private static func appExists(_ path: String) -> Bool {
        !path.hasPrefix("/") || FileManager.default.isExecutableFile(atPath: path)
    }

    /// `~/.claude/statusline.sh`, `bash ~/x.sh` 같은 명령에서 스크립트 파일
    static func scriptPath(_ command: String) -> String? {
        let words = command.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard var word = words.first(where: { !["bash", "sh", "zsh", "/bin/bash", "/bin/sh", "/bin/zsh"].contains($0) }) else { return nil }
        word = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        if word.hasPrefix("~/") { word = homeDir + word.dropFirst(1) }
        if word.hasPrefix("$HOME/") { word = homeDir + word.dropFirst(5) }
        return word.hasPrefix("/") ? word : nil
    }

    /// Claude 칸에 값이 하나도 없을 때 보일 이유
    static func emptyMessage() -> String {
        switch state() {
        case .noClaudeCode:
            return T("Claude Code 나 Claude 데스크톱 앱을 쓰면 표시됩니다")
        case .notConnected:
            return T("Claude Code 에 연결되지 않았습니다 — 오른쪽 클릭 → 「Claude Code 에 연결」")
        case .broken:
            return T("Claude Code 연결이 끊겼습니다 — 오른쪽 클릭 → 「Claude Code 에 연결」")
        case .connected:
            if let data = FileManager.default.contents(atPath: seenPath),
               let seen = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               seen["limits"] as? Bool == false {
                return T("Claude Code 가 한도 값을 보내지 않습니다 — Claude 구독(Pro·Max·Team)으로 로그인했는지, Claude Code 가 최신인지 확인")
            }
            return T("Claude Code 에서 한 번 대화하면 표시됩니다")
        }
    }

    /// claude-settings.js install 을 돌린다. 결과 한 단어(new·wrapped·repaired·already·error:…)를 돌려준다.
    @discardableResult
    static func connect() -> String {
        guard let script = Bundle.main.path(forResource: "claude-settings", ofType: "js"),
              let bin = Bundle.main.executablePath else { return "error:" + T("앱 안에 claude-settings.js 가 없습니다") }
        try? FileManager.default.createDirectory(atPath: claudeDir, withIntermediateDirectories: true)
        let stamp = makeFormatter("yyyyMMdd-HHmmss").string(from: Date())
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", script, "install", settingsPath, bin, wrapperPath, originalPath,
                             "\(settingsPath).bak-\(stamp)"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        do { try process.run() } catch { return "error:" + T("osascript 를 실행하지 못했습니다") }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if FileManager.default.fileExists(atPath: wrapperPath) { chmod(wrapperPath, 0o755) }  // 새로 쓴 감싸는 스크립트는 실행 권한이 없다
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - ChatGPT(Codex)

final class CodexReader {
    private var lastLogKey = ""
    private(set) var fetching = false
    private var account: String?
    private var logAccounts: [String: String?] = [:]  // 기록 파일 → 만든 계정(파일마다 한 번만 읽는다)
    private(set) var fromLog: ProviderSnapshot?
    private(set) var fromServer: ProviderSnapshot?
    private(set) var serverError: String?
    private(set) var serverCheckedAt: Date?

    /// 기록과 서버 가운데 더 나중에 확인한 값을 쓴다
    var current: ProviderSnapshot {
        let both = [fromLog, fromServer].compactMap { $0 }
        if let best = both.max(by: { ($0.observedAt ?? .distantPast) < ($1.observedAt ?? .distantPast) }) { return best }
        return ProviderSnapshot(message: serverError ?? T("Codex 한도를 읽는 중…"))
    }

    /// Codex 를 쓰는 동안 기록 파일에 찍히는 최신 한도(파일이 바뀌었을 때만 다시 읽는다).
    /// 지금 로그인한 계정(~/.codex/auth.json 의 account_id)이 만든 기록만 쓴다. 계정이 바뀌었으면 true —
    /// 앞 계정 값은 버렸으니 부른 쪽이 서버에 바로 다시 묻는다.
    @discardableResult
    func readLog(now: Date = Date()) -> Bool {
        let me = Self.currentAccount()
        var switched = false
        if me != account {
            switched = account != nil  // 다른 계정으로 바꿨거나 로그아웃: 앞 계정 값을 버린다
            fromLog = nil; fromServer = nil; serverError = nil
            account = me
        }
        let since = AccountSwitch.since("codex", id: me, now: now)
        let files = Self.recentRolloutFiles(now: now)
        guard let newest = files.first else { return switched }
        let key = "\(newest.path)|\(newest.mtime.timeIntervalSince1970)|\(me ?? "")"
        guard key != lastLogKey else { return switched }
        lastLogKey = key
        logAccounts = logAccounts.filter { path, _ in files.contains { $0.path == path } }
        // 파일은 한도 말고 다른 줄로도 바뀐다: 여러 대화를 같이 쓰면 가장 나중에 바뀐 파일이 아니라 가장 나중에 찍힌 한도를 쓴다
        var latest: ProviderSnapshot?
        for file in files.prefix(10) {
            if let at = latest?.observedAt, file.mtime <= at { break }  // 이 뒤 파일들에는 더 나중 값이 있을 수 없다
            if logAccounts[file.path] == nil { logAccounts[file.path] = .some(Self.creatorAccount(inLog: file.path)) }
            if let owner = logAccounts[file.path] ?? nil {
                if owner != me { continue }  // 다른 계정으로 쓴 기록(로그아웃·API 키면 어느 계정 것도 아니다)
            } else if file.mtime < since {
                continue  // 계정이 안 적힌 기록은 계정을 바꾼 뒤 것만
            }
            if let snap = Self.lastLimits(inLog: file.path, mtime: file.mtime, owner: logAccounts[file.path] ?? nil),
               (snap.observedAt ?? .distantPast) > (latest?.observedAt ?? .distantPast) { latest = snap }
        }
        fromLog = latest
        return switched
    }

    /// 지금 Codex 에 로그인한 ChatGPT 계정(auth.json 의 tokens.account_id 만 읽는다). API 키 로그인이면 nil
    static func currentAccount() -> String? {
        guard let data = FileManager.default.contents(atPath: homeDir + "/.codex/auth.json"),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return (root["tokens"] as? [String: Any])?["account_id"] as? String
    }

    /// Only the session metadata payload identifies the account that produced this log.
    static func creatorAccount(inLog path: String) -> String? {
        guard let file = fopen(path, "r") else { return nil }
        var buffer: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(buffer); fclose(file) }
        let count = getline(&buffer, &capacity, file)
        guard count > 0, let buffer, buffer[count - 1] == 10,
              let meta = (try? JSONSerialization.jsonObject(with: Data(bytes: buffer, count: count))) as? [String: Any],
              meta["type"] as? String == "session_meta" else { return nil }
        return (meta["payload"] as? [String: Any])?["creator_account_id"] as? String
    }

    func refreshServer(retry: Bool = true, done: @escaping () -> Void) {
        guard !fetching else { return }
        fetching = true
        let owner = Self.currentAccount()
        DispatchQueue.global(qos: .utility).async {
            let result = Self.fetchServerSync()
            DispatchQueue.main.async {
                self.fetching = false
                let applied = self.applyServer(result, owner: owner)
                done()
                if !applied && retry { self.refreshServer(retry: false, done: done) }
            }
        }
    }

    func readServerSync() {
        for _ in 0..<2 {
            let owner = Self.currentAccount()
            if applyServer(Self.fetchServerSync(), owner: owner) { break }
        }
    }

    private func applyServer(_ result: (snapshot: ProviderSnapshot?, error: String?), owner: String?) -> Bool {
        guard owner == Self.currentAccount() else { readLog(); return false }
        serverCheckedAt = Date()
        if var snap = result.snapshot {
            if let at = snap.observedAt {
                snap.observations = UsageEvent.windows(snap.windows, at: at, provider: "codex", id: owner, source: "codex-server")
            }
            fromServer = snap
            serverError = nil
        } else {
            serverError = result.error
        }
        return true
    }

    static func windows(from limits: [String: Any]) -> [LimitWindow] {
        var out: [LimitWindow] = []
        for key in ["primary", "secondary"] {
            guard let w = limits[key] as? [String: Any], let used = number(w["usedPercent"] ?? w["used_percent"]) else { continue }
            let rawMinutes = number(w["windowDurationMins"] ?? w["window_minutes"]) ?? 0
            guard used.isFinite, (0...Double(Int32.max)).contains(rawMinutes) else { continue }
            let minutes = Int(rawMinutes)
            let reset = number(w["resetsAt"] ?? w["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            out.append(LimitWindow(id: key, minutes: minutes, usedPercent: used, resetsAt: reset))
        }
        return out.sorted { $0.minutes < $1.minutes }
    }

    /// 오늘·어제 날짜 폴더의 rollout 기록, 최근 것부터
    static func recentRolloutFiles(now: Date = Date()) -> [(path: String, mtime: Date)] {
        let fm = FileManager.default
        let cal = Calendar.current
        var files: [(path: String, mtime: Date)] = []
        for back in 0...1 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let dir = homeDir + String(format: "/.codex/sessions/%04ld/%02ld/%02ld", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                let path = dir + "/" + name
                if let mtime = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                    files.append((path, mtime))
                }
            }
        }
        return files.sorted { $0.mtime > $1.mtime }
    }

    static func lastLimits(inLog path: String, mtime: Date, owner: String?) -> ProviderSnapshot? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 2_000_000 ? size - 2_000_000 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let marker = Data("\"rate_limits\"".utf8)
        for line in data.split(separator: 0x0A).reversed() where line.range(of: marker) != nil {
            guard let event = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                  let payload = event["payload"] as? [String: Any],
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }
            if let id = limits["limit_id"] as? String, id != "codex" { continue }
            let windows = windows(from: limits)
            if windows.isEmpty { continue }
            let eventAt = (event["timestamp"] as? String).flatMap(parseDate)
            let rows = eventAt.map { UsageEvent.windows(windows, at: $0, provider: "codex", id: owner, source: "codex-rollout") } ?? []
            return ProviderSnapshot(observations: rows, windows: windows,
                                    observedAt: (event["timestamp"] as? String).flatMap(parseDate) ?? mtime,
                                    plan: planName(limits["plan_type"] as? String))
        }
        return nil
    }

    /// codex 를 까는 방법마다 놓이는 곳(독립 설치·Homebrew·npm·nvm·ChatGPT 앱에 들어 있는 것) 가운데 먼저 있는 것
    static func codexExecutable() -> String? {
        let home = homeDir
        var candidates = [home + "/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
                          home + "/.codex/packages/standalone/current/bin/codex",
                          home + "/.npm-global/bin/codex", home + "/.volta/bin/codex", home + "/.bun/bin/codex"]
        let nvm = home + "/.nvm/versions/node"
        for version in ((try? FileManager.default.contentsOfDirectory(atPath: nvm)) ?? []).sorted().reversed() {
            candidates.append("\(nvm)/\(version)/bin/codex")
        }
        candidates.append("/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex")
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// `codex app-server` 를 잠깐 띄워 account/rateLimits/read 로 지금 한도를 묻는다(인증은 codex 가 알아서 한다)
    static func fetchServerSync() -> (snapshot: ProviderSnapshot?, error: String?) {
        guard let exe = codexExecutable() else { return (nil, T("codex 명령을 찾지 못했습니다")) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["app-server"]
        process.currentDirectoryURL = URL(fileURLWithPath: homeDir)
        // Dock 에서 연 앱은 PATH 가 짧다. npm 으로 깐 codex 는 node 스크립트라 같은 폴더의 node 를 찾을 수 있게 앞에 붙인다.
        var env = ProcessInfo.processInfo.environment
        let exeDir = (exe as NSString).deletingLastPathComponent
        env["PATH"] = [exeDir, "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"].joined(separator: ":")
        process.environment = env
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return (nil, T("codex 를 실행하지 못했습니다")) }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: killer)
        defer {
            killer.cancel()
            try? input.fileHandleForWriting.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }

        var buffer = Data()
        func send(_ line: String) -> Bool {
            (try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))) != nil
        }
        func receive(id: Int) -> [String: Any]? {
            while true {
                if let newline = buffer.firstIndex(of: 0x0A) {
                    let line = buffer.subdata(in: buffer.startIndex..<newline)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    if let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
                       message["method"] == nil, (message["id"] as? NSNumber)?.intValue == id {
                        return message
                    }
                    continue
                }
                let chunk = output.fileHandleForReading.availableData
                if chunk.isEmpty { return nil }  // 끝났거나 20초가 지나 끊었다
                buffer.append(chunk)
            }
        }

        guard send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"ai-usage-widget","version":"1.0"}}}"#),
              receive(id: 1) != nil else { return (nil, T("codex 가 응답하지 않습니다")) }
        _ = send(#"{"method":"initialized"}"#)
        guard send(#"{"id":2,"method":"account/rateLimits/read"}"#),
              let response = receive(id: 2) else { return (nil, T("codex 가 응답하지 않습니다")) }
        guard let result = response["result"] as? [String: Any] else {
            return (nil, T("Codex 한도를 읽지 못했습니다(로그인 확인)"))
        }
        let byId = result["rateLimitsByLimitId"] as? [String: Any]
        let limits = (byId?["codex"] as? [String: Any]) ?? (result["rateLimits"] as? [String: Any]) ?? [:]
        var snap = ProviderSnapshot(windows: windows(from: limits), observedAt: Date(),
                                    plan: planName(limits["planType"] as? String))
        if snap.windows.isEmpty { snap.message = T("표시할 한도가 없습니다") }
        return (snap, nil)
    }
}

// MARK: - Gemini(Antigravity)

/// Antigravity CLI(`agy`)의 `/quota` 로 Gemini 한도를 묻는다(Windows 판 GeminiQuota 와 같은 규칙).
/// /quota 는 모델을 부르지 않는 agy 안의 명령이라 한도를 쓰지 않고 대화 기록도 남기지 않는다. 인증은 agy 가 알아서 한다(토큰을 읽지 않는다).
/// 혹시 모델을 불렀으면(num_turns·토큰 > 0) 다시는 부르지 않게 끄고(~/.cache/ai-usage/gemini-quota-disabled) 이유를 보인다.
/// 로그인 전에는 띄우지 않는다(로그인 창이 뜨지 않게): agy 가 로그인 정보를 두는 키체인 항목(서비스 gemini · 계정 antigravity)이
/// 있는지만 본다 — 비밀값은 읽지 않는다.
/// agy 는 실행마다 ~/.gemini/antigravity-cli/log 에 기록 파일을 하나씩 만든다 → --log-file 로 우리 폴더의 한 파일에 쓰게 하고,
/// 그 기록의 「applyAuthResult: email=…」로 어느 계정 값인지 안다. 이메일은 남기지 않고 SHA-256 만 gemini.json 에 남긴 뒤 기록 파일은 지운다.
/// 받은 값은 ~/.cache/ai-usage/gemini.json 에 남겨 앱을 다시 켜거나 --print·시험 명령이 같은 값을 읽는다.
/// 시험: AIUSAGE_AGY=<가짜 agy> 로 실행 파일을, AIUSAGE_GEMINI_LOGIN=0|1 로 로그인 여부를 정한다.
enum GeminiQuota {
    static var cacheDir: String { homeDir + "/.cache/ai-usage" }
    static var resultPath: String { cacheDir + "/gemini.json" }
    static var logPath: String { cacheDir + "/gemini-agy.log" }
    static var disabledPath: String { cacheDir + "/gemini-quota-disabled" }
    static var workDir: String { cacheDir + "/gemini-quota" }
    static let historySource = "gemini-quota"
    /// Antigravity 안의 다른 회사 모델(Claude·GPT) 한도 — 모델별 한도 줄로 보인다
    static let otherModels = "Claude·GPT"
    private static let timeout: TimeInterval = 45

    private static let lock = NSLock()
    private static var running = false
    private static var processStopReason: String?
    private(set) static var lastCheckedAt: Date?
    private(set) static var lastError: String?

    /// agy 를 까는 곳(공식 설치 스크립트는 ~/.local/bin). cmux 의 agy 감싸개(셸 스크립트)는 건너뛴다
    static func findAgy() -> String? {
        let env = ProcessInfo.processInfo.environment
        if let forced = env["AIUSAGE_AGY"] { return FileManager.default.isExecutableFile(atPath: forced) ? forced : nil }
        var candidates = [homeDir + "/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        for dir in (env["PATH"] ?? "").split(separator: ":") { candidates.append(String(dir) + "/agy") }
        return candidates.first { $0.range(of: ".app/") == nil && FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// agy 로 로그인했는지(키체인 항목이 있는지만 — 비밀값은 읽지 않는다)
    static func loggedIn() -> Bool {
        if let forced = ProcessInfo.processInfo.environment["AIUSAGE_GEMINI_LOGIN"] { return forced == "1" }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "gemini",
                                    kSecAttrAccount as String: "antigravity", kSecMatchLimit as String: kSecMatchLimitOne,
                                    kSecReturnAttributes as String: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        return status == errSecSuccess || status == errSecInteractionNotAllowed
    }

    /// 물어도 되는지. 안 되면 그 이유(창에 보일 글)
    static func blockedReason() -> String? {
        if let reason = lock.withLock({ processStopReason }) { return reason }
        if FileManager.default.fileExists(atPath: disabledPath) {
            return T("꺼짐 — /quota 가 모델을 불러 멈췄습니다({0} 를 지우면 다시 켜짐)", disabledPath)
        }
        if findAgy() == nil { return T("Antigravity CLI(agy)를 찾지 못했습니다") }
        if !loggedIn() { return T("Antigravity 로그인이 필요합니다 — 터미널에서 agy 를 한 번 실행해 로그인하세요") }
        return nil
    }

    /// 묻고 결과를 남긴다(호출한 스레드에서 끝날 때까지). 성공하면 nil, 아니면 이유. 이미 묻는 중이면 nil.
    @discardableResult
    static func fetch() -> String? {
        if let blocked = blockedReason() { lock.withLock { lastError = blocked }; return blocked }
        let busy = lock.withLock { () -> Bool in
            if running { return true }
            running = true
            return false
        }
        if busy { return nil }
        defer { lock.withLock { running = false } }
        let result = run()
        var error = result.error
        if result.modelCalled {
            do {
                try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
                let stamp = formatterPOSIX("yyyy-MM-dd HH:mm:ss").string(from: Date())
                try Data("\(stamp) /quota 가 모델을 불렀다(num_turns·토큰 > 0). 이 파일을 지우면 다시 묻는다.\n".utf8)
                    .write(to: URL(fileURLWithPath: disabledPath))
            } catch let e {
                let message = T("/quota 가 모델을 불러 이 실행에서 중지했습니다. 중지 파일을 저장하지 못했습니다: {0}", e.localizedDescription)
                error = message
                lock.withLock { processStopReason = message }
            }
        } else if error == nil, let windows = result.windows {
            error = save(windows, account: result.account, at: Date())
        }
        lock.withLock { lastCheckedAt = Date(); lastError = error }
        return error
    }

    struct Window { let id: String; let minutes: Int; let used: Double; let reset: Double; let name: String? }

    struct RunResult {
        var windows: [Window]?
        var account: String?
        var error: String?
        var modelCalled = false
    }

    private static func run() -> RunResult {
        guard let exe = findAgy() else { return RunResult(error: T("Antigravity CLI(agy)를 찾지 못했습니다")) }
        do { try FileManager.default.createDirectory(atPath: workDir, withIntermediateDirectories: true) }
        catch { return RunResult(error: T("agy 를 실행하지 못했습니다")) }
        try? FileManager.default.removeItem(atPath: logPath)
        defer { try? FileManager.default.removeItem(atPath: logPath) }  // 이메일이 적힌 기록을 남기지 않는다
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = ["-p", "/quota", "--output-format", "json", "--print-timeout", "30s", "--log-file", logPath]
        process.currentDirectoryURL = URL(fileURLWithPath: workDir)
        var env = ProcessInfo.processInfo.environment
        // agy 는 마지막 확인이 15분 넘었으면 물을 때마다 뒤에서 업데이트 도우미(agy --bg-updater)를 띄운다.
        // 업데이트는 이 앱이 쉬는 틈에 `agy update` 로 하므로 여기서는 끈다(Windows 판과 같다)
        env["AGY_CLI_DISABLE_AUTO_UPDATE"] = "true"
        env["PATH"] = ([(exe as NSString).deletingLastPathComponent] + (env["PATH"] ?? "").split(separator: ":").map(String.init)
                       + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice  // 입력을 기다리지 않게
        do { try process.run() } catch { return RunResult(error: T("agy 를 실행하지 못했습니다")) }
        var output = Data()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .utility).async {
            output = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if reading.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            kill(process.processIdentifier, SIGKILL)
            _ = reading.wait(timeout: .now() + 2)
            return RunResult(error: T("agy 가 응답하지 않습니다"))
        }
        process.waitUntilExit()
        var result = parse(output)
        if result.error == nil { result.account = accountInLog() }
        return result
    }

    /// agy 가 남긴 기록에서 로그인한 계정(이메일의 SHA-256 — 이메일 자체는 남기지 않는다)
    private static func accountInLog() -> String? {
        guard let text = try? String(contentsOfFile: logPath, encoding: .utf8),
              let range = text.range(of: #"applyAuthResult: email=[^,\s]+"#, options: .regularExpression) else { return nil }
        let email = text[range].dropFirst("applyAuthResult: email=".count).lowercased()
        return SHA256.hash(data: Data(email.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `agy -p /quota --output-format json` 의 출력을 읽는다(시험할 수 있게 따로 둔다)
    static func parse(_ output: Data) -> RunResult {
        var root: [String: Any]?
        for raw in output.split(separator: 0x0A).reversed() {
            guard raw.first == UInt8(ascii: "{"), let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else { continue }
            root = obj
            break
        }
        guard let root else { return RunResult(error: T("agy 의 답을 읽지 못했습니다")) }
        let usage = root["usage"] as? [String: Any]
        if (number(root["num_turns"]) ?? 0) > 0 || (number(usage?["total_tokens"]) ?? 0) > 0 {
            return RunResult(error: T("/quota 가 모델을 불렀습니다 — 한도를 쓰지 않도록 멈춥니다"), modelCalled: true)
        }
        let groups = ((root["command"] as? [String: Any])?["data"] as? [String: Any])?["groups"] as? [[String: Any]]
        guard root["status"] as? String == "SUCCESS", let groups else {
            let text = "\(root["error"] ?? "") \(root["response"] ?? "")".lowercased()
            if ["auth", "login", "sign in", "credential"].contains(where: text.contains) {
                return RunResult(error: T("Antigravity 로그인이 필요합니다 — 터미널에서 agy 를 한 번 실행해 로그인하세요"))
            }
            return RunResult(error: T("Antigravity 한도를 읽지 못했습니다(agy 업데이트로 바뀌었을 수 있음)"))
        }
        var windows: [Window] = []
        for group in groups {
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            // Gemini 모델 묶음이 칸의 기본 줄, 나머지(Claude·GPT 등)는 모델별 한도 줄
            let main = buckets.contains { ($0["id"] as? String ?? "").hasPrefix("gemini") }
            let groupName = group["name"] as? String ?? ""
            let name: String? = main ? nil : (groupName.contains("Claude") && groupName.contains("GPT")) ? otherModels
                : groupName.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
            for bucket in buckets {
                guard let id = bucket["id"] as? String, let remaining = number(bucket["remaining_fraction"]), remaining.isFinite else { continue }
                let window = (bucket["window"] as? String ?? "").lowercased()
                let minutes = window == "5h" || id.hasSuffix("-5h") ? 300 : window == "weekly" || id.hasSuffix("-weekly") ? 10_080 : 0
                guard minutes > 0 else { continue }
                // 아직 안 쓴 창은 초기화 시각이 1970-01-01 로 온다 → 모름
                let reset = (bucket["reset_time"] as? String).flatMap(parseDate).map(\.timeIntervalSince1970) ?? 0
                let used = max(0, min(100, (1 - remaining) * 100))
                windows.append(Window(id: id, minutes: minutes, used: (used * 10_000).rounded() / 10_000,
                                      reset: reset > 946_684_800 ? reset : 0, name: name?.isEmpty == true ? groupName : name))
            }
        }
        if windows.isEmpty { return RunResult(error: T("표시할 한도가 없습니다")) }
        return RunResult(windows: windows)
    }

    /// 바꿔치기로 써서 읽는 쪽이 반쯤 쓴 파일을 보지 않게
    private static func save(_ windows: [Window], account: String?, at: Date) -> String? {
        let temp = cacheDir + "/.gemini.\(getpid()).\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()).tmp"
        defer { try? FileManager.default.removeItem(atPath: temp) }
        do {
            try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
            let node: [String: Any] = [
                "account": account ?? NSNull(), "at": at.timeIntervalSince1970,
                "windows": windows.map { w -> [String: Any] in
                    var o: [String: Any] = ["id": w.id, "minutes": w.minutes, "used_percentage": w.used, "resets_at": w.reset]
                    if let name = w.name { o["name"] = name }
                    return o
                },
            ]
            try JSONSerialization.data(withJSONObject: node, options: [.sortedKeys]).write(to: URL(fileURLWithPath: temp))
            guard rename(temp, resultPath) == 0 else { throw POSIXError(.EIO) }
            return nil
        } catch {
            return T("결과를 남기지 못했습니다: {0}", error.localizedDescription)
        }
    }

    /// 마지막으로 받은 값의 계정(gemini.json — 로그아웃했으면 nil)
    static func account() -> String? {
        guard loggedIn(), let root = readJSONObject(resultPath) else { return nil }
        return root["account"] as? String
    }

    /// gemini.json → 창에 보일 값. 로그인이 풀렸으면 옛 값 대신 이유를 보인다
    static func read(now: Date) -> ProviderSnapshot {
        var snap = ProviderSnapshot()
        snap.source = T("Antigravity /quota")
        if let blocked = blockedReason() {
            snap.message = blocked
            return snap
        }
        guard let root = readJSONObject(resultPath), let at = number(root["at"]) else {
            snap.message = lock.withLock { lastError } ?? T("Gemini 한도를 읽는 중…")
            return snap
        }
        let observed = Date(timeIntervalSince1970: at)
        let account = root["account"] as? String
        for w in root["windows"] as? [[String: Any]] ?? [] {
            guard let id = w["id"] as? String, let minutes = number(w["minutes"]), let used = number(w["used_percentage"]) else { continue }
            let reset = number(w["resets_at"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            let name = w["name"] as? String
            let window = LimitWindow(id: id, minutes: Int(minutes), usedPercent: used, resetsAt: reset, name: name, qualify: name != nil)
            snap.windows.append(window)
            let rows = UsageEvent.windows([window], at: observed, provider: "gemini", id: account, source: historySource)
            if let name { snap.modelObservations += rows.map { ModelRow(model: name, event: $0) } }
            else { snap.observations += rows }
        }
        // 기본 줄(5시간 → 주간) 다음에 모델별 줄
        snap.windows.sort { ($0.name != nil ? 1 : 0, $0.minutes) < ($1.name != nil ? 1 : 0, $1.minutes) }
        snap.observedAt = observed
        if snap.windows.isEmpty { snap.message = T("표시할 한도가 없습니다") }
        return snap
    }
}

// MARK: - 세션 (지금 켜 둔 Claude Code·Codex·Gemini(Antigravity) 작업이 작업 중인지, 내 입력을 기다리는지, 끝났는지) — Windows 판 Sessions.cs 와 같은 규칙

/// 창에 놓는 순서도 이 순서: 입력 필요 → 작업 중 → 작업 완료 → 알 수 없음
enum SessionState: Int {
    case waiting, working, done, unknown
}

enum SessionTool {
    case claude, codex, gemini

    var title: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        }
    }
}

struct AgentSession: Identifiable {
    let id: String
    let tool: SessionTool
    let name: String
    let cwd: String
    let state: SessionState
    let since: Date  // 작업 중이면 시작한 때, 그 밖에는 그 상태가 된 때
    var background = false  // 답은 마쳤지만 뒤에서 명령이 아직 도는 Claude 세션
    var aborted = false  // 중단됐거나 끝 표시 없이 꺼진 Codex 작업(작업 완료로 보이고 메뉴에 「(중단됨)」)
    var titled = false  // Codex 앱이 붙인 대화 제목을 이름으로 쓴다
    var link: String?  // 그 대화를 여는 링크(Claude 데스크톱 앱 claude://…/epitaxy/local_…, Codex 앱 codex://threads/<id>)
    var pid: pid_t?  // 그 세션을 돌리는 프로세스(링크가 없는 터미널 세션은 그 터미널 앱을 앞으로)
}

/// 상태 순서대로, 같은 상태에서는 최근에 바뀐 것부터
func sortSessions(_ list: [AgentSession]) -> [AgentSession] {
    list.sorted { a, b in
        a.state.rawValue != b.state.rawValue ? a.state.rawValue < b.state.rawValue : a.since > b.since
    }
}

/// 한 번만 읽고 끝나는 쪽(--print·--sessions·--snapshot)이 쓰는 세션 목록
func readSessionsOnce(now: Date) -> [AgentSession] {
    sortSessions(ClaudeSessionReader().read(now: now) + CodexSessionReader().read(now: now) + GeminiSessionReader().read(now: now))
}

/// 보일 줄: 8개까지, 넘으면 7줄과 「외 N개」
let sessionMaxRows = 8
func visibleSessions(_ list: [AgentSession]) -> (shown: [AgentSession], hidden: Int) {
    list.count <= sessionMaxRows ? (list, 0) : (Array(list.prefix(sessionMaxRows - 1)), list.count - sessionMaxRows + 1)
}

func readJSONObject(_ path: String) -> [String: Any]? {
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}

/// 실행 중인 프로세스의 실행 파일 경로(없으면 nil)
func executablePath(_ pid: pid_t) -> String? {
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
    return String(cString: buffer)
}

/// 프로세스가 시작한 때(없으면 nil)
func processStart(_ pid: pid_t) -> Date? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
}

/// 부모 프로세스(없으면 nil)
func parentProcess(_ pid: pid_t) -> pid_t? {
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
    let parent = pid_t(info.pbi_ppid)
    return parent > 1 && parent != pid ? parent : nil
}

/// 파일 끝에서 최대 maxBytes 만큼을 줄 단위로(맨 앞의 잘린 줄은 버림)
func tailLines(_ path: String, maxBytes: UInt64) -> [Data] {
    guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? handle.close() }
    let size = (try? handle.seekToEnd()) ?? 0
    let start = size > maxBytes ? size - maxBytes : 0
    try? handle.seek(toOffset: start)
    guard let data = try? handle.readToEnd() else { return [] }
    var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
    if start > 0, !lines.isEmpty { lines.removeFirst() }
    return lines.map { Data($0) }
}

/// 대화 기록 끝에서 읽은 것
struct TranscriptTail {
    var turnEndedAt: Date?  // 마지막 차례가 끝난 시각(turn_duration)
    var promptAt: Date?     // 차례가 아직 안 끝났으면 그 차례를 연 내 말의 시각
    var title: String?      // /rename 으로 붙인 이름(custom-title), 없으면 Claude 가 붙인 제목(ai-title)
}

/// Claude Code 는 실행 중인 세션마다 ~/.claude/sessions/<pid>.json 에 상태를 남긴다
/// (status: busy·shell=작업 중, waiting·blocked=입력 필요, idle=작업 완료). 터미널 CLI 와 데스크톱 앱 Code 탭 세션 모두.
/// 공식 문서에 없는 형식이라 모르는 값이 오면 「알 수 없음」으로 둔다.
final class ClaudeSessionReader {
    private var lastState: [String: SessionState] = [:]
    private var workingSince: [String: Date] = [:]
    private var transcriptPaths: [String: String] = [:]
    private var tailCache: [String: (size: UInt64, tail: TranscriptTail)] = [:]
    /// 세션마다 기록에서 마지막으로 찾은 제목. 긴 차례 도중에는 기록 끝 512KB 에 제목 줄이 없을 수 있어 앞의 것을 그대로 쓴다
    private var titles: [String: String] = [:]

    func read(now: Date) -> [AgentSession] {
        let dir = homeDir + "/.claude/sessions"
        var result: [AgentSession] = []
        var seen = Set<String>()
        for file in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where file.hasSuffix(".json") {
            guard let obj = readJSONObject(dir + "/" + file),
                  let pid = number(obj["pid"]).flatMap({ $0.isFinite && $0 >= 1 && $0 <= Double(Int32.max) ? pid_t($0) : nil }),
                  Self.alive(pid, procStart: obj["procStart"] as? String) else { continue }  // 꺼진 세션이 남긴 파일은 건너뛴다
            if Self.isBackground(obj) { continue }  // 사람이 열지 않은 실행(이 앱의 /usage 조회, claude -p 등)은 빼고
            let sessionId = obj["sessionId"] as? String ?? (file as NSString).deletingPathExtension
            let cwd = obj["cwd"] as? String ?? ""
            let changedAt = number(obj["statusUpdatedAt"]).map { Date(timeIntervalSince1970: $0 / 1000) } ?? now
            let key = "\(pid):\(sessionId)"
            seen.insert(key)

            // 차례 도중(작업 중·입력 필요)인 세션을 처음 보면 더 깊이(8MB) 읽는다 — 그 차례를 연 내 말과
            // 지난 차례 끝에 적힌 제목이 화면 캡처 등에 밀려 멀리 있을 수 있다. 끝난 세션은 제목이 기록 맨 끝에 있다
            let status = obj["status"] as? String
            let tail = transcriptTail(sessionId: sessionId, deep: lastState[key] == nil && status != "idle")
            if let title = tail.title { titles[sessionId] = title }
            let name = Self.sessionName(obj, title: titles[sessionId], cwd: cwd)

            var state: SessionState
            var since = changedAt
            var promptAt: Date?
            var background = false
            switch status {
            case "busy", "shell":
                // 뒤에서 도는 작업(백그라운드 명령 등)이 남아 있으면 답을 마친 뒤에도 busy 로 남는다 → 대화 기록 끝으로 가린다
                // (데스크톱 앱 Code 탭 세션은 기록에 차례 끝 표시가 없어 status 를 그대로 믿는다)
                if let ended = tail.turnEndedAt {
                    state = .done
                    since = ended
                    background = true
                } else {
                    state = .working
                    promptAt = tail.promptAt
                }
            case "idle": state = .done
            case "waiting", "blocked": state = .waiting
            default: state = .unknown
            }

            if state == .working {
                if lastState[key] == .working, let kept = workingSince[key] {
                    since = kept
                } else if let before = lastState[key], before != .working {
                    since = promptAt ?? now  // 이 앱이 보는 동안 작업 중으로 바뀜
                } else {
                    since = promptAt ?? changedAt  // 앱을 막 켰을 때
                }
                workingSince[key] = since
            } else {
                workingSince[key] = nil
            }
            lastState[key] = state
            // 데스크톱 앱 Code 탭 세션은 앱 사이드바의 세션 id(hostSessionId)로 그 세션을 바로 연다
            let host = obj["hostSessionId"] as? String
            let link = host.flatMap { $0.range(of: "^local_[0-9A-Za-z-]{1,64}$", options: .regularExpression) != nil ? "claude://claude.ai/epitaxy/" + $0 : nil }
            result.append(AgentSession(id: "claude:" + key, tool: .claude, name: name, cwd: cwd, state: state, since: since,
                                       background: background, link: link, pid: pid))
        }
        lastState = lastState.filter { seen.contains($0.key) }
        workingSince = workingSince.filter { seen.contains($0.key) }
        let liveIds = Set(seen.map { String($0.split(separator: ":", maxSplits: 1).last ?? "") })
        titles = titles.filter { liveIds.contains($0.key) }
        return result
    }

    /// 사람이 열지 않고 뒤에서 도는 실행인가 — 목록에 넣지 않는다(Windows 판과 같은 규칙).
    /// claude -p 도 kind 는 interactive 로 적히므로 kind 만으로는 못 가린다: 실행 방식(entrypoint)이 sdk-cli 이고
    /// 데스크톱 앱 대화 표시(hostSessionId)가 없으면 뒤에서 도는 것. 이 앱의 /usage 조회 폴더에서 돈 것도 뺀다
    static func isBackground(_ obj: [String: Any]) -> Bool {
        if let kind = obj["kind"] as? String, kind != "interactive" { return true }
        if obj["entrypoint"] as? String == "sdk-cli", obj["hostSessionId"] == nil { return true }
        guard let cwd = obj["cwd"] as? String, !cwd.isEmpty else { return false }
        return (cwd as NSString).standardizingPath == (ClaudeUsageCommand.workDir as NSString).standardizingPath
    }

    /// 그 pid 가 아직 Claude Code 인가(실행 파일 경로에 claude — 맥의 Claude Code 는 실행 파일 이름이 판 번호다).
    /// procStart(프로세스 시작 시각, 맥에서는 「Mon Nov 16 00:53:33 2026」 UTC)가 있으면 같은 pid 를 다른 프로세스가 다시 쓴 것도 가린다
    static func alive(_ pid: pid_t, procStart: String?) -> Bool {
        guard pid > 0, let exe = executablePath(pid), exe.lowercased().contains("claude") else { return false }
        guard let text = procStart, let recorded = parseProcStart(text), let started = processStart(pid) else { return true }
        let gap = abs(started.timeIntervalSince(recorded))
        // 시간대를 붙이지 않고 적은 판이 있어도 놓치지 않게, 이 맥의 시간대만큼 어긋난 것도 같은 프로세스로 본다
        let zone = Double(abs(TimeZone.current.secondsFromGMT(for: started)))
        return gap < 2 || abs(gap - zone) < 2
    }

    private static let procStartFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return f
    }()

    static func parseProcStart(_ text: String) -> Date? {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
        return procStartFormat.date(from: words)
    }

    /// 보일 이름: 직접 붙인 이름(데스크톱 앱 사이드바 제목·/rename) → 대화 기록의 제목(Claude 가 붙인 것) → 지금 폴더 이름.
    /// sessions/<pid>.json 의 name 은 직접 붙이지 않았으면(nameSource 가 user 가 아니면) 켤 때 시작 폴더로 한 번 만든
    /// 「폴더-16진수 2자리」라서, 다른 폴더로 옮기거나 일이 바뀌어도 그대로다 — 그래서 쓰지 않는다.
    static func sessionName(_ obj: [String: Any], title: String?, cwd: String) -> String {
        let given = (obj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if obj["nameSource"] as? String == "user", !given.isEmpty { return given }
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        let folder = folderName(cwd)
        return folder.isEmpty ? "Claude" : folder
    }

    /// 대화 기록(~/.claude/projects/<폴더>/<세션>.jsonl) 끝에서: 마지막 차례가 끝났는지(turn_duration), 아니면 그 차례를 연 내 말의 시각,
    /// 그리고 세션 제목
    private func transcriptTail(sessionId: String, deep: Bool) -> TranscriptTail {
        guard let path = transcriptPath(sessionId) else { return TranscriptTail() }
        // 기록이 그대로면 지난번 결과를 쓴다(3초마다 512KB 를 다시 읽지 않게)
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if let cached = tailCache[path], cached.size == size { return cached.tail }
        let result = Self.scanTail(path, maxBytes: deep ? 8 << 20 : 512 << 10)
        tailCache[path] = (size, result)
        return result
    }

    static func scanTail(_ path: String, maxBytes: UInt64) -> TranscriptTail {
        var result = TranscriptTail()
        var turnFound = false
        var customTitle: String?
        var aiTitle: String?
        let customMark = Data("\"type\":\"custom-title\"".utf8)
        let aiMark = Data("\"type\":\"ai-title\"".utf8)
        for line in tailLines(path, maxBytes: maxBytes).reversed() {
            if turnFound && customTitle != nil && aiTitle != nil { break }
            // 제목 줄: Claude Code 가 차례마다 기록 끝에 다시 적는다. /resume 목록과 같이 custom-title 이 먼저다
            if line.range(of: customMark) != nil || line.range(of: aiMark) != nil {
                guard let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
                switch entry["type"] as? String {
                case "custom-title" where customTitle == nil: customTitle = entry["customTitle"] as? String
                case "ai-title" where aiTitle == nil: aiTitle = entry["aiTitle"] as? String
                default: break
                }
                continue
            }
            if turnFound { continue }
            guard line.range(of: Data("\"type\":\"user\"".utf8)) != nil
                    || line.range(of: Data("\"turn_duration\"".utf8)) != nil,
                  let entry = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            let at = (entry["timestamp"] as? String).flatMap(parseDate)
            switch entry["type"] as? String {
            case "system" where entry["subtype"] as? String == "turn_duration":
                result.turnEndedAt = at
                turnFound = true
            case "user":
                if entry["isMeta"] as? Bool == true { continue }
                let message = entry["message"] as? [String: Any]
                let parts = message?["content"] as? [[String: Any]] ?? []
                let types = Set(parts.compactMap { $0["type"] as? String })
                if message?["content"] is String || (!types.contains("tool_result") && !types.isEmpty) {
                    result.promptAt = at
                    turnFound = true
                }
            default:
                continue
            }
        }
        result.title = customTitle ?? aiTitle
        return result
    }

    private func transcriptPath(_ sessionId: String) -> String? {
        if let cached = transcriptPaths[sessionId], FileManager.default.fileExists(atPath: cached) { return cached }
        let root = homeDir + "/.claude/projects"
        for folder in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
            let path = "\(root)/\(folder)/\(sessionId).jsonl"
            if FileManager.default.fileExists(atPath: path) {
                transcriptPaths[sessionId] = path
                return path
            }
        }
        return nil
    }
}

/// 경로의 마지막 폴더 이름(끝의 / \ 는 무시)
func folderName(_ path: String) -> String {
    var trimmed = Substring(path)
    while let last = trimmed.last, last == "/" || last == "\\" { trimmed = trimmed.dropLast() }
    return trimmed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
}

/// Codex 는 작업마다 ~/.codex/sessions/<날짜>/rollout-*.jsonl 에 기록을 남긴다.
/// 마지막 표시가 task_started 면 작업 중, task_complete 면 작업 완료, turn_aborted 면 중단(작업 완료로 보이고 메뉴에 「(중단됨)」).
/// 작업 중으로 남았는데 그 파일을 연 codex 프로세스가 없으면 도중에 꺼진 것(역시 중단).
/// Windows 판은 다른 프로세스가 연 파일을 알기 어려워 「기록이 20분 넘게 안 바뀌었거나 codex 가 없으면 중단」으로 본다 — 그 밖의 규칙은 같다.
final class CodexSessionReader {
    /// 끝난 작업을 창에 남겨 두는 시간
    static let keepFinished: TimeInterval = 30 * 60

    private struct Track {
        var offset: UInt64 = 0
        var cwd = ""
        var isSubagent = false
        var lastKind: String?
        var lastAt: Date?
    }
    private var tracks: [String: Track] = [:]
    private var threadNames: [String: String] = [:]
    private var namesSize: UInt64?

    func read(now: Date) -> [AgentSession] {
        let open = Self.openRolloutFiles()
        var files = Self.recentlyWritten(now: now)
        // 열려 있는 기록은 오래전에 바뀌었어도 본다(맥은 codex 가 연 파일을 바로 안다)
        for path in open where !files.contains(where: { $0.path == path }) {
            if let mtime = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date { files.append((path, mtime)) }
        }
        let names = threadNamesNow()
        var result: [AgentSession] = []
        var seen = Set<String>()
        for file in files {
            let isOpen = open.contains(file.path)
            if !isOpen && now.timeIntervalSince(file.mtime) > Self.keepFinished { continue }
            seen.insert(file.path)
            var track = tracks[file.path] ?? Track()
            Self.readNewLines(file.path, into: &track)
            tracks[file.path] = track
            if track.isSubagent { continue }  // Codex 가 스스로 띄운 하위 작업은 빼고 본 작업만

            let state: SessionState
            let since: Date
            var aborted = false
            switch track.lastKind {
            case "task_complete":
                state = .done; since = track.lastAt ?? file.mtime
            case "turn_aborted":
                state = .done; since = track.lastAt ?? file.mtime; aborted = true
            case "task_started" where isOpen:
                state = .working; since = track.lastAt ?? file.mtime
            case "task_started":
                state = .done; since = file.mtime; aborted = true
            default:
                continue  // 아직 시작한 작업이 없다
            }
            if state == .done && now.timeIntervalSince(since) > Self.keepFinished { continue }
            // 이름: Codex 앱이 붙인 대화 제목, 없으면(CLI) 작업 폴더
            let id = Self.threadId(file.path)
            let title = names[id]
            let folder = folderName(track.cwd)
            let name = title ?? (folder.isEmpty ? "Codex" : folder)
            result.append(AgentSession(id: "codex:" + file.path, tool: .codex, name: name, cwd: track.cwd, state: state, since: since,
                                       aborted: aborted, titled: title != nil, link: Self.threadLink(id)))
        }
        tracks = tracks.filter { seen.contains($0.key) }
        // 제목 없는 CLI 작업을 같은 폴더에서 다시 돌리면(설계 → 구현 등) 앞의 끝난 기록은 빼고 최근 것만.
        // 제목이 있는 Codex 앱 대화는 같은 폴더라도 서로 다른 대화라 그대로 둔다
        let latest = Dictionary(result.filter { !$0.titled }.map { ($0.cwd, $0.since) }, uniquingKeysWith: max)
        return result.filter { $0.titled || $0.state == .working || $0.cwd.isEmpty || $0.since >= latest[$0.cwd, default: $0.since] }
    }

    /// 최근(끝난 작업을 남겨 두는 시간 안)에 바뀐 rollout 기록. Codex 앱은 대화를 처음 만든 날짜 폴더(예: 10/30)에 계속 이어 쓰므로
    /// 날짜 폴더가 아니라 바뀐 시각으로 고른다
    static func recentlyWritten(now: Date) -> [(path: String, mtime: Date)] {
        let root = homeDir + "/.codex/sessions"
        guard let walker = FileManager.default.enumerator(atPath: root) else { return [] }
        var files: [(path: String, mtime: Date)] = []
        while let relative = walker.nextObject() as? String {
            let name = (relative as NSString).lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl"),
                  let mtime = walker.fileAttributes?[.modificationDate] as? Date,
                  now.timeIntervalSince(mtime) <= keepFinished else { continue }
            files.append((root + "/" + relative, mtime))
        }
        return files
    }

    /// rollout-2026-10-30T11-22-00-<대화 id>.jsonl 의 대화 id
    static func threadId(_ path: String) -> String {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return name.count > 36 ? String(name.suffix(36)) : name
    }

    /// Codex 앱에서 그 대화를 여는 링크(대화 id 가 UUID 모양일 때만)
    static func threadLink(_ id: String) -> String? {
        id.range(of: "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$", options: .regularExpression) != nil
            ? "codex://threads/" + id : nil
    }

    /// ~/.codex/session_index.jsonl: 대화 id 마다 제목(thread_name). 이름을 바꾸면 줄이 덧붙으므로 마지막 것이 지금 제목
    private func threadNamesNow() -> [String: String] {
        let path = homeDir + "/.codex/session_index.jsonl"
        let size = ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.uint64Value ?? 0
        if size == namesSize { return threadNames }
        var next: [String: String] = [:]
        if let data = FileManager.default.contents(atPath: path) {
            for line in data.split(separator: 0x0A) {
                guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                      let id = entry["id"] as? String,
                      let title = (entry["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { continue }
                next[id] = title
            }
        }
        threadNames = next
        namesSize = size
        return next
    }

    /// 지난번 읽은 곳 다음부터 끝난 줄만 읽는다(기록은 수 MB 까지 커진다)
    private static func readNewLines(_ path: String, into track: inout Track) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        if size < track.offset { track = Track() }  // 파일이 새로 쓰였으면 처음부터
        guard size > track.offset else { return }
        try? handle.seek(toOffset: track.offset)
        guard let data = try? handle.readToEnd(), let lastNewline = data.lastIndex(of: 0x0A) else { return }
        let complete = data[data.startIndex...lastNewline]
        track.offset += UInt64(complete.count)
        let markers = ["\"session_meta\"", "\"task_started\"", "\"task_complete\"", "\"turn_aborted\""].map { Data($0.utf8) }
        for line in complete.split(separator: 0x0A) where markers.contains(where: { line.range(of: $0) != nil }) {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = entry["payload"] as? [String: Any] else { continue }
            let at = (entry["timestamp"] as? String).flatMap(parseDate)
            switch entry["type"] as? String {
            case "session_meta":
                track.cwd = payload["cwd"] as? String ?? track.cwd
                track.isSubagent = payload["source"] is [String: Any]  // 하위 작업은 source 가 {subagent: …}
            case "event_msg":
                if let kind = payload["type"] as? String, ["task_started", "task_complete", "turn_aborted"].contains(kind) {
                    track.lastKind = kind
                    track.lastAt = at
                }
            default:
                break
            }
        }
    }

    /// 실행 파일 이름이 codex 로 시작하는(대소문자 무시) 프로세스들이 열어 둔 rollout 기록 파일
    static func openRolloutFiles() -> Set<String> {
        var result = Set<String>()
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return result }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            guard let exe = executablePath(pid), (exe as NSString).lastPathComponent.lowercased().hasPrefix("codex") else { continue }
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &fds, Int32(fds.count * stride))
            for fd in fds.prefix(Int(max(0, got)) / stride) where fd.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
                let path = withUnsafeBytes(of: info.pvip.vip_path) { raw in
                    String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
                }
                if path.contains("/rollout-") && path.hasSuffix(".jsonl") { result.insert(path) }
            }
        }
        return result
    }
}

/// Antigravity(구글의 데스크톱 앱과 agy CLI — Gemini 칸의 한도를 주는 그 프로그램)는 대화 목록을 자료 폴더의
/// *_summaries_proto.pb(protobuf, 데스크톱 앱 agyhub_…·CLI jetbox_…)에 남기고, 대화에 단계가 붙을 때마다 다시 쓴다.
/// 대화마다 상태(2=작업 중, 1=작업 완료)·제목·작업 폴더·마지막으로 바뀐 때·내가 마지막으로 말한 때가 있다.
/// 자료 폴더: ~/.gemini/antigravity(데스크톱 앱)·~/.gemini/antigravity-cli(agy).
/// 작업 중 표시가 남았는데 Antigravity 가 꺼졌거나 20분 넘게 조용하면 중단으로 본다. 끝난 대화는 30분 뒤 빠진다(Codex 와 같다).
/// 권한 묻기처럼 내 답을 기다리는 때는 이 파일로 가릴 수 없어 「작업 중」으로 보인다. 공식 문서에 없는 형식이라 모르는 상태는 「알 수 없음」.
/// Windows 판 GeminiSessionReader 와 같은 규칙(Windows 판은 앱이 WSL 에 붙어 있으면 그 배포판 안의 파일도 본다).
final class GeminiSessionReader {
    /// 요약 파일의 대화 하나. workspace 는 file:// 주소 그대로
    struct Conversation {
        let id: String
        let title: String
        let status: Int
        let steps: Int
        let modified: Date?
        let promptAt: Date?
        let workspace: String
        let archived: Bool
    }

    static let silent: TimeInterval = 20 * 60
    static let nameMax = 80

    /// 요약 파일마다 지난번 읽은 것(그대로면 다시 읽지 않는다)
    private var cache: [String: (stamp: Date, size: UInt64, list: [Conversation])] = [:]
    /// 대화마다 지난번 본 것. since: 작업 중이면 시작한 때, 아니면 마지막으로 바뀐 때(= 그 차례가 끝난 때)
    private var tracks: [String: (running: Bool, since: Date)] = [:]

    func read(now: Date) -> [AgentSession] {
        let root = homeDir + "/.gemini"
        let fromApp = readDir(root + "/antigravity")
        let fromCLI = readDir(root + "/antigravity-cli")
        if fromApp.isEmpty && fromCLI.isEmpty { return [] }  // Antigravity 를 안 쓰는 맥
        let processes = Self.running()
        // 대화 id 마다 가장 최근 것(데스크톱 앱의 목록에는 agy 로 연 대화도 들어 있다)
        var found: [String: (item: Conversation, alive: Bool, pid: pid_t?)] = [:]
        func add(_ list: [Conversation], alive: Bool, pid: pid_t?) {
            for item in list {
                if let before = found[item.id], (before.item.modified ?? .distantPast) >= (item.modified ?? .distantPast) { continue }
                found[item.id] = (item: item, alive: alive, pid: pid)
            }
        }
        add(fromApp, alive: !processes.app.isEmpty, pid: processes.app.first)
        // agy 가 여럿이면 어느 터미널의 것인지 모른다
        add(fromCLI, alive: !processes.cli.isEmpty, pid: processes.cli.count == 1 ? processes.cli.first : nil)

        var result: [AgentSession] = []
        tracks = tracks.filter { found[$0.key] != nil }
        for entry in found.values {
            let item = entry.item
            guard !item.archived, let modified = item.modified else { continue }
            // 작업을 시작한 때: 요약에는 「내가 마지막으로 말한 때」뿐인데, 계획 승인처럼 말 없이 이어지는 차례에서는 그게 옛 차례의 것이다.
            // 그래서 이 앱이 보는 동안 작업 중으로 바뀌었으면, 앞 차례가 끝난 뒤에 한 말이 있을 때만 그때부터, 없으면 지금부터 센다
            let running = item.status == 2
            var started = modified
            if running {
                if let before = tracks[item.id] {
                    if before.running {
                        started = before.since
                    } else if let prompt = item.promptAt, prompt > before.since {
                        started = prompt
                    } else {
                        started = now
                    }
                } else {
                    started = item.promptAt ?? modified  // 앱을 막 켰을 때
                }
            }
            tracks[item.id] = (running: running, since: started)
            let state: SessionState
            var since = modified
            var aborted = false
            switch item.status {
            case 2 where entry.alive && now.timeIntervalSince(max(modified, started)) < Self.silent:
                state = .working
                since = started
            case 2:
                state = .done
                aborted = true
            case 1 where item.steps > 0:
                state = .done
            case 1:
                continue  // 아직 아무것도 안 한 빈 대화
            default:
                state = .unknown
            }
            if state != .working && now.timeIntervalSince(since) > CodexSessionReader.keepFinished { continue }
            let cwd = Self.workspacePath(item.workspace)
            result.append(AgentSession(id: "gemini:" + item.id, tool: .gemini, name: Self.name(item.title, cwd: cwd), cwd: cwd,
                                       state: state, since: since, aborted: aborted, titled: true, pid: entry.pid))
        }
        return result
    }

    /// 보일 이름: 대화 제목(Antigravity 가 붙였거나 직접 고친 것 — agy 는 첫 지시문 그대로라 첫 줄만, 길면 줄인다) → 작업 폴더
    static func name(_ title: String, cwd: String) -> String {
        var line = (title.components(separatedBy: .newlines).first ?? "").trimmingCharacters(in: .whitespaces)
        if line.count > nameMax { line = String(line.prefix(nameMax - 1)).trimmingCharacters(in: .whitespaces) + "…" }
        if !line.isEmpty { return line }
        let folder = folderName(cwd)
        return folder.isEmpty ? "Gemini" : folder
    }

    /// file:///Users/… → /Users/…
    static func workspacePath(_ uri: String) -> String {
        guard let url = URL(string: uri), url.isFileURL else { return "" }
        return url.path
    }

    /// 켜져 있는 Antigravity 앱의 프로세스들(앱 자신이 맨 앞)과 agy 프로세스들
    static func running() -> (app: [pid_t], cli: [pid_t]) {
        var app: [pid_t] = []
        var cli: [pid_t] = []
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return (app, cli) }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        for pid in pids.prefix(Int(max(0, filled))) where pid > 0 {
            guard let exe = executablePath(pid) else { continue }
            if exe.contains("/Antigravity.app/") {
                if exe.contains("/Antigravity.app/Contents/MacOS/") { app.insert(pid, at: 0) } else { app.append(pid) }
            } else if (exe as NSString).lastPathComponent.lowercased().hasPrefix("agy") {
                cli.append(pid)
            }
        }
        return (app, cli)
    }

    /// 그 자료 폴더의 요약 파일들에 있는 대화. 쓰는 도중이라 못 읽은 파일은 지난번 값을 쓴다
    private func readDir(_ dir: String) -> [Conversation] {
        let fm = FileManager.default
        let files = ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter { $0.hasSuffix("_summaries_proto.pb") }.map { dir + "/" + $0 }
        for gone in Array(cache.keys) where (gone as NSString).deletingLastPathComponent == dir && !files.contains(gone) { cache[gone] = nil }
        var result: [Conversation] = []
        for path in files {
            guard let attributes = try? fm.attributesOfItem(atPath: path),
                  let stamp = attributes[.modificationDate] as? Date,
                  let size = (attributes[.size] as? NSNumber)?.uint64Value else {
                if let kept = cache[path] { result += kept.list }
                continue
            }
            if let cached = cache[path], cached.stamp == stamp, cached.size == size {
                result += cached.list
            } else if let data = fm.contents(atPath: path), let list = Self.parse(data) {
                cache[path] = (stamp: stamp, size: size, list: list)
                result += list
            } else if let kept = cache[path] {
                result += kept.list
            }
        }
        return result
    }

    /// 요약 파일 → 대화들. protobuf 가 아니면(쓰는 도중 등) nil
    ///   맨 위: 1 = { 1: 대화 id, 2: 요약 }
    ///   요약: 1 제목, 2 단계 수, 3 마지막으로 바뀐 때, 5 상태, 9 작업 폴더{1: file:// 주소}, 10 내가 마지막으로 말한 때,
    ///         15 내가 붙인 것{1: 제목, 4: 보관함에 넣음}. 시각은 {1: 초, 2: 나노초}
    static func parse(_ data: Data) -> [Conversation]? {
        guard let top = Proto.read(data) else { return nil }
        var list: [Conversation] = []
        for entry in top where entry.number == 1 {
            guard let body = entry.bytes, let pair = Proto.read(body), let id = Proto.text(pair, 1),
                  id.range(of: "^[0-9a-fA-F-]{8,64}$", options: .regularExpression) != nil,
                  let summary = Proto.message(pair, 2) else { continue }
            let mine = Proto.message(summary, 15)
            let renamed = mine.flatMap { Proto.text($0, 1) } ?? ""
            let title = renamed.isEmpty ? (Proto.text(summary, 1) ?? "") : renamed
            let workspace = Proto.message(summary, 9).flatMap { Proto.text($0, 1) } ?? ""
            let archived = mine.flatMap { Proto.number($0, 4) } == 1
            list.append(Conversation(id: id, title: title,
                                     status: Int(min(Proto.number(summary, 5) ?? 0, UInt64(Int32.max))),
                                     steps: Int(min(Proto.number(summary, 2) ?? 0, UInt64(Int32.max))),
                                     modified: Proto.time(summary, 3), promptAt: Proto.time(summary, 10),
                                     workspace: workspace, archived: archived))
        }
        return list
    }
}

/// 스키마 없이 읽는 protobuf 한 겹: 번호마다 수(varint)나 바이트(길이가 붙은 것 — 글·안쪽 메시지). 고정 폭 수는 건너뛴다
struct ProtoField {
    let number: Int
    let value: UInt64
    let bytes: Data?  // 길이가 붙은 것이면 그 바이트, 수면 nil
}

enum Proto {
    /// 깨진 데이터면 nil
    static func read(_ data: Data) -> [ProtoField]? {
        let bytes = [UInt8](data)
        var fields: [ProtoField] = []
        var i = 0
        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while shift < 64 && i < bytes.count {
                let b = bytes[i]
                i += 1
                value |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }
        while i < bytes.count {
            guard let key = varint(), key >> 3 > 0, key >> 3 <= UInt64(Int32.max) else { return nil }
            let number = Int(key >> 3)
            switch key & 7 {
            case 0:
                guard let value = varint() else { return nil }
                fields.append(ProtoField(number: number, value: value, bytes: nil))
            case 1:
                guard bytes.count - i >= 8 else { return nil }
                i += 8
            case 5:
                guard bytes.count - i >= 4 else { return nil }
                i += 4
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - i) else { return nil }
                let end = i + Int(length)
                fields.append(ProtoField(number: number, value: 0, bytes: Data(bytes[i..<end])))
                i = end
            default:
                return nil
            }
        }
        return fields
    }

    static func text(_ fields: [ProtoField], _ field: Int) -> String? {
        guard let bytes = fields.first(where: { $0.number == field && $0.bytes != nil })?.bytes else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    static func number(_ fields: [ProtoField], _ field: Int) -> UInt64? {
        fields.first(where: { $0.number == field && $0.bytes == nil })?.value
    }

    static func message(_ fields: [ProtoField], _ field: Int) -> [ProtoField]? {
        guard let bytes = fields.first(where: { $0.number == field && $0.bytes != nil })?.bytes else { return nil }
        return read(bytes)
    }

    /// google.protobuf.Timestamp {1: 초, 2: 나노초}
    static func time(_ fields: [ProtoField], _ field: Int) -> Date? {
        guard let stamp = message(fields, field), let seconds = number(stamp, 1), seconds > 0, seconds < 253_402_300_800 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(min(number(stamp, 2) ?? 0, 999_999_999)) / 1_000_000_000)
    }
}

/// 세션 줄을 누르면 그 대화를 연다: 데스크톱 앱 세션은 앱의 링크(claude://…, codex://threads/…)로 그 대화를,
/// 링크가 없는 터미널 세션은 그 프로세스를 띄운 터미널 앱(Ghostty·cmux·터미널 등)을 앞으로(어느 탭인지까지는 못 고른다).
/// Antigravity 대화는 여는 링크가 없어 Antigravity 앱(agy 는 그 터미널)을 앞으로 가져온다
enum SessionOpener {
    static func open(_ s: AgentSession) {
        if let link = s.link, let url = URL(string: link), NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            return
        }
        guard let pid = s.pid, let app = terminalApp(of: pid), let bundle = app.bundleURL else { return }
        // 이 앱은 초점을 뺏지 않는 창이라 앞에 있지 않다 — macOS 14 부터는 앞에 없는 앱이 다른 앱을 직접 앞으로 못 꺼내므로
        // Finder·Dock 처럼 LaunchServices 로 「열기」를 해서 앞으로 가져온다(이미 떠 있으면 새로 띄우지 않는다)
        app.unhide()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
    }

    /// 그 프로세스와 부모들 가운데 화면에 창을 띄우는 앱(Dock 에 보이는 앱). 12대까지 올라간다
    static func terminalApp(of pid: pid_t) -> NSRunningApplication? {
        var current: pid_t? = pid
        for _ in 0..<12 {
            guard let p = current else { return nil }
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            current = parentProcess(p)
        }
        return nil
    }
}

// MARK: - 글자

private func makeFormatter(_ format: String) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "ko_KR")
    f.dateFormat = format
    return f
}
private var formatters: [String: DateFormatter] = [:]
private let formattersLock = NSLock()

/// 고른 언어의 시각 형식(요일 이름 등). 언어마다 한 번 만들어 둔다.
private func formatter(_ format: String) -> DateFormatter {
    let key = L10n.current + "|" + format
    formattersLock.lock()
    defer { formattersLock.unlock() }
    if let cached = formatters[key] { return cached }
    let made = DateFormatter()
    made.locale = L10n.locale
    made.dateFormat = format
    formatters[key] = made
    return made
}

func clock(_ date: Date) -> String { formatter("HH:mm").string(from: date) }
func fullTime(_ date: Date) -> String { formatter(T("M월 d일(E) HH:mm")).string(from: date) }

func resetText(_ date: Date?, now: Date) -> String {
    guard let date else { return "" }
    if date <= now { return T("초기화됨") }
    if Calendar.current.isDate(date, inSameDayAs: now) { return clock(date) }
    return formatter(date.timeIntervalSince(now) < 6 * 86_400 ? "E HH:mm" : "M/d").string(from: date)
}

func ageText(_ date: Date?, now: Date) -> String {
    guard let date else { return "" }
    let seconds = max(0, now.timeIntervalSince(date))
    if seconds < 60 { return T("방금") }
    if seconds < 3_600 { return T("{0}분 전", Int(seconds / 60)) }
    if seconds < 86_400 { return T("{0}시간 전", Int(seconds / 3_600)) }
    return T("{0}일 전", Int(seconds / 86_400))
}

/// 「12분」「1시간 5분」, 1분이 안 되면 nil
func durationText(since: Date, now: Date) -> String? {
    let minutes = Int(max(0, now.timeIntervalSince(since)) / 60)
    if minutes < 1 { return nil }
    if minutes < 60 { return T("{0}분", minutes) }
    return minutes % 60 == 0 ? T("{0}시간", minutes / 60) : T("{0}시간 {1}분", minutes / 60, minutes % 60)
}

/// 세션 줄 오른쪽 글자: 「작업 중 12분」「입력 필요」「작업 완료 8분 전」(Windows 판 AgentSession.StatusText 와 같다)
func sessionStatusText(_ s: AgentSession, now: Date) -> String {
    switch s.state {
    case .working: return [T("작업 중"), durationText(since: s.since, now: now)].compactMap { $0 }.joined(separator: " ")
    case .waiting: return T("입력 필요")
    case .done: return T("작업 완료 {0}", ageText(s.since, now: now))
    case .unknown: return T("알 수 없음")
    }
}

/// 메뉴·--print 한 줄: 「Claude · 이름 — 작업 중 12분 · ~/폴더」
func describeSession(_ s: AgentSession, now: Date) -> String {
    let home = homeDir
    let place = s.cwd.hasPrefix(home) ? "~" + s.cwd.dropFirst(home.count) : s.cwd
    let note = s.background ? " " + T("(뒤에서 명령이 아직 도는 중)") : s.aborted ? " " + T("(중단됨)") : ""
    return "\(s.tool.title) · \(s.name) — \(sessionStatusText(s, now: now))\(note)\(place.isEmpty ? "" : " · \(place)")"
}

/// 「세션」 아래 한 줄씩(--print·--sessions, Windows 판 Report.DescribeSessions 와 같다)
func describeSessions(_ sessions: [AgentSession], now: Date) -> String {
    var lines = [T("세션")]
    lines += sessions.isEmpty ? ["  " + T("열린 세션이 없습니다")] : sessions.map { "  " + describeSession($0, now: now) }
    return lines.joined(separator: "\n")
}

/// 상태 표시줄과 같은 기준: 50% 이상 초록, 20% 이상 노랑, 그 아래 빨강
func statusColor(_ left: Int, light: Bool = false) -> Color {
    if left >= 50 {
        let t = Double(min(left, 100) - 50) / 50
        if light { return Color(red: (86 - 68*t)/255, green: (102 + 14*t)/255, blue: 27/255) }
        return Color(red: (180 - 107*t)/255, green: (215 + 8*t)/255, blue: (99 - 17*t)/255)
    }
    if left >= 20 { return Color(red:1,green:0.80,blue:0.45) }
    return Color(red:1,green:0.55,blue:0.58)
}

func describe(_ title: String, _ snap: ProviderSnapshot, now: Date) -> String {
    var lines = [T("{0} — 마지막 값 {1}", title + (snap.plan.map { " (\($0))" } ?? ""), snap.observedAt.map(fullTime) ?? T("없음"))]
    if snap.windows.isEmpty { lines.append("  \(snap.message ?? T("값 없음"))") }
    for w in snap.windows {
        lines.append("  " + T("{0}: 사용 {1}% → {2}% 남음, 초기화 {3}", w.label, w.usedPercent, w.leftPercent(now: now), w.resetsAt.map(fullTime) ?? "-"))
    }
    return lines.joined(separator: "\n")
}

// MARK: - 화면

/// 창에 보일 칸 — 오른쪽 클릭·Dock 메뉴에서 고르고 기억한다(처음엔 둘 다, 하나는 꼭 남는다)
enum Shown {
    static let claudeKey = "showClaude"
    static let codexKey = "showCodex"
    /// Gemini 칸 — 고른 적이 없으면 agy 가 깔려 있고 로그인돼 있을 때만 보인다(자동). 메뉴에서 고르면 그 뒤로는 고른 대로
    static let geminiKey = "showGemini"
    static let sessionsKey = "showSessions"
    static let modelsKey = "showModelLimits"  // 모델별 한도(Fable 등) 줄 — 처음엔 켜짐
    static let modelAlertsKey = "modelLimitAlerts"  // 모델별 한도도 알림 — 처음엔 꺼짐
    // 칸 접기(머리줄을 누르면 접고 펴고, 기억한다 — Windows 판 FoldSessions·FoldClaude·FoldCodex)
    static let foldSessionsKey = "foldSessions"
    static let foldClaudeKey = "foldClaude"
    static let foldCodexKey = "foldCodex"
    static let foldGeminiKey = "foldGemini"
    static func get(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static var geminiChosen: Bool { UserDefaults.standard.object(forKey: geminiKey) is Bool }
    static func showGemini() -> Bool {
        if let saved = UserDefaults.standard.object(forKey: geminiKey) as? Bool { return saved }
        return GeminiQuota.findAgy() != nil && GeminiQuota.loggedIn()
    }
    static func folded(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? false }
}

/// 표시 방식: 떠 있는 창(0) 또는 메뉴 막대 간단 모드(1), 그리고 메뉴 막대 게이지 크기(75 작게, 100 크게) — Windows 판 DisplayMode·TaskbarSize
enum Display {
    static let modeKey = "displayMode"
    static let sizeKey = "menuBarSize"
    static var mode: Int {
        get { [0, 1, 2].contains(UserDefaults.standard.integer(forKey: modeKey)) ? UserDefaults.standard.integer(forKey: modeKey) : 0 }
        set { UserDefaults.standard.set(newValue, forKey: modeKey) }
    }
    static var size: Int {
        get { UserDefaults.standard.integer(forKey: sizeKey) == 75 ? 75 : 100 }
        set { UserDefaults.standard.set(newValue, forKey: sizeKey) }
    }
}

/// 창 안 칸. 순서는 「칸 순서」 메뉴에서 고르고 기억한다(처음엔 세션 → Claude → ChatGPT)
enum Pane: String {
    case sessions, claude, codex, gemini

    static let orderKey = "paneOrder"
    /// 처음 순서. 예전 판이 기억한 순서에 없는 칸(Gemini)은 맨 뒤에 붙는다
    static let standard: [Pane] = [.sessions, .claude, .codex, .gemini]
    /// 한도를 보이는 회사 칸(세션 말고)
    static let providers: [Pane] = [.claude, .codex, .gemini]

    var title: String {
        switch self {
        case .sessions: return T("세션")
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        }
    }

    var tint: Color {
        switch self {
        case .sessions, .claude: return claudeTint
        case .codex: return codexTint
        case .gemini: return geminiTint
        }
    }

    /// 저장된 순서. 빠졌거나 모르는 칸은 기본 순서대로 뒤에 채운다(칸이 늘거나 줄어도 깨지지 않게)
    static func loadOrder() -> [Pane] {
        var result: [Pane] = []
        for pane in (UserDefaults.standard.stringArray(forKey: orderKey) ?? []).compactMap(Pane.init(rawValue:))
        where !result.contains(pane) { result.append(pane) }
        for pane in standard where !result.contains(pane) { result.append(pane) }
        return result
    }
}

enum PetSetting: String, CaseIterable {
    case background = "petTransparency", window = "petWindowPercent", text = "petTextPercent", blur = "petBlur", tint = "petGlassColor", gloss = "petGloss"

    var values: [Int] {
        switch self {
        case .background: return [0, 30, 60, 80]
        case .blur: return [0, 15, 40, 80]
        case .gloss: return [0, 25, 50, 100]
        case .tint: return GlassSurface.tints
        case .window: return [85, 100, 115, 130]
        case .text: return [90, 100, 115, 130]
        }
    }
    /// 투명도·블러·글래시 효과는 설정 창 슬라이더로 0~100 아무 값이나 고른다(values 는 메뉴에 나오는 값)
    func accepts(_ n: Int) -> Bool {
        switch self {
        case .background, .blur, .gloss: return (0...100).contains(n)
        case .tint: return (-1...0xFFFFFF).contains(n)
        case .window, .text: return values.contains(n)
        }
    }
    var title: String {
        switch self {
        case .background: return T("배경 투명도")
        case .blur: return T("배경 블러")
        case .gloss: return T("글래시 효과")
        case .tint: return T("유리 색")
        case .window: return T("창 크기")
        case .text: return T("글자 크기")
        }
    }
    var labels: [String] {
        switch self {
        case .background: return [T("없음"), T("조금"), T("중간"), T("많이")]
        case .blur, .gloss: return [T("없음"), T("약하게"), T("보통"), T("강하게")]
        case .tint: return [T("색 없음"), T("파랑"), T("청록"), T("초록"), T("주황"), T("빨강"), T("분홍"), T("보라"), T("회색")]
        case .window, .text: return [T("작게"), T("보통"), T("크게"), T("아주 크게")]
        }
    }
}

struct PetAppearance {
    var barStyle = Design.bar
    var background = 60
    var window = 100
    var text = 100
    var blur = 15
    var tint = -1
    /// 50 이 Dock 과 같다
    var gloss = 50

    subscript(setting: PetSetting) -> Int {
        get {
            switch setting {
            case .background: return background
            case .blur: return blur
            case .gloss: return gloss
            case .tint: return tint
            case .window: return window
            case .text: return text
            }
        }
        set {
            switch setting {
            case .background: background = newValue
            case .blur: blur = newValue
            case .gloss: gloss = newValue
            case .tint: tint = newValue
            case .window: window = newValue
            case .text: text = newValue
            }
        }
    }

    static func load() -> Self {
        var result = Self()
        // 2.1.6 까지의 네 단계 값
        if let old = UserDefaults.standard.object(forKey: "petBackgroundLevel") as? Int, (0...3).contains(old) {
            result.background = PetSetting.background.values[old]
        }
        for setting in PetSetting.allCases {
            guard let n = UserDefaults.standard.object(forKey: setting.rawValue) as? NSNumber,
                  CFGetTypeID(n) != CFBooleanGetTypeID(), !CFNumberIsFloatType(n),
                  setting.accepts(n.intValue) else { continue }
            result[setting] = n.intValue
        }
        return result
    }

    func length(_ points: CGFloat) -> CGFloat { points * CGFloat(window) / 100 }
    func typeSize(_ points: CGFloat) -> CGFloat { length(points) * CGFloat(text) / 100 }
    /// 모델별 줄(예: 「Fable」)처럼 긴 칸 이름에 맞춰 이름 칸을 늘린 만큼(기본 글자 크기 기준, 최대 64) — 늘린 만큼 창도 넓어진다
    var labelExtra: CGFloat = 0
    var labelWidth: CGFloat { (L10n.current == "en" ? 40 : 30) + labelExtra }
    var width: CGFloat { length(326 + (labelWidth + 62 + 70) * CGFloat(text - 100) / 100 + labelExtra) }

    @ViewBuilder func shaded(_ text: Text) -> some View {
        if background >= 70 {
            text.background {
                text.foregroundStyle(.black)
                    .shadow(color: .black, radius: length(2))
                    .compositingGroup()
                    .opacity(0.55)
                    .offset(y: length(1))
                    .accessibilityHidden(true)
            }
        } else { text }
    }
}

private struct PetAppearanceKey: EnvironmentKey { static let defaultValue = PetAppearance() }
extension EnvironmentValues {
    var petAppearance: PetAppearance {
        get { self[PetAppearanceKey.self] }
        set { self[PetAppearanceKey.self] = newValue }
    }
}

final class UsageModel: ObservableObject {
    @Published var appearance = PetAppearance.load()
    @Published var order = Pane.loadOrder()
    @Published var claude = ProviderSnapshot()
    @Published var codex = ProviderSnapshot()
    @Published var gemini = ProviderSnapshot()
    @Published var sessions: [AgentSession] = []
    @Published var now = Date()
    @Published var showClaude = Shown.get(Shown.claudeKey)
    @Published var showCodex = Shown.get(Shown.codexKey)
    @Published var showGemini = Shown.showGemini()
    @Published var showSessions = Shown.get(Shown.sessionsKey)
    @Published var showModels = Shown.get(Shown.modelsKey)
    @Published var foldSessions = Shown.folded(Shown.foldSessionsKey)
    @Published var foldClaude = Shown.folded(Shown.foldClaudeKey)
    @Published var foldCodex = Shown.folded(Shown.foldCodexKey)
    @Published var foldGemini = Shown.folded(Shown.foldGeminiKey)
    /// 마우스가 올라간 세션 줄(밝은 바탕)
    @Published var hovered: String?
    /// 누를 수 있는 곳(떠 있는 창·세션 패널 안 좌표, 위에서부터). 그릴 때마다 바뀌므로 다시 그리게 하지 않는다
    var hits: [HitTarget: CGRect] = [:]
    var panelHits: [HitTarget: CGRect] = [:]

    /// 회사 칸을 켰는지
    func shows(_ pane: Pane) -> Bool {
        switch pane {
        case .sessions: return showSessions
        case .claude: return showClaude
        case .codex: return showCodex
        case .gemini: return showGemini
        }
    }

    func snapshot(_ pane: Pane) -> ProviderSnapshot {
        switch pane {
        case .codex: return codex
        case .gemini: return gemini
        default: return claude
        }
    }
}

let claudeTint = Color(red: 0.851, green: 0.467, blue: 0.341)
let codexTint = Color(red: 0.063, green: 0.639, blue: 0.498)
let geminiTint = Color(red: 0.482, green: 0.435, blue: 0.902)  // #7B6FE6 — 세션 「작업 중」 파랑과 헷갈리지 않는 보라빛 파랑

/// 세션 줄 앞 점: 주황 Claude, 초록 Codex, 보라 Gemini
func toolTint(_ tool: SessionTool) -> Color {
    switch tool {
    case .claude: return claudeTint
    case .codex: return codexTint
    case .gemini: return geminiTint
    }
}

/// 누를 수 있는 곳: 칸 머리줄(접고 펴기), 세션 줄(그 대화 열기). 창 안 좌표(위에서부터)는 HitTargetKey 로 모은다
enum HitTarget: Hashable {
    case settingsIcon, refresh
    case header(Pane)
    case session(String)
}

struct HitTargetKey: PreferenceKey {
    static let defaultValue: [HitTarget: CGRect] = [:]
    static func reduce(value: inout [HitTarget: CGRect], nextValue: () -> [HitTarget: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// 이 뷰의 자리를 이름 붙인 좌표계(떠 있는 창 「pet」, 세션 패널 「panel」) 안에서 남긴다
    func hitTarget(_ target: HitTarget, in space: String) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: HitTargetKey.self, value: [target: geo.frame(in: .named(space))])
        })
    }
}

func hitTarget(at point: NSPoint, in hits: [HitTarget: CGRect]) -> HitTarget? {
    // 세션 줄이 머리줄보다 먼저(겹치지 않지만 혹시 겹치면 줄을 고른다)
    let found = hits.filter { $0.value.contains(point) }.map(\.key)
    return found.first { if case .session = $0 { return true } else { return false } } ?? found.first
}

struct PetView: View {
    var inMenu = false
    @ObservedObject var model: UsageModel

    var body: some View {
        let look = model.appearance
        // 고른 순서대로, 켜 둔 칸만(세션은 열린 세션이 있을 때만). 칸 사이에만 구분선을 넣는다.
        let panes = model.order.filter(isShown)
        VStack(alignment: .leading, spacing: look.length(9)) {
            HStack(spacing:look.length(12)) {
                Text(T("남은 한도")).font(.system(size:look.typeSize(14),weight:.bold))
                Spacer()
                Image(systemName:"arrow.clockwise").padding(3).hitTarget(.refresh,in:"pet")
                Image(systemName:"slider.horizontal.3").padding(3).hitTarget(.settingsIcon,in:"pet")
            }.font(.system(size:look.typeSize(13)))
            ForEach(Array(panes.enumerated()), id: \.element) { index, pane in
                if index > 0 {
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: look.length(1))
                }
                paneView(pane)
            }
        }
        .padding(.horizontal, look.length(12))
        .padding(.vertical, look.length(10))
        .frame(width: look.width)
        .modifier(GlassBackground(transparency: look.background, tint: look.tint, gloss: look.gloss, radius: inMenu ? 14 : look.length(14)))
        // 글래스 위에서는 시스템 보조 글자색이 바탕에 묻혀 더 밝은 색을 쓴다
        .foregroundStyle(.primary, Color.white.opacity(0.84), Color.white.opacity(0.7))
        .coordinateSpace(name: "pet")
        .onPreferenceChange(HitTargetKey.self) { [model] hits in if inMenu { model.panelHits = hits } else { model.hits = hits } }
        .environment(\.petAppearance, look)
    }

    private func isShown(_ pane: Pane) -> Bool {
        switch pane {
        case .sessions: return model.showSessions && !model.sessions.isEmpty
        case .claude: return model.showClaude
        case .codex: return model.showCodex
        case .gemini: return model.showGemini
        }
    }

    @ViewBuilder private func paneView(_ pane: Pane) -> some View {
        let look = model.appearance
        // 접은 Claude·ChatGPT 의 막대가 같은 자리에서 시작하게 이름 칸은 긴 쪽 너비로
        let nameFont = NSFont.systemFont(ofSize: look.typeSize(12), weight: .semibold)
        let nameColumn = ["Claude", "Codex", "Gemini"].map { ($0 as NSString).size(withAttributes: [.font: nameFont]).width.rounded(.up) }.max() ?? 0
        switch pane {
        case .sessions:
            SessionSection(sessions: model.sessions, now: model.now, folded: model.foldSessions, hovered: model.hovered)
        case .claude:
            ProviderSection(pane: .claude, name: "Claude", detail: nil, color: claudeTint, snap: model.claude, now: model.now,
                            showModels: model.showModels, folded: model.foldClaude, nameColumn: nameColumn)
        case .codex:
            ProviderSection(pane: .codex, name: "Codex", detail: model.codex.plan,
                            color: codexTint, snap: model.codex, now: model.now, showModels: model.showModels,
                            folded: model.foldCodex, nameColumn: nameColumn)
        case .gemini:
            ProviderSection(pane: .gemini, name: "Gemini", detail: "Antigravity", color: geminiTint, snap: model.gemini, now: model.now,
                            showModels: model.showModels, folded: model.foldGemini, nameColumn: nameColumn)
        }
    }
}

/// 머리줄 오른쪽 끝: 펼침 ▲ / 접힘 ▼ (누르면 바뀐다)
struct Caret: View {
    @Environment(\.petAppearance) private var look
    let folded: Bool

    var body: some View {
        Path { p in
            let w = look.length(8), h = look.length(8) * 0.55
            if folded {
                p.move(to: CGPoint(x: 0, y: 0)); p.addLine(to: CGPoint(x: w, y: 0)); p.addLine(to: CGPoint(x: w / 2, y: h))
            } else {
                p.move(to: CGPoint(x: 0, y: h)); p.addLine(to: CGPoint(x: w, y: h)); p.addLine(to: CGPoint(x: w / 2, y: 0))
            }
            p.closeSubpath()
        }
        .fill(Color(nsColor: .tertiaryLabelColor))
        .frame(width: look.length(8), height: look.length(8) * 0.55)
    }
}

struct ProviderSection: View {
    @Environment(\.petAppearance) private var look

    let pane: Pane
    let name: String
    let detail: String?
    let color: Color
    let snap: ProviderSnapshot
    let now: Date
    var showModels = true
    var folded = false
    var nameColumn: CGFloat = 0

    var body: some View {
        let windows = snap.visibleWindows(showModels: showModels)
        VStack(alignment: .leading, spacing: look.length(5)) {
            if folded { foldedHeader } else { header }
            if !folded {
                if windows.isEmpty {
                    look.shaded(Text(snap.message ?? T("값이 없습니다"))).font(.system(size: look.typeSize(11))).foregroundStyle(.secondary)
                }
                ForEach(windows) { window in
                    WindowRow(window: window, now: now, selected: !Design.hidden(pane) && Design.select(windows,pin:Design.pin(pane),now:now)?.id == window.id)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: look.length(6)) {
            ProviderMark(pane:pane,size:look.typeSize(15))
            look.shaded(Text(name)).font(.system(size: look.typeSize(12), weight: .semibold))
            if let detail, !detail.isEmpty {
                look.shaded(Text(detail)).font(.system(size: look.typeSize(10))).foregroundStyle(.secondary)
            }
            Spacer(minLength: look.length(4))
            look.shaded(Text(ageText(snap.observedAt, now: now))).font(.system(size: look.typeSize(10))).foregroundStyle(.tertiary)
            Caret(folded: false)
        }
        .contentShape(Rectangle())
        .hitTarget(.header(pane), in: "pet")
    }

    /// 접은 상태에서도 고정한 한도나 최소 잔량을 표시한다.
    private var foldedHeader: some View {
        let weekly = Design.select(snap.visibleWindows(showModels:showModels),pin:Design.pin(pane),now:now)
        let percentFont = NSFont.monospacedDigitSystemFont(ofSize: look.typeSize(11), weight: .semibold)
        let percentWidth = ("100%" as NSString).size(withAttributes: [.font: percentFont]).width.rounded(.up)
        return HStack(spacing: look.length(6)) {
            ProviderMark(pane:pane,size:look.typeSize(15))
            look.shaded(Text(name)).font(.system(size: look.typeSize(12), weight: .semibold))
                .frame(width: nameColumn + look.length(4), alignment: .leading)
            if let weekly {
                let left = weekly.leftPercent(now: now)
                Text(weekly.shortName).font(.system(size:look.typeSize(10)))
                let tint = statusColor(left)
                Bar(fraction: Double(left) / 100, color: tint)
                look.shaded(Text("\(left)%")).font(.system(size: look.typeSize(11), weight: .semibold).monospacedDigit())
                    .foregroundStyle(tint).frame(width: percentWidth, alignment: .trailing)
            } else {
                look.shaded(Text(snap.message ?? T("값이 없습니다"))).font(.system(size: look.typeSize(10))).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            Caret(folded: true)
        }
        .contentShape(Rectangle())
        .hitTarget(.header(pane), in: "pet")
    }
}

struct WindowRow: View {
    @Environment(\.petAppearance) private var look

    let window: LimitWindow
    let now: Date
    var selected=false

    var body: some View {
        let left = window.leftPercent(now: now)
        let tint = statusColor(left)
        // 아직 안 쓴 창(초기화 시각 없음·사용 0%, 예: Gemini 의 Claude·GPT)은 「–」
        let reset = window.resetsAt == nil && window.usedPercent == 0 ? "–" : resetText(window.resetsAt, now: now)
        HStack(spacing: look.length(8)) {
            Text(selected ? "✓" : " ").foregroundStyle(Color(red:0.39,green:0.74,blue:1)).font(.system(size:look.typeSize(10))).frame(width:look.typeSize(8))
            look.shaded(Text(window.displayLabel)).font(.system(size: look.typeSize(11))).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.tail).frame(width: look.typeSize(look.labelWidth), alignment: .leading)
            Bar(fraction: Double(left) / 100, color: tint)
            look.shaded(Text("\(left)%")).font(.system(size: look.typeSize(12), weight: .semibold).monospacedDigit())
                .foregroundStyle(tint).frame(width: look.typeSize(40), alignment: .trailing)
            Group {
                if reset.isEmpty || reset == "–" || reset == T("초기화됨") {
                    look.shaded(Text(reset))
                } else {
                    look.shaded(Text("\(Image(systemName: "arrow.counterclockwise")) \(reset)"))
                }
            }
            .font(.system(size: look.typeSize(10)).monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: look.typeSize(70), alignment: .trailing)
        }
    }
}

struct Bar: View {
    @Environment(\.petAppearance) private var look

    let fraction: Double
    let color: Color

    var body: some View {
        QuotaBar(value:fraction,tint:color,style:look.barStyle,scale:look.length(1))
    }
}

/// 세션 칸 — 머리줄 「≡ 세션 ▲」(접으면 「입력 1 · 진행 2 · 완료 2 ▼」) 아래 한 줄씩
struct SessionSection: View {
    @Environment(\.petAppearance) private var look

    let sessions: [AgentSession]
    let now: Date
    var folded = false
    var hovered: String?
    var space = "pet"

    var body: some View {
        VStack(alignment: .leading, spacing: look.length(5)) {
            HStack(spacing: look.length(6)) {
                Image(systemName: "list.bullet").font(.system(size: look.length(10), weight: .semibold)).foregroundStyle(.secondary).frame(width: look.length(7))
                look.shaded(Text(T("세션"))).font(.system(size: look.typeSize(12), weight: .semibold))
                Spacer(minLength: look.length(4))
                if folded { SessionCounts(sessions: sessions) }
                Caret(folded: folded)
            }
            .contentShape(Rectangle())
            .hitTarget(.header(.sessions), in: space)
            if !folded {
                SessionRows(sessions: sessions, now: now, hovered: hovered, space: space)
            }
        }
    }
}

/// 접은 세션 칸의 개수: 0개는 빼고, 입력 필요는 주황·작업 중은 파랑·작업 완료는 회색
struct SessionCounts: View {
    @Environment(\.petAppearance) private var look
    let sessions: [AgentSession]

    var body: some View {
        let entries: [(state: SessionState, text: String, color: Color)] = [
            (.waiting, T("입력 {0}", count(.waiting)), sessionTint(.waiting)),
            (.working, T("진행 {0}", count(.working)), sessionTint(.working)),
            (.done, T("완료 {0}", count(.done)), Color.secondary),
        ]
        let parts = entries.filter { count($0.state) > 0 }
        HStack(spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 { look.shaded(Text(" · ")).foregroundStyle(.tertiary) }
                look.shaded(Text(part.text)).foregroundStyle(part.color)
            }
        }
        .font(.system(size: look.typeSize(10)).monospacedDigit())
        .fixedSize()
    }

    private func count(_ state: SessionState) -> Int { sessions.filter { $0.state == state }.count }
}

/// 세션 줄들: 8개까지, 넘으면 7줄과 「외 N개」
struct SessionRows: View {
    @Environment(\.petAppearance) private var look
    let sessions: [AgentSession]
    let now: Date
    var hovered: String?
    var space = "pet"

    var body: some View {
        let (shown, hidden) = visibleSessions(sessions)
        ForEach(shown) { session in
            SessionRow(session: session, now: now, hovered: hovered == session.id)
                .hitTarget(.session(session.id), in: space)
        }
        if hidden > 0 {
            look.shaded(Text(T("외 {0}개", hidden))).font(.system(size: look.typeSize(10))).foregroundStyle(.tertiary)
                .padding(.leading, look.length(11))
        }
    }
}

/// 세션 상태 색: 입력 필요 주황, 작업 중 파랑, 작업 완료 초록, 그 밖엔 흐린 회색
func sessionTint(_ state: SessionState) -> Color {
    switch state {
    case .waiting: return Color(red:1,green:0.71,blue:0.34)
    case .working: return Color(red:0.39,green:0.74,blue:1)
    case .done: return Color(red:0.38,green:0.87,blue:0.76)
    case .unknown: return Color(nsColor: .tertiaryLabelColor)
    }
}

/// 세션 한 줄: 「● 이름 ……………… ◌ 작업 중 12분」 — 앞의 점은 도구(주황 Claude, 초록 Codex). Windows 판과 같은 모양
struct SessionRow: View {
    @Environment(\.petAppearance) private var look

    let session: AgentSession
    let now: Date
    var hovered = false

    var body: some View {
        let tint = sessionTint(session.state)
        HStack(spacing: look.length(6)) {
            Circle().fill(toolTint(session.tool)).frame(width: look.length(5), height: look.length(5))
            look.shaded(Text(session.name)).font(.system(size: look.typeSize(11))).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: look.length(6))
            HStack(spacing: look.length(4)) {
                SessionIcon(state: session.state, color: tint)
                look.shaded(Text(sessionStatusText(session, now: now)))
                    .font(.system(size: look.typeSize(10), weight: .medium).monospacedDigit())
                    .foregroundStyle(tint)
            }
            .fixedSize()
        }
        .contentShape(Rectangle())
        .background {
            if hovered {
                RoundedRectangle(cornerRadius: look.length(5)).fill(Color.white.opacity(0.12))
                    .padding(.horizontal, -look.length(5)).padding(.vertical, -look.length(2.5))
            }
        }
    }
}

/// 상태 기호: 작업 중은 도는 고리, 입력 필요는 주황 동그라미 안 「!」, 작업 완료는 초록 체크, 알 수 없음은 비움
struct SessionIcon: View {
    @Environment(\.petAppearance) private var look
    let state: SessionState
    let color: Color

    var body: some View {
        Group {
            switch state {
            case .working:
                if renderingStill || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    Circle().trim(from: 0, to: 0.75)
                        .stroke(color, style: StrokeStyle(lineWidth: max(1.5, look.length(1.6)), lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(look.length(1.5))
                } else {
                    SpinningArc(color: NSColor(srgbRed: 0.39, green: 0.74, blue: 1, alpha: 1), lineWidth: max(1.5, look.length(1.6)))
                }
            case .waiting:
                Image(systemName: "exclamationmark.circle.fill").font(.system(size: look.length(11), weight: .semibold)).foregroundStyle(color)
            case .done:
                Image(systemName: "checkmark").font(.system(size: look.length(9.5), weight: .bold)).foregroundStyle(color)
            case .unknown:
                Color.clear
            }
        }
        .frame(width: look.length(12), height: look.length(12))
    }
}

/// 그림 저장(--snapshot) 중에는 도는 표시 대신 멈춘 기호를 그린다(ImageRenderer 는 AppKit 뷰를 못 그린다)
var renderingStill = false

/// 작업 중 표시 — 270° 고리가 1.5초에 한 바퀴 돈다(Windows 판과 같은 모양). 회전은 Core Animation 에 맡겨 화면 합성기가 돌리므로
/// 앱 CPU 를 거의 안 쓴다(SwiftUI 애니메이션은 앱이 매 프레임 다시 그려 3~5% 를 썼다). 「동작 줄이기」를 켜 두면 멈춰 있다.
struct SpinningArc: NSViewRepresentable {
    let color: NSColor
    let lineWidth: CGFloat
    func makeNSView(context: Context) -> SpinnerView { SpinnerView(frame: .zero) }
    func updateNSView(_ view: SpinnerView, context: Context) {
        view.configure(color: color, lineWidth: lineWidth)
    }
}

final class SpinnerView: NSView {
    private let arc = CAShapeLayer()
    private var lineWidth: CGFloat = 1.5

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineCap = .round
        layer?.addSublayer(arc)
    }

    required init?(coder: NSCoder) { nil }

    func configure(color: NSColor, lineWidth: CGFloat) {
        arc.strokeColor = color.cgColor
        self.lineWidth = lineWidth
        arc.lineWidth = lineWidth
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.bounds = bounds
        arc.position = CGPoint(x: bounds.midX, y: bounds.midY)  // 가운데를 축으로 돈다
        let inset = lineWidth / 2 + max(0, (bounds.width - bounds.width * 0.82) / 2)
        let rect = bounds.insetBy(dx: inset, dy: inset)
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: rect.width / 2, startAngle: .pi / 2,
                    endAngle: .pi / 2 - 1.5 * .pi, clockwise: true)
        arc.path = path
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        arc.contentsScale = window.backingScaleFactor
        guard arc.animation(forKey: "spin") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi  // 시계 방향
        spin.duration = 1.5
        spin.repeatCount = .infinity
        spin.isRemovedOnCompletion = false
        arc.add(spin, forKey: "spin")
    }
}

// MARK: - 창

/// 창 바탕 유리: Dock 이 쓰는 유리 효과(glassBackground)를 같은 값으로 쓴다. 흐림·가장자리 굴절·테두리 빛을 따로 고를 수 있다.
/// 공개 API 가 아니라서 macOS 25 이하에서는 뒤 화면을 흐리기만 하고, 그것도 없으면 어두운 막만 남는다(글자는 그대로 보인다).
final class GlassView: NSView {
    private let backdrop = (NSClassFromString("CABackdropLayer") as? CALayer.Type)?.init()
    /// 유리의 모양(둥근 네모). 굴절과 테두리 빛은 이 모양의 가장자리를 따라간다
    private let edge = (NSClassFromString("CASDFElementLayer") as? CALayer.Type)?.init()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .continuous
        autoresizingMask = [.width, .height]
        guard let backdrop else { return }
        backdrop.setValue(true, forKey: "windowServerAware")
        backdrop.setValue(1.0, forKey: "scale")
        fill(backdrop, in: layer)
        guard GlassSurface.native, let edge, let shape = (NSClassFromString("CASDFLayer") as? CALayer.Type)?.init() else { return }
        shape.name = "shape"
        fill(shape, in: backdrop)
        fill(edge, in: shape)
    }
    required init?(coder: NSCoder) { nil }

    private func fill(_ layer: CALayer, in parent: CALayer?) {
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        parent?.addSublayer(layer)
    }

    /// Dock 이 쓰는 값. 비워 두면 엉뚱한 굴절이 남아 쓰지 않는 것도 0 으로 적는다. 테두리 빛은 GlassBackground 가 그린다
    private static let dock: [String: Any] = {
        var values: [String: Any] = [
            "inputSourceSublayerName": "shape", "inputInnerRefractionHeight": 20, "inputRefractionDistance0": -1,
            "inputFaceOpacity": 1, "inputFaceColorMatrixWhite": 0.8, "inputFaceColorMatrixBlack": 0.05, "inputFaceColorMatrixSaturation": 1,
            "inputFaceColorMatrixFillColor": CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.05),
            "inputFaceColorMatrixMaxLuma": 1, "inputFaceColorMatrixMaxLumaSDR": 1, "inputMaxHeadroom": 9999, "inputClamp": 1,
            "inputSDRHoldingToneWhite": 1, "inputSDRGradientDistance0": 1, "inputSDRGradientDistance1": 1,
        ]
        for n in 0...3 { values["inputBlurOpacity\(n)"] = 1; values["inputBlurDistance\(n)"] = 0 }
        for name in ["OuterRefractionAmount", "OuterRefractionHeight", "RefractionDistance1", "RefractionOpacity", "BleedAmount", "BleedHeight",
                     "BleedBlurRadius", "BleedOpacity", "ShadowAmount", "ShadowHeight", "ShadowOpacity", "ShadowBlurRadius", "ShadowRadius",
                     "RingShadowStrokeWidth", "RingShadowOpacity", "KeyFillHighlightHeight", "KeyFillHighlightAmount", "BlurFillBlurRadius",
                     "BlurFillLightenOpacity", "BlurFillDarkenOpacity", "BlurFillNormalOpacity", "SDRHoldingToneEnabled", "SDRShadowOpacity"] {
            values["input" + name] = 0
        }
        return values
    }()

    func set(blur: Int, gloss: Int, radius: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        layer?.cornerRadius = radius
        edge?.cornerRadius = radius
        edge?.cornerCurve = .continuous
        let soft = GlassSurface.radius(blur), shine = Double(gloss) / 50
        let glass = GlassSurface.native ? Self.filter("glassBackground", Self.dock.merging([
            "inputBlurRadius": soft, "inputInnerRefractionAmount": -60 * shine,
        ]) { $1 }) : nil
        backdrop?.filters = [glass ?? Self.filter("gaussianBlur", ["inputRadius": soft, "inputNormalizeEdges": true])].compactMap { $0 }
    }

    private static func filter(_ type: String, _ values: [String: Any]) -> NSObject? {
        let make = NSSelectorFromString("filterWithType:")
        guard let filters = NSClassFromString("CAFilter") as? NSObject.Type, filters.responds(to: make),
              let filter = filters.perform(make, with: type)?.takeUnretainedValue() as? NSObject else { return nil }
        for (key, value) in values { filter.setValue(value, forKey: key) }
        return filter
    }
}

enum GlassSurface {
    /// 「배경 블러」 0~100% → 흐림 반지름. 약한 쪽을 곱게 고를 수 있게 천천히 커진다(15% 2 · 50% 14 · 100% 40). 실제 Dock 은 0% 에 가깝지만 글자가 겹쳐 보여 조금 흐린 15% 를 기본으로 쓴다
    static func radius(_ blur: Int) -> Double { 40 * pow(Double(blur) / 100, 1.5) }
    /// Dock 의 유리 효과를 쓸 수 있는지(macOS 26 부터). 판마다 항목이 다를 수 있어 굴절 값과 모양 층까지 있을 때만 쓴다
    static let native: Bool = {
        let list = NSSelectorFromString("filterTypes"), make = NSSelectorFromString("filterWithType:"), keys = NSSelectorFromString("inputKeys")
        guard NSClassFromString("CASDFLayer") is CALayer.Type, NSClassFromString("CASDFElementLayer") is CALayer.Type,
              let filters = NSClassFromString("CAFilter") as? NSObject.Type, filters.responds(to: list), filters.responds(to: make),
              (filters.perform(list)?.takeUnretainedValue() as? [String])?.contains("glassBackground") == true,
              let glass = filters.perform(make, with: "glassBackground")?.takeUnretainedValue() as? NSObject, glass.responds(to: keys) else { return false }
        return (glass.perform(keys)?.takeUnretainedValue() as? [String])?.contains("inputInnerRefractionAmount") == true
    }()
    /// 글자가 묻히지 않게 까는 어두운 막. 「배경 투명도」 0% 는 거의 비치지 않고 100% 는 막이 없다
    static func dim(_ transparency: Int) -> Double { 0.92 * (1 - Double(transparency) / 100) }

    /// 「유리 색」. -1 은 색을 넣지 않고 뒤 화면 색을 그대로 비춘다. 나머지는 0xRRGGBB(직접 고른 색도 같은 꼴로 기억한다)
    static let tints = [-1, 0x2F6BFF, 0x0FA3A3, 0x2E9E4F, 0xE07B1F, 0xDC3F45, 0xD9468F, 0x7C4DF0, 0x566173]
    static let customTint = 0x2F6BFF
    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    static func rgb(_ color: Color) -> Int? {
        guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        return [c.redComponent, c.greenComponent, c.blueComponent].reduce(0) { $0 << 8 | Int((min(max($1, 0), 1) * 255).rounded()) }
    }
    /// 유리에 까는 색. 밝은 색을 골라도 흰 글자가 읽히게 어둡게 낮춘다
    static func shade(_ rgb: Int) -> Color {
        let parts = [16, 8, 0].map { pow(Double(rgb >> $0 & 255) / 255, 2.2) }
        let light = 0.2126 * parts[0] + 0.7152 * parts[1] + 0.0722 * parts[2]
        let k = min(1, 0.18 / max(light, 0.001))
        return Color(.sRGBLinear, red: parts[0] * k, green: parts[1] * k, blue: parts[2] * k)
    }

    /// 내용 뒤에 유리를 깔고 블러를 맞춘다. 설정이 바뀌면 다시 부른다
    static func mount(_ content: NSView, in root: NSView, blur: Int, gloss: Int, radius: CGFloat) {
        let glass = root.subviews.lazy.compactMap { $0 as? GlassView }.first ?? GlassView(frame: root.bounds)
        if content.superview !== root {
            content.autoresizingMask = [.width, .height]
            content.frame = root.bounds
            root.addSubview(content)
        }
        if glass.superview == nil { root.addSubview(glass, positioned: .below, relativeTo: content) }
        glass.set(blur: blur, gloss: gloss, radius: radius)
        root.window?.invalidateShadow()
    }
}

/// 유리에 까는 색과 어두운 막. 색을 고르면 막을 얇게 하고 그만큼 색을 채운다
struct GlassFill: View {
    let transparency: Int
    let tint: Int

    var body: some View {
        let dim = GlassSurface.dim(transparency)
        ZStack {
            if tint >= 0 { GlassSurface.shade(tint).opacity(0.5 + 0.45 * dim) }
            Color.black.opacity(tint < 0 ? dim : dim * 0.55)
        }
    }
}

/// 「직접 고르기」가 여는 맥 색상 창. 색을 움직이는 동안 바로바로 알린다
final class GlassColorPanel: NSObject {
    static let shared = GlassColorPanel()
    private var choose: (Int) -> Void = { _ in }

    func open(_ rgb: Int, _ choose: @escaping (Int) -> Void) {
        let panel = NSColorPanel.shared
        panel.setTarget(nil)  // 여는 동안 색을 맞추는 것은 고른 것이 아니다
        panel.showsAlpha = false
        panel.isContinuous = true
        panel.color = NSColor(GlassSurface.color(rgb))
        self.choose = choose
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.orderFront(nil)
    }

    @objc private func changed(_ panel: NSColorPanel) {
        if let rgb = GlassSurface.rgb(Color(nsColor: panel.color)) { choose(rgb) }
    }
}

/// 유리 색 고르기: 준비된 색 동그라미 + 직접 고르기
struct GlassTintPicker: View {
    let tint: Int
    let names: [String]
    let custom: String
    let choose: (Int) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(zip(GlassSurface.tints, names)), id: \.0) { value, name in
                Button { choose(value) } label: {
                    ZStack {
                        if value < 0 {
                            Circle().fill(Color.primary.opacity(0.08))
                            Capsule().fill(Color.red).frame(width: 1.5, height: 17).rotationEffect(.degrees(45))
                        } else {
                            Circle().fill(GlassSurface.color(value))
                        }
                        Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)
                    }
                    .frame(width: 18, height: 18)
                    .padding(3)
                    .overlay { Circle().strokeBorder(tint == value ? Color.accentColor : .clear, lineWidth: 2) }
                    .contentShape(Circle())
                }
                .buttonStyle(.plain).help(name).accessibilityLabel(name)
                .accessibilityAddTraits(tint == value ? .isSelected : [])
            }
            let own = !GlassSurface.tints.contains(tint)
            Button { GlassColorPanel.shared.open(tint < 0 ? GlassSurface.customTint : tint, choose) } label: {
                ZStack {
                    Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                    if own { Circle().fill(GlassSurface.color(tint)).padding(4) }
                    Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 1)
                }
                .frame(width: 18, height: 18)
                .padding(3)
                .overlay { Circle().strokeBorder(own ? Color.accentColor : .clear, lineWidth: 2) }
                .contentShape(Circle())
            }
            .buttonStyle(.plain).help(custom).accessibilityLabel(custom)
            .accessibilityAddTraits(own ? .isSelected : [])
        }
    }
}

/// 어두운 막 + Dock 처럼 위아래만 살짝 밝은 실선 테두리
struct GlassBackground: ViewModifier {
    let transparency: Int
    let tint: Int
    let gloss: Int
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        content
            .shadow(color: .black.opacity(0.55), radius: 1.5, y: 0.5)
            .background { GlassFill(transparency: transparency, tint: tint).clipShape(shape) }
            .overlay {
                ZStack {
                    // Dock 에서 잰 밝기: 맨 바깥이 가장 밝고 안쪽 1.5pt 에서 사라진다
                    line(shape, 0.5, 0.17)
                    line(shape, 1, 0.15)
                    line(shape, 1.5, 0.07)
                }
                .allowsHitTesting(false)
            }
    }

    private func line(_ shape: RoundedRectangle, _ width: CGFloat, _ strength: Double) -> some View {
        let light = strength * Double(gloss) / 50
        return shape.strokeBorder(LinearGradient(
            stops: [.init(color: .white.opacity(light), location: 0), .init(color: .white.opacity(light * 0.35), location: 0.08),
                    .init(color: .white.opacity(light * 0.15), location: 0.5), .init(color: .white.opacity(light * 0.35), location: 0.92),
                    .init(color: .white.opacity(light), location: 1)],
            startPoint: .top, endPoint: .bottom), lineWidth: width)
    }
}

/// 글자 위를 눌러도 창이 끌리도록 클릭은 모두 이 뷰가 받는다(누를 곳은 PanelInput 이 가려낸다)
final class TranslucentRoot: NSView {
    let input = PanelInput()

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { input.mouseDown(event, in: window) }
    override func rightMouseUp(with event: NSEvent) { input.onRightClick?(event) }
    override func updateTrackingAreas() { super.updateTrackingAreas(); input.track(self) }
    override func mouseMoved(with event: NSEvent) { input.moved(event) }
    override func mouseExited(with event: NSEvent) { input.onHover?(nil) }
}

/// 떠 있는 창·세션 패널의 마우스: 끌면 창을 옮기고(draggable), 끌지 않고 눌렀다 떼면 그 자리를 onClick 으로,
/// 마우스를 올리면 onHover 로(앞에 있지 않은 창이어도). 자리는 SwiftUI 와 같은 좌표(내용의 왼쪽 위에서부터)
final class PanelInput {
    var draggable = true
    var onClick: ((NSPoint) -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onHover: ((NSPoint?) -> Void)?
    /// 좌표를 잴 뷰(SwiftUI 를 품은 뷰)
    weak var content: NSView?
    private var area: NSTrackingArea?

    func point(_ event: NSEvent) -> NSPoint? {
        guard let content else { return nil }
        let p = content.convert(event.locationInWindow, from: nil)
        return NSPoint(x: p.x, y: content.isFlipped ? p.y : content.bounds.height - p.y)
    }

    func mouseDown(_ event: NSEvent, in window: NSWindow?) {
        guard let window else { return }
        let startMouse = NSEvent.mouseLocation
        let startOrigin = window.frame.origin
        var moved = false
        // 손을 뗄 때까지: 3pt 넘게 움직이면 창을 옮기고, 아니면 누른 것으로 본다
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            if !moved && hypot(now.x - startMouse.x, now.y - startMouse.y) < 3 { continue }
            guard draggable else { continue }
            moved = true
            window.setFrameOrigin(NSPoint(x: startOrigin.x + now.x - startMouse.x, y: startOrigin.y + now.y - startMouse.y))
        }
        if !moved, let p = point(event) { onClick?(p) }
    }

    func moved(_ event: NSEvent) { onHover?(point(event)) }

    func track(_ view: NSView) {
        if let area { view.removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: view, userInfo: nil)
        view.addTrackingArea(next)
        area = next
    }
}

// MARK: - 메뉴 막대 간단 모드

/// 메뉴 막대 간단 모드: 시계 왼쪽에 한도마다 동그란 게이지(Windows 판 TaskbarGauge 와 같은 그림).
/// 테두리 길이가 남은 비율, 가운데 숫자가 남은 %, 앞의 색 점이 회사(주황 Claude, 초록 ChatGPT).
/// 입력이 필요한 세션이 있으면 맨 앞에 주황 「!」. 왼쪽 클릭 = 세션 패널, 오른쪽 클릭 = 메뉴(한 번·두 번은 AppDelegate 가 가린다)
final class MenuBarGauge: NSObject, NSViewToolTipOwner {
    private let item: NSStatusItem
    var onLeftClick: (() -> Void)?
    var onRightClick: (() -> Void)?
    private var tips: [NSView.ToolTipTag: String] = [:]
    private var drawnKey: String?

    override init() {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        item.autosaveName = "AIUsageGauge"  // ⌘ 를 누르고 끌어 옮긴 자리를 기억한다
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel(T("AI 사용량"))
        }
    }

    @objc private func clicked() {
        if NSApp.currentEvent?.type == .rightMouseUp { onRightClick?() } else { onLeftClick?() }
    }

    func remove() { NSStatusBar.system.removeStatusItem(item) }

    /// 게이지 단추의 창(이 창을 누른 것은 세션 패널 바깥 클릭이 아니다)
    var window: NSWindow? { item.button?.window }

    /// 게이지가 화면에 놓인 자리(세션 패널을 그 아래에 띄운다)
    var screenFrame: NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// 메뉴 막대 게이지 자리에서 메뉴를 연다(메뉴 막대 아이콘 메뉴처럼 바로 아래에)
    func showMenu(_ menu: NSMenu) {
        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    /// 실제 메뉴 막대 높이(pt). NSStatusBar.system.thickness 는 메뉴 막대가 30pt 인 macOS 27 에서도 22 를 돌려줘서
    /// 게이지가 그 높이에 맞춰 작게(원 지름 16pt, 숫자 7pt) 그려졌다. 화면 맨 위에서 쓸 수 있는 영역까지의 거리로 잰다.
    /// 메뉴 막대를 자동으로 숨겨 잴 수 없으면 thickness 를 쓴다.
    static var barHeight: CGFloat {
        let measured = NSScreen.screens.map { $0.frame.maxY - $0.visibleFrame.maxY }.filter { $0 > 0 }.max() ?? 0
        return max(NSStatusBar.system.thickness, measured)
    }

    @MainActor func update(model:UsageModel) {
        guard let button=item.button else {return}
        let waiting=model.showSessions ? model.sessions.filter{$0.state == .waiting}.count : 0
        let readings=Readout.live(model)
        let height=min(32,Self.barHeight)
        let dark=button.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) != .aqua
        let key="\(height)|\(dark)|\(Design.allLimits)|\(Design.menu)|\(Design.vertical)|\(Display.mode)|\(Display.size)|\(waiting)|\(readings)"
        guard key != drawnKey else {return}
        drawnKey=key
        let drawing=GaugeDrawing.make(readouts:readings,waiting:waiting,size:Display.size,height:height,dark:dark,iconOnly:Display.mode != 1)
        button.image=drawing.image
        button.imageScaling = .scaleNone
        item.length=drawing.image.size.width
        button.removeAllToolTips()
        tips=[:]
        for (x,width,text) in drawing.hits {
            let tag=button.addToolTip(NSRect(x:x,y:0,width:width,height:height),owner:self,userData:nil)
            tips[tag]=text
        }
        button.setAccessibilityLabel(T("AI 사용량")+" · "+readings.map(\.tip).joined(separator:", "))
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        tips[tag] ?? ""
    }
}

/// 메뉴 막대 게이지를 누르면 바로 아래로 내려오는 세션 패널(Windows 판 SessionPopup 과 같은 내용).
/// 줄을 누르면 그 대화를 열고 닫힌다. 바깥을 누르거나 Esc, 게이지를 다시 누르면 닫힌다.
/// 초점을 뺏지 않는 패널이지만 Esc 를 받으려고 key 창은 된다(쓰던 앱은 앞에 그대로)
final class SessionPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

struct SessionPanelView: View {
    @ObservedObject var model: UsageModel
    var body: some View { PetView(inMenu:true,model:model) }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate, UNUserNotificationCenterDelegate {
    private lazy var history = UsageHistory()
    private lazy var alerts = LimitAlerts()
    private let trends = TrendModel()
    private var trendWindow: NSWindow?
    private var scanned = SourceScan()
    private var readOnlyRows: [UsageEvent] = []
    private var scanning = false
    private var activeUser: UsageAccount?
    private var permissionAskedAt: Date?
    private var sending = false
    private var enabled: Bool { UserDefaults.standard.object(forKey: "limitAlerts") as? Bool ?? true }
    private var modelAlerts: Bool { UserDefaults.standard.object(forKey: Shown.modelAlertsKey) as? Bool ?? false }
    // Claude Code 가 응답하면(대화 기록이 바뀌면) 곧 `claude /usage` 를 묻고, 그 밖에는 5분마다 — 5초마다 때인지 본다(Windows 판과 같다)
    private let activity = ClaudeActivityWatcher()
    private var usageAskedAt: Date?
    private var askingUsage = false
    private var liveRows: [UsageEvent] { UsageEvent.liveRows(claude: model.claude, codex: codex, gemini: model.gemini) }
    private var askingGemini = false
    // CLI 자동 업데이트(Windows 판과 같다): 1분마다 때가 된 도구가 쉬고 있는지 본다. 업데이트하는 동안 그 도구에는 값을 묻지 않는다
    private var cliDue: [SessionTool: Date] = Dictionary(uniqueKeysWithValues: CLIUpdater.tools.map { ($0, Date().addingTimeInterval(CLIUpdater.firstDelay)) })
    private var cliLastBusy: [SessionTool: Date] = Dictionary(uniqueKeysWithValues: CLIUpdater.tools.map { ($0, Date()) })
    private var cliNoted: Set<SessionTool> = []
    private var cliUpdating: SessionTool?
    private var trendOpen: Bool { trendWindow?.isVisible == true || trendWindow?.isMiniaturized == true }

    @objc private func openTrend() {
        if trendWindow == nil {
            // 크기는 고정(Windows 판과 같다) — 창 안 그림이 늘 같은 모양이도록
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 630, height: trendHeight(shownProviders)),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: TrendScreen(data: trends, model: model))
            w.center()
            trendWindow = w
        }
        if !trendOpen { trends.month = false }
        fitTrendWindow()
        trendWindow?.title = T("사용 추이")
        trendWindow?.deminiaturize(nil); trendWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        syncUsage()
        scanHistory()
    }

    /// 켜 둔 회사 수(사용 추이 창 높이)
    private var shownProviders: Int { Pane.providers.filter { model.shows($0) }.count }

    /// 사용 추이 창 높이를 켜 둔 회사 수에 맞춘다(위 모서리는 그대로)
    private func fitTrendWindow() {
        guard let w = trendWindow else { return }
        let height = trendHeight(shownProviders)
        guard abs(w.contentLayoutRect.height - height) > 1 else { return }
        var frame = w.frame
        let newFrame = w.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 630, height: height))
        frame.origin.y += frame.height - newFrame.height
        frame.size = newFrame.size
        w.setFrame(frame, display: true)
    }

    private func scanHistory() {
        guard !scanning else { return }
        scanning = true
        let n = millis(Date()), user = UsageAccount(now: n), previous = scanned
        DispatchQueue.global(qos: .utility).async {
            var scanner = previous
            let rows = scanner.read(user, now: n)
            let updated = scanner
            DispatchQueue.main.async {
                self.scanning = false
                let current = millis(Date())
                let live = UsageAccount(now: current)
                guard live == user else {
                    if self.trendOpen {
                        self.showResults(live, now: current)
                        if live.since != current { self.scanHistory() }
                    }
                    return
                }
                if historyWriter && self.history.merge(rows, now: current) { self.scanned = updated }
                if !historyWriter { self.readOnlyRows = rows }
                self.showResults(user, now: current)
            }
        }
    }
    private func showResults(_ user: UsageAccount, now: Int64) {
        trends.now = now
        trends.results = TrendResult.calculate(history.visibleRows + readOnlyRows, user: user, now: now)
        trendWindow?.title = T("사용 추이")
    }
    private func syncUsage() {
        let n = millis(Date()), user = UsageAccount(now: n)
        let changed = activeUser != user
        activeUser = user
        if historyWriter {
            if !enabled { alerts.cancel() }
            else {
                if !model.showClaude { alerts.cancel("claude") }
                if !model.showCodex { alerts.cancel("codex") }
                if !model.showGemini { alerts.cancel("gemini") }
            }
            history.recordLive(liveRows, user: user, now: n)
        }
        if trendOpen {
            showResults(user, now: n)
            if changed { scanHistory() }
        }
        sendNextAlert()
    }

    private func nextAlert(skipped: Bool) -> (notice: AlertNotice, state: AlertFile)? {
        let n = millis(Date()), keys = UsageAccount(now: n).keys.filter { Pane(rawValue: $0.key).map(model.shows) ?? false }
        return alerts.nextLive(claude: model.claude, codex: codex, gemini: model.gemini, keys: keys, now: n, enabled: enabled,
                               models: modelAlerts, skipped: skipped)
    }

    private func sendNextAlert() {
        guard historyWriter, !sending, enabled, Bundle.main.bundleURL.pathExtension == "app",
              !(Bundle.main.bundleIdentifier ?? "").isEmpty, nextAlert(skipped: false) != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        sending = true
        // 알림 허용은 시스템 설정에서 언제든 바뀌므로 기억해 두지 않고 보낼 때마다 본다
        center.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            DispatchQueue.main.async {
                self.sending = false
                if status == .notDetermined { self.askPermission(center) }
                else { self.deliverAlert(center, allowed: status != .denied) }
            }
        }
    }

    private func askPermission(_ center: UNUserNotificationCenter) {
        // 묻지 못하고 오류가 났으면 5분 뒤에 다시 묻는다
        if let asked = permissionAskedAt, Date().timeIntervalSince(asked) < 300 { return }
        permissionAskedAt = Date()
        sending = true
        center.requestAuthorization(options: [.alert, .sound]) { _, error in
            DispatchQueue.main.async {
                self.sending = false
                if error == nil { self.sendNextAlert() }
            }
        }
    }

    private func deliverAlert(_ center: UNUserNotificationCenter, allowed: Bool) {
        guard enabled, let c = nextAlert(skipped: !allowed) else { return }
        let previous = alerts.state
        guard alerts.save(c.state) else { return }
        if !allowed { sendNextAlert(); return }
        let content = UNMutableNotificationContent()
        content.title = c.notice.title; content.body = c.notice.body ?? ""; content.sound = .default
        sending = true
        center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)) { error in
            DispatchQueue.main.async {
                self.sending = false
                if error != nil {
                    if self.alerts.state == c.state { _ = self.alerts.save(previous) }
                } else { self.sendNextAlert() }
            }
        }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    @objc private func toggleAlerts() {
        UserDefaults.standard.set(!enabled, forKey: "limitAlerts")
        if !enabled && historyWriter { alerts.cancel() }
        sendNextAlert()
    }
    /// 「모델별 한도도 알림」 — 「한도 알림」이 꺼져 있으면 흐리게(누를 수 없음)
    @objc private func toggleModelAlerts() {
        guard enabled else { return }
        UserDefaults.standard.set(!modelAlerts, forKey: Shown.modelAlertsKey)
        if historyWriter { alerts.applyPreferences(enabled: enabled, models: modelAlerts) }
        sendNextAlert()
    }
    /// 「모델별 한도 보이기 (Fable 등)」 — 작은 창·상세 줄에서 모델별 줄을 빼거나 넣는다(/usage 조회·기록은 그대로)
    @objc private func toggleModelDisplay() {
        model.showModels.toggle()
        UserDefaults.standard.set(model.showModels, forKey: Shown.modelsKey)
        updateLabelExtra()
        afterUpdate()
    }

    /// 보일 칸 이름 중 가장 긴 것에 맞춰 이름 칸을 늘린다(최대 64, 기본 이름만 있으면 0 — 지금 모양 그대로)
    private func updateLabelExtra() {
        let extra = labelExtra(model)
        if model.appearance.labelExtra != extra { model.appearance.labelExtra = extra }
    }

    /// 지금 `claude /usage` 를 물을 때인지 본다(처음·Claude Code 응답 직후·5분마다)
    @objc private func checkClaudeUsage() {
        guard model.showClaude, ClaudeUsageCommand.disabledReason() == nil else { return }
        activity.ensure()
        if let reason = ClaudeActivityWatcher.due(now: Date(), lastAsked: usageAskedAt, pending: activity.pending()) {
            askClaudeUsage(reason)
        }
    }

    /// Antigravity `agy /quota` 로 Gemini 한도를 묻는다(5분마다·새로고침·켤 때). 로그인 전이면 묻지 않는다
    private func askGemini() {
        guard !askingGemini, model.showGemini, cliUpdating != .gemini, GeminiQuota.blockedReason() == nil else { return }
        askingGemini = true
        DispatchQueue.global(qos: .utility).async {
            GeminiQuota.fetch()
            DispatchQueue.main.async {
                self.askingGemini = false
                self.refreshLocal()
            }
        }
    }

    private func askClaudeUsage(_ reason: String) {
        guard !askingUsage, model.showClaude, cliUpdating != .claude, ClaudeUsageCommand.disabledReason() == nil else { return }
        askingUsage = true
        usageAskedAt = Date()
        activity.take()
        DispatchQueue.global(qos: .utility).async {
            ClaudeUsageCommand.fetch(reason: reason)
            DispatchQueue.main.async {
                self.askingUsage = false
                self.refreshLocal()
            }
        }
    }

    private var preferencesWindow: NSWindow?
    private let preferences = SettingsState()

    @objc private func showPreferences() {
        closeSessionPanel()
        preferences.apply = { [weak self] action in self?.applyPreference(action) }
        preferences.diagnostics = { [weak self] in self?.detailLines().joined(separator:"\n") ?? "" }
        if preferencesWindow == nil {
            let win = NSWindow(contentRect:NSRect(x:0,y:0,width:740,height:540),
                               styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            win.title = T("AI 사용량 설정")
            win.isReleasedWhenClosed = false
            win.contentMinSize = NSSize(width:680,height:510)
            win.appearance = SettingsTheme.current.appearance
            win.contentView = NSHostingView(rootView: UsagePreferences(model:model,state:preferences))
            win.center()
            win.setFrameAutosaveName("UsagePreferences2")  // 예전 큰 창의 크기를 이어 쓰지 않는다
            preferencesWindow = win
        }
        preferences.revision += 1
        NSApp.activate(ignoringOtherApps:true)
        preferencesWindow?.deminiaturize(nil)
        preferencesWindow?.makeKeyAndOrderFront(nil)
    }

    private func applyPreference(_ action:PreferenceAction) {
        let d = UserDefaults.standard
        let item = NSMenuItem()
        switch action {
        case .theme(let theme):
            SettingsTheme.current = theme
            preferencesWindow?.appearance = theme.appearance
            preferences.revision += 1
            return
        case .mode(let v): setDisplayMode(v)
        case .dock(let value):
            let policy: NSApplication.ActivationPolicy = value ? .regular : .accessory
            if NSApp.activationPolicy() == policy || NSApp.setActivationPolicy(policy) {
                d.set(value,forKey:"showInDock")
                applyDisplayMode()
                DispatchQueue.main.async { self.showPreferences() }
            }
        case .allLimits(let value): d.set(value, forKey:"menuAllLimits")
        case .style(let key,let value):
            if d.integer(forKey:"menuStyle") == 6 && d.object(forKey:"menuAllLimits") == nil {
                d.set(true, forKey:"menuAllLimits")
            }
            d.set(value,forKey:key)
            if key=="verticalStyle" { d.set(4,forKey:"menuStyle") }
        case .pin(let pane,let key): d.set(key,forKey:"pin."+pane.rawValue)
        case .showMenu(let pane,let on):
            for p in Design.services(model) { d.set(false,forKey:"hideMenu."+p.rawValue) }
            if on || Design.services(model).count>1 { d.set(!on,forKey:"hideMenu."+pane.rawValue) }
        case .warn(let flag): d.set(flag,forKey:"flagLow")
        case .visibility(let pane):
            switch pane {
            case .sessions: toggleSessions()
            case .claude: toggleClaude()
            case .codex: toggleCodex()
            case .gemini: toggleGemini()
            }
        case .fold(let pane): toggleFold(pane)
        case .foldAll(let folded): item.tag=folded ? 1 : 0; foldAll(item)
        case .order(let panes):
            guard panes.count==4,Set(panes)==Set(Pane.standard) else {return}
            model.order=panes
            d.set(panes.map(\.rawValue),forKey:Pane.orderKey)
        case .models: toggleModelDisplay()
        case .setting(let key,let n):
            item.representedObject=key.rawValue;item.tag=n;chooseAppearance(item)
        case .previewGlass(let on): previewGlass(on)
        case .size(let n): item.tag=n;chooseMenuBarSize(item)
        case .reset: resetPosition()
        case .alerts: toggleAlerts()
        case .modelAlerts: toggleModelAlerts()
        case .login: toggleLoginItem()
        case .cli: toggleCLIUpdate()
        case .language(let code): item.representedObject=code;chooseLanguage(item)
        case .connect: connectClaudeCode()
        case .update: manualCheckForUpdate()
        case .refresh: refreshAll()
        case .trends: openTrend()
        case .quit: quit()
        case .resetDesign:
            SettingsTheme.current = .system
            preferencesWindow?.appearance = nil
            for key in ["widgetBar","menuStyle","menuAllLimits","verticalStyle",Display.sizeKey] { d.removeObject(forKey:key) }
            for key in PetSetting.allCases {
                item.representedObject=key.rawValue;item.tag=PetAppearance()[key];chooseAppearance(item)
            }
        }
        if model.appearance.barStyle != Design.bar { model.appearance.barStyle = Design.bar }
        preferences.revision += 1
        model.objectWillChange.send()
        afterUpdate()
    }

    private let model = UsageModel()
    private let claude = ClaudeReader()
    private let codex = CodexReader()
    private let claudeSessions = ClaudeSessionReader()
    private let codexSessions = CodexSessionReader()
    private let geminiSessions = GeminiSessionReader()
    private var panel: NSPanel!
    /// 사람이 둔 창의 왼쪽 아래 모서리. 창 높이가 바뀌어도 이 자리를 지키고 위로 늘거나 준다.
    private var anchor = NSPoint.zero
    private var applyingFrame = false
    private var appliedOrigin: NSPoint?
    private var anchorFromOldTop = false  // 예전 판이 기억한 위 모서리로 처음 띄웠으면, 값이 다 찬 높이로 한 번 다시 잰다
    private let translucentRoot = TranslucentRoot()
    private var hosting: NSHostingView<PetView>!
    private var updating = false
    private var updateRetry: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.afterLaunch()
        // 앱을 옮기거나 다시 깔아 상태 표시줄이 없는 경로를 가리키면, 이 앱이 걸었던 것이니 묻지 않고 새 경로로 고친다
        if ClaudeCodeLink.state() == .broken { ClaudeCodeLink.connect() }
        buildMainMenu()
        buildPanel()
        if CommandLine.arguments.contains("--settings") {
            if CommandLine.arguments.contains("--appearance-page") { preferences.page = 2 }
            DispatchQueue.main.async { self.showPreferences() }
        }
        refreshAll()
        applyDisplayMode()
        Timer.scheduledTimer(timeInterval: 15, target: self, selector: #selector(refreshLocal), userInfo: nil, repeats: true)
        Timer.scheduledTimer(timeInterval: 3, target: self, selector: #selector(refreshSessions), userInfo: nil, repeats: true)
        Timer.scheduledTimer(timeInterval: 300, target: self, selector: #selector(refreshServer), userInfo: nil, repeats: true)
        Timer.scheduledTimer(timeInterval: 5, target: self, selector: #selector(checkClaudeUsage), userInfo: nil, repeats: true)
        Timer.scheduledTimer(timeInterval: 60, target: self, selector: #selector(checkCLIUpdates), userInfo: nil, repeats: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + Updater.firstDelay) { [weak self] in self?.checkForUpdate(manual: false) }
        Timer.scheduledTimer(timeInterval: Updater.interval, target: self, selector: #selector(autoCheckForUpdate), userInfo: nil, repeats: true)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshAll),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(savePosition),
                                               name: NSWindow.didMoveNotification, object: panel)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    private func buildPanel() {
        hosting = NSHostingView(rootView: PetView(model: model))
        let size = hosting.fittingSize
        translucentRoot.frame = NSRect(origin: .zero, size: size)
        let input = translucentRoot.input
        input.content = hosting
        input.onClick = { [weak self] point in self?.click(point) }
        input.onHover = { [weak self] point in self?.hover(point) }
        // 오른쪽 한 번이면 메뉴(두 번째 클릭을 기다려 조금 늦게), 두 번이면 메뉴 막대 간단 모드로 — Windows 판과 같다
        input.onRightClick = { [weak self] event in
            guard let self, let view = self.panel.contentView else { return }
            let at = view.convert(event.locationInWindow, from: nil)
            self.rightClick(single: { [weak self] in self?.showMenu(at: at) }, double: { [weak self] in self?.setDisplayMode(1) })
        }

        // Codex 펫처럼: 다른 창 위, 모든 데스크톱·전체 화면 앱 위에 뜨고, 눌러도 지금 쓰는 앱의 초점을 뺏지 않는다
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = translucentRoot
        applyAppearance()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: .darkAqua)
        placePanel(reset: false)
        if Display.mode == 0 { panel.orderFrontRegardless() }
    }

    private func applyAppearance() {
        let look = model.appearance
        GlassSurface.mount(hosting, in: translucentRoot, blur: look.blur, gloss: look.gloss, radius: look.length(14))
        if ProcessInfo.processInfo.environment["AIUSAGE_DEBUG_VIEWS"] == "1" {
            func dumpView(_ view: NSView, _ indent: String) {
                fputs("\(indent)\(type(of: view))\n", stderr)
                for child in view.subviews { dumpView(child, indent + "  ") }
            }
            dumpView(translucentRoot, "")
        }
    }

    @objc private func refreshLocal() {
        model.now = Date()
        model.claude = claude.read(now: model.now)
        let codexSwitched = codex.readLog(now: model.now)
        model.codex = codex.current
        // Gemini 칸을 고른 적이 없으면 agy 로그인 여부를 따라 저절로 켜고 끈다(로그인하면 곧 값을 묻는다)
        if !Shown.geminiChosen {
            let auto = Shown.showGemini()
            if auto != model.showGemini {
                model.showGemini = auto
                if auto { askGemini() } else if historyWriter { alerts.cancel("gemini") }
                fitTrendWindow()
            }
        }
        // 회사 칸이 하나도 안 남으면(Claude·ChatGPT 를 끄고 저절로 켜진 Gemini 만 보다가 agy 에서 로그아웃) Claude 를 보인다 — Windows 판과 같다
        if !model.showClaude && !model.showCodex && !model.showGemini { model.showClaude = true }
        model.gemini = GeminiQuota.read(now: model.now)
        updateLabelExtra()
        syncUsage()
        refreshSessions()
        afterUpdate()
        if codexSwitched { refreshServer() }  // ChatGPT 계정이 바뀌었다: 5분 기다리지 않고 새 계정 값을 묻는다
    }

    /// 세션 상태는 자주 바뀌므로 3초마다 읽는다(파일 몇 개와 기록 끝부분만 읽어 가볍다).
    /// 「세션 보이기」를 꺼도 읽는다 — 메뉴 막대 게이지를 누르면 나오는 세션 패널이 쓴다(Windows 판과 같다)
    @objc private func refreshSessions() {
        let now = Date()
        let sessions = sortSessions(claudeSessions.read(now: now) + codexSessions.read(now: now) + geminiSessions.read(now: now))
        let resized = sessions.count != model.sessions.count  // 세션 칸이 생기거나 없어지거나 줄 수가 바뀌면 창 높이를 맞춘다
        model.now = now
        model.sessions = sessions
        for session in sessions where CLIUpdater.busy(session) { cliLastBusy[session.tool] = now }
        if let id = model.hovered, !sessions.contains(where: { $0.id == id }) { model.hovered = nil }
        if resized { afterUpdate() } else { updateGauge() }
        if sessionPanel?.isVisible == true { DispatchQueue.main.async { self.placeSessionPanel(animated: false) } }
    }

    @objc private func refreshServer() {
        askGemini()
        guard model.showCodex, cliUpdating != .codex else { return }  // ChatGPT 칸을 껐으면 codex 를 띄우지 않는다
        codex.refreshServer { [weak self] in
            guard let self else { return }
            self.model.codex = self.codex.current
            self.updateLabelExtra()
            self.syncUsage()
            self.afterUpdate()
        }
    }

    @objc private func refreshAll() {
        refreshLocal()
        refreshServer()
        askClaudeUsage("새로고침")
    }

    private func afterUpdate() {
        panel.contentView?.toolTip = detailLines().joined(separator: "\n")
        updateGauge()
        DispatchQueue.main.async { self.fitPanel();if self.sessionPanel?.isVisible == true { self.placeSessionPanel(animated:false) } }  // SwiftUI 가 새 값으로 다시 그린 뒤 크기를 맞춘다
    }

    /// 내용 높이가 바뀌면 왼쪽 아래 모서리를 그대로 두고(위로 늘고 준다) 창 크기를 맞춘다
    private func fitPanel() {
        let size = hosting.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        if anchorFromOldTop {
            anchorFromOldTop = false
            anchor.y = panel.frame.maxY - size.height
            saveAnchor()
        }
        guard size != panel.frame.size else { return }
        applyFrame(size: size)
    }

    /// 자리(anchor)에 창을 놓는다. 위로 늘다가 화면 위 끝을 넘으면 넘친 만큼만 아래로 민다(자리는 그대로 기억).
    private func applyFrame(size: NSSize) {
        var origin = anchor
        let probe = NSPoint(x: anchor.x + 10, y: anchor.y + 10)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(probe) }) ?? panel.screen {
            let visible = screen.visibleFrame
            origin.x = max(visible.minX, min(anchor.x, visible.maxX - size.width))
            origin.y = min(anchor.y, visible.maxY - size.height)
        }
        applyingFrame = true
        appliedOrigin = origin
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        appliedOrigin = panel.frame.origin // AppKit may round fractional scaled coordinates.
        applyingFrame = false
        panel.invalidateShadow()
    }

    private func placePanel(reset: Bool) {
        let defaults = UserDefaults.standard
        if !reset, let saved = defaults.array(forKey: "bottomLeft") as? [Double], saved.count == 2 {
            let point = NSPoint(x: saved[0], y: saved[1])
            if NSScreen.screens.contains(where: { $0.frame.contains(NSPoint(x: point.x + 10, y: point.y + 10)) }) {
                anchor = point
                applyFrame(size: panel.frame.size)
                return
            }
        }
        // 1.2 까지는 위 모서리를 기억했다 — 그 자리에서 이어서 시작한다
        if !reset, let old = defaults.array(forKey: "topLeft") as? [Double], old.count == 2 {
            let point = NSPoint(x: old[0], y: old[1])
            if NSScreen.screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: point.x + 10, y: point.y - 10)) }) {
                anchor = NSPoint(x: point.x, y: point.y - panel.frame.height)
                anchorFromOldTop = true
                applyFrame(size: panel.frame.size)
                return
            }
        }
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        anchor = NSPoint(x: visible.maxX - panel.frame.width - 16, y: visible.maxY - 16 - panel.frame.height)
        applyFrame(size: panel.frame.size)
        if reset { saveAnchor() }
    }

    /// 창을 끌어 옮겼을 때만 새 자리로 기억한다(높이 맞추기·화면 위 끝에 밀린 이동은 빼고)
    @objc private func savePosition() {
        guard !applyingFrame, panel.frame.origin != appliedOrigin else { return }
        anchor = panel.frame.origin
        appliedOrigin = anchor
        saveAnchor()
    }

    private func saveAnchor() {
        UserDefaults.standard.set([anchor.x, anchor.y], forKey: "bottomLeft")
        UserDefaults.standard.removeObject(forKey: "topLeft")
    }

    @objc private func screensChanged() { placePanel(reset: false) }  // 모니터를 빼서 화면 밖에 남으면 기본 위치로
    @objc private func resetPosition() { placePanel(reset: true) }
    @objc private func quit() { NSApp.terminate(nil) }

    private func detailLines() -> [String] {
        let now = model.now
        var lines: [String] = []
        func add(_ title: String, _ snap: ProviderSnapshot) {
            lines.append(T("{0} · 마지막 값 {1}", title, snap.observedAt.map(fullTime) ?? T("없음")))
            for w in snap.visibleWindows(showModels: model.showModels) {
                lines.append("    " + T("{0} {1}% 남음 · 초기화 {2}", w.label, w.leftPercent(now: now), w.resetsAt.map(fullTime) ?? "-"))
            }
        }
        for pane in model.order {  // 창과 같은 순서로
            switch pane {
            case .claude where model.showClaude:
                add("Claude (\(model.claude.source ?? T("Claude Code 상태 표시줄")))", model.claude)
                // Claude 값이 오래됐고 데스크톱 앱 기록도 멈췄으면 다시 받게 하는 법을 알린다
                if model.claude.observedAt.map({ now.timeIntervalSince($0) >= ClaudeDesktopUsage.staleAfter }) ?? true,
                   let hint = ClaudeDesktopUsage.staleHint(now: now) { lines.append("    " + hint) }
                let usageError = ClaudeUsageCommand.disabledReason() ?? ClaudeUsageCommand.lastError
                lines.append(T("Claude /usage 확인 {0}", ClaudeUsageCommand.lastCheckedAt.map(clock) ?? T("전")) + (usageError.map { " — \($0)" } ?? ""))
            case .codex where model.showCodex:
                add(T("ChatGPT (Codex 한도)"), model.codex)
                lines.append(T("Codex 서버 확인 {0}", codex.serverCheckedAt.map(clock) ?? T("전")) + (codex.serverError.map { " — \($0)" } ?? ""))
            case .gemini where model.showGemini:
                add(T("Gemini (Antigravity 한도)"), model.gemini)
                let error = GeminiQuota.blockedReason() ?? GeminiQuota.lastError
                lines.append(T("Antigravity /quota 확인 {0}", GeminiQuota.lastCheckedAt.map(clock) ?? T("전")) + (error.map { " — \($0)" } ?? ""))
            default:
                break
            }
        }
        return lines
    }

    /// 떠 있는 창을 오른쪽 클릭한 자리에서 메뉴를 연다
    private func showMenu(at point: NSPoint) {
        guard let view = panel.contentView else { return }
        contextMenu().popUp(positioning: nil, at: point, in: view)
    }

    /// 떠 있는 창·메뉴 막대 게이지의 오른쪽 클릭 메뉴(Windows 판 1.4.3 과 같은 구조).
    /// 위는 요약(세션 이름·상태, 회사마다 남은 한도 한 줄), 아래는 묶음(보기·모양·알림·설정). 긴 글은 「…」로 줄이고 전체는 풍선으로
    private func contextMenu() -> NSMenu {
        let menu = NSMenu()
        let now = model.now
        if model.showSessions && !model.sessions.isEmpty {
            menu.addItem(menuHeader(T("세션")))
            let shown = model.sessions.count <= 8 ? model.sessions : Array(model.sessions.prefix(7))
            for s in shown {
                let name = shortened(s.name, 24)
                let item = menuItem(name, #selector(openSessionItem(_:)))
                item.attributedTitle = rowTitle(name, sessionStatusText(s, now: now))
                item.image = toolDot(s.tool)
                item.toolTip = describeSession(s, now: now)
                item.representedObject = s.id
                menu.addItem(item)
            }
            if model.sessions.count > 8 { menu.addItem(menuHeader(T("외 {0}개", model.sessions.count - 7))) }
        }
        menu.addItem(menuHeader(T("남은 한도")))
        for pane in model.order {
            if pane == .claude && model.showClaude { menu.addItem(summaryItem("Claude", model.claude, now: now)) }
            if pane == .codex && model.showCodex { menu.addItem(summaryItem("Codex", model.codex, now: now)) }
            if pane == .gemini && model.showGemini { menu.addItem(summaryItem("Gemini", model.gemini, now: now)) }
        }
        let details = NSMenu()
        for line in detailLines() {
            let info = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            info.isEnabled = false
            details.addItem(info)
        }
        menu.addItem(groupItem(T("자세히"), nil, details))
        menu.addItem(.separator())
        menu.addItem(menuItem(T("지금 새로고침"), #selector(refreshAll)))
        menu.addItem(menuItem(T("사용 추이…"), #selector(openTrend)))
        menu.addItem(.separator())
        addGroupMenus(to: menu)
        menu.addItem(.separator())
        menu.addItem(menuItem(T("종료"), #selector(quit)))
        return menu
    }

    /// 메뉴 글 폭 상한 — 긴 세션 이름 때문에 메뉴가 넓어지지 않게
    private func shortened(_ text: String, _ limit: Int = 28) -> String {
        text.count <= limit ? text : String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// 누를 수 없는 흐린 머리줄(「세션」「남은 한도」)
    private func menuHeader(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    /// 「왼쪽 ⇥ 오른쪽」: 오른쪽 값은 흐리게, 같은 자리에 오른쪽 정렬(탭)
    private func rowTitle(_ left: String, _ right: String?, dimmed: Bool = false) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .right, location: 250)]
        let text = NSMutableAttributedString(string: left, attributes: [
            .font: font, .paragraphStyle: style, .foregroundColor: dimmed ? NSColor.disabledControlTextColor : NSColor.labelColor,
        ])
        if let right {
            text.append(NSAttributedString(string: "\t" + right, attributes: [
                .font: font, .paragraphStyle: style, .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        return text
    }

    /// 세션 줄 앞의 작은 점(주황 Claude, 초록 Codex, 보라 Gemini)
    private func toolDot(_ tool: SessionTool) -> NSImage {
        let color: NSColor
        switch tool {
        case .claude: color = NSColor(srgbRed: 0xD9 / 255, green: 0x77 / 255, blue: 0x57 / 255, alpha: 1)
        case .codex: color = NSColor(srgbRed: 0x10 / 255, green: 0xA3 / 255, blue: 0x7F / 255, alpha: 1)
        case .gemini: color = NSColor(srgbRed: 0x7B / 255, green: 0x6F / 255, blue: 0xE6 / 255, alpha: 1)
        }
        return NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5)).fill()
            return true
        }
    }

    /// 「Claude  5시간 94% · 주간 14%」(모델별 줄은 빼고), 오른쪽에 확인 시각
    private func summaryItem(_ name: String, _ snap: ProviderSnapshot, now: Date) -> NSMenuItem {
        let windows = snap.windows.filter { $0.name == nil }
        let text = windows.isEmpty ? "\(name) · \(snap.message ?? T("값이 없습니다"))"
            : "\(name)  " + windows.map { "\($0.label) \($0.leftPercent(now: now))%" }.joined(separator: " · ")
        let item = NSMenuItem(title: shortened(text, 40), action: nil, keyEquivalent: "")
        item.attributedTitle = rowTitle(shortened(text, 40), snap.observedAt.map(clock), dimmed: true)
        item.isEnabled = false
        if text.count > 40 { item.toolTip = text }
        return item
    }

    /// 하위 메뉴 항목(오른쪽에 지금 값을 흐리게)
    private func groupItem(_ title: String, _ value: String?, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        if let value { item.attributedTitle = rowTitle(title, value) }
        item.submenu = submenu
        return item
    }

    @objc private func openSessionItem(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String, let s = model.sessions.first(where: { $0.id == id }) else { return }
        SessionOpener.open(s)
    }

    // MARK: 자동 업데이트

    private func updateMenuItem() -> NSMenuItem {
        menuItem(T("업데이트 확인 (지금 {0})", Updater.current), #selector(manualCheckForUpdate))
    }

    /// 때가 됐고(켠 뒤 10분, 그 뒤 6시간마다) 그 도구의 세션이 5분째 쉬고 있으면 그 도구 하나를 업데이트한다(한 번에 하나씩)
    @objc private func checkCLIUpdates() {
        guard cliUpdating == nil, CLIUpdater.enabled else { return }
        let now = Date()
        for tool in CLIUpdater.tools {
            guard let due = cliDue[tool], now >= due else { continue }
            let target = CLIUpdater.target(tool)
            guard let exe = target.exe else {
                if cliNoted.insert(tool).inserted { CLIUpdater.log("\(CLIUpdater.name(tool)) 건너뜀: \(target.skip ?? "")") }
                cliDue[tool] = now.addingTimeInterval(CLIUpdater.interval)
                continue
            }
            if now.timeIntervalSince(cliLastBusy[tool] ?? now) < CLIUpdater.idleFor {
                if cliNoted.insert(tool).inserted { CLIUpdater.log("\(CLIUpdater.name(tool)) 미룸: 작업 중이거나 입력을 기다리는 세션이 있음") }
                continue
            }
            // 바로 그 도구에 값을 묻는 중이면 끝나길 기다린다(같은 실행 파일을 쓰는 동안 바꾸지 않게)
            let asking: Bool
            switch tool {
            case .claude: asking = askingUsage
            case .codex: asking = codex.fetching
            case .gemini: asking = askingGemini
            }
            if asking { continue }
            cliUpdating = tool
            DispatchQueue.global(qos: .utility).async {
                CLIUpdater.run(tool, exe: exe)
                DispatchQueue.main.async {
                    self.cliUpdating = nil
                    self.cliDue[tool] = Date().addingTimeInterval(CLIUpdater.interval)
                    self.cliNoted.remove(tool)
                }
            }
            return  // 다음 도구는 다음 확인(1분 뒤)에
        }
    }

    @objc private func toggleCLIUpdate() { UserDefaults.standard.set(!CLIUpdater.enabled, forKey: CLIUpdater.key) }

    /// 메뉴 풍선: 도구마다 마지막 결과(없으면 다음 확인 시각)와 기록 파일
    private func cliUpdateTip() -> String {
        var lines = [T("세션이 5분 넘게 쉬고 있을 때 6시간마다 확인합니다")]
        for tool in CLIUpdater.tools {
            let state: String
            if cliUpdating == tool { state = T("업데이트 중") }
            else if let last = CLIUpdater.lastResult(tool) { state = last }
            else { state = T("다음 확인 {0}", formatterPOSIX("HH:mm").string(from: cliDue[tool] ?? Date())) }
            lines.append("\(CLIUpdater.name(tool)): \(state)")
        }
        lines.append(CLIUpdater.logPath)
        return lines.joined(separator: "\n")
    }

    @objc private func autoCheckForUpdate() { checkForUpdate(manual: false) }
    @objc private func manualCheckForUpdate() { checkForUpdate(manual: true) }

    /// 새 판이 있으면 받아 바꾸고 다시 띄운다. 자동 확인은 조용히 하고, 메뉴에서 누른 확인만 결과를 알린다.
    private func checkForUpdate(manual: Bool) {
        guard !updating, manual || Updater.autoEnabled else { return }
        if !manual && Bundle.main.object(forInfoDictionaryKey:"LocalDesignBuild") as? Bool == true { return }
        updating = true
        DispatchQueue.global(qos: .utility).async {
            let outcome = Updater.run()
            DispatchQueue.main.async { [self] in
                updating = false
                switch outcome {
                case .installed(_, let old):
                    Updater.relaunch(after: getpid(), app: Bundle.main.bundleURL, old: old)
                    NSApp.terminate(nil)
                case .upToDate(let latest):
                    if manual { inform(T("최신 버전입니다"), T("지금 {0}", Updater.current) + (latest.map { " " + T("· 올라온 최신 {0}", $0) } ?? "")) }
                case .failed(let message, let retry):
                    updateRetry?.cancel()
                    if let retry {
                        let again = DispatchWorkItem { [weak self] in self?.checkForUpdate(manual: false) }
                        updateRetry = again
                        DispatchQueue.main.asyncAfter(wallDeadline: .now() + retry, execute: again)
                    }
                    if manual { inform(T("업데이트하지 못했습니다"), message) }
                }
            }
        }
    }

    private func inform(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Claude Code 가 있는데 상태 표시줄이 안 걸렸거나 끊겼을 때만 「Claude Code 에 연결」
    private func addConnectItem(to menu: NSMenu) {
        let state = ClaudeCodeLink.state()
        guard state == .notConnected || state == .broken else { return }
        menu.addItem(menuItem(T("Claude Code 에 연결…"), #selector(connectClaudeCode)))
    }

    @objc private func connectClaudeCode() {
        let alert = NSAlert()
        alert.messageText = T("Claude Code 에 연결할까요?")
        alert.informativeText = T("Claude 값을 받으려고 Claude Code 상태 표시줄(~/.claude/settings.json)에 이 앱을 겁니다.\n쓰시던 상태 표시줄이 있으면 그대로 보입니다. 고치기 전 파일은 settings.json.bak-날짜 로 남깁니다.")
        alert.addButton(withTitle: T("연결"))
        alert.addButton(withTitle: T("취소"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let result = ClaudeCodeLink.connect()
        let done = NSAlert()
        if result.hasPrefix("error:") || ClaudeCodeLink.state() != .connected {
            done.messageText = T("연결하지 못했습니다")
            done.informativeText = result.hasPrefix("error:") ? T(String(result.dropFirst(6))) : T("결과: {0}", result)
        } else {
            done.messageText = T("연결했습니다")
            done.informativeText = T("Claude Code 에서 한 번 대화하면 Claude 값이 나타납니다.")
        }
        done.runModal()
        refreshLocal()
    }

    private func menuItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    /// 보기·모양·알림·설정 묶음(오른쪽 클릭·Dock·앱 메뉴가 같이 쓴다)
    private func addGroupMenus(to menu: NSMenu) {
        menu.addItem(menuItem(T("설정…"), #selector(showPreferences), key: ","))
        menu.addItem(viewMenuItem())
        menu.addItem(appearanceMenuItem())
        menu.addItem(alertsMenuItem())
        menu.addItem(settingsMenuItem())
    }

    /// 보기: 어떤 칸을 보일지, 칸 순서, 모두 접기·펼치기
    private func viewMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuItem(T("세션"), #selector(toggleSessions)))
        submenu.addItem(menuItem("Claude", #selector(toggleClaude)))
        submenu.addItem(menuItem("ChatGPT", #selector(toggleCodex)))
        submenu.addItem(menuItem("Gemini", #selector(toggleGemini)))
        submenu.addItem(menuItem(T("모델별 한도 (Fable 등)"), #selector(toggleModelDisplay)))
        submenu.addItem(.separator())
        submenu.addItem(orderMenuItem())
        let expand = menuItem(T("모두 펼치기"), #selector(foldAll(_:)))
        expand.tag = 0
        submenu.addItem(expand)
        let collapse = menuItem(T("모두 접기"), #selector(foldAll(_:)))
        collapse.tag = 1
        submenu.addItem(collapse)
        return groupItem(T("보기"), nil, submenu)
    }

    /// 칸 순서: 지금 순서를 보여 주고, 누른 칸을 한 칸 위로(맨 위 칸은 흐리게 — validateMenuItem)
    private func orderMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuHeader(T("지금: {0}", model.order.map(\.title).joined(separator: " → "))))
        for (index, pane) in model.order.enumerated() {
            let item = menuItem(T("{0} 위로", pane.title), #selector(moveOrderUp(_:)))
            item.tag = index
            submenu.addItem(item)
        }
        return groupItem(T("칸 순서"), nil, submenu)
    }

    @objc private func moveOrderUp(_ item: NSMenuItem) {
        let index = item.tag
        guard index > 0, index < model.order.count else { return }
        var order = model.order
        order.swapAt(index - 1, index)
        model.order = order
        UserDefaults.standard.set(order.map(\.rawValue), forKey: Pane.orderKey)
        afterUpdate()  // 칸 높이가 달라도 아래 모서리를 그대로 두고 맞춘다
    }

    @objc private func foldAll(_ item: NSMenuItem) {
        let fold = item.tag == 1
        model.foldSessions = fold
        model.foldClaude = fold
        model.foldCodex = fold
        model.foldGemini = fold
        for key in [Shown.foldSessionsKey, Shown.foldClaudeKey, Shown.foldCodexKey, Shown.foldGeminiKey] { UserDefaults.standard.set(fold, forKey: key) }
        model.hovered = nil
        afterUpdate()
    }

    /// 모양: 표시 방식, 그리고 지금 모드에 맞는 것만(메뉴 막대면 크기, 떠 있는 창이면 투명도·창 크기·글자 크기)
    private func appearanceMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuHeader(T("표시 방식")))
        for (label, value) in zip([T("떠 있는 창"), T("메뉴 막대 (간단 모드)"), T("상태 아이콘만 표시")], [0, 1, 2]) {
            let item = menuItem(label, #selector(chooseDisplayMode(_:)))
            item.tag = value
            submenu.addItem(item)
        }
        submenu.addItem(.separator())
        if Display.mode != 0 {
            submenu.addItem(menuHeader(T("메뉴 막대 크기")))
            for (label, value) in zip([T("작게"), T("크게")], [75, 100]) {
                let item = menuItem(label, #selector(chooseMenuBarSize(_:)))
                item.tag = value
                submenu.addItem(item)
            }
        }
        if Display.mode != 2 {  // 메뉴 막대에서 여는 창은 크기만 고정이고 투명도·블러는 떠 있는 창과 같이 따른다
            for setting in Display.mode == 1 ? [PetSetting.background, .blur, .gloss, .tint] : [.background, .blur, .gloss, .tint, .window, .text] {
                let choices = NSMenu()
                for (label, value) in zip(setting.labels, setting.values) {
                    let item = menuItem(label, #selector(chooseAppearance(_:)))
                    item.representedObject = setting.rawValue
                    item.tag = value
                    choices.addItem(item)
                }
                let current = zip(setting.labels, setting.values).first { $0.1 == model.appearance[setting] }?.0 ?? (setting == .tint ? T("직접 고르기") : "\(model.appearance[setting])%")
                submenu.addItem(groupItem(setting.title, current, choices))
            }
        }
        return groupItem(T("모양"), Display.mode == 2 ? T("상태 아이콘만 표시") : (Display.mode == 1 ? T("메뉴 막대") : T("떠 있는 창")), submenu)
    }

    /// 알림: 한도 알림, 모델별 한도도 알림
    private func alertsMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuItem(T("한도 알림"), #selector(toggleAlerts)))
        submenu.addItem(menuItem(T("모델별 한도도 알림"), #selector(toggleModelAlerts)))
        return groupItem(T("알림"), enabled ? T("켬") : T("끔"), submenu)
    }

    /// 설정: 로그인 항목, Claude Code 연결, 언어, 위치 초기화, 업데이트 확인
    private func settingsMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        submenu.addItem(menuItem(T("로그인할 때 자동으로 열기"), #selector(toggleLoginItem)))
        addConnectItem(to: submenu)
        submenu.addItem(languageMenuItem())
        submenu.addItem(.separator())
        submenu.addItem(menuItem(T("위치 초기화"), #selector(resetPosition)))
        submenu.addItem(updateMenuItem())
        let cli = menuItem(T("CLI 자동 업데이트 (Claude·Codex·agy)"), #selector(toggleCLIUpdate))
        cli.toolTip = cliUpdateTip()
        submenu.addItem(cli)
        return groupItem(T("추가 옵션"), nil, submenu)
    }

    @objc private func chooseDisplayMode(_ item: NSMenuItem) { setDisplayMode(item.tag) }

    @objc private func chooseMenuBarSize(_ item: NSMenuItem) {
        guard [75, 100].contains(item.tag), item.tag != Display.size else { return }
        Display.size = item.tag
        updateGauge()
    }

    @objc private func chooseAppearance(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String, let setting = PetSetting(rawValue: key),
              setting.accepts(item.tag), model.appearance[setting] != item.tag else { return }
        model.appearance[setting] = item.tag
        UserDefaults.standard.set(item.tag, forKey: key)
        applyAppearance()
        afterUpdate()
    }

    /// 「언어」 — 자동(시스템 언어)과 언어 이름(각 언어로 적은 이름). 체크는 validateMenuItem 이 붙인다.
    private func languageMenuItem() -> NSMenuItem {
        let submenu = NSMenu()
        let auto = menuItem(T("자동 (시스템 언어)"), #selector(chooseLanguage(_:)))
        auto.representedObject = "auto"
        submenu.addItem(auto)
        submenu.addItem(.separator())
        for code in L10n.codes {
            let item = menuItem(L10n.nativeNames[code] ?? code, #selector(chooseLanguage(_:)))
            item.representedObject = code
            submenu.addItem(item)
        }
        let item = NSMenuItem(title: T("언어 (Language)"), action: nil, keyEquivalent: "")
        item.submenu = submenu
        return item
    }

    @objc private func chooseLanguage(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String, code != L10n.choice else { return }
        L10n.choose(code)
        preferencesWindow?.title = T("AI 사용량 설정")
        trendWindow?.title = T("사용 추이")
        preferences.revision += 1
        buildMainMenu()
        refreshAll()  // 값에 붙은 안내 글도 새 언어로 다시 만든다
        model.objectWillChange.send()
        afterUpdate()
    }

    @objc private func toggleClaude() { setShown(claude: !model.showClaude, codex: model.showCodex, gemini: model.showGemini) }
    @objc private func toggleCodex() { setShown(claude: model.showClaude, codex: !model.showCodex, gemini: model.showGemini) }
    @objc private func toggleGemini() { setShown(claude: model.showClaude, codex: model.showCodex, gemini: !model.showGemini) }

    @objc private func toggleSessions() {
        model.showSessions.toggle()
        UserDefaults.standard.set(model.showSessions, forKey: Shown.sessionsKey)
        afterUpdate()
    }

    private func setShown(claude: Bool, codex: Bool, gemini: Bool) {
        guard claude || codex || gemini else { return }  // 다 끄면 빈 창이 되므로 하나는 남긴다
        let codexTurnedOn = codex && !model.showCodex
        let geminiTurnedOn = gemini && !model.showGemini
        // Gemini 는 바꿨을 때만 기억한다(고른 적이 없으면 agy 로그인을 따라 저절로 켜지는 것을 남긴다)
        if gemini != model.showGemini { UserDefaults.standard.set(gemini, forKey: Shown.geminiKey) }
        model.showClaude = claude
        model.showCodex = codex
        model.showGemini = gemini
        UserDefaults.standard.set(claude, forKey: Shown.claudeKey)
        UserDefaults.standard.set(codex, forKey: Shown.codexKey)
        if historyWriter && !claude { alerts.cancel("claude") }
        if historyWriter && !codex { alerts.cancel("codex") }
        if historyWriter && !gemini { alerts.cancel("gemini") }
        if geminiTurnedOn { model.gemini = GeminiQuota.read(now: Date()) }
        updateLabelExtra()
        syncUsage()
        if codexTurnedOn { refreshServer() } else if geminiTurnedOn { askGemini() }
        fitTrendWindow()
        afterUpdate()
    }

    // MARK: 마우스 · 칸 접기

    /// 끌지 않고 눌렀다 뗐을 때: 머리줄이면 접고 펴고, 세션 줄이면 그 대화를 연다
    private func click(_ point: NSPoint, fromMenu: Bool = false) {
        switch hitTarget(at: point, in: fromMenu ? model.panelHits : model.hits) {
        case .settingsIcon?: showPreferences()
        case .refresh?: refreshAll()
        case .header(let pane)?: toggleFold(pane)
        case .session(let id)?: closeSessionPanel(); if let s = model.sessions.first(where: { $0.id == id }) { SessionOpener.open(s) }
        case nil: break
        }
    }

    /// 세션 줄 위에서는 밝은 바탕과 손가락 커서(머리줄도 손가락)
    private func hover(_ point: NSPoint?, hits: [HitTarget: CGRect]? = nil) {
        let target = point.flatMap { hitTarget(at: $0, in: hits ?? model.hits) }
        var id: String?
        if case .session(let s)? = target { id = s }
        (target == nil ? NSCursor.arrow : NSCursor.pointingHand).set()
        if model.hovered != id { model.hovered = id }
    }

    private func toggleFold(_ pane: Pane) {
        switch pane {
        case .sessions:
            model.foldSessions.toggle()
            UserDefaults.standard.set(model.foldSessions, forKey: Shown.foldSessionsKey)
        case .claude:
            model.foldClaude.toggle()
            UserDefaults.standard.set(model.foldClaude, forKey: Shown.foldClaudeKey)
        case .codex:
            model.foldCodex.toggle()
            UserDefaults.standard.set(model.foldCodex, forKey: Shown.foldCodexKey)
        case .gemini:
            model.foldGemini.toggle()
            UserDefaults.standard.set(model.foldGemini, forKey: Shown.foldGeminiKey)
        }
        model.hovered = nil
        afterUpdate()
    }

    private var rightTimer: Timer?

    /// 오른쪽 클릭: 두 번째 클릭이 더블클릭 시간 안에 안 오면 한 번(메뉴), 오면 두 번(표시 방식 바꾸기)
    private func rightClick(single: @escaping () -> Void, double: @escaping () -> Void) {
        if let timer = rightTimer {
            timer.invalidate()
            rightTimer = nil
            double()
            return
        }
        rightTimer = Timer.scheduledTimer(withTimeInterval: NSEvent.doubleClickInterval, repeats: false) { [weak self] _ in
            self?.rightTimer = nil
            single()
        }
    }

    // MARK: 메뉴 막대 간단 모드

    private var gauge: MenuBarGauge?
    private var sessionPanel: SessionPanel?
    private var sessionHosting: NSHostingView<SessionPanelView>?
    private var glassPreviewEnd: DispatchWorkItem?
    private var panelMonitors: [Any] = []
    private var ignoreGaugeClick = false

    /// 「표시 방식」: 떠 있는 창 ↔ 메뉴 막대 간단 모드(떠 있는 창은 숨는다)
    private func setDisplayMode(_ mode: Int) {
        guard [0, 1, 2].contains(mode), mode != Display.mode || (mode != 0) != (gauge != nil) else { return }
        Display.mode = mode
        applyDisplayMode()
    }

    private func applyDisplayMode() {
        closeSessionPanel()
        if Display.mode != 0 || !Design.dock {
            if gauge == nil {
                let made = MenuBarGauge()
                made.onLeftClick = { [weak self] in self?.gaugeClicked() }
                made.onRightClick = { [weak self] in
                    self?.rightClick(single: { [weak self] in self?.showGaugeMenu() }, double: { [weak self] in self?.setDisplayMode(0) })
                }
                gauge = made
            }
            updateGauge()
            if Display.mode == 0 {panel.orderFrontRegardless();fitPanel()} else {panel.orderOut(nil)}
        } else {
            closeSessionPanel()
            gauge?.remove()
            gauge = nil
            panel.orderFrontRegardless()
            fitPanel()
        }
    }

    /// 메뉴 막대에 현재 표시 기준과 정렬 순서를 반영한다.
    private func updateGauge() {
        MainActor.assumeIsolated { gauge?.update(model:model) }
    }

    private func showGaugeMenu() {
        closeSessionPanel()
        gauge?.showMenu(contextMenu())
    }

    private func gaugeClicked() {
        if ignoreGaugeClick { ignoreGaugeClick = false; return }  // 열려 있던 패널이 이 클릭에 먼저 닫혔다
        if Display.mode == 0 { showPreferences() } else { toggleSessionPanel() }
    }

    private func toggleSessionPanel() {
        if sessionPanel?.isVisible == true { closeSessionPanel() } else { showSessionPanel() }
    }

    private func showSessionPanel() {
        glassPreviewEnd?.cancel()
        let panel = sessionPanel ?? makeSessionPanel()
        model.hovered = nil
        placeSessionPanel(animated: true)
        panel.makeKeyAndOrderFront(nil)  // 초점을 뺏지 않는 패널: 쓰던 앱은 앞에 그대로, Esc 만 받는다
        // 바깥(다른 앱·이 앱의 다른 창)을 누르면 닫는다. 게이지를 눌러 닫았으면 그 클릭으로 다시 열지 않는다
        panelMonitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.closeSessionPanel()
        } as Any)
        panelMonitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self, event.window !== self.sessionPanel else { return event }
            if event.type == .leftMouseDown, event.window != nil, event.window === self.gauge?.window { self.ignoreGaugeClick = true }
            self.closeSessionPanel()
            return event
        } as Any)
    }

    /// 설정 창에서 투명도·블러 슬라이더를 끄는 동안 메뉴 창을 열어 바로 보여 주고, 놓으면 잠시 뒤 닫는다(떠 있는 창은 늘 보이므로 그대로)
    private func previewGlass(_ on: Bool) {
        guard Display.mode != 0 else { return }
        glassPreviewEnd?.cancel()
        if on {
            guard sessionPanel?.isVisible != true else { return }
            let panel = sessionPanel ?? makeSessionPanel()
            placeSessionPanel(animated: false)
            panel.orderFrontRegardless()
        } else {
            let end = DispatchWorkItem { [weak self] in self?.closeSessionPanel() }
            glassPreviewEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: end)
        }
    }

    private func closeSessionPanel() {
        for monitor in panelMonitors { NSEvent.removeMonitor(monitor) }
        panelMonitors = []
        guard let panel = sessionPanel, panel.isVisible else { return }
        panel.orderOut(nil)
        model.hovered = nil
    }

    private func makeSessionPanel() -> SessionPanel {
        let hosting = NSHostingView(rootView: SessionPanelView(model: model))
        let frame = NSRect(origin: .zero, size: hosting.fittingSize)
        let root = TranslucentRoot(frame: frame)
        let input = root.input
        GlassSurface.mount(hosting, in: root, blur: model.appearance.blur, gloss: model.appearance.gloss, radius: 14)  // 직접 붙이면 창이 커져도 내용은 처음 크기에 머문다
        input.draggable = false
        input.content = hosting
        input.onClick = { [weak self] point in self?.click(point,fromMenu:true) }
        input.onHover = { [weak self] point in self?.hover(point, hits: self?.model.panelHits) }
        input.onRightClick = { [weak self] _ in self?.showGaugeMenu() }
        let made = SessionPanel(contentRect: root.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        made.contentView = root
        made.isOpaque = false
        made.backgroundColor = .clear
        made.hasShadow = true
        made.level = .popUpMenu
        made.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        made.hidesOnDeactivate = false
        made.isReleasedWhenClosed = false
        made.appearance = NSAppearance(named: .darkAqua)
        made.onCancel = { [weak self] in self?.closeSessionPanel() }
        sessionPanel = made
        sessionHosting = hosting
        return made
    }

    /// 게이지 바로 아래, 오른쪽 끝을 게이지 오른쪽 끝에 맞춘다(화면 밖으로 나가지 않게). 처음 열 때는 조금 위에서 내려온다
    private func placeSessionPanel(animated: Bool) {
        guard let panel = sessionPanel, let hosting = sessionHosting else { return }
        if let root = panel.contentView { GlassSurface.mount(hosting, in: root, blur: model.appearance.blur, gloss: model.appearance.gloss, radius: 14) }
        let size = hosting.fittingSize
        let anchor = gauge?.screenFrame ?? NSRect(x: (NSScreen.main?.visibleFrame.maxX ?? 400) - 20, y: NSScreen.main?.visibleFrame.maxY ?? 400, width: 1, height: 1)
        let visible = (NSScreen.screens.first { $0.frame.intersects(anchor) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let x = max(visible.minX + 4, min(anchor.maxX - size.width, visible.maxX - size.width - 4))
        let frame = NSRect(x: x, y: max(visible.minY,anchor.minY - 6 - size.height), width: size.width, height: size.height)
        guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            if panel.frame != frame { panel.setFrame(frame, display: true) }
            panel.alphaValue = 1
            return
        }
        panel.setFrame(frame.offsetBy(dx: 0, dy: 10), display: false)
        panel.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = 1
        }
    }

    // MARK: Dock 앱

    /// 앱이 앞에 있을 때 위쪽 메뉴 막대에 나오는 메뉴(⌘R 새로고침, ⌘Q 종료)
    private func buildMainMenu() {
        let appMenu = NSMenu()
        appMenu.delegate = self
        fillAppMenu(appMenu)
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        let mainMenu = NSMenu()
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    private func fillAppMenu(_ appMenu: NSMenu) {
        appMenu.removeAllItems()
        appMenu.addItem(menuItem(T("지금 새로고침"), #selector(refreshAll), key: "r"))
        appMenu.addItem(menuItem(T("사용 추이…"), #selector(openTrend)))
        appMenu.addItem(.separator())
        addGroupMenus(to: appMenu)
        appMenu.addItem(.separator())
        appMenu.addItem(menuItem(T("AI 사용량 종료"), #selector(quit), key: "q"))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === NSApp.mainMenu?.items.first?.submenu { fillAppMenu(menu) }
    }

    /// Dock 아이콘을 누르면 창을 맨 앞으로(다른 데스크톱에 있다가 돌아왔을 때 등)
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !Design.dock { showPreferences() } else if Display.mode != 0 { toggleSessionPanel() } else { panel.orderFrontRegardless() }  // 메뉴 막대 간단 모드면 세션 패널을
        return true
    }

    /// Dock 아이콘 오른쪽 클릭 메뉴(「종료」는 macOS 가 붙여 준다)
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(menuItem(T("지금 새로고침"), #selector(refreshAll)))
        menu.addItem(menuItem(T("사용 추이…"), #selector(openTrend)))
        menu.addItem(.separator())
        addGroupMenus(to: menu)
        return menu
    }

    /// 시스템 설정 → 일반 → 로그인 항목에 이 앱을 넣고 뺀다
    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = T("로그인 항목을 바꾸지 못했습니다")
            alert.informativeText = T("시스템 설정 → 일반 → 로그인 항목에서 「AI 사용량」을 직접 추가하거나 빼 주세요.\n({0})", error.localizedDescription)
            alert.addButton(withTitle: T("시스템 설정 열기"))
            alert.addButton(withTitle: T("닫기"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn { SMAppService.openSystemSettingsLoginItems() }
            return
        }
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(toggleAlerts):
            menuItem.state = enabled ? .on : .off
        case #selector(toggleModelAlerts):
            menuItem.state = enabled && modelAlerts ? .on : .off
            return enabled  // 「한도 알림」이 꺼져 있으면 흐리게
        case #selector(toggleModelDisplay):
            menuItem.state = model.showModels ? .on : .off
        case #selector(toggleLoginItem):
            menuItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        case #selector(toggleClaude):
            menuItem.state = model.showClaude ? .on : .off
            return model.showCodex || model.showGemini  // 혼자 켜져 있으면 끌 수 없다(흐리게)
        case #selector(toggleCodex):
            menuItem.state = model.showCodex ? .on : .off
            return model.showClaude || model.showGemini
        case #selector(toggleGemini):
            menuItem.state = model.showGemini ? .on : .off
            return model.showClaude || model.showCodex
        case #selector(toggleSessions):
            menuItem.state = model.showSessions ? .on : .off
        case #selector(chooseDisplayMode(_:)):
            menuItem.state = Display.mode == menuItem.tag ? .on : .off
        case #selector(chooseMenuBarSize(_:)):
            menuItem.state = Display.size == menuItem.tag ? .on : .off
        case #selector(chooseAppearance(_:)):
            guard let key = menuItem.representedObject as? String, let setting = PetSetting(rawValue: key) else { return false }
            menuItem.state = model.appearance[setting] == menuItem.tag ? .on : .off
        case #selector(moveOrderUp(_:)):
            return menuItem.tag > 0  // 맨 위 칸은 더 올릴 수 없다
        case #selector(foldAll(_:)):
            let folds = [model.foldSessions, model.foldClaude, model.foldCodex, model.foldGemini]
            return menuItem.tag == 1 ? !folds.allSatisfy { $0 } : folds.contains(true)
        case #selector(chooseLanguage(_:)):
            menuItem.state = (menuItem.representedObject as? String) == L10n.choice ? .on : .off
        case #selector(manualCheckForUpdate):
            return !updating  // 받는 중에는 흐리게
        case #selector(toggleCLIUpdate):
            menuItem.state = CLIUpdater.enabled ? .on : .off
        default:
            break
        }
        return true
    }
}

// MARK: - Claude Code 상태 표시줄 (--statusline)

/// Claude Code 가 넘겨준 JSON 에서 한도를 세션별 파일로 남기고, 상태 표시줄 글자를 돌려준다.
/// 윈도우 판 AIUsageStatus --statusline 과 같은 모양. jq 없이 돌아서 다른 맥에 그대로 걸 수 있다.
enum StatusLine {
    static func handle(_ input: Data) -> String {
        guard let root = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] else { return "" }
        saveLimits(root)
        saveSeen(root)
        return render(root)
    }

    /// 상태 표시줄이 돌았다는 표시와 한도 값이 왔는지(구독 로그인이 아니면 rate_limits 가 없다)
    static func saveSeen(_ root: [String: Any]) {
        let seen: [String: Any] = ["at": Date().timeIntervalSince1970, "limits": root["rate_limits"] is [String: Any],
                                   "version": root["version"] as? String ?? ""]
        guard let data = try? JSONSerialization.data(withJSONObject: seen) else { return }
        try? FileManager.default.createDirectory(atPath: homeDir + "/.cache/ai-usage", withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: ClaudeCodeLink.seenPath), options: .atomic)
    }

    static func saveLimits(_ root: [String: Any]) {
        guard let id = root["session_id"] as? String, id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil,
              var limits = root["rate_limits"] as? [String: Any] else { return }
        limits["account"] = ClaudeCodeAccount.identity()  // 어느 계정 값인지(계정을 바꿔도 섞이지 않게)
        guard let data = try? JSONSerialization.data(withJSONObject: limits) else { return }
        let dir = homeDir + "/.cache/ai-usage/claude"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let temp = "\(dir)/.\(id).tmp"
        guard FileManager.default.createFile(atPath: temp, contents: data) else { return }
        if rename(temp, "\(dir)/\(id).json") != 0 { try? FileManager.default.removeItem(atPath: temp) }
    }

    static let reset = "\u{1b}[0m", dim = "\u{1b}[2m", cyan = "\u{1b}[36m", white = "\u{1b}[97m", sky = "\u{1b}[38;5;117m"

    /// 남은 비율에 따라 초록(여유)·노랑(주의)·빨강(부족)
    static func color(_ left: Int) -> String { left >= 50 ? "\u{1b}[32m" : left >= 20 ? "\u{1b}[33m" : "\u{1b}[31m" }

    static func effortColor(_ level: String) -> String {
        ["low": "\u{1b}[90m", "medium": "\u{1b}[34m", "high": "\u{1b}[35m", "xhigh": "\u{1b}[38;5;208m", "max": "\u{1b}[1;31m"][level] ?? ""
    }

    static func k(_ n: Double) -> String { n >= 1_000_000 ? String(format: "%.1fM", n / 1_000_000) : "\(Int(n / 1000))K" }

    static func render(_ root: [String: Any]) -> String {
        let sep = " \(dim)·\(reset) "
        var lines: [String] = []

        // 1줄: 저장소 · 워크트리 · PR (git 저장소 밖이면 생략)
        let workspace = root["workspace"] as? [String: Any]
        var location: [String] = []
        if let repo = (workspace?["repo"] as? [String: Any])?["name"] as? String, !repo.isEmpty { location.append("\(T("저장소")) \(white)\(repo)\(reset)") }
        if let worktree = workspace?["git_worktree"] as? String, !worktree.isEmpty { location.append("\(T("워크트리")) \(sky)\(worktree)\(reset)") }
        if let pr = number((root["pr"] as? [String: Any])?["number"]) { location.append("PR #\(Int(pr))") }
        if !location.isEmpty { lines.append(location.joined(separator: sep)) }

        // 2줄: 모델 · 추론 강도 │ 컨텍스트
        var line = "\(cyan)\((root["model"] as? [String: Any])?["display_name"] as? String ?? "?")\(reset)"
        if let level = (root["effort"] as? [String: Any])?["level"] as? String, !level.isEmpty {
            line += "\(sep)\(T("추론 강도")) \(effortColor(level))\(level)\(reset)"
        }
        if let context = root["context_window"] as? [String: Any], let remaining = number(context["remaining_percentage"]) {
            let left = Int(remaining.rounded(.down))
            line += " \(dim)│\(reset) \(T("컨텍스트")) \(color(left))\(T("{0}% 남음", left))\(reset) "
                + "\(dim)(\(k(number(context["total_input_tokens"]) ?? 0))/\(k(number(context["context_window_size"]) ?? 0)))\(reset)"
        }
        lines.append(line)

        // 3줄: 사용 한도(Claude 구독으로 로그인했을 때만 온다)
        if let limits = root["rate_limits"] as? [String: Any] {
            var parts: [String] = []
            if let five = limits["five_hour"] as? [String: Any], let used = number(five["used_percentage"]) {
                let left = 100 - Int(used.rounded(.down))
                var text = "\(T("5시간 한도")) \(color(left))\(T("{0}% 남음", left))\(reset)"
                if let at = number(five["resets_at"]), at > 0 { text += " \(dim)\(T("({0} 초기화)", clock(Date(timeIntervalSince1970: at))))\(reset)" }
                parts.append(text)
            }
            if let week = limits["seven_day"] as? [String: Any], let used = number(week["used_percentage"]) {
                let left = 100 - Int(used.rounded(.down))
                parts.append("\(T("주간 한도")) \(color(left))\(T("{0}% 남음", left))\(reset)")
            }
            if !parts.isEmpty { lines.append(parts.joined(separator: sep)) }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - CLI 자동 업데이트

/// Claude Code(`claude update`)·Codex(`codex update`)·Antigravity(`agy update`) — Windows 판 CliUpdate.cs 와 같은 규칙.
/// 켠 뒤 10분, 그 뒤 도구마다 6시간마다 확인하고(Claude Code 는 거의 매일 새 판이 나와서 하루 몇 번이면 충분하다),
/// 그 도구의 세션이 작업 중·입력 필요(모르는 상태 포함)가 아닌 채로 5분이 지났을 때만 한다 — 아니면 미뤘다가 쉬는 틈에.
/// 앱 안에 든 CLI(Claude 데스크톱 앱·ChatGPT 앱 안의 것)는 그 앱이 업데이트하므로 건드리지 않는다. 결과: ~/.cache/ai-usage/cli-update.log
/// 끄기: defaults write com.local.ai-usage-pet cliAutoUpdate -bool false (메뉴 설정 → CLI 자동 업데이트)
enum CLIUpdater {
    static let tools: [SessionTool] = [.claude, .codex, .gemini]
    static let key = "cliAutoUpdate"
    static let interval: TimeInterval = 6 * 3600
    static let logPath = homeDir + "/.cache/ai-usage/cli-update.log"
    /// 시험할 때는 AIUSAGE_CLI_UPDATE_DELAY·AIUSAGE_CLI_IDLE 로 초를 바꾼다
    static var firstDelay: TimeInterval { seconds("AIUSAGE_CLI_UPDATE_DELAY", 600) }
    static var idleFor: TimeInterval { seconds("AIUSAGE_CLI_IDLE", 300) }
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    private static let lock = NSLock()
    private static var lastResults: [SessionTool: String] = [:]

    private static func seconds(_ name: String, _ fallback: TimeInterval) -> TimeInterval {
        if let value = Double(ProcessInfo.processInfo.environment[name] ?? ""), value >= 0 { return value }
        return fallback
    }

    static func name(_ tool: SessionTool) -> String {
        switch tool {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "agy"
        }
    }

    /// 그 세션이 업데이트를 미룰 상태인지: 작업 중·입력 필요, 그리고 무슨 상태인지 모르는 것
    static func busy(_ session: AgentSession) -> Bool { session.state != .done }

    /// 도구마다 마지막 결과 한 줄(메뉴 풍선에 보인다)
    static func lastResult(_ tool: SessionTool) -> String? { lock.withLock { lastResults[tool] } }

    /// 업데이트할 실행 파일. 없거나 앱이 관리하면 nil 과 그 이유
    static func target(_ tool: SessionTool) -> (exe: String?, skip: String?) {
        switch tool {
        case .claude:
            if let exe = ClaudeUsageCommand.findClaudeCLI() { return (exe, nil) }
            return (nil, "따로 깐 claude 없음(데스크톱 앱 것은 앱이 업데이트)")
        case .codex:
            guard let exe = CodexReader.codexExecutable() else { return (nil, "codex 없음") }
            if exe.contains(".app/") { return (nil, "앱이 관리(\(exe))") }
            return (exe, nil)
        case .gemini:
            if let exe = GeminiQuota.findAgy() { return (exe, nil) }
            return (nil, "agy 없음")
        }
    }

    /// `<exe> update` 를 돌리고 결과 한 줄을 남긴다(부른 스레드에서 끝날 때까지 — 창은 뒤에서 부른다).
    /// 앞뒤로 --version 을 물어 무엇에서 무엇으로 바뀌었는지 적는다
    @discardableResult
    static func run(_ tool: SessionTool, exe: String) -> String {
        let started = Date()
        let before = version(exe)
        let result = execute(exe, ["update"], timeout: 600)
        let after = version(exe)
        let summary: String
        if let exit = result.exit {
            if let before, let after, before != after { summary = "\(before) → \(after)" }
            else if exit == 0 { summary = "최신 \(after ?? before ?? "?")" }
            else { summary = "실패(끝 코드 \(exit)): \(tail(result.output))" }
        } else {
            summary = "실패: \(result.output)"
        }
        let line = "\(name(tool)) \(summary) (\(String(format: "%.1f", Date().timeIntervalSince(started)))초)"
        log(line)
        let stamp = formatterPOSIX("MM-dd HH:mm").string(from: Date())
        lock.withLock { lastResults[tool] = "\(stamp) \(summary)" }
        return line
    }

    static func log(_ line: String) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: logPath))?[.size] as? Int, size > 100_000 { try? fm.removeItem(atPath: logPath) }
        let data = Data("\(formatterPOSIX("yyyy-MM-dd HH:mm:ss").string(from: Date())) \(line)\n".utf8)
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? fm.createDirectory(atPath: (logPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: logPath, contents: data)
        }
    }

    /// `--version` 출력에서 버전 숫자(예: 2.1.347). 못 읽으면 nil
    private static func version(_ exe: String) -> String? {
        let result = execute(exe, ["--version"], timeout: 30)
        guard result.exit == 0, let range = result.output.range(of: #"\d+\.\d+(\.\d+)*"#, options: .regularExpression) else { return nil }
        return String(result.output[range])
    }

    /// 실패했을 때 기록할 출력 끝(여러 줄을 「 | 」로 — 원인 줄은 흔히 마지막 줄보다 앞에 있다)
    private static func tail(_ output: String) -> String {
        let lines = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.suffix(8).joined(separator: " | ")
        return text.count > 800 ? "…" + String(text.suffix(800)) : text
    }

    /// 끝 코드와 출력(표준 출력 + 오류 출력). 띄우지 못했거나 시간이 지나 끊었으면 끝 코드 nil 과 그 이유
    private static func execute(_ exe: String, _ arguments: [String], timeout: TimeInterval) -> (exit: Int32?, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: exe)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: homeDir)
        // Dock 에서 연 앱은 PATH 가 짧다. npm·Homebrew 로 깐 CLI 가 node·brew 를 찾을 수 있게 앞에 붙인다
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ([(exe as NSString).deletingLastPathComponent] + (env["PATH"] ?? "").split(separator: ":").map(String.init)
                       + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        process.standardInput = FileHandle.nullDevice  // 묻는 말이 있어도 기다리지 않게
        do { try process.run() } catch { return (nil, "실행하지 못함(\(error.localizedDescription))") }
        var data = Data()
        let reading = DispatchGroup()
        reading.enter()
        DispatchQueue.global(qos: .utility).async {
            data = out.fileHandleForReading.readDataToEndOfFile()
            reading.leave()
        }
        if reading.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            kill(process.processIdentifier, SIGKILL)
            _ = reading.wait(timeout: .now() + 2)
            return (nil, "\(Int(timeout / 60))분 안에 끝나지 않음")
        }
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

// MARK: - 자동 업데이트

/// GitHub 저장소 Releases 에 올린 새 판(태그 mac-v<버전>, 설치 묶음 AIUsage-mac-<버전>.zip)을 받아 지금 앱과 바꾼다.
/// 켠 뒤 1분, 그 뒤 6시간마다 확인한다. 끄기: defaults write com.local.ai-usage-pet autoUpdate -bool false
/// 순서: 받기 → SHA-256·번들 id·버전·서명·실행 확인 → 지금 앱을 옆에 숨긴 이름(.<이름>.old)으로 비키고 새 앱을 그 자리에 → 앱이 꺼지면 다시 띄움
enum Updater {
    static let repo = "TeddyBEARs56/ai-usage-widget"
    static let tagPrefix = "mac-v"
    static let assetPrefix = "AIUsage-mac-"
    static let autoKey = "autoUpdate"
    static let reRegisterKey = "updateReRegisterLoginItem"
    static let interval: TimeInterval = 6 * 3600
    static let workDir = homeDir + "/.cache/ai-usage/update"
    static let logPath = homeDir + "/.cache/ai-usage/update.log"

    struct Release {
        let version: String
        let url: URL
        let sha256: String?
    }

    enum Outcome {
        case upToDate(latest: String?)
        case installed(version: String, old: URL)
        /// retry: 6시간을 기다리지 않고 다시 확인할 때까지의 초(올라온 판 목록을 못 받았을 때만)
        case failed(String, retry: TimeInterval?)
    }

    struct Failure: Error {
        let message: String
        var retry: TimeInterval?
        init(_ message: String, retry: TimeInterval? = nil) { self.message = message; self.retry = retry }
    }

    /// 목록을 못 받았을 때 다시 확인할 때까지의 초: GitHub 이 한도(주소마다 시간당 60번)로 거절했으면 한도가 풀리는 때, 그 밖에는 30분.
    /// 같은 인터넷을 쓰는 컴퓨터들이 한꺼번에 몰리지 않게 조금씩 흩는다. Windows 판과 같다.
    static func retryDelay(status: Int?, header: (String) -> String?, now: Date = Date(),
                           spread: TimeInterval = .random(in: 5...120)) -> TimeInterval {
        var wait: TimeInterval = 1800
        if status == 403 || status == 429 {
            if let seconds = header("Retry-After").flatMap(Double.init) { wait = seconds }
            else if header("X-RateLimit-Remaining") == "0", let reset = header("X-RateLimit-Reset").flatMap(Double.init) {
                wait = reset - now.timeIntervalSince1970
            }
        }
        return min(max(wait, 0) + spread, interval)
    }

    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    static var autoEnabled: Bool { UserDefaults.standard.object(forKey: autoKey) as? Bool ?? true }

    /// 시험할 때는 AIUSAGE_UPDATE_FEED 로 Releases 목록 주소를, AIUSAGE_UPDATE_DELAY 로 첫 확인까지 초를 바꾼다
    static var feed: URL {
        if let text = ProcessInfo.processInfo.environment["AIUSAGE_UPDATE_FEED"], let url = URL(string: text) { return url }
        return URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=30")!
    }
    static var firstDelay: TimeInterval { Double(ProcessInfo.processInfo.environment["AIUSAGE_UPDATE_DELAY"] ?? "") ?? 60 }

    static func parts(_ version: String) -> [Int]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ ($0 ?? -1) >= 0 }) else { return nil }
        return parts.map { $0! }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        guard let x = parts(a), let y = parts(b) else { return false }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func request(_ url: URL, accept: String, timeout: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("AIUsage-updater", forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func fetch(_ url: URL) throws -> Data {
        var result: Result<Data, Error> = .failure(Failure(T("응답 없음")))
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request(url, accept: "application/vnd.github+json", timeout: 30)) { data, response, error in
            if let error {
                result = .failure(Failure(error.localizedDescription, retry: retryDelay(status: nil, header: { _ in nil })))
            } else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                result = .failure(Failure(T("GitHub 응답 {0}", http.statusCode) + (http.statusCode == 404 ? T("(저장소가 비공개거나 없음)") : ""),
                                          retry: retryDelay(status: http.statusCode, header: { http.value(forHTTPHeaderField: $0) })))
            } else {
                result = .success(data ?? Data())
            }
            done.signal()
        }.resume()
        done.wait()
        return try result.get()
    }

    private static func download(_ url: URL, to target: URL) throws {
        var failure: Error?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.downloadTask(with: request(url, accept: "application/octet-stream", timeout: 120)) { location, response, error in
            defer { done.signal() }
            if let error { failure = error; return }
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { failure = Failure(T("내려받기 응답 {0}", http.statusCode)); return }
            guard let location else { failure = Failure(T("받은 파일이 없음")); return }
            do {
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: location, to: target)  // 이 블록이 끝나면 임시 파일이 지워진다
            } catch {
                failure = error
            }
        }.resume()
        done.wait()
        if let failure { throw failure }
    }

    /// 올라온 맥 판 가운데 가장 높은 것(초안·미리 보기 판은 뺀다)
    static func latest() throws -> Release? {
        let data = try fetch(feed)
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            throw Failure(T("Releases 목록을 읽지 못함"), retry: retryDelay(status: nil, header: { _ in nil }))
        }
        var best: Release?
        for item in list {
            guard item["draft"] as? Bool != true, item["prerelease"] as? Bool != true,
                  let tag = item["tag_name"] as? String, tag.hasPrefix(tagPrefix) else { continue }
            let version = String(tag.dropFirst(tagPrefix.count))
            guard parts(version) != nil, best.map({ isNewer(version, than: $0.version) }) ?? true,
                  let asset = (item["assets"] as? [[String: Any]])?.first(where: {
                      let name = $0["name"] as? String ?? ""
                      return name.hasPrefix(assetPrefix) && name.hasSuffix(".zip")
                  }),
                  let link = asset["browser_download_url"] as? String, let url = URL(string: link) else { continue }
            let digest = asset["digest"] as? String ?? ""
            best = Release(version: version, url: url, sha256: digest.hasPrefix("sha256:") ? String(digest.dropFirst(7)).lowercased() : nil)
        }
        return best
    }

    /// 이 자리의 앱을 바꿀 수 없으면 그 까닭
    static func cannotReplace(_ app: URL) -> String? {
        guard app.pathExtension == "app" else { return T("앱(.app)으로 실행되지 않았습니다") }
        if app.path.contains("/AppTranslocation/") { return T("격리된 임시 위치에서 실행 중입니다(설치.sh 로 다시 설치해 주세요)") }
        let parent = app.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else { return T("{0} 에 쓸 수 없습니다", parent) }
        return nil
    }

    /// 확인 → 받기 → 검사 → 바꿔 끼우기. 바꿨으면 옛 앱(숨긴 이름) 경로를 돌려준다. 다시 띄우는 일은 부른 쪽이 한다.
    static func run() -> Outcome {
        let app = Bundle.main.bundleURL
        do {
            guard let release = try latest() else {
                log("확인: 올라온 맥 판 없음(지금 \(current))")
                return .upToDate(latest: nil)
            }
            guard isNewer(release.version, than: current) else {
                log("확인: 최신(지금 \(current), 올라온 최신 \(release.version))")
                return .upToDate(latest: release.version)
            }
            if let reason = cannotReplace(app) { throw Failure(reason) }
            log("새 판 \(release.version) 받기 시작(지금 \(current))")
            let work = URL(fileURLWithPath: workDir)
            try? FileManager.default.removeItem(at: work)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let zip = work.appendingPathComponent("update.zip")
            try download(release.url, to: zip)
            if let expected = release.sha256 {
                let actual = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
                guard actual == expected else { throw Failure(T("받은 파일이 올라온 것과 다릅니다(SHA-256)")) }
            }
            let unpacked = work.appendingPathComponent("unpacked")
            guard runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) == 0 else { throw Failure(T("압축을 풀지 못했습니다")) }
            guard let newApp = findApp(in: unpacked) else { throw Failure(T("묶음 안에 앱이 없습니다")) }
            try check(newApp, version: release.version)
            let old = try swap(app: app, with: newApp)
            log("\(release.version) 으로 바꿈")
            return .installed(version: release.version, old: old)
        } catch let failure as Failure {
            log("실패: \(failure.message)" + (failure.retry.map { " — \(Int(($0 / 60).rounded(.up)))분 뒤 다시 확인" } ?? ""))
            return .failed(failure.message, retry: failure.retry)
        } catch {
            log("실패: \(error.localizedDescription)")
            return .failed(error.localizedDescription, retry: nil)
        }
    }

    private static func findApp(in dir: URL) -> URL? {
        guard let items = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return nil }
        for case let url as URL in items {
            if url.pathExtension == "app" { return url }
            if items.level >= 2 { items.skipDescendants() }
        }
        return nil
    }

    /// 같은 앱인지(번들 id), 태그와 같은 버전인지, 서명이 깨지지 않았는지, 이 맥에서 실제로 도는지
    private static func check(_ newApp: URL, version: String) throws {
        guard let info = NSDictionary(contentsOf: newApp.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else { throw Failure(T("다른 앱이 들어 있습니다")) }
        guard info["CFBundleShortVersionString"] as? String == version else { throw Failure(T("묶음 안 앱의 버전이 {0} 이 아닙니다", version)) }
        guard runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path]) == 0 else { throw Failure(T("서명 확인에 실패했습니다")) }
        guard output(newApp.appendingPathComponent("Contents/MacOS/AIUsagePet").path, ["--version"]) == version else {
            throw Failure(T("새 판이 이 맥에서 실행되지 않습니다"))
        }
        runTool("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])
    }

    /// 새 앱을 지금 앱 자리에 넣는다. 지금 앱은 같은 폴더에 숨긴 이름으로 비켜 두고 그 경로를 돌려준다(실패하면 되돌린다).
    private static func swap(app: URL, with newApp: URL) throws -> URL {
        let fm = FileManager.default
        let staged = siblings(of: app).new, old = siblings(of: app).old
        try? fm.removeItem(at: staged)
        try? fm.removeItem(at: old)
        try fm.moveItem(at: newApp, to: staged)  // 다른 디스크면 복사된다 — 그래서 먼저 같은 폴더로 옮겨 둔다
        try fm.moveItem(at: app, to: old)
        do {
            try fm.moveItem(at: staged, to: app)
        } catch {
            try? fm.moveItem(at: old, to: app)
            try? fm.removeItem(at: staged)
            throw error
        }
        return old
    }

    static func siblings(of app: URL) -> (new: URL, old: URL) {
        let parent = app.deletingLastPathComponent()
        return (parent.appendingPathComponent("." + app.lastPathComponent + ".new"),
                parent.appendingPathComponent("." + app.lastPathComponent + ".old"))
    }

    /// pid 프로세스(지금 떠 있는 창)가 끝나면 옛 앱을 지우고 새 앱을 띄운다. 로그인 항목이었으면 새 앱이 다시 등록한다.
    static func relaunch(after pid: pid_t, app: URL, old: URL) {
        if SMAppService.mainApp.status == .enabled {
            UserDefaults.standard.set(true, forKey: reRegisterKey)
            UserDefaults.standard.synchronize()
        }
        let script = """
            while /bin/kill -0 "$1" 2>/dev/null; do /bin/sleep 0.2; done
            /bin/rm -rf "$3"
            /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$2" >/dev/null 2>&1
            /usr/bin/open "$2"
            """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(pid), app.path, old.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// 새 판으로 처음 켜졌을 때: 남은 옛 앱을 지우고, 로그인 항목이었으면 다시 등록한다(임시 서명이라 바뀐 앱을 못 알아볼 수 있다)
    static func afterLaunch() {
        try? FileManager.default.removeItem(at: siblings(of: Bundle.main.bundleURL).old)
        guard UserDefaults.standard.bool(forKey: reRegisterKey) else { return }
        UserDefaults.standard.removeObject(forKey: reRegisterKey)
        if SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
                log("로그인 항목 다시 등록")
            } catch {
                log("로그인 항목 다시 등록 실패: \(error.localizedDescription)")
            }
        }
    }

    static func log(_ line: String) {
        let fm = FileManager.default
        if let size = (try? fm.attributesOfItem(atPath: logPath))?[.size] as? Int, size > 100_000 { try? fm.removeItem(atPath: logPath) }
        let data = Data("\(logFormat.string(from: Date())) \(current) \(line)\n".utf8)
        if let handle = FileHandle(forWritingAtPath: logPath) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? fm.createDirectory(atPath: (logPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            fm.createFile(atPath: logPath, contents: data)
        }
    }

    private static let logFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format
    }()

    @discardableResult
    private static func runTool(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// 실행해서 표준 출력을 돌려준다(10초 넘게 걸리면 끊는다)
    private static func output(_ path: String, _ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - 시작

/// 이미 떠 있으면 false (로그인 자동 실행과 직접 실행이 겹쳐도 하나만 뜨게).
/// 다시 띄울 때는 앞의 것이 꺼지는 중일 수 있어 3초까지 기다린다.
private var historyWriter = false
func takeSingleInstanceLock() -> Bool {
    let dir = homeDir + "/.cache/ai-usage"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    // O_CLOEXEC: 띄우는 프로그램(codex, 다시 띄우기 도우미)이 잠금을 물려받아 쥐고 있지 않게
    let fd = open(dir + "/pet.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
    if fd < 0 { return true }
    for _ in 0..<30 {
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { historyWriter = true; return true }  // fd 는 닫지 않는다(프로세스가 끝나면 풀린다)
        usleep(100_000)
    }
    close(fd)
    return false
}

@MainActor func printOnce() {
    let codex = CodexReader()
    codex.readLog()
    codex.readServerSync()
    let fromLog = codex.fromLog
    let usageStarted = Date()
    let usageError = ClaudeUsageCommand.fetch(reason: "확인(--print)")
    let usageSeconds = Date().timeIntervalSince(usageStarted)
    let now = Date()
    let claude = ClaudeReader().read(now: now)
    print(describe("Claude", claude, now: now))
    let link: String
    switch ClaudeCodeLink.state() {
    case .noClaudeCode: link = T("Claude Code 없음(~/.claude 폴더 없음)")
    case .notConnected: link = T("안 됨 — 지금 명령: {0}", ClaudeCodeLink.command() ?? T("없음"))
    case .broken: link = T("끊김(가리키는 앱 경로가 없음) — 지금 명령: {0}", ClaudeCodeLink.command() ?? T("없음"))
    case .connected: link = T("됨")
    }
    print("  " + T("출처: {0} · Claude Code 연결: {1}", claude.windows.isEmpty ? "-" : claude.source ?? "-", link))
    print("  " + T("Claude Code /usage: {0}", usageError ?? T("됨 · {0}초 · {1}", String(format: "%.1f", usageSeconds),
                                                                 ClaudeUsageCommand.findClaude() ?? "-")))
    if let data = FileManager.default.contents(atPath: ClaudeCodeLink.seenPath),
       let seen = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let at = number(seen["at"]) {
        print("  " + T("상태 표시줄 마지막 실행 {0} · 한도 값 {1} · Claude Code {2}", fullTime(Date(timeIntervalSince1970: at)), seen["limits"] as? Bool == true ? T("옴") : T("안 옴"), seen["version"] as? String ?? "?"))
    }
    if let desktop = ClaudeDesktopUsage.lastWrite() {
        print("  " + T("데스크톱 앱 기록 {0} · 마지막으로 바뀜 {1}", desktop.path, fullTime(desktop.at)))
    } else {
        print("  " + T("데스크톱 앱 기록: 못 찾음"))
    }
    // Claude 값이 새것이면(예: /usage 로 받음) 데스크톱 기록이 멈춰 있어도 알릴 까닭이 없다
    if claude.observedAt.map({ now.timeIntervalSince($0) >= ClaudeDesktopUsage.staleAfter }) ?? true,
       let hint = ClaudeDesktopUsage.staleHint(now: now) { print("  " + hint) }
    print(describe(T("ChatGPT · 기록"), fromLog ?? ProviderSnapshot(message: T("최근 기록 없음")), now: now))
    print(describe(T("ChatGPT · 서버"), codex.fromServer ?? ProviderSnapshot(message: codex.serverError ?? T("실패")), now: now))
    print(describe(T("ChatGPT · 표시"), codex.current, now: now))
    let geminiStarted = Date()
    let geminiError = GeminiQuota.fetch()
    let geminiSeconds = Date().timeIntervalSince(geminiStarted)
    print(describe("Gemini", GeminiQuota.read(now: Date()), now: Date()))
    print("  " + T("Antigravity /quota: {0}", geminiError ?? T("됨 · {0}초 · {1}", String(format: "%.1f", geminiSeconds),
                                                                     GeminiQuota.findAgy() ?? "-")))
    let sessionsAt = Date()
    print(describeSessions(readSessionsOnce(now: sessionsAt), now: sessionsAt))
}

/// --check-update: 올라온 최신 판만 본다(바꾸지 않음)
func checkUpdateOnce() {
    do {
        if let release = try Updater.latest() {
            let newer = Updater.isNewer(release.version, than: Updater.current)
            print(T("지금 {0} · 올라온 최신 {1} — {2}", Updater.current, release.version, newer ? T("새 판 있음") : T("최신")))
            print("  \(release.url.absoluteString)")
            print("  sha256 \(release.sha256 ?? T("(GitHub 이 주지 않음 — 검사 생략)"))")
        } else {
            print(T("지금 {0} · 올라온 맥 판 없음", Updater.current))
        }
    } catch let failure as Updater.Failure {
        print(T("확인 실패: {0}", failure.message))
    } catch {
        print(T("확인 실패: {0}", error.localizedDescription))
    }
    if let reason = Updater.cannotReplace(Bundle.main.bundleURL) { print("  " + T("이 자리에서는 자동으로 바꿀 수 없음: {0}", reason)) }
    print("  " + T("자동 업데이트 {0} · 기록 {1}", Updater.autoEnabled ? T("켬") : T("끔(defaults autoUpdate false)"), Updater.logPath))
}

/// --update: 메뉴의 「업데이트 확인」과 같은 일. 같은 자리의 앱이 떠 있으면 끄고 새 판으로 다시 띄운다.
func updateOnce() {
    switch Updater.run() {
    case .upToDate(let latest):
        print(T("최신 버전입니다(지금 {0}, 올라온 최신 {1})", Updater.current, latest ?? T("없음")))
    case .failed(let message, _):
        print(T("업데이트하지 못했습니다: {0}", message))
    case .installed(let version, let old):
        let app = Bundle.main.bundleURL
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .first { $0.bundleURL?.standardizedFileURL.path == app.standardizedFileURL.path }
        if let running {
            Updater.relaunch(after: running.processIdentifier, app: app, old: old)
            running.terminate()
            print(T("{0} 으로 바꿨습니다 — 떠 있던 창을 새 판으로 다시 띄웁니다", version))
        } else {
            try? FileManager.default.removeItem(at: old)
            print(T("{0} 으로 바꿨습니다", version))
        }
    }
}

private func fillSnapshotSample(_ model: UsageModel) {
    let now = Date(timeIntervalSince1970: 1_793_920_000)
    model.now = now
    model.order = Pane.standard
    model.showClaude = true
    model.showCodex = true
    model.showGemini = true
    model.showSessions = true
    let weekly = LimitWindow(id: "weekly", minutes: 10_080, usedPercent: 0, resetsAt: now.addingTimeInterval(3 * 86_400))
    model.gemini = ProviderSnapshot(windows: [
        LimitWindow(id: "gemini-5h", minutes: 300, usedPercent: 36, resetsAt: now.addingTimeInterval(4 * 3600)),
        LimitWindow(id: "gemini-weekly", minutes: 10_080, usedPercent: 12, resetsAt: now.addingTimeInterval(5 * 86_400)),
        LimitWindow(id: "3p-5h", minutes: 300, usedPercent: 0, resetsAt: nil, name: GeminiQuota.otherModels, qualify: true),
        LimitWindow(id: "3p-weekly", minutes: 10_080, usedPercent: 0, resetsAt: nil, name: GeminiQuota.otherModels, qualify: true),
    ], observedAt: now)
    model.claude = ProviderSnapshot(windows: [
        LimitWindow(id: "5h", minutes: 300, usedPercent: 18, resetsAt: now.addingTimeInterval(3600)), weekly
    ], observedAt: now)
    model.codex = ProviderSnapshot(windows: [weekly], observedAt: now, plan: "Pro Lite")
    model.sessions = [
        AgentSession(id: "waiting", tool: .claude, name: "Retry payment webhook", cwd: "", state: .waiting, since: now.addingTimeInterval(-30)),
        AgentSession(id: "working", tool: .codex, name: "ai-usage-widget", cwd: "", state: .working, since: now.addingTimeInterval(-720)),
        AgentSession(id: "done", tool: .claude, name: "Local LLM", cwd: "", state: .done, since: now.addingTimeInterval(-480))
    ]
}

/// --gauge-snapshot <png> [--size 75|100] [--light] [--bar <pt>]: 메뉴 막대 게이지 그림(보기 시험용, 예시 값). --light 는 밝은 메뉴 막대 바탕.
/// 메뉴 막대 높이는 이 맥의 실제 높이, --bar 로 바꿀 수 있다.
@MainActor func saveGaugeSnapshot(to path: String, size: Int, dark: Bool, bar: CGFloat) {
    _ = NSApplication.shared
    let model = UsageModel()
    fillSnapshotSample(model)
    let drawing=GaugeDrawing.make(readouts:Readout.live(model),waiting:1,size:size,height:bar,dark:dark,iconOnly:false)
    let scale: CGFloat = 4, margin: CGFloat = 8
    let width = drawing.image.size.width + margin * 2
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(bar * scale),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    rep.size = NSSize(width: width, height: bar)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
    NSRect(x: 0, y: 0, width: width, height: bar).fill()
    NSGraphicsContext.current?.cgContext.translateBy(x: margin, y: 0)
    drawing.image.draw(at:.zero,from:.zero,operation:.sourceOver,fraction:1)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
    do { try png.write(to: URL(fileURLWithPath: path)); print(path) } catch { fputs("저장 실패: \(error)\n", stderr); exit(1) }
}

@MainActor func saveSnapshot(to path: String, sample: Bool, appearance: PetAppearance?, fold: Bool = false, panel: Bool = false, hovered: String? = nil) {
    _ = NSApplication.shared
    renderingStill = true
    let model = UsageModel()
    if let appearance { model.appearance = appearance }
    model.foldSessions = fold
    model.foldClaude = fold
    model.foldCodex = fold
    model.foldGemini = fold
    model.hovered = hovered
    if sample {
        fillSnapshotSample(model)
        if let models = ProcessInfo.processInfo.environment["AIUSAGE_SNAPSHOT_MODELS"] { model.showModels = models == "1" }
    } else {
        model.claude = ClaudeReader().read(now: model.now)
        let codex = CodexReader()
        codex.readLog()
        codex.readServerSync()
        model.codex = codex.current
        model.gemini = GeminiQuota.read(now: model.now)
        model.sessions = readSessionsOnce(now: model.now)
    }
    model.appearance.labelExtra = labelExtra(model)
    let content: AnyView = panel ? AnyView(SessionPanelView(model: model)) : AnyView(PetView(model: model))
    let view = content
        .background(Color(white: 0.3))
        .clipShape(RoundedRectangle(cornerRadius: panel ? 12 : model.appearance.length(14)))
        .environment(\.colorScheme, .dark)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
        fputs("그림을 만들지 못했습니다\n", stderr)
        exit(1)
    }
    do {
        try png.write(to: URL(fileURLWithPath: path))
        print(path)
    } catch {
        fputs("저장 실패: \(error)\n", stderr)
        exit(1)
    }
}

/// --glass-preview <왼쪽>,<위>,<투명도 0~100>,<초>,<블러 0~100>[,<색 0xRRGGBB|-1>[,<글래시 0~100>]]: 예시 값으로 메뉴 창을 실제 화면에 잠깐 띄운다(글래스는 그림 파일로 그릴 수 없다)
@MainActor func showGlassPreview(_ spec: String) {
    let n = spec.split(separator: ",").compactMap { Double($0) }
    guard (5...7).contains(n.count), (0...100).contains(Int(n[2])), (0...100).contains(Int(n[4])), let screen = NSScreen.screens.first else { fputs("--glass-preview x,y,transparency,seconds,blur\n", stderr); exit(2) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let model = UsageModel()
    model.appearance = PetAppearance()
    model.appearance.background = Int(n[2])
    model.appearance.blur = Int(n[4])
    if n.count > 5 { model.appearance.tint = Int(n[5]) }
    if n.count > 6 { model.appearance.gloss = Int(n[6]) }
    model.foldSessions = false; model.foldClaude = false; model.foldCodex = false; model.foldGemini = false
    fillSnapshotSample(model)
    model.showModels = false
    let hosting = NSHostingView(rootView: SessionPanelView(model: model))
    let size = hosting.fittingSize
    let root = TranslucentRoot(frame: NSRect(origin: .zero, size: size))
    hosting.frame = root.bounds
    let panel = NSPanel(contentRect: NSRect(x: n[0], y: screen.frame.maxY - n[1] - size.height, width: size.width, height: size.height),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.contentView = root
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .popUpMenu
    panel.hidesOnDeactivate = false
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.orderFrontRegardless()
    GlassSurface.mount(hosting, in: root, blur: model.appearance.blur, gloss: model.appearance.gloss, radius: 14)
    DispatchQueue.main.asyncAfter(deadline: .now() + n[3]) { exit(0) }
    app.run()
}

@main
enum Main {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        let args = CommandLine.arguments
        if args.contains("--trend-json") || args.contains("--test-alerts") || args.contains("--trend-snapshot") || args.contains("--record-once")
            || args.contains("--alerts-once") {
            do {
                if let i = args.firstIndex(of: "--test-alerts") {
                    guard args.indices.contains(i+1) else { throw CocoaError(.coderInvalidValue) }
                    try testAlerts(args[i+1]); return
                }
                var now = millis(Date())
                if let i = args.firstIndex(of: "--now") {
                    guard args.indices.contains(i+1), let d = parseDate(args[i+1]) else { throw CocoaError(.coderInvalidValue) }
                    now = millis(d)
                }
                if args.contains("--record-once") { print(try recordOnce(now: now)); return }
                if args.contains("--alerts-once") { print(try alertsOnce(args, now: now)); return }
                let user = UsageAccount(now: now)
                var scan = SourceScan()
                let result = TrendResult.calculate(UsageHistory().rows + scan.read(user, now: now), user: user, now: now)
                if let i = args.firstIndex(of: "--trend-snapshot") {
                    guard args.indices.contains(i+2), ["week","four-weeks"].contains(args[i+1]) else { throw CocoaError(.coderInvalidValue) }
                    try trendPNG(result, now: now, month: args[i+1] == "four-weeks", path: args[i+2])
                } else {
                    let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
                    print(String(decoding: try encoder.encode(result), as: UTF8.self))
                }
            } catch { fputs("\(error)\n", stderr); exit(2) }
            return
        }
        if args.contains("--version") {  // 자동 업데이트가 받은 새 판이 이 맥에서 도는지 볼 때도 쓴다
            print(Updater.current)
            return
        }
        if args.contains("--statusline") {
            // 상태 표시줄이 실패해도 Claude Code 는 그대로 돌아야 하므로, 읽지 못하면 아무것도 내지 않는다
            let input = FileHandle.standardInput.readDataToEndOfFile()
            FileHandle.standardOutput.write(Data(StatusLine.handle(input).utf8))
            return
        }
        if args.contains("--print") {
            printOnce()
            return
        }
        if args.contains("--sessions") {  // 세션 목록만(값은 묻지 않는다) — Windows 판 AIUsageStatus --sessions 와 같다
            let now = Date()
            print(describeSessions(readSessionsOnce(now: now), now: now))
            return
        }
        if let i = args.firstIndex(of: "--gauge-snapshot") {
            guard args.indices.contains(i + 1) else { fputs("--gauge-snapshot <png> [--size 75|100] [--light] [--bar <pt>]\n", stderr); exit(2) }
            let size = args.firstIndex(of: "--size").flatMap { args.indices.contains($0 + 1) ? Int(args[$0 + 1]) : nil } ?? 100
            let bar = args.firstIndex(of: "--bar").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil }
            saveGaugeSnapshot(to: args[i + 1], size: size == 75 ? 75 : 100, dark: !args.contains("--light"),
                              bar: bar.map { CGFloat($0) } ?? MenuBarGauge.barHeight)
            return
        }
        if args.contains("--connect") {  // 메뉴의 「Claude Code 에 연결」과 같은 일(터미널에서)
            print(ClaudeCodeLink.connect())
            return
        }
        if let i = args.firstIndex(of: "--snapshot") {
            guard args.indices.contains(i + 1), !args[i + 1].hasPrefix("--") else {
                fputs("--snapshot <png> [--sample] [--appearance 0,100,100]\n", stderr)
                exit(2)
            }
            var appearance: PetAppearance?
            if let j = args.firstIndex(of: "--appearance") {
                let parts = args.dropFirst(j + 1).first?.components(separatedBy: ",") ?? []
                let settings = PetSetting.allCases
                var look = PetAppearance()
                guard (3...settings.count).contains(parts.count) else { fputs("Invalid --appearance\n", stderr); exit(2) }
                for (part, setting) in zip(parts, settings) {
                    guard let n = Int(part), setting.accepts(n) else { fputs("Invalid --appearance\n", stderr); exit(2) }
                    look[setting] = n
                }
                appearance = look
            }
            let hovered = args.firstIndex(of: "--hover").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
            saveSnapshot(to: args[i + 1], sample: args.contains("--sample"), appearance: appearance, fold: args.contains("--fold"),
                         panel: args.contains("--panel"), hovered: hovered)
            return
        }
        if let i = args.firstIndex(of: "--glass-preview"), args.indices.contains(i + 1) {
            showGlassPreview(args[i + 1])
            return
        }
        if args.contains("--check-update") {
            checkUpdateOnce()
            return
        }
        if args.contains("--update") {
            updateOnce()
            return
        }
        guard takeSingleInstanceLock() else { return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(Design.dock ? .regular : .accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

// MARK: - Source observations and weekly history

private let dayMs: Int64 = 86_400_000
private let weekMs = 7 * dayMs
private let resetTolerance: Int64 = 600_000
private let usageDirectory = URL(fileURLWithPath: homeDir).appendingPathComponent(".cache/ai-usage")
private func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded(.down)) }
private let lastTimestamp: Int64 = 253_402_300_799_999  // Last millisecond representable by both platforms.
private func validMillis(_ value: Double?) -> Int64? {
    guard let value, value >= 1, value <= Double(lastTimestamp) else { return nil }
    return Int64(value)
}
private func instant(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

private struct UsageAccount: Equatable {
    let claude: String?
    let org: String?
    let codex: String?
    let gemini: String?
    let since: Int64
    init(now: Int64) {
        claude = ClaudeCodeAccount.identity()
        org = ClaudeCodeAccount.organization()
        codex = CodexReader.currentAccount()
        gemini = GeminiQuota.account()
        let saved = readJSONObject(AccountSwitch.path)?["claude"] as? [String: Any]
        since = saved == nil ? 0 : saved?["id"] as? String == claude
            ? (validMillis(number(saved?["since"]).map { $0 * 1000 }) ?? 0) : now
    }
    static func hash(_ provider: String, _ id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return SHA256.hash(data: Data((provider + "\0" + id).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    var keys: [String: String] {
        ["claude": Self.hash("claude", claude), "codex": Self.hash("codex", codex), "gemini": Self.hash("gemini", gemini)].compactMapValues { $0 }
    }
}

private struct UsageEvent: Codable, Hashable {
    var v = 1
    let provider: String
    let account: String
    let minutes: Int
    let atMs: Int64
    let resetMs: Int64?
    let used: Double
    let source: String
    var quality: String
    var slot: String?
    var valid: Bool {
        v == 1 && ["claude", "codex", "gemini"].contains(provider) && account.utf8.count == 64 &&
        (0...Int(Int32.max)).contains(minutes) && (minutes > 0 || resetMs != nil) && (0...100).contains(used) &&
        (1...lastTimestamp).contains(atMs) && (1...lastTimestamp).contains(resetMs ?? 1) &&
        ["observed","rough"].contains(quality)
    }
    enum CodingKeys: CodingKey { case v, provider, account, minutes, atMs, resetMs, used, source, quality, slot }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(v, forKey: .v)
        try c.encode(provider, forKey: .provider); try c.encode(account, forKey: .account)
        try c.encode(minutes, forKey: .minutes); try c.encode(atMs, forKey: .atMs)
        try c.encode(resetMs, forKey: .resetMs); try c.encode(used, forKey: .used)
        try c.encode(source, forKey: .source); try c.encode(quality, forKey: .quality)
        try c.encodeIfPresent(slot, forKey: .slot)
    }
    static func liveRows(claude: ProviderSnapshot, codex: CodexReader, gemini: ProviderSnapshot) -> [UsageEvent] {
        claude.observations + (codex.fromLog?.observations ?? []) + (codex.fromServer?.observations ?? []) + gemini.observations
    }
    var eventKey: UsageEvent { var copy = self; copy.slot = nil; copy.quality = ""; return copy }
    static func ordered(_ a: Self, _ b: Self) -> Bool {
        if a.atMs != b.atMs { return a.atMs < b.atMs }
        if a.used != b.used { return a.used < b.used }
        if a.resetMs != b.resetMs { return (a.resetMs ?? .max) < (b.resetMs ?? .max) }
        if a.quality != b.quality { return a.quality == "observed" }
        return a.source < b.source
    }

    static func windows(_ windows: [LimitWindow], at: Date, provider: String, id: String?, source: String) -> [Self] {
        guard let key = UsageAccount.hash(provider, id) else { return [] }
        return windows.compactMap { w in
            var reset = validMillis(w.resetsAt.map { $0.timeIntervalSince1970 * 1000 })
            // /usage 글에서 읽은 초기화 시각이 창 길이보다 멀면(날짜 없는 시각을 내일로 넘긴 경우 등) 원천 값으로 쓰지 않는다
            if source == ClaudeUsageCommand.historySource, let r = reset, r > millis(at) + Int64(w.minutes) * 60_000 { reset = nil }
            let event = Self(provider: provider, account: key, minutes: w.minutes, atMs: millis(at),
                             resetMs: reset, used: w.usedPercent, source: source,
                             quality: provider == "claude" && reset == nil ? "rough" : "observed", slot: w.id)
            return event.valid ? event : nil
        }
    }
}

/// 모델별 한도 한 줄의 관측(모델 묶음 이름과 함께) — 「모델별 한도도 알림」에만 쓴다
fileprivate struct ModelRow { let model: String; let event: UsageEvent }

private struct SourceScan {
    struct Stamp: Equatable { let size: Int; let modified: Date }
    var stamps: [String: Stamp] = [:]
    var account: UsageAccount?
    mutating func read(_ user: UsageAccount, now: Int64) -> [UsageEvent] {
        if account != user { stamps.removeAll(); account = user }
        let fm = FileManager.default
        var rows: [UsageEvent] = []
        func stamp(_ path: String) -> Stamp? {
            guard let attrs = try? fm.attributesOfItem(atPath: path), let date = attrs[.modificationDate] as? Date,
                  let size = attrs[.size] as? NSNumber else { return nil }
            return Stamp(size: size.intValue, modified: date)
        }
        func scan(_ path: String, _ body: (Stamp) -> Bool) {
            guard let before = stamp(path), before != stamps[path] else { return }
            let start = rows.count
            let complete = body(before)
            if before != stamp(path) { rows.removeSubrange(start...) }
            else if complete { stamps[path] = before }
        }
        if let key = user.keys["claude"] {
            let dir = usageDirectory.appendingPathComponent("claude").path
            for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasSuffix(".json") && !name.hasPrefix(".") {
                let path = dir + "/" + name
                let command = name == ClaudeUsageCommand.fileName
                scan(path) { file in
                    let at = millis(file.modified)
                    guard at >= now - 8 * dayMs else { return true }
                    guard at <= now, let obj = readJSONObject(path) else { return false }
                    if let owner = obj["account"] as? String { guard owner == user.claude else { return true } }
                    else if command || at < user.since { return true }  // /usage 기록은 계정이 꼭 적혀 있어야 한다
                    if let w = obj["seven_day"] as? [String: Any], let used = number(w["used_percentage"]) {
                        let window = LimitWindow(id: "seven_day", minutes: 10080, usedPercent: used,
                                                 resetsAt: number(w["resets_at"]).map(Date.init(timeIntervalSince1970:)))
                        rows += UsageEvent.windows([window], at: file.modified, provider: "claude", id: user.claude,
                                                   source: command ? ClaudeUsageCommand.historySource : "claude-session")
                    }
                    return true
                }
            }
            for path in ClaudeDesktopUsage.paths() {
                scan(path) { _ in
                    guard let samples = readJSONObject(path)?["samples"] as? [[String: Any]] else { return false }
                    for s in samples {
                        guard let org = user.org, s["org"] as? String == org, let t = validMillis(number(s["t"])),
                              t >= user.since, let used = number((s["u"] as? [String: Any] ?? s)["sd"]) else { continue }
                        rows.append(UsageEvent(provider: "claude", account: key, minutes: 10080, atMs: t,
                                               resetMs: nil, used: used, source: "claude-desktop", quality: "rough", slot: "seven_day"))
                    }
                    return true
                }
            }
        }
        let root = homeDir + "/.codex/sessions"
        if let id = user.codex, !id.isEmpty, let files = fm.enumerator(atPath: root) {
            for case let name as String in files where name.hasSuffix(".jsonl") && (name as NSString).lastPathComponent.hasPrefix("rollout-") {
                let path = root + "/" + name
                scan(path) { _ in
                    guard let file = fopen(path, "r") else { return false }
                    var buf: UnsafeMutablePointer<CChar>?
                    var cap = 0
                    defer { free(buf); fclose(file) }
                    let n = getline(&buf, &cap, file)
                    guard n > 0, let head = buf, head[n-1] == 10,
                          let meta = (try? JSONSerialization.jsonObject(with: Data(bytes: head, count: n))) as? [String: Any],
                          meta["type"] as? String == "session_meta" else { return false }
                    guard (meta["payload"] as? [String: Any])?["creator_account_id"] as? String == id else { return true }
                    while true {
                        let length = getline(&buf, &cap, file)
                        guard length > 0, let line = buf else { return feof(file) != 0 }
                        guard line[length-1] == 10 else { return false }
                        guard strstr(line, "\"rate_limits\"") != nil,
                              let event = (try? JSONSerialization.jsonObject(with: Data(bytes: line, count: length))) as? [String: Any],
                              let at = (event["timestamp"] as? String).flatMap(parseDate),
                              millis(at) >= now - 35 * dayMs, millis(at) <= now,
                              let limits = (event["payload"] as? [String: Any])?["rate_limits"] as? [String: Any],
                              (limits["limit_id"] as? String ?? "codex") == "codex" else { continue }
                        rows += UsageEvent.windows(CodexReader.windows(from: limits).filter { $0.minutes == 10080 },
                                                   at: at, provider: "codex", id: id, source: "codex-rollout")
                    }
                }
            }
        }
        return rows.filter { $0.valid && $0.atMs >= now - 35 * dayMs && $0.atMs <= now }
    }
}

private func nearest(_ value: Int64, in choices: [Int64]) -> Int64? {
    choices.min { (abs($0-value), $0) < (abs($1-value), $1) }
}

// Input is in event order. A correction never moves an established anchor.
private func resetAnchors(_ events: [UsageEvent], seed: Int64? = nil) -> [Int64: Int64] {
    var anchors = seed.map { [$0] } ?? []
    var mapping: [Int64: Int64] = [:]
    for r in events.compactMap(\.resetMs) where mapping[r] == nil {
        if let a = nearest(r, in: anchors), abs(a-r) <= resetTolerance { mapping[r] = a }
        else { mapping[r] = r; anchors.append(r) }
    }
    return mapping
}

// Each positive key is a fixed reset anchor. Unknown generations use non-positive keys.
private struct Generations {
    var groups: [Int64: [UsageEvent]] = [:]
    init(_ input: [UsageEvent]) {
        let events = input.sorted(by: UsageEvent.ordered)
        let mapping = resetAnchors(events)
        let anchors = Set(mapping.values)
        let resets = Array(mapping.keys)
        var unknown: Int64 = 0, previousDesktop: Double?
        for row in events {
            var key = unknown
            if let r = row.resetMs { key = mapping[r]! }
            else if row.provider == "claude", let r = nearest(row.atMs, in: resets) {
                let end = r + (Int64(floor(Double(row.atMs - r) / Double(weekMs))) + 1) * weekMs
                if let r = nearest(end, in: resets), abs(r-end) <= resetTolerance { key = mapping[r]! }
                else { key = end }
            } else if row.provider == "claude", row.source == "claude-desktop" {
                if let last = previousDesktop, last - row.used >= 20 { unknown -= 1 }
                previousDesktop = row.used
                key = unknown
            } else if row.provider == "codex" || row.provider == "gemini" {
                let possible = anchors.filter { $0-weekMs <= row.atMs && row.atMs < $0 }
                if possible.count == 1, let only = possible.first { key = only }
            }
            groups[key, default: []].append(row)
        }
    }
}

/// 한도가 예정보다 일찍 초기화되면 서버가 주는 초기화 시각은 그대로라, 초기화 전·후 기록이 한 창(같은 묶음)에 섞인다.
/// 서버에 직접 물은 /usage 기록을 기준으로 두 가지를 본다 — Windows 판과 같다.
/// ① 10분 안의 /usage 값과 5포인트 넘게 다른 세션 기록은 낡은 값(대화 없이 열린 세션이 다시 쓴 옛 값)으로 뺀다.
/// ② /usage 값이 그때까지의 최고보다 10포인트 넘게 낮으면 거기서 창이 새로 시작한 것으로 본다.
private enum EarlyReset {
    static let near: Int64 = 600_000
    static let drop = 10.0

    /// 한 묶음의 기록(시각 순)에서 낡은 세션 기록을 뺀다. Claude 가 아니거나 /usage 기록이 없으면 그대로
    static func clean(_ events: [UsageEvent]) -> [UsageEvent] {
        let usage = events.filter { $0.provider == "claude" && $0.source == ClaudeUsageCommand.historySource }
        guard !usage.isEmpty else { return events }
        // 클로저의 형과 식을 풀어 적는다 — 한 줄로 이으면 CI 의 Swift(6.1)가 「제한 시간 안에 형을 못 정한다」며 컴파일하지 못한다
        return events.filter { (e: UsageEvent) -> Bool in
            guard e.source == "claude-session" else { return true }
            var lo = 0, hi = usage.count  // e 보다 늦지 않은 첫 /usage 기록
            while lo < hi {
                let mid = (lo + hi) / 2
                if usage[mid].atMs < e.atMs { lo = mid + 1 } else { hi = mid }
            }
            // 바로 앞·뒤 /usage 기록 가운데 더 가까운 것(같으면 앞의 것)
            var nearest: UsageEvent?
            var nearestGap: Int64 = 0
            for index in [lo - 1, lo] where usage.indices.contains(index) {
                let gap: Int64 = abs(usage[index].atMs - e.atMs)
                if nearest == nil || gap < nearestGap {
                    nearest = usage[index]
                    nearestGap = gap
                }
            }
            guard let u = nearest, nearestGap <= near else { return true }
            let difference: Double = abs(e.used - u.used)
            return difference <= ClaudeReader.staleMargin
        }
    }

    /// 이 기록에서 창이 새로 시작했는지(high = 그때까지의 최고)
    static func restarts(_ e: UsageEvent, high: Double) -> Bool {
        e.provider == "claude" && e.source == ClaudeUsageCommand.historySource && e.quality == "observed" && e.used <= high - drop
    }
}

private struct TrendDay: Codable {
    var date: String
    var used: Double?
    var rough = false
    var reset = false
    enum CodingKeys: CodingKey { case date, used, rough, reset }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(date, forKey: .date); try c.encode(used, forKey: .used)
        try c.encode(rough, forKey: .rough); try c.encode(reset, forKey: .reset)
    }
}
private struct TrendPoint: Codable { let atMs: Int64; let used: Double }
private struct TrendWeek: Codable {
    let startMs: Int64, resetMs: Int64
    let used: Double
    let points: [TrendPoint]
    let endMs: Int64?
    let endUsed: Double?
}
private struct TrendResult: Encodable {
    let week: TrendWeek?
    let days: [TrendDay]
    let averageDays: Int
    let average: Double?
    let best: TrendDay?
    enum CodingKeys: CodingKey { case week, days, averageDays, average, best }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(week, forKey: .week); try c.encode(days, forKey: .days)
        try c.encode(averageDays, forKey: .averageDays); try c.encode(average, forKey: .average)
        try c.encode(best, forKey: .best)
    }
    init(_ rows: [UsageEvent], now: Int64) {
        let calendar = Calendar(identifier: .gregorian)
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "en_US_POSIX"); dateFmt.dateFormat = "yyyy-MM-dd"
        func day(_ ms: Int64) -> String { dateFmt.string(from: instant(ms)) }
        let groups = Generations(rows).groups.mapValues(EarlyReset.clean)
        let first = rows.map(\.atMs).min().map(day)
        var days = (0..<28).map { i -> TrendDay in
            let d = dateFmt.string(from: calendar.date(byAdding: .day, value: i-27, to: instant(now))!)
            return TrendDay(date: d, used: first.map { d >= $0 } == true ? 0 : nil)
        }
        let indices = Dictionary(uniqueKeysWithValues: days.indices.map { (days[$0].date, $0) })
        var boundaries: [(key: Int64, end: Int64?, first: Int64)] = []
        for (key, events) in groups {
            let reset = events.compactMap(\.resetMs).last
            boundaries.append((key, reset ?? (key > 0 ? key : nil), events[0].atMs))
            var high = 0.0
            // A suffix maximum per local day confirms only strictly earlier rough samples.
            var confirmed: [String: Double] = [:], rough = Set<Int>()
            for batch in Dictionary(grouping: events.indices, by: { events[$0].atMs }).sorted(by: { $0.key > $1.key }) {
                let d = day(batch.key)
                let observed = batch.value.filter { events[$0].quality == "observed" }.map { events[$0].used }
                for i in batch.value where events[i].quality == "rough" && events[i].used > (confirmed[d] ?? -1) && !observed.contains(events[i].used) {
                    rough.insert(i)
                }
                if let maxObserved = observed.max() { confirmed[d] = max(confirmed[d] ?? 0, maxObserved) }
            }
            for (i, row) in events.enumerated() {
                if EarlyReset.restarts(row, high: high) {  // 예정보다 일찍 초기화: 그날을 초기화한 날로 적고 0부터 다시 센다
                    high = 0
                    if let idx = indices[day(row.atMs)] { days[idx].reset = true }
                }
                guard row.used > high else { continue }
                if let idx = indices[day(row.atMs)] {
                    days[idx].used = (days[idx].used ?? 0) + (row.used-high)
                    if rough.contains(i) { days[idx].rough = true }
                }
                high = row.used
            }
        }
        boundaries.sort { ($0.key > 0 ? $0.key-weekMs : $0.first, $0.key) < ($1.key > 0 ? $1.key-weekMs : $1.first, $1.key) }
        for (old, next) in zip(boundaries, boundaries.dropFirst()) {
            guard let end = next.end else { continue }
            if rows.first?.provider == "claude", let prev = old.end, abs(end-prev-weekMs) > resetTolerance { continue }
            if let i = indices[day(min(old.end ?? end, end-weekMs))] { days[i].reset = true }
        }
        self.days = days
        let recent = days.suffix(7).compactMap(\.used)
        averageDays = recent.count
        average = recent.isEmpty ? nil : recent.reduce(0,+) / Double(recent.count)
        best = days.filter { !$0.rough && ($0.used ?? 0) > 0 }.reduce(nil as TrendDay?) { best, d in
            (best?.used ?? 0) >= d.used! ? best : d
        }
        // Only a measured reset can establish the current week.
        if let b = boundaries.last(where: { groups[$0.key]!.contains { $0.resetMs != nil } }),
           let r = b.end, r > now, r-weekMs <= now {
            let s = r-weekMs
            var points: [TrendPoint] = []
            var base = s  // 이 창에서 세기 시작한 때(일찍 초기화되면 그때)
            for e in groups[b.key]! where e.atMs >= s {
                if let high = points.last?.used, EarlyReset.restarts(e, high: high) { points = []; base = e.atMs }
                if points.isEmpty || e.used > points.last!.used { points.append(TrendPoint(atMs: e.atMs, used: e.used)) }
            }
            if let u = points.last?.used {
                let projected = now > base ? u * Double(r-base) / Double(now-base) : nil
                let end = (projected ?? 0) > 100 ? base + Int64(Double(now-base)*100/u) : r
                week = TrendWeek(startMs: s, resetMs: r, used: u, points: points,
                                 endMs: projected == nil ? nil : end, endUsed: projected.map { min(100,$0) })
                return
            }
        }
        week = nil
    }
    static func calculate(_ rows: [UsageEvent], user: UsageAccount, now: Int64) -> [String: Self] {
        let keys = user.keys
        return Dictionary(uniqueKeysWithValues: ["claude","codex","gemini"].map { p in
            (p, Self(rows.filter { $0.provider == p && $0.account == keys[p] && $0.minutes == 10080 &&
                $0.atMs <= now && $0.atMs >= now - 35 * dayMs }, now: now))
        })
    }
}

private final class UsageHistory {
    static let url = usageDirectory.appendingPathComponent("history.jsonl")
    private(set) var rows: [UsageEvent] = []
    private var keys = Set<UsageEvent>()
    private var lastCleanup: Int64?
    private var readable = true
    private var retryRows: [UsageEvent] = []
    var visibleRows: [UsageEvent] { rows + retryRows }
    init() { load() }
    private func load() {
        do {
            let data = try Data(contentsOf: Self.url)
            rows = data.split(separator: 10).compactMap { try? JSONDecoder().decode(UsageEvent.self, from: $0) }
                .filter { $0.valid && $0.minutes == 10080 }
            keys = Set(rows.map(\.eventKey))
            readable = true
        } catch let e as NSError { readable = e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError }
    }
    @discardableResult func recordLive(_ events: [UsageEvent], user: UsageAccount, now: Int64) -> Bool {
        let keys = user.keys
        return merge(events.filter { keys[$0.provider] == $0.account }, now: now)
    }
    @discardableResult func merge(_ input: [UsageEvent], now: Int64) -> Bool {
        if !readable { load() }
        let pending = retryRows + input
        if readable && persist(pending, now: now) { retryRows.removeAll(); return true }
        var seen = Set<UsageEvent>()
        retryRows = pending.filter { $0.valid && $0.minutes == 10080 && $0.atMs >= now-35*dayMs && seen.insert($0.eventKey).inserted }
        return false
    }
    private func persist(_ input: [UsageEvent], now: Int64) -> Bool {
        let fresh = input.filter { $0.valid && $0.minutes == 10080 && $0.atMs <= now && $0.atMs >= now-35*dayMs && !keys.contains($0.eventKey) }
        let cleanup = lastCleanup.map { now-$0 >= dayMs } ?? true
        if fresh.isEmpty && !cleanup { return true }
        var added: [UsageEvent] = []
        let old = cleanup ? rows.filter { $0.atMs >= now-35*dayMs } : rows
        for (_, incoming) in Dictionary(grouping: fresh, by: { $0.provider + "/" + $0.account }) {
            let head = incoming[0]
            let existing = old.filter { $0.provider == head.provider && $0.account == head.account }
            for events in Generations(existing + incoming).groups.values {
                var previous: UsageEvent?
                var seen = Set<UsageEvent>()
                for e in events where seen.insert(e.eventKey).inserted {
                    if keys.contains(e.eventKey) { previous = e; continue }
                    if let p = previous, p.used == e.used, (e.resetMs == nil || p.resetMs == e.resetMs),
                       !(p.quality == "rough" && e.quality == "observed") { continue }
                    previous = e; added.append(e)
                }
            }
        }
        if added.isEmpty && !cleanup { return true }
        do {
            try FileManager.default.createDirectory(at: usageDirectory, withIntermediateDirectories: true)
            let list = (cleanup ? old + added : added).sorted(by: UsageEvent.ordered)
            var data = Data()
            for e in list { data.append(try JSONEncoder().encode(e)); data.append(10) }
            if cleanup {
                try writePrivate(data, to: Self.url)
            } else {
                let file = try FileHandle(forWritingTo: Self.url)
                defer { try? file.close() }
                _ = try file.seekToEnd(); try file.write(contentsOf: data)
            }
            rows = old + added; keys = Set(rows.map(\.eventKey))
            if cleanup { lastCleanup = now }
            return true
        } catch { lastCleanup = nil; return false }
    }
}

private struct AlertWindow: Codable, Equatable {
    var anchor: Int64?
    var resetMs: Int64?
    var atMs: Int64
    var low = ""
    var lowAtMs: Int64?
    var pending = false
    var reset: String?
}
private struct AlertNotice: Equatable, Encodable {
    let kind: String, provider: String, account: String, minutes: Int
    let title: String, body: String?
    var model: String? = nil
}

/// 알림 상태 열쇠의 창 부분: 전체 한도는 분 길이(「300」「10080」), 모델별 주간은 「10080/model/<이름 base64url>」(Windows 판과 같다)
private struct AlertScope: Hashable {
    let minutes: Int
    let model: String?
    var suffix: String {
        guard let model else { return String(minutes) }
        let encoded = Data(model.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "\(minutes)/model/\(encoded)"
    }
    static func parse(_ suffix: Substring) -> AlertScope? {
        if let m = Int(suffix), m >= 0, String(m) == suffix { return AlertScope(minutes: m, model: nil) }
        // 「<분>/model/<이름>」 — Claude 모델별 주간은 10080, Gemini 의 Claude·GPT 묶음은 300·10080
        guard let slash = suffix.firstIndex(of: "/"), let m = Int(suffix[..<slash]), m >= 0, String(m) == suffix[..<slash] else { return nil }
        let rest = suffix[suffix.index(after: slash)...]
        let prefix = "model/"
        guard rest.hasPrefix(prefix), rest.count > prefix.count else { return nil }
        var text = String(rest.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        guard let data = Data(base64Encoded: text), let name = String(data: data, encoding: .utf8) else { return nil }
        let scope = AlertScope(minutes: m, model: name)
        return scope.suffix == suffix ? scope : nil
    }
    static func ordered(_ a: Self, _ b: Self) -> Bool {
        if a.minutes != b.minutes { return a.minutes < b.minutes }
        switch (a.model, b.model) {
        case (nil, nil): return false
        case (nil, _): return true
        case (_, nil): return false
        case let (x?, y?): return Array(x.utf16).lexicographicallyPrecedes(Array(y.utf16))
        }
    }
}
private struct AlertFile: Codable, Equatable {
    var v = 1
    var windows: [String: AlertWindow] = [:]
}
private final class LimitAlerts {
    private static let resetNoticeGraceMs: Int64 = 60 * 60_000
    /// 부족했던 한도가 같은 창에서 이만큼 넘게 남으면 예정보다 일찍 초기화된 것으로 본다(출처마다 다른 몇 %p 차이로는 넘지 않는 값)
    private static let earlyResetLeft = 80
    static let url = usageDirectory.appendingPathComponent("alerts.json")
    var state = AlertFile()
    private var cancellations = Set<String>()
    private var cancelModels = false
    var healthy = true
    init() {
        do {
            state = try JSONDecoder().decode(AlertFile.self, from: Data(contentsOf: Self.url))
            healthy = state.v == 1
        } catch let e as NSError { healthy = e.domain == NSCocoaErrorDomain && e.code == NSFileReadNoSuchFileError }
    }
    func save(_ value: AlertFile) -> Bool {
        guard healthy else { return false }
        if value == state { return true }
        do {
            try FileManager.default.createDirectory(at: usageDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(value)
            try writePrivate(data, to: Self.url)
            state = value
            return true
        } catch { return false }
    }
    func cancel(_ provider: String? = nil) {
        if let provider { cancellations.insert(provider) } else { cancellations.formUnion(["claude", "codex", "gemini"]) }
        _ = applyCancellations()
    }
    /// 「한도 알림」을 끄면 전부, 「모델별 한도도 알림」만 끄면 모델별 한도의 초기화 대기를 지운다(꺼진 동안은 판단하지 않는다)
    func applyPreferences(enabled: Bool, models: Bool) {
        if !enabled { cancel() }
        else if !models { cancelModels = true; _ = applyCancellations() }
    }

    private func applyCancellations() -> Bool {
        guard cancelModels || !cancellations.isEmpty else { return true }
        func isModelKey(_ k: String) -> Bool {  // 「회사/계정/창」의 창 부분이 모델별 한도인지
            let parts = k.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            return parts.count == 3 && AlertScope.parse(parts[2])?.model != nil
        }
        var next = state
        for k in next.windows.keys where next.windows[k]?.pending == true &&
            (cancellations.contains(where: { k.hasPrefix($0 + "/") }) || (cancelModels && isModelKey(k))) {
            next.windows[k]?.pending = false
            next.windows[k]?.reset = "cancelled"
        }
        guard save(next) else { return false }
        cancellations.removeAll()
        cancelModels = false
        return true
    }

    /// 실제 창과 같은 판단: 지금 읽은 원천 값으로. 모델별 한도는 「모델별 한도도 알림」이 켜졌을 때만
    func nextLive(claude: ProviderSnapshot, codex: CodexReader, gemini: ProviderSnapshot, keys: [String: String], now: Int64,
                  enabled: Bool, models: Bool, skipped: Bool = false) -> (notice: AlertNotice, state: AlertFile)? {
        applyPreferences(enabled: enabled, models: models)
        guard enabled else { return nil }
        return next(UsageEvent.liveRows(claude: claude, codex: codex, gemini: gemini), keys: keys, now: now, skipped: skipped,
                    modelRows: models ? claude.modelObservations + gemini.modelObservations : nil)
    }

    // Return a single transition. Adapters request permission / wait for the balloon, then
    // re-evaluate against the current account and clock before reserving this transition.
    func next(_ rows: [UsageEvent], keys: [String: String], now: Int64, skipped: Bool = false,
              modelRows: [ModelRow]? = nil) -> (notice: AlertNotice, state: AlertFile)? {
        guard healthy, applyCancellations() else { return nil }
        var next = state
        for p in keys.keys.sorted() {
            let account = keys[p]!
            let prefix = p + "/" + account + "/"
            let live = rows.filter { $0.provider == p && $0.account == account && $0.valid && $0.atMs <= now }
            var groups: [AlertScope: [UsageEvent]] = [:]
            for e in live { groups[AlertScope(minutes: e.minutes, model: nil), default: []].append(e) }
            if let modelRows {
                for r in modelRows where r.event.provider == p && r.event.valid && r.event.account == account && r.event.atMs <= now {
                    groups[AlertScope(minutes: r.event.minutes, model: r.model)] = [r.event]
                }
            }
            for key in next.windows.keys where key.hasPrefix(prefix) {
                guard let saved = AlertScope.parse(key.dropFirst(prefix.count)),
                      saved.model == nil || modelRows != nil, groups[saved] == nil else { continue }
                groups[saved] = []
            }
            for scope in groups.keys.sorted(by: AlertScope.ordered) {
                let m = scope.minutes
                let k = prefix + scope.suffix, duration = Int64(m)*60_000
                let title = Pane(rawValue: p)!.title
                // Gemini 의 Claude·GPT 묶음은 창이 둘이라 「Claude·GPT 5시간」처럼 창 길이를 붙인다
                let label = scope.model.map { p == "gemini" ? "\($0) \(windowLabel(minutes: m))" : $0 } ?? windowLabel(minutes: m)
                let window = groups[scope] ?? []
                let resets = window.compactMap(\.resetMs)
                let eligible = window.filter { e in
                    if let reset = e.resetMs { return reset > now }
                    guard now-e.atMs <= duration else { return false }
                    let measured = resets.filter { $0-duration <= e.atMs && e.atMs < $0 }
                    return measured.isEmpty || measured.contains { $0 > now }
                }
                var w = next.windows[k]
                let anchors = resetAnchors(eligible.sorted(by: UsageEvent.ordered), seed: w?.anchor)
                let generation = anchors.values.max()
                let currentRows = eligible.filter { e in
                    if let r = e.resetMs { return anchors[r] == generation }
                    return generation.map { e.atMs >= $0-duration-resetTolerance } ?? true
                }
                let row = currentRows.max(by: UsageEvent.ordered)
                let sourceReset = currentRows.filter { $0.resetMs != nil }.max(by: UsageEvent.ordered)?.resetMs
                let newReset = row?.resetMs ?? sourceReset
                // Older state files only have the last observation time. Freeze it before updating atMs.
                if let old = w, !old.low.isEmpty, old.lowAtMs == nil { w?.lowAtMs = old.atMs }
                if let old = w, old.resetMs == nil, let lowAt = old.lowAtMs, let e = row,
                   e.atMs >= old.atMs && e.atMs - lowAt >= duration {
                    w = nil
                }
                if let e = row, let r = newReset, let old = w, old.anchor == generation,
                   e.atMs >= old.atMs { w?.resetMs = r }
                let newer = w.flatMap { old in newReset.map { r in
                    (row?.atMs ?? 0) >= old.atMs &&
                        (old.anchor.map { (generation ?? r) > $0 } ?? (r-duration > (old.lowAtMs ?? old.atMs)))
                } } ?? false
                if var old = w, old.pending && ((old.resetMs ?? .max) <= now || newer) {
                    let start = newer && duration > 0 ? newReset.map { $0-duration } : nil
                    let boundary = min(old.resetMs ?? .max, start ?? .max)
                    let timely = boundary <= now && boundary >= now - Self.resetNoticeGraceMs
                    old.pending = false
                    old.reset = timely && !skipped ? "sent" : "skipped"
                    next.windows[k] = old
                    if timely {
                        return (AlertNotice(kind: "reset", provider: p, account: account, minutes: m,
                                            title: T("{0} {1} 한도가 초기화됐습니다", title, label), body: T("다시 100% 남았습니다."),
                                            model: scope.model), next)
                    }
                    w = old
                }
                guard let e = row else { continue }
                if let old = w {
                    if e.atMs < old.atMs { continue }
                    if let generation, let anchor = old.anchor, generation < anchor { continue }
                    if newer || (newReset == nil && (old.resetMs ?? .max) <= e.atMs) { w = nil }
                    else if (old.resetMs ?? .max) <= now { continue }
                }
                var current = w ?? AlertWindow(atMs: e.atMs)
                if let r = newReset { current.anchor = current.anchor ?? generation ?? r; current.resetMs = r }
                current.atMs = e.atMs
                // The Claude panel combines the maximum seen in the active measured window.
                let measured = currentRows.filter { $0.resetMs != nil }.map(\.used).max() ?? e.used
                let used = p == "claude" && newReset != nil ? max(e.used, measured) : e.used
                let left = 100-Int(floor(used))
                if !current.low.isEmpty && left >= Self.earlyResetLeft {
                    // 초기화 시각은 그대로인데 사용량만 되돌아갔다: 다시 부족해지면 또 알린다
                    let waiting = current.pending, timely = now - (w?.atMs ?? now) <= Self.resetNoticeGraceMs
                    current.low = ""; current.lowAtMs = nil; current.pending = false
                    if waiting { current.reset = timely && !skipped ? "sent" : "skipped" }
                    next.windows[k] = current
                    if waiting && timely {
                        return (AlertNotice(kind: "reset", provider: p, account: account, minutes: m,
                                            title: T("{0} {1} 한도가 초기화됐습니다", title, label),
                                            body: left == 100 ? T("다시 100% 남았습니다.") : T("{0}% 남음", left), model: scope.model), next)
                    }
                }
                if left <= 10 && current.low.isEmpty {
                    current.lowAtMs = e.atMs
                    current.low = skipped ? "skipped" : "sent"; current.pending = !skipped
                    current.reset = skipped ? "skipped" : "pending"
                    next.windows[k] = current
                    let body = current.resetMs.map { r -> String in
                        let d = instant(r)
                        let when = Calendar.current.isDate(d, inSameDayAs: instant(now)) ? clock(d) : formatter("M/d(E) HH:mm").string(from: d)
                        return T("{0}에 초기화됩니다.", when)
                    }
                    return (AlertNotice(kind: "low", provider: p, account: account, minutes: m,
                                        title: T("{0} {1} 한도 {2}% 남음", title, label, left), body: body, model: scope.model), next)
                }
                next.windows[k] = current
            }
        }
        _ = save(next)
        return nil
    }
}

private func writePrivate(_ data: Data, to url: URL) throws {
    let temp = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { try? FileManager.default.removeItem(at: temp) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    try file.write(contentsOf: data); try file.synchronize(); try file.close()
    guard rename(temp.path, url.path) == 0 else { throw POSIXError(.EIO) }
}

private func fixtureTime(_ value: Any?) -> Int64? {
    if let s = value as? String { return parseDate(s).map(millis) }
    return (value as? NSNumber)?.int64Value
}

private func requireTestHome(writing names: [String]) throws {
    func canonical(_ path: String) -> String {
        // Resolve existing parents even if the file at the end does not exist yet.
        let url = URL(fileURLWithPath: path).standardizedFileURL
        if FileManager.default.fileExists(atPath: url.path) { return url.resolvingSymlinksInPath().path }
        return (canonical(url.deletingLastPathComponent().path) as NSString).appendingPathComponent(url.lastPathComponent)
    }
    guard let home = ProcessInfo.processInfo.environment["AIUSAGE_HOME"], !home.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
        throw CocoaError(.fileReadInvalidFileName)
    }
    let root = canonical(home), real = canonical(NSHomeDirectory())
    guard root.caseInsensitiveCompare(real) != .orderedSame else { throw CocoaError(.fileReadInvalidFileName) }
    for name in names {
        let destination = canonical(usageDirectory.appendingPathComponent(name).path)
        guard destination.hasPrefix(root + "/"),
              destination.caseInsensitiveCompare(canonical(real + "/.cache/ai-usage/" + name)) != .orderedSame
        else { throw CocoaError(.fileReadInvalidFileName) }
    }
}

private func recordOnce(now: Int64) throws -> Int {
    try requireTestHome(writing: ["pet.lock", "accounts.json", "claude", "history.jsonl"])
    guard takeSingleInstanceLock(), historyWriter else { throw CocoaError(.fileWriteNoPermission) }
    let date = instant(now), codex = CodexReader()
    let claude = ClaudeReader().read(now: date)
    codex.readLog(now: date)
    let gemini = GeminiQuota.read(now: date)
    let history = UsageHistory()
    let retained = history.rows.filter { $0.atMs >= now - 35 * dayMs }.count
    guard history.recordLive(UsageEvent.liveRows(claude: claude, codex: codex, gemini: gemini), user: UsageAccount(now: now), now: now)
    else { throw CocoaError(.fileWriteUnknown) }
    return history.rows.count - retained
}

/// 실제 창과 같은 판단으로(지금 원천 값을 읽어) 알림 후보를 낸다 — 보내지 않고 가짜 홈의 alerts.json 에만 남긴다(Windows 판과 같은 출력)
/// --limit-alerts 0|1(기본 1) · --model-alerts 0|1(기본 0)
private func alertsOnce(_ args: [String], now: Int64) throws -> String {
    try requireTestHome(writing: ["pet.lock", "accounts.json", "claude", "alerts.json"])
    guard takeSingleInstanceLock(), historyWriter else { throw CocoaError(.fileWriteNoPermission) }
    func option(_ name: String, _ fallback: Bool) throws -> Bool {
        guard let i = args.firstIndex(of: name) else { return fallback }
        guard args.indices.contains(i + 1), ["0", "1"].contains(args[i + 1]) else { throw CocoaError(.coderInvalidValue) }
        return args[i + 1] == "1"
    }
    let enabled = try option("--limit-alerts", true), models = try option("--model-alerts", false)
    let date = instant(now), codex = CodexReader()
    let claude = ClaudeReader().read(now: date)
    codex.readLog(now: date)
    let gemini = GeminiQuota.read(now: date)
    let alerts = LimitAlerts()
    var notices: [[String: Any]] = []
    while let c = alerts.nextLive(claude: claude, codex: codex, gemini: gemini, keys: UsageAccount(now: now).keys, now: now,
                                  enabled: enabled, models: models) {
        guard alerts.save(c.state) else { throw CocoaError(.fileWriteUnknown) }
        let n = c.notice
        notices.append(["kind": n.kind, "provider": n.provider, "minutes": n.minutes, "scope": n.model == nil ? "overall" : "model",
                        "model": n.model as Any? ?? NSNull(), "title": n.title, "body": n.body as Any? ?? NSNull()])
    }
    guard alerts.healthy else { throw CocoaError(.fileWriteUnknown) }
    return String(decoding: try JSONSerialization.data(withJSONObject: notices, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
}

private func testAlerts(_ path: String) throws {
    try requireTestHome(writing: ["alerts.json"])
    guard let steps = readJSONObject(path)?["steps"] as? [[String: Any]] else { throw CocoaError(.fileReadInvalidFileName) }
    let alerts = LimitAlerts()
    var events: [[String: Any]] = [], candidates: [[String: Any]] = []
    var keys: [String: String] = [:], hidden = Set<String>()
    func report(_ n: AlertNotice, _ outcome: String) -> [String: Any] {
        ["kind": n.kind, "title": n.title, "body": n.body as Any, "result": outcome]
    }
    var enabled = true, requests = 0, permission: Bool?
    for s in steps {
        guard let now = fixtureTime(s["now"]) else { throw CocoaError(.coderInvalidValue) }
        let p = s["provider"] as? String ?? "codex"
        if let id = s["account"] as? String { keys[p] = UsageAccount.hash(p,id) }
        else if keys[p] == nil { keys[p] = UsageAccount.hash(p,"test") }
        for (provider, id) in s["accounts"] as? [String: String] ?? [:] { keys[provider] = UsageAccount.hash(provider, id) }
        if let on = s["enabled"] as? Bool { enabled = on; if !on { alerts.cancel() } }
        if let hide = s["hidden"] as? Bool {
            if hide { hidden.insert(p); alerts.cancel(p) } else { hidden.remove(p) }
        }
        var rows: [UsageEvent] = []
        for o in s["observations"] as? [[String: Any]] ?? [s] {
            guard let used = number(o["used"]) else { continue }
            let provider = o["provider"] as? String ?? p
            if keys[provider] == nil, provider != p { keys[provider] = UsageAccount.hash(provider, o["account"] as? String ?? "test") }
            let id = (o["account"] as? String).flatMap { UsageAccount.hash(provider,$0) } ?? keys[provider]
            guard let id else { continue }
            rows.append(UsageEvent(provider: provider, account: id, minutes: o["minutes"] as? Int ?? 10080,
                                   atMs: fixtureTime(o["atMs"]) ?? now, resetMs: fixtureTime(o["resetMs"]),
                                   used: used, source: "codex-server", quality: "observed", slot: o["slot"] as? String))
        }
        guard enabled else { continue }
        let active = keys.filter { !hidden.contains($0.key) }
        let outcome = s["outcome"] as? String ?? "sent"
        guard let first = alerts.next(rows, keys: active, now: now) else { continue }
        if permission == nil { requests += 1; permission = outcome != "denied" }
        if outcome == "hideWhileWaiting" || outcome == "switchWhileWaiting" {
            candidates.append(report(first.notice, outcome))
            if outcome == "hideWhileWaiting" { hidden.insert(p); alerts.cancel(p) }
            else { keys[p] = UsageAccount.hash(p,"switched") }
            continue
        }
        while let candidate = alerts.next(rows, keys: active, now: now, skipped: permission == false) {
            let before = alerts.state
            guard outcome != "saveFailure", alerts.save(candidate.state) else {
                candidates.append(report(candidate.notice, "saveFailure")); break
            }
            let event = report(candidate.notice, permission == false ? "skipped" : outcome)
            candidates.append(event); events.append(event)
            if outcome == "failed" { _ = alerts.save(before); break }
            if outcome == "unknown" { break }
        }
    }
    let data = try JSONSerialization.data(withJSONObject: ["events":events,"candidates":candidates,"permissionRequests":requests], options:.sortedKeys)
    print(String(decoding:data, as:UTF8.self))
}

private final class TrendModel: ObservableObject {
    @Published var results: [String: TrendResult] = [:]
    @Published var month = false
    var now = millis(Date())
}
private func roundedPercent(_ n: Double) -> Int { Int(floor(n + 0.5)) }
/// 줄 이름 칸을 넓힐 만큼 — 켜 둔 칸에 보이는 가장 긴 이름(「Claude·GPT 5시간」 등)에 맞춘다(창과 --snapshot 이 같이 쓴다)
func labelExtra(_ model: UsageModel) -> CGFloat {
    let font = NSFont.systemFont(ofSize: 11)
    let names = Pane.providers.filter { model.shows($0) }.flatMap { model.snapshot($0).visibleWindows(showModels: model.showModels) }
    let widest = names.map { ($0.displayLabel as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    let base: CGFloat = L10n.current == "en" ? 40 : 30
    return min(64, max(0, (widest - base).rounded(.up)))
}
/// 사용 추이 창 높이 — 회사 카드가 셋이면 한 장만큼 더 높게(Windows 판과 같다)
func trendHeight(_ cards: Int) -> CGFloat { cards >= 3 ? 690 : 490 }
private struct TrendScreen: View {
    @ObservedObject var data: TrendModel
    @ObservedObject var model: UsageModel
    private func tab(_ label: String, month: Bool) -> some View {
        Button { data.month = month } label: {
            Text(label).font(.system(size: 12, weight: .medium)).padding(.horizontal, 12).padding(.vertical, 4)
                .background(.white.opacity(data.month == month ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(data.month == month ? .isSelected : [])
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 0) {
                tab(T("이번 주"), month: false)
                tab(T("지난 4주"), month: true)
            }.padding(2).background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
            ForEach(model.order.filter { $0 != .sessions && model.shows($0) }, id: \.rawValue) { pane in
                if let r = data.results[pane.rawValue] {
                    Divider()
                    TrendCard(pane: pane, result: r, now: data.now, month: data.month)
                }
            }
            Spacer(minLength: 0)
        }.padding(18).frame(maxWidth:.infinity, maxHeight:.infinity, alignment:.topLeading)
            .background(Color(red:0.137, green:0.137, blue:0.149)).environment(\.colorScheme, .dark)
    }
}

private struct TrendCard: View {
    let pane: Pane, result: TrendResult, now: Int64, month: Bool
    var tint: Color { pane.tint }
    func date(_ key: String) -> Date {
        let f = DateFormatter(); f.locale = Locale(identifier:"en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.date(from:key) ?? instant(now)
    }
    var summary: String {
        if month {
            guard let average = result.average else { return "" }
            return T("최근 {0}일 하루 평균 {1}%", result.averageDays, roundedPercent(average))
        }
        guard let w = result.week else { return "" }
        return T("{0}% 씀 · ↺ {1}", roundedPercent(w.used), formatter("M/d(E) HH:mm").string(from: instant(w.resetMs)))
    }
    var footer: String {
        if month {
            guard let b = result.best, let used = b.used else { return "" }
            return T("가장 많이 쓴 날 {0} {1}%", formatter("M/d(E)").string(from: date(b.date)), roundedPercent(used))
        }
        guard let w = result.week else { return T("아직 이번 주 기록이 없습니다") }
        guard let end = w.endMs, let projected = w.endUsed else { return "" }
        if end < w.resetMs {
            return T("이 속도면 {0} {1}시쯤 다 씁니다 — 초기화 {2}시간 전", formatter("M/d(E)").string(from: instant(end)),
                     formatter("H").string(from: instant(end)), roundedPercent(Double(w.resetMs-end)/3600000))
        }
        return T("이 속도면 초기화 때 약 {0}% 씁니다 — 넉넉합니다", roundedPercent(projected))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Circle().fill(tint).frame(width:8,height:8)
                Text(pane.title).fontWeight(.semibold)
                Text(month ? T("하루에 쓴 주간 한도") : T("주간 한도")).foregroundStyle(.secondary)
                Spacer()
                Text(summary).monospacedDigit().foregroundStyle(.secondary)
            }.font(.system(size:13))
            Canvas { ctx, size in draw(ctx, size) }.frame(height:125)
            Text(footer).font(.system(size:12))
                .foregroundStyle(!month && (result.week?.endMs ?? .max) < (result.week?.resetMs ?? 0) ? Color.orange : Color.secondary)
        }
    }
    func draw(_ ctx: GraphicsContext, _ size: CGSize) {
        let left = 36.0, right = size.width-8, top = 13.0, bottom = size.height-20
        let grid = Color.white.opacity(0.13)
        func line(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: Double = 1, _ dash: [CGFloat] = []) {
            var p = Path(); p.move(to:a); p.addLine(to:b)
            ctx.stroke(p, with:.color(color), style:StrokeStyle(lineWidth:width,dash:dash))
        }
        func label(_ s: String, _ x: Double, _ y: Double, _ anchor: UnitPoint = .center) {
            ctx.draw(Text(verbatim:s).font(.system(size:10)).foregroundColor(.secondary), at:CGPoint(x:x,y:y),anchor:anchor)
        }
        let scale = month ? max(60,ceil((result.days.compactMap(\.used).max() ?? 0)/30)*30) : 100
        func y(_ v: Double) -> Double { bottom - (bottom-top)*v/scale }
        for v in stride(from:0.0, through:scale, by:month ? 30 : 50) {
            line(CGPoint(x:left,y:y(v)),CGPoint(x:right,y:y(v)),grid)
            label("\(Int(v))%",left-5,y(v),.trailing)
        }
        if month {
            let cw = (right-left)/28
            let missing = result.days.prefix { $0.used == nil }.count
            if missing > 0 {
                ctx.fill(Path(CGRect(x:left,y:top,width:Double(missing)*cw,height:bottom-top)),with:.color(.white.opacity(0.04)))
                label(T("기록 없음"),left+Double(missing)*cw/2,y(scale/2))
            }
            for (i,d) in result.days.enumerated() {
                let x = left + Double(i)*cw, day = date(d.date)
                if Calendar.current.component(.weekday, from:day) == 2 { label(formatter("M/d").string(from:day),x+cw/2,bottom+11) }
                if d.reset { line(CGPoint(x:x,y:top),CGPoint(x:x,y:bottom),.secondary,1,[2,3]); label("↺",x+4,top-5) }
                if let u = d.used, u > 0 {
                    ctx.fill(Path(roundedRect: CGRect(x:x+2,y:y(u),width:max(1,cw-4),height:bottom-y(u)),cornerRadius:2),
                             with:.color(tint.opacity(d.rough ? 0.35 : 0.9)))
                    if d.date == result.best?.date { label("\(roundedPercent(u))%",x+cw/2,y(u)-7) }
                }
            }
            return
        }
        guard let w = result.week else { return }
        func pt(_ t: Int64, _ v: Double) -> CGPoint { CGPoint(x:left+(right-left)*Double(t-w.startMs)/Double(weekMs),y:y(v)) }
        let cal = Calendar.current
        var d = cal.startOfDay(for: instant(w.startMs))
        while let next = cal.date(byAdding:.day,value:1,to:d), millis(next) < w.resetMs {
            d = next; let t = millis(d)
            line(pt(t,0),pt(t,100),grid)
            let middle = t + dayMs/2
            if middle < w.resetMs { label(formatter("E").string(from:d),pt(middle,0).x,bottom+11) }
        }
        line(pt(w.startMs,0),pt(w.resetMs,100),.secondary,1,[3,4])
        if let end = w.endMs, let u = w.endUsed {
            let tip = pt(end,u)
            line(pt(now,w.used),tip,tint.opacity(0.5),1.5,[2,3])
            if end < w.resetMs { ctx.fill(Path(ellipseIn:CGRect(x:tip.x-3,y:tip.y-3,width:6,height:6)),with:.color(.orange)) }
        }
        guard let first = w.points.first else { return }
        var path = Path(); path.move(to:pt(first.atMs,first.used))
        var last = first.used
        for p in w.points.dropFirst() { path.addLine(to:pt(p.atMs,last)); path.addLine(to:pt(p.atMs,p.used)); last = p.used }
        let current = pt(now,w.used)
        path.addLine(to:current)
        var area = path; area.addLine(to:pt(now,0)); area.addLine(to:pt(first.atMs,0)); area.closeSubpath()
        ctx.fill(area,with:.color(tint.opacity(0.16))); ctx.stroke(path,with:.color(tint),lineWidth:2)
        ctx.fill(Path(ellipseIn:CGRect(x:current.x-3,y:current.y-3,width:6,height:6)),with:.color(tint))
        label(T("지금"),min(current.x+6,right-24),current.y-7,.leading)
    }
}
@MainActor private func trendPNG(_ result: [String:TrendResult], now: Int64, month: Bool, path: String) throws {
    _ = NSApplication.shared
    let data = TrendModel(); data.results = result; data.now = now; data.month = month
    let model = UsageModel()
    let content = TrendScreen(data:data,model:model).frame(width:630,height:trendHeight(Pane.providers.filter { model.shows($0) }.count))
    let renderer = ImageRenderer(content:content); renderer.scale = 2
    guard let cg = renderer.cgImage, let png = NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])
    else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to:URL(fileURLWithPath:path))
}
