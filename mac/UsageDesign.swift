import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

// Presentation options are independent of the existing limit collectors.
enum Design {
  static let defaults = UserDefaults.standard
  // These names and the short menu labels stay in English in every locale.
  static let menus = ["Numbers", "Capsules", "Rings", "Underline", "Vertical", "Compact"]
  static let gauges = ["Slim", "Segmented", "Outlined", "Stacked"]
  static var allLimits: Bool {
    defaults.object(forKey: "menuAllLimits") as? Bool
      ?? (defaults.integer(forKey: "menuStyle") == 6)
  }
  static var bars: [String] {
    [
      T("둥근 선"), T("10칸 블록"), T("20칸 눈금"), T("위치 표시점"), T("배터리"), T("점선"), T("사선 패턴"), T("기준선"),
    ]
  }
  static var menu: Int {
    let style = defaults.object(forKey: "menuStyle") as? Int ?? 1
    return style == 6 ? 2 : (menus.indices.contains(style) ? style : 1)
  }
  static var vertical: Int { defaults.object(forKey: "verticalStyle") as? Int ?? 1 }
  static var bar: Int { defaults.object(forKey: "widgetBar") as? Int ?? 3 }
  static var dock: Bool { defaults.bool(forKey: "showInDock") }
  static var warn: Bool { defaults.object(forKey: "flagLow") as? Bool ?? true }
  static func hidden(_ p: Pane) -> Bool { defaults.bool(forKey: "hideMenu." + p.rawValue) }
  static func pin(_ p: Pane) -> String { defaults.string(forKey: "pin." + p.rawValue) ?? "" }
  static func services(_ model: UsageModel) -> [Pane] {
    let active = model.order.filter { $0 != .sessions && model.shows($0) }
    let visible = active.filter { !hidden($0) }
    return visible.isEmpty ? Array(active.prefix(1)) : visible
  }
  static func select(_ windows: [LimitWindow], pin: String, now: Date) -> LimitWindow? {
    windows.first { $0.designKey == pin }
      ?? windows.min {
        let a = $0.leftPercent(now: now)
        let b = $1.leftPercent(now: now)
        if a != b { return a < b }
        return ($0.resetsAt ?? .distantFuture) < ($1.resetsAt ?? .distantFuture)
      }
  }
  static let openAI: NSImage? = {
    let image = Bundle.main.url(forResource: "OpenAI", withExtension: "png").flatMap(
      NSImage.init(contentsOf:))
    image?.isTemplate = true
    return image
  }()
}

extension LimitWindow {
  var designKey: String { "\(minutes):\(name ?? "")" }
  var menuLabel: String {
    let period: String
    switch minutes {
    case 300: period = "5h"
    case 10080: period = "7d"
    case let n where n > 0 && n % 1440 == 0: period = "\(n / 1440)d"
    case let n where n > 0 && n % 60 == 0: period = "\(n / 60)h"
    default: period = minutes > 0 ? "\(minutes)m" : "Limit"
    }
    if let name {
      if qualify {
        return (name == GeminiQuota.otherModels ? "C+G" : String(name.prefix(6))) + " " + period
      }
      return String(name.prefix(9))
    }
    return period
  }
  var shortName: String {
    if L10n.current == "en" { return menuLabel }
    return qualify ? "C+G " + windowLabel(minutes: minutes) : (name ?? label)
  }
  var displayLabel: String {
    if L10n.current != "en" {
      return (name != nil && !qualify && minutes == 10080) ? label + " " + T("주간") : label
    }
    if qualify && name != nil { return minutes == 300 ? "Claude + GPT 5h" : "Claude + GPT 7d" }
    if let name { return minutes == 10080 ? name + " weekly" : label }
    return minutes == 300 ? "5-hour" : label
  }
}

struct ProviderMark: View {
  var pane: Pane
  var size: CGFloat = 16
  var body: some View {
    Group {
      switch pane {
      case .claude: Text("✳").foregroundStyle(Color(red: 1, green: 0.58, blue: 0.41))
      case .codex:
        if let logo = Design.openAI {
          Image(nsImage: logo).resizable().renderingMode(.template).scaledToFit()
        } else {
          Image(systemName: "command")
        }
      case .gemini: Text("✦").foregroundStyle(Color(red: 0.68, green: 0.54, blue: 1))
      case .sessions: Image(systemName: "list.bullet")
      }
    }
    .font(.system(size: size, weight: .semibold))
    .frame(width: size, height: size)
    .accessibilityLabel(pane.title)
  }
}

