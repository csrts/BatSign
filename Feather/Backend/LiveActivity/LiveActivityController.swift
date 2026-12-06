//
//  LiveActivityController.swift
//  Feather
//
//  One place owns the live download status shown in the Dynamic Island and on
//  the Lock Screen.
//
//  The rules it holds itself to, because a live activity that misbehaves is
//  worse than none at all:
//
//  * One activity, ever. A second transfer updates the first rather than
//    stacking a second card into the island.
//
//  * Every phase reaches the same card. The job is handed down the pipeline
//    under two identities — the transfer is keyed by the store's own composite
//    id and the install half knows only the bundle id — and a card that ignores
//    one of its own names is a card that never updates and never goes away,
//    which is precisely how an install used to sit in the island saying
//    "Signing" for the whole install.
//
//  * One push in flight at a time, and the newest state always wins. Progress
//    arrives in bursts and ActivityKit is not instantaneous; firing a push per
//    tick and hoping they land in order is what makes an island show 40% while
//    the app is at 90%. Here a burst collapses into the single latest state,
//    which is pushed the moment the previous push returns, so the card is never
//    behind by more than one frame.
//
//  * Near real time, inside the budget. Progress ticks go out at most once a
//    second (a flat gap — it does not widen as a job ages) and only when the
//    fraction moved by half a percent or the shown byte count changed. A phase
//    change, a stage change, an error, a result, a new card and the first
//    measured value bypass the gap.
//
//  * The card moves on its own. Silent phases carry `phaseStartedAt`, which
//    the widget renders with `Text(timerInterval:)` — a timer the system ticks
//    with no push at all — and signing carries its stage index for a stepped
//    bar. There is no decorative "wave" any more: Live Activities ignore (16)
//    or cap (17+) custom animations, so it never animated anyway.
//
//  * Nothing sits in the island pretending to be live. Every state is stamped
//    with a stale date, so a card whose app died stops claiming to be moving;
//    anything left over from a previous run is ended on launch *and* on every
//    return to the foreground. While a phase has no fraction, a keep-alive
//    re-stamps it every 45 s so a long signing stretch never goes stale.
//
//  * The card goes when the work does. A result is held for as long as it takes
//    to read and no longer, and the hold is enforced by a task that is
//    deliberately short — an island left at 100% is the one thing this feature
//    must never do.
//
//  * Every ActivityKit call is asynchronous, so the controller never blocks a
//    transfer, and every call is guarded by the system's own authorisation.
//

import Foundation
import ActivityKit
import OSLog
import UIKit

@available(iOS 16.2, *)
@MainActor
final class LiveActivityController {
	static let shared = LiveActivityController()

	private var activity: Activity<DownloadActivityAttributes>?
	private var lastState: DownloadActivityAttributes.ContentState?

	/// The newest state waiting for the wire, and whether a push is already in
	/// flight. Together these are the coalescing pump: `pending` is overwritten
	/// rather than queued, so a backlog of progress ticks costs one push, not
	/// twenty.
	private var pending: DownloadActivityAttributes.ContentState?
	/// Whether the state waiting for the wire was asked to go out now.
	///
	/// Carried beside the state rather than recomputed at the pump, because the
	/// reason to hurry is the caller's and not the state's: a phase change is
	/// urgent by inspection, and a re-assertion of the phase already up — the
	/// install picking a job back up, a card revived on the way forward — is just
	/// as urgent and looks identical to a progress tick from here.
	private var pendingIsUrgent = false
	/// Whether the next push is the first reading a card has ever carried.
	///
	/// A card opens on the state it was requested with — the name, the mode, and
	/// no fraction, because nothing has been measured yet. The reading that
	/// follows, one byte-count later, is the first true number the card has, and
	/// it is not a burst: holding it behind the rate gap showed 0% for up to a
	/// second on a card whose job was already at 66%, which is the visible lag
	/// this flag removes. One extra push, at the moment the card appears.
	private var firstContentIsFree = false
	private var isPushing = false

	/// Bumped whenever the card is replaced or taken down. A drain that started
	/// against an older generation stops instead of pushing into a card that no
	/// longer exists.
	private var generation = 0

	/// Every name the card currently up answers to.
	///
	/// One job is handed down the pipeline under two identities: the transfer is
	/// keyed by the store's own composite id — the bundle id, a dot, then the
	/// package URL — and the install half knows only the bundle id. They are the
	/// same job, and a card that ignores one of its own names is a card that
	/// never updates and never goes away.
	private var aliases: Set<String> = []

	/// The multi-sign run the island's one card is walking through, and which of
	/// its apps that card is about right now.
	///
	/// A run of eight apps is one thing the user asked for, so it is one card.
	/// Left to the per-job rule below, every app of a run is a different job and
	/// the island did this for each of them in turn: end the card, start another.
	/// That is a visible blink between apps — and, worse, one start request per
	/// app against a budget that does not have room for eight, after which the
	/// system refuses the rest and the island goes quiet for the tail of a run
	/// that is still going. So the run declares itself: `runNames` is every name
	/// its apps are addressed by, and `runCurrent` is the app being worked on.
	/// While a name is current and the card carries a name from the same run, the
	/// two are one job and the card is retargeted in place — new app, new
	/// position, same card, nothing to blink.
	///
	/// `runCurrent` also settles which app a late callback belongs to. The
	/// previous app's install can land after the run has moved on, and an island
	/// card that accepted it would say "Installing" over the app now signing.
	private var runNames: Set<String> = []
	private var runCurrent: String?

	/// A card showing a terminal state, held up long enough to be read before it
	/// is taken away. Kept separate from `activity` so a new transfer can retire
	/// it at once instead of stacking a second card beside it.
	private var lingering: Activity<DownloadActivityAttributes>?
	private var pendingEnd: Task<Void, Never>?

	/// Whether the pipeline still considers a job to be running.
	///
	/// The card can leave the screen while the work carries on — the user swipes
	/// it away, or the system ends it — and when that happens there is nothing in
	/// the ActivityKit state that says whether the job is still going. This does.
	/// It is set when a card is started and cleared the moment the work ends, so
	/// a later phase can tell "the card went" from "the job went" and put one back
	/// in the first case only.
	private var jobIsActive = false

	/// The app the job without a card is for, kept so the card can be asked for
	/// again when there is a chance of being given one.
	private var lastAppID: String?

