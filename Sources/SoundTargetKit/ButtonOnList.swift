//
//  ButtonOnList.swift
//  SoundTarget
//
//  Created by kevyn klava on 12/06/26.
//
import SwiftUI

struct ButtonOnList: View {
    let title: String
    let action: () -> Void
    
    @State private var isHovering = false
    
    var body: some View {
        Button(action: action){
            HStack{
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .contentShape(Rectangle())          // whole row is clickable/hoverable
            .animation(.easeInOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)                    // no system bezel, just our label
        .onHover { isHovering = $0 }            // <- this was missing
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(isHovering
                  ? Color.primary.opacity(0.1)   // subtle hover fill
                  : Color.clear)
    }
}
