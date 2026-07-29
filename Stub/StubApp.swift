import SwiftUI
import SwiftData

@main
struct StubApp: App {
    let modelContainer: ModelContainer
    @StateObject private var syncCoordinator: SyncCoordinator

    init() {
        do {
            let container = try ModelContainer(
                for: ReceiptDocument.self,
                TodoSection.self,
                TodoItem.self,
                PrintHistoryEntry.self,
                SyncAccountState.self,
                PendingSyncOperation.self
            )
            modelContainer = container
            _syncCoordinator = StateObject(wrappedValue: SyncCoordinator(modelContainer: container))
        } catch {
            fatalError("Unable to create local Todo storage: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if syncCoordinator.isAuthenticated && syncCoordinator.isReadyForEditing {
                    ContentView()
                } else if syncCoordinator.isAuthenticated {
                    InitialSyncView()
                } else {
                    SyncLoginView()
                }
            }
            .environmentObject(syncCoordinator)
            .task { await syncCoordinator.run() }
            .sheet(isPresented: $syncCoordinator.accountSheetPresented) {
                SyncAccountSheet()
                    .environmentObject(syncCoordinator)
            }
        }
        .modelContainer(modelContainer)
    }
}
