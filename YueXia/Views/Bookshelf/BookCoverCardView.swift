import SwiftUI

struct BookCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    var showProgress: Bool = true
    var showFormatBadge: Bool = false

    private static let placeholderTones: [Color] = [
        Color(red: 0.73, green: 0.79, blue: 0.83),
        Color(red: 0.76, green: 0.81, blue: 0.80),
        Color(red: 0.78, green: 0.79, blue: 0.84),
        Color(red: 0.80, green: 0.78, blue: 0.76)
    ]

    private var placeholderColor: Color {
        let index = abs(book.title.hashValue) % Self.placeholderTones.count
        return Self.placeholderTones[index]
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
                coverArt
                    .aspectRatio(0.71, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 3, x: 0, y: 2)

                if showFormatBadge || book.format != .txt {
                    Text(book.formatDisplayBadge)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.primary)
                        .padding(5)
                }
            }

            if showProgress {
                Text(book.formattedProgress)
                    .font(.system(size: 11, weight: .regular, design: .rounded))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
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
            // Minimalist rounded slate card matching reference Screenshot 1
            ZStack {
                placeholderColor
                VStack(spacing: 4) {
                    if book.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.yellow)
                    }
                    Text(book.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color(red: 0.12, green: 0.14, blue: 0.17))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(.horizontal, 6)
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
        VStack(spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.secondary.opacity(0.22))
                    .offset(x: 3, y: -3)

                coverBody
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 3, x: 0, y: 2)

                Text("\(books.count) 册")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.65), in: Capsule())
                    .foregroundStyle(.white)
                    .padding(6)
            }
            .aspectRatio(0.71, contentMode: .fit)

            Text(series.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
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
                Color(red: 0.25, green: 0.30, blue: 0.38)
                VStack(spacing: 4) {
                    Image(systemName: "square.stack.3d.down.right.fill")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.85))
                    Text(series.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .padding(.horizontal, 6)
                }
            }
        }
    }
}
