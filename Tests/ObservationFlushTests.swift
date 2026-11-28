import Foundation
import Observation
import SwiftData
import Testing
@testable import TimeTracker

/// 観測の onChange クロージャがレジストラに残っているかを weak 参照で調べるための目印。
private final class ObservationToken: Sendable {}

// ModelContainer を生成するため直列実行（並列時の SwiftData 競合を回避）。
@MainActor
@Suite(.serialized)
struct ObservationFlushTests {
    @Test("値を変えずに通知すると、発火していない古い観測が解放される")
    func flushReleasesStaleObservations() throws {
        let context = try TestSupport.makeContext()
        let models = try insertSampleModels(in: context)

        let stale = [
            installStaleObservation { _ = models.project.name },
            installStaleObservation { _ = models.log.endDate },
            installStaleObservation { _ = models.session.startDate },
            installStaleObservation { _ = models.note.text }
        ]
        // 修正前の状態: 値が変わらない限り観測は発火せず、レジストラに残り続ける（メモリリークの原因）。
        #expect(stale.allSatisfy { $0() != nil })

        ObservationFlush.flush(context: context)

        #expect(stale.allSatisfy { $0() == nil })
        TestSupport.clearWorkNoteRelationships(in: context)
    }

    @Test("observedKeyPaths のどのプロパティを観測していても解放される")
    func everyListedKeyPathIsNotified() throws {
        let context = try TestSupport.makeContext()
        let models = try insertSampleModels(in: context)
        let engine = TimerEngine()
        let navigation = AppNavigation()

        var stale: [(name: String, isAlive: () -> ObservationToken?)] = []
        func track<Root>(_ object: Root, _ keyPaths: [PartialKeyPath<Root>]) {
            for keyPath in keyPaths {
                stale.append(("\(keyPath)", installStaleObservation { _ = object[keyPath: keyPath] }))
            }
        }
        track(models.project, Project.observedKeyPaths)
        track(models.log, TimeLog.observedKeyPaths)
        track(models.session, ActiveSession.observedKeyPaths)
        track(models.note, WorkNote.observedKeyPaths)
        track(engine, TimerEngine.observedKeyPaths)
        track(navigation, AppNavigation.observedKeyPaths)
        #expect(stale.allSatisfy { $0.isAlive() != nil })

        ObservationFlush.flush(context: context, observables: [engine, navigation])

        for entry in stale {
            #expect(entry.isAlive() == nil, "\(entry.name) の観測が解放されていない")
        }
        TestSupport.clearWorkNoteRelationships(in: context)
    }

    @Test("observedKeyPaths は各モデルの永続化プロパティをすべて含む")
    func observedKeyPathsCoverSchema() {
        let schema = Schema([Project.self, TimeLog.self, WorkNote.self, ActiveSession.self])
        #expect(names(Project.observedKeyPaths) == schemaPropertyNames(schema, entity: "Project"))
        #expect(names(TimeLog.observedKeyPaths) == schemaPropertyNames(schema, entity: "TimeLog"))
        #expect(names(ActiveSession.observedKeyPaths) == schemaPropertyNames(schema, entity: "ActiveSession"))
        #expect(names(WorkNote.observedKeyPaths) == schemaPropertyNames(schema, entity: "WorkNote"))
    }

    @Test("observedKeyPaths は @Observable の観測対象プロパティをすべて含む")
    func observedKeyPathsCoverObservableProperties() {
        #expect(names(TimerEngine.observedKeyPaths) == observedStoredPropertyNames(TimerEngine()))
        #expect(names(AppNavigation.observedKeyPaths) == observedStoredPropertyNames(AppNavigation()))
    }

    @Test("フラッシュはデータを変更せず、未保存の変更も作らない")
    func flushDoesNotModifyData() throws {
        let context = try TestSupport.makeContext()
        let models = try insertSampleModels(in: context)
        let endDate = models.log.endDate

        ObservationFlush.flush(context: context)

        #expect(!context.hasChanges)
        #expect(models.project.name == "A")
        #expect(models.log.endDate == endDate)
        #expect(models.note.text == "設計")
        TestSupport.clearWorkNoteRelationships(in: context)
    }

    // MARK: - ヘルパー

    private struct SampleModels {
        let project: Project
        let log: TimeLog
        let session: ActiveSession
        let note: WorkNote
    }

    private func insertSampleModels(in context: ModelContext) throws -> SampleModels {
        let project = Project(name: "A")
        let log = TimeLog(
            project: project,
            startDate: TestSupport.date(2025, 1, 10, 9, 0),
            endDate: TestSupport.date(2025, 1, 10, 10, 0)
        )
        let session = ActiveSession(
            startDate: TestSupport.date(2025, 1, 10, 9, 0),
            endDate: TestSupport.date(2025, 1, 10, 11, 0)
        )
        let note = WorkNote(text: "設計")
        context.insert(project)
        context.insert(log)
        context.insert(session)
        context.insert(note)
        try context.save()
        return SampleModels(project: project, log: log, session: session, note: note)
    }

    /// `read` を観測し、値が変わるまで発火しない観測（SwiftUI が取り消さずに残すものと同じ状態）を作る。
    /// 返すクロージャは、観測がレジストラに残っている間だけ nil 以外を返す。
    private func installStaleObservation(_ read: () -> Void) -> () -> ObservationToken? {
        let token = ObservationToken()
        weak var weakToken = token
        withObservationTracking(read, onChange: { [token] in _ = token })
        return { weakToken }
    }

    /// キーパスの末尾のプロパティ名（例: `\TimeLog.startDate` → `startDate`）。
    private func names<Root>(_ keyPaths: [PartialKeyPath<Root>]) -> Set<String> {
        Set(keyPaths.map { String(describing: $0).split(separator: ".").last.map(String.init) ?? "" })
    }

    private func schemaPropertyNames(_ schema: Schema, entity entityName: String) -> Set<String> {
        let entity = schema.entities.first { $0.name == entityName }
        return Set(entity?.properties.map { $0.name } ?? [])
    }

    /// `@Observable` は観測対象プロパティを `_名前` の格納プロパティに置き換える
    /// （`@ObservationIgnored` は元の名前のまま、レジストラは `_$observationRegistrar`）。
    private func observedStoredPropertyNames(_ object: AnyObject) -> Set<String> {
        Set(Mirror(reflecting: object).children.compactMap { child in
            guard let label = child.label, label.hasPrefix("_"), !label.hasPrefix("_$") else { return nil }
            return String(label.dropFirst())
        })
    }
}
