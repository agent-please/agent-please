import SwiftUI

public struct BugReportSheet: View {
    @Bindable private var machine: BugReportMachine

    public init(machine: BugReportMachine) {
        self.machine = machine
    }

    public var body: some View {
        NavigationStack {
            Group {
                if case let .submitted(issueUrl, issueNumber) =
                    machine.state
                {
                    VStack(spacing: 16) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(BrandTheme.accent)
                        Text("Bug report submitted")
                            .font(.title2.weight(.semibold))
                        Text(
                            "Thanks — Agent P sent the report to the team."
                        )
                        .multilineTextAlignment(.center)
                        .foregroundStyle(BrandTheme.secondaryText)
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
                                "bug-report-title"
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
                                "bug-report-description"
                            )
                        } header: {
                            Text("What happened?")
                        } footer: {
                            Text(
                                "Agent P collected these details from your conversation. You can edit them before submitting. The report will be posted as a public GitHub issue, so do not include sensitive information."
                            )
                        }

                        if case let .failed(message) = machine.state {
                            Section {
                                Text(message)
                                    .foregroundStyle(
                                        BrandTheme.errorText
                                    )
                                    .accessibilityIdentifier(
                                        "bug-report-error"
                                    )
                            }
                        }
                    }
                    .navigationTitle("Report a bug")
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
                                    "bug-report-submit"
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

#Preview("Bug report") {
    BugReportSheet(
        machine: BugReportMachine(userID: "preview-user")
    )
}