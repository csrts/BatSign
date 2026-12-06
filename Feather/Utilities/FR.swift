//
//  FR.swift
//  Feather
//
//  Created by samara on 22.04.2025.
//

import Foundation.NSURL
import UIKit.UIImage
import Zsign
import NimbleJSON
import AltSourceKit
import IDevice
import IDeviceSwift

	enum FR {
		static func handlePackageFile(
			_ ipa: URL,
			download: Download? = nil,
			sourceProvenance: SourceAppProvenance? = nil,
			transferID: String? = nil,
			completion: @escaping (Error?) -> Void
		) {
			Task.detached(priority: .userInitiated) {
				let handler = AppFileHandler(
					file: ipa,
					download: download,
					sourceProvenance: sourceProvenance,
					transferID: transferID
				)
			
			do {
				try await handler.copy()
				try await handler.extract()
				try await handler.move()
				try await handler.addToDatabase()
				try? await handler.clean()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				try? await handler.clean()
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	/// Main-actor entry point, because `app` and `certificate` are `viewContext`
	/// objects: the handler copies every value it needs out of them here, and the
	/// detached task below never reads one of them itself.
	@MainActor
	static func signPackageFile(
		_ app: AppInfoPresentable,
		using options: Options,
		icon: UIImage?,
		certificate: CertificatePair?,
		/// Told as the pipeline moves through its stages, for the surfaces that
		/// report what the app is doing. A caller that has nothing to report it to
		/// leaves it out.
		onStage: (@Sendable (SigningHandler.Stage) -> Void)? = nil,
		completion: @escaping (Error?) -> Void
	) {
		signPackageFile(
			app,
			using: options,
			icon: icon,
			certificate: certificate,
			onStage: onStage,
			onSigned: { error, _ in completion(error) }
		)
	}

	/// Same as above, and also hands back the uuid of the Signed row the
	/// pipeline wrote (nil on failure). Callers that need *the* app they just
	/// signed must use this uuid: the bundle identifier can be rewritten while
	/// signing, so looking the result up by identifier finds the wrong row.
	@MainActor
	static func signPackageFile(
		_ app: AppInfoPresentable,
		using options: Options,
		icon: UIImage?,
		certificate: CertificatePair?,
		onStage: (@Sendable (SigningHandler.Stage) -> Void)? = nil,
		onSigned: @escaping (Error?, String?) -> Void
	) {
		let handler = SigningHandler(app: app, certificate: certificate, options: options)
		handler.appIcon = icon
		handler.onStage = onStage
		let signedUUID = handler.signedUUID
		
		Task.detached(priority: .userInitiated) {
			do {
				try await handler.copy()
				try await handler.modify()
				try? await handler.clean()
				await MainActor.run {
					onSigned(nil, signedUUID)
				}
			} catch {
				try? await handler.clean()
				await MainActor.run {
					onSigned(error, nil)
				}
			}
		}
	}
	
	static func handleCertificateFiles(
		p12URL: URL,
		provisionURL: URL,
		p12Password: String,
		certificateName: String = "",
		isDefault: Bool = false,
		completion: @escaping (Error?) -> Void
	) {
		Task.detached(priority: .userInitiated) {
			let handler = CertificateFileHandler(
				key: p12URL,
				provision: provisionURL,
				password: p12Password,
				nickname: certificateName.isEmpty ? nil : certificateName,
				isDefault: isDefault
			)
			
			do {
				try await handler.copy()
				try await handler.addToDatabase()
				await MainActor.run {
					completion(nil)
				}
			} catch {
				await MainActor.run {
					completion(error)
				}
			}
		}
	}
	
	static func checkPasswordForCertificate(
		for key: URL,
		with password: String,
		using provision: URL
	) -> Bool {
		defer {
			password_check_fix_WHAT_THE_FUCK_free(provision.path)
		}
		
		password_check_fix_WHAT_THE_FUCK(provision.path)
		
		if (!p12_password_check(key.path, password)) {
			return false
		}
		
		return true
	}
	
	static func movePairing(_ url: URL) throws {
		let fileManager = FileManager.default
		let dest = URL(fileURLWithPath: HeartbeatManager.pairingFile())
		let staging = dest.deletingLastPathComponent()
			.appendingPathComponent(".pairing-import-\(UUID().uuidString).plist")
		let needsScopedAccess = url.startAccessingSecurityScopedResource()
		defer {
			if needsScopedAccess { url.stopAccessingSecurityScopedResource() }
			try? fileManager.removeItem(at: staging)
		}

		// Validate the document before replacing a known-good pairing record.
		let data = try Data(contentsOf: url)
		let object = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
		guard let dictionary = object as? [String: Any], !dictionary.isEmpty else {
			throw NSError(
				domain: "BatSign.PairingImport",
				code: 1,
				userInfo: [NSLocalizedDescriptionKey: String.localized("The selected file is not a valid pairing property list.")]
			)
		}
		try fileManager.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
		try data.write(to: staging, options: .atomic)

		// Ask the same native parser used by the installer to validate the exact
		// staged bytes before we swap them into the active location.
		var parsedLegacy: OpaquePointer?
		let legacyParseError = staging.path.withCString { path in
			idevice_pairing_file_read(path, &parsedLegacy)
		}
		if legacyParseError == nil, let parsedLegacy {
			idevice_pairing_file_free(parsedLegacy)
		} else {
			var parsedRSD: OpaquePointer?
			let rsdParseError = staging.path.withCString { path in
				rp_pairing_file_read(path, &parsedRSD)
			}
			if rsdParseError == nil, let parsedRSD {
				rp_pairing_file_free(parsedRSD)
			} else {
			throw NSError(
				domain: "BatSign.PairingImport",
				code: 2,
				userInfo: [NSLocalizedDescriptionKey: String.localized("The pairing record could not be read as either a legacy or Remote Pairing record. Export a fresh .mobiledevicepairing or .mobilepair file and try again.")]
			)
			}
		}

		if fileManager.fileExists(atPath: dest.path) {
			_ = try fileManager.replaceItemAt(dest, withItemAt: staging, backupItemName: nil, options: .usingNewMetadataOnly)
		} else {
			try fileManager.moveItem(at: staging, to: dest)
		}

		HeartbeatManager.shared.start(true)
	}
	
	static func handleSource(
		_ urlString: String,
		silent: Bool = false,
		competion: @escaping () -> Void
	) {
		guard let url = URL(string: urlString) else { return }
		
		NBFetchService().fetch<ASRepository>(from: url) { (result: Result<ASRepository, Error>) in
			switch result {
			case .success(let data):
				let id = data.id ?? url.absoluteString
				
				// The fetch reports back on a URLSession queue and the store's
				// context is main-queue only, so the existence check and the insert
				// both happen on main. `ASRepository` is a decoded struct, so it is
				// safe to carry across the hop on its own.
				DispatchQueue.main.async {
					if !Storage.shared.sourceExists(id) {
						Storage.shared.addSource(url, repository: data, id: id) { _ in
							competion()
						}
					} else if !silent {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: .localized("Repository already added."))
					}
				}
			case .failure(let error):
				if !silent {
					DispatchQueue.main.async {
						UIAlertController.showAlertWithOk(title: .localized("Error"), message: error.localizedDescription)
					}
				}
			}
		}
	}
	
	/// The app a callback template points at, for the confirmation: its scheme
	/// (and host, when it has one), read without substituting anything.
	private static func _callbackDestination(of template: String) -> String {
		guard let schemeEnd = template.range(of: ":") else {
			return .localized("an unknown app")
		}
		let scheme = String(template[..<schemeEnd.lowerBound])
		guard !scheme.isEmpty, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }) else {
			return .localized("an unknown app")
		}
		var rest = template[schemeEnd.upperBound...]
		if rest.hasPrefix("//") {
			rest = rest.dropFirst(2)
			let host = rest.prefix { !"/?#".contains($0) }
			if !host.isEmpty, !host.contains("$(") {
				return "\(scheme)://\(host)"
			}
		}
		return "\(scheme)://"
	}

	static func exportCertificateAndOpenUrl(using template: String) {
		// Helper that performs the export for a given certificate
		func performExport(for certificate: CertificatePair) {
			guard
				let certificateKeyFile = Storage.shared.getFile(.certificate, from: certificate),
				let certificateKeyFileData = try? Data(contentsOf: certificateKeyFile)
			else {
				return
			}
			
			let base64encodedCert = certificateKeyFileData.base64EncodedString()
			
			var allowedQueryParamAndKey = NSCharacterSet.urlQueryAllowed
			allowedQueryParamAndKey.remove(charactersIn: ";/?:@&=+$, ")
			
			guard let encodedCert = base64encodedCert.addingPercentEncoding(withAllowedCharacters: allowedQueryParamAndKey) else {
				return
			}
			
			let urlStr = template
				.replacingOccurrences(of: "$(BASE64_CERT)", with: encodedCert)
				.replacingOccurrences(of: "$(PASSWORD)", with: certificate.password ?? "")
			
			guard let callbackUrl = URL(string: urlStr) else {
				return
			}
			
			UIApplication.shared.open(callbackUrl)
		}
		
		let certificates = Storage.shared.getAllCertificates()
		guard !certificates.isEmpty else { return }
		
		DispatchQueue.main.async {
			var selectionActions: [UIAlertAction] = []
			
			for cert in certificates {
				var title: String
				let decoded = Storage.shared.getProvisionFileDecoded(for: cert)
				
				title = cert.nickname ?? decoded?.Name ?? .localized("Unknown")
				
				if let getTaskAllow = decoded?.Entitlements?["get-task-allow"]?.value as? Bool, getTaskAllow == true {
					title = "\(title) (Debug)"
				}
				
				let selectAction = UIAlertAction(title: title, style: .default) { _ in
					// The callback receives the private key *and* its password, and
					// the URL that asked for it can come from anywhere — so the
					// destination is named and the send is confirmed explicitly.
					let send = UIAlertAction(title: .localized("Send"), style: .destructive) { _ in
						performExport(for: cert)
					}
					UIAlertController.showAlertWithCancel(
						title: .localized("Send Certificate?"),
						message: .localized(
							"“%@” will receive this certificate’s private key and password. Anyone who has them can sign apps as you. Only continue if you started this from an app you trust.",
							arguments: FR._callbackDestination(of: template)
						),
						actions: [send]
					)
				}
				selectionActions.append(selectAction)
			}
			
			UIAlertController.showAlertWithCancel(
				title: .localized("Export Certificate"),
				message: .localized("Do you want to export your certificate to an external app? That app will be able to sign apps using your certificate."),
				style: .alert,
				actions: selectionActions
			)
		}
	}
}
