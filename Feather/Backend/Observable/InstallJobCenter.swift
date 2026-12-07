//
//  InstallJobCenter.swift
//  Feather
//
//  The state of one install, as a drawer shows it.
//
//  The automatic pipeline (URL import → sign → install) and the manual
//  install drawer both describe the same ten steps; this is the one model
//  they are written to. Nothing here starts work: AutoSignManager, the
//  install watcher and the manual drawer report into it, and the views only
//  observe it. Main-thread only.
//

import Foundation
import Combine
import UIKit
import CoreImage
import CoreData
import OSLog
import IDeviceSwift

// MARK: - Steps

/// The steps an install walks through, in the order the drawer lists them.
enum InstallStepKind: String, CaseIterable, Sendable {
	case download
	case unpack
	case certificate
	case identifier
	case modify
	case sign
	case seal
	case package
	case handOff
	case install

	/// The step's name once it has run. See `title(for:)` for the name a
	/// row shows in a given state.
	var title: String {
		switch self {
		case .download: return .localized("Download IPA")
		case .unpack: return .localized("Unpack the package")
		case .certificate: return .localized("Read certificate and profile")
		case .identifier: return .localized("Apply bundle ID rules")
		case .modify: return .localized("Modify the app")
		case .sign: return .localized("Sign")
		case .seal: return .localized("Seal the signature")
		case .package: return .localized("Package")
		case .handOff: return .localized("Hand to iOS")
		case .install: return .localized("Installation complete")
		}
	}

	/// The step's name while it runs.
	var runningTitle: String {
		switch self {
		case .download: return .localized("Downloading IPA")
		case .unpack: return .localized("Unpacking")
		case .certificate: return .localized("Reading certificate")
		case .identifier: return .localized("Applying bundle ID rules")
		case .modify: return .localized("Modifying the app")
		case .sign: return .localized("Signing the app")
		case .seal: return .localized("Sealing the signature")
		case .package: return .localized("Packaging the app")
		case .handOff: return .localized("Handing to iOS")
		case .install: return .localized("Waiting for iOS to install")
		}
	}

	/// The name a row shows in a given state. The last step is only
	/// "Installation complete" once it is: while it runs (or waits) it is
	/// iOS that is installing, and the row says so.
	func title(for state: InstallStep.State) -> String {
		guard self == .install else { return title }
		switch state {
		case .done: return title
		case .failed: return .localized("Install")
		case .pending, .running, .skipped: return .localized("Waiting for iOS to install")
		}
	}

	/// The drawer's stage line while this step runs. "Installing" only for
	/// the hand-off; the last step says what it is: waiting for iOS.
	var stageTitle: String {
		switch self {
		case .download: return .localized("Downloading")
		case .sign: return .localized("Signing in progress")
		case .handOff: return .localized("Installing")
		case .install: return .localized("Waiting for iOS to install")
		default: return runningTitle
		}
	}

	/// How much of the overall ring this step is worth (relative).
	var weight: Double {
		switch self {
		// Everything before the last step adds up to 0.90, so a job waiting
		// for iOS reads 90–99%, never 100% (see `progress`).
		case .download: return 0.30
		case .unpack: return 0.05
		case .certificate: return 0.02
		case .identifier: return 0.01
		case .modify: return 0.10
		case .sign: return 0.22
		case .seal: return 0.04
		case .package: return 0.11
		case .handOff: return 0.05
		case .install: return 0.10
		}
	}

	/// Steps of a job the automatic pipeline runs.
	static let automatic: [InstallStepKind] = allCases
	/// Steps of a manual install of an app that is already in the Library.
	static let manual: [InstallStepKind] = [.package, .handOff, .install]
}

/// One row of the drawer's log.
struct InstallStep: Identifiable, Equatable {
	enum State: Equatable {
		case pending
		case running
		case done
		case failed
		/// Not part of this job (a renewal has no download, for instance).
		case skipped
	}

	let kind: InstallStepKind
	var state: State = .pending
	var startedAt: Date?
	var endedAt: Date?
	/// The secondary line under the step: a size, a certificate, a reason.
	var detail: String?

	var id: String { kind.rawValue }

	/// The row's name in its current state.
	var displayTitle: String { kind.title(for: state) }

	var duration: TimeInterval? {
		guard let startedAt else { return nil }
		return (endedAt ?? Date()).timeIntervalSince(startedAt)
	}
}

// MARK: - A job

@MainActor
final class InstallJob: ObservableObject, Identifiable {
	enum Kind {
		case automatic
		case manual
	}

	enum Outcome: Equatable {
		case running
		case completed
		case failed(String)
		/// A download that ended in the Library and is not being signed now
		/// (held in the tray, or automatic signing is off).
		case imported
	}

	/// Where the transfer behind step 1 is, for the stage line.
	enum DownloadPhase: Equatable {
		case connecting
		case transferring
		case waitingForNetwork
		case retrying
	}

	let id: String
	let kind: Kind
	/// The Library row the job signs (imported source), for the automatic
	/// pipeline. Nil for a job that starts as a download, until the download
	/// is unpacked into a row (`adoptImport(appUUID:)`).
	private(set) var appUUID: String?
	/// A run of several apps shares one group, so one swipe-down hides the
	/// drawer for the whole run.
	let groupID: String
	let createdAt = Date()

	@Published var appName: String
	@Published var version: String?
	/// Every bundle id this job has been known by; the last is the one it is
	/// installed as (signing can rewrite it).
	@Published private(set) var bundleIDs: [String] = []
	/// The Signed row the job produced, once it exists.
	@Published var signedUUID: String?
	/// The app's uuid directory, for the icon. A URL, not the managed object:
	/// the row can be deleted (retirement) while the drawer still shows it.
	@Published private(set) var iconDirectory: URL?
	@Published private(set) var steps: [InstallStep]
	@Published private(set) var outcome: Outcome = .running
	/// The running step's own fraction, when it has one.
	@Published private(set) var runningFraction: Double?
	@Published private(set) var finishedAt: Date?
	/// "2 of 5" for a job that is one app of a run.
	@Published var runPosition: String?
	/// An icon to show instead of loading one from `iconDirectory` (the demo).
	@Published var presetIcon: UIImage?
	/// The icon's dominant colour, for the icon's shadow. Nil until the icon
	/// has been read (and for a job with no icon).
	@Published private(set) var iconColor: UIColor?
	/// Two or three colours from the icon, for the drawer's background.
	@Published private(set) var iconPalette: InstallIconPalette?
	private var _isReadingIconColor = false


