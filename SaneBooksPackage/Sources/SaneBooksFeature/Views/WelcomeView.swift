import SwiftUI

struct SaneBooksOnboardingView: View {
    private struct Page {
        let eyebrow: String
        let title: String
        let summary: String
        let icon: String
        let bullets: [(icon: String, text: String)]
    }

    private static let pages = [
        Page(
            eyebrow: "SAFE, READ-ONLY ACCESS",
            title: "View activity without moving money",
            summary: "A view-only key lets ZecBooks read transactions. It cannot send or spend your ZEC.",
            icon: "key.horizontal.fill",
            bullets: [
                ("checkmark.shield.fill", "Use a full viewing key for complete records. A receive-only key can miss spending and change."),
                ("exclamationmark.triangle.fill", "Never enter recovery words or a spending key. ZecBooks will refuse them."),
                ("person.2.slash.fill", "Share a file of selected entries with your accountant. Keep your viewing key private. It can reveal past and future activity.")
            ]
        ),
        Page(
            eyebrow: "STORED ON THIS MAC",
            title: "Keep your books on your Mac",
            summary: "ZecBooks does not upload your ledger or track how you use the app.",
            icon: "lock.laptopcomputer",
            bullets: [
                ("internaldrive.fill", "Your viewing key and books are stored only on this Mac and are not included in backups."),
                ("network", "Sync uses a Zcash server. That server can see your internet address and may return incomplete data. You can choose your own server in Settings."),
                ("dollarsign.circle.fill", "Enter the dollar value you want recorded. ZecBooks never guesses a past exchange rate.")
            ]
        ),
        Page(
            eyebrow: "READY FOR YOUR ACCOUNTANT",
            title: "Share only what is needed",
            summary: "Review and label transactions, then create a clear file for the period you choose.",
            icon: "doc.text.magnifyingglass",
            bullets: [
                ("tag.fill", "ZecBooks shows a payment, but only you can confirm who it came from. Label income, expenses, change and fees."),
                ("lock.doc.fill", "Set a password and expiry date. The locked file leaves out your viewing key, and ZecBooks warns if someone changes it."),
                ("doc.plaintext.fill", "PDF and CSV files have no password or expiry. ZecBooks cannot protect them after you save or send them.")
            ]
        )
    ]

    @Bindable var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var page: Page {
        Self.pages[model.onboardingPage]
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                VStack(spacing: 20) {
                    onboardingHeader
                    pageCard
                    onboardingFooter
                }
                .frame(maxWidth: 780)
                .padding(.horizontal, SaneBooksLayout.horizontalPadding)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .accessibilityIdentifier("sanebooks.onboarding")
    }

    private var onboardingHeader: some View {
        HStack(spacing: 12) {
            SaneBooksBrandMark(size: 44)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("ZecBooks")
                    .saneBooksFont(size: SaneBooksType.display, weight: .bold)
                    .foregroundStyle(.white)
                Text("Private books for shielded Zcash")
                    .saneBooksFont(size: 14, weight: .medium)
                    .foregroundStyle(SaneBooksTheme.pageIvory)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 7) {
                Text("Step \(model.onboardingPage + 1) of \(Self.pages.count)")
                    .saneBooksFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color.saneBooksAccentSoft)
                    .monospacedDigit()
                HStack(spacing: 5) {
                    ForEach(Self.pages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index <= model.onboardingPage ? Color.saneBooksAccent : Color.white.opacity(0.22))
                            .frame(width: 29, height: 4)
                    }
                }
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var pageCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: page.icon)
                    .saneBooksFont(size: 26, weight: .medium)
                    .foregroundStyle(Color.saneBooksAccent)
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(Color.saneBooksAccent.opacity(0.12)))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(page.eyebrow)
                        .saneBooksFont(size: 13, weight: .bold)
                        .tracking(0.8)
                        .foregroundStyle(Color.saneBooksAccentSoft)
                    Text(page.title)
                        .saneBooksFont(size: 24, weight: .bold)
                        .foregroundStyle(.white)
                        .accessibilityAddTraits(.isHeader)
                    Text(page.summary)
                        .saneBooksFont(size: 15)
                        .foregroundStyle(SaneBooksTheme.pageIvory)
                        .lineSpacing(2)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
                .overlay(Color.saneBooksAccent.opacity(0.22))
            ForEach(Array(page.bullets.enumerated()), id: \.offset) { _, bullet in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Image(systemName: bullet.icon)
                        .saneBooksFont(size: 16, weight: .medium)
                        .foregroundStyle(Color.saneBooksAccentSoft)
                        .frame(width: 50)
                        .accessibilityHidden(true)
                    Text(bullet.text)
                        .saneBooksFont(size: 15)
                        .foregroundStyle(.white)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(24)
        // Reserve room for the longest page so Continue stays under the pointer.
        .frame(maxWidth: .infinity, minHeight: 320, alignment: .leading)
        .background(SaneBooksSetupSurface())
        .id(model.onboardingPage)
        .transition(.opacity)
        .accessibilityIdentifier("sanebooks.onboarding.page.\(model.onboardingPage + 1)")
    }

    private var onboardingFooter: some View {
        HStack(spacing: 12) {
            if model.onboardingPage > 0 {
                Button("Back") { changePage(forward: false) }
                    .buttonStyle(SaneActionButtonStyle())
                    .saneBooksFont(size: 14, weight: .semibold)
                    .accessibilityIdentifier("sanebooks.onboarding.back")
            }
            Spacer(minLength: 12)
            if model.onboardingPage < Self.pages.count - 1 {
                Button("Continue") { changePage(forward: true) }
                    .buttonStyle(SaneActionButtonStyle(prominent: true))
                    .saneBooksFont(size: 15, weight: .bold)
                    .accessibilityIdentifier("sanebooks.onboarding.next")
            } else {
                finalActions
            }
        }
    }

    private var finalActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                readerButton
                ownerButton
            }
            VStack(alignment: .trailing, spacing: 8) {
                ownerButton
                readerButton
            }
        }
    }

    private var readerButton: some View {
        Button("Open Accountant Reader") {
            model.completeOnboardingForReader()
        }
        .buttonStyle(SaneActionButtonStyle())
        .saneBooksFont(size: SaneBooksType.body, weight: .semibold)
        .accessibilityHint("Opens a proof pack without importing a wallet viewing key")
        .accessibilityIdentifier("sanebooks.onboarding.start-reader")
    }

    private var ownerButton: some View {
        Button("Import Viewing Key") {
            model.completeOnboardingForOwner()
        }
        .buttonStyle(SaneActionButtonStyle(prominent: true))
        .saneBooksFont(size: 15, weight: .bold)
        .accessibilityHint("Starts the view-only owner bookkeeping setup")
        .accessibilityIdentifier("sanebooks.onboarding.start-owner")
    }

    private func changePage(forward: Bool) {
        let animation: Animation? = reduceMotion ? nil : .easeInOut(duration: 0.22)
        withAnimation(animation) {
            if forward {
                model.advanceOnboarding()
            } else {
                model.retreatOnboarding()
            }
        }
    }
}

