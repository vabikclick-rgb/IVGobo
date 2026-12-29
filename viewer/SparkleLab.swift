#if (IVGOBO_SPARKLE_LAB && IVGOBO_UPDATE_LAB) || IVGOBO_SPARKLE
import AppKit
import Sparkle

#if IVGOBO_SPARKLE && (IVGOBO_SPARKLE_LAB || IVGOBO_UPDATE_LAB)
#error("Release updates cannot include the test harness")
#endif
/// Shared UI and project handoff. The release channel has no loopback or test controls.
@MainActor
final class AppUpdates: NSObject, SPUUserDriver {
    private let windowClaim: FileHandle
    private var approved: (target: String, version: String)?
    private let studio: Studio
    private let root: URL
    private let build: String
    private var updater: SPUUpdater!

    private let panel = UpdatePanel()
    private var waiting: Task<Void,Never>?
    private var decision: ((SPUUserUpdateChoice)->Void)?
    private var cancellation: (() -> Void)?
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    private var lastPaint = 0.0
    private var installing = false
    private var cancelled = false
    private(set) var locked = false
    #if IVGOBO_SPARKLE_LAB
    func pauseForFailureTest() -> Bool {
        guard installing, trial("failure") else { return false }
        record("Installer awaiting exit")
        DispatchQueue.main.asyncAfter(deadline:.now()+15) { Darwin._exit(44) }
        return true
    }
    #endif
    var preventExit: Bool { locked && !installing }
    private let action = NSMenuItem(title:"Check for Updates…",action:#selector(check),keyEquivalent:"")
    private var manual = false
    #if IVGOBO_SPARKLE
    private let automatic = NSMenuItem(title:"Automatically Check for Updates",action:#selector(toggleAutomatic),keyEquivalent:"")
    @objc private func toggleAutomatic() {
        updater.automaticallyChecksForUpdates.toggle()
        automatic.state = updater.automaticallyChecksForUpdates ? .on : .off
    }
    #else
    private func trial(_ mode:String) -> Bool { CommandLine.arguments.contains("--ivgobo-local-"+mode) }
    #endif
    private func record(_ event:String) {
        studio.status=event
        #if IVGOBO_SPARKLE_LAB
        try? Data((event+"\n").utf8).write(to:Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("result"),options:.atomic)
        #endif
    }

    init(studio:Studio,menu:NSMenu,explicit:URL?) throws {
        let bundle=Bundle.main
        #if IVGOBO_SPARKLE
        let base=UpdateLease.support
        guard bundle.bundleIdentifier == "com.ivvideo.ivgobo",
              bundle.object(forInfoDictionaryKey:"SUFeedURL") as? String == ReleaseChannel.feed,
              let key=bundle.object(forInfoDictionaryKey:"SUPublicEDKey") as? String,
              Data(base64Encoded:key)?.count == 32,
              ["SURequireSignedFeed","SURequireFeedBundleIdentifier","SUVerifyUpdateBeforeExtraction"]
                .allSatisfy({bundle.object(forInfoDictionaryKey:$0) as? Bool == true})
        else { throw UpdateLease.Issue.unavailable }
        #else
        let host=bundle.bundleURL.deletingLastPathComponent()
        let base=host.deletingLastPathComponent()
        guard bundle.bundleIdentifier=="local.ivgobo.update-lab", host.lastPathComponent=="host",
              base.deletingLastPathComponent().lastPathComponent=="feedK",
              let feed=bundle.object(forInfoDictionaryKey:"SUFeedURL") as? String,
              URL(string:feed)?.host=="127.0.0.1",
              ["SURequireSignedFeed","SURequireFeedBundleIdentifier","SUVerifyUpdateBeforeExtraction"]
                .allSatisfy({bundle.object(forInfoDictionaryKey:$0) as? Bool == true})
        else { throw UpdateLease.Issue.unavailable }
        #endif
        self.studio=studio
        build=try String(contentsOf:bundle.resourceURL!.appendingPathComponent("BuildID.txt"),encoding:.utf8)
            .trimmingCharacters(in:.whitespacesAndNewlines)
        root=try UpdateHandoff.store(base:base,build:build)
        windowClaim=try UpdateHandoff.claimWindow(root)
        super.init()
        #if IVGOBO_SPARKLE
        let initial = explicit
        #else
        setenv("IVGOBO_UPDATE_LAB_ROOT",root.path,1)
        var initial = explicit
        if initial == nil, let path = ProcessInfo.processInfo.environment["IVGOBO_LAB_PROJECT"],
           try UpdateHandoff.generation(root) == Data(build.utf8) {
            initial = URL(fileURLWithPath:path)
        }
        #endif
        let restored = try UpdateHandoff.restore(studio:studio,root:root,build:build,
            version:bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "",explicit:initial)
        action.target=self
        menu.insertItem(action,at:1)
        #if IVGOBO_SPARKLE
        automatic.target=self
        menu.insertItem(automatic,at:2)
        #endif
        updater=SPUUpdater(hostBundle:bundle,applicationBundle:bundle,userDriver:self,delegate:nil)
        try updater.start()
        #if IVGOBO_SPARKLE
        automatic.state = updater.automaticallyChecksForUpdates ? .on : .off
        if restored == .recovered {
            panel.message(title:"Update interrupted",detail:"Your current version is ready. Check for updates to try again.")
        } else if restored == .updated { record("IVGobo updated") }
        #else
        if trial("recovery") {
            record("Recovered " + (studio.session.file?.id.uuidString ?? "none"))
        } else if restored == .recovered {
            record("Recovered "+build)
            panel.message(title:"Update interrupted",detail:"Your current version is ready. Check for updates to try again.")
        } else if restored == .updated {
            record("Restored "+build)
        } else {
            DispatchQueue.main.async { self.updater.checkForUpdatesInBackground() }
        }
        #endif
    }

    @objc private func check() {
        guard updater.canCheckForUpdates, !locked, decision == nil else { return }
        cancelled=false
        manual=true
        updater.checkForUpdates()
    }
    private func cancelUpdate() {
        guard let callback=cancellation else { return }
        cancellation=nil
        cancelled=true
        panel.progress(title:"Cancelling…",detail:"Keeping your current version.",fraction:nil,cancel:nil)
        callback()
    }
    func show(_ request:SPUUpdatePermissionRequest,reply:@escaping (SUUpdatePermissionResponse)->Void) {
        #if IVGOBO_SPARKLE
        panel.permission { [weak self] enabled in
            reply(SUUpdatePermissionResponse(automaticUpdateChecks:enabled,sendSystemProfile:false))
            self?.automatic.state = enabled ? .on : .off
        }
        #else
        reply(SUUpdatePermissionResponse(automaticUpdateChecks:false,sendSystemProfile:false))
        #endif
    }
    func showUserInitiatedUpdateCheck(cancellation:@escaping ()->Void) {
        self.cancellation=cancellation
        panel.progress(title:"Checking for updates…",detail:"Contacting the update server.",fraction:nil,cancel:cancelUpdate)
    }
    func showUpdateFound(with item:SUAppcastItem,state:SPUUserUpdateState,reply:@escaping (SPUUserUpdateChoice)->Void) {
        cancellation=nil
        let showMessage=manual
        manual=false
        #if IVGOBO_SPARKLE
        let valid=ReleaseChannel.accepts(item.fileURL,version:item.displayVersionString,build:item.versionString)
        #else
        let valid=item.fileURL?.host=="127.0.0.1" && item.fileURL?.port == updater.feedURL?.port && ["/Update.zip","/Update.dmg"].contains(item.fileURL?.path ?? "")
        #endif
        guard item.signingValidationStatus == .succeeded, valid,
              let target=item.propertiesDictionary["sparkle:ivgoboBuildID"] as? String,
              UUID(uuidString:target) != nil, target != build, !cancelled
        else {
            record("Update not approved")
            reply(.dismiss)
            if showMessage { panel.message(title:"Update unavailable",detail:"The update could not be verified.") }
            return
        }
        decision=reply
        let install = { [weak self] in self?.reserve(target,item.versionString); return }
        let later = { [weak self] in self?.postpone("Update postponed"); return }
        let busy = !studio.canChange || (try? UpdateLease.acquire(studio.engine,exclusive:true)) == nil
        panel.offer(version:item.displayVersionString,size:item.contentLength,busy:busy,install:install,later:later)
        #if IVGOBO_SPARKLE_LAB
        if trial("later") { later() }
        else if trial("install") || trial("cancel") || trial("waitcancel") || trial("interrupt") || trial("authorized") || trial("failure") { install() }
        #endif
    }
    private func postpone(_ status:String) {
        waiting?.cancel()
        waiting=nil
        let reply=decision
        decision=nil
        panel.hide()
        record(status)
        reply?(.dismiss)
    }
    private func reserve(_ target:String,_ version:String) {
        guard decision != nil else { return }
        var detail="Waiting for work to finish. Your agent can keep running."
        do {
            if try studio.withUpdateReservation({
                try UpdateHandoff.prepare(studio:studio,root:root,from:build,to:target,version:version)
            }) {
                approved=(target,version)
                locked=true
        #if IVGOBO_SPARKLE_LAB
                if trial("interrupt") { Darwin._exit(42) }
        #endif
                waiting=nil
                studio.window.ignoresMouseEvents=true
                NSApp.mainMenu?.items.dropFirst().forEach { $0.isHidden=true }
                studio.window.orderOut(nil)
                record("Downloading update…")
                panel.progress(title:"Preparing download…",detail:"Project saved.",fraction:nil,cancel:nil)
                let reply=decision
                decision=nil
                reply?(.install)
                return
            }
            if studio.saveError { throw DocumentError.changed }
            detail="Finish editing or close the open dialog to continue."
        } catch UpdateLease.Issue.busy {
        } catch UpdateLease.Issue.unfinished {
            detail=UpdateLease.Issue.unfinished.description
        } catch {
            postpone("Project could not be saved safely")
            panel.message(title:"Update postponed",detail:"Check the project on disk and save your work before retrying.")
            return
        }
        if waiting == nil {
            record("Waiting for work")
        #if IVGOBO_SPARKLE_LAB
            if trial("waitcancel") { postpone("Wait cancelled"); return }
        #endif
        }
        panel.progress(title:"Waiting to update",detail:detail,fraction:nil,cancel:{ [weak self] in self?.postpone("Wait cancelled") })
        waiting=Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(800)) } catch { return }
            self?.reserve(target,version)
        }
    }
    func showUpdateReleaseNotes(with downloadData:SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error:any Error) {}
    func showUpdateNotFoundWithError(_ error:any Error,acknowledgement:@escaping ()->Void) {
        let notify = manual && !cancelled
        manual=false
        cancellation=nil
        record("No new version found")
        acknowledgement()
        if notify { panel.message(title:"You’re up to date",detail:"You have the latest compatible version of IVGobo.") }
    }
    func showUpdaterError(_ error:any Error,acknowledgement:@escaping ()->Void) {
        let notify = manual || locked
        manual=false
        let description=error.localizedDescription
        acknowledgement()
        if !cancelled {
            dismissUpdateInstallation()
            record("Update error: "+description)
            if notify { panel.message(title:"Update failed",detail:description) }
        }
    }
    func showDownloadInitiated(cancellation:@escaping ()->Void) {
        self.cancellation=cancellation
        expected=0
        received=0
        lastPaint=0
        panel.progress(title:"Downloading update",detail:"Starting transfer…",fraction:nil,cancel:cancelUpdate)
        #if IVGOBO_SPARKLE_LAB
        if trial("cancel") { DispatchQueue.main.async { self.cancelUpdate() } }
        #endif
    }
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength:UInt64) { expected=expectedContentLength }
    func showDownloadDidReceiveData(ofLength length:UInt64) {
        guard !cancelled, cancellation != nil else { return }
        received += min(length,UInt64.max-received)
        let now=ProcessInfo.processInfo.systemUptime
        guard now-lastPaint > 0.1 || received==expected else { return }
        lastPaint=now
        let bytes=ByteCountFormatter.string(fromByteCount:Int64(clamping:received),countStyle:.file)
        panel.progress(title:"Downloading update",detail:bytes+" received",
            fraction:expected>0 ? min(1,Double(received)/Double(expected)) : nil,cancel:cancelUpdate)
    }
    func showDownloadDidStartExtractingUpdate() {
        cancellation=nil
        record("Verifying package…")
        showExtractionReceivedProgress(0)
    }
    func showExtractionReceivedProgress(_ progress:Double) {
        panel.progress(title:"Preparing update",detail:"Verifying and unpacking files.",fraction:progress,cancel:nil)
    }
    func showReady(toInstallAndRelaunch reply:@escaping (SPUUserUpdateChoice)->Void) {
        do {
            guard let approved, locked, !cancelled else { throw UpdateLease.Issue.stale }
            try UpdateHandoff.authorize(studio:studio,root:root,build:build,target:approved.target,version:approved.version)
        #if IVGOBO_SPARKLE_LAB
            if trial("authorized") { Darwin._exit(43) }
        #endif
            installing=true
            panel.progress(title:"Installing update…",detail:"IVGobo will reopen automatically.",fraction:nil,cancel:nil)
            record("Installing update…")
            reply(.install)
        } catch {
            reply(.skip)
            dismissUpdateInstallation()
            if error is UpdateLease.Issue {
                record("Cannot confirm installer state")
                panel.message(title:"Update postponed",detail:"The installer could not be verified.")
                return
            }
            record("Project changed. Installation cancelled.")
            panel.message(title:"Installation cancelled",detail:"Your project changed during the download.")
        }
    }
    func showInstallingUpdate(withApplicationTerminated applicationTerminated:Bool,retryTerminatingApplication:@escaping ()->Void) {}
    func showUpdateInstalledAndRelaunched(_ relaunched:Bool,acknowledgement:@escaping ()->Void) { acknowledgement() }
    func dismissUpdateInstallation() {
        cancellation=nil
        waiting?.cancel()
        waiting=nil
        decision=nil
        guard !installing else { return }
        panel.hide()
        if locked {
            do { try UpdateHandoff.cancel(root:root,build:build) }
            catch { record("Recovery required"); return }
            approved=nil
            locked=false
            NSApp.mainMenu?.items.dropFirst().forEach { $0.isHidden=false }
            studio.window.ignoresMouseEvents=false
            studio.window.makeKeyAndOrderFront(nil)
        }
        if cancelled { record("Update cancelled") }
        manual=false
        cancelled=false
    }
}
#endif
