import SwiftUI

/// Build 61 (B13, F4): first-run onboarding — short Design-4
/// screens shown BEFORE the gate, on first launch only:
///
///  1. what Super X is — a player for your own playlist;
///  2. connect with Xtream or M3U;
///  3. your data stays on your device;
///  4. (build 93, C5#2) the free sports center + downloads —
///     the app's second half was invisible at first run:
///     onboarding never mentioned Matches or downloads, and
///     the gate that follows it is a credentials form.
///
/// Skip and Next on every screen; finishing or skipping sets the
/// persisted flag `onboarding.completed.v1`, so the flow shows
/// exactly once. The T6 erase removes the whole UserDefaults
/// domain, which resets the flag — a post-erase launch is a
/// first launch again (verified in B13's report).
struct OnboardingView: View {
    /// Called when the user finishes or skips; ContentView
    /// persists the completion flag and drops the overlay.
    let onFinish: () -> Void

    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // Build 96 (cross-cutting F1 / P0-10): the language picker
    // reaches the first-run path. It used to exist ONLY inside a
    // dashboard's Settings, so a first-run user whose device
    // language fell back to English had to complete an English
    // credentials form before they could ever switch language.
    @ObservedObject private var languageManager = LocalizationManager.shared
    @State private var showLanguagePicker = false

    private var currentLanguageDisplayName: String {
        let code = languageManager.selectedLanguage
        if code == "system" { return L("settings.language.system") }
        return LocalizationManager.supportedLanguages.first { $0.code == code }?.nativeName ?? code
    }

    private struct Page {
        let symbol: String
        let titleKey: String
        let bodyKey: String
    }

    private let pages: [Page] = [
        Page(symbol: "play.tv.fill",
             titleKey: "onboarding.page1.title",
             bodyKey: "onboarding.page1.body"),
        Page(symbol: "link.circle.fill",
             titleKey: "onboarding.page2.title",
             bodyKey: "onboarding.page2.body"),
        Page(symbol: "lock.shield.fill",
             titleKey: "onboarding.page3.title",
             bodyKey: "onboarding.page3.body"),
        // Build 93 (C5#2): one page for the app's other half —
        // live sports (free, no playlist needed) and downloads,
        // one line each, in the same page style.
        Page(symbol: "sportscourt.fill",
             titleKey: "onboarding.page4.title",
             bodyKey: "onboarding.page4.body")
    ]

