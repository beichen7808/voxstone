import SwiftUI

/// 悬停下拉菜单：悬停 120ms 展开（自上方 8px 淡入下移，200ms），移开 300ms 后收起。
/// 菜单与触发项无缝衔接，方便鼠标移入。
struct HoverDropdown<T: Hashable>: View {
    struct Option: Identifiable {
        let value: T
        let title: String
        var id: T { value }
    }

    let options: [Option]
    @Binding var selection: T
    var width: CGFloat = 200

    @State private var show = false
    @State private var hoveredRow: T?
    @State private var showWork: DispatchWorkItem?
    @State private var hideWork: DispatchWorkItem?

    private let triggerH: CGFloat = 26
    private let rowH: CGFloat = 26

    var body: some View {
        trigger
            .overlay(alignment: .topLeading) {
                if show {
                    menu
                        .offset(y: triggerH)
                        .transition(.opacity.combined(with: .offset(y: -8)))
                }
            }
            .zIndex(show ? 20 : 0)
    }

    // MARK: - 触发项

    private var trigger: some View {
        HStack(spacing: 6) {
            Text(currentTitle)
                .font(.system(size: 12))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.ink2)
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: triggerH)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .stroke(Theme.line.opacity(0.7), lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onHover { inside in
            if inside { scheduleShow() } else { scheduleHide() }
        }
        .onTapGesture {
            show ? hideNow() : showNow()
        }
    }

    // MARK: - 菜单

    private var menu: some View {
        VStack(spacing: 0) {
            ForEach(options) { opt in
                Button {
                    selection = opt.value
                    hideNow()
                } label: {
                    HStack(spacing: 6) {
                        Text(opt.title)
                            .font(.system(size: 12))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if opt.value == selection {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(width: width, height: rowH)
                    .background(hoveredRow == opt.value ? Theme.ink.opacity(0.06) : Color.clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    hoveredRow = inside ? opt.value : nil
                }
            }
        }
        .padding(.vertical, 4)
        .frame(width: width)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.field))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .stroke(Theme.line.opacity(0.7), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
        .onHover { inside in
            if inside { scheduleShow() } else { scheduleHide() }
        }
    }

    // MARK: - 状态

    private var currentTitle: String {
        options.first { $0.value == selection }?.title ?? options.first?.title ?? "—"
    }

    private func scheduleShow() {
        hideWork?.cancel()
        hideWork = nil
        guard !show else { return }
        showWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.2)) { show = true }
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
    }

    private func scheduleHide() {
        showWork?.cancel()
        showWork = nil
        guard show else { return }
        hideWork?.cancel()
        let work = DispatchWorkItem {
            withAnimation(.easeOut(duration: 0.18)) { show = false }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func showNow() {
        showWork?.cancel()
        hideWork?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { show = true }
    }

    private func hideNow() {
        showWork?.cancel()
        hideWork?.cancel()
        withAnimation(.easeOut(duration: 0.15)) { show = false }
    }
}