	/// Set when a card was refused for the one reason that stops being true: the
	/// app was not in the foreground.
	///
	/// ActivityKit only hands a card to a foreground app, so a job that begins
	/// while the app is in the background — an auto-update, an auto-sign, a run
	/// picked up by a continued-processing task — cannot have one, and each ask
	/// is refused. Asking again on every phase change is therefore a refusal per
	/// phase and a card for none of them: the island stays empty for the whole
	/// job and the console fills with errors that say only what the first one
	/// did. The refusal is remembered instead, the asks stop while it holds, and
	/// the card is asked for once more the next time the app comes forward —
	/// which is the first moment the system will say yes.
	private var cardNeedsForeground = false

	/// The phase a revival was last attempted for. A refused request is the
	/// system's answer, and asking it again on every tick of the same phase is
	/// neither going to change it nor free.
	private var reviveAttemptedPhase: DownloadActivityAttributes.ContentState.Phase?

	/// The keep-alive for silent phases, and whether the app is being kept up
	/// for the result take-down.
	private var keepAlive: Task<Void, Never>?
	private var isHoldingFinale = false

	/// The gap between two progress pushes. A rate limit, never a filter: a
	/// state that arrives inside the gap waits its turn (and is replaced by a
	/// newer one if one comes), so the card can be up to a second behind but is
	/// never wrong about where the job got to.
	///
	/// One flat second. The previous design widened this to 5 s after two
	/// minutes and 15 s after ten, which is what made long jobs look frozen. A
	/// push a second from a foreground or audio-kept app sits inside ActivityKit's
	/// budget; the earlier budget exhaustion came from four pushes a second.
	private let progressGap: TimeInterval = 1.0

	/// A tick that moved the fraction by less than this, with an unchanged byte
	/// line, is not worth a push.
	private let progressEpsilon: Double = 0.005

	/// The last state actually pushed, so the pump can tell a phase, stage,
	/// error or first-measurement change (urgent) from a progress tick.
	private var lastPushedState: DownloadActivityAttributes.ContentState?

	/// When the last state went out, for the pump's rate limit.
	private var lastPushedAt: Date?

	/// How long a live state is believed for. A determinate phase is re-pushed
	/// as it moves, so a card whose app died goes stale within a minute; a
	/// silent phase is re-stamped by the keep-alive every 45 s against a 90 s
	/// window.
	private let freshness: TimeInterval = 60
	private let silentFreshness: TimeInterval = 90

	/// How long a result stays up before the system dismisses it: long enough
	/// to read "Installed", longer for a failure so the reason can be read.
	private let successHold: TimeInterval = 4
	private let failureHold: TimeInterval = 8

	/// How often a silent (indeterminate) phase is re-asserted so it cannot go
	/// stale. The visible motion comes from the widget's own timer, not from
	/// this push.
	private let keepFresh: TimeInterval = 45

	/// Every push the island is handed, in the console, for measuring cadence.
	private static let pushLog = Logger(subsystem: "app.batsign.ios", category: "livecard")

	private init() {
		// A card that was held back for want of a foreground app is asked for
		// again here, because coming forward is the moment the answer changes.
		NotificationCenter.default.addObserver(
			forName: UIApplication.didBecomeActiveNotification,
			object: nil,
			queue: .main
		) { [weak self] _ in
			MainActor.assumeIsolated {
				self?.retryCardInForeground()
			}
		}
	}

	private var isAuthorised: Bool {
		ActivityAuthorizationInfo().areActivitiesEnabled
	}

	/// Whether the "no card will be drawn" refusal has been said out loud.
	///
	/// The guard is the one refusal in this file with no other trace: with Live
	/// Activities switched off, `begin` returns and the island stays empty for a
	/// whole job with nothing anywhere to say why — which reads exactly like a
	/// caller that never called. Said once per process rather than per job, and
	/// only in a debug build, because the answer does not change within a run.
	private var toldAboutAuthorisation = false

	/// Said once, from the place a missing card is born.
	private func refuseWithoutAuthorisation() -> Bool {
		guard !isAuthorised else { return false }
		#if DEBUG
		if !toldAboutAuthorisation {
			toldAboutAuthorisation = true
			Self.pushLog.notice(
				"card: refused — Live Activities are switched off for this app, so no card is drawn for any job. Nothing below this line is a layout or timing problem."
			)
		}
		#endif
		return true
	}

	// MARK: - Lifecycle

