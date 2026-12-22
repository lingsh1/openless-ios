// Adapted from Yoroin/GlobalRefresh-PiP (ViewController.swift VideoCall PiP lifecycle).
import AVKit
import Combine
import Foundation
import OpenLessShared
import QuartzCore
import SwiftUI
import UIKit

final class PiPSourceView: UIView {
  var onAttach: (() -> Void)?

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { onAttach?() }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    if window != nil && !bounds.isEmpty { onAttach?() }
  }
}

struct PiPInlineSource: UIViewRepresentable {
  let keepAlive: PiPKeepAliveController

  func makeUIView(context: Context) -> PiPSourceView {
    keepAlive.sourceView
  }

  func updateUIView(_ uiView: PiPSourceView, context: Context) {}
}

/// Compact VideoCall Picture-in-Picture keep-alive controller adapted from
/// Yoroin/GlobalRefresh-PiP:
/// - Native `AVPictureInPictureVideoCallViewController` with a clear 300×44 startup surface
///   that collapses to 300×0.1 after PiP has started.
/// - Controller created only after `sourceView` is mounted in a window with non-empty bounds.
/// - Bounded readiness polling for `sourceView.window != nil && !sourceView.bounds.isEmpty && isPictureInPicturePossible`.
/// - Post-start controls hiding (`_proxyControlsStyle = 5` on iOS 16+) and coexistence (`contentType = 6`)
///   installed strictly after `didStartPictureInPicture`; iOS 15 uses `controlsStyle = 1`.
/// - One 0.2s compact-height retry after an AVKit start failure.
/// - Lock-screen recovery via `PiPLockRecovery`.
@MainActor
final class PiPKeepAliveController: NSObject, ObservableObject {
  @Published private(set) var shouldMountSource: Bool = false
  let sourceView = PiPSourceView()

  var onStateChanged: (() -> Void)?

  private(set) var isArmed = false
  private(set) var defaultHidden = true
  private(set) var lastError: String?
  private(set) var hiddenControlsApplied = false
  private(set) var coexistenceApplied = false
  private(set) var controlsStyleValue: Int?
  private(set) var needsReestablish = false

  var isSupported: Bool {
    #if OPENLESS_APPSTORE
    false
    #else
    AVPictureInPictureController.isPictureInPictureSupported()
    #endif
  }
  var isActive: Bool { pipController?.isPictureInPictureActive == true }
  private var isConfirmedActive: Bool { isActive && didConfirmStart }
  var isPossible: Bool { pipController?.isPictureInPicturePossible == true }
  var isSuspended: Bool { pipController?.isPictureInPictureSuspended == true }
  var isRecovering: Bool {
    isArmed && (startTimeoutTask != nil || startRetryTask != nil || recoveryTask != nil
      || pendingLegacyRetry || legacyRetryTask != nil
      || (manualStartRequested && !isConfirmedActive && !didConfirmStart))
  }
  var isReady: Bool {
    isArmed && isSupported && isActive && !isSuspended && didConfirmStart
      && !protectedDataUnavailable && UIApplication.shared.isProtectedDataAvailable
  }

  var statusTitle: String {
    #if OPENLESS_APPSTORE
    return "此版本不支持画中画保活"
    #else
    guard isSupported else { return "设备不支持画中画" }
    guard isArmed else { return "未开启" }
    if isReady { return "已就绪" }
    if isSuspended || needsReestablish || protectedDataUnavailable || lastError != nil { return "等待恢复" }
    if isPossible && !isRecovering { return "等待退后台激活" }
    return "准备中…"
    #endif
  }

  private var contentSizeDescription: String {
    guard let size = videoCallController?.preferredContentSize else { return "none" }
    return String(format: "%.1fx%.1f", size.width, size.height)
  }

  var diagnosticSummary: String {
    "pip(route=videoCall, supported=\(isSupported), armed=\(isArmed), active=\(isActive), "
      + "ready=\(isReady), possible=\(isPossible), suspended=\(isSuspended), hidden=\(defaultHidden), "
      + "foreground=\(inForeground), manualRequested=\(manualStartRequested), "
      + "attached=\(sourceView.window != nil), mount=\(shouldMountSource), "
      + "hiddenControlsPolicyInstalled=\(hiddenControlsApplied), "
      + "controlsStyle=\(controlsStyleValue.map(String.init) ?? "unavailable"), "
      + "content=\(contentSizeDescription), "
      + "coexistence=\(coexistenceApplied), confirmed=\(didConfirmStart), "
      + "retryLegacy=\(didRetryLegacyPiPStart), "
      + "\(coexistence.diagnosticReport), error=\(lastError ?? "none"))"
  }

