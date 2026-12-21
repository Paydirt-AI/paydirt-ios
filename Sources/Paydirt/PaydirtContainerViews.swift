//
// PaydirtContainerViews.swift
// Container views for presenting forms
// Native presentation containers for durable Paydirt conversations
//

import SwiftUI

/// Container for specific form ID
/// Gracefully handles disabled forms by dismissing without showing any UI
struct PaydirtFormContainer: View {
    let formId: String
    let userId: String?
    let metadata: [String: Any]?
    let apiKey: String
    let baseURL: String
    let theme: PaydirtTheme
    let onSubmission: ((PaydirtSubmissionResult) -> Void)?
    let onCompletion: (Bool) -> Void
    var onPresented: (() -> Void)? = nil

    @State private var form: PaydirtForm?
    @State private var loading = true
    @State private var error: String?
    @State private var isPresented = true
    @State private var shouldDismiss = false
    @State private var viewModel: PaydirtFormViewModel?
    @State private var completionReported = false
    /// The phone's own text-size setting, read before the form locks its text to the standard size.
    @Environment(\.dynamicTypeSize) private var systemTextSize

    var body: some View {
        ZStack {
            if !shouldDismiss {
                // Background overlay - close without completing feedback
                theme.overlay
                    .ignoresSafeArea()
                    .onTapGesture {
                        abandonAndDismiss()
                    }

                VStack(spacing: 20) {
                    if loading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: theme.overlayText))
                    } else if let error = error {
                        PaydirtErrorView(message: error, theme: theme, onDismiss: dismiss)
                    } else if form != nil, let vm = viewModel {
                        PaydirtFormView(
                            viewModel: vm,
                            theme: theme,
                            onCompletion: reportCompletion,
                            onDismiss: dismiss,
                            questionTextSize: PaydirtTextSize.question(for: systemTextSize)
                        )
                        .onAppear { onPresented?() }
                    }
                }
                // VoiceOver's dismiss gesture (two-finger scrub) closes the form, as a tap outside does.
                .accessibilityAction(.escape) { abandonAndDismiss() }
                // The text box is a UIKit view that the action above does not reach, so the
                // hosting controller answers the same gesture through this relay.
                .onAppear { PaydirtEscapeRelay.close = { abandonAndDismiss() } }
                .onDisappear { PaydirtEscapeRelay.close = nil }
            }
        }
        // One text size for everyone. Only the question follows the phone's text-size setting, within limits.
        .dynamicTypeSize(.large)
        .opacity(isPresented ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: isPresented)
        .task {
            await loadForm()
        }
        .onDisappear {
            if let viewModel { viewModel.abandonFeedback() }
            else { reportCompletion(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // Preserve accepted turns without treating an interruption as completion.
            viewModel?.saveProgressForInterruption()
        }
    }

    private func loadForm() async {
        PaydirtSubscriptionContext.shared.refresh()
        let client = PaydirtAPIClient(apiKey: apiKey, baseURL: baseURL)

        // Check cache first for instant display
        if let cachedForm = await FormCache.shared.get(formId: formId) {
            form = cachedForm
            await MainActor.run {
                viewModel = PaydirtFormViewModel(
                    form: cachedForm,
                    userId: userId,
                    metadata: metadata,
                    apiClient: client,
                    subscriptionContext: .shared,
                    onSubmission: onSubmission
                )
            }
            loading = false
            PaydirtLogger.shared.debug("SDK", "Form loaded from cache: \(formId)")
            return
        }

        // Cache miss - fetch from network
        do {
            let loadedForm = try await client.getForm(formId: formId)
            if let loadedForm = loadedForm {
                // Cache the form for future use
                await FormCache.shared.set(form: loadedForm)
                form = loadedForm
                // Create ViewModel after form loads
                await MainActor.run {
                    viewModel = PaydirtFormViewModel(
                        form: loadedForm,
                        userId: userId,
                        metadata: metadata,
                        apiClient: client,
                        subscriptionContext: .shared,
                        onSubmission: onSubmission
                    )
                }
            } else {
                // Form is disabled or not found - gracefully dismiss without showing error
                PaydirtLogger.shared.info("SDK", "Form is disabled or not found, dismissing silently")
                shouldDismiss = true
                reportCompletion(false)
            }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func abandonAndDismiss() {
        if let viewModel = viewModel {
            viewModel.abandonFeedback()
        } else {
            dismiss()
        }
    }

    private func dismiss() {
        withAnimation(.easeInOut(duration: 0.3)) {
            isPresented = false
        }
        // After animation completes, notify host to remove container
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.reportCompletion(false)
        }
    }

    private func reportCompletion(_ completed: Bool) {
        guard !completionReported else { return }
        completionReported = true
        onCompletion(completed)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Container for cancellation form (fetches by type)
/// Gracefully handles disabled forms by dismissing without showing any UI
struct PaydirtCancellationContainer: View {
    let userId: String?
    let metadata: [String: Any]?
    let apiKey: String
    let baseURL: String
    let theme: PaydirtTheme
    let onSubmission: ((PaydirtSubmissionResult) -> Void)?
    let onCompletion: (Bool) -> Void
    var onPresented: (() -> Void)? = nil

    @State private var form: PaydirtForm?
    @State private var loading = true
    @State private var error: String?
    @State private var isPresented = true
    @State private var shouldDismiss = false
    @State private var viewModel: PaydirtFormViewModel?
    @State private var completionReported = false
    /// The phone's own text-size setting, read before the form locks its text to the standard size.
    @Environment(\.dynamicTypeSize) private var systemTextSize

    var body: some View {
        ZStack {
            if !shouldDismiss {
                // Background overlay - close without completing feedback
                theme.overlay
                    .ignoresSafeArea()
                    .onTapGesture {
                        abandonAndDismiss()
                    }

                VStack(spacing: 20) {
                    if loading {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: theme.overlayText))
                    } else if let error = error {
                        PaydirtErrorView(message: error, theme: theme, onDismiss: dismiss)
                    } else if form != nil, let vm = viewModel {
                        PaydirtFormView(
                            viewModel: vm,
                            theme: theme,
                            onCompletion: reportCompletion,
                            onDismiss: dismiss,
                            questionTextSize: PaydirtTextSize.question(for: systemTextSize)
                        )
                        .onAppear { onPresented?() }
                    }
                }
                // VoiceOver's dismiss gesture (two-finger scrub) closes the form, as a tap outside does.
                .accessibilityAction(.escape) { abandonAndDismiss() }
                // The text box is a UIKit view that the action above does not reach, so the
                // hosting controller answers the same gesture through this relay.
                .onAppear { PaydirtEscapeRelay.close = { abandonAndDismiss() } }
                .onDisappear { PaydirtEscapeRelay.close = nil }
            }
        }
        // One text size for everyone. Only the question follows the phone's text-size setting, within limits.
        .dynamicTypeSize(.large)
        .opacity(isPresented ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: isPresented)
        .task {
            await loadForm()
        }
        .onDisappear {
            if let viewModel { viewModel.abandonFeedback() }
            else { reportCompletion(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // Preserve accepted turns without treating an interruption as completion.
            viewModel?.saveProgressForInterruption()
        }
    }

    private func loadForm() async {
        PaydirtSubscriptionContext.shared.refresh()
        let client = PaydirtAPIClient(apiKey: apiKey, baseURL: baseURL)

        // Check cache first for instant display
        if let cachedForm = await FormCache.shared.get(type: "cancellation") {
            form = cachedForm
            await MainActor.run {
                viewModel = PaydirtFormViewModel(
                    form: cachedForm,
                    userId: userId,
                    metadata: metadata,
                    apiClient: client,
                    subscriptionContext: .shared,
                    onSubmission: onSubmission
                )
            }
            loading = false
            PaydirtLogger.shared.debug("SDK", "Cancellation form loaded from cache")
            return
        }

        // Cache miss - fetch from network
        do {
            let loadedForm = try await client.getForm(type: "cancellation")
            if let loadedForm = loadedForm {
                // Cache the form for future use
                await FormCache.shared.set(form: loadedForm)
                form = loadedForm
                // Create ViewModel after form loads
                await MainActor.run {
                    viewModel = PaydirtFormViewModel(
                        form: loadedForm,
                        userId: userId,
                        metadata: metadata,
                        apiClient: client,
                        subscriptionContext: .shared,
                        onSubmission: onSubmission
                    )
                }
            } else {
                // Cancellation form is disabled or not found - gracefully dismiss
                PaydirtLogger.shared.info("SDK", "Cancellation form is disabled or not found, dismissing silently")
                shouldDismiss = true
                reportCompletion(false)
            }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    private func abandonAndDismiss() {
        if let viewModel = viewModel {
            viewModel.abandonFeedback()
        } else {
            dismiss()
        }
    }

    private func dismiss() {
        withAnimation(.easeInOut(duration: 0.3)) {
            isPresented = false
        }
        // After animation completes, notify host to remove container
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            self.reportCompletion(false)
        }
    }

    private func reportCompletion(_ completed: Bool) {
        guard !completionReported else { return }
        completionReported = true
        onCompletion(completed)
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

/// Error view for SDK configuration and network issues.
struct PaydirtErrorView: View {
    let message: String
    let theme: PaydirtTheme
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            // Error icon
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 50))
                .foregroundColor(theme.error)

            // Error title
            Text("Configuration Required")
                .font(.headline)
                .fontWeight(.semibold)
                .foregroundColor(theme.primaryText)

            // Error description
            Text(message)
                .font(.body)
                .foregroundColor(theme.secondaryText)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            // Dismiss button
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onDismiss()
            }) {
                Text("OK")
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .foregroundColor(theme.accentText)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(theme.accent)
                    .cornerRadius(8)
            }
        }
        .padding(30)
        .background(theme.background)
        .cornerRadius(theme.cornerRadius)
        .shadow(radius: 10)
        .padding(.horizontal, 40)
        .preferredColorScheme(theme.preferredColorScheme)
    }
}

/// Text sizes in the form. Everything is the standard size except the question, which grows with the
/// phone's text-size setting up to `largestQuestion`, so the card stays small enough to tap away from.
enum PaydirtTextSize {
    static let largestQuestion: DynamicTypeSize = .accessibility1

    static func question(for system: DynamicTypeSize) -> DynamicTypeSize {
        min(max(system, .large), largestQuestion)
    }
}

/// What VoiceOver's dismiss gesture should do for the form on screen. One form shows at a time.
enum PaydirtEscapeRelay {
    static var close: (() -> Void)?
}

/// Hosts a Paydirt form. UIKit asks the view controller to handle VoiceOver's dismiss gesture
/// (two-finger scrub), which covers focus on the UIKit text box as well as the SwiftUI elements.
final class PaydirtHostingController: UIHostingController<AnyView> {
    override func accessibilityPerformEscape() -> Bool {
        guard let close = PaydirtEscapeRelay.close else { return false }
        close()
        return true
    }
}
