import SwiftData
import SwiftUI

@main
struct StubMacApp: App {
    let modelContainer: ModelContainer
    @StateObject private var syncCoordinator: SyncCoordinator

    init() {
        do {
            let container = try ModelContainer(
                for: ReceiptDocument.self,
                TodoSection.self,
                TodoItem.self,
                SyncAccountState.self,
                PendingSyncOperation.self
            )
            modelContainer = container
            _syncCoordinator = StateObject(wrappedValue: SyncCoordinator(modelContainer: container))
        } catch {
            fatalError("Unable to create Mac Todo storage: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            MacRootView()
                .environmentObject(syncCoordinator)
                .task { await syncCoordinator.run() }
                .sheet(isPresented: $syncCoordinator.accountSheetPresented) {
                    MacAccountView()
                        .environmentObject(syncCoordinator)
                }
        }
        .modelContainer(modelContainer)
        .defaultSize(width: 1120, height: 760)
        .windowResizability(.contentMinSize)
    }
}
