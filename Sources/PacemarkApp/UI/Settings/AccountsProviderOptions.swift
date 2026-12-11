import SwiftUI
import PacemarkCore

struct AccountsProviderOptions: View {
    let providerID: ProviderID
    let store: UsageStore

    var body: some View {
        if providerID == .grok {
            SettingsLedgerSwitch(title: "Use Grok’s /usage screen as a fallback", isOn: Binding(
                get: { store.grokUsagePanelEnabled }, set: store.setGrokUsagePanelEnabled
            ))
        } else if providerID == .antigravity {
            SettingsLedgerSwitch(title: "Show Claude and GPT models", isOn: Binding(
                get: { store.showsAntigravityOtherModels }, set: store.setShowsAntigravityOtherModels
            ))
        }
    }
}
