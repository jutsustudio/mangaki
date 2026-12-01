import SwiftUI

extension View {
    /// Presents a single-button alert for an optional error message. All the
    /// screens that surface a `String?` error were repeating the same
    /// `Binding(get:set:)` + `presenting:` dance; the alert clears the binding
    /// on both dismiss paths so a later failure re-presents it.
    ///
    /// `onDismiss` runs after the binding is cleared — for sheets that must
    /// reset more than the message (`LibrarySyncSheet`).
    @MainActor
    func errorAlert(
        _ message: Binding<String?>,
        title: String = String(localized: "Error"),
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        alert(title, isPresented: Binding(
            get: { message.wrappedValue != nil },
            set: { presented in
                guard !presented else { return }
                message.wrappedValue = nil
                onDismiss?()
            }
        ), presenting: message.wrappedValue) { _ in
            Button(String(localized: "OK")) {
                message.wrappedValue = nil
                onDismiss?()
            }
        } message: { error in
            Text(error)
        }
    }
}