	/// Start (or retarget) the activity for a transfer.
	func begin(
		appID: String,
		appName: String,
		queued: Int = 0,
		bundleID: String? = nil,
		mode: String? = nil
	) {
		guard !refuseWithoutAuthorisation() else { return }

		// A new transfer takes the island over completely: a card still showing
		// the previous result goes now, not when its hold expires.
		retireLingering()

		// A different app taking over ends the old card first, so the island
		// never shows a name that no longer matches the bar under it.
		if let current = activity, !isSameJob(appID, as: current) {
			#if DEBUG
			Self.pushLog.notice(
				"card: taking down \(current.attributes.appID, privacy: .public) — \(appID, privacy: .public) is a different job"
			)
			#endif
			takeDown(current)
		}

		// A card already on screen for this job is this job's card, even when the
		// process that started it is gone.
		//
		// The two halves of a job are addressed differently — the transfer by the
		// store's composite id, the install by the bundle id — and a job picked
		// back up after a restart arrives with neither in hand, because the names
		// it learned died with the process that learned them. ActivityKit's own
		// list is the truth about what is up, so the card is taken back from there
		// rather than asked for a second time. Asking again is how the island ends
		// up with two cards — one of them with nobody able to reach it, sitting on
		// "Installing" for the rest of the job it describes.
		//
		// Asked before the aliases below are registered, because the aliases are
		// what tells a card apart from a different job's card, and a name
		// registered for a card that does not exist yet matches everything.
		if activity == nil, !appID.isEmpty {
			activity = _adoptJobCard(for: appID)
		}

		aliases.insert(appID)
		if let bundleID, !bundleID.isEmpty { aliases.insert(bundleID) }
		// Nothing has arrived yet, so there is no fraction to claim. The card
		// says "starting" rather than 0% until a byte count says otherwise —
		// a download whose server never declares a size would otherwise open on
		// a percentage it can never move.
		let now = Date()
		// A card that is already this job's keeps its clocks: re-asserting the
		// job must not restart the elapsed timer the user is watching.
		let carried = (activity != nil && lastState?.phase.isActive == true) ? lastState : nil
		let state = DownloadActivityAttributes.ContentState(
			phase: .downloading,
			appName: appName,
			progress: 0,
			isDeterminate: false,
			phaseStartedAt: carried?.phase == .downloading ? (carried?.phaseStartedAt ?? now) : now,
			jobStartedAt: carried?.jobStartedAt ?? now,
			mode: mode,
			queued: queued,
			runIndex: carried?.runIndex,
			runTotal: carried?.runTotal
		)

		if activity != nil {
			lastState = state
			jobIsActive = true
			enqueue(state, urgent: true)
			startKeepAlive()
			return
		}

		// No reference in hand, but the card for this very job may still be up —
		// a stale one from a suspension, or one left by a run that was killed
		// under it. Adopting it keeps the job on one card; asking for a new one
		// beside it is how the island ends up with two.
		if _adoptJobCard(for: appID) != nil {
			lastState = state
			jobIsActive = true
			reviveAttemptedPhase = nil
			enqueue(state, urgent: true)
			return
		}

		// Whatever else is up belongs to a job that is over — this job is taking
		// the island, and it does not stack its card on top of a dead one.
		let strays = Activity<DownloadActivityAttributes>.activities.filter { candidate in
			candidate.id != lingering?.id && (candidate.activityState == .stale || candidate.activityState == .active)
		}
		for stray in strays {
			end(stray, immediately: true)
		}

		if let requested = requestCard(appID: appID, state: state) {
			activity = requested
			lastState = state
			jobIsActive = true
			reviveAttemptedPhase = nil
			startKeepAlive()
		} else {
			// A refused request (authorisation, the system's own limit, or an app
			// that is not in the foreground) simply means no live card; the
			// in-app progress is unaffected. The job is still marked active and
			// its state still remembered, so the first phase change can try
			// again — and so a card refused only for want of a foreground app can
			// be asked for the moment there is one, opening on this state rather
			// than on whatever phase the job has reached by then.
			activity = nil
			lastState = state
			jobIsActive = true
		}
	}

	/// Ask the system for a card, and say so when it refuses.
	///
	/// A refusal is the one failure with no other trace: ActivityKit throws, the
	/// exception goes nowhere, and the result is an island that stays empty for a
	/// whole job with nothing in the console to explain it. It is logged here at
	/// `.error` so "the card never appeared" is a question with an answer.
	@discardableResult
	private func requestCard(
		appID: String,
		state: DownloadActivityAttributes.ContentState
	) -> Activity<DownloadActivityAttributes>? {
		// The system gives a card to a foreground app only, and that is a fact
		// this process can check for itself rather than infer from a thrown
		// error. A job that begins in the background — an auto-update, an
		// auto-sign, a run picked up by a continued-processing task — is refused
		// once per phase if it asks anyway, which is a card for none of them and
		// a console full of the same refusal. So it does not ask: the want is
		// remembered, and the ask is made again the next time the app is forward,
		// which is the first moment the system will say yes.
		guard UIApplication.shared.applicationState == .active else {
			// Said once per episode rather than once per phase, so the console
			// has the reason without having it ten times.
			let isFirstAsk = !cardNeedsForeground
			cardNeedsForeground = true
			lastAppID = appID
			if isFirstAsk {
				Self.pushLog.notice(
					"card: held back — the system gives a card to a foreground app only, so this one waits for the app to come forward rather than asking again on every phase"
				)
			}
			return nil
		}
		lastAppID = appID
		do {
			let started = try Activity.request(
				attributes: DownloadActivityAttributes(appID: appID),
				content: content(state),
				pushType: nil
			)
			#if DEBUG
			// A card is asked for at the start of a job and again whenever a phase
			// with no card up changes. Each one is a line here, so a card that is
			// being built and taken down in a loop — which is what an island that
			// blinks looks like from the inside — is visible as itself.
			Self.pushLog.notice(
				"card: started \(started.id, privacy: .public) for \(appID, privacy: .public) on \(state.phase.rawValue, privacy: .public)"
			)
			#endif
			cardNeedsForeground = false
			return started
		} catch {
			Self.pushLog.error(
				"card: request refused — \(error.localizedDescription, privacy: .public)"
			)
			return nil
		}
	}

	/// Ask for the card again, now that there is a chance of being given one.
	///
	/// The refused ask is not thrown away: the job it was for is still the job,
	/// and the state it was refused with is the state the card should open on. So
	/// the card is asked for once more on the way forward and then carries on from
	/// wherever the job has got to, which is what makes an auto-update started in
	/// the background show up on the island at all — late, but true, instead of
	/// never.
	private func retryCardInForeground() {
		guard cardNeedsForeground else { return }
		cardNeedsForeground = false

		guard isAuthorised, jobIsActive, activity == nil, let state = lastState,
		      let appID = lastAppID else { return }

		guard let requested = requestCard(appID: appID, state: state) else {
			#if DEBUG
			Self.pushLog.notice(
				"card: the ask on coming forward was refused too — the job carries on without a card"
			)
			#endif
			return
		}
		#if DEBUG
		Self.pushLog.notice(
			"card: back up on \(state.phase.rawValue, privacy: .public) — the app came forward while the job was still running"
		)
		#endif
		activity = requested
		lastState = state
		reviveAttemptedPhase = nil
		startKeepAlive()
		// The state the card opened on is the live one, not the one that was last
		// pushed, so it goes out as an update: a card that opens on a phase the
		// job has already left would sit on it until the next phase change.
		enqueue(state)
	}