  private static let compactPiPSize = CGSize(width: 300, height: 44)
  private static let hiddenPiPSize = CGSize(width: 300, height: 0.1)
  private var pipController: AVPictureInPictureController?
  private var videoCallController: AVPictureInPictureVideoCallViewController?
  private var pulseView: UIView?
  private var appliedPiPSize: CGSize?
  private var pulseToggle = false
  private let coexistence = PiPCoexistenceAdapter()
  private let usePrivateHooks: Bool
  private var observations: [NSKeyValueObservation] = []
  private nonisolated(unsafe) var notificationTokens: [NSObjectProtocol] = []
  private var startRetryTask: Task<Void, Never>?
  private var startTimeoutTask: Task<Void, Never>?
  private var recoveryTask: Task<Void, Never>?
  private var recoveryAttemptsRemaining = 2
  private var startupBackgroundTask: UIBackgroundTaskIdentifier = .invalid
  private var explicitStop = false
  private var manualStartRequested = false
  private var startRequestAllowsForeground = false
  private var starting = false
  private var protectedDataUnavailable = false
  private var lockRecovery = PiPLockRecovery()
  private var inForeground = UIApplication.shared.applicationState == .active
  private var didRefreshOnBackground = false
  private var currentPhase: VoicePhase = .idle
  private var generation = UUID()
  private var lastSourceReadyState: Bool?
  private var didConfirmStart = false
  private var didRetryLegacyPiPStart = false
  private var pendingLegacyRetry = false
  private var legacyRetryTask: Task<Void, Never>?

  override convenience init() {
    #if OPENLESS_APPSTORE
    self.init(usePrivateHooks: false)
    #else
    self.init(usePrivateHooks: true)
    #endif
  }

  init(usePrivateHooks: Bool) {
    self.usePrivateHooks = usePrivateHooks
    super.init()
    sourceView.backgroundColor = .clear
    sourceView.isOpaque = false
    sourceView.isUserInteractionEnabled = false
    sourceView.accessibilityElementsHidden = true
    sourceView.onAttach = { [weak self] in
      guard let self, self.isArmed else { return }
      let attached = self.sourceView.window != nil
      let hasBounds = !self.sourceView.bounds.isEmpty
      let ready = attached && hasBounds
      if self.lastSourceReadyState != ready {
        self.lastSourceReadyState = ready
        VoiceDiagnostics.record(
          "pip_source_attach",
          fields: [
            "attached": String(attached),
            "bounds": String(hasBounds),
            "width": String(format: "%.1f", self.sourceView.bounds.width),
            "height": String(format: "%.1f", self.sourceView.bounds.height),
            "mount": String(self.shouldMountSource),
          ]
        )
      }
      let hadController = self.pipController != nil
      let hasController = self.makeControllerIfNeeded()
      let created = !hadController && hasController
      if created && !self.starting && !self.isConfirmedActive && !self.pendingLegacyRetry {
        if self.manualStartRequested {
          self.beginStartupAttemptIfNeeded()
        } else if self.needsReestablish && !self.inForeground {
          self.manualStartRequested = true
          self.startRequestAllowsForeground = false
          self.beginStartupAttemptIfNeeded()
        }
      }
      if created {
        self.onStateChanged?()
      }
    }
    observeSystemLifecycle()
  }

  deinit {
    for token in notificationTokens {
      NotificationCenter.default.removeObserver(token)
    }
  }

  // MARK: - Public Lifecycle API

  /// Arms compact VideoCall PiP and mounts `PiPInlineSource` without requesting a start.
  func armIfNeeded(defaultHidden: Bool = true) {
    if isArmed {
      self.defaultHidden = defaultHidden
      updateMountState()
      makeControllerIfNeeded()
      onStateChanged?()
      return
    }
    arm(defaultHidden: defaultHidden, event: "pip_arm")
  }

  /// Arms compact VideoCall PiP and requests mounting of `PiPInlineSource`.
  func activate(defaultHidden: Bool = true) {
    arm(defaultHidden: defaultHidden, event: "pip_activate")
  }

  private func arm(defaultHidden: Bool, event: String) {
    let applicationState = UIApplication.shared.applicationState
    inForeground = applicationState == .active
    VoiceDiagnostics.record(
      event,
      fields: [
        "armedBefore": String(isArmed),
        "active": String(isActive),
        "possible": String(isPossible),
        "supported": String(isSupported),
        "foreground": String(inForeground),
        "applicationState": String(applicationState.rawValue),
      ]
    )
    self.defaultHidden = defaultHidden
    if !isConfirmedActive && !starting && !pendingLegacyRetry {
      didRetryLegacyPiPStart = false
    }
    if isArmed {
      updateMountState()
      makeControllerIfNeeded()
      onStateChanged?()
      return
    }
    isArmed = true
    recoveryAttemptsRemaining = 2
    explicitStop = false
    needsReestablish = false
    lockRecovery.reset()
    lastError = nil
    protectedDataUnavailable = !UIApplication.shared.isProtectedDataAvailable
    makeControllerIfNeeded()
    updateMountState()
    onStateChanged?()
  }