	// MARK: The download (step 1)

	/// The transfer this job started as, for a job that began with a download.
	private(set) var download: Download?
	private(set) var downloadID: String?
	/// Where the transfer is while step 1 runs.
	@Published private(set) var downloadPhase: DownloadPhase?
	/// The live line while step 1 runs: "6.1 MB/s · about 9 s" (or the
	/// sizes before there is a speed), refreshed once a second.
	@Published private(set) var downloadLine: String?
	/// The download failed and can be picked up from the bytes it has.
	@Published private(set) var downloadCanResume = false
	private var _downloadObservers: Set<AnyCancellable> = []
	private var _downloadLineStamp: Date = .distantPast
	private var _downloadLineTask: Task<Void, Never>?
	private static let downloadLineInterval: TimeInterval = 1

	/// The user pressed Cancel. Work that cannot be stopped halfway (signing)
	/// finishes, and nothing after it is started.
	private(set) var isCancelRequested = false

	private var _observers: Set<AnyCancellable> = []

	init(
		kind: Kind,
		appUUID: String?,
		name: String,
		bundleID: String?,
		version: String? = nil,
		groupID: String? = nil
	) {
		let newID = UUID().uuidString
		self.id = newID
		self.kind = kind
		self.appUUID = appUUID
		self.groupID = groupID ?? newID
		self.appName = name
		self.version = version
		let kinds = kind == .automatic ? InstallStepKind.automatic : InstallStepKind.manual
		self.steps = kinds.map { InstallStep(kind: $0) }
		if let bundleID, !bundleID.isEmpty { self.bundleIDs = [bundleID] }
	}

	// MARK: Reading

	var bundleID: String? { bundleIDs.last }
	var isFinished: Bool { outcome != .running }
	var isCompleted: Bool { outcome == .completed }
	var isImported: Bool { outcome == .imported }
	/// Installed, or (for a download only) in the Library: an ending that
	/// puts itself away.
	var endedWell: Bool { isCompleted || isImported }

	var failureReason: String? {
		if case let .failed(reason) = outcome { return reason }
		return nil
	}

	func matches(bundleID: String) -> Bool {
		bundleIDs.contains(bundleID)
	}

	/// The step the job is on: the running one, else the first not yet run.
	var currentStep: InstallStep? {
		steps.first(where: { $0.state == .running || $0.state == .failed })
			?? steps.first(where: { $0.state == .pending })
	}

	/// 1-based position of the current step, and the count.
	var currentPosition: (index: Int, count: Int) {
		guard let current = currentStep,
			  let index = steps.firstIndex(where: { $0.kind == current.kind }) else {
			return (steps.count, steps.count)
		}
		return (index + 1, steps.count)
	}

	/// Overall progress, 0…1, for the ring and the percentage. Never 1 while
	/// the job is still running: only an install that landed is 100%.
	var progress: Double {
		if endedWell { return 1 }
		// Waiting for iOS: 90–99% whatever came before (a manual install has
		// only three steps), never 100% until it has landed.
		if outcome == .running, isRunning(.install) {
			return 0.90 + 0.09 * min(max(runningFraction ?? 0, 0), 1)
		}
		let total = steps.reduce(0) { $0 + $1.kind.weight }
		guard total > 0 else { return 0 }
		var done = 0.0
		for step in steps {
			switch step.state {
			case .done, .skipped:
				done += step.kind.weight
			case .running:
				done += step.kind.weight * min(max(runningFraction ?? 0, 0), 1)
			case .pending, .failed:
				break
			}
		}
		return min(max(done / total, 0), outcome == .running ? 0.99 : 1)
	}

	/// How long the job has run (until it finished).
	func elapsed(at now: Date = Date()) -> TimeInterval {
		let start = steps.compactMap(\.startedAt).min() ?? createdAt
		return max(0, (finishedAt ?? now).timeIntervalSince(start))
	}

	/// The key the drawer remembers this app by (the log hint's count).
	var appKey: String {
		bundleIDs.first ?? appName
	}

	// MARK: Icon colours

	/// The drawer has an icon for this job: work out its palette once, off the
	/// main thread (32×32 k-means, see `InstallIconPalette.extract`), and keep
	/// it by bundle id + version across launches.
	func noteIcon(_ image: UIImage) {
		guard iconPalette == nil, !_isReadingIconColor else { return }
		let key = presetIcon != nil
			? "preset:\(id)"
			: "\(bundleIDs.first ?? appName)|\(version ?? "")"
		if let cached = InstallPaletteCache.palette(for: key) {
			_apply(cached)
			return
		}
		guard let cgImage = image.cgImage else { return }
		_isReadingIconColor = true
		Task { [weak self] in
			let palette = await Task.detached(priority: .utility) {
				InstallIconPalette.extract(from: cgImage)
			}.value
			guard let self else { return }
			self._isReadingIconColor = false
			guard let palette else { return }
			InstallPaletteCache.store(palette, for: key, persist: !key.hasPrefix("preset:"))
			self._apply(palette)
		}
	}

	private func _apply(_ palette: InstallIconPalette) {
		iconPalette = palette
		iconColor = palette.dominant.uiColor
	}

	// MARK: Identity

	func addBundleID(_ identifier: String?) {
		guard let identifier, !identifier.isEmpty else { return }
		bundleIDs.removeAll { $0 == identifier }
		bundleIDs.append(identifier)
	}

	/// Remember where the app's icon lives. Reads the managed object here, on
	/// the main actor, and keeps only values.
	func adoptDetails(from app: AppInfoPresentable) {
		if let directory = Storage.shared.getUuidDirectory(for: app) {
			iconDirectory = directory
		}
		if let name = app.name, !name.isEmpty { appName = name }
		if let version = app.version, !version.isEmpty { self.version = version }
		addBundleID(app.identifier)
	}

