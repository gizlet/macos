import AppKit
import GizletCore
import SwiftUI

/// The Virtual LAN page: the account's LANs as a native list. The ones it owns have a hosting
/// switch each, and a hosted one's status page opens in the browser; the rest is managed as on gizlet.io.
struct LanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let lan = model.lanModel!
        let publish = model.publishModel!
        content(lan, publish)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(l.lanTitle)
            .toolbar {
                if case .signedIn(let account) = publish.account {
                    ToolbarItem {
                        Button {
                            Task {
                                await lan.reloadList()
                                await lan.refreshDaemon()
                            }
                        } label: { Label(l.lanRefresh, systemImage: "arrow.clockwise") }
                            .help(l.lanRefresh)
                    }
                    ToolbarItem { AccountMenu(account: account) }
                }
            }
            .task {
                publish.start()
                lan.pageOpened()
            }
    }

    @ViewBuilder private func content(_ lan: LanModel, _ publish: PublishModel) -> some View {
        switch publish.account {
        case .unknown:
            ProgressView()
        case .signedOut:
            LanSignIn()
        case .authorizing(let code):
            CodePanel(code: code)
        case .signedIn:
            if lan.listLoaded {
                LanList()
            } else if let problem = lan.listProblem {
                EmptyState(symbol: "wifi.exclamationmark", title: l.lanCantLoad, message: problem) {
                    Button(l.lanTryAgain) { Task { await lan.reloadList() } }
                }
            } else {
                ProgressView()
            }
        }
    }
}

private struct LanSignIn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let publish = model.publishModel!
        CenteredPanel {
            HeroSymbol(symbol: "network")
            Text(l.lanTitle).font(.title2.bold())
            Text(l.lanSignedOut)
                .foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            if let problem = publish.signInProblem { NoticeBox(text: problem) }
            Button { publish.signIn() } label: { Text(l.lanSignIn) }
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
        }
    }
}

// MARK: The list

