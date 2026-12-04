import Foundation
import SwiftUI

/// Trakt sync skeleton (v2.92, inspired by BP-PLAYER (MIT)
/// TraktSync.java): settings + configuration plumbing only.
/// The user supplies their own Trakt Client ID (created at
/// trakt.tv/oauth/applications) — no credential is built in.
/// OAuth authorisation and the real history upload land in a
/// later batch once a Client ID exists; until then every sync
/// attempt says so plainly instead of pretending success.
enum TraktSync {
    static var clientID: String {
        get { UserDefaults.standard.string(forKey: "trakt.clientID") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "trakt.clientID") }
    }

    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "trakt.enabled") as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: "trakt.enabled") }
    }

    static var configured: Bool { enabled && !clientID.isEmpty }

    enum SyncError: LocalizedError {
        case notConfigured
        case notAuthorized

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "还没填 Trakt Client ID 或没打开同步开关"
            case .notAuthorized: return "还没完成 Trakt 授权（下一版接入 OAuth 后可用）"
            }
        }
    }

    /// Skeleton: validates configuration and reports honestly.
    /// Returns the number of history entries uploaded (always
    /// throws until OAuth lands — no fake success).
    static func syncWatchHistory() async throws -> Int {
        guard configured else { throw SyncError.notConfigured }
        Diagnostics.log("Trakt", "同步被调用但 OAuth 尚未接入")
        throw SyncError.notAuthorized
    }
}

struct TraktSettingsView: View {
    @AppStorage("trakt.clientID") private var clientID = ""
    @AppStorage("trakt.enabled") private var enabled = false
    @State private var status = ""

    var body: some View {
        SettingsPage(title: "Trakt 同步") {
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Trakt 账号").font(.headline).foregroundStyle(Theme.text)
                    Toggle("启用 Trakt 同步", isOn: $enabled)
                        .font(.subheadline).foregroundStyle(Theme.text)
                    Text("Client ID").font(.subheadline).foregroundStyle(Theme.text)
                    TextField("在 trakt.tv 自建应用后填入", text: $clientID)
                        .font(.subheadline)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Theme.glass, in: RoundedRectangle(cornerRadius: Theme.smallRadius))
                    Text("到 trakt.tv/oauth/applications 新建应用（Redirect URI 填 urn:ietf:wg:oauth:2.0:oob），把 Client ID 填到这里。呱壳不内置任何 Trakt 凭据，Client ID 只存本机。")
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
            GlassCard {
                VStack(alignment: .leading, spacing: 12) {
                    Text("观看历史同步").font(.headline).foregroundStyle(Theme.text)
                    Button {
                        Task { await sync() }
                    } label: {
                        Text("立即同步")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(Color.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    Text(status.isEmpty
                         ? "当前进度：设置与配置已就绪，Trakt 授权（OAuth）与历史上传在下一批接入；未授权前点同步会明确报错，不会假装成功。"
                         : status)
                        .font(.footnote).foregroundStyle(Theme.textDim)
                }
            }
        }
    }

    private func sync() async {
        do {
            let count = try await TraktSync.syncWatchHistory()
            status = "已同步 \(count) 条记录"
        } catch {
            status = "同步不了：\(error.localizedDescription)"
        }
    }
}
