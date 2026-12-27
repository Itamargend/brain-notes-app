#if os(iOS)
import SwiftUI
import UIKit

private struct InkwellSidebarOpenKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var inkwellOpenSidebar: @MainActor () -> Void {
        get { self[InkwellSidebarOpenKey.self] }
        set { self[InkwellSidebarOpenKey.self] = newValue }
    }
}

struct InkwellSidebarContainer<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var openProgress: CGFloat = 0
    @State private var isOpen = false

    let isAtRoot: Bool
    let content: Content

    init(isAtRoot: Bool, @ViewBuilder content: () -> Content) {
        self.isAtRoot = isAtRoot
        self.content = content()
    }

    var body: some View {
        GeometryReader { safeProxy in
            let sidebarTopInset = safeProxy.safeAreaInsets.top

            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height
                let topInset = proxy.safeAreaInsets.top
                let bottomInset = proxy.safeAreaInsets.bottom
                let contentHeight = max(height - topInset - bottomInset, 0)
                let sidebarWidth = width * 0.84
                let progress = clamped(openProgress)
                let cornerRadius = 55 * progress

                ZStack(alignment: .leading) {
                    InkwellSidebarView(topInset: sidebarTopInset, close: closeSidebar)
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .allowsHitTesting(progress > 0)
                        .gesture(closeDragGesture(width: sidebarWidth))

                    ZStack {
                        content
                            .frame(width: width, height: contentHeight)
                            .padding(.top, topInset)
                            .padding(.bottom, bottomInset)
                            .frame(width: width, height: height, alignment: .top)
                            .allowsHitTesting(progress == 0)

                        if progress > 0 {
                            ZStack {
                                Color.black.opacity(0.14 * progress)

                                if colorScheme == .dark {
                                    Color(red: 0x1C / 255.0, green: 0x1C / 255.0, blue: 0x1E / 255.0)
                                        .opacity(progress)
                                        .blendMode(.lighten)
                                }
                            }
                            .contentShape(Rectangle())
                            .gesture(closeDragGesture(width: sidebarWidth))
                            .onTapGesture(perform: closeSidebar)
                        }
                    }
                    .frame(width: width, height: height)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    .overlay {
                        if colorScheme == .dark {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12 * progress), lineWidth: 0.75)
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: sidebarWidth * progress)
                    .shadow(color: .black.opacity(0.28 * progress), radius: 18, x: -10, y: 0)
                }
                .frame(width: width, height: height)
                .clipped()
                .simultaneousGesture(
                    DragGesture(minimumDistance: !isOpen && isAtRoot ? 12 : 10_000)
                        .onChanged { updateOpenDrag($0, width: sidebarWidth) }
                        .onEnded { finishOpenDrag($0, width: sidebarWidth) }
                )
            }
            .ignoresSafeArea(.container, edges: [.top, .bottom])
            .environment(\.inkwellOpenSidebar, openSidebar)
            .onChange(of: isAtRoot) { _, atRoot in
                if !atRoot {
                    closeSidebar()
                }
            }
        }
    }

    private func updateOpenDrag(_ value: DragGesture.Value, width: CGFloat) {
        guard value.startLocation.x <= 28, isHorizontal(value), value.translation.width > 0 else { return }
        let next = clamped(value.translation.width / width)
        if openProgress == 0, next > 0 {
            dismissKeyboard()
        }
        openProgress = next
    }

    private func finishOpenDrag(_ value: DragGesture.Value, width: CGFloat) {
        guard openProgress > 0 else { return }
        let predicted = clamped(value.predictedEndTranslation.width / width)
        settle(open: predicted > 0.42)
    }

    private func closeDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard isOpen, isHorizontal(value), value.translation.width < 0 else { return }
                openProgress = clamped(1 + (value.translation.width / width))
            }
            .onEnded { value in
                guard isOpen else { return }
                let predicted = clamped(1 + (value.predictedEndTranslation.width / width))
                settle(open: predicted > 0.5)
            }
    }

    private func openSidebar() {
        dismissKeyboard()
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            isOpen = true
            openProgress = 1
        }
    }

    private func closeSidebar() {
        guard isOpen || openProgress != 0 else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
            isOpen = false
            openProgress = 0
        }
    }

    private func settle(open: Bool) {
        if open {
            openSidebar()
        } else {
            closeSidebar()
        }
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(max(value, 0), 1)
    }

    private func isHorizontal(_ value: DragGesture.Value) -> Bool {
        abs(value.translation.width) > abs(value.translation.height) * 1.2
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

private struct InkwellSidebarView: View {
    let topInset: CGFloat
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "Inkwell")
                .font(InkwellTypography.wordmark(size: 28))
                .foregroundStyle(.primary)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .leading)
                .padding(.top, topInset)

            Button(action: close) {
                HStack(spacing: 12) {
                    Image(systemName: "note.text")
                        .font(.system(size: 19, weight: .regular))
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    Text("Notes")
                        .font(.body)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 24)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("inkwell.sidebar.notes")
            .padding(.top, 22)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(BrainChrome.groupedCanvas.ignoresSafeArea())
    }
}

private enum InkwellTypography {
    static func wordmark(size: CGFloat) -> Font {
        if UIFont(name: "LibreCaslonText-Regular", size: size) != nil {
            return .custom("LibreCaslonText-Regular", size: size)
        }
        return .system(size: size, design: .serif)
    }
}
#endif