private struct LanList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var joinCode = ""
    @State private var joining = false
    @State private var creating = false
    @State private var editing: LanGateway?
    @State private var deleting: LanGateway?
    @State private var leaving: LanGateway?

    var body: some View {
        let lan = model.lanModel!
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header(lan)
                if let note = lan.note {
                    LanNoteBar(note: note) { lan.note = nil }
                }
                if !lan.daemonReachable || lan.daemonOutdated {
                    ServiceCard()
                }
                if !lan.invites.isEmpty || !lan.waitingApplicants.isEmpty {
                    waiting(lan)
                }
                owned(lan)
                joined(lan)
            }
            .padding(28)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .sheet(isPresented: $creating) {
            NewLanSheet().environment(model).environment(\.l, l)
        }
        .sheet(item: $editing) { gateway in
            LanSettingsSheet(gateway: gateway).environment(model).environment(\.l, l)
        }
        .sheet(isPresented: Binding(get: { lan.membersOf != nil }, set: { if !$0 { lan.membersOf = nil } })) {
            MembersSheet().environment(model).environment(\.l, l)
        }
        .confirmationDialog(deleting.map { l.lanDeleteTitle($0.name) } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { gateway in
            Button(l.lanDeleteConfirm, role: .destructive) { Task { await lan.deleteLAN(gateway) } }
            Button(l.lanCancel, role: .cancel) {}
        } message: { _ in
            Text(l.lanDeleteBody)
        }
        .confirmationDialog(leaving.map { l.lanLeaveTitle($0.name) } ?? "",
                            isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
                            titleVisibility: .visible, presenting: leaving) { gateway in
            Button(l.lanLeave, role: .destructive) { Task { await lan.leave(gateway) } }
            Button(l.lanCancel, role: .cancel) {}
        } message: { _ in
            Text(l.lanLeaveBody)
        }
        // The alert clears `takeover` as it closes, before its button acts: the button gets the
        // LAN the alert was presenting.
        .alert(lan.takeover.map { l.lanTakeoverTitle($0.name) } ?? "",
               isPresented: Binding(get: { lan.takeover != nil }, set: { if !$0 { lan.takeover = nil } }),
               presenting: lan.takeover) { gateway in
            Button(l.lanTakeoverConfirm) { lan.confirmTakeover(gateway) }
            Button(l.lanCancel, role: .cancel) {}
        } message: { _ in
            Text(l.lanTakeoverBody)
        }
    }

    private func header(_ lan: LanModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(l.lanTitle).font(.largeTitle.bold())
                Spacer()
                Button { creating = true } label: { Label(l.lanNew, systemImage: "plus").labelStyle(.titleAndIcon) }
                    .buttonStyle(.borderedProminent)
            }
            HStack(spacing: 7) {
                LanDot(color: lan.hostingCount > 0 ? .green : Color.secondary.opacity(0.45))
                Text(lan.hostingCount > 0 ? l.lanSummaryHosting(lans: lan.hostingCount, devices: lan.devicesOnline) : l.lanSummaryIdle)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                TextField(l.lanJoinPlaceholder, text: $joinCode)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 260)
                    .onSubmit(join)
                Button(l.lanRequestToJoin, action: join)
                    .disabled(joining || joinCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if joining { ProgressView().controlSize(.small) }
            }
        }
    }

    private func join() {
        let lan = model.lanModel!
        let code = joinCode
        guard !joining, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        joining = true
        Task {
            if await lan.requestToJoin(code: code) { joinCode = "" }
            joining = false
        }
    }

    private func waiting(_ lan: LanModel) -> some View {
        LanSection(title: l.lanWaitingHeader, subtitle: nil) {
            ForEach(Array(lan.invites.enumerated()), id: \.element.id) { index, invite in
                if index > 0 { Divider().padding(.leading, 62) }
                WaitingRow(symbol: "envelope.fill", tint: .blue,
                           title: l.lanInviteRow(owner: invite.invitedByHandle ?? invite.ownerHandle ?? invite.ownerName, name: invite.gatewayName),
                           subtitle: l.lanInviteSub, busy: lan.working) {
                    Button(l.lanDecline) { Task { await lan.declineInvite(invite) } }
                    Button(l.lanAccept) { Task { await lan.acceptInvite(invite) } }.buttonStyle(.borderedProminent)
                }
            }
            ForEach(Array(lan.waitingApplicants.enumerated()), id: \.element.id) { index, applicant in
                if index > 0 || !lan.invites.isEmpty { Divider().padding(.leading, 62) }
                WaitingRow(symbol: "person.fill.badge.plus", tint: .orange,
                           title: l.lanApplicationRow(user: applicant.member.handle ?? applicant.member.name, name: applicant.gateway.name),
                           subtitle: l.lanApplicationSub, busy: lan.working) {
                    Button(l.lanReject) { Task { await lan.remove(applicant.member, from: applicant.gateway.id) } }
                    Button(l.lanApprove) { Task { await lan.approve(applicant.member, in: applicant.gateway.id) } }.buttonStyle(.borderedProminent)
                }
            }
        }
    }

    private func owned(_ lan: LanModel) -> some View {
        LanSection(title: l.lanOwnedHeader, subtitle: l.lanOwnedSub) {
            if lan.ownedGateways.isEmpty {
                Text(l.lanEmptyOwned).foregroundStyle(.secondary).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(lan.ownedGateways.enumerated()), id: \.element.id) { index, gateway in
                    if index > 0 { Divider().padding(.leading, 62) }
                    OwnedRow(gateway: gateway, edit: { editing = gateway }, delete: { deleting = gateway })
                }
            }
        }
    }

    private func joined(_ lan: LanModel) -> some View {
        LanSection(title: l.lanJoinedHeader, subtitle: l.lanJoinedSub) {
            if lan.joinedGateways.isEmpty && lan.applications.isEmpty {
                Text(l.lanEmptyJoined).foregroundStyle(.secondary).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(lan.joinedGateways.enumerated()), id: \.element.id) { index, gateway in
                    if index > 0 { Divider().padding(.leading, 62) }
                    JoinedRow(name: gateway.name, online: gateway.online,
                              detail: l.lanCreatedBy(gateway.ownerHandle ?? gateway.ownerName)) {
                        Button(l.lanLeave) { leaving = gateway }
                    }
                }
                ForEach(Array(lan.applications.enumerated()), id: \.element.id) { index, application in
                    if index > 0 || !lan.joinedGateways.isEmpty { Divider().padding(.leading, 62) }
                    JoinedRow(name: application.gatewayName, online: nil,
                              detail: l.lanRequested(application.ownerHandle ?? application.ownerName)) {
                        Button(l.lanWithdraw) { Task { await lan.withdraw(application) } }.disabled(lan.working)
                    }
                }
            }
        }
    }
}