	/// Make sure the card is up, and pointing at this phase.
	///
	/// The signing and install halves run after the transfer has been handed on,
	/// and they can also be the *first* thing to run — a user tapping "install"
	/// from a notification long after the download card went away. Both cases
	/// want the same thing: a card that says what is happening.
	///
	/// So this is `update` with a `begin` underneath it, not "start one if there
	/// is none". A card *is* up by the time the install begins — it is the one
	/// the transfer left behind, still saying "Signing" — and returning early
	/// because a card already existed is what left the island on the wrong phase
	/// for the whole install.
	func ensure(
		appID: String,
		appName: String,
		phase: DownloadActivityAttributes.ContentState.Phase,
		mode: String? = nil,
		/// How many more of the same run are behind this one, when the job is
		/// one app of several. Nil leaves whatever the card already says.
		queued: Int? = nil,
		runIndex: Int? = nil,
		runTotal: Int? = nil
	) {
		guard isAuthorised else { return }

		let unknownJob = appID.isEmpty

		if let current = activity {
			if unknownJob || isSameJob(appID, as: current) {
				if !unknownJob { aliases.insert(appID) }
				update(
					phase: phase,
					appName: appName,
					queued: queued,
					force: true,
					appID: unknownJob ? nil : appID,
					mode: mode,
					runIndex: runIndex,
					runTotal: runTotal
				)
				startKeepAlive()
				return
			}
			// Some other job's card. The island shows one thing at a time, and
			// it is going to be this.
			#if DEBUG
			Self.pushLog.notice(
				"card: ensure is taking down \(current.attributes.appID, privacy: .public) for \(appID, privacy: .public)"
			)
			#endif
			takeDown(current)
		}

		begin(appID: appID, appName: appName, queued: queued ?? 0, mode: mode)
		// No fraction is handed over, because none was measured: the card shows
		// the phase and its elapsed timer until a real number arrives.
		update(
			phase: phase,
			appName: appName,
			queued: queued,
			progressKnown: false,
			force: true,
			appID: unknownJob ? nil : appID,
			mode: mode,
			runIndex: runIndex,
			runTotal: runTotal
		)
	}

	/// Merge new facts into the card's state and hand it to the pump.
	///
	/// `force` sends it now. Without it a progress tick is rate limited to one
	/// push a second and dropped entirely if it changes nothing a user could
	/// see (< 0.5 % and the same byte line). Phase, stage, determinacy and error
	/// changes are urgent whatever `force` says.
	func update(
		phase: DownloadActivityAttributes.ContentState.Phase? = nil,
		appName: String? = nil,
		progress: Double? = nil,
		queued: Int? = nil,
		progressKnown: Bool? = nil,
		force: Bool = false,
		appID: String? = nil,
		mode: String? = nil,
		bytesDone: Int64? = nil,
		bytesTotal: Int64? = nil,
		bytesPerSecond: Double? = nil,
		stage: String? = nil,
		stageIndex: Int? = nil,
		stageCount: Int? = nil,
		runIndex: Int? = nil,
		runTotal: Int? = nil,
		errorMessage: String? = nil
	) {
		guard isAuthorised else { return }

		// A card the user swiped away, or one the system ended, is not a card.
		// Stale is different: the freshness date passed while nothing was pushed
		// — a suspension, a silent phase — but the card is still on screen, and
		// a push with a fresh date of its own is what brings it back to active.
		var card = activity
		if let current = card, current.activityState != .active, current.activityState != .stale {
			activity = nil
			card = nil
		}
		// The reference can also be gone while the card is still up — it went
		// stale in a drain that no longer runs, or the process was restarted
		// under a visible card. The system's own list is the truth; adopt it
		// rather than stack a second card beside it.
		if card == nil, jobIsActive, let adopted = _adoptJobCard(for: appID) {
			card = adopted
		}

		// A late caller reporting on an app the island has already moved past
		// must not paint its own name over the card that is up now.
		if let appID, let current = card, !isSameJob(appID, as: current) {
			#if DEBUG
			Self.pushLog.notice(
				"card: ignored a push for \(appID, privacy: .public) — the card answers to \(current.attributes.appID, privacy: .public)"
			)
			#endif
			return
		}

		let previous = lastState

		// An unpacking fraction that lands after the job has moved on to signing
		// or installing is history, not news: the unzip callback hops threads
		// and can arrive behind the phase change. Only a forced call may move
		// the card back to "Preparing".
		if !force, phase == .unpacking, let current = previous?.phase,
		   current == .signing || current == .updating || current == .installing {
			return
		}

		let now = Date()
		var next = previous ?? DownloadActivityAttributes.ContentState(
			phase: phase ?? .downloading,
			appName: appName ?? "",
			phaseStartedAt: now,
			jobStartedAt: now,
			mode: mode,
			queued: queued ?? 0
		)

		let phaseChanged = phase != nil && phase != previous?.phase
		if let phase { next.phase = phase }
		if phaseChanged {
			// A new phase is a new clock, and the facts that belonged to the old
			// phase — its fraction, its bytes, its stage — go with it.
			next.phaseStartedAt = now
			next.isDeterminate = false
			next.bytesDone = nil
			next.bytesTotal = nil
			next.bytesPerSecond = nil
			next.stage = nil
			next.stageIndex = nil
			next.stageCount = nil
		}
		if next.phase != .failed { next.errorMessage = nil }

		if let appName { next.appName = appName }
		if let progress {
			next.progress = progress.isFinite ? min(max(progress, 0), 1) : 0
			// A caller that hands over a fraction means it, unless it says
			// otherwise.
			next.isDeterminate = progressKnown ?? true
		} else if let progressKnown {
			next.isDeterminate = progressKnown
		}
		if let bytesDone {
			next.bytesDone = bytesDone
			next.bytesTotal = (bytesTotal ?? 0) > 0 ? bytesTotal : nil
			next.bytesPerSecond = bytesPerSecond
		}
		if let stage {
			next.stage = stage
			next.stageIndex = stageIndex
			next.stageCount = stageCount
		}
		if let queued { next.queued = queued }
		if let mode { next.mode = mode }
		if let runIndex { next.runIndex = runIndex }
		if let runTotal { next.runTotal = runTotal }
		if let errorMessage { next.errorMessage = errorMessage }

		if let previous {
			guard next != previous else { return }
			// A progress tick that moves nothing a user can see is not a push.
			if !force, !isUrgentChange(from: previous, to: next), isNegligibleTick(from: previous, to: next) {
				return
			}
		}

		if card == nil {
			// No card on screen and the job still running. The island must not sit
			// empty through work the user can see happening in the app, so this
			// state — a phase change, by construction — starts a fresh card.
			//
			// Once per phase, so a request the system refuses is asked again at
			// the next stage of the job and not once per tick.
			guard jobIsActive,
			      let appID, !appID.isEmpty,
			      let phase, phase.isActive,
			      reviveAttemptedPhase != phase
			else { return }

			reviveAttemptedPhase = phase
			guard let revived = requestCard(appID: appID, state: next) else { return }

			activity = revived
			lastState = next
			aliases.insert(appID)
			startKeepAlive()
			return
		}

		// Nothing is dropped here. The pump keeps one push in flight and always
		// sends the newest state.
		lastState = next
		enqueue(next, urgent: force)
	}