public struct WelcomeView: View {
    @Bindable var model: AppModel

    public var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                VStack(spacing: 16) {
                    SaneBooksBrandMark(size: 72)
                        .accessibilityHidden(true)
                        .padding(.bottom, 2)
                    VStack(spacing: 8) {
                        Text("ZecBooks")
                            .saneBooksFont(size: SaneBooksType.hero, weight: .bold)
                            .foregroundStyle(.white)
                        Text("Private books for shielded Zcash")
                            .saneBooksFont(size: SaneBooksType.title, weight: .semibold)
                            .foregroundStyle(Color.saneBooksAccentSoft)
                    }

                    VStack(spacing: 8) {
                        Text("Use a view-only key to organize your transactions and share a locked file with your accountant.")
                            .saneBooksFont(size: 14, weight: .medium)
                            .foregroundStyle(SaneBooksTheme.pageIvory)
                        Text("Import from Zashi or Zodl, or paste a view-only key.")
                            .saneBooksFont(size: 14, weight: .semibold)
                            .foregroundStyle(Color.saneBooksAccentSoft)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 520)

                    ActionButton("Import Viewing Key", icon: "key.fill") {
                        model.goImport()
                    }
                    .frame(maxWidth: 340)

                    Text("This app cannot spend ZEC. Never paste a seed phrase.")
                        .saneBooksFont(size: 14, weight: .medium)
                        .foregroundStyle(SaneBooksTheme.pageIvory.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)

                    Button("What is a viewing key?") {
                        model.showWhatIsViewingKey = true
                    }
                    .buttonStyle(.plain)
                    .saneBooksFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color.saneBooksAccent)

                    Button("Open Proof Pack Reader") {
                        model.goReader()
                    }
                    .buttonStyle(.plain)
                    .saneBooksFont(size: 14, weight: .semibold)
                    .foregroundStyle(Color.saneBooksAccent)
                }
                .frame(maxWidth: 560)
                .padding(.horizontal, SaneBooksLayout.horizontalPadding)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .sheet(isPresented: $model.showWhatIsViewingKey) {
            whatIsViewingKeySheet
        }
    }

    private var whatIsViewingKeySheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What is a viewing key?")
                .saneBooksFont(size: SaneBooksType.display, weight: .bold)
                .foregroundStyle(.white)
            Text("A viewing key lets ZecBooks read your private payment history and build books. It cannot move funds.")
                .saneBooksFont(size: SaneBooksType.body, weight: .medium)
                .foregroundStyle(SaneBooksTheme.pageIvory)
            Text("Use a full viewing key for complete books (income, change, and expenses). An incoming-only key can see payments received, but may mis-count change as income.")
                .saneBooksFont(size: SaneBooksType.body, weight: .medium)
                .foregroundStyle(SaneBooksTheme.pageIvory)
            Text("Never paste a seed phrase or spending key.")
                .saneBooksFont(size: SaneBooksType.body, weight: .semibold)
                .foregroundStyle(Color.saneBooksAccent)
            Spacer(minLength: 12)
            ActionButton("Close", style: .secondary) {
                model.showWhatIsViewingKey = false
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(28)
        .frame(minWidth: 440, minHeight: 320)
        .background(SaneBooksInkBackground())
    }
}