	/// The download this job started as has been unpacked into a Library row:
	/// from here on the job is that row's, and the signing pipeline finds it
	/// by the row's uuid (`InstallJobCenter.begin`).
	func adoptImport(appUUID: String) {
		if self.appUUID == nil { self.appUUID = appUUID }
	}

	// MARK: Following a download (step 1)

	/// Follow a transfer as this job's first step. The publishers fire on
	/// main (the manager hops there); everything is applied on main.
	func attach(download: Download) {
		self.download = download
		downloadID = download.id
		if appName.isEmpty || appName == "App" { appName = download.cardName }
		addBundleID(download.bundleID)
		_downloadObservers.removeAll()

		download.$state
			.receive(on: DispatchQueue.main)
			.sink { [weak self] state in
				MainActor.assumeIsolated { self?._downloadStateChanged(state) }
			}
			.store(in: &_downloadObservers)

		download.$bytesDownloaded
			.combineLatest(download.$totalBytes)
			.receive(on: DispatchQueue.main)
			.sink { [weak self] _ in
				MainActor.assumeIsolated { self?._downloadMoved() }
			}
			.store(in: &_downloadObservers)

		download.$unpackageProgress
			.receive(on: DispatchQueue.main)
			.sink { [weak self] fraction in
				MainActor.assumeIsolated {
					guard let self, self.isRunning(.unpack), fraction > 0 else { return }
					self.setFraction(fraction)
				}
			}
			.store(in: &_downloadObservers)
	}

	/// The transfer is over (unpacked and handed on): stop following it.
	func detachDownload() {
		_downloadObservers.removeAll()
		_downloadLineTask?.cancel()
		_downloadLineTask = nil
		downloadPhase = nil
	}

	private func _downloadStateChanged(_ state: Download.TransferState) {
		guard let download else { return }
		switch state {
		case .downloading:
			// Picked up again (Continue, or Get tapped a second time) after
			// it failed: the same job carries on from step 1.
			if case .failed = outcome, steps.first?.state == .failed {
				reopen(from: .download)
				InstallJobCenter.shared.show(self, force: true)
			}
			guard !isFinished else { return }
			if steps.first?.state == .pending { start(.download) }
			if isRunning(.download) {
				downloadPhase = download.bytesDownloaded > 0 ? .transferring : .connecting
				_refreshDownloadLine(force: true)
			}
		case .waitingForNetwork:
			guard isRunning(.download) else { return }
			downloadPhase = .waitingForNetwork
			_refreshDownloadLine(force: true)
		case .retrying:
			guard isRunning(.download) else { return }
			downloadPhase = .retrying
			_refreshDownloadLine(force: true)
		case .completed:
			// The import routes the job on from here (unpack → sign, or the
			// Library); nothing more to read off the transfer.
			if isRunning(.download) { finish(.download, detail: _downloadSummary()) }
		case let .failed(reason, bytes, canResume):
			// Only a failure of the transfer or the unpacking is this job's;
			// a stale report after signing began is not.
			guard !isFinished, isRunning(.download) || isRunning(.unpack) || steps.first?.state == .pending else { return }
			downloadPhase = nil
			downloadCanResume = canResume && (isRunning(.download) || steps.first?.state == .pending)
			var text = reason
			if downloadCanResume {
				text = bytes > 0
					? .localized("%@ · %@ downloaded, can resume", arguments: reason, Download.byteFormatter.string(fromByteCount: bytes))
					: .localized("%@ · can resume", arguments: reason)
			}
			fail(text)
		}
	}

	private func _downloadMoved() {
		guard let download, isRunning(.download) else { return }
		let total = download.expectedBytes
		if total > 0 {
			setFraction(Double(download.bytesDownloaded) / Double(total))
		}
		if download.bytesDownloaded > 0, downloadPhase == .connecting || downloadPhase == nil {
			downloadPhase = .transferring
		}
		_refreshDownloadLine(force: false)
	}

	/// The live line, no more than once a second while bytes move, so the
	/// numbers do not flicker. A throttled update is delayed, never lost.
	private func _refreshDownloadLine(force: Bool) {
		let elapsed = Date().timeIntervalSince(_downloadLineStamp)
		if force || elapsed >= Self.downloadLineInterval {
			_downloadLineTask?.cancel()
			_downloadLineTask = nil
			_writeDownloadLine()
			return
		}
		guard _downloadLineTask == nil else { return }
		let wait = Self.downloadLineInterval - elapsed
		_downloadLineTask = Task { @MainActor [weak self] in
			try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
			guard !Task.isCancelled, let self else { return }
			self._downloadLineTask = nil
			self._writeDownloadLine()
		}
	}

	private func _writeDownloadLine() {
		_downloadLineStamp = Date()
		guard let download, isRunning(.download) else { return }
		let line = Self.downloadLine(for: download, phase: downloadPhase)
		if downloadLine != line { downloadLine = line }
		setDetail(.download, Self.downloadDetail(for: download, phase: downloadPhase))
	}

	/// The drawer's live line: "6.1 MB/s · about 9 s"; the sizes until
	/// there is a speed to give.
	static func downloadLine(for download: Download, phase: DownloadPhase?) -> String {
		switch phase {
		case .waitingForNetwork: return .localized("Waiting for the network…")
		case .retrying: return .localized("Reconnecting…")
		default: break
		}
		if download.rateIsCurrent, download.bytesPerSecond > 1024 {
			var parts = [InstallDownloadFormat.speed(download.bytesPerSecond)]
			if let eta = download.etaSeconds, eta >= 0.5 {
				parts.append(InstallDownloadFormat.eta(eta))
			}
			return parts.joined(separator: " · ")
		}
		return _sizes(download) ?? .localized("Connecting…")
	}

	/// The log row's detail: "88 / 142 MB · 6.1 MB/s".
	static func downloadDetail(for download: Download, phase: DownloadPhase?) -> String {
		switch phase {
		case .waitingForNetwork: return .localized("Waiting for the network…")
		case .retrying: return .localized("Reconnecting…")
		default: break
		}
		guard let sizes = _sizes(download) else { return .localized("Connecting…") }
		if download.rateIsCurrent, download.bytesPerSecond > 1024 {
			return sizes + " · " + InstallDownloadFormat.speed(download.bytesPerSecond)
		}
		return sizes
	}