  /// Explicitly starts PiP as soon as `sourceView` is mounted in a window and `isPictureInPicturePossible` is true.
  /// Automatic keep-alive callers pass `allowForegroundStart: false` so launch/foreground
  /// reconciliation can only arm or start in the background.
  func startIfPossible(allowForegroundStart: Bool = true) {
    let applicationState = UIApplication.shared.applicationState
    if allowForegroundStart {
      inForeground = applicationState == .active
    }
    VoiceDiagnostics.record(
      "pip_start_attempt",
      fields: [
        "armed": String(isArmed),
        "supported": String(isSupported),
        "active": String(isActive),
        "starting": String(starting),
        "manualRequested": String(manualStartRequested),
        "protectedData": String(UIApplication.shared.isProtectedDataAvailable),
        "attached": String(sourceView.window != nil),
        "possible": String(isPossible),
        "foreground": String(inForeground),
        "allowForeground": String(allowForegroundStart),
        "applicationState": String(applicationState.rawValue),
      ]
    )
    guard isArmed, isSupported, !isConfirmedActive, !protectedDataUnavailable,
      UIApplication.shared.isProtectedDataAvailable else {
      VoiceDiagnostics.record("pip_start_skipped", fields: ["reason": "state_guard"])
      return
    }
    if inForeground && !allowForegroundStart {
      VoiceDiagnostics.record("pip_start_skipped", fields: ["reason": "foreground_auto_keep_alive"])
      return
    }
    guard !starting, !pendingLegacyRetry else {
      VoiceDiagnostics.record("pip_start_skipped", fields: ["reason": "already_starting"])
      return
    }
    if manualStartRequested {
      if allowForegroundStart { startRequestAllowsForeground = true }
      VoiceDiagnostics.record("pip_start_requeued", fields: ["reason": "manual_request_exists"])
      if pipController == nil {
        updateMountState()
        onStateChanged?()
        return
      }
      beginStartupAttemptIfNeeded()
      onStateChanged?()
      return
    }
    if recoveryTask != nil {
      recoveryTask?.cancel()
      recoveryTask = nil
      recoveryAttemptsRemaining = 2
      needsReestablish = false
    }
    didRetryLegacyPiPStart = false
    lastError = nil
    manualStartRequested = true
    startRequestAllowsForeground = allowForegroundStart
    guard makeControllerIfNeeded() else {
      beginStartupBackgroundTask()
      scheduleStartTimeout(seconds: inForeground ? 12 : 6)
      updateMountState()
      VoiceDiagnostics.record(
        "pip_start_deferred",
        fields: ["reason": "source_not_mounted", "attached": String(sourceView.window != nil)]
      )
      onStateChanged?()
      return
    }
    beginStartupAttemptIfNeeded()
    VoiceDiagnostics.record("pip_start_queued", fields: ["summary": diagnosticSummary])
    onStateChanged?()
  }

  private func beginStartupAttemptIfNeeded() {
    guard isArmed, manualStartRequested, !starting, !pendingLegacyRetry,
      !isConfirmedActive, pipController != nil,
      !inForeground || startRequestAllowsForeground else { return }
    prepareForPiPStart()
    beginStartupBackgroundTask()
    if startTimeoutTask == nil {
      scheduleStartTimeout(seconds: inForeground ? 12 : 6)
    }
    requestPiPStartWhenReady(attempt: 0)
  }

  /// Pulses the compact content surface only on meaningful phase transitions.
  func updateVisualState(_ phase: VoicePhase, defaultHidden: Bool? = nil) {
    if let defaultHidden {
      self.defaultHidden = defaultHidden
    }
    guard currentPhase != phase else { return }
    currentPhase = phase
    guard isArmed, isReady else { return }
    pulseToggle.toggle()
    pulseView?.alpha = pulseToggle ? 0.001 : 0.002
    videoCallController?.view.layer.setNeedsDisplay()
  }

  func deactivate() {
    explicitStop = true
    isArmed = false
    didRefreshOnBackground = false
    needsReestablish = false
    didRetryLegacyPiPStart = false
    lockRecovery.reset()
    recoveryTask?.cancel()
    recoveryTask = nil
    endStartupBackgroundTask()
    disposeController(stop: true)
    lastError = nil
    updateMountState()
    onStateChanged?()
  }

  func handleMediaServicesReset() {
    guard isArmed else { return }
    let allowsForegroundStart = manualStartRequested && startRequestAllowsForeground
    let resumeStart = !inForeground || allowsForegroundStart
    disposeController(stop: false)
    needsReestablish = true
    lastError = "media_services_reset"
    if resumeStart {
      startIfPossible(allowForegroundStart: allowsForegroundStart)
    }
    updateMountState()
    onStateChanged?()
  }

