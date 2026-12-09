import SwiftUI

struct BookCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    var showProgress: Bool = true
    var showFormatBadge: Bool = false
    var isSelectable: Bool = false
    var isSelected: Bool = false

    private var progressCaption: String {
        if book.progress <= 0.0001 {
            return "未读"
        }
        if book.progress >= 0.999 {
            return "已读完"
        }
        return "已读 \(Int(round(min(1.0, book.progress) * 100.0)))%"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        coverArt
                            .aspectRatio(2.0 / 3.0, contentMode: .fill)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 4)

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
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(progressCaption)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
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
            }
        }
    }
}

struct SeriesCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let series: BookSeries
    let books: [BookItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.secondary.opacity(0.20))
                    .offset(x: 3, y: -3)

                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        coverBody
                            .aspectRatio(2.0 / 3.0, contentMode: .fill)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 4)
            }
            .aspectRatio(2.0 / 3.0, contentMode: .fit)

            VStack(alignment: .leading, spacing: 2) {
                Text(series.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("分组 · \(books.count) 册")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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
