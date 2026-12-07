//
//  Server.swift
//  feather
//
//  Created by samara on 22.08.2024.
//  Copyright © 2024 Lakr Aream. All Rights Reserved.
//  ORIGINALLY LICENSED UNDER GPL-3.0, MODIFIED FOR USE FOR FEATHER
//

import Foundation
import Vapor
import NIOSSL
import NIOTLS
import SwiftUI
import IDeviceSwift

// MARK: - Class
class ServerInstaller: Identifiable, ObservableObject {
	let id = UUID()
	let port = Int.random(in: 4000...8000)
	private var _needsShutdown = false
	
	var packageUrl: URL?
	var app: AppInfoPresentable
	@ObservedObject var viewModel: InstallerStatusViewModel
	private var _server: Application?

	/// Why the local server is not answering, if it is not.
	///
	/// The initialiser used to `throw`, and the one place that built one did it
	/// inside a `try!` in a view's initialiser: a port that was still held by the
	/// previous install took the whole app down as the sheet opened. Binding now
	/// fails into this, and the sheet can say what happened instead.
	private(set) var startupError: Error?

	/// Whether the server came up with TLS. The install URLs are built to match,
	/// so this is not cosmetic: see `setupApp`, which is where it is set.
	var usesTLS = false

	/// Manifest metadata, copied out of `app` here on the main thread.
	///
	/// `app` is a `viewContext` object and the routes run on NIO event loops;
	/// reading it there was a cross-queue Core Data access. A nil value also used
	/// to bridge to NSNull and make the manifest serialise to empty Data.
	let manifestName: String
	let manifestIdentifier: String
	let manifestVersion: String
	/// Built once after setup — the manifest and icons never change for the
	/// lifetime of one server, and were re-rendered on every request.
	private(set) var cachedManifestData = Data()
	private(set) var cachedIconSmallData = Data()
	private(set) var cachedIconLargeData = Data()

	/// - Parameter startServer: false for the routes that never talk to the
	///   local server (sharing, the pairing-tunnel installer): nothing is bound
	///   and no event loops are spun up for them.
	init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel, startServer: Bool = true) {
		self.app = app
		self.viewModel = viewModel
		self.manifestName = app.name ?? ""
		self.manifestIdentifier = app.identifier ?? ""
		self.manifestVersion = app.version ?? ""
		guard startServer else { return }
		_setup()
		_buildCaches()
		_configureRoutes()

		// Fully Local hands installd an https link to this device. Without a
		// TLS identity the link degrades to plain http://127.0.0.1, which
		// installd will not fetch — the person sees "Cannot connect to
		// 127.0.0.1" after confirming. Say what is missing instead, and start
		// fetching an identity so the next attempt works.
		if _server != nil, getServerMethod() == 0, !usesTLS {
			startupError = NSError(
				domain: "BatSign.Installation",
				code: 13,
				userInfo: [NSLocalizedDescriptionKey: String.localized("The certificate the local install server needs is missing or expired. BatSign is downloading a new one now; try again in a moment. If it keeps failing, go to Settings → Installation and tap Update SSL Certificates.")]
			)
			if let server = _server {
				Self.shutdownDetached(server)
			}
			_server = nil
			FR.ensureUsableSSLCertificate()
			return
		}

		do {
			try _server?.server.start()
			_needsShutdown = _server != nil
		} catch {
			self.startupError = error
			// The Application was created, so it must still be shut down: Vapor
			// asserts on an un-shutdown Application in DEBUG and leaks its event
			// loop group in Release.
			if let server = _server {
				Self.shutdownDetached(server)
			}
			_server = nil
		}
	}

	private func _buildCaches() {
		cachedIconSmallData = _createIcon(57)
		cachedIconLargeData = _createIcon(512)
		cachedManifestData = (try? PropertyListSerialization.data(
			fromPropertyList: installManifest,
			format: .xml,
			options: .zero
		)) ?? .init()
	}

	/// Whether the local install server came up. The other two install routes
	/// (`idevice`) does not need it.
	var isAvailable: Bool { _server != nil }

	/// Stop serving the staged package once install has failed or timed out.
	/// Idempotent because view teardown and failure recovery can race.
	func stop() {
		_shutdownServer()
		_server = nil
		packageUrl = nil
	}
	
	deinit {
		_shutdownServer()
	}
	
	private func _setup() {
		do {
			self._server = try setupApp(port: port)
		} catch {
			// A TLS identity that is revoked or unusable is refused by
			// `setupApp` — recorded here so the install screen can say why
			// instead of sitting on a server that never came up.
			self.startupError = error
			self._server = nil
		}
	}
		
	private func _configureRoutes() {
		_server?.get("*") { [weak self] req in
			guard let self else { return Response(status: .badGateway) }
			switch req.url.path {
			case plistEndpoint.path:
				self._updateStatus(.sendingManifest)
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "text/xml",
				], body: .init(data: installManifestData))
			case displayImageSmallEndpoint.path:
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "image/png",
				], body: .init(data: displayImageSmallData))
			case displayImageLargeEndpoint.path:
				return Response(status: .ok, version: req.version, headers: [
					"Content-Type": "image/png",
				], body: .init(data: displayImageLargeData))
			case payloadEndpoint.path:
				guard let packageUrl = packageUrl else {
					return Response(status: .notFound)
				}
				
				self._updateStatus(.sendingPayload)
				
				return req.fileio.streamFile(
					at: packageUrl.path
				) { [weak self] result in
					// Weak: a strong capture here could make this NIO thread the
					// one that releases the installer, running `deinit` off-main.
					switch result {
					case .success:
						self?._updateStatus(.installing)
					case .failure(let error):
						self?._updateStatus(.broken(error))
					}

				}
			case "/install":
				var headers = HTTPHeaders()
				headers.add(name: .contentType, value: "text/html")
				return Response(status: .ok, headers: headers, body: .init(string: self.html))
			default:
				return Response(status: .notFound)
			}
		}
	}
	
	/// Serial queue the Vapor applications are torn down on.
	///
	/// `Application.shutdown()` is synchronous and, for a `.createNew` event loop
	/// group, ends in `syncShutdownGracefully` — which blocks the caller and traps
	/// if the caller is one of that group's own event loops. `deinit` can run on
	/// any thread (including a NIO one when a route handler drops the last
	/// reference), so shutdown is never done inline: the application is handed to
	/// this queue, which is neither main nor an event loop.
	private static let _shutdownQueue = DispatchQueue(label: "app.batsign.installer.shutdown", qos: .utility)

	/// Shuts an Application down off the calling thread (see `_shutdownQueue`).
	static func shutdownDetached(_ server: Application, stopServer: Bool = false) {
		_shutdownQueue.async {
			if stopServer {
				server.server.shutdown()
			}
			server.shutdown()
		}
	}

	private func _shutdownServer() {
		guard _needsShutdown, let server = _server else { return }
		
		_needsShutdown = false
		Self.shutdownDetached(server, stopServer: true)
	}
	
	private func _updateStatus(_ newStatus: InstallerStatusViewModel.InstallerStatus) {
		let viewModel = self.viewModel
		DispatchQueue.main.async {
			viewModel.status = newStatus
		}
	}
		
	func getServerMethod() -> Int {
		UserDefaults.standard.integer(forKey: "Feather.serverMethod")
	}
	
	func getIPFix() -> Bool {
		UserDefaults.standard.bool(forKey: "Feather.ipFix")
	}
}