  func handleScenePhaseChanged(isForeground: Bool) {
    let entered = isForeground && !inForeground
    inForeground = isForeground
    guard isArmed else {
      updateMountState()
      return
    }
    if isForeground {
      if !startRequestAllowsForeground && (manualStartRequested || starting) && !isConfirmedActive {
        // Cancel a background-only automatic start before it can flash a PiP window
        // while the user is back in the host app. Explicit keyboard/deep-link requests
        // set startRequestAllowsForeground and continue normally.
        needsReestablish = true
        disposeController(stop: true)
        endStartupBackgroundTask()
      }
      if entered { recoveryAttemptsRemaining = 2 }
      protectedDataUnavailable = !UIApplication.shared.isProtectedDataAvailable
      didRefreshOnBackground = false
      makeControllerIfNeeded()
      if isReady {
        installPostStartEnhancements()
      } else if isConfirmedActive && isSuspended {
        scheduleRecovery()
      } else if manualStartRequested && startRequestAllowsForeground {
        // Explicit keyboard/deep-link/manual starts may already be queried while
        // foreground. Auto keep-alive only arms here and starts on background.
        startIfPossible()
      }
    } else {
      startIfPossible(allowForegroundStart: false)
      refreshBackgroundContentIfNeeded()
    }
    updateMountState()
    onStateChanged?()
  }

  // MARK: - Internal Setup & VideoCall PiP Lifecycle

