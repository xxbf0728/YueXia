import SwiftUI
import UIKit

struct BookCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let book: BookItem
    var showProgress: Bool = true
    var showPlaceholderTitle: Bool? = nil
    var showFormatBadge: Bool = false
    var showPinBadge: Bool = true
    var isSelectable: Bool = false
    var isSelected: Bool = false
    var isDropTargeted: Bool = false

    private var progressCaption: String {
        let clamped = min(max(book.progress, 0.0), 1.0)
        return String(format: "%.2f%%", clamped * 100.0)
    }

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            ZStack {
                Color.clear
                    .aspectRatio(2.0 / 3.0, contentMode: .fit)
                    .overlay {
                        coverArt
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: isDropTargeted ? 2.5 : 0)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 4)

                if book.isPinned && showPinBadge {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .rotationEffect(.degrees(35))
                                .padding(4.5)
                                .background(.black.opacity(0.32), in: Circle())
                        }
                        Spacer()
                    }
                    .padding(6)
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
                Text(progressCaption)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .center)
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

                if showPlaceholderTitle ?? showProgress {
                    Text(book.title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .truncationMode(.tail)
                        .lineSpacing(3)
                        .padding(.horizontal, 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct SeriesFolderCoverView: View {
    let books: [BookItem]
    let loadCover: (BookItem) -> UIImage?

    var body: some View {
        let previewBooks = Array(books.prefix(4))
        GeometryReader { geo in
            let pad: CGFloat = 6
            let gap: CGFloat = 4
            let cellW = max(0, (geo.size.width - pad * 2 - gap) / 2)
            let cellH = max(0, (geo.size.height - pad * 2 - gap) / 2)
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
                VStack(spacing: gap) {
                    ForEach(0..<2, id: \.self) { row in
                        HStack(spacing: gap) {
                            ForEach(0..<2, id: \.self) { col in
                                let idx = row * 2 + col
                                if idx < previewBooks.count {
                                    miniTile(for: previewBooks[idx], width: cellW, height: cellH)
                                } else {
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(Color.primary.opacity(0.05))
                                        .frame(width: cellW, height: cellH)
                                }
                            }
                        }
                    }
                }
                .padding(pad)
            }
        }
        .aspectRatio(0.71, contentMode: .fit)
    }

    @ViewBuilder
    private func miniTile(for book: BookItem, width: CGFloat, height: CGFloat) -> some View {
        if let img = loadCover(book) {
            Image(uiImage: img).resizable().scaledToFill()
                .frame(width: width, height: height)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        } else {
            VStack(spacing: 3) {
                Text(String(book.title.prefix(2)))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.82)).lineLimit(1)
                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.18)).frame(width: width * 0.52, height: 1.5)
                RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.12)).frame(width: width * 0.36, height: 1.5)
            }
            .frame(width: width, height: height)
            .background(Color(.systemGray5))
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
    }
}

struct SeriesCoverCardView: View {
    @Environment(LibraryStore.self) private var store
    let series: BookSeries
    let books: [BookItem]
    var showCaption: Bool = true
    var isDropTargeted: Bool = false

    var body: some View {
        VStack(alignment: .center, spacing: 6) {
            SeriesFolderCoverView(books: books) { book in
                store.coverImage(for: book.coverImageName)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: isDropTargeted ? 2 : 0)
            )
            .shadow(color: .black.opacity(0.10), radius: 6, x: 0, y: 3)

            if showCaption {
                VStack(spacing: 2) {
                    Text(series.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .center)

                    Text("\(books.count) 本")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            }
        }
    }
}