struct QuotaBar: View {
  let value: Double
  let tint: Color
  let style: Int
  var scale: CGFloat = 1
  var body: some View {
    Canvas { c, size in
      let w = size.width
      let h = size.height
      let x = min(w, max(0, w * value))
      let base = Color.primary.opacity(0.17)
      func rect(
        _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat,
        _ color: Color
      ) {
        guard width > 0, height > 0 else { return }
        c.fill(
          Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius),
          with: .color(color))
      }
      if [1, 2, 5].contains(style) {
        let count = style == 2 ? 20 : 10
        let step = w / CGFloat(count)
        let width = style == 5 ? min(h, step * 0.84) : step * 0.78
        for n in 0..<count {
          let a = CGFloat(n) * step
          let p = a + (step - width) / 2
          let radius = style == 5 ? width / 2 : scale
          let height = style == 5 ? width : h
          rect(p, (h - height) / 2, width, height, radius, base)
          rect(p, (h - height) / 2, min(width, (x - a) * width / step), height, radius, tint)
        }
      } else if style == 4 {
        let border = CGRect(x: scale, y: scale, width: max(0, w - 5 * scale), height: h - 2 * scale)
        c.stroke(
          Path(roundedRect: border, cornerRadius: 2 * scale), with: .color(tint), lineWidth: scale)
        rect(w - 2 * scale, h / 3, 2 * scale, h / 3, scale, tint)
        rect(3 * scale, 3 * scale, (w - 9 * scale) * value, h - 6 * scale, scale, tint)
      } else {
        let height = (style == 3 ? 3.5 : style == 6 ? 8 : 5) * scale
        let y = (h - height) / 2
        rect(0, y, w, height, height / 2, base)
        rect(0, y, x, height, height / 2, tint)
        if style == 3 && x > 0 {
          let d = h * 0.84
          rect(min(w - d, max(0, x - d / 2)), (h - d) / 2, d, d, d / 2, tint)
        } else if style == 6 {
          c.clip(
            to: Path(
              roundedRect: CGRect(x: 0, y: y, width: x, height: height), cornerRadius: height / 2))
          for i in stride(from: CGFloat(0), to: x, by: 5 * scale) {
            var path = Path()
            path.move(to: CGPoint(x: i, y: y + height))
            path.addLine(to: CGPoint(x: i + height / 2, y: y))
            c.stroke(path, with: .color(.black.opacity(0.28)), lineWidth: 2 * scale)
          }
        } else if style == 7 {
          for a in [0.2, 0.5] { rect(w * a, scale, scale, h - 2 * scale, 0, .primary) }
        }
      }
    }.frame(height: 12 * scale)
  }
}

struct Readout: Equatable {
  let pane: Pane
  let label: String
  let value: Int?
  let warning: Bool
  let tip: String

  static func live(_ model: UsageModel) -> [Readout] {
    Design.services(model).flatMap { pane -> [Readout] in
      let snap = model.snapshot(pane)
      let all = snap.visibleWindows(showModels: model.showModels)
      let selected = Design.select(all, pin: Design.pin(pane), now: model.now)
      let windows = Design.allLimits ? all : [selected].compactMap { $0 }
      if windows.isEmpty {
        return [
          Readout(
            pane: pane, label: "", value: nil, warning: false,
            tip: pane.title + " · " + (snap.message ?? T("값 없음")))
        ]
      }
      return windows.map { w in
        let remaining = w.leftPercent(now: model.now)
        let lows = all.filter {
          $0.designKey != w.designKey && $0.leftPercent(now: model.now) <= 10
        }
        let dot = Design.warn && !Design.allLimits && !lows.isEmpty
        var tip =
          pane.title + " · "
          + T("{0} {1}% 남음 · 초기화 {2}", w.displayLabel, remaining, w.resetsAt.map(fullTime) ?? "—")
        if dot {
          tip +=
            "\n" + T("잔량 부족 항목") + " · "
            + lows.map { "\($0.displayLabel) \($0.leftPercent(now:model.now))%" }.joined(
              separator: ", ")
        }
        return Readout(pane: pane, label: w.menuLabel, value: remaining, warning: dot, tip: tip)
      }
    }
  }
}