	private static func _sizes(_ download: Download) -> String? {
		let done = download.bytesDownloaded
		let total = download.expectedBytes
		guard total > 0 || done > 0 else { return nil }
		return total > 0
			? InstallDownloadFormat.sizes(done: done, total: total)
			: Download.byteFormatter.string(fromByteCount: done)
	}

	/// "142 MB · average 17 MB/s", for step 1 once it is done.
	private func _downloadSummary() -> String? {
		guard let download else { return nil }
		let bytes = download.bytesDownloaded > 0 ? download.bytesDownloaded : download.expectedBytes
		guard bytes > 0 else { return nil }
		let size = Download.byteFormatter.string(fromByteCount: bytes)
		if let start = steps.first?.startedAt {
			let seconds = Date().timeIntervalSince(start)
			if seconds > 0.5 {
				let rate = Download.byteFormatter.string(fromByteCount: Int64(Double(bytes) / seconds))
				return .localized("%@ · average %@/s", arguments: size, rate)
			}
		}
		return size
	}

	/// Step 1 is over: the package is being unpacked.
	func noteDownloadDelivered() {
		let summary = _downloadSummary()
		if isRunning(.download) || steps.first?.state == .pending {
			finish(.download, detail: summary)
		} else if let summary, hasFinished(.download) {
			setDetail(.download, summary)
		}
		downloadPhase = nil
		downloadLine = nil
	}



	// MARK: Writing steps

	private func _index(_ kind: InstallStepKind) -> Int? {
		steps.firstIndex(where: { $0.kind == kind })
	}

	/// Begin a step. Steps before it that are still running are done; steps
	/// before it that never ran are skipped.
	func start(_ kind: InstallStepKind, detail: String? = nil) {
		guard !isFinished, let index = _index(kind) else { return }
		// Never backwards: a report that arrives late (a stage hopped to main
		// after the next one began) does not reopen a step that has ended, nor
		// one that a later step has already followed.
		let state = steps[index].state
		guard state == .pending || state == .running,
			  !steps[(index + 1)...].contains(where: { $0.state != .pending }) else {
			if state == .running, let detail { steps[index].detail = detail }
			return
		}
		let now = Date()
		for earlier in steps.indices where earlier < index {
			switch steps[earlier].state {
			case .running:
				steps[earlier].state = .done
				steps[earlier].endedAt = now
			case .pending:
				steps[earlier].state = .skipped
			default:
				break
			}
		}
		if steps[index].state != .running {
			steps[index].state = .running
			steps[index].startedAt = now
			steps[index].endedAt = nil
			runningFraction = nil
		}
		if let detail { steps[index].detail = detail }
	}

	/// A step ended well.
	func finish(_ kind: InstallStepKind, detail: String? = nil) {
		guard !isFinished, let index = _index(kind) else { return }
		guard steps[index].state == .pending || steps[index].state == .running else {
			if let detail { steps[index].detail = detail }
			return
		}
		if steps[index].state == .pending {
			start(kind)
		}
		let now = Date()
		steps[index].state = .done
		if steps[index].startedAt == nil { steps[index].startedAt = now }
		steps[index].endedAt = now
		if let detail { steps[index].detail = detail }
		runningFraction = nil
	}

	/// A step that already happened, with its own timing (the download and
	/// unpacking run before the job exists).
	func record(_ kind: InstallStepKind, start: Date?, end: Date?, detail: String?) {
		guard let index = _index(kind), steps[index].state == .pending else { return }
		steps[index].state = .done
		steps[index].startedAt = start ?? end
		steps[index].endedAt = end ?? start
		steps[index].detail = detail
	}

	func setDetail(_ kind: InstallStepKind, _ detail: String?) {
		guard let index = _index(kind) else { return }
		steps[index].detail = detail
	}

	/// The running step's fraction; nil for "no number".
	func setFraction(_ fraction: Double?) {
		guard !isFinished else { return }
		runningFraction = fraction.map { min(max($0, 0), 1) }
	}

	func isRunning(_ kind: InstallStepKind) -> Bool {
		steps.first(where: { $0.kind == kind })?.state == .running
	}

	func hasFinished(_ kind: InstallStepKind) -> Bool {
		let state = steps.first(where: { $0.kind == kind })?.state
		return state == .done || state == .skipped
	}

	// MARK: Endings

	/// The app is installed.
	///
	/// Allowed after a failure for the automatic pipeline: a payload stream
	/// that broke can still be retried by installd, and the landing is the
	/// stronger fact.
	func complete() {
		if case .failed = outcome, kind == .manual { return }
		guard outcome != .completed else { return }
		let now = Date()
		for index in steps.indices {
			switch steps[index].state {
			case .running:
				steps[index].state = .done
				steps[index].endedAt = now
			case .failed:
				// A broken stream installd recovered from: the landing is the
				// stronger fact, and the old reason no longer applies.
				steps[index].state = .done
				steps[index].endedAt = now
				steps[index].detail = nil
			case .pending:
				steps[index].state = steps[index].kind == .install ? .done : .skipped
				if steps[index].kind == .install {
					steps[index].startedAt = steps[index].startedAt ?? now
					steps[index].endedAt = now
				}
			default:
				break
			}
		}
		if let index = _index(.install), steps[index].state == .done {
			steps[index].detail = nil
		}
		runningFraction = 1
		outcome = .completed
		finishedAt = now
		_observers.removeAll()
		InstallJobCenter.shared.jobDidFinish(self)
	}

	/// The job stopped. The step it stopped on carries the reason.
	func fail(_ reason: String) {
		guard !isFinished else { return }
		let now = Date()
		let index = steps.firstIndex(where: { $0.state == .running })
			?? steps.firstIndex(where: { $0.state == .pending })
		if let index {
			steps[index].state = .failed
			if steps[index].startedAt == nil { steps[index].startedAt = now }
			steps[index].endedAt = now
			steps[index].detail = reason
		}
		outcome = .failed(reason)
		finishedAt = now
		runningFraction = nil
		_observers.removeAll()
		InstallJobCenter.shared.jobDidFinish(self)
	}

