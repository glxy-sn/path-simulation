//
//  foodcourtApp.swift
//  foodcourt
//
//  Created by Shafa Tiara on 03/08/26.
//

import SwiftUI

@main
struct FoodcourtApp: App {
    @State private var history = HistoryLibrary()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(history)
                .task { history.restore() }
                .alert("History folder", isPresented: Binding(
                    get: { history.errorMessage != nil }, set: { if !$0 { history.errorMessage = nil } }
                )) {
                    Button("OK") { history.errorMessage = nil }
                } message: {
                    Text(history.errorMessage ?? "")
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 820)
    }
}
