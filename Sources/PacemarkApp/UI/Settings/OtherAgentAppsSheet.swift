#if SWIFT_PACKAGE
import PacemarkSharedUI
#endif
import AppKit
import SwiftUI

struct OtherAgentAppsSheet: View {
    let url: URL

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: PDS.Space.m) {
            Text("Other agent apps")
                .font(PDS.Typography.paneTitle)
                .accessibilityAddTraits(.isHeader)
            SettingsLedgerHelp("Add an HTTP MCP server with this address. It needs no sign-in or key.")
            SettingsLedgerTile {
                AgentServerAddressRow(url: url, copyIdentifier: "agents.sheet.copyAddress")
            }
            SettingsLedgerHelp("Or paste this into the app’s MCP settings.")
            SettingsLedgerTile {
                HStack(alignment: .top, spacing: PDS.Space.s) {
                    Text(snippet)
                        .font(PDS.Typography.code)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: .zero)
                    CopyFeedbackButton(copy: { Self.copy(snippet) }, label: "Copy",
                                       horizontalPadding: .zero, verticalPadding: .zero)
                        .accessibilityIdentifier("agents.copySnippet")
                }
            }
            PDSSheetFooter {
                Button("Done") { dismiss() }
                    .buttonStyle(SetupChipButtonStyle(size: .small))
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("agents.otherApps.done")
            }
        }
        .padding(PDS.Space.l)
    }

    private var snippet: String {
        """
        {
          "mcpServers": {
            "pacemark": {
              "type": "http",
              "url": "\(url.absoluteString)"
            }
          }
        }
        """
    }

    static func copy(_ text: String) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }
}

struct AgentServerAddressRow: View {
    let url: URL
    let copyIdentifier: String

    var body: some View {
        PDSRow {
            PDSRowTitle("Address")
        } trailing: {
            HStack(spacing: PDS.Space.s) {
                Text(url.absoluteString)
                    .font(PDS.Typography.code)
                CopyFeedbackButton(copy: { OtherAgentAppsSheet.copy(url.absoluteString) }, label: "Copy address",
                                   horizontalPadding: .zero, verticalPadding: .zero)
                    .pdsOpticalBox()
                    .accessibilityIdentifier(copyIdentifier)
            }
        }
    }
}
