import SwiftUI

public struct FeedbackSheet: View {
    @Bindable private var machine: FeedbackMachine

    public init(machine: FeedbackMachine) {
        self.machine = machine
    }

    public var body: some View {
        NavigationStack {
            Group {
                if case let .submitted(
                    issueUrl,
                    issueNumber,
                    _,
                    supportId
                ) = machine.state
                {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(BrandTheme.accent)
                        Text("Feedback submitted")
                            .font(.title2.weight(.semibold))
                        Text(
                            "Thanks — Agent P sent your feedback to the team."
                        )
                        .multilineTextAlignment(.center)
                        .foregroundStyle(BrandTheme.secondaryText)
                        Text("Support reference: \(supportId)")
                            .font(.footnote)
                            .foregroundStyle(BrandTheme.secondaryText)
                            .accessibilityIdentifier(
                                "feedback-support-reference"
                            )
                        if let url = URL(string: issueUrl) {
                            Link(
                                "View issue #\(issueNumber)",
                                destination: url
                            )
                        }
                        Button("Done") {
                            machine.send(.dismissed)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else {
                    Form {
                        Section {
                            Picker(
                                "Type",
                                selection: Binding(
                                    get: { machine.kind },
                                    set: {
                                        machine.send(
                                            .kindChanged($0)
                                        )
                                    }
                                )
                            ) {
                                ForEach(
                                    FeedbackKind.allCases,
                                    id: \.self
                                ) { kind in
                                    Text(kind.displayName)
                                        .tag(kind)
                                }
                            }
                            .accessibilityIdentifier(
                                "feedback-kind"
                            )
                            TextField(
                                "Title",
                                text: Binding(
                                    get: { machine.title },
                                    set: {
                                        machine.send(
                                            .titleChanged($0)
                                        )
                                    }
                                )
                            )
                            .accessibilityIdentifier(
                                "feedback-title"
                            )
                            TextEditor(
                                text: Binding(
                                    get: { machine.description },
                                    set: {
                                        machine.send(
                                            .descriptionChanged($0)
                                        )
                                    }
                                )
                            )
                            .frame(minHeight: 140)
                            .accessibilityIdentifier(
                                "feedback-description"
                            )
                        } header: {
                            Text("Tell us more")
                        } footer: {
                            Text(
                                "Review and edit these details before submitting. Feedback is posted as a public GitHub issue, so do not include sensitive information."
                            )
                        }

                        if case let .failed(message) = machine.state {
                            Section {
                                Text(message)
                                    .foregroundStyle(
                                        BrandTheme.errorText
                                    )
                                    .accessibilityIdentifier(
                                        "feedback-error"
                                    )
                            }
                        }
                    }
                    .navigationTitle("Send feedback")
                    .toolbar {
                        ToolbarItem(
                            placement: .cancellationAction
                        ) {
                            Button("Cancel") {
                                machine.send(.cancelRequested)
                            }
                        }
                        ToolbarItem(
                            placement: .confirmationAction
                        ) {
                            if machine.state == .submitting {
                                ProgressView()
                            } else {
                                Button("Submit") {
                                    machine.send(.submitRequested)
                                }
                                .accessibilityIdentifier(
                                    "feedback-submit"
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

#Preview("Send feedback") {
    FeedbackSheet(
        machine: FeedbackMachine(userID: "preview-user")
    )
}