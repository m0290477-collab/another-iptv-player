import SwiftUI

/// Build 65 (inside-sections design, owner-picked): the category
/// chips row under a section's featured hero — "All" plus one chip
/// per REAL provider category currently on display (the caller's
/// `displayCategories`, which already excludes hidden and — unless
/// the user opted in — empty categories). Selecting a category
/// swaps the section's shelf stack for that category's poster
/// grid; "All" restores the shelves. Shared by Movies and Series
/// so the two sections speak one language (Live keeps its own
/// grid/list modes and gains the same row wired to its filter).
///
/// Build 95 (HEADERS): the row's arrangement is tokenized — the
/// screen-margin token instead of a raw 16, and a small vertical
/// inset so the chips never sit flush against the hero above or
/// the shelves below at any width. The chips themselves are the
/// shared `PillChipButton` (HomeComponents — owned by the cards
/// worker; cross-note: its label still uses an ad-hoc
/// `.subheadline` font and its hit height is the text height +
/// 14 pt of padding, below a 44 pt target).
struct SectionCategoryChips: View {
    let categories: [DBCategory]
    @Binding var selectedCategoryId: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                PillChipButton(title: L("search.all"), isSelected: selectedCategoryId == nil) {
                    if selectedCategoryId != nil { Haptics.selection() }
                    selectedCategoryId = nil
                }
                ForEach(categories) { category in
                    PillChipButton(title: category.name, isSelected: selectedCategoryId == category.id) {
                        if selectedCategoryId != category.id { Haptics.selection() }
                        selectedCategoryId = category.id
                    }
                }
            }
            .padding(.horizontal, AppTheme.spacingScreenMargin)
            .padding(.vertical, 2)
        }
        .scrollClipDisabled()
    }
}
