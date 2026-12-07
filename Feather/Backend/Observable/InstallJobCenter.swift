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

	/// The step's name once it has run (and while it is pending).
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
		case .handOff: return .localized("Hand to iOS to install")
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
		case .install: return .localized("Installing")
		}
	}

	/// The drawer's stage line while this step runs.
	var stageTitle: String {
		switch self {
		case .sign: return .localized("Signing in progress")
		default: return runningTitle
		}
	}

	/// How much of the overall ring this step is worth (relative).
	var weight: Double {
		switch self {
		case .download: return 0.10
		case .unpack: return 0.05
		case .certificate: return 0.02
		case .identifier: return 0.01
		case .modify: return 0.12
		case .sign: return 0.25
		case .seal: return 0.05
		case .package: return 0.15
		case .handOff: return 0.05
		case .install: return 0.20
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
	}

	let id: String
	let kind: Kind
	/// The Library row the job signs (imported source), for the automatic pipeline.
	let appUUID: String?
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
	/// The icon's average colour, for the drawer's ambient glow. Nil until
	/// the icon has been read (and for a job with no icon).
	@Published private(set) var iconColor: UIColor?
	private var _isReadingIconColor = false

	/// Average icon colours by icon identity, so a retry or a second job for
	/// the same app does not read the icon again.
	private static var _iconColorCache: [String: UIColor] = [:]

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

	/// Overall progress, 0…1, for the ring and the percentage.
	var progress: Double {
		if isCompleted { return 1 }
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
		return min(max(done / total, 0), 1)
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

	// MARK: Icon colour

	/// The drawer has an icon for this job: work out its average colour once,
	/// off the main thread.
	func noteIcon(_ image: UIImage) {
		guard iconColor == nil, !_isReadingIconColor else { return }
		let key = presetIcon != nil ? "preset:\(id)" : (iconDirectory?.path ?? appKey)
		if let cached = Self._iconColorCache[key] {
			iconColor = cached
			return
		}
		guard let cgImage = image.cgImage else { return }
		_isReadingIconColor = true
		Task { [weak self] in
			let color = await Task.detached(priority: .utility) {
				InstallJob.averageColor(of: cgImage)
			}.value
			guard let self else { return }
			self._isReadingIconColor = false
			guard let color else { return }
			Self._iconColorCache[key] = color
			self.iconColor = color
		}
	}

	/// The average colour of an image: Core Image's area average, one pixel.
	nonisolated static func averageColor(of image: CGImage) -> UIColor? {
		let input = CIImage(cgImage: image)
		guard let filter = CIFilter(name: "CIAreaAverage", parameters: [
			kCIInputImageKey: input,
			kCIInputExtentKey: CIVector(cgRect: input.extent),
		]), let output = filter.outputImage else { return nil }
		var pixel = [UInt8](repeating: 0, count: 4)
		let context = CIContext(options: [.workingColorSpace: NSNull(), .useSoftwareRenderer: false])
		context.render(
			output,
			toBitmap: &pixel,
			rowBytes: 4,
			bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
			format: .RGBA8,
			colorSpace: nil
		)
		let alpha = CGFloat(pixel[3]) / 255
		guard alpha > 0.05 else { return nil }
		// Premultiplied: undo it so a rounded icon's transparent corners do not
		// darken the colour.
		return UIColor(
			red: min(1, CGFloat(pixel[0]) / 255 / alpha),
			green: min(1, CGFloat(pixel[1]) / 255 / alpha),
			blue: min(1, CGFloat(pixel[2]) / 255 / alpha),
			alpha: 1
		)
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

	/// Recent automatic jobs, newest last.
	private(set) var jobs: [InstallJob] = []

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

	private init() {}

	// MARK: Prelude

	/// An import began unpacking. Keyed by the import's own uuid.
	func noteUnpackStarted(appUUID: String) {
		_unpackStarts[appUUID] = Date()
	}

	/// An import has been unpacked and is about to be queued.
	func noteImported(appUUID: String, downloadStarted: Date?, bytes: Int64?) {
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
		if let open = jobs.last(where: { $0.appUUID == appUUID && !$0.isFinished }),
		   !open.steps.contains(where: { $0.kind == .package && $0.state != .pending }) {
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

		jobs.append(job)
		if jobs.count > 8 { jobs.removeFirst(jobs.count - 8) }
		_show(job, force: false)
		return job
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
		jobs.append(job)
		if jobs.count > 8 { jobs.removeFirst(jobs.count - 8) }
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

	private func _show(_ job: InstallJob, force: Bool) {
		drawerJob = job
		InstallDrawerPresenter.shared.request(force: force)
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
		Self.log.notice("drawer: job for \(job.appName, privacy: .public) ended — \(job.isCompleted ? "installed" : (job.failureReason ?? "failed"), privacy: .public)")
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
	func runDemo(fail: Bool, holdOpen: Bool) {
		let job = InstallJob(
			kind: .automatic,
			appUUID: "demo-\(UUID().uuidString)",
			name: "YouTube",
			bundleID: "com.google.ios.youtube",
			version: "15.49.4"
		)
		job.presetIcon = Self._demoIcon()
		jobs.append(job)
		InstallDrawerPresenter.shared.debugHoldOpen = holdOpen

		func sleep(_ seconds: Double) async {
			try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
		}

		Task { @MainActor in
			await sleep(1.5)
			let downloadEnd = Date()
			job.record(
				.download,
				start: downloadEnd.addingTimeInterval(-8.1),
				end: downloadEnd,
				detail: Self._downloadDetail(Prelude(
					downloadStarted: downloadEnd.addingTimeInterval(-8.1),
					downloadEnded: downloadEnd,
					bytes: 142_000_000
				))
			)
			job.record(.unpack, start: downloadEnd, end: downloadEnd.addingTimeInterval(3.4), detail: nil)
			self._show(job, force: true)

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
			await sleep(1.5)
			for step in 1...10 {
				job.noteInstallFraction(Double(step) / 10)
				await sleep(0.4)
			}
			job.complete()
		}
	}

	/// A red tile standing in for the demo app's icon, so the drawer's ambient
	/// glow (the icon's average colour) can be seen in the simulator.
	private static func _demoIcon() -> UIImage {
		let size = CGSize(width: 120, height: 120)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		return UIGraphicsImageRenderer(size: size, format: format).image { context in
			let colors = [
				UIColor(red: 1, green: 0x4D / 255, blue: 0x4D / 255, alpha: 1).cgColor,
				UIColor(red: 0xC4 / 255, green: 0, blue: 0x1A / 255, alpha: 1).cgColor,
			] as CFArray
			if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
				context.cgContext.drawLinearGradient(
					gradient,
					start: .zero,
					end: CGPoint(x: size.width, y: size.height),
					options: []
				)
			}
			let glyph = UIImage(systemName: "play.rectangle.fill")?
				.withTintColor(.white, renderingMode: .alwaysOriginal)
			glyph?.draw(in: CGRect(x: 30, y: 36, width: 60, height: 48))
		}
	}
	#endif
}