	/// A download that ended in the Library and is not being signed now: the
	/// drawer says "Added to Library" and puts itself away. Steps 3–10 stay
	/// not started.
	func endAsImported() {
		guard !isFinished else { return }
		let now = Date()
		for index in steps.indices where steps[index].state == .running {
			steps[index].state = .done
			steps[index].endedAt = now
		}
		detachDownload()
		runningFraction = nil
		outcome = .imported
		finishedAt = now
		_observers.removeAll()
		InstallJobCenter.shared.jobDidFinish(self)
	}

	func requestCancel() {
		isCancelRequested = true
	}

	/// Open the job again from `kind` on, for a retry.
	func reopen(from kind: InstallStepKind) {
		guard let from = _index(kind) else { return }
		for index in steps.indices where index >= from {
			steps[index] = InstallStep(kind: steps[index].kind)
		}
		for index in steps.indices where index < from && steps[index].state == .failed {
			steps[index].state = .done
		}
		isCancelRequested = false
		downloadCanResume = false
		_observers.removeAll()
		outcome = .running
		finishedAt = nil
		runningFraction = nil
	}

	// MARK: Following an installer

	/// Follow an installer's status model. The publishers fire on whatever
	/// thread the installer is on; everything is hopped to main here.
	func observe(_ viewModel: InstallerStatusViewModel) {
		viewModel.$status
			.receive(on: DispatchQueue.main)
			.sink { [weak self] status in
				MainActor.assumeIsolated { self?._apply(status) }
			}
			.store(in: &_observers)

		viewModel.$packageProgress
			.receive(on: DispatchQueue.main)
			.sink { [weak self] fraction in
				MainActor.assumeIsolated {
					guard let self, self.isRunning(.package), fraction > 0 else { return }
					self.setFraction(fraction)
				}
			}
			.store(in: &_observers)

		viewModel.$uploadProgress
			.receive(on: DispatchQueue.main)
			.sink { [weak self] fraction in
				MainActor.assumeIsolated {
					guard let self, fraction > 0, !self.isFinished, self.hasFinished(.package) else { return }
					self.start(.handOff)
					self.setFraction(fraction)
					self.setDetail(.handOff, .localized("Sending to the device %ld%%", arguments: Int(fraction * 100)))
				}
			}
			.store(in: &_observers)

		viewModel.$installProgress
			.receive(on: DispatchQueue.main)
			.sink { [weak self] fraction in
				MainActor.assumeIsolated {
					guard let self, fraction > 0, !self.isFinished else { return }
					self.noteInstallFraction(fraction)
				}
			}
			.store(in: &_observers)
	}

	private func _apply(_ status: InstallerStatusViewModel.InstallerStatus) {
		switch status {
		case .none:
			break
		case .ready:
			start(.handOff, detail: .localized("Local install server ready"))
		case .sendingManifest:
			start(.handOff, detail: .localized("iOS asked for the install manifest"))
		case .sendingPayload:
			start(.handOff, detail: .localized("Sending the app to iOS"))
		case .installing:
			finish(.handOff)
			start(.install)
		case let .completed(result):
			switch result {
			case .success: complete()
			case let .failure(error): fail(error.localizedDescription)
			}
		case let .broken(error):
			fail(error.localizedDescription)
		}
	}

	/// The system's own install fraction (nil when it reports none).
	func noteInstallFraction(_ fraction: Double?) {
		guard !isFinished else { return }
		if !isRunning(.install) {
			finish(.handOff)
			start(.install)
		}
		setFraction(fraction)
		if let fraction {
			setDetail(.install, "\(Int((fraction * 100).rounded()))%")
		} else {
			setDetail(.install, .localized("Finishing…"))
		}
	}

	#if DEBUG
	/// For the demo: pretend a fraction without the install step.
	func debugSetFraction(_ fraction: Double) { setFraction(fraction) }
	#endif
}

// MARK: - The center

@MainActor
final class InstallJobCenter: ObservableObject {
	static let shared = InstallJobCenter()

	private static let log = Logger(subsystem: "app.batsign.ios", category: "install")

	/// The job the drawer shows.
	@Published private(set) var drawerJob: InstallJob?

	/// Recent automatic jobs, newest last. Published for the drawer's
	/// "N more".
	@Published private(set) var jobs: [InstallJob] = []

	/// What happened before a job existed: the download and the unpacking,
	/// keyed by the imported row's uuid.
	private struct Prelude {
		var downloadStarted: Date?
		var downloadEnded: Date?
		var bytes: Int64?
		var unpackStarted: Date?
		var unpackEnded: Date?
		var noted = Date()
	}

	private var _preludes: [String: Prelude] = [:]
	private var _unpackStarts: [String: Date] = [:]

	private var _downloadObserver: AnyCancellable?
	private var _followedDownloadIDs: Set<String> = []

	private init() {}

	// MARK: Downloads (step 1)

	/// Start following the download manager: every download the user asked
	/// for by hand (Import from URL, a store's Get, a manual update) becomes
	/// a job at once, with the drawer up on step 1. Called once, at launch.
	func followDownloads() {
		guard _downloadObserver == nil else { return }
		_downloadObserver = DownloadManager.shared.$downloads
			.receive(on: DispatchQueue.main)
			.sink { [weak self] list in
				MainActor.assumeIsolated { self?._syncDownloads(list) }
			}
	}

	/// The job that started as this transfer, if any.
	func job(downloadID: String) -> InstallJob? {
		jobs.last(where: { $0.downloadID == downloadID })
	}