	/// Whether the difference between two states is news that should bypass the
	/// rate gap: a phase, a stage, a fraction appearing or vanishing, an error,
	/// a different app.
	private func isUrgentChange(
		from old: DownloadActivityAttributes.ContentState,
		to new: DownloadActivityAttributes.ContentState
	) -> Bool {
		old.phase != new.phase
			|| old.stage != new.stage
			|| old.stageIndex != new.stageIndex
			|| old.isDeterminate != new.isDeterminate
			|| old.errorMessage != new.errorMessage
			|| old.appName != new.appName
			|| old.runIndex != new.runIndex
			|| !new.phase.isActive
	}

	/// A tick whose fraction moved less than half a percent and whose byte line
	/// reads the same is invisible on the card.
	private func isNegligibleTick(
		from old: DownloadActivityAttributes.ContentState,
		to new: DownloadActivityAttributes.ContentState
	) -> Bool {
		guard old.queued == new.queued, old.mode == new.mode, old.runTotal == new.runTotal else { return false }
		let moved = abs(new.clampedProgress - old.clampedProgress)
		guard moved < progressEpsilon else { return false }
		let formatter = DownloadActivityAttributes.ContentState.byteFormatter
		let oldBytes = old.bytesDone.map { formatter.string(fromByteCount: $0) }
		let newBytes = new.bytesDone.map { formatter.string(fromByteCount: $0) }
		return oldBytes == newBytes
	}

	/// The work finished.
	///
	/// The card stops being live the instant this returns: `activity` is cleared,
	/// so a transfer starting underneath the result gets the slot rather than
	/// stacking beside it. The final state — "Installed" or "Failed" with its
	/// reason — is handed to the system with a dismissal deadline (4 s for a
	/// success, 8 s for a failure), so it is seen even if this process is
	/// suspended right after.
	///
	/// `appID` is how a late caller is kept out. The install it was watching may
	/// have finished long after the island moved on to the next transfer, and it
	/// has no business ending a card that is no longer about it.
	func finish(success: Bool, appName: String, detail: String, appID: String? = nil) {
		let current = activity ?? _adoptJobCard(for: appID)
		// Validate ownership before changing shared job state. A late terminal
		// callback from an earlier transfer must not mark the current transfer
		// inactive merely because its card belongs to a different app.
		if let appID, !appID.isEmpty, let current, !isSameJob(appID, as: current) { return }

		// The job is over whatever the card did, so a stray update that arrives
		// after this one has no active job to revive.
		jobIsActive = false
		reviveAttemptedPhase = nil

		guard let current else { return }

		let now = Date()
		let previous = lastState
		let state = DownloadActivityAttributes.ContentState(
			phase: success ? .finished : .failed,
			appName: appName,
			progress: success ? 1 : (previous?.progress ?? 0),
			isDeterminate: success ? true : (previous?.isDeterminate ?? false),
			phaseStartedAt: now,
			jobStartedAt: previous?.jobStartedAt ?? now,
			mode: previous?.mode,
			queued: 0,
			runIndex: previous?.runIndex,
			runTotal: previous?.runTotal,
			errorMessage: success ? nil : (detail.isEmpty ? nil : detail)
		)

		// Out of the live slot first, so the next transfer is never held up by
		// the result — and so nothing that arrives during the hold can paint
		// over it.
		activity = nil
		lastState = state
		pending = nil
		pendingIsUrgent = false
		lastPushedAt = nil
		lastPushedState = state
		aliases = []
		generation += 1
		stopKeepAlive()

		// A previous result goes now rather than at the end of its own hold.
		retireLingering()

		lingering = current

		let hold = success ? successHold : failureHold
		let deadline = now.addingTimeInterval(hold)

		// One call, and from here the card is the system's: the final state stays
		// on screen until the deadline and is then dismissed, whether or not this
		// app is still running. The keep-alive hold makes sure the call itself is
		// handed over before the process can be suspended.
		holdFinale()

		#if DEBUG
		Self.pushLog.notice(
			"card: result \(state.phase.rawValue, privacy: .public) for \(appName, privacy: .public) — held \(hold, privacy: .public)s then dismissed by the system"
		)
		#endif

		pendingEnd = Task { [weak self] in
			await current.end(
				ActivityContent(state: state, staleDate: nil),
				dismissalPolicy: .after(deadline)
			)

			guard let self else { return }
			#if DEBUG
			Self.pushLog.notice("card: result handed over — the card is the system's now and goes at its deadline")
			#endif
			if self.lingering?.id == current.id { self.lingering = nil }
			self.pendingEnd = nil
			self.releaseFinale()
		}
	}

	/// Drop a card that is showing a result, right now.
	private func retireLingering() {
		pendingEnd?.cancel()
		pendingEnd = nil
		if let lingering {
			end(lingering, immediately: true)
			self.lingering = nil
		}
		releaseFinale()
	}

	/// Nothing is running any more. A result card, if one is up, still gets its
	/// hold — cancelling a queue is not a finished job.
	func end(appID: String? = nil) {
		guard let current = activity ?? _adoptJobCard(for: appID) else { return }
		// A caller that watched one app must not take down the card of another.
		if let appID, !appID.isEmpty, !isSameJob(appID, as: current) { return }
		takeDown(current)
	}

	/// The card the system is showing, when this object no longer holds it.
	///
	/// The one card a job may have can outlive the reference to it: iOS marks it
	/// stale after a silent stretch, a drain drops it as dead, or the process is
	/// restarted while it is on screen. Left unfound it becomes the card that
	/// never moves — frozen on its last words through signing, through the
	/// install, and after the app is already on the Home Screen — while the next
	/// phase builds a second card beside it. The system's own list is the truth
	/// about what is up, so the job takes its card back from there instead of
	/// stacking another one.
	private func _adoptJobCard(for appID: String?) -> Activity<DownloadActivityAttributes>? {
		guard isAuthorised else { return nil }

		let adopted = Activity<DownloadActivityAttributes>.activities.first { candidate in
			// A result being held for its moment on screen is not a job's card.
			if candidate.id == lingering?.id { return false }
			// A card the user swiped away is gone, even though ActivityKit still
			// lists it. Taking it back made it this job's card forever after:
			// every update found it, refused it, and dropped it again, the
			// revive path stayed unreachable because `activity` was non-nil, and
			// the job had no working card for the rest of its life. Only a card
			// that is genuinely up is one worth reclaiming.
			guard candidate.activityState == .active || candidate.activityState == .stale else { return false }
			guard let appID, !appID.isEmpty else { return true }
			return isSameJob(appID, as: candidate)
		}

		guard let adopted else { return nil }
		activity = adopted
		startKeepAlive()
		Self.pushLog.notice("card: took back the card that was already up (\(adopted.id, privacy: .public))")
		return adopted
	}

