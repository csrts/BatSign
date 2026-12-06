//
//  WSLockView.swift
//  Feather
//
//  Biometric lock screen.
//

import SwiftUI
import LocalAuthentication

struct WSLockView: View {
	let onUnlock: () -> Void

	@Environment(\.scenePhase) private var _scenePhase
	@State private var _isAuthenticating = false
	/// One automatic prompt per trip to the foreground. The Face ID sheet itself
	/// makes the scene inactive and active again, so without this a cancelled
	/// prompt would immediately ask again, forever. The Unlock button still works.
	@State private var _didAutoPrompt = false

	var body: some View {
		ZStack {
			BS.screen
				.ignoresSafeArea()

			VStack(spacing: 18) {
				Image(systemName: "lock.shield.fill")
					.font(.system(size: 56, weight: .light))
					.foregroundStyle(.tint)

				Text("BatSign Locked")
					.font(.title2.weight(.bold))

				Text("Unlock to continue.")
					.font(.subheadline)
					.foregroundStyle(.secondary)

				Button {
					_authenticate()
				} label: {
					HStack(spacing: 8) {
						Image(systemName: "faceid")
						Text("Unlock")
							.font(.headline)
					}
					.foregroundStyle(.white)
					.padding(.horizontal, 32)
					.frame(minHeight: 50)
					.background(
						RoundedRectangle(cornerRadius: 16, style: .continuous)
							.fill(.tint)
					)
				}
				.buttonStyle(.plain)
				.padding(.top, 8)
				.disabled(_isAuthenticating)
			}
			.padding(32)
		}
		// Face ID only shows its own sheet for an app that is active and in front.
		// Asking from `onAppear` on a cold start or on the way back from the app
		// switcher — while the scene is still inactive — is what sent people
		// straight to the passcode screen. So ask when the scene is active.
		.onAppear {
			if _scenePhase == .active { _autoPrompt() }
		}
		.onChange(of: _scenePhase) { phase in
			switch phase {
			case .active: _autoPrompt()
			case .background: _didAutoPrompt = false
			default: break
			}
		}
	}

	private func _autoPrompt() {
		guard !_didAutoPrompt else { return }
		_didAutoPrompt = true
		// One run loop later, so the cover is on screen before the sheet asks.
		DispatchQueue.main.async { _authenticate() }
	}

	private func _authenticate() {
		guard !_isAuthenticating else { return }

		let context = LAContext()
		var error: NSError?

		// Check the hardware first. With Face ID / Touch ID enrolled and allowed,
		// `.deviceOwnerAuthentication` shows the biometric prompt first and keeps
		// the passcode only as its fallback. Without biometrics it is the passcode.
		let hasBiometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
		if !hasBiometrics {
			error = nil
			guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return }
		}

		_isAuthenticating = true
		context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: .localized("Unlock BatSign")) { success, _ in
			DispatchQueue.main.async {
				_isAuthenticating = false
				if success {
					onUnlock()
				}
			}
		}
	}
}