struct MenuCell: View {
  let item: Readout
  let style: Int
  let vertical: Int
  var scale: CGFloat = 1
  var dark = true
  private var color: Color {
    guard let v = item.value else { return .gray }
    if dark { return statusColor(v) }
    return v < 20
      ? Color(red: 0.77, green: 0.1, blue: 0.17)
      : v < 50 ? Color(red: 0.56, green: 0.31, blue: 0) : statusColor(v, light: true)
  }
  var repeated = false
  var showPeriod = false
  private var percentage: some View {
    Text(item.value.map { "\($0)%" } ?? "—")
      .font(.system(size: 11.5 * scale, weight: .semibold).monospacedDigit())
      .foregroundStyle(
        (item.value ?? 100) < 20 || style == 0 || style == 1 || style == 5 ? color : Color.primary
      )
      .fixedSize()  // 「100%」가 칸보다 넓으면 「10…」로 줄이지 말고 칸을 넓힌다
      .frame(minWidth: (style == 5 ? 32 : 35) * scale, alignment: style == 5 ? .center : .trailing)
  }
  private var meter: some View {
    let h = 17 * scale
    let v = CGFloat(item.value ?? 0)
    let fill = v == 0 ? 0 : max(scale * 2, h * v / 100)
    return ZStack(alignment: .bottom) {
      RoundedRectangle(cornerRadius: 2 * scale).fill(Color.primary.opacity(0.21))
      RoundedRectangle(cornerRadius: scale).fill(color).frame(height: fill)
    }
    .frame(width: (vertical == 0 ? 4 : vertical == 1 ? 9 : 6) * scale, height: h)
    .overlay {
      if vertical == 2 {
        RoundedRectangle(cornerRadius: 2 * scale).stroke(color, lineWidth: scale).padding(-scale)
      }
    }
    .mask {
      if vertical == 1 {
        VStack(spacing: scale) { ForEach(0..<5, id: \.self) { _ in Rectangle() } }
      } else {
        Rectangle().padding(-2 * scale)
      }
    }
  }
  private var mark: some View {
    let ring = style == 2
    return ProviderMark(pane: item.pane, size: (ring ? 11 : 15) * scale)
      .frame(width: 18 * scale, height: 18 * scale)
      .background {
        if ring {
          Circle().stroke(Color.primary.opacity(0.17), lineWidth: 1.7 * scale)
          Circle().trim(from: 0, to: CGFloat(item.value ?? 0) / 100)
            .stroke(color, style: StrokeStyle(lineWidth: 1.7 * scale, lineCap: .round))
            .rotationEffect(.degrees(-90))
        }
      }
  }
  var body: some View {
    let stacked = style == 4 && vertical == 3
    let progress = CGFloat(item.value ?? 0) / 100
    let label = Text(item.label).font(
      .system(size: (stacked ? 8.5 : 10.5) * scale, weight: .medium)
    )
    .foregroundStyle(Color.primary.opacity(0.75)).lineLimit(1)
    return HStack(spacing: 4 * scale) {
      if !repeated { mark }
      if stacked {
        VStack(alignment: .trailing, spacing: -1) {
          label
          percentage
        }
      } else {
        if (style != 5 || showPeriod) && !item.label.isEmpty {
          label.frame(minWidth: 14 * scale, alignment: .leading)
        }
        percentage
      }
      if style == 4 { meter }
    }
    .padding(.horizontal, (style == 1 ? 6 : 2) * scale)
    .frame(height: (stacked ? 21 : 20) * scale)
    .background { if style == 1 { Capsule().fill(Color.primary.opacity(0.12)) } }
    .overlay(alignment: .bottomTrailing) {
      if style == 3 {
        Capsule().fill(Color.primary.opacity(0.17)).frame(width: 35 * scale, height: 2 * scale)
          .overlay(alignment: .leading) {
            Capsule().fill(color).frame(width: 35 * scale * progress, height: 2 * scale)
          }
      }
    }
    .overlay(alignment: .topTrailing) {
      if item.warning {
        Circle().fill(.orange).frame(width: 5 * scale, height: 5 * scale).offset(x: 1, y: -1)
      }
    }
    .fixedSize()
    .accessibilityLabel(item.tip)
  }
}

// Keep the preview and the native status item on the same layout.
struct ServiceReadout: View {
  let items: [Readout]
  let style: Int
  let vertical: Int
  let scale: CGFloat
  let dark: Bool
  static func groups(_ items: [Readout]) -> [[Readout]] {
    var groups = [[Readout]]()
    for item in items {
      if groups.last?.first?.pane == item.pane {
        groups[groups.count - 1].append(item)
      } else {
        groups.append([item])
      }
    }
    return groups
  }
  var body: some View {
    HStack(spacing: 9 * scale) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        MenuCell(
          item: item, style: style, vertical: vertical, scale: scale, dark: dark,
          repeated: index > 0 && style != 2, showPeriod: items.count > 1)
      }
    }.fixedSize()
  }
}

