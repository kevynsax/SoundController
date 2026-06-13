//
//  SoundSlider.swift
//  SoundController
//
//  Created by kevyn klava on 12/06/26.
//

import SwiftUI

struct SoundSlider: View {
    var leadingSymbol = "speaker.fill"
    var trailingSymbol = "speaker.wave.3.fill"
    let get: () -> Double
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: leadingSymbol)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Slider(
                value: Binding(get: get, set: set),
                in: 0...1
            )
            .controlSize(.small)

            Image(systemName: trailingSymbol)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 16)
        }
    }
}