  private func observeSystemLifecycle() {
    let center = NotificationCenter.default
    for name in [
      UIApplication.protectedDataWillBecomeUnavailableNotification,
      UIApplication.protectedDataDidBecomeAvailableNotification,
    ] {
      notificationTokens.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
          let locked = notification.name == UIApplication.protectedDataWillBecomeUnavailableNotification
          Task { @MainActor [weak self] in
            self?.protectedDataChanged(locked: locked)
          }
        }
      )
    }
    notificationTokens.append(
      center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) {
        [weak self] _ in
        Task { @MainActor [weak self] in
          self?.didEnterBackground()
        }
      }
    )
  }

  private func didEnterBackground() {
    handleScenePhaseChanged(isForeground: false)
  }

  @discardableResult
  private func makeControllerIfNeeded() -> Bool {
    if pipController != nil { return true }
    guard isArmed, isSupported else {
      if !isSupported {
        lastError = "picture_in_picture_unsupported"
      }
      return false
    }
    // Create the ContentSource only after SwiftUI has mounted the source view in a window.
    guard sourceView.window != nil, !sourceView.bounds.isEmpty else { return false }

    let compactSize = Self.compactPiPSize
    let videoCall = AVPictureInPictureVideoCallViewController()
    videoCall.preferredContentSize = compactSize
    videoCall.view.frame = CGRect(origin: .zero, size: compactSize)
    videoCall.view.backgroundColor = .clear
    videoCall.view.isOpaque = false
    videoCall.view.layer.backgroundColor = UIColor.clear.cgColor
    videoCall.view.layer.isOpaque = false
    videoCall.view.clipsToBounds = true

    let pulse = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    pulse.backgroundColor = UIColor(white: 1, alpha: 0.001)
    pulse.isOpaque = false
    pulse.isUserInteractionEnabled = false
    pulse.accessibilityElementsHidden = true
    videoCall.view.addSubview(pulse)

    let source = AVPictureInPictureController.ContentSource(
      activeVideoCallSourceView: sourceView,
      contentViewController: videoCall
    )
    let candidate: AVPictureInPictureController
    if usePrivateHooks {
      let built = PiPHiddenControls.makeNativeController(source: source)
      candidate = built.controller
      hiddenControlsApplied = built.hiddenControlsApplied
    } else {
      candidate = AVPictureInPictureController(contentSource: source)
      hiddenControlsApplied = false
    }
    coexistenceApplied = false
    controlsStyleValue = nil
    candidate.delegate = self
    candidate.requiresLinearPlayback = true
    candidate.canStartPictureInPictureAutomaticallyFromInline = true
    videoCall.view.layoutIfNeeded()
    applyPiPControlsStyle(on: candidate)

    videoCallController = videoCall
    pulseView = pulse
    pipController = candidate

    observations = [
      candidate.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] candidate, _ in
        let identity = ObjectIdentifier(candidate)
        Task { @MainActor [weak self] in
          guard let self, self.matchesController(identity) else { return }
          VoiceDiagnostics.record(
            "pip_possible_changed",
            fields: [
              "possible": String(self.isPossible),
              "active": String(self.isActive),
              "confirmed": String(self.didConfirmStart),
              "content": self.contentSizeDescription,
            ]
          )
          // After a confirmed start the floating surface must stay collapsed; a late
          // possible-state KVO must not touch layout again.
          if !self.didConfirmStart {
            self.prepareForPiPStart()
          }
          if self.manualStartRequested && !self.starting && !self.isActive,
            !self.inForeground || self.startRequestAllowsForeground {
            self.requestPiPStartWhenReady(attempt: 0)
          }
          self.onStateChanged?()
        }
      },
      candidate.observe(\.isPictureInPictureActive, options: [.new]) { [weak self] candidate, _ in
        let identity = ObjectIdentifier(candidate)
        Task { @MainActor [weak self] in self?.playbackChanged(identity) }
      },
      candidate.observe(\.isPictureInPictureSuspended, options: [.new]) { [weak self] candidate, _ in
        let identity = ObjectIdentifier(candidate)
        Task { @MainActor [weak self] in self?.playbackChanged(identity) }
      },
    ]
    return true
  }

  /// Bounded readiness polling matching GlobalRefresh-PiP's `requestPiPStartWhenReady`:
  /// waits for `sourceView.window != nil && !sourceView.bounds.isEmpty && isPictureInPicturePossible`.
  private func requestPiPStartWhenReady(attempt: Int) {
    startRetryTask?.cancel()
    startRetryTask = nil
    guard isArmed, manualStartRequested, !starting, !isConfirmedActive, !protectedDataUnavailable else { return }
    let token = generation
    let delayMs: Int = attempt == 0 ? 0 : (attempt < 4 ? 50 : 150)
    startRetryTask = Task { @MainActor [weak self] in
      if delayMs > 0 {
        do { try await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000) } catch { return }
      }
      guard !Task.isCancelled, let self, self.generation == token else { return }
      self.startRetryTask = nil
      guard self.isArmed, self.manualStartRequested, !self.starting, !self.isConfirmedActive,
        !self.protectedDataUnavailable, let controller = self.pipController else { return }
      if self.inForeground && !self.startRequestAllowsForeground {
        self.needsReestablish = true
        self.disposeController(stop: true)
        self.endStartupBackgroundTask()
        self.onStateChanged?()
        return
      }

      let sourceReady = self.sourceView.window != nil && !self.sourceView.bounds.isEmpty
      if attempt == 0 || (sourceReady && controller.isPictureInPicturePossible) || attempt == 12 {
        VoiceDiagnostics.record(
          "pip_start_wait",
          fields: [
            "attempt": String(attempt),
            "sourceReady": String(sourceReady),
            "possible": String(controller.isPictureInPicturePossible),
            "attached": String(self.sourceView.window != nil),
            "width": String(format: "%.1f", self.sourceView.bounds.width),
            "height": String(format: "%.1f", self.sourceView.bounds.height),
          ]
        )
      }
      if sourceReady && controller.isPictureInPicturePossible {
        // A failed start can transiently report active before didStart; wait for it to clear.
        if controller.isPictureInPictureActive, !self.didConfirmStart {
          if attempt < 12 {
            self.requestPiPStartWhenReady(attempt: attempt + 1)
          }
          return
        }
        self.prepareForPiPStart()
        self.manualStartRequested = false
        self.starting = true
        VoiceDiagnostics.record("pip_start_called", fields: ["summary": self.diagnosticSummary])
        controller.startPictureInPicture()
        self.onStateChanged?()
        return
      }
      if attempt < 12 {
        self.requestPiPStartWhenReady(attempt: attempt + 1)
      }
  }
  }

  private func applyPiPControlsStyle(on controller: AVPictureInPictureController) {
    #if OPENLESS_APPSTORE
    controlsStyleValue = nil
    #else
    guard usePrivateHooks else {
      controlsStyleValue = nil
      return
    }
    let style = PiPHiddenControls.preferredControlsStyle()
    if PiPHiddenControls.setControlsStyleIfSupported(style, on: controller) {
      controlsStyleValue = style
      VoiceDiagnostics.record(
        "pip_controls_style",
        fields: ["style": String(style), "systemMajor": String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)]
      )
    } else {
      controlsStyleValue = nil
      VoiceDiagnostics.record(
        "pip_controls_style_skipped",
        fields: ["style": String(style), "reason": "unsupported_signature"]
      )
    }
    #endif
  }

  private func applyPiPContentSize(_ size: CGSize) {
    guard let videoCall = videoCallController else { return }
    let changed = appliedPiPSize != size
    appliedPiPSize = size
    videoCall.preferredContentSize = size
    videoCall.view.frame = CGRect(origin: .zero, size: size)
    videoCall.view.layoutIfNeeded()
    if changed {
      VoiceDiagnostics.record(
        "pip_content_size",
        fields: [
          "size": String(format: "%.1fx%.1f", size.width, size.height),
          "confirmed": String(didConfirmStart),
          "active": String(isActive),
          "possible": String(isPossible),
          "bounds": String(format: "%.1fx%.1f", videoCall.view.bounds.width, videoCall.view.bounds.height),
        ]
      )
    }
  }

  /// Flushes the source and VideoCall content layout before AVKit snapshots them for PiP.
  private func prepareForPiPStart() {
    applyPiPContentSize(didConfirmStart ? Self.hiddenPiPSize : Self.compactPiPSize)
    sourceView.setNeedsLayout()
    sourceView.layoutIfNeeded()
    if let superview = sourceView.superview {
      superview.setNeedsLayout()
      superview.layoutIfNeeded()
    }
    CATransaction.flush()
  }

  private func scheduleStartTimeout(seconds: Int = 6) {
    startTimeoutTask?.cancel()
    startTimeoutTask = nil
    let token = generation
    startTimeoutTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) } catch { return }
      guard let self, self.generation == token else { return }
      self.startTimeoutTask = nil
      if self.isActive && self.didConfirmStart {
        self.started()
      } else {
        VoiceDiagnostics.record("pip_start_timeout", fields: ["summary": self.diagnosticSummary])
        self.lastError = "picture_in_picture_start_timeout"
        self.needsReestablish = true
        if self.retryLegacyPiPStartIfNeeded(reason: "timeout") {
          self.onStateChanged?()
          return
        }
        if self.starting {
          self.disposeController(stop: true)
        } else {
          self.clearStartup()
        }
        if self.isArmed { _ = self.makeControllerIfNeeded() }
        self.scheduleRecovery()
        self.onStateChanged?()
      }
    }
  }

  private func matchesController(_ identity: ObjectIdentifier) -> Bool {
    pipController.map { ObjectIdentifier($0) == identity } == true
  }

  private func playbackChanged(_ identity: ObjectIdentifier) {
    guard matchesController(identity) else { return }
    VoiceDiagnostics.record(
      "pip_state_changed",
      fields: [
        "active": String(isActive),
        "possible": String(isPossible),
        "suspended": String(isSuspended),
        "ready": String(isReady),
        "confirmed": String(didConfirmStart),
      ]
    )
    if didConfirmStart && isReady {
      installPostStartEnhancements()
    } else if didConfirmStart && isSuspended && inForeground {
      scheduleRecovery()
    }
    // Before didStart, isPictureInPictureActive can briefly report true during a failed
    // startup; do not install coexistence/controls or trigger recovery from that transient.
    refreshBackgroundContentIfNeeded()
    updateMountState()
    onStateChanged?()
  }

  private func installPostStartEnhancements() {
    guard didConfirmStart, usePrivateHooks, let controller = pipController,
      controller.isPictureInPictureActive else { return }
    let token = generation
    let controllerID = ObjectIdentifier(controller)
    if coexistence.maintainControlsHidden(controller: controller) {
      hiddenControlsApplied = true
    }
    coexistenceApplied = true
    VoiceDiagnostics.record(
      "pip_coexistence_scheduled",
      fields: [
        "systemMajor": String(ProcessInfo.processInfo.operatingSystemVersion.majorVersion),
        "content": contentSizeDescription,
        "hiddenControls": String(hiddenControlsApplied),
      ]
    )
    coexistence.schedulePostStartCoexistence(
      controller: controller,
      isStillActive: { [weak self] in
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { self?.generation == token && self?.isReady == true }
      },
      onApplied: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, self.generation == token, let current = self.pipController,
            ObjectIdentifier(current) == controllerID else { return }
          _ = self.coexistence.maintainControlsHidden(controller: current)
          VoiceDiagnostics.record(
            "pip_coexistence_applied",
            fields: ["summary": self.diagnosticSummary, "content": self.contentSizeDescription]
          )
          self.onStateChanged?()
        }
      }
    )
  }

  private func protectedDataChanged(locked: Bool) {
    protectedDataUnavailable = locked
    if locked {
      didRefreshOnBackground = false
      lockRecovery.didLock(generation: generation, active: isConfirmedActive, recovering: isRecovering)
      // Lock only blocks new starts. Keep the controller so a live PiP window is not torn down.
      if isRecovering && !isConfirmedActive {
        needsReestablish = true
        recoveryTask?.cancel()
        recoveryTask = nil
        if starting { disposeController(stop: true) } else { clearStartup() }
        endStartupBackgroundTask()
      }
    } else {
      let recover = lockRecovery.consumeOnUnlock(generation: generation, active: isConfirmedActive)
      if isArmed {
        if isConfirmedActive {
          installPostStartEnhancements()
        } else if manualStartRequested {
          startIfPossible(allowForegroundStart: startRequestAllowsForeground)
        } else if recover && UIApplication.shared.applicationState != .active {
          startIfPossible(allowForegroundStart: false)
        }
      }
    }
    updateMountState()
    onStateChanged?()
  }

  private func updateMountState() {
    let next = isArmed
    if shouldMountSource != next {
      shouldMountSource = next
    }
  }

  private func refreshBackgroundContentIfNeeded() {
    guard isReady, !inForeground, !didRefreshOnBackground,
      UIApplication.shared.applicationState == .background else { return }
    didRefreshOnBackground = true
    pulseToggle.toggle()
    pulseView?.alpha = pulseToggle ? 0.01 : 0.02
    videoCallController?.view.layer.setNeedsDisplay()
  }

  private func clearStartup() {
    startRetryTask?.cancel()
    startRetryTask = nil
    startTimeoutTask?.cancel()
    startTimeoutTask = nil
    legacyRetryTask?.cancel()
    legacyRetryTask = nil
    pendingLegacyRetry = false
    starting = false
    manualStartRequested = false
    startRequestAllowsForeground = false
  }

  private func disposeController(stop: Bool) {
    generation = UUID()
    clearStartup()
    didConfirmStart = false
    observations.forEach { $0.invalidate() }
    observations.removeAll()
    let old = pipController
    pipController = nil
    videoCallController = nil
    pulseView = nil
    appliedPiPSize = nil
    old?.delegate = nil
    old?.canStartPictureInPictureAutomaticallyFromInline = false
    if stop {
      old?.stopPictureInPicture()
    }
    coexistence.restore()
    coexistenceApplied = false
    hiddenControlsApplied = false
    controlsStyleValue = nil
    updateMountState()
  }

  private func started() {
    clearStartup()
    didConfirmStart = true
    didRetryLegacyPiPStart = false
    recoveryTask?.cancel()
    recoveryTask = nil
    endStartupBackgroundTask()
    needsReestablish = false
    lastError = nil
    applyPiPContentSize(Self.hiddenPiPSize)
    CATransaction.flush()
    installPostStartEnhancements()
    refreshBackgroundContentIfNeeded()
    updateMountState()
    VoiceDiagnostics.record(
      "pip_started",
      fields: [
        "summary": diagnosticSummary,
        "content": contentSizeDescription,
        "bounds": String(format: "%.1fx%.1f", videoCallController?.view.bounds.width ?? 0, videoCallController?.view.bounds.height ?? 0),
      ]
    )
    NSLog("OPENLESS_PIP_STARTED %@", diagnosticSummary)
    onStateChanged?()
  }

  private func scheduleRecovery() {
    guard recoveryTask == nil else { return }
    guard isArmed, !explicitStop, !protectedDataUnavailable,
          recoveryAttemptsRemaining > 0 else {
      endStartupBackgroundTask()
      return
    }
    beginStartupBackgroundTask()
    let delay = recoveryAttemptsRemaining == 2 ? 350 : 900
    recoveryTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) } catch { return }
      guard let self else { return }
      self.recoveryTask = nil
      guard self.isArmed, !self.isReady, !self.protectedDataUnavailable,
            UIApplication.shared.isProtectedDataAvailable else {
        self.endStartupBackgroundTask()
        return
      }
      if self.inForeground && !self.manualStartRequested {
        // Never flash an automatic keep-alive window on a foreground return.
        self.needsReestablish = true
        self.endStartupBackgroundTask()
        self.onStateChanged?()
        return
      }
      self.recoveryAttemptsRemaining -= 1
      if self.isSuspended {
        // Give AVKit a chance to resume an existing window before replacing it.
        self.disposeController(stop: true)
      }
      self.startIfPossible(allowForegroundStart: self.startRequestAllowsForeground)
      if !self.isRecovering { self.endStartupBackgroundTask() }
    }
  }

  private func beginStartupBackgroundTask() {
    guard startupBackgroundTask == .invalid else { return }
    startupBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "OpenLessPiPStartup") { [weak self] in
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.endStartupBackgroundTask()
        self.recoveryTask?.cancel()
        self.recoveryTask = nil
        if !self.isActive {
          self.needsReestablish = self.isArmed
          self.disposeController(stop: true)
          self.onStateChanged?()
        }
      }
    }
  }

  private func endStartupBackgroundTask() {
    let id = startupBackgroundTask
    guard id != .invalid else { return }
    startupBackgroundTask = .invalid
    UIApplication.shared.endBackgroundTask(id)
  }

  /// One iOS 15 compatibility retry after AVKit rejects a start: re-assert compact 44pt
  /// geometry/layout and request a fresh start 0.2s later on the same controller.
  private func retryLegacyPiPStartIfNeeded(reason: String) -> Bool {
    guard isArmed, !explicitStop, !didRetryLegacyPiPStart, pipController != nil else { return false }
    guard !inForeground || startRequestAllowsForeground else { return false }
    didRetryLegacyPiPStart = true
    pendingLegacyRetry = true
    startRetryTask?.cancel()
    startRetryTask = nil
    startTimeoutTask?.cancel()
    startTimeoutTask = nil
    recoveryTask?.cancel()
    recoveryTask = nil
    legacyRetryTask?.cancel()
    let token = generation
    VoiceDiagnostics.record(
      "pip_legacy_retry_scheduled",
      fields: ["reason": reason, "summary": diagnosticSummary]
    )
    legacyRetryTask = Task { @MainActor [weak self] in
      do { try await Task.sleep(nanoseconds: 200_000_000) } catch { return }
      guard !Task.isCancelled, let self, self.generation == token else { return }
      self.legacyRetryTask = nil
      self.pendingLegacyRetry = false
      guard self.isArmed, let controller = self.pipController else {
        self.onStateChanged?()
        return
      }
      self.prepareForPiPStart()
      controller.requiresLinearPlayback = true
      controller.canStartPictureInPictureAutomaticallyFromInline = true
      self.didConfirmStart = false
      self.starting = false
      self.manualStartRequested = true
      self.beginStartupAttemptIfNeeded()
      self.onStateChanged?()
    }
    return true
  }

  private func stopped(_ identity: ObjectIdentifier, error: String? = nil, allowLegacyRetry: Bool = false) {
    guard matchesController(identity) else { return }
    VoiceDiagnostics.record(
      "pip_stopped",
      fields: ["error": error ?? "none", "allowRetry": String(allowLegacyRetry), "summary": diagnosticSummary]
    )
    if isArmed && !explicitStop {
      needsReestablish = true
      if !UIApplication.shared.isProtectedDataAvailable {
        lockRecovery.didLock(generation: generation, active: error == nil, recovering: isRecovering)
      }
      lockRecovery.didStop(generation: generation)
    }
    lastError = error ?? "picture_in_picture_stopped"
    if pendingLegacyRetry || legacyRetryTask != nil {
      // AVKit emits failedToStart twice and may also emit didStop; keep the same controller
      // alive until the single scheduled legacy retry runs.
      didConfirmStart = false
      starting = false
      manualStartRequested = false
      onStateChanged?()
      return
    }
    if !allowLegacyRetry, didRetryLegacyPiPStart, !didConfirmStart {
      // A didStop for the rejected start can arrive after the legacy retry has already
      // been consumed or requested; let the retry report its own outcome instead.
      return
    }
    if allowLegacyRetry, retryLegacyPiPStartIfNeeded(reason: error ?? "failed") {
      didConfirmStart = false
      starting = false
      manualStartRequested = false
      NSLog("OPENLESS_PIP_STOPPED %@", diagnosticSummary)
      onStateChanged?()
      return
    }
    disposeController(stop: false)
    scheduleRecovery()
    NSLog("OPENLESS_PIP_STOPPED %@", diagnosticSummary)
    onStateChanged?()
  }
}

