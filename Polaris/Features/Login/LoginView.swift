import SwiftUI
import UIKit

/// 整页登录：顶部品牌区 + 白色表单卡。输入框用 UIKit，避免键盘把页面顶没。
struct LoginView: View {
    @EnvironmentObject private var model: AppModel

    private enum Mode: String, CaseIterable, Identifiable {
        case phone, token
        var id: String { rawValue }
        var title: String { self == .phone ? "手机号" : "Token" }
    }

    @State private var mode: Mode = .phone
    @State private var phone = UserDefaults.standard.string(forKey: "jihe.last.phone") ?? ""
    @State private var code = ""
    @State private var token = ""
    @State private var countdown = 0
    @State private var sending = false
    @State private var submitting = false
    @State private var message: String?
    @State private var countdownTask: Task<Void, Never>?
    @State private var showDisclaimer = false
    @Namespace private var modePill

    private var phoneValid: Bool { phone.count == 11 && phone.hasPrefix("1") }
    private var canSendCode: Bool { phoneValid && countdown == 0 && !sending }
    private var canSubmit: Bool {
        switch mode {
        case .phone: return phoneValid && code.count >= 4 && !submitting
        case .token: return token.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8 && !submitting
        }
    }

    var body: some View {
        ZStack {
            loginBackdrop
                .onTapGesture { hideKeyboard() }

            VStack(spacing: 0) {
                header
                    .padding(.top, 28)
                    .padding(.bottom, 26)

                dialog
                    .padding(.horizontal, 22)

                disclaimerFooter
                    .padding(.top, 14)

                Spacer(minLength: 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.top, 36)
        }
        .locksKeyboardAvoidance()
        .sheet(isPresented: $showDisclaimer) {
            DisclaimerSheet()
        }
        .onAppear { KeyboardAvoidance.setKeyboardRegion(false) }
        .onDisappear { KeyboardAvoidance.setKeyboardRegion(true) }
    }

    /// 登录页底部：阅读并同意免责声明（可点开全文）
    private var disclaimerFooter: some View {
        HStack(spacing: 0) {
            Text("登录即代表你已阅读并同意")
                .scaledFont(12)
                .foregroundStyle(Theme.secondary)
            Button {
                showDisclaimer = true
            } label: {
                Text("《免责声明》")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(Theme.brand)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.95, brightness: 0))
        }
        .frame(maxWidth: .infinity)
    }

