import AppKit
import GizletCore
import SwiftUI
import WebKit

struct LanView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l

    var body: some View {
        let lan = model.lanModel!
        VStack(spacing: 0) {
            header(lan)
            Divider()
            if lan.daemonReachable {
                if let url = lan.dashboardURL {
                    LanDashboardWebView(url: url)
                } else {
                    ContentUnavailableView {
                        ProgressView()
                    } description: {
                        Text(l("Loading Virtual LAN Dashboard…", "正在加载虚拟局域网控制台…", "仮想 LAN ダッシュボードを読み込み中…", "正在載入虛擬區域網路控制台…"))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                setupCard(lan)
            }
        }
        .onAppear { lan.pageOpened() }
    }

    private func header(_ lan: LanModel) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l("Virtual LAN", "虚拟局域网", "仮想 LAN", "虛擬區域網路"))
                    .font(.title2.weight(.semibold))
                Text(statusLine(lan))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if lan.daemonReachable {
                Button {
                    Task { await lan.reloadDashboard() }
                } label: {
                    Label(l("Reload", "刷新", "再読み込み", "重新整理"), systemImage: "arrow.clockwise")
                }
                Button {
                    lan.openDashboardInBrowser()
                } label: {
                    Label(l("Open in Browser", "在浏览器中打开", "ブラウザで開く", "在瀏覽器中開啟"), systemImage: "safari")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func statusLine(_ lan: LanModel) -> String {
        guard lan.daemonReachable else {
            return l("Background service not active", "后台网络服务未启动", "バックグラウンドサービスは停止中", "背景網路服務未啟動")
        }
        if lan.status.mode == "host" {
            let name = lan.status.gatewayName ?? "Gateway"
            return l(
                "Hosting \(name) · \(lan.status.ipv4 ?? "10.199.0.1") · \(lan.status.peers.count) peer(s)",
                "正在托管 \(name) · \(lan.status.ipv4 ?? "10.199.0.1") · \(lan.status.peers.count) 台设备",
                "\(name) をホスト中 · \(lan.status.ipv4 ?? "10.199.0.1") · \(lan.status.peers.count) 台",
                "正在託管 \(name) · \(lan.status.ipv4 ?? "10.199.0.1") · \(lan.status.peers.count) 台裝置"
            )
        }
        if lan.status.mode == "client", lan.status.state == "connected" {
            let name = lan.status.gatewayName ?? "Gateway"
            return l(
                "Connected to \(name) · \(lan.status.ipv4 ?? "")",
                "已连接 \(name) · \(lan.status.ipv4 ?? "")",
                "\(name) に接続中 · \(lan.status.ipv4 ?? "")",
                "已連線 \(name) · \(lan.status.ipv4 ?? "")"
            )
        }
        return l("Ready · 127.0.0.1:\(lan.status.dashboardPort)", "就绪 · 127.0.0.1:\(lan.status.dashboardPort)", "待機中 · 127.0.0.1:\(lan.status.dashboardPort)", "就緒 · 127.0.0.1:\(lan.status.dashboardPort)")
    }

    private func setupCard(_ lan: LanModel) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "network")
                .font(.system(size: 42))
                .foregroundStyle(.secondary)
            Text(l("Enable Gizlet Virtual LAN Service", "启用 Gizlet 虚拟局域网服务", "Gizlet 仮想 LAN サービスを有効化", "啟用 Gizlet 虛擬區域網路服務"))
                .font(.title3.weight(.semibold))
            Text(l(
                "Gizlet runs a local background daemon (io.gizlet.lan) to create the 10.199.0.0/24 virtual network interface for cross-network multiplayer and handheld remote access.",
                "Gizlet 需要启用本机后台服务（io.gizlet.lan）来创建 10.199.0.0/24 虚拟网卡，用于跨网联机与远程掌机管理。",
                "Gizlet は 10.199.0.0/24 仮想ネットワークを作成するためにローカルサービス (io.gizlet.lan) を使用します。",
                "Gizlet 需要啟用本機背景服務（io.gizlet.lan）來建立 10.199.0.0/24 虛擬網卡，用於跨網連線與遠端掌機管理。"
            ))
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 460)

            if let err = lan.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }

            HStack(spacing: 12) {
                Button(l("Enable Background Service", "启用后台服务", "バックグラウンドサービスを有効化", "啟用背景服務")) {
                    lan.enableDaemon()
                }
                .buttonStyle(.borderedProminent)
                .disabled(lan.busy)

                if lan.registration == .requiresApproval {
                    Button(l("Open Login Items Settings", "打开“登录项”设置", "ログイン項目を開く", "開啟「登入項目」設定")) {
                        lan.openSystemSettings()
                    }
                }

                Button(l("Check Again", "重新检测", "再確認", "重新檢查")) {
                    Task {
                        await lan.refreshOnce()
                        if lan.daemonReachable {
                            await lan.reloadDashboard()
                        }
                    }
                }
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct LanDashboardWebView: NSViewRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: cfg)
        web.navigationDelegate = context.coordinator
        web.uiDelegate = context.coordinator
        context.coordinator.loadedURL = url
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        if context.coordinator.loadedURL != url {
            context.coordinator.loadedURL = url
            webView.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var loadedURL: URL?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if target.scheme == "about" || target.host == "127.0.0.1" {
                decisionHandler(.allow)
            } else if target.scheme == "https" || target.scheme == "http" {
                NSWorkspace.shared.open(target)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let target = navigationAction.request.url, target.scheme == "https" || target.scheme == "http" {
                NSWorkspace.shared.open(target)
            }
            return nil
        }
    }
}
