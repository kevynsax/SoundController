//
//  SoundSlider.swift
//  SoundController
//
//  Created by kevyn klava on 12/06/26.
//

import SwiftUI

struct SoundSlider: View {
    var leadingSymbol = "speaker.fill"
    var mutedSymbol = "speaker.slash.fill"
    var trailingSymbol = "speaker.wave.3.fill"
    var isMuted = false
    var onLeadingTap: (() -> Void)?
    let get: () -> Double
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button {
                onLeadingTap?()
            } label: {
                Image(systemName: isMuted ? mutedSymbol : leadingSymbol)
                    .font(.caption2)
                    .foregroundStyle(isMuted ? Color.accentColor : .secondary)
                    .frame(width: 16)
            }
            .buttonStyle(.plain)
            .disabled(onLeadingTap == nil)
            .help(isMuted ? "Unmute" : "Mute")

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
