import SwiftUI

public enum CompactActionButtonRole {
    case primary
    case secondary
    case destructive
}

public struct CompactActionButton: View {
    private let text: String
    private let systemImage: String
    private let accessibilityLabel: String?
    private let role: CompactActionButtonRole
    private let action: () -> Void

    public init(
        _ text: String,
        systemImage: String,
        accessibilityLabel: String? = nil,
        role: CompactActionButtonRole = .secondary,
        action: @escaping () -> Void
    ) {
        self.text = text
        self.systemImage = systemImage
        self.accessibilityLabel = accessibilityLabel
        self.role = role
        self.action = action
    }

    public var body: some View {
        let button = Button(
            role: role == .destructive ? .destructive : nil,
            action: action
        ) {
            VStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.title2)
                    .foregroundStyle(contentColor)
                    .accessibilityHidden(true)
                Text(text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(contentColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 80, height: 80)
            .contentShape(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
        .buttonBorderShape(.roundedRectangle(radius: 16))
        .accessibilityLabel(accessibilityLabel ?? text)

        button.buttonStyle(.glass)
    }

    private var contentColor: Color {
        switch role {
        case .primary:
            BrandTheme.accent
        case .secondary:
            BrandTheme.primaryText
        case .destructive:
            .red
        }
    }
}

#Preview("Compact actions") {
    HStack(spacing: 12) {
        CompactActionButton(
            "Mute",
            systemImage: "mic",
            accessibilityLabel: "Mute microphone"
        ) {}
        CompactActionButton(
            "Screen",
            systemImage: "rectangle.on.rectangle",
            accessibilityLabel: "Share screen"
        ) {}
        CompactActionButton(
            "End",
            systemImage: "stop.fill",
            accessibilityLabel: "End conversation",
            role: .destructive
        ) {}
        CompactActionButton(
            "Start",
            systemImage: "play.fill",
            accessibilityLabel: "Start conversation",
            role: .primary
        ) {}
    }
    .padding()
}
