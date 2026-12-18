import SwiftUI

/// Shared full-width capsule switcher for cost periods and provider views. Like a native tab, a pill is
/// picked as the mouse goes down and the thumb moves there at once, with no slide.
struct DashboardPillPicker<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Namespace private var selectionNamespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    Text(label(option))
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in
                    if !selected { selection = option }
                })
                .accessibilityAddTraits(selected ? .isSelected : [])
                .background {
                    if selected {
                        Capsule().fill(.background)
                            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                            .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                    }
                }
            }
        }
        .padding(3)
        .background(.quinary, in: Capsule())
        .frame(maxWidth: .infinity)
        .animation(nil, value: selection)
    }
}
