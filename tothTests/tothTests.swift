//
//  tothTests.swift
//  tothTests
//
//  Created by Ernesto Cobos on 11/02/26.
//

import Foundation
import Testing
@testable import toth

struct tothTests {
    @Test
    @MainActor
    func defaultConfigIsPaperFirst() {
        let config = AppConfig()
        #expect(config.environment == .testnet)
        #expect(config.startingCapitalUSDT == 100)
        #expect(config.maxPositionPct == Decimal(string: "0.10")!)
    }
}