	private func _syncDownloads(_ list: [Download]) {
		let manager = DownloadManager.shared
		let manual = list.filter { manager.isManualDownload($0.id) && !$0.onlyArchiving }
		let current = Set(manual.map(\.id))

		for download in manual where job(downloadID: download.id) == nil {
			let job = InstallJob(
				kind: .automatic,
				appUUID: nil,
				name: download.cardName,
				bundleID: download.bundleID
			)
			// A manual update knows its Library row, and the row has the icon.
			if let app = Self.libraryApp(forTransfer: download.id) {
				job.adoptDetails(from: app)
				job.appName = download.cardName
			}
			job.attach(download: download)
			_append(job)
			Self.log.notice("drawer: download \(download.id.prefix(8), privacy: .public) is step 1 of a job for \(job.appName, privacy: .public)")
			_show(job, force: false)
		}

		// A transfer that left the list without finishing or failing was
		// cancelled (by the drawer, or anywhere else): its job ends too. Looked
		// at a moment later, so a failure or a delivery has had time to land.
		let gone = _followedDownloadIDs.subtracting(current)
		_followedDownloadIDs = current
		guard !gone.isEmpty else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
			MainActor.assumeIsolated {
				guard let self else { return }
				for id in gone {
					guard let job = self.job(downloadID: id),
						  !job.isFinished,
						  job.isRunning(.download),
						  let download = job.download,
						  !download.state.isFailed,
						  !download.state.isCompleted,
						  !download.didStartProcessing,
						  !DownloadManager.shared.downloads.contains(where: { $0 === download }) else { continue }
					job.detachDownload()
					job.fail(.localized("Cancelled"))
				}
			}
		}
	}

	/// Manual updates are started as `BatSignManualUpdate_<library uuid>`;
	/// the Library entry behind that uuid has the icon.
	static func libraryApp(forTransfer id: String) -> AppInfoPresentable? {
		let prefix = "\(BatSignAuto.manualUpdatePrefix)_"
		guard id.hasPrefix(prefix) else { return nil }
		let uuid = String(id.dropFirst(prefix.count))
		guard !uuid.isEmpty else { return nil }
		if let imported = Storage.shared.fetchImported(uuid: uuid) { return imported }
		let context = Storage.shared.context
		let request: NSFetchRequest<Signed> = Signed.fetchRequest()
		request.predicate = NSPredicate(format: "uuid == %@", uuid)
		request.fetchLimit = 1
		return (try? context.fetch(request))?.first
	}

	/// Cancel a job from the drawer (its own button, or the "N more" menu).
	/// A download is stopped; anything after it goes to the signing queue.
	func cancel(_ job: InstallJob) {
		guard !job.isFinished else { return }
		if let download = job.download, job.isRunning(.download) || job.steps.first?.state == .pending {
			job.detachDownload()
			DownloadManager.shared.cancelDownload(download)
			job.fail(.localized("Cancelled"))
			return
		}
		AutoSignManager.shared.cancelDrawerJob(job)
	}

	// MARK: Prelude

	/// An import began unpacking. Keyed by the import's own uuid; the
	/// transfer's id links it to the job its download started.
	func noteUnpackStarted(appUUID: String, transferID: String? = nil) {
		if let transferID, let job = job(downloadID: transferID), !job.isFinished {
			job.adoptImport(appUUID: appUUID)
			job.noteDownloadDelivered()
			job.start(.unpack)
			return
		}
		_unpackStarts[appUUID] = Date()
	}

	/// An import has been unpacked and is about to be queued.
	func noteImported(appUUID: String, downloadStarted: Date?, bytes: Int64?) {
		// The download's own job: the unpacking is done, and the job waits
		// for the signing queue to adopt it (`begin`) or for the import to
		// end it (`endAsImported`).
		if let job = jobs.last(where: { $0.appUUID == appUUID && $0.downloadID != nil && !$0.isFinished }) {
			job.finish(.unpack)
			job.detachDownload()
			return
		}
		let now = Date()
		_preludes = _preludes.filter { now.timeIntervalSince($0.value.noted) < 3600 }
		_unpackStarts = _unpackStarts.filter { now.timeIntervalSince($0.value) < 3600 }
		let unpackStart = _unpackStarts.removeValue(forKey: appUUID)
		_preludes[appUUID] = Prelude(
			downloadStarted: downloadStarted,
			downloadEnded: downloadStarted == nil ? nil : (unpackStart ?? now),
			bytes: bytes,
			unpackStarted: unpackStart,
			unpackEnded: now
		)
	}

	// MARK: Jobs

	/// The automatic pipeline has started (or retried) on an app.
	///
	/// A job for the same app that is still open is the same job — a retry
	/// continues its log rather than starting a second one.
	@discardableResult
	func begin(
		appUUID: String,
		app: AppInfoPresentable,
		name: String,
		bundleID: String?,
		batch: AutoSignManager.Batch?
	) -> InstallJob {
		// The same job: a retry, or the download that brought this app in
		// (linked by the import's uuid in `noteUnpackStarted`).
		if let open = jobs.last(where: { $0.appUUID == appUUID && !$0.isFinished }),
		   !open.steps.contains(where: { $0.kind == .package && $0.state != .pending }) {
			open.adoptDetails(from: app)
			if !name.isEmpty { open.appName = name }
			open.addBundleID(bundleID)
			if let position = batch?.position { open.runPosition = position }
			_show(open, force: false)
			return open
		}

		let job = InstallJob(
			kind: .automatic,
			appUUID: appUUID,
			name: name,
			bundleID: bundleID,
			version: app.version,
			groupID: batch?.id
		)
		job.adoptDetails(from: app)
		if !name.isEmpty { job.appName = name }
		job.runPosition = batch?.position

		if let prelude = _preludes.removeValue(forKey: appUUID) {
			if prelude.downloadEnded != nil || prelude.bytes != nil {
				job.record(
					.download,
					start: prelude.downloadStarted,
					end: prelude.downloadEnded,
					detail: Self._downloadDetail(prelude)
				)
			}
			if prelude.unpackEnded != nil {
				job.record(.unpack, start: prelude.unpackStarted, end: prelude.unpackEnded, detail: nil)
			}
		}

		_append(job)
		_show(job, force: false)
		return job
	}

	/// Keep the newest jobs; never drop one that is still running.
	private func _append(_ job: InstallJob) {
		jobs.append(job)
		while jobs.count > 8, let index = jobs.firstIndex(where: { $0.isFinished && $0 !== drawerJob }) {
			jobs.remove(at: index)
		}
	}

	/// The download that brought this app in ended in the Library and is not
	/// being signed now (held in the tray, automatic signing off, or the
	/// queue refused it): "Added to Library".
	func endAsImported(appUUID: String) {
		guard let job = jobs.last(where: { $0.appUUID == appUUID && !$0.isFinished }) else { return }
		job.endAsImported()
	}

	/// A signed app that is being installed with no job behind it (the
	/// notification path after the job that built it is gone).
	@discardableResult
	func adopt(signed app: Signed) -> InstallJob {
		if let identifier = app.identifier, let job = self.job(bundleID: identifier), !job.isFinished {
			return job
		}
		let job = InstallJob(
			kind: .automatic,
			appUUID: app.uuid,
			name: app.name ?? "App",
			bundleID: app.identifier,
			version: app.version
		)
		job.adoptDetails(from: app)
		job.signedUUID = app.uuid
		// Everything up to the package was done by the job that is gone.
		job.start(.package)
		_append(job)
		_show(job, force: true)
		return job
	}

	func job(appUUID: String) -> InstallJob? {
		jobs.last(where: { $0.appUUID == appUUID && !$0.isFinished })
			?? jobs.last(where: { $0.appUUID == appUUID })
	}

	/// The newest job for a bundle id, preferring one still running.
	func job(bundleID: String?) -> InstallJob? {
		guard let bundleID, !bundleID.isEmpty else { return nil }
		return jobs.last(where: { $0.matches(bundleID: bundleID) && !$0.isFinished })
			?? jobs.last(where: { $0.matches(bundleID: bundleID) })
	}

	// MARK: Reports by bundle id (the watcher's vocabulary)

	func noteInstallProgress(bundleID: String, fraction: Double?) {
		job(bundleID: bundleID)?.noteInstallFraction(fraction)
	}

	func complete(bundleID: String) {
		guard let job = self.job(bundleID: bundleID) else { return }
		// A job that failed for a reason other than the install itself (the
		// user cancelled, signing failed) is not revived by an old build landing.
		if job.isFinished, !job.hasFinished(.package) { return }
		job.complete()
	}

	func fail(bundleID: String, reason: String) {
		guard let job = self.job(bundleID: bundleID), !job.isFinished else { return }
		job.fail(reason)
	}

	/// The automatic job ended without being handed over. Says so if nobody
	/// has yet.
	func closeIfOpen(appUUID: String, reason: String) {
		guard let job = jobs.last(where: { $0.appUUID == appUUID && !$0.isFinished }) else { return }
		job.fail(reason)
	}

	// MARK: The drawer

	/// Show a job in the drawer.
	///
	/// `force` brings the drawer back for a job the user swiped away — used
	/// when the install is asked for again on their return, which is the
	/// moment the drawer is for.
	func show(_ job: InstallJob, force: Bool) {
		_show(job, force: force)
	}

	/// The drawer shows one job at a time: the one it has keeps the drawer
	/// while it runs and the user is watching it; a new one waits its turn
	/// ("N more") and comes up when that one is done.
	private func _show(_ job: InstallJob, force: Bool) {
		if !force, let current = drawerJob, current !== job, !current.isFinished,
		   !InstallDrawerPresenter.shared.isPutAway(current) {
			objectWillChange.send()
			return
		}
		drawerJob = job
		InstallDrawerPresenter.shared.request(force: force)
	}

	/// Running jobs other than the one in the drawer, oldest first.
	var queuedJobs: [InstallJob] {
		jobs.filter { !$0.isFinished && $0 !== drawerJob }
	}

	/// The next job to show once the drawer's own is done and put away.
	/// Returns whether there was one.
	@discardableResult
	func advance() -> Bool {
		guard let next = queuedJobs.first(where: { !InstallDrawerPresenter.shared.isPutAway($0) }) else { return false }
		drawerJob = next
		return true
	}

	/// Whether the drawer is up, showing this bundle's job.
	func isDrawerShowing(bundleID: String) -> Bool {
		guard let job = drawerJob, job.matches(bundleID: bundleID) else { return false }
		return InstallDrawerPresenter.shared.isShowing
	}

	func isDrawerShowing(_ job: InstallJob?) -> Bool {
		guard let job, drawerJob === job else { return false }
		return InstallDrawerPresenter.shared.isShowing
	}

	/// Called by a job as it ends.
	fileprivate func jobDidFinish(_ job: InstallJob) {
		guard job.kind == .automatic else { return }
		// The "N more" count changes.
		objectWillChange.send()
		Self.log.notice("drawer: job for \(job.appName, privacy: .public) ended — \(job.isCompleted ? "installed" : (job.isImported ? "imported" : (job.failureReason ?? "failed")), privacy: .public)")
		if drawerJob === job {
			InstallDrawerPresenter.shared.jobDidFinish(job)
		}
	}

	/// The app is frontmost again.
	func appDidBecomeActive() {
		InstallDrawerPresenter.shared.appDidBecomeActive()
	}

	// MARK: Formatting

	private static func _downloadDetail(_ prelude: Prelude) -> String? {
		guard let bytes = prelude.bytes, bytes > 0 else { return nil }
		let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
		if let start = prelude.downloadStarted, let end = prelude.downloadEnded {
			let seconds = end.timeIntervalSince(start)
			if seconds > 0.5 {
				let rate = ByteCountFormatter.string(fromByteCount: Int64(Double(bytes) / seconds), countStyle: .file)
				return .localized("%@ · average %@/s", arguments: size, rate)
			}
		}
		return size
	}

	/// "Dev Team · 186 days left", for the certificate step.
	static func certificateDetail(_ certificate: CertificatePair?) -> String? {
		guard let certificate else { return nil }
		var parts: [String] = []
		if let nickname = certificate.nickname, !nickname.isEmpty { parts.append(nickname) }
		if let expiration = certificate.expiration {
			let days = Int(expiration.timeIntervalSinceNow / 86_400)
			parts.append(.localized("%ld days left", arguments: max(days, 0)))
		}
		return parts.isEmpty ? nil : parts.joined(separator: " · ")
	}

	// MARK: Debug

	#if DEBUG
	/// Drive a fake job through every step so the drawer can be looked at in
	/// the simulator, which cannot sign or install. `-drawerdemo`.
	///
	/// It starts as a download (a fake transfer, step 1 live), then walks
	/// unpack → … → install. `downloadOnly` ends it in the Library instead
	/// ("Added to Library"); `multi` adds two more downloads behind it, so
	/// the drawer says "2 more".
	func runDemo(fail: Bool, holdOpen: Bool, downloadOnly: Bool = false, multi: Bool = false) {
		InstallDrawerPresenter.shared.debugHoldOpen = holdOpen
		let mb: Int64 = 1_000_000
		let job = _demoDownloadJob(name: "YouTube", bundleID: "com.google.ios.youtube", version: "15.49.4", total: 142 * mb)
		job.presetIcon = Self._demoIcon(colors: [0xFF4D4D, 0xC4001A, 0xFF9F0A])
		_show(job, force: true)

		var others: [InstallJob] = []
		if multi {
			let spotify = _demoDownloadJob(name: "Spotify", bundleID: "com.spotify.client", version: "9.0.12", total: 112 * mb)
			spotify.presetIcon = Self._demoIcon(colors: [0x1DB954, 0x0C6B30, 0xB4F5C8])
			let infuse = _demoDownloadJob(name: "Infuse", bundleID: "com.firecore.infuse", version: "8.1", total: 74 * mb)
			infuse.presetIcon = Self._demoIcon(colors: [0xFF9F0A, 0xC45D00, 0x5856D6])
			others = [spotify, infuse]
		}

		func sleep(_ seconds: Double) async {
			try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
		}

		// The jobs behind it download slowly, and land in the Library.
		for (offset, other) in others.enumerated() {
			Task { @MainActor in
				await Self._demoTransfer(other, rate: Double(3 + offset) * Double(mb))
				await sleep(0.5)
				other.adoptImport(appUUID: "demo-\(UUID().uuidString)")
				other.noteDownloadDelivered()
				other.start(.unpack)
				await sleep(1.0)
				other.endAsImported()
			}
		}

		Task { @MainActor in
			await Self._demoTransfer(job, rate: 20 * Double(mb))
			job.adoptImport(appUUID: "demo-\(UUID().uuidString)")
			job.noteDownloadDelivered()
			job.start(.unpack)
			for step in 1...6 {
				job.debugSetFraction(Double(step) / 6)
				await sleep(0.25)
			}
			job.finish(.unpack)
			job.detachDownload()
			if downloadOnly {
				job.endAsImported()
				return
			}

			job.start(.certificate)
			await sleep(0.4)
			job.finish(.certificate, detail: "Dev Team · " + String.localized("%ld days left", arguments: 186))
			job.start(.identifier)
			await sleep(0.3)
			job.finish(.identifier, detail: "→ com.dev.com.google.ios.youtube")
			job.addBundleID("com.dev.com.google.ios.youtube")
			job.start(.modify)
			await sleep(2.0)
			job.start(.sign)
			await sleep(3.0)
			if fail {
				job.fail(.localized("The provisioning profile does not include this device."))
				return
			}
			job.start(.seal)
			await sleep(1.2)
			job.start(.package)
			for step in 1...10 {
				job.debugSetFraction(Double(step) / 10)
				await sleep(0.25)
			}
			job.start(.handOff, detail: .localized("Local install server ready"))
			await sleep(1.0)
			job.setDetail(.handOff, .localized("Handed to iOS — confirm the install"))
			await sleep(1.0)
			// Waiting for iOS: no fraction yet (the "tap Install" hint)…
			job.finish(.handOff)
			job.start(.install)
			await sleep(3.0)
			// …then the system's own.
			for step in 1...6 {
				job.noteInstallFraction(Double(step) / 6)
				await sleep(0.4)
			}
			job.complete()
		}
	}

	/// A job following a fake transfer that is not in the download manager.
	private func _demoDownloadJob(name: String, bundleID: String, version: String, total: Int64) -> InstallJob {
		let download = Download(
			id: "FeatherManualDownload_demo_\(name)_\(UUID().uuidString.prefix(6))",
			url: URL(string: "https://example.invalid/\(name).ipa")!,
			displayName: name,
			declaredBytes: total
		)
		download.totalBytes = total
		let job = InstallJob(kind: .automatic, appUUID: nil, name: name, bundleID: bundleID, version: version)
		job.attach(download: download)
		_append(job)
		return job
	}

	/// Move a fake transfer's bytes at `rate` until it is complete.
	private static func _demoTransfer(_ job: InstallJob, rate: Double) async {
		guard let download = job.download else { return }
		let tick = 0.25
		while download.bytesDownloaded < download.totalBytes, !job.isFinished {
			download.bytesDownloaded = min(download.totalBytes, download.bytesDownloaded + Int64(rate * tick))
			download.progress = Double(download.bytesDownloaded) / Double(download.totalBytes)
			download.noteTransfer(bytes: download.bytesDownloaded)
			try? await Task.sleep(nanoseconds: UInt64(tick * 1_000_000_000))
		}
	}

	/// A colourful tile standing in for the demo app's icon, so the drawer's
	/// icon-tinted background can be seen in the simulator.
	private static func _demoIcon(colors hex: [UInt32]) -> UIImage {
		let size = CGSize(width: 120, height: 120)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		func color(_ value: UInt32) -> CGColor {
			UIColor(
				red: CGFloat((value >> 16) & 0xFF) / 255,
				green: CGFloat((value >> 8) & 0xFF) / 255,
				blue: CGFloat(value & 0xFF) / 255,
				alpha: 1
			).cgColor
		}
		return UIGraphicsImageRenderer(size: size, format: format).image { context in
			let cg = context.cgContext
			if let gradient = CGGradient(
				colorsSpace: CGColorSpaceCreateDeviceRGB(),
				colors: [color(hex[0]), color(hex[1])] as CFArray,
				locations: [0, 1]
			) {
				cg.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
			}
			// A third colour as an accent disc, so k-means has three to find.
			if hex.count > 2 {
				cg.setFillColor(color(hex[2]))
				cg.fillEllipse(in: CGRect(x: 70, y: 70, width: 44, height: 44))
			}
			let glyph = UIImage(systemName: "play.rectangle.fill")?
				.withTintColor(.white, renderingMode: .alwaysOriginal)
			glyph?.draw(in: CGRect(x: 30, y: 36, width: 60, height: 48))
		}
	}
	#endif
}
