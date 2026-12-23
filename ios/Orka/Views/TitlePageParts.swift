import SwiftUI
import OrkaCore

// What the movie page and the show page share (Alex, Dec 2026: movies should look like shows): the picture running
// up behind the status bar with the title art on it, and the Cast & Crew row. `TitleArt` is in ShowPageViews.swift.

extension View {
    /// The page's picture reaches the very top of the screen, behind the status bar and the back button. The page
    /// adds the height of that area to its picture (`TitleHero.top`).
    func artBehindTopBar() -> some View {
        #if os(iOS)
        ignoresSafeArea(edges: .top)
            .scrollEdgeEffectHidden(true, for: .top)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        #else
        ignoresSafeArea(edges: .top)
            .scrollEdgeEffectHidden(true, for: .top)
        #endif
    }
}

/// The top of a movie's or show's page. iPad and Mac ("wide"): the art fills the top and the text sits on it.
/// iPhone: the art on top, the title art over its bottom edge, the rest below.
struct TitleHero<Details: View>: View {
    let backdrop: String?
    /// Blurred in place of the backdrop when there is none.
    let poster: String?
    let logo: String?
    let name: String
    // Nothing stands in for what is still on its way (Alex, Dec 2026: a blurred poster and the plain name showed first,
    // then were swapped).
    /// Whether the picture is decided: without one, the blurred poster shows from then on.
    let settled: Bool
    /// Whether the details are here: without title art, the name shows from then on.
    let known: Bool
    let wide: Bool
    let size: CGSize
    /// Height of the status bar and top bar, which the art runs behind.
    let top: CGFloat
    @ViewBuilder let details: Details

    var body: some View {
        if wide {
            ZStack(alignment: .bottomLeading) {
                art
                    .frame(width: size.width, height: max(420, size.height * 0.68) + top)
                    .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.92), location: 0),
                                                    .init(color: .black.opacity(0.6), location: 0.45),
                                                    .init(color: .clear, location: 1)],
                                            startPoint: .leading, endPoint: .trailing))
                    .overlay(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom))
                    .mask(bottomFade)
                VStack(alignment: .leading, spacing: 12) {
                    TitleArt(logo: logo, name: name, height: 96, settled: known)
                    details
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.bottom, 24)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottomLeading) {
                    art
                        .frame(width: size.width, height: 260 + top)
                        // A little shade at the top too, so the clock and battery stay readable on a bright picture.
                        .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.45), location: 0),
                                                        .init(color: .clear, location: 0.3),
                                                        .init(color: .clear, location: 0.5),
                                                        .init(color: .black.opacity(0.9), location: 1)],
                                                startPoint: .top, endPoint: .bottom))
                        .mask(bottomFade)
                    TitleArt(logo: logo, name: name, height: 70, settled: known)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                }
                details
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }
        }
    }

    /// The picture melts into the page, so there is no line where it ends.
    private var bottomFade: LinearGradient {
        LinearGradient(stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Clear until the picture is here; it then fades in. The frame is set by the caller.
    private var art: some View {
        Color.clear
            .overlay {
                if let backdrop {
                    BackdropImage(address: backdrop) { Color.clear }
                } else if settled {
                    RemoteImage(url: poster.flatMap(URL.init(string:)), fill: true, fades: true) { Color.clear }
                        .blur(radius: 30)
                }
            }
            .clipped()
    }
}

/// Round photos with name and role, sideways.
struct CastRow: View {
    let people: [Person]
    let wide: Bool

    var body: some View {
        let d: CGFloat = wide ? 96 : 76
        return VStack(alignment: .leading, spacing: 10) {
            Text("Cast & Crew").font(.title3.weight(.semibold)).padding(.horizontal, wide ? 32 : 16)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(people, id: \.self) { person in
                        VStack(spacing: 6) {
                            RemoteImage(url: person.image.flatMap(URL.init(string:)), fill: true) {
                                ZStack {
                                    Color.white.opacity(0.08)
                                    Text(initials(person.name)).font(.headline).foregroundStyle(.secondary)
                                }
                            }
                            .frame(width: d, height: d)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(.white.opacity(0.12), lineWidth: 1))
                            Text(person.name).font(.caption.weight(.medium)).lineLimit(1)
                            if let role = person.role {
                                Text(role).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(width: d + 20)
                    }
                }
                .padding(.horizontal, wide ? 32 : 16)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func initials(_ name: String) -> String {
        name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
    }
}

/// A spinner for a wait that is really noticeable: a quick load shows nothing at all.
struct LateSpinner: View {
    @State private var visible = false

    var body: some View {
        ProgressView()
            .opacity(visible ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: visible)
            .task {
                try? await Task.sleep(for: .seconds(0.8))
                if !Task.isCancelled { visible = true }
            }
    }
}