	/// Forget the card and end it. The pending state and the generation both go,
	/// so a drain still in flight cannot push into a card that is gone.
	private func takeDown(_ current: Activity<DownloadActivityAttributes>) {
		#if DEBUG
		Self.pushLog.notice("card: taken down \(current.id, privacy: .public) and ended immediately")
		#endif
		activity = nil
		lastState = nil
		pending = nil
		pendingIsUrgent = false
		lastPushedAt = nil
		lastPushedState = nil
		aliases = []
		jobIsActive = false
		reviveAttemptedPhase = nil
		generation += 1
		stopKeepAlive()
		end(current, immediately: true)
	}

	// MARK: - A run of apps

	/// A multi-sign run has started: these are the names its apps are addressed
	/// by, and they are all one thing to the island for as long as it runs.
	///
	/// Called once, when the run is created. A later run replaces the set
	/// outright — two runs are two cards, and the second one is the one on
	/// screen now.
	func declareRun(names: [String]) {
		let fresh = Set(names.filter { !$0.isEmpty })
		guard !fresh.isEmpty else { return }
		runNames = fresh
		runCurrent = nil
	}

	/// The run has moved on to this app: the card stays up and its subject
	/// changes. The name is recorded as one of the run's even if the run did not
	/// know it up front, because a source app is addressed by its transfer first
	/// and by its bundle id once the package has landed — the run learns the
	/// second name from the pipeline, exactly as the card's own aliases do.
	func noteRunCurrent(_ name: String) {
		guard !name.isEmpty, !runNames.isEmpty else { return }
		runNames.insert(name)
		runCurrent = name
	}

	/// The run is over. Its apps are separate jobs again, so a card left over
	/// from the run cannot be claimed by one of them later.
	func releaseRun() {
		runNames = []
		runCurrent = nil
	}

	/// Teaches the card that is up one more of its own names.
	///
	/// The pipeline learns the bundle id in the middle of the job — from the
	/// package it just extracted — and every phase after that addresses the app
	/// that way. Registering it here is what lets the install half keep driving
	/// the same card the download started.
	func addAlias(_ alias: String, for appID: String? = nil) {
		guard !alias.isEmpty else { return }

		// The name belongs to the card for this job, and that card may not be in
		// hand: the reference goes when a drain drops a card the system still
		// shows, and it is gone entirely after a restart that leaves the card up.
		// Registering only against a reference we hold meant the second name was
		// silently dropped in exactly those cases — and every phase after this
		// point addresses the app by that name, so each one was refused as
		// another job's and the card froze on the phase it was showing when the
		// name changed. That is the island that stops at the download and never
		// says Signing.
		//
		// So the card is taken back from the system first, the same way a push
		// does, and the name is registered against the card that is actually up.
		var current = activity
		if current == nil, jobIsActive { current = _adoptJobCard(for: appID) }
		guard let current else { return }
		if let appID, !appID.isEmpty, !isSameJob(appID, as: current) { return }
		aliases.insert(alias)
	}

	/// Whether a caller's identifier names the card that is up.
	///
	/// Exact equality is the common case. The fallback is the pipeline's own
	/// composite id: `com.example.app` and `com.example.app.https://…` are one
	/// job, and a dotted prefix is the only relationship between them — no two
	/// different bundle ids can be a prefix of one another.
	private func isSameJob(_ appID: String, as current: Activity<DownloadActivityAttributes>) -> Bool {
		if aliases.contains(appID) { return true }

		// One run, one card: the caller is the app the run is on now, and the
		// card is one the same run put up. The card's own name is what is
		// compared, not `runCurrent`, because the card is not renamed as the run
		// moves — that is the whole point of not starting a new one.
		if let runCurrent, runCurrent == appID, runNames.contains(current.attributes.appID) {
			return true
		}
		let mine = current.attributes.appID
		if appID == mine { return true }
		if mine.hasPrefix(appID + ".") || appID.hasPrefix(mine + ".") { return true }
		return false
	}

	/// Called at launch and on every return to the foreground: a card left behind
	/// by a crashed, killed or suspended run is not a live transfer, and must not
	/// sit in the island pretending to be one.
	///
	/// A card that belongs to the job running *right now* is left alone — the
	/// pipeline is between phases, not gone — and so is a result still inside its
	/// hold, which is being taken down by its own task. Anything else goes.
	func endOrphans() {
		guard isAuthorised else { return }

		let strays = Activity<DownloadActivityAttributes>.activities
		guard !strays.isEmpty else { return }

		var keep: Set<String> = []
		if let current = activity { keep.insert(current.id) }
		if let lingering { keep.insert(lingering.id) }

		let orphans = strays.filter { stray in
			if keep.contains(stray.id) { return false }
			// A card for a job we are still holding must not be swept up just
			// because the activity list lost track of which one is ours.
			if let current = activity, isSameJob(current.attributes.appID, as: stray) { return false }
			return true
		}

		guard !orphans.isEmpty else { return }

		Task {
			for stray in orphans {
				await stray.end(nil, dismissalPolicy: .immediate)
			}
		}
	}

	// MARK: - Keep-alive

	/// Keep a silent card from going stale.
	///
	/// A determinate phase refreshes itself with every tick it reports. A phase
	/// with no fraction — signing, preparing, an install that reports nothing —
	/// can go minutes without news, and without a push its stale date passes.
	/// So while such a phase is up, the same state is re-stamped every 45 s
	/// against a 90 s window. It carries no change: the visible motion on a
	/// silent card is the widget's own elapsed timer, which needs no push.
	private func startKeepAlive() {
		guard keepAlive == nil else { return }
		keepAlive = Task { [weak self] in
			while true {
				guard let self else { return }
				try? await Task.sleep(nanoseconds: UInt64(self.keepFresh * 1_000_000_000))
				if Task.isCancelled { return }
				self.keepAliveStep()
			}
		}
	}

