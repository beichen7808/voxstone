// From Uiverse.io by Yaya12085 - https://uiverse.io/Yaya12085/bright-dolphin-91
// MIT License, Copyright (c) Yaya12085 (Yaya Mohamed)

import SwiftUI
import AppKit

/// 金属质感胶囊开关（Uiverse bright-dolphin-91 的 SwiftUI 适配版）
/// 内阴影凹槽 + 金属渐变圆钮，悬停时 3D 倾斜，0.4s 过渡
struct TiltSwitch: View {
    @Binding var isOn: Bool
    var label: String = ""

    @Environment(\.colorScheme) private var scheme
    @State private var hovering = false

    private let trackW: CGFloat = 42
    private let trackH: CGFloat = 21
    private let knobSize: CGFloat = 14

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(baseColor)
                    .overlay(Capsule().stroke(ringColor, lineWidth: 1))
                    .frame(width: trackW, height: trackH)

                Circle()
                    .fill(knobFill)
                    .frame(width: knobSize, height: knobSize)
                    .offset(x: isOn ? trackW * 70 / 120 : trackW * 10 / 120)
            }
            .frame(width: trackW, height: trackH)
            .rotation3DEffect(
                .degrees(hovering ? (isOn ? -5 : 5) : 0),
                axis: (x: 1, y: 0, z: 0),
                perspective: 0.5
            )
            .rotation3DEffect(
                .degrees(hovering ? (isOn ? 5 : -5) : 0),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.5
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .onHover { inside in
            guard inside != hovering else { return }
            hovering = inside
            if inside {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
        .animation(.easeInOut(duration: 0.4), value: isOn)
        .animation(.easeInOut(duration: 0.4), value: hovering)
    }

    // MARK: - 配色

    private var isDark: Bool { scheme == .dark }

    private var baseColor: Color {
        isDark ? Color(red: 0.21, green: 0.24, blue: 0.28) : .white
    }

    private var ringColor: Color {
        isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.3)
    }

    private var knobFill: LinearGradient {
        if isOn {
            // 深色下用亮色圆钮保证对比；浅色还原 315deg 黑色渐变
            if isDark {
                return LinearGradient(
                    stops: [
                        .init(color: Color(red: 0.96, green: 0.96, blue: 0.97), location: 0),
                        .init(color: Color(red: 0.78, green: 0.81, blue: 0.84), location: 0.7),
                        .init(color: Color(red: 0.72, green: 0.75, blue: 0.78), location: 1)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            // 315deg：#000000 0% → #414141 70%
            return LinearGradient(
                stops: [
                    .init(color: .black, location: 0),
                    .init(color: Color(red: 0.25, green: 0.25, blue: 0.25), location: 0.7),
                    .init(color: Color(red: 0.25, green: 0.25, blue: 0.25), location: 1)
                ],
                startPoint: .bottomTrailing,
                endPoint: .topLeading
            )
        }
        // 130deg：#757272 10% → #ffffff 11% → #726f6f 62%
        return LinearGradient(
            stops: [
                .init(color: Color(red: 0.46, green: 0.45, blue: 0.45), location: 0),
                .init(color: Color(red: 0.46, green: 0.45, blue: 0.45), location: 0.1),
                .init(color: .white, location: 0.11),
                .init(color: Color(red: 0.45, green: 0.44, blue: 0.44), location: 0.62),
                .init(color: Color(red: 0.45, green: 0.44, blue: 0.44), location: 1)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
