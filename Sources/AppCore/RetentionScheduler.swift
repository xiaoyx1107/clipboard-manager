import AppStorage
import Foundation

/// Enforces history item cap and age-based retention, keeping StackEngine and
/// callers in sync when items are pruned or cleared.
@MainActor
public final class RetentionScheduler {
    private let store: ClipStore
    private let monitor: ClipboardMonitor
    private let stack: StackEngine

    private var retentionTask: Task<Void, Never>?
    private var periodicTimer: Timer?

    public var onItemsRemoved: ((Set<UUID>) -> Void)?

    public init(store: ClipStore, monitor: ClipboardMonitor, stack: StackEngine) {
        self.store = store
        self.monitor = monitor
        self.stack = stack
        monitor.onRecord = { [weak self] in self?.scheduleSoon() }
    }

    deinit { periodicTimer?.invalidate() }

    /// Debounces retention pruning after new captures arrive.
    public func scheduleSoon() {
        guard retentionTask == nil else { return }
        retentionTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            self?.retentionTask = nil
            self?.applyNow()
        }
    }

    @discardableResult
    public func applyNow(cap: Int? = nil, retentionDays: Int? = nil) -> Task<Void, Never> {
        retentionTask?.cancel()
        let defaults = UserDefaults.standard
        let storedCap = defaults.integer(forKey: "maxHistoryItems")
        let resolvedCap = cap ?? (storedCap > 0 ? storedCap : 100_000)
        let days = retentionDays ?? defaults.integer(forKey: "retentionDays")
        let olderThan = days > 0 ? Calendar.current.date(byAdding: .day, value: -days, to: Date()) : nil
        let task = Task { [weak self] in
            guard let self else { return }
            let removed = await self.store.pruneHistory(maxItems: resolvedCap, olderThan: olderThan)
            if !Task.isCancelled { self.retentionTask = nil }
            guard !removed.isEmpty else { return }
            self.stack.remove(ids: removed)
            self.onItemsRemoved?(removed)
        }
        retentionTask = task
        return task
    }

    /// Waits for pending captures and removes all history records, pins, and search entries.
    public func clearAll() async {
        retentionTask?.cancel()
        await monitor.finishPendingCaptures()
        // The final capture can schedule another pass through onRecord.
        retentionTask?.cancel()
        retentionTask = nil
        let removed = await store.pruneHistory(maxItems: nil)
        stack.remove(ids: removed)
        onItemsRemoved?(removed)
    }

    public func startPeriodic() {
        periodicTimer?.invalidate()
        periodicTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            guard UserDefaults.standard.integer(forKey: "retentionDays") > 0 else { return }
            Task { @MainActor in self?.applyNow() }
        }
    }
}
