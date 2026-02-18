//
//  tothApp.swift
//  toth
//
//  Created by Ernesto Cobos on 11/02/26.
//

import SwiftUI

@main
struct tothApp: App {
    @StateObject private var appState: AppState

    init() {
        _appState = StateObject(wrappedValue: Self.initialAppState())
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
        }
    }

    private static func initialAppState() -> AppState {
        let process = ProcessInfo.processInfo
        if process.arguments.contains("--uitest-mode") || process.environment["UITEST_MODE"] == "1" {
            return .uiTest
        }
        return .live
    }
}