struct GaugeDrawing {
  let image: NSImage
  let hits: [(CGFloat, CGFloat, String)]
  @MainActor static func make(
    readouts: [Readout], waiting: Int, size: Int, height: CGFloat, dark: Bool, iconOnly: Bool
  ) -> GaugeDrawing {
    let s = CGFloat(size) / 100 * min(1, height / 23)
    var images: [(CGFloat, NSImage)] = []
    var hits: [(CGFloat, CGFloat, String)] = []
    var x: CGFloat = 1
    func append<V: View>(_ view: V, _ tip: String) {
      let renderer = ImageRenderer(
        content: view.fixedSize().padding(2)
          .environment(\.colorScheme, dark ? .dark : .light))
      renderer.scale = 3
      guard let image = renderer.nsImage else { return }
      images.append((x, image))
      hits.append((x, image.size.width, tip))
      x += image.size.width + 2 * s
    }
    if iconOnly {
      append(
        Image(systemName: "chart.bar.fill").font(.system(size: 15 * s))
          .overlay(alignment: .topTrailing) {
            if waiting > 0 { Circle().fill(.orange).frame(width: 5, height: 5) }
          }, T("AI 사용량"))
    } else {
      if waiting > 0 {
        append(
          Text("! \(waiting)").font(.system(size: 11 * s, weight: .bold)).foregroundStyle(.orange),
          T("입력 필요"))
      }
      for group in ServiceReadout.groups(readouts) {
        append(
          ServiceReadout(
            items: group, style: Design.menu, vertical: Design.vertical, scale: s, dark: dark),
          group.map(\.tip).joined(separator: "\n"))
        x += 3 * s
      }
    }
    let result = NSImage(size: NSSize(width: ceil(x), height: height), flipped: false) { _ in
      for (left, img) in images {
        img.draw(
          at: NSPoint(x: left, y: (height - img.size.height) / 2), from: .zero,
          operation: .sourceOver, fraction: 1)
      }
      return true
    }
    return GaugeDrawing(image: result, hits: hits)
  }
}

enum SettingsTheme: String, CaseIterable {
  case system, light, dark

  static let key = "settingsTheme"
  static var current: SettingsTheme {
    get { SettingsTheme(rawValue: Design.defaults.string(forKey: key) ?? "") ?? .system }
    set { Design.defaults.set(newValue.rawValue, forKey: key) }
  }

  var label: String {
    switch self {
    case .system: return T("시스템 설정 따르기")
    case .light: return T("라이트 모드")
    case .dark: return T("다크 모드")
    }
  }

  var appearance: NSAppearance? {
    switch self {
    case .system: return nil  // Inherit the app appearance, including live macOS changes.
    case .light: return NSAppearance(named: .aqua)
    case .dark: return NSAppearance(named: .darkAqua)
    }
  }
}

enum PreferenceAction {
  case theme(SettingsTheme)
  case mode(Int)
  case dock(Bool)
  case style(String, Int)
  case pin(Pane, String)
  case showMenu(Pane, Bool)
  case warn(Bool)
  case allLimits(Bool)
  case visibility(Pane)
  case fold(Pane)
  case foldAll(Bool)
  case order([Pane])
  case models
  case setting(PetSetting, Int)
  case previewGlass(Bool)
  case size(Int)
  case reset, alerts, modelAlerts, login, cli
  case language(String)
  case connect, update, refresh, trends, quit, resetDesign
}

final class SettingsState: ObservableObject {
  @Published var page = 0
  @Published var revision = 0
  var apply: (PreferenceAction) -> Void = { _ in }
  var diagnostics: () -> String = { "" }
}