    private var loginBackdrop: some View {
        ZStack(alignment: .top) {
            Theme.groupedBackground
            LinearGradient(
                colors: [
                    Theme.brand.opacity(0.18),
                    Theme.brand.opacity(0.05),
                    Color.clear
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 340)
        }
        .ignoresSafeArea()
    }

    // MARK: - 表单卡

    private var dialog: some View {
        VStack(spacing: 0) {
            modeSwitch

            Group {
                if mode == .phone {
                    phoneRows
                } else {
                    tokenRow
                }
            }
            .padding(.top, 14)

            if let message {
                Text(message)
                    .scaledFont(12, weight: .medium)
                    .foregroundStyle(AppleProColors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 10)
                    .accessibilityAddTraits(.isStaticText)
                    .onAppear {
                        UIAccessibility.post(notification: .announcement, argument: message)
                    }
            }

            PrimaryButton(
                label: submitting ? "登录中" : (mode == .phone ? "登录" : "用 Token 进入"),
                icon: submitting ? nil : "arrow.right",
                enabled: canSubmit,
                loading: submitting
            ) {
                submit()
            }
            .padding(.top, 16)

            Button {
                withAnimation(Motion.gated(Motion.spring)) {
                    model.enterLocalOnlyMode()
                }
            } label: {
                Text("暂不登录，仅使用本地设备")
                    .scaledFont(13, weight: .medium)
                    .foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle(scale: 0.98, brightness: 0))
            .padding(.top, 6)
            .accessibilityLabel("暂不登录，仅使用本地设备模式")
        }
        .padding(20)
        .frame(maxWidth: 400)
        .appleProCardSurface(radius: 22)
    }

    private var header: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Theme.surface)
                    .frame(width: 86, height: 86)
                    .shadow(color: Theme.cardShadow, radius: 22, y: 6)
                Circle()
                    .fill(Theme.brand.opacity(0.12))
                    .frame(width: 62, height: 62)
                Image("BrandMark")
                    .resizable().scaledToFit().frame(width: 52, height: 52)
            }
            Text(PolarisBrand.name)
                .font(.largeTitle.weight(.bold))
                .foregroundStyle(Theme.label)
            Text("验证手机号，或粘贴 Token 进入")
                .scaledFont(14, weight: .medium)
                .foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var modeSwitch: some View {
        HStack(spacing: 4) {
            ForEach(Mode.allCases) { item in
                Button {
                    withAnimation(Motion.gated(Motion.spring)) {
                        mode = item
                        message = nil
                    }
                } label: {
                    Text(item.title)
                        .scaledFont(14, weight: .semibold)
                        .foregroundStyle(mode == item ? AppleProColors.selectionInk : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 44)
                        .background {
                            if mode == item {
                                Capsule(style: .continuous)
                                    .fill(AppleProColors.selectionFill)
                                    .matchedGeometryEffect(id: "login-mode", in: modePill)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle(scale: 0.97, brightness: 0))
                .accessibilityAddTraits(mode == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Capsule(style: .continuous).fill(Theme.surfaceAlt.opacity(0.6)))
    }

    // MARK: - 表单行

    private var phoneRows: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "iphone")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
                    .frame(width: 20)
                LoginKitField(text: $phone, placeholder: "手机号", keyboard: .numberPad, contentType: .telephoneNumber, accessibilityLabel: "手机号")
                    .frame(height: 44)
            }
            .padding(.horizontal, 4)
            .frame(height: 48)

            HairLine(inset: 4)

            HStack(spacing: 8) {
                Image(systemName: "lock.rotation")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.tertiary)
                    .frame(width: 20)
                LoginKitField(text: $code, placeholder: "短信验证码", keyboard: .numberPad, contentType: .oneTimeCode, accessibilityLabel: "短信验证码")
                    .frame(height: 44)
                Button(action: sendCode) {
                    Text(countdown > 0 ? "\(countdown)s" : (sending ? "发送中" : "获取验证码"))
                        .scaledFont(12.5, weight: .bold)
                        .foregroundStyle(canSendCode ? Theme.brand : Theme.tertiary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(canSendCode ? Theme.brand.opacity(0.10) : Theme.surfaceAlt)
                        )
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle(scale: 0.93))
                .disabled(!canSendCode)
            }
            .padding(.horizontal, 4)
            .frame(height: 48)
        }
    }

    private var tokenRow: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "key.horizontal.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.tertiary)
                .frame(width: 20)
                .padding(.top, 14)
            LoginKitArea(text: $token, placeholder: "粘贴 access token", accessibilityLabel: "Access Token")
                .frame(height: 84)
        }
    }

    // MARK: - 动作

    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func sendCode() {
        guard canSendCode else { return }
        sending = true
        withAnimation(Motion.gated(Motion.quick)) { message = nil }
        Task {
            do {
                try await model.requestCode(phone: phone)
                startCountdown()
            } catch {
                withAnimation(Motion.gated(Motion.quick)) { message = error.localizedDescription }
            }
            sending = false
        }
    }

    private func startCountdown() {
        countdownTask?.cancel()
        countdown = 60
        countdownTask = Task {
            while countdown > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                countdown -= 1
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        hideKeyboard()
        submitting = true
        withAnimation(Motion.gated(Motion.quick)) { message = nil }
        Task {
            do {
                switch mode {
                case .phone:
                    try await model.login(phone: phone, code: code)
                    // 登录成功才记住手机号，下次进登录页直接带出
                    UserDefaults.standard.set(phone, forKey: "jihe.last.phone")
                case .token:
                    try await model.loginWithToken(token)
                    token = ""
                }
            } catch {
                withAnimation(Motion.gated(Motion.quick)) { message = error.localizedDescription }
            }
            submitting = false
        }
    }
}

private struct LoginKitField: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var keyboard: UIKeyboardType
    var contentType: UITextContentType?
    var accessibilityLabel: String? = nil

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.keyboardType = keyboard
        field.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 17))
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .label
        field.tintColor = .systemBlue
        field.borderStyle = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartDashesType = .no
        field.smartQuotesType = .no
        field.textContentType = contentType
        field.accessibilityLabel = accessibilityLabel
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        if field.text != text { field.text = text }
        field.placeholder = placeholder
        field.keyboardType = keyboard
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        @objc func changed(_ sender: UITextField) {
            text.wrappedValue = sender.text ?? ""
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            guard textField.keyboardType == .numberPad else { return true }
            let current = textField.text ?? ""
            let next = (current as NSString).replacingCharacters(in: range, with: string)
            return next.count <= 11 && next.allSatisfy(\.isNumber)
        }
    }
}

private struct LoginKitArea: UIViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var accessibilityLabel: String? = nil

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.tintColor = .systemBlue
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.textContentType = .password
        view.accessibilityLabel = accessibilityLabel
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.placeholder.text = placeholder
        view.addSubview(context.coordinator.placeholder)
        context.coordinator.placeholder.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            context.coordinator.placeholder.topAnchor.constraint(equalTo: view.topAnchor, constant: 14),
            context.coordinator.placeholder.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4)
        ])
        context.coordinator.syncPlaceholder(view)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.placeholder.text = placeholder
        if view.text != text { view.text = text }
        context.coordinator.syncPlaceholder(view)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        let placeholder = UILabel()
        init(text: Binding<String>) {
            self.text = text
            super.init()
            placeholder.font = UIFontMetrics(forTextStyle: .body)
                .scaledFont(for: .monospacedSystemFont(ofSize: 14, weight: .regular))
            placeholder.adjustsFontForContentSizeCategory = true
            placeholder.textColor = .placeholderText
        }

        func textViewDidChange(_ textView: UITextView) {
            text.wrappedValue = textView.text
            syncPlaceholder(textView)
        }

        func syncPlaceholder(_ textView: UITextView) {
            placeholder.isHidden = !textView.text.isEmpty
        }
    }
}