	private func stopKeepAlive() {
		keepAlive?.cancel()
		keepAlive = nil
	}

	private func keepAliveStep() {
		guard isAuthorised else { return }
		guard activity != nil, let state = lastState, state.phase.isActive else {
			// Terminal, or the card was swiped away: nothing to keep up.
			stopKeepAlive()
			return
		}
		// A determinate phase that is still moving pushes on its own, and one
		// that stopped moving should be allowed to go stale rather than be
		// re-asserted as live.
		guard !state.isDeterminate else { return }
		// Recently pushed means recently stamped.
		if let at = lastPushedAt, Date().timeIntervalSince(at) < keepFresh { return }
		enqueue(state)
	}

	// MARK: - The pump

	private func enqueue(_ state: DownloadActivityAttributes.ContentState, urgent: Bool = false) {
		pending = state
		// Latched rather than replaced: if anything in the batch that is waiting
		// asked to go out now, the state that finally goes out is still that
		// batch's answer, and it inherits the hurry.
		pendingIsUrgent = pendingIsUrgent || urgent
		// Nothing has gone out on this card yet, so this state is its birth and
		// the one after it is its first reading. Set here rather than at the call
		// sites because "this card has never pushed" is exactly what the birth
		// push looks like from the pump, whichever of the four ways a card is
		// born — requested, adopted, revived, or picked up after a restart.
		if lastPushedAt == nil { firstContentIsFree = true }
		guard !isPushing else { return }
		isPushing = true
		let token = generation
		Task { await drain(token) }
	}

	/// Push the newest state, then keep going while newer ones keep arriving.
	///
	/// One push in flight at a time and only ever the latest state, so the island
	/// converges on the truth as fast as ActivityKit allows rather than replaying
	/// a backlog of percentages that are already history.
	private func drain(_ token: Int) async {
		while token == generation {
			// Stale is not dead. The card is on screen and this push — with a
			// fresh date — is what revives it; treating it as gone here is what
			// left the island frozen on its last words with nobody able to reach
			// it. Only a card that is really over is dropped.
			guard let current = activity,
			      current.activityState == .active || current.activityState == .stale
			else {
				activity = nil
				lastState = nil
				break
			}
			guard let state = pending else { break }

			// A phase change or a result ignores the gap; so does a caller that
			// asked for its state to go out now. A progress tick waits it out and
			// then re-reads `pending`, so a newer state that arrived during the
			// wait is the one that goes out and nothing is ever lost.
			//
			// The birth push is exempt by arithmetic rather than by name — nothing
			// has been pushed, so there is no gap to measure from. The reading
			// right after it is exempt on purpose; see `firstContentIsFree`.
			let isBirth = lastPushedAt == nil
			let changedNews = lastPushedState.map { isUrgentChange(from: $0, to: state) } ?? true
			let urgent = pendingIsUrgent
				|| (firstContentIsFree && !isBirth)
				|| changedNews
			if !urgent, let at = lastPushedAt {
				let wait = progressGap - Date().timeIntervalSince(at)
				if wait > 0 {
					// Sliced, so a phase change or a result that arrives mid-gap
					// (it flips the urgent latch) goes out within a tenth of a
					// second instead of waiting out the whole gap.
					var remaining = wait
					while remaining > 0, token == generation, !pendingIsUrgent {
						let slice = min(remaining, 0.1)
						try? await Task.sleep(nanoseconds: UInt64(slice * 1_000_000_000))
						remaining -= slice
					}
					continue
				}
			}

			pending = nil
			pendingIsUrgent = false
			if !isBirth { firstContentIsFree = false }
			lastPushedAt = Date()
			lastPushedState = state
			#if DEBUG
			// Every push, on the console, so the cadence can be read rather than
			// believed.
			Self.pushLog.notice(
				"card: push \(state.phase.rawValue, privacy: .public) \(Int((state.progress * 100).rounded()), privacy: .public)% determinate=\(state.isDeterminate, privacy: .public) stage=\(state.stageIndex ?? 0, privacy: .public)/\(state.stageCount ?? 0, privacy: .public) bytes=\(state.bytesDone ?? -1, privacy: .public) urgent=\(urgent, privacy: .public)"
			)
			#endif
			await current.update(content(state))
		}
		isPushing = false
		// A replacement generation can enqueue while this drain is suspended in
		// ActivityKit. That enqueue sees `isPushing` and leaves its state pending;
		// the old drain then exits on the generation check. Hand the pump to the
		// newest generation here or that state remains stranded until another tick.
		if pending != nil, activity != nil {
			isPushing = true
			let nextToken = generation
			Task { await drain(nextToken) }
		}
	}

	/// Every live state carries the moment it stops being true, so an app that
	/// dies mid-transfer leaves a card the system knows is stale rather than one
	/// that looks like it is still working for ever.
	private func content(_ state: DownloadActivityAttributes.ContentState) -> ActivityContent<DownloadActivityAttributes.ContentState> {
		let isTerminal = !state.phase.isActive
		let window = state.isDeterminate ? freshness : silentFreshness
		return ActivityContent(
			state: state,
			staleDate: isTerminal ? nil : Date().addingTimeInterval(window)
		)
	}

	// MARK: - Holding the app up for the result

	/// Keep the process scheduled for the length of a result's hold.
	///
	/// The hold is a task, and a task cannot run in a suspended process. The
	/// install usually lands while the user is on the Home Screen — that is the
	/// whole point of the hand-off — so without this the "Installed" card would
	/// be pushed and then never taken away, which is exactly the stuck island
	/// this file exists to prevent. Held separately from the pipeline's own
	/// holds, so releasing one cannot drop the other.
	private func holdFinale() {
		guard !isHoldingFinale else { return }
		isHoldingFinale = true
		BSJobKeepAlive.shared.begin(BSJobKeepAlive.Reason.finale)
	}

	private func releaseFinale() {
		guard isHoldingFinale else { return }
		isHoldingFinale = false
		BSJobKeepAlive.shared.end(BSJobKeepAlive.Reason.finale)
	}