    var body: some View {
        ZStack {
            AppTheme.background
                .ignoresSafeArea()
            // Build 95 (beauty): one static warm glow pooled at
            // the top behind the brand lockup — same disciplined
            // halo as the gate, no animation cost.
            RadialGradient(
                colors: [AppTheme.accentStart.opacity(0.12), Color.clear],
                center: .top, startRadius: 20, endRadius: 320
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Brand lockup (same treatment as the splash/gate).
                VStack(spacing: 10) {
                    Image(systemName: "flame.fill")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(AppTheme.brandGradient)
                        .signatureGlow()
                    HStack(spacing: 4) {
                        Text("Super")
                            .foregroundStyle(.primary)
                        Text("X")
                            .foregroundStyle(AppTheme.brandGradient)
                        // Build 95 (TYPO): the full display
                        // wordmark, matching the splash and gate
                        // lockups ("Super X Pro Max" everywhere).
                        Text("Pro Max")
                            .foregroundStyle(.primary)
                    }
                    // Build 95 (gate-w7): the ONE display moment —
                    // the gate display token (`.largeTitle` black,
                    // 34 pt at default size, Dynamic-Type-scaled)
                    // replaces the fixed `.system(size: 34)`, so
                    // the wordmark grows with the user's text size
                    // instead of staying frozen. Tracking stays
                    // here ONLY: this is Latin brand text (C9 law —
                    // never on a localized string, it would break
                    // Arabic letter joins).
                    .font(AppTheme.fontGateDisplay)
                    .tracking(-0.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .padding(.top, 56)

                // Build 96 (F1): the language row, directly under
                // the brand lockup on page 1's screen (visible on
                // every page — the row lives outside the pager).
                // The existing picker list is presented in its own
                // navigation stack; no new strings — the Settings
                // language keys already exist in all 10 locales.
                Button {
                    Haptics.selection()
                    showLanguagePicker = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "globe")
                            .font(.subheadline.weight(.semibold))
                        Text(L("settings.language.title"))
                            .font(AppTheme.fontGateBody.weight(.semibold))
                        Text(currentLanguageDisplayName)
                            .font(AppTheme.fontGateBody)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(AppTheme.surface, in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(AppTheme.cardBorderColor, lineWidth: 1)
                    )
                }
                .buttonStyle(PressOpacityButtonStyle())
                .padding(.top, 18)

                TabView(selection: $page) {
                    ForEach(pages.indices, id: \.self) { index in
                        pageView(pages[index])
                            .tag(index)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: page)

                // Page dots — the one indicator instance.
                // Build 96 (cross-cutting F17): the dots were
                // invisible to VoiceOver and the swipe-only pager
                // announced nothing — the indicator is now ONE
                // element named by the current page's (already
                // localized) title, with its position as the value.
                HStack(spacing: 8) {
                    ForEach(pages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == page ? AppTheme.accent : AppTheme.overlayFill(0.25))
                            .frame(width: index == page ? 22 : 8, height: 8)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L(pages[page].titleKey))
                .accessibilityValue("\(page + 1)/\(pages.count)")
                .padding(.bottom, 28)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: page)

                // Build 95 (PRO): the button pair takes the one
                // app-state treatment — canonical press styles,
                // selection haptic on Next, spacing-scale padding.
                HStack(spacing: AppTheme.spacing12) {
                    Button(L("onboarding.skip")) { onFinish() }
                        .font(AppTheme.fontGateBody.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .buttonStyle(PressOpacityButtonStyle())

                    Button(page == pages.count - 1 ? L("onboarding.get_started") : L("onboarding.next")) {
                        Haptics.selection()
                        if page == pages.count - 1 {
                            onFinish()
                        } else {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                                page += 1
                            }
                        }
                    }
                    .font(AppTheme.fontGateBody.weight(.bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(AppTheme.brandGradient, in: RoundedRectangle(cornerRadius: AppTheme.cornerRadius, style: .continuous))
                    .signatureGlow()
                }
                .padding(.horizontal, AppTheme.spacing24)
                .padding(.bottom, 36)
            }
        }
        // Build 96 (F1): the existing language list, unmodified —
        // picking a language re-renders the whole app (the root
        // hierarchy rebuilds on a language change), onboarding
        // included, in the newly chosen language.
        .sheet(isPresented: $showLanguagePicker) {
            NavigationStack {
                LanguagePickerListView()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button(L("common.close")) { showLanguagePicker = false }
                        }
                    }
            }
            .presentationDragIndicator(.visible)
        }
    }

    private func pageView(_ page: Page) -> some View {
        VStack(spacing: AppTheme.spacing20) {
            Spacer()
            Image(systemName: page.symbol)
                .font(.system(size: 54, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .frame(width: 108, height: 108)
                .background(Circle().fill(AppTheme.surface))
            // Build 95 (gate-w7): headline + body as ONE tight
            // group (10 pt) under the looser 20 pt icon gap, so
            // the eye reads symbol → headline → quiet body as a
            // single hierarchy. Both steps come from the gate
            // ramp (semantic styles, Dynamic-Type-scaled) with
            // the ramp's paired line spacing. NO tracking on
            // either text — both are localized `L(...)` strings
            // and tracking breaks Arabic letter joins (C9 law).
            // `fixedSize(vertical)` lets a headline/body wrap to
            // as many lines as a large text size or a long
            // Arabic translation needs — nothing here sits in a
            // fixed height, so scaled text can never clip.
            VStack(spacing: 10) {
                Text(L(page.titleKey))
                    .font(AppTheme.fontGateHeadline)
                    .lineSpacing(AppTheme.gateHeadlineLineSpacing)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L(page.bodyKey))
                    .font(AppTheme.fontGateBody)
                    .lineSpacing(AppTheme.gateBodyLineSpacing)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 36)
            }
            Spacer()
            Spacer()
        }
    }
}