extension PiPKeepAliveController: AVPictureInPictureControllerDelegate {
  nonisolated func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let identity = ObjectIdentifier(pictureInPictureController)
    if Thread.isMainThread {
      MainActor.assumeIsolated {
        guard self.matchesController(identity) else { return }
        if self.inForeground && !self.startRequestAllowsForeground && !self.isConfirmedActive {
          self.needsReestablish = true
          self.disposeController(stop: true)
          self.endStartupBackgroundTask()
          self.onStateChanged?()
          return
        }
        self.started()
      }
    } else {
      Task { @MainActor [weak self] in
        guard let self, self.matchesController(identity) else { return }
        if self.inForeground && !self.startRequestAllowsForeground && !self.isConfirmedActive {
          self.needsReestablish = true
          self.disposeController(stop: true)
          self.endStartupBackgroundTask()
          self.onStateChanged?()
          return
        }
        self.started()
      }
    }
  }

  nonisolated func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    let identity = ObjectIdentifier(pictureInPictureController)
    let nsError = error as NSError
    let message = nsError.localizedDescription
    VoiceDiagnostics.record(
      "pip_delegate_failed",
      fields: [
        "domain": nsError.domain,
        "code": String(nsError.code),
        "error": message,
        "reason": nsError.localizedFailureReason ?? "none",
        "recovery": nsError.localizedRecoverySuggestion ?? "none",
      ]
    )
    Task { @MainActor [weak self] in
      self?.stopped(identity, error: message, allowLegacyRetry: true)
    }
  }

  nonisolated func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    let identity = ObjectIdentifier(pictureInPictureController)
    Task { @MainActor [weak self] in
      self?.stopped(identity)
    }
  }
}