	private func end(_ activity: Activity<DownloadActivityAttributes>, immediately: Bool) {
		Task {
			await activity.end(nil, dismissalPolicy: immediately ? .immediate : .default)
		}
	}
}

// MARK: - Call sites

/// A tiny façade so the rest of the app never has to think about availability,
/// and so there is exactly one place to look when the island does not appear.
enum LiveStatus {
	/// The system's own card for the job — the one iOS draws while a
	/// continued-processing grant is held — is told the same thing as the island,
	/// from the same call sites. One source, so the two surfaces cannot disagree:
	/// the same name, the same phase, the same fraction, at the same moment.
	private static func _mirror(phase: String, title: String, progress: Double? = nil) {
		Task { @MainActor in
			BSContinuedProcessing.shared.publish(phase: phase, title: title, progress: progress)
		}
	}

	static func begin(
		appID: String,
		appName: String,
		detail: String = "",
		queued: Int = 0,
		bundleID: String? = nil,
		mode: String? = nil
	) {
		_mirror(phase: detail.isEmpty ? String(localized: "Starting…") : detail, title: appName)
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.begin(
				appID: appID,
				appName: appName,
				queued: queued,
				bundleID: bundleID,
				mode: mode
			)
		}
	}

	/// `detail` is kept for the call sites and the continued-processing mirror;
	/// the card itself formats its second line from structured facts.
	static func ensure(
		appID: String,
		appName: String,
		phase: DownloadActivityAttributes.ContentState.Phase,
		detail: String = "",
		mode: String? = nil,
		queued: Int? = nil,
		runIndex: Int? = nil,
		runTotal: Int? = nil
	) {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.ensure(
				appID: appID,
				appName: appName,
				phase: phase,
				mode: mode,
				queued: queued,
				runIndex: runIndex,
				runTotal: runTotal
			)
		}
	}

	/// Report where the job is.
	///
	/// - `progress` + `progressKnown`: the fraction and whether it is a real
	///   measurement (default true when a fraction is given).
	/// - `bytesDone`/`bytesTotal`/`bytesPerSecond`: raw transfer figures; the
	///   widget formats them.
	/// - `stage`/`stageIndex`/`stageCount`: the signing pipeline's step. A stage
	///   change is always pushed at once.
	/// - `runIndex`/`runTotal`: the app's place in a multi-sign run.
	/// - `detail` is only mirrored to the continued-processing surface.
	static func update(
		phase: DownloadActivityAttributes.ContentState.Phase,
		appName: String,
		progress: Double? = nil,
		detail: String = "",
		/// Nil leaves whatever the card already says.
		queued: Int? = nil,
		progressKnown: Bool? = nil,
		force: Bool = false,
		appID: String? = nil,
		mode: String? = nil,
		bytesDone: Int64? = nil,
		bytesTotal: Int64? = nil,
		bytesPerSecond: Double? = nil,
		stage: String? = nil,
		stageIndex: Int? = nil,
		stageCount: Int? = nil,
		runIndex: Int? = nil,
		runTotal: Int? = nil,
		errorMessage: String? = nil
	) {
		// The transfer's real fraction while there is one, and nothing at all for
		// the phases that have no fraction of their own — the same rule the island
		// follows.
		let mirrorText = !detail.isEmpty
			? detail
			: (DownloadActivityAttributes.ContentState.bytesLine(done: bytesDone, total: bytesTotal, rate: bytesPerSecond)
				?? phase.title)
		_mirror(
			phase: mirrorText,
			title: appName,
			progress: (progressKnown == false || progress == nil) ? nil : progress
		)
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.update(
				phase: phase,
				appName: appName,
				progress: progress,
				queued: queued,
				progressKnown: progressKnown,
				force: force,
				appID: appID,
				mode: mode,
				bytesDone: bytesDone,
				bytesTotal: bytesTotal,
				bytesPerSecond: bytesPerSecond,
				stage: stage,
				stageIndex: stageIndex,
				stageCount: stageCount,
				runIndex: runIndex,
				runTotal: runTotal,
				errorMessage: errorMessage
			)
		}
	}

	/// The job is over: the card shows "Installed" (4 s) or "Failed" with
	/// `detail` as the reason (8 s), then the system dismisses it.
	static func finish(success: Bool, appName: String, detail: String, appID: String? = nil) {
		_mirror(
			phase: detail.isEmpty
				? (success ? DownloadActivityAttributes.ContentState.Phase.finished.title
					: DownloadActivityAttributes.ContentState.Phase.failed.title)
				: detail,
			title: appName
		)
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.finish(
				success: success,
				appName: appName,
				detail: detail,
				appID: appID
			)
		}
	}

	static func end(appID: String? = nil) {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.end(appID: appID)
		}
	}

	/// One more name for the card that is up, when the job learns its own
	/// bundle id part-way through.
	static func addAlias(_ alias: String, for appID: String? = nil) {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.addAlias(alias, for: appID)
		}
	}

	/// A multi-sign run has started. Its apps share the one card the island
	/// draws for the run, instead of ending and starting a card each.
	static func declareRun(names: [String]) {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.declareRun(names: names)
		}
	}

	/// The run has moved on to this app — the card stays, its subject changes.
	static func noteRunCurrent(_ name: String) {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.noteRunCurrent(name)
		}
	}

	/// The run is over: its apps are separate jobs again.
	static func releaseRun() {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.releaseRun()
		}
	}

	static func endOrphans() {
		guard #available(iOS 16.2, *) else { return }
		Task { @MainActor in
			LiveActivityController.shared.endOrphans()
		}
	}

	#if DEBUG
	/// What the system itself says is on screen.
	///
	/// A screenshot of the island and the card's own life are two different
	/// questions, and on a simulator they disagree: the island is drawn by
	/// SpringBoard in its own window, and whether a given capture composites it
	/// is not something this app controls. This answers the other half — whether
	/// the card exists, and whether the system still calls it live — so a blank
	/// frame can be told from a card that has really gone.
	@MainActor
	static func describeCards() -> String {
		guard #available(iOS 16.2, *) else { return "no activitykit" }
		let cards = Activity<DownloadActivityAttributes>.activities
		guard !cards.isEmpty else { return "no cards" }
		return cards
			.map { "\($0.id)=\($0.activityState)" }
			.joined(separator: ", ")
	}
	#endif
}
