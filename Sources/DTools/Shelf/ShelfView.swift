import SwiftUI
import AppKit

struct ShelfView: View {
    let controller: ShelfController
    @ObservedObject var state: ShelfState
    @ObservedObject var store: ShelfStore
    @ObservedObject var prefs: Prefs

    var body: some View {
        ZStack {
            switch state.mode {
            case .expanded: expanded.transition(.scale(scale: 0.6, anchor: anchor).combined(with: .opacity))
            default: peek.transition(.scale(scale: 0.8, anchor: anchor).combined(with: .opacity))
            }
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onHover { state.hovering = $0 }
    }

    private var anchor: UnitPoint {
        switch state.corner {
        case .topLeft: return .topLeading
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomRight: return .bottomTrailing
        }
    }

    // MARK: Peek tab

    private var peek: some View {
        ZStack {
            if store.items.isEmpty {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.85))
                    .symbolEffect(.pulse, isActive: state.systemDragActive)
            } else {
                ZStack {
                    ForEach(Array(store.items.suffix(3).enumerated()), id: \.element.id) { idx, item in
                        Image(nsImage: store.icon(for: item))
                            .resizable().scaledToFit()
                            .frame(width: 34, height: 34)
                            .rotationEffect(.degrees(Double(idx - 1) * 9))
                            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Text("\(store.items.count)")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.accentColor))
                        .offset(x: 8, y: -6)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dGlass(18, interactive: true, tint: state.isDropTarget ? .accentColor : nil)
        .contentShape(Rectangle())
        .onTapGesture { controller.expand() }
    }

    // MARK: Expanded shelf

    private let columns = [GridItem(.adaptive(minimum: 76, maximum: 90), spacing: 8)]

    private var expanded: some View {
        VStack(spacing: 10) {
            header
            if store.items.isEmpty {
                emptyDrop
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 10) {
                        ForEach(store.items) { item in
                            ShelfTile(item: item, controller: controller, store: store)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .scrollIndicators(.never)
                .overlay {
                    if state.isDropTarget {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
                            .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(0.08)))
                            .allowsHitTesting(false)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dGlass(24)
    }

    private var header: some View {
        HStack(spacing: 8) {
            // "Drag all" handle
            ZStack {
                Image(systemName: "square.stack.3d.up.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 26)
                    .background(Capsule().fill(Color.primary.opacity(store.items.isEmpty ? 0.04 : 0.09)))
                DragSource(urls: { store.items.map(\.url) },
                           onDragBegan: { controller.dragOutBegan() },
                           onDragEnded: { op in controller.dragOutEnded(items: store.items, operation: op) })
            }
            .frame(width: 30, height: 26)
            .help("Drag all items")
            .disabled(store.items.isEmpty)

            PopupMenuButton(menu: { ShelfMenus.shelvesMenu() }) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        if store.current.pinned {
                            Image(systemName: "pin.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                        }
                        Text(store.current.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                    Text(store.items.isEmpty ? "Drop anything here" : "\(store.items.count) item\(store.items.count == 1 ? "" : "s")")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 130, alignment: .leading)
            }
            .fixedSize()
            .help("Switch or pin shelves")
            Spacer()
            if !store.items.isEmpty {
                Button { FlexDropCenter.shared.send(store.items.map(\.url)) } label: {
                    Image(systemName: "paperplane.fill").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(CircleIconButtonStyle())
                .help("Send to FlexDrop")
                ShareMenuButton(urls: { store.items.map(\.url) })
                    .frame(width: 24, height: 24)
                    .help("Share all items")
                Button { withAnimation(.snappy) { store.clear() } } label: {
                    Image(systemName: "trash").font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(CircleIconButtonStyle())
                .help("Clear shelf")
            }
            Button { controller.scheduleCollapse(after: 0); state.hovering = false } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(CircleIconButtonStyle())
            .help("Close")
        }
    }

    private var emptyDrop: some View {
        VStack(spacing: 10) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(state.isDropTarget ? Color.accentColor : .secondary)
                .symbolEffect(.bounce, value: state.isDropTarget)
            Text(state.isDropTarget ? "Release to keep it here" : "Drop files, images,\nlinks or text")
                .font(.system(size: 12, weight: .medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(state.isDropTarget ? Color.accentColor : Color.primary.opacity(0.18),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        )
        .animation(.snappy, value: state.isDropTarget)
    }
}

struct ShelfTile: View {
    let item: ShelfItem
    let controller: ShelfController
    @ObservedObject var store: ShelfStore
    @StateObject private var hoverFlag = Flag()
    private var hover: Bool { hoverFlag.on }

    var body: some View {
        VStack(spacing: 4) {
            Image(nsImage: store.icon(for: item))
                .resizable().scaledToFit()
                .frame(width: 48, height: 48)
                .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
            Text(item.name)
                .font(.system(size: 10))
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .frame(height: 26, alignment: .top)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(hover ? 0.09 : 0))
        )
        .overlay {
            DragSource(
                urls: { [item.url] },
                preview: { store.icon(for: item) },
                onClick: { count in if count >= 2 { NSWorkspace.shared.open(item.url) } },
                onDragBegan: { controller.dragOutBegan() },
                onDragEnded: { op in controller.dragOutEnded(items: [item], operation: op) },
                contextMenu: { menu }
            )
        }
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { withAnimation(.snappy) { store.remove(item) } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.55))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -2)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hoverFlag.on = h } }
        .help(item.url.path)
    }

    private var menu: NSMenu {
        let m = ShelfSharing.shared.menu(for: [item.url], includeFileActions: true)
        ShelfMenus.addMoveToShelf(m, item: item)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Remove from Shelf", symbol: "xmark") { store.remove(item) })
        return m
    }
}

/// Ghost tab shown in the other corners while dragging (any-corner mode).
struct ShelfHintView: View {
    var body: some View {
        Image(systemName: "tray.and.arrow.down.fill")
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(.primary.opacity(0.7))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .dGlass(18)
            .padding(4)
    }
}

struct CircleIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 24, height: 24)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .contentShape(Circle())
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}
