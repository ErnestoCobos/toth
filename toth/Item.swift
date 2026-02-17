//
//  Item.swift
//  toth
//
//  Created by Ernesto Cobos on 11/02/26.
//

import Foundation

struct Item: Identifiable, Hashable {
    let id: UUID
    let timestamp: Date

    init(timestamp: Date) {
        self.id = UUID()
        self.timestamp = timestamp
    }
}

