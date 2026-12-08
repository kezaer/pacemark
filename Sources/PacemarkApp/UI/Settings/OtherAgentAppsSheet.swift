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
            SettingsLedgerHelp("Add an HTTP MCP server with this address. No sign-in or key is needed.")
            Text(url.absoluteString)
                .font(PDS.Typography.code)
                .textSelection(.enabled)
            SettingsLedgerTile {
                PDSRow {
                    Text(snippet)
                        .font(PDS.Typography.code)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                } trailing: {
                    Button("Copy") { _ = Self.copy(snippet) }
                        .buttonStyle(SetupChipButtonStyle(size: .small))
                        .accessibilityLabel("Copy JSON snippet")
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
