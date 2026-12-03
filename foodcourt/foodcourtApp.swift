//
//  foodcourtApp.swift
//  foodcourt
//
//  Created by Shafa Tiara on 03/08/26.
//

import SwiftUI
import SwiftData

@main
struct FoodcourtApp: App {
    @State private var history: AnalysisPersistence.OpenedHistory?
    @State private var storageError: String?
    @State private var recoveryWarning: String?

    var body: some Scene {
        WindowGroup {
            Group {
                if let history {
                    RootView()
                        .modelContainer(history.container)
                } else if let storageError {
                    ContentUnavailableView {
                        Label("Unable to open analysis history", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(storageError)
                    } actions: {
                        Button("Retry", action: openHistory)
                    }
                } else {
                    ProgressView("Opening saved analyses…")
                }
            }
            .task { if history == nil { openHistory() } }
            .alert("Some analyses could not be restored", isPresented: Binding(
                get: { recoveryWarning != nil }, set: { if !$0 { recoveryWarning = nil } }
            )) {
                Button("OK") { recoveryWarning = nil }
            } message: {
                Text(recoveryWarning ?? "")
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
    }

    private func openHistory() {
        do {
            let opened = try AnalysisPersistence.open()
            storageError = nil
            history = opened
            if !opened.recovery.failures.isEmpty {
                recoveryWarning = opened.recovery.failures.joined(separator: "\n")
            }
        } catch {
            storageError = error.localizedDescription
        }
    }
}
