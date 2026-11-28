import Observation
import SwiftUI

enum WindowID {
    static let main = "main"
}

/// メインウィンドウのタブ。
enum MainTab: String, CaseIterable, Identifiable {
    case dashboard
    case records
    case projects
    case settings

    var id: String { rawValue }

    var title: LocalizedStringResource {
        switch self {
        case .dashboard: "ダッシュボード"
        case .records: "記録"
        case .projects: "プロジェクト"
        case .settings: "設定"
        }
    }

    var systemImage: String {
        switch self {
        case .dashboard: "chart.bar"
        case .records: "list.bullet.rectangle"
        case .projects: "folder"
        case .settings: "gearshape"
        }
    }
}

/// メニューバーとメインウィンドウで共有するナビゲーション状態。
/// メニューから項目を選ぶと該当タブへ切り替えてウィンドウを開く。
@MainActor
@Observable
final class AppNavigation {
    var selectedTab: MainTab = .dashboard
}

// MARK: - 古い観測の解放（ObservationFlush）

extension AppNavigation: ObservationFlushable {
    static var observedKeyPaths: [PartialKeyPath<AppNavigation>] {
        [\.selectedTab]
    }

    func notifyObserversWithoutChange() {
        _$observationRegistrar.notifyWithoutChange(of: self, keyPaths: Self.observedKeyPaths)
    }
}
