import SwiftUI

struct BookCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    var showProgress: Bool = true
    var showFormatBadge: Bool = true
    var isSelectable: Bool = false
    var isSelected: Bool = false

    private static let unreadAmber = Color(red: 0.85, green: 0.58, blue: 0.23)

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                coverArt
                    .aspectRatio(0.72, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 6, x: 0, y: 3)

                if showFormatBadge {
                    VStack {
                        HStack {
                            Text(book.formatDisplayBadge)
                                .font(.system(size: 9, weight: .bold))
                                .tracking(0.3)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.65), in: Capsule())
                                .foregroundStyle(.white)

                            Spacer()

                            if book.progress <= 0.0001 {
                                Circle()
                                    .fill(Self.unreadAmber)
                                    .frame(width: 9, height: 9)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.white.opacity(0.92), lineWidth: 1.6)
                                    )
                            }
                        }
                        Spacer()
                    }
                    .padding(7)
                }

                if isSelectable {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(isSelected ? Color.accentColor : .white)
                                .background(
                                    Circle()
                                        .fill(Color.black.opacity(0.35))
                                        .frame(width: 22, height: 22)
                                )
                        }
                    }
                    .padding(7)
                }
            }

            if showProgress {
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if book.progress <= 0.0001 {
                        Text("未读")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Self.unreadAmber)
                    } else {
                        Text("已读 \(String(format: "%.1f%%", min(1.0, book.progress) * 100.0))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var coverArt: some View {
        if let uiImage = store.coverImage(for: book.coverImageName) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.55, green: 0.61, blue: 0.65),
                        Color(red: 0.36, green: 0.43, blue: 0.48),
                        Color(red: 0.26, green: 0.32, blue: 0.36)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                GeometryReader { geo in
                    Circle()
                        .fill(Color.white.opacity(0.09))
                        .frame(width: geo.size.width * 0.72, height: geo.size.width * 0.72)
                        .offset(x: -geo.size.width * 0.14, y: -geo.size.height * 0.08)

                    Circle()
                        .fill(Color.white.opacity(0.07))
                        .frame(width: geo.size.width * 0.58, height: geo.size.width * 0.58)
                        .offset(x: geo.size.width * 0.56, y: geo.size.height * 0.38)
                }

                VStack {
                    Spacer()
                    Image(systemName: "book.closed.fill")
                        .font(.system(size: 17))
                        .foregroundStyle(.white.opacity(0.88))
                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                        .padding(.bottom, 9)
                }
            }
        }
    }
}

struct SeriesCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let series: BookSeries
    let books: [BookItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.secondary.opacity(0.24))
                    .offset(x: 3, y: -3)

                coverBody
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: .black.opacity(0.25), radius: 5, x: 0, y: 2)

                Text("\(books.count) 册")
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.72), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(7)
            }
            .aspectRatio(0.72, contentMode: .fit)

            VStack(alignment: .leading, spacing: 2) {
                Text(series.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("分组 · \(books.count) 册")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var coverBody: some View {
        let coverName = series.coverImageName ?? books.first?.coverImageName
        if let uiImage = store.coverImage(for: coverName) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color(red: 0.25, green: 0.31, blue: 0.37), Color(red: 0.16, green: 0.20, blue: 0.24)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                Image(systemName: "square.stack.3d.down.right.fill")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
    }
}
