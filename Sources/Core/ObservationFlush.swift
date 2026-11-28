import Foundation
import Observation
import SwiftData

/// 値を変えずに変更を通知し、SwiftUI が残した古い観測登録を解放する。
///
/// macOS 14 の SwiftUI は、ビューが観測対象の変更以外の理由で再描画されたり破棄されたりしたとき、
/// 直前の描画で登録した観測（`ObservationTracking`）を取り消さない。登録は観測していたプロパティが
/// 変わるまでモデルの `ObservationRegistrar` に残るため、ほとんど変更されない過去の記録を表示する
/// たびにメモリが増え続ける（macOS 14.7 で 43 日稼働して約 950 MB、操作 25 分で約 90 MB）。
///
/// 観測は対象プロパティの変更通知を 1 度受けると、他のオブジェクトへの登録も含めて解放される。
/// そこでビューから観測され得る全プロパティについて、値を変えずに変更だけを通知する。
/// `withMutation` の本体は空なのでデータは変わらず、`ModelContext` の未保存変更にもならない。
/// 表示中のビューは通知を受けて 1 度再描画される（観測対象の変更による再描画なので登録は残らない）。
@MainActor
enum ObservationFlush {
    /// すべてのモデルと `observables` の観測プロパティについて、値を変えずに変更を通知する。
    static func flush(context: ModelContext, observables: [any ObservationFlushable] = []) {
        notifyAll(Project.self, in: context)
        notifyAll(TimeLog.self, in: context)
        notifyAll(ActiveSession.self, in: context)
        notifyAll(WorkNote.self, in: context)
        for observable in observables {
            observable.notifyObserversWithoutChange()
        }
    }

    private static func notifyAll<Model: ObservationFlushableModel>(_: Model.Type, in context: ModelContext) {
        let models = (try? context.fetch(FetchDescriptor<Model>())) ?? []
        for model in models {
            model.notifyObserversWithoutChange()
        }
    }
}

/// `ObservationFlush` の対象となる SwiftData モデル。
///
/// 実装は `_$observationRegistrar`（マクロが生成する private メンバー）を使うため、各モデルの定義と同じ
/// ファイルの extension に置く。モデルの隔離を変えないよう、こちらは actor 隔離なしのプロトコルにする。
protocol ObservationFlushableModel: PersistentModel {
    /// ビューから観測され得るプロパティ。永続化プロパティを追加したらここにも加える
    /// （`ObservationFlushTests` がスキーマとの差分を検出する）。
    static var observedKeyPaths: [PartialKeyPath<Self>] { get }
    func notifyObserversWithoutChange()
}

/// `ObservationFlush` の対象となる、メインアクター上の `@Observable` オブジェクト。
@MainActor
protocol ObservationFlushable: AnyObject {
    func notifyObserversWithoutChange()
}

extension ObservationRegistrar {
    /// 値を変えずに `keyPaths` の各プロパティの変更を通知する。
    func notifyWithoutChange<Subject: Observable>(of subject: Subject, keyPaths: [PartialKeyPath<Subject>]) {
        for keyPath in keyPaths {
            (keyPath as? any ObservationNotifyingKeyPath)?.notifyWithoutChange(self, of: subject)
        }
    }
}

/// 型消去された `PartialKeyPath` から、型付きの `withMutation` を呼ぶための橋渡し。
protocol ObservationNotifyingKeyPath {
    func notifyWithoutChange<Subject: Observable>(_ registrar: ObservationRegistrar, of subject: Subject)
}

extension KeyPath: ObservationNotifyingKeyPath {
    func notifyWithoutChange<Subject: Observable>(_ registrar: ObservationRegistrar, of subject: Subject) {
        guard let typed = self as? KeyPath<Subject, Value> else { return }
        registrar.withMutation(of: subject, keyPath: typed) {}
    }
}

/// `ObservationFlush` を一定間隔で実行する。
@MainActor
final class ObservationFlushScheduler {
    /// 実行間隔（秒）。操作中に増える古い観測は、この間隔ごとにまとめて解放される。
    static let interval: TimeInterval = 120

    private var timer: Timer?
    private var context: ModelContext?
    private var observables: [any ObservationFlushable] = []

    func start(context: ModelContext, observables: [any ObservationFlushable]) {
        guard timer == nil else { return }
        // テストホストでは複数の短命な Context を切り替えるため、RunLoop タイマーを残さない。
        guard ProcessInfo.processInfo.environment["XCTestBundlePath"] == nil else { return }
        self.context = context
        self.observables = observables
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.flush()
            }
        }
    }

    private func flush() {
        guard let context else { return }
        ObservationFlush.flush(context: context, observables: observables)
    }
}