/// A titled group of rows on one card.
private struct LanSection<Rows: View>: View {
    let title: String
    let subtitle: String?
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title).font(.title3.weight(.semibold))
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            }
            Card(padding: 0, spacing: 0) { rows() }
        }
    }
}

/// The LAN mark of a row: lit while this computer hosts it.
private struct LanGlyph: View {
    var tint: Color = .secondary
    var symbol = "network"
    var active = false

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .medium))
            .foregroundStyle(active ? Color.white : tint)
            .frame(width: 32, height: 32)
            .background(active ? Color.green : tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct LanDot: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
    }
}

private struct LanChip: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background((tint == .secondary ? Color.primary.opacity(0.07) : tint.opacity(0.15)), in: Capsule())
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
    }
}

private struct LanNoteBar: View {
    let note: LanModel.Note
    let close: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: note.kind == .success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .foregroundStyle(note.kind == .success ? Color.green : Color.red)
            Text(note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: close) { Image(systemName: "xmark").font(.caption.weight(.bold)) }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background((note.kind == .success ? Color.green : Color.red).opacity(0.1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Turning the background service on, or restarting an older one: hosting needs it, managing does not.
private struct ServiceCard: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let lan = model.lanModel!
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bolt.horizontal.circle.fill").font(.title2).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(title(lan)).font(.headline)
                Text(message(lan)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let problem = lan.serviceProblem {
                    Text(problem).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                HStack(spacing: 8) {
                    if lan.daemonOutdated || lan.registration == .enabled {
                        Button(l.lanServiceRestart) { lan.restartService() }.buttonStyle(.borderedProminent)
                    } else if lan.registration == .requiresApproval {
                        Button(l.lanServiceOpenSettings) { lan.openSystemSettings() }.buttonStyle(.borderedProminent)
                    } else {
                        Button(l.lanServiceEnable) { lan.enableService() }.buttonStyle(.borderedProminent)
                    }
                    Button(l.lanServiceCheck) { Task { await lan.refreshDaemon() } }
                    if lan.serviceBusy { ProgressView().controlSize(.small) }
                }
                .disabled(lan.serviceBusy)
                .padding(.top, 2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.orange.opacity(0.3)))
    }

    private func title(_ lan: LanModel) -> String {
        if !lan.daemonOutdated, lan.registration == .enabled { return l.lanServiceUnavailable }
        return l.lanServiceTitle
    }

    private func message(_ lan: LanModel) -> String {
        if lan.daemonOutdated { return l.lanServiceOutdated }
        if lan.registration == .requiresApproval { return l.lanServiceApproval }
        return l.lanServiceBody
    }
}

// MARK: Rows

private struct WaitingRow<Actions: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let subtitle: String
    var busy = false
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 14) {
            LanGlyph(tint: tint, symbol: symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions() }.disabled(busy)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

private struct OwnedRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    let gateway: LanGateway
    let edit: () -> Void
    let delete: () -> Void
    @State private var hovering = false

    var body: some View {
        let lan = model.lanModel!
        let host = lan.hosts[gateway.id]
        let running = host?.isRunning == true && lan.switching[gateway.id] == nil
        HStack(spacing: 14) {
            LanGlyph(active: running)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(gateway.name).font(.headline).lineLimit(1)
                    if gateway.pendingCount > 0 { LanChip(text: l.lanRequestCount(gateway.pendingCount), tint: .orange) }
                }
                stateLine(lan, host)
            }
            Spacer(minLength: 12)
            if running {
                Button { lan.openStatusPage(gateway.id) } label: {
                    Label(l.lanStatusPage, systemImage: "arrow.up.right.square").labelStyle(.titleAndIcon)
                }
            }
            Button(l.lanMembers) { lan.openMembers(gateway) }
            Menu {
                Button(l.lanSettings, action: edit)
                Divider()
                Button(l.lanDelete, role: .destructive, action: delete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(l.lanMore)
            Toggle(l.lanHostToggle(gateway.name), isOn: Binding(get: { lan.isOn(gateway.id) }, set: { lan.setHosting(gateway, on: $0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(l.lanHostToggle(gateway.name))
                .disabled(!lan.daemonReachable || lan.daemonOutdated || lan.switching[gateway.id] != nil || host?.state == "stopping")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(hovering && running ? Color.primary.opacity(0.035) : Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if running { lan.openStatusPage(gateway.id) } }
    }

    @ViewBuilder private func stateLine(_ lan: LanModel, _ host: LanHost?) -> some View {
        let members = Text(" · \(l.lanMemberCount(gateway.memberCount))")
        HStack(spacing: 6) {
            if let target = lan.switching[gateway.id] {
                ProgressView().controlSize(.mini)
                Text(target ? l.lanStarting : l.lanStopping) + members
            } else if let host, host.state == "starting" || host.state == "stopping" {
                ProgressView().controlSize(.mini)
                Text(host.state == "starting" ? l.lanStarting : l.lanStopping) + members
            } else if let host, host.isRunning {
                LanDot(color: .green)
                Text("\(l.lanHosting) · \(host.subnet) · \(l.lanDevicesOnline(lan.statuses[gateway.id]?.peers.count ?? 0))") + members
            } else if let problem = lan.problem(gateway.id) {
                LanDot(color: problem.ended ? .orange : .red)
                Text(problem.text).foregroundColor(problem.ended ? .orange : .red) + members
            } else if lan.isHostedElsewhere(gateway) {
                LanDot(color: .blue)
                Text(l.lanHostedElsewhere) + members
            } else {
                LanDot(color: Color.secondary.opacity(0.45))
                Text(lan.storedNet(gateway.id).map { "\(l.lanNotHosted) · \(LanNets.subnet($0))" } ?? l.lanNotHosted) + members
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}

private struct JoinedRow<Actions: View>: View {
    @Environment(\.l) private var l
    let name: String
    /// nil while the request waits for the owner.
    let online: Bool?
    let detail: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(spacing: 14) {
            LanGlyph(symbol: online == nil ? "hourglass" : "network")
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    if let online {
                        LanDot(color: online ? .green : Color.secondary.opacity(0.45))
                        Text("\(online ? l.lanOnline : l.lanOffline) · \(detail)")
                    } else {
                        Text(detail)
                    }
                }
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) { actions() }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// MARK: Sheets

struct NewLanSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.lanNew).font(.title2.bold())
            Text(l.lanNewBody).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(l.lanName, text: $name).textFieldStyle(.roundedBorder).onSubmit(create)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(l.lanCancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l.lanCreate, action: create)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 420)
    }

    private func create() {
        guard !saving else { return }
        saving = true
        Task {
            problem = await model.lanModel.createLAN(named: name)
            saving = false
            if problem == nil { dismiss() }
        }
    }
}

struct LanSettingsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    let gateway: LanGateway
    @State private var name = ""
    @State private var maxDevices = ""
    @State private var problem: String?
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(l.lanSettingsTitle(gateway.name)).font(.title2.bold())
            Form {
                TextField(l.lanName, text: $name)
                TextField(l.lanMaxDevices, text: $maxDevices)
            }
            .formStyle(.columns)
            if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                if saving { ProgressView().controlSize(.small) }
                Button(l.lanCancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(l.lanSave, action: save).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(saving)
            }
        }
        .padding(22)
        .frame(width: 460)
        .onAppear {
            name = gateway.name
            maxDevices = String(gateway.maxDevices)
        }
    }

    private func save() {
        guard !saving else { return }
        guard let count = Int(maxDevices.trimmingCharacters(in: .whitespaces)), (2...253).contains(count) else {
            problem = l.lanBadMaxDevices
            return
        }
        saving = true
        Task {
            problem = await model.lanModel.saveSettings(gateway, name: name, maxDevices: count)
            saving = false
            if problem == nil { dismiss() }
        }
    }
}

struct MembersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @State private var handle = ""
    @State private var inviteProblem: String?
    @State private var inviting = false
    @State private var kicking: LanMember?
    @State private var copied = false

    var body: some View {
        let lan = model.lanModel!
        Group {
            if let gateway = lan.membersGateway {
                sheet(lan, gateway)
            } else {
                ProgressView().padding(40).frame(width: 560)
            }
        }
    }

    private func sheet(_ lan: LanModel, _ gateway: LanGateway) -> some View {
        let online = Set(lan.statuses[gateway.id]?.peers.compactMap(\.userID) ?? [])
        return VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(l.lanMembersTitle(gateway.name)).font(.title2.bold())
                Text(l.lanMembersSub(members: gateway.memberCount, maxDevices: gateway.maxDevices)).foregroundStyle(.secondary)
            }
            Card(padding: 14, spacing: 10) {
                HStack(spacing: 10) {
                    Text(l.lanJoinCode).foregroundStyle(.secondary)
                    Text(gateway.joinCode ?? "—").font(.system(.title3, design: .monospaced).weight(.semibold)).textSelection(.enabled)
                    Spacer()
                    Button(copied ? "✓" : l.lanCopy) {
                        guard let code = gateway.joinCode else { return }
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                        copied = true
                    }
                    .disabled(gateway.joinCode == nil)
                    Button(l.lanReset) {
                        copied = false
                        Task { await lan.resetJoinCode(gateway.id) }
                    }
                    .disabled(lan.working)
                }
                Toggle(l.lanAcceptApplies, isOn: Binding(get: { gateway.acceptApplies }, set: { on in Task { await lan.setAcceptApplies(gateway.id, on) } }))
                    .disabled(lan.working)
            }
            HStack(spacing: 8) {
                TextField(l.lanInvitePlaceholder, text: $handle).textFieldStyle(.roundedBorder).onSubmit { invite(gateway.id) }
                Button(l.lanInvite) { invite(gateway.id) }
                    .disabled(inviting || handle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let inviteProblem { Text(inviteProblem).font(.callout).foregroundStyle(.red) }
            if let problem = lan.note, problem.kind == .failure {
                Text(problem.text).font(.callout).foregroundStyle(.red)
            }
            ScrollView {
                VStack(spacing: 0) {
                    if let problem = lan.membersProblem {
                        Text(problem).foregroundStyle(.red).padding(12)
                    } else if !lan.membersLoaded {
                        ProgressView().padding(20)
                    }
                    ForEach(Array(lan.members.enumerated()), id: \.element.id) { index, member in
                        if index > 0 { Divider() }
                        memberRow(lan, gateway, member, online: online.contains(member.userID))
                    }
                }
            }
            .frame(minHeight: 140, maxHeight: 300)
            .background(CardSurface())
            Text(l.lanKickNote).font(.caption).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button(l.lanDone) { lan.membersOf = nil }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 580)
        .confirmationDialog(kicking.map { l.lanKickTitle($0.handle ?? $0.name) } ?? "",
                            isPresented: Binding(get: { kicking != nil }, set: { if !$0 { kicking = nil } }),
                            titleVisibility: .visible, presenting: kicking) { member in
            Button(l.lanKick, role: .destructive) { Task { await lan.remove(member, from: gateway.id) } }
            Button(l.lanCancel, role: .cancel) {}
        } message: { _ in
            Text(l.lanKickNote)
        }
    }

    private func memberRow(_ lan: LanModel, _ gateway: LanGateway, _ member: LanMember, online: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name.isEmpty ? (member.handle ?? member.userID) : member.name).font(.body.weight(.medium))
                if let handle = member.handle { Text("@\(handle)").font(.caption).foregroundStyle(.secondary) }
            }
            tag(member)
            if online { LanChip(text: l.lanDeviceOnline, tint: .green) }
            Spacer(minLength: 8)
            if member.role != "admin" {
                switch member.status {
                case "pending_admin":
                    Button(l.lanReject) { Task { await lan.remove(member, from: gateway.id) } }
                    Button(l.lanApprove) { Task { await lan.approve(member, in: gateway.id) } }.buttonStyle(.borderedProminent)
                case "pending_user":
                    Button(l.lanRevokeInvite) { Task { await lan.remove(member, from: gateway.id) } }
                case "kicked":
                    if let handle = member.handle {
                        Button(l.lanReinvite) { Task { inviteProblem = await lan.invite(handle: handle, to: gateway.id) } }
                    }
                default:
                    Button(l.lanKick) { kicking = member }
                }
            }
        }
        .disabled(lan.working)
        .padding(.horizontal, 12).padding(.vertical, 9)
    }

    @ViewBuilder private func tag(_ member: LanMember) -> some View {
        if member.role == "admin" {
            LanChip(text: l.lanTagOwner, tint: .accentColor)
        } else {
            switch member.status {
            case "pending_admin": LanChip(text: l.lanTagApplied, tint: .orange)
            case "pending_user": LanChip(text: l.lanTagInvited, tint: .blue)
            case "kicked": LanChip(text: l.lanTagKicked, tint: .red)
            default: LanChip(text: l.lanTagMember)
            }
        }
    }

    private func invite(_ gatewayID: String) {
        guard !inviting else { return }
        inviting = true
        let text = handle
        Task {
            inviteProblem = await model.lanModel.invite(handle: text, to: gatewayID)
            inviting = false
            if inviteProblem == nil { handle = "" }
        }
    }
}
