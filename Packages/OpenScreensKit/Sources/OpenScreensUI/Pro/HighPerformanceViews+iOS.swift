#if os(iOS)
import OpenScreensCore
import SwiftUI

// What the app says of the day's High Performance where it is used: above
// the computers it can be had with, in the menu a session's mode is chosen
// from, and over a session when it runs out. Each of these leads to
// ``ProPage``, and none is there for somebody whom Pro would give nothing.

/// What is left of today's High Performance, above the library's computers.
/// Whoever opens a session knows what they have, and where there is more.
struct HighPerformanceStatus: View {
    @Environment(AppModel.self) private var model
    /// The computers on show.
    let computers: [Computer]
    let onPro: () -> Void

    var body: some View {
        if model.highPerformance.isLimited,
           computers.contains(where: { $0.mayHaveHighPerformance(as: model.settings) }) {
            Button(action: onPro) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.fill")
                        .foregroundStyle(.yellow)
                        .accessibilityHidden(true)
                    Text(status)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    Text("Pro")
                        .fontWeight(.semibold)
                        .foregroundStyle(.tint)
                    Image(systemName: "chevron.forward")
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(minHeight: 32)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("HighPerformanceStatus")
            .accessibilityHint("Shows what OpenScreens Pro is")
        }
    }

    /// Before any of it is used, how much there is in a day: whoever has yet
    /// to connect is not to take it for a limit on the app.
    private var status: String {
        let left = model.highPerformance.minutesToUse
        guard left > 0 else { return String(localized: "High Performance is used up for today") }
        return left < HighPerformanceMeter.minutesPerDay
            ? HighPerformanceNews.runningLow(minutes: left).title
            : String(localized: "High Performance is free for \(left) min a day")
    }
}

// MARK: - In a session

/// What is left of today's High Performance, and the way to Pro, in the
/// menu a session's mode is chosen from.
struct HighPerformanceMenuItems: View {
    @Environment(AppModel.self) private var model
    let session: RemoteSession
    let onPro: () -> Void

    var body: some View {
        // Not where Pro would change nothing.
        if model.highPerformance.isLimited, session.canHaveHighPerformance, !session.doesWithoutByItself {
            Section {
                // A session that does without says so by itself.
                if !session.isWithoutHighPerformance {
                    let left = model.highPerformance.minutesToUse
                    Text((left > 0 ? HighPerformanceNews.runningLow(minutes: left) : .usedUp).title)
                }
                Button(ProModel.wayThere, systemImage: "bolt.fill", action: onPro)
            }
        }
    }
}

/// Says over a session that today's High Performance is running out, or has
/// run out and the session goes on in Standard. Out of the way, and gone by
/// itself after a while. In a word first, for whoever is in the middle of
/// something, and then in full.
struct HighPerformanceNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityVoiceOverEnabled) private var isReadAloud
    @Environment(\.scenePhase) private var scenePhase
    let session: RemoteSession
    /// Whether something is open over the session, and hides this.
    let isCovered: Bool
    let onPro: () -> Void

    /// News that somebody has in front of them, or has not.
    private struct Reading: Equatable {
        var news: HighPerformanceNews
        var isInFront: Bool
    }

    private var isInFront: Bool { scenePhase == .active && !isCovered }

    private var news: HighPerformanceNews? {
        guard session.isConnected else { return nil }
        if session.isWithoutHighPerformance, model.highPerformance.saysUsedUp(for: session) {
            return .usedUp
        }
        if model.highPerformance.saysRunningLow(in: session) {
            return .runningLow(minutes: model.highPerformance.minutesLeft)
        }
        return nil
    }

    var body: some View {
        Group {
            if let news {
                notice(news)
                    .padding(.leading, 14)
                    .padding(.trailing, 8)
                    .padding(.vertical, 8)
                    .glassPanel(cornerRadius: 20)
                    // Whatever is on the Mac is behind it. Light letters on
                    // dark glass can be read over all of that, and are what a
                    // notice looks like in the middle of a film.
                    .environment(\.colorScheme, .dark)
                    .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    .accessibilityElement(children: .contain)
                    .task(id: Reading(news: news, isInFront: isInFront)) {
                        // Whoever has it read aloud puts it away themselves,
                        // and it is still there for whoever comes back to the
                        // session from its Picture in Picture window, or from
                        // what they had open over it.
                        guard !isReadAloud, isInFront else { return }
                        do {
                            try await Task.sleep(for: news.stay)
                            acknowledge(news, wasPutAway: false)
                        } catch {}
                    }
            }
        }
        .animation(.smooth(duration: 0.3), value: news)
        .onChange(of: news, initial: true) { _, news in
            guard let news, isReadAloud else { return }
            AccessibilityNotification.Announcement([news.title, detail(news)].compactMap(\.self).joined(separator: ". "))
                .post()
        }
    }

    /// The button beside the words where there is room for both, and under
    /// them on a phone held upright.
    @ViewBuilder
    private func notice(_ news: HighPerformanceNews) -> some View {
        if news.offersPro {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    bolt
                    words(news)
                        .frame(idealWidth: 340)
                    way(news)
                    dismissal(news)
                }
                VStack(alignment: .leading, spacing: 8) {
                    plain(news)
                    way(news)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 6)
                }
                .padding(.top, 2)
            }
        } else {
            plain(news)
        }
    }

    private func plain(_ news: HighPerformanceNews) -> some View {
        HStack(alignment: news.offersPro ? .top : .center, spacing: 12) {
            bolt
                .padding(.top, news.offersPro ? 2 : 0)
            words(news)
            if news.offersPro { Spacer(minLength: 0) }
            dismissal(news)
        }
    }

    private var bolt: some View {
        Image(systemName: "bolt.fill")
            .foregroundStyle(.yellow)
            .accessibilityHidden(true)
    }

    private func words(_ news: HighPerformanceNews) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(news.title)
                .font(.subheadline.weight(.semibold))
            if let detail = detail(news) {
                Text(detail)
                    .font(.footnote)
                    // Not as faint as a caption: that nothing is encrypted
                    // any more is in here.
                    .foregroundStyle(.primary.opacity(0.8))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 340, alignment: .leading)
    }

    private func way(_ news: HighPerformanceNews) -> some View {
        Button(ProModel.wayThere) { goToPro(news) }
            .font(.footnote.weight(.semibold))
            .glassProminentButtonStyle()
            .tint(.proButton)
            .controlSize(.small)
            .fixedSize()
    }

    private func dismissal(_ news: HighPerformanceNews) -> some View {
        Button {
            acknowledge(news, wasPutAway: true)
        } label: {
            Image(systemName: "xmark")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 30)
                // Larger to touch than to look at.
                .contentShape(.rect.inset(by: -7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss")
    }

    private func detail(_ news: HighPerformanceNews) -> String? {
        news.detail(hasOwnSession: session.hasOwnSession, isTunnelled: session.route == .tailscale)
    }

    private func goToPro(_ news: HighPerformanceNews) {
        // The page is on its way before this goes: what it is about is read
        // from the session as it is now.
        onPro()
        acknowledge(news, wasPutAway: false)
    }

    private func acknowledge(_ news: HighPerformanceNews, wasPutAway: Bool) {
        switch news {
        case .runningLow: model.highPerformance.acknowledgeRunningLow(in: session, wasPutAway: wasPutAway)
        case .usedUp: model.highPerformance.acknowledgeUsedUp(for: session, wasPutAway: wasPutAway)
        }
    }
}
#endif