/// 설정 창. 왼쪽 메뉴 + 오른쪽 묶음 상자, 바뀐 값은 바로 적용한다
struct UsagePreferences: View {
  @ObservedObject var model: UsageModel
  @ObservedObject var state: SettingsState
  @State private var example = 0
  private let highlight = Color.gray
  // 시스템 바탕색은 빌드한 SDK 에 따라 다르게 나온다. 늘 같은 색이 되도록 값을 직접 쓴다
  private static let frameColor = shade(dark: 0x32, light: 0xEC)
  private static let contentColor = shade(dark: 0x28, light: 0xF5)
  private static func shade(dark: Int, light: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        let level = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat(level) / 255, green: CGFloat(level) / 255, blue: CGFloat(level) / 255, alpha: 1)
      })
  }
  private var themePicker: some View {
    Picker(
      T("설정창 모양"),
      selection: Binding(get: { SettingsTheme.current }, set: { send(.theme($0)) })
    ) {
      ForEach(SettingsTheme.allCases, id: \.self) { theme in
        Text(theme.label).tag(theme)
      }
    }.pickerStyle(.segmented)
  }
  private var pages: [String] {
    [
      T("일반"), T("메뉴 막대"), T("모양"), T("표시 항목 및 순서"), T("크기 및 투명도"), T("알림"),
      T("사용 추이"), T("연결 관리"), T("세로 막대 디자인"),
    ]
  }
  private let icons = [
    "gearshape", "menubar.rectangle", "slider.horizontal.3", "list.bullet",
    "arrow.up.left.and.arrow.down.right", "bell", "chart.xyaxis.line", "link", "chart.bar",
  ]
  private var active: [Pane] { model.order.filter { $0 != .sessions && model.shows($0) } }
  private func send(_ action: PreferenceAction) { state.apply(action) }
  private func option(_ title: String, _ detail: String, _ value: Bool, _ action: PreferenceAction)
    -> some View
  {
    Toggle(isOn: Binding(get: { value }, set: { _ in send(action) })) {
      Text(title)
      if !detail.isEmpty { Text(detail) }
    }
  }
  private func card<V: View>(
    _ selected: Bool, _ action: @escaping () -> Void, @ViewBuilder content: () -> V
  ) -> some View {
    Button(action: action) {
      content().frame(maxWidth: .infinity).padding(8)
        .background(
          RoundedRectangle(cornerRadius: 10).fill(
            selected ? highlight.opacity(0.18) : Color.primary.opacity(0.018))
        )
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(
            selected ? highlight : Color.secondary.opacity(0.26), lineWidth: selected ? 1.5 : 1)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  private func sample(_ i: Int, _ v: Int) -> Readout {
    Readout(
      pane: Pane.providers[i], label: i == 1 ? "7d" : "5h", value: v, warning: false, tip: ""
    )
  }
  private func strip(style: Int, vertical: Int, live: Bool = true) -> some View {
    let list =
      live
      ? Readout.live(model)
      : [[8, 36, 86], [0, 10, 100], [64, 72, 24]][example].enumerated().map {
        sample($0.offset, $0.element)
      }
    let groups = ServiceReadout.groups(list)
    let factor = CGFloat(Display.size) / 100
    let cells = HStack(spacing: 10 * factor) {
      ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
        if index > 0 { Rectangle().fill(.white.opacity(0.18)).frame(width: 1, height: 13 * factor) }
        ServiceReadout(items: group, style: style, vertical: vertical, scale: factor, dark: true)
      }
    }.fixedSize().padding(.horizontal, 10)
    return ViewThatFits(in: .horizontal) {
      cells
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
          let row = ServiceReadout(items: group, style: style, vertical: vertical, scale: factor, dark: true)
          ViewThatFits(in: .horizontal) {
            row
            ScrollView(.horizontal) { row }.fixedSize(horizontal: false, vertical: true)
          }
        }
      }.padding(12)
    }.environment(\.colorScheme, .dark).foregroundStyle(.white)
      .frame(maxWidth: .infinity, minHeight: 52)
      .background(
        Color(red: 0.105, green: 0.13, blue: 0.19), in: RoundedRectangle(cornerRadius: 10))
  }

  private var allLimitsToggle: some View {
    Toggle("All gauges", isOn: Binding(get: { Design.allLimits }, set: { send(.allLimits($0)) }))
  }
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 5) {
        Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(
          width: 54, height: 54)
        Text(T("AI 사용량")).font(.headline)
        Text(Updater.current).font(.caption).foregroundStyle(.secondary).padding(.bottom, 14)
        ForEach(pages.indices, id: \.self) { index in
          Button {
            state.page = index
          } label: {
            HStack {
              Image(systemName: icons[index]).frame(width: 21)
              Text(pages[index]).lineLimit(1).minimumScaleFactor(0.7)
              Spacer(minLength: 0)
            }.padding(9).background(
              state.page == index ? highlight.opacity(0.25) : .clear,
              in: RoundedRectangle(cornerRadius: 8)
            ).contentShape(Rectangle())
          }.buttonStyle(.plain).accessibilityAddTraits(state.page == index ? .isSelected : [])
        }
        Spacer(minLength: 0)
      }.padding(15).frame(width: 176).background(.bar)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(pages[state.page]).font(.title2.bold())
          Spacer()
          Text(T("변경 즉시 적용")).font(.caption).foregroundStyle(.secondary)
        }.padding(20)
        Form {
          switch state.page {
          case 0: general
          case 1: menu
          case 2: appearance
          case 3: layout
          case 4: sizing
          case 5: notifications
          case 6: trends
          case 7: connections
          default: vertical
          }
        }.formStyle(.grouped).scrollContentBackground(.hidden).background(Self.contentColor).id(state.page)
        Divider()
        HStack {
          Spacer()
          Button(T("닫기")) { NSApp.keyWindow?.performClose(nil) }
        }.padding(14)
      }
    }.frame(minWidth: 680, idealWidth: 740, minHeight: 510, idealHeight: 540)
      .background(Self.frameColor)
      .environment(\.locale, L10n.locale)
  }

  @ViewBuilder private var general: some View {
    Section {
      Picker(
        T("표시 방식"), selection: Binding(get: { Display.mode }, set: { send(.mode($0)) })
      ) {
        Text(T("메뉴 막대")).tag(1)
        Text(T("떠 있는 창")).tag(0)
        Text(T("상태 아이콘만 표시")).tag(2)
      }.pickerStyle(.segmented)
    } footer: {
      Text(
        [
          T("위젯을 다른 창 위에 계속 표시합니다."),
          T("선택한 한도를 표시합니다. 누르면 세부 정보가 열립니다."),
          T("메뉴 막대에 아이콘 하나만 남기고 계속 확인합니다."),
        ][Display.mode])
    }
    Section {
      themePicker
      Picker(T("언어"), selection: Binding(get: { L10n.choice }, set: { send(.language($0)) })) {
        Text(T("시스템 언어 사용")).tag("auto")
        ForEach(L10n.codes, id: \.self) { code in
          Text(L10n.nativeNames[code] ?? code).tag(code)
        }
      }
    } footer: {
      Text(T("언어를 선택하면 설정창, 위젯, 메뉴, 알림에 바로 적용됩니다."))
    }
    Section {
      option(
        T("Dock에 표시"), T("Dock 아이콘을 숨겨도 사용량 확인은 계속됩니다."), Design.dock,
        .dock(!Design.dock))
      option(
        T("로그인할 때 자동으로 열기"), T("마지막으로 선택한 표시 방식으로 시작합니다."),
        SMAppService.mainApp.status == .enabled, .login)
    }
    Button(T("AI 사용량 종료")) { send(.quit) }
  }
  @ViewBuilder private var menu: some View {
    Section {
      strip(style: Design.menu, vertical: Design.vertical)
      allLimitsToggle
    } footer: {
      Text(T("서비스마다 한도 하나를 고정하거나 잔량이 가장 적은 한도를 자동으로 표시합니다."))
    }
    Section {
      ForEach(active, id: \.self) { pane in providerPicker(pane) }
    }
    Section {
      option(
        T("다른 한도의 잔량 부족 표시"), T("다른 한도가 10% 이하로 남으면 주황색 점이 나타납니다."),
        Design.warn, .warn(!Design.warn))
    } footer: {
      Text(
        T("고정한 한도를 확인할 수 없으면 잔량이 가장 적은 한도를 대신 표시합니다. 전체 게이지를 선택하면 모든 기간을 표시합니다."))
    }
  }
  private func providerPicker(_ p: Pane) -> some View {
    let list = model.snapshot(p).visibleWindows(showModels: model.showModels)
    let visible = Design.services(model)
    let on = visible.contains(p)
    let pin = Design.pin(p)
    return VStack(alignment: .leading, spacing: 5) {
      HStack {
        Toggle(p.title, isOn: Binding(get: { on }, set: { send(.showMenu(p, $0)) })).toggleStyle(
          .switch
        ).labelsHidden()
          .disabled(on && visible.count == 1)
        ProviderMark(pane: p)
        Text(p.title)
        Spacer()
        Picker(T("한도"), selection: Binding(get: { pin }, set: { send(.pin(p, $0)) })) {
          Text(T("최소 잔량 자동 선택")).tag("")
          if !pin.isEmpty && !list.contains(where: { $0.designKey == pin }) {
            Text(T("고정한 한도 확인 불가")).tag(pin)
          }
          ForEach(list) { w in
            Text("\(w.displayLabel) · \(w.leftPercent(now:model.now))%").tag(w.designKey)
          }
        }.fixedSize().labelsHidden().disabled(!on || Design.allLimits)
      }
      Group {
      if Design.allLimits && on && !list.isEmpty {
        Text(list.map(\.menuLabel).joined(separator: " · ")).foregroundStyle(.secondary)
      } else if let selected = Design.select(list, pin: pin, now: model.now), on {
        Text(selected.displayLabel + " · " + T("{0}% 남음", selected.leftPercent(now: model.now)))
          .foregroundStyle(.secondary)
      } else {
        Text(on ? T("사용량을 불러오는 중") : T("메뉴 막대에서 숨김")).foregroundStyle(.secondary)
      }
      }.font(.caption)
    }
  }
  @ViewBuilder private var appearance: some View {
    Section(T("위젯 잔량 막대")) {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4)) {
        ForEach(Design.bars.indices, id: \.self) { i in
          card(Design.bar == i, { send(.style("widgetBar", i)) }) {
            VStack {
              QuotaBar(value: 0.64, tint: highlight, style: i)
              Text(Design.bars[i]).font(.callout).lineLimit(1).minimumScaleFactor(0.8)
            }
          }
        }
      }
    }
    Section(T("메뉴 막대 모양")) {
      Picker(
        T("메뉴 막대 모양"),
        selection: Binding(get: { Design.menu }, set: { send(.style("menuStyle", $0)) })
      ) {
        ForEach(Design.menus.indices, id: \.self) { i in
          Text(Design.menus[i]).tag(i)
        }
      }.labelsHidden().pickerStyle(.segmented)
      strip(style: Design.menu, vertical: Design.vertical)
      allLimitsToggle
      HStack {
        Text("Live preview").foregroundStyle(.secondary)
        Spacer()
        Button("Vertical options →") { state.page = 8 }.buttonStyle(.link)
      }
    }
    Section { themePicker }
    Button(T("모양 초기화")) { send(.resetDesign) }
  }
  @ViewBuilder private var vertical: some View {
    Section {
      Picker(
        "Style",
        selection: Binding(get: { Design.vertical }, set: { send(.style("verticalStyle", $0)) })
      ) {
        ForEach(Design.gauges.indices, id: \.self) { i in Text(Design.gauges[i]).tag(i) }
      }.pickerStyle(.segmented).labelsHidden()
      strip(style: 4, vertical: Design.vertical)
    } footer: {
      Text("Choose a meter style and compare it at different levels.")
    }
    Section("Examples") {
      Picker("Example", selection: $example) {
        Text("Low").tag(0)
        Text("Empty & full").tag(1)
        Text("Typical").tag(2)
      }.pickerStyle(.segmented).labelsHidden()
      strip(style: 4, vertical: Design.vertical, live: false)
    }
    Button("Apply Vertical") { send(.style("menuStyle", 4)) }.disabled(Design.menu == 4)
  }

  private func move(_ pane: Pane, _ destination: Int) {
    var order = model.order
    guard let old = order.firstIndex(of: pane), order.indices.contains(destination) else { return }
    order.remove(at: old)
    order.insert(pane, at: destination)
    send(.order(order))
  }
  private func orderRow(_ pane: Pane, _ index: Int) -> some View {
    let on = model.shows(pane)
    let folded: [Pane: Bool] = [
      .sessions: model.foldSessions, .claude: model.foldClaude, .codex: model.foldCodex,
      .gemini: model.foldGemini,
    ]
    return HStack {
      Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
      ProviderMark(pane: pane)
      Text(pane.title)
      Spacer()
      Button(folded[pane] == true ? T("펼치기") : T("접기")) { send(.fold(pane)) }.disabled(!on)
      Button {
        move(pane, index - 1)
      } label: {
        Image(systemName: "chevron.up")
      }.disabled(index == 0)
      Button {
        move(pane, index + 1)
      } label: {
        Image(systemName: "chevron.down")
      }.disabled(index == 3)
      Toggle(pane.title, isOn: Binding(get: { on }, set: { _ in send(.visibility(pane)) }))
        .labelsHidden().toggleStyle(.switch)
        .disabled(pane != .sessions && on && active.count == 1)
    }.contentShape(Rectangle()).draggable(pane.rawValue)
      .dropDestination(for: String.self) { values, _ in
        guard let id = values.first, let source = Pane(rawValue: id) else { return false }
        move(source, index)
        return true
      }
  }
  @ViewBuilder private var layout: some View {
    Section {
      strip(style: Design.menu, vertical: Design.vertical)
    } footer: {
      Text(T("항목을 끌거나 화살표로 이동하세요. 위젯과 메뉴 막대에 같은 순서로 표시됩니다."))
    }
    Section(T("위젯 표시 항목")) {
      ForEach(Array(model.order.enumerated()), id: \.element) { index, pane in orderRow(pane, index) }
      HStack {
        Button(T("모두 펼치기")) { send(.foldAll(false)) }
        Button(T("모두 접기")) { send(.foldAll(true)) }
        Spacer()
        Button(T("기본 순서")) { send(.order(Pane.standard)) }
      }
    }
    Section {
      option(
        T("모델별 한도"), T("제공되는 경우 Fable과 Claude·GPT 공유 한도를 표시합니다."),
        model.showModels, .models)
    } footer: {
      Text(
        T("여기서 서비스를 끄면 사용량 조회와 알림도 중지됩니다. 메뉴 막대에서만 숨기려면 ‘메뉴 막대’에서 설정하세요."))
    }
  }
  private func steps(
    _ text: String, _ values: [Int], _ value: Int, _ action: @escaping (Int) -> Void
  ) -> some View {
    Picker(text, selection: Binding(get: { value }, set: action)) {
      ForEach(values, id: \.self) { i in Text("\(i)%").tag(i) }
    }
  }
  private func percent(_ text: String, _ setting: PetSetting, _ value: Int) -> some View {
    LabeledContent(text) {
      HStack {
        Slider(
          value: Binding(get: { Double(value) }, set: { send(.setting(setting, Int($0.rounded()))) }),
          in: 0...100
        ) { editing in send(.previewGlass(editing)) }
        .labelsHidden().accessibilityLabel(text).frame(width: 232)
        Text("\(value)%").monospacedDigit().frame(width: 42, alignment: .trailing)
      }
    }
  }
  @ViewBuilder private var sizing: some View {
    let look = model.appearance
    Section {
    VStack(spacing: 0) {
      strip(style: Design.menu, vertical: Design.vertical)
      VStack(alignment: .leading, spacing: look.length(9)) {
        Text(T("남은 한도")).bold()
        HStack {
          ProviderMark(pane: .claude)
          Text("Claude")
          Spacer()
          Text(T("5시간") + " · 64%")
        }
        QuotaBar(value: 0.64, tint: statusColor(64), style: Design.bar, scale: look.length(1))
        HStack {
          Text(T("주간"))
          QuotaBar(value: 0.36, tint: statusColor(36), style: Design.bar, scale: look.length(1))
          Text("36%")
        }
      }.font(.system(size: look.typeSize(13))).padding(look.length(15)).frame(
        width: look.length(330)
      )
      .background(
        GlassFill(transparency: look.background, tint: look.tint)
          .clipShape(RoundedRectangle(cornerRadius: 16))
      )
      .foregroundStyle(.white).environment(\.colorScheme, .dark).padding(14)
    }.background(
      LinearGradient(
        colors: [.indigo, .blue.opacity(0.7), .pink.opacity(0.55)], startPoint: .topLeading,
        endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 10))
    } footer: {
      Text(T("글자는 선명하게 유지하고 배경만 투명하게 조절합니다."))
    }
    Section(T("창 배경")) {
      percent(T("배경 투명도"), .background, look.background)
      percent(T("배경 블러"), .blur, look.blur)
      percent(T("글래시 효과"), .gloss, look.gloss)
      LabeledContent(PetSetting.tint.title) {
        GlassTintPicker(tint: look.tint, names: PetSetting.tint.labels, custom: T("직접 고르기")) { color in
          send(.previewGlass(true))
          send(.setting(.tint, color))
          send(.previewGlass(false))
        }
      }
    }
    Section(T("떠 있는 창")) {
      steps(T("창 크기"), PetSetting.window.values, look.window) { send(.setting(.window, $0)) }
      steps(T("글자 크기"), PetSetting.text.values, look.text) { send(.setting(.text, $0)) }
      Button(T("위치 초기화")) { send(.reset) }
    }
    Section(T("메뉴 막대")) {
      steps(T("메뉴 막대 크기"), [75, 100], Display.size) { send(.size($0)) }
    }
    Button(T("크기와 투명도 초기화")) {
      send(.setting(.window, 100))
      send(.setting(.text, 100))
      send(.setting(.background, PetAppearance().background))
      send(.setting(.blur, PetAppearance().blur))
      send(.setting(.gloss, PetAppearance().gloss))
      send(.setting(.tint, PetAppearance().tint))
      send(.size(100))
    }
  }
  @ViewBuilder private var notifications: some View {
    let enabled = Design.defaults.object(forKey: "limitAlerts") as? Bool ?? true
    Section {
      option(
        T("한도 알림"), T("한도가 10% 이하로 남거나 초기화되면 알립니다."), enabled,
        .alerts)
      option(
        T("모델별 한도 알림"), T("모델별 한도를 숨겨도 Fable과 Claude·GPT 공유 한도 알림을 받습니다."),
        Design.defaults.bool(forKey: Shown.modelAlertsKey), .modelAlerts
      ).disabled(!enabled)
    } footer: {
      Text(T("macOS에서 잔량 부족과 한도 초기화를 알립니다."))
    }
    Section {
      option(
        T("잔량 부족 표시"), T("고정한 항목 외에 잔량이 부족한 한도가 있으면 표시합니다."), Design.warn,
        .warn(!Design.warn))
    }
  }
  @ViewBuilder private var connections: some View {
    Section {
      HStack {
        Button(T("지금 새로고침")) { send(.refresh) }
        if ClaudeCodeLink.state() == .notConnected || ClaudeCodeLink.state() == .broken {
          Button(T("Claude Code 에 연결…")) { send(.connect) }
        }
      }
    } footer: {
      Text(T("이 컴퓨터에서 로그인한 CLI로 사용량을 확인합니다."))
    }
    Section {
      option(T("CLI 자동 업데이트"), T("Claude, Codex 및 Antigravity"), CLIUpdater.enabled, .cli)
      LabeledContent(T("AI 사용량") + " " + Updater.current) {
        Button(T("업데이트 확인…")) { send(.update) }
      }
    }
    Section(T("자세히")) {
      Text(state.diagnostics()).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
  @ViewBuilder private var trends: some View {
    Section {
      ForEach(active, id: \.self) { p in
        let weekly = model.snapshot(p).windows.first { $0.name == nil && $0.minutes == 10080 }
        LabeledContent {
          if let weekly {
            Text(T("{0}% 사용", 100 - weekly.leftPercent(now: model.now)))
          } else {
            Text(T("주간 기록 없음"))
          }
        } label: {
          HStack {
            ProviderMark(pane: p)
            Text(p.title)
          }
        }
      }
    } footer: {
      Text(T("주간 사용량, 초기화 날짜, 지난 4주간의 일별 사용량을 확인하세요."))
    }
    Button(T("사용 추이 열기")) { send(.trends) }
  }
}
